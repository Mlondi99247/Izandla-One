-- Izandla One Money: sponsor-funded campaigns, verified activity earnings and payout queue.
-- Apply this migration in Supabase SQL Editor before publishing Money pages.
-- This migration does NOT send money. Live transfers require a configured, server-side payout provider.

create table if not exists public.izandla_money_sponsors (
  id uuid primary key default gen_random_uuid(),
  owner_user_id uuid not null references auth.users(id) on delete cascade,
  business_name text not null check (length(trim(business_name)) between 2 and 160),
  contact_email text,
  contact_phone text,
  status text not null default 'pending_review'
    check (status in ('pending_review','approved','rejected','suspended')),
  created_at timestamptz not null default now(),
  unique(owner_user_id)
);

create table if not exists public.izandla_money_campaigns (
  id uuid primary key default gen_random_uuid(),
  sponsor_id uuid not null references public.izandla_money_sponsors(id) on delete restrict,
  title text not null check (length(trim(title)) between 3 and 120),
  description text not null check (length(trim(description)) between 10 and 2000),
  activity_type text not null check (activity_type in ('video_view','survey','product_promotion','community_challenge')),
  reward_per_completion numeric(10,2) not null check (reward_per_completion > 0 and reward_per_completion <= 1000),
  budget_total numeric(12,2) not null check (budget_total >= 100 and budget_total <= 10000000),
  budget_remaining numeric(12,2) not null,
  status text not null default 'pending_funding'
    check (status in ('draft','pending_funding','active','paused','completed','rejected')),
  rules text,
  starts_at timestamptz,
  ends_at timestamptz,
  created_at timestamptz not null default now(),
  check (budget_remaining >= 0 and budget_remaining <= budget_total),
  check (ends_at is null or starts_at is null or ends_at > starts_at)
);

create table if not exists public.izandla_money_deposits (
  id uuid primary key default gen_random_uuid(),
  sponsor_id uuid not null references public.izandla_money_sponsors(id) on delete restrict,
  campaign_id uuid references public.izandla_money_campaigns(id) on delete restrict,
  amount numeric(12,2) not null check (amount >= 100),
  payment_reference text not null check (length(trim(payment_reference)) between 3 and 160),
  status text not null default 'submitted'
    check (status in ('submitted','confirmed','rejected')),
  confirmed_by uuid references auth.users(id),
  confirmed_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.izandla_money_submissions (
  id uuid primary key default gen_random_uuid(),
  campaign_id uuid not null references public.izandla_money_campaigns(id) on delete restrict,
  user_id uuid not null references auth.users(id) on delete cascade,
  proof_url text check (proof_url is null or proof_url ~* '^https?://'),
  response_data jsonb not null default '{}'::jsonb,
  status text not null default 'pending_review'
    check (status in ('pending_review','approved','rejected')),
  reward_amount numeric(10,2) not null,
  reviewed_by uuid references auth.users(id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  unique(campaign_id,user_id)
);

create table if not exists public.izandla_money_ledger (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  entry_type text not null check (entry_type in ('credit','debit')),
  amount numeric(12,2) not null check (amount > 0),
  status text not null default 'approved'
    check (status in ('pending','approved','paid','reversed')),
  source_type text not null,
  source_id text not null,
  description text not null,
  created_at timestamptz not null default now(),
  unique(source_type,source_id,entry_type)
);

create table if not exists public.izandla_money_payouts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  amount numeric(12,2) not null check (amount >= 100),
  status text not null default 'queued'
    check (status in ('queued','processing','paid','failed','cancelled')),
  provider_reference text,
  failure_reason text,
  created_at timestamptz not null default now(),
  processed_at timestamptz
);

create index if not exists izandla_money_campaigns_status_idx on public.izandla_money_campaigns(status,created_at desc);
create index if not exists izandla_money_submissions_review_idx on public.izandla_money_submissions(status,created_at);
create index if not exists izandla_money_ledger_user_idx on public.izandla_money_ledger(user_id,created_at desc);
create index if not exists izandla_money_payouts_user_idx on public.izandla_money_payouts(user_id,created_at desc);

alter table public.izandla_money_sponsors enable row level security;
alter table public.izandla_money_campaigns enable row level security;
alter table public.izandla_money_deposits enable row level security;
alter table public.izandla_money_submissions enable row level security;
alter table public.izandla_money_ledger enable row level security;
alter table public.izandla_money_payouts enable row level security;

drop policy if exists "money sponsor owner reads own" on public.izandla_money_sponsors;
create policy "money sponsor owner reads own" on public.izandla_money_sponsors
for select to authenticated using (owner_user_id = auth.uid());
drop policy if exists "money sponsor owner registers" on public.izandla_money_sponsors;
create policy "money sponsor owner registers" on public.izandla_money_sponsors
for insert to authenticated with check (owner_user_id = auth.uid() and status = 'pending_review');

drop policy if exists "money public reads active campaigns" on public.izandla_money_campaigns;
create policy "money public reads active campaigns" on public.izandla_money_campaigns
for select to authenticated using (status = 'active' or exists (
  select 1 from public.izandla_money_sponsors s
  where s.id = sponsor_id and s.owner_user_id = auth.uid()
));
drop policy if exists "money sponsor creates own campaigns" on public.izandla_money_campaigns;
create policy "money sponsor creates own campaigns" on public.izandla_money_campaigns
for insert to authenticated with check (
  status = 'pending_funding' and budget_remaining = budget_total and exists (
    select 1 from public.izandla_money_sponsors s
    where s.id = sponsor_id and s.owner_user_id = auth.uid() and s.status = 'approved'
  )
);

drop policy if exists "money sponsor reads own deposits" on public.izandla_money_deposits;
create policy "money sponsor reads own deposits" on public.izandla_money_deposits
for select to authenticated using (exists (
  select 1 from public.izandla_money_sponsors s
  where s.id = sponsor_id and s.owner_user_id = auth.uid()
));
drop policy if exists "money sponsor submits own deposit reference" on public.izandla_money_deposits;
create policy "money sponsor submits own deposit reference" on public.izandla_money_deposits
for insert to authenticated with check (
  status = 'submitted' and confirmed_by is null and confirmed_at is null and exists (
    select 1 from public.izandla_money_sponsors s
    where s.id = sponsor_id and s.owner_user_id = auth.uid() and s.status = 'approved'
  ) and (campaign_id is null or exists (
    select 1 from public.izandla_money_campaigns c
    where c.id = campaign_id and c.sponsor_id = public.izandla_money_deposits.sponsor_id
  ))
);

drop policy if exists "money user reads own submissions" on public.izandla_money_submissions;
create policy "money user reads own submissions" on public.izandla_money_submissions
for select to authenticated using (user_id = auth.uid());
drop policy if exists "money user submits active campaign" on public.izandla_money_submissions;
create policy "money user submits active campaign" on public.izandla_money_submissions
for insert to authenticated with check (
  user_id = auth.uid() and status = 'pending_review' and exists (
    select 1 from public.izandla_money_campaigns c
    where c.id = campaign_id and c.status = 'active'
      and (c.starts_at is null or c.starts_at <= now())
      and (c.ends_at is null or c.ends_at > now())
  ) and reward_amount = (select c.reward_per_completion from public.izandla_money_campaigns c where c.id = campaign_id)
);

drop policy if exists "money user reads own ledger" on public.izandla_money_ledger;
create policy "money user reads own ledger" on public.izandla_money_ledger
for select to authenticated using (user_id = auth.uid());

drop policy if exists "money user reads own payouts" on public.izandla_money_payouts;
create policy "money user reads own payouts" on public.izandla_money_payouts
for select to authenticated using (user_id = auth.uid());

-- Admin access is restricted to the existing Izandla admin email.
drop policy if exists "money admin full sponsors" on public.izandla_money_sponsors;
create policy "money admin full sponsors" on public.izandla_money_sponsors
for all to authenticated using (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com')
with check (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com');
drop policy if exists "money admin full campaigns" on public.izandla_money_campaigns;
create policy "money admin full campaigns" on public.izandla_money_campaigns
for all to authenticated using (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com')
with check (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com');
drop policy if exists "money admin full deposits" on public.izandla_money_deposits;
create policy "money admin full deposits" on public.izandla_money_deposits
for all to authenticated using (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com')
with check (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com');
drop policy if exists "money admin full submissions" on public.izandla_money_submissions;
create policy "money admin full submissions" on public.izandla_money_submissions
for all to authenticated using (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com')
with check (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com');
drop policy if exists "money admin full ledger" on public.izandla_money_ledger;
create policy "money admin full ledger" on public.izandla_money_ledger
for all to authenticated using (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com')
with check (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com');
drop policy if exists "money admin full payouts" on public.izandla_money_payouts;
create policy "money admin full payouts" on public.izandla_money_payouts
for all to authenticated using (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com')
with check (lower(coalesce(auth.jwt()->>'email','')) = 'izandla.one@gmail.com');

create or replace function public.izandla_money_admin_review_submission(p_submission_id uuid,p_approve boolean)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_submission public.izandla_money_submissions%rowtype;
  v_campaign public.izandla_money_campaigns%rowtype;
begin
  if lower(coalesce(auth.jwt()->>'email','')) <> 'izandla.one@gmail.com' then
    raise exception 'Administrator access required.';
  end if;
  select * into v_submission from public.izandla_money_submissions
   where id=p_submission_id for update;
  if not found then raise exception 'Submission not found.'; end if;
  if v_submission.status <> 'pending_review' then raise exception 'This submission has already been reviewed.'; end if;
  select * into v_campaign from public.izandla_money_campaigns
   where id=v_submission.campaign_id for update;
  if p_approve then
    if v_campaign.status <> 'active' then raise exception 'Campaign is not active.'; end if;
    if v_campaign.budget_remaining < v_submission.reward_amount then raise exception 'Campaign budget is insufficient.'; end if;
    update public.izandla_money_campaigns
       set budget_remaining=budget_remaining-v_submission.reward_amount,
           status=case when budget_remaining-v_submission.reward_amount <= 0 then 'completed' else status end
     where id=v_campaign.id;
    insert into public.izandla_money_ledger(user_id,entry_type,amount,status,source_type,source_id,description)
    values(v_submission.user_id,'credit',v_submission.reward_amount,'approved','campaign_submission',v_submission.id::text,'Approved sponsor campaign: '||v_campaign.title)
    on conflict(source_type,source_id,entry_type) do nothing;
    update public.izandla_money_submissions set status='approved',reviewed_by=auth.uid(),reviewed_at=now() where id=p_submission_id;
  else
    update public.izandla_money_submissions set status='rejected',reviewed_by=auth.uid(),reviewed_at=now() where id=p_submission_id;
  end if;
end $$;

create or replace function public.izandla_money_request_payout(p_amount numeric)
returns uuid language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_available numeric(12,2);
  v_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in first.'; end if;
  if p_amount is null or p_amount < 100 or p_amount <> round(p_amount,2) then raise exception 'Minimum payout is R100 and amounts must use two decimal places.'; end if;
  perform 1 from auth.users where id=auth.uid() for update;
  select coalesce(sum(case when entry_type='credit' and status='approved' then amount
                           when entry_type='debit' and status in ('approved','pending','paid') then -amount
                           else 0 end),0)
    into v_available from public.izandla_money_ledger where user_id=auth.uid();
  if p_amount > v_available then raise exception 'Requested payout exceeds your available balance.'; end if;
  insert into public.izandla_money_payouts(user_id,amount,status)
  values(auth.uid(),p_amount,'queued') returning id into v_id;
  insert into public.izandla_money_ledger(user_id,entry_type,amount,status,source_type,source_id,description)
  values(auth.uid(),'debit',p_amount,'pending','payout',v_id::text,'Payout requested; awaiting secure payment processing');
  return v_id;
end $$;

revoke all on function public.izandla_money_admin_review_submission(uuid,boolean) from public,anon,authenticated;
revoke all on function public.izandla_money_request_payout(numeric) from public,anon;
grant execute on function public.izandla_money_admin_review_submission(uuid,boolean) to authenticated;
grant execute on function public.izandla_money_request_payout(numeric) to authenticated;

grant select,insert on public.izandla_money_sponsors to authenticated;
grant select,insert on public.izandla_money_campaigns to authenticated;
grant select,insert on public.izandla_money_deposits to authenticated;
grant select,insert on public.izandla_money_submissions to authenticated;
grant select on public.izandla_money_ledger to authenticated;
grant select on public.izandla_money_payouts to authenticated;
grant update on public.izandla_money_sponsors, public.izandla_money_campaigns,
  public.izandla_money_deposits, public.izandla_money_submissions,
  public.izandla_money_ledger, public.izandla_money_payouts to authenticated;

-- Reward amounts are always copied from the active campaign on the server;
-- the browser cannot choose or inflate the amount credited.
create or replace function public.izandla_money_set_submission_reward()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_reward numeric(10,2);
begin
  select reward_per_completion into v_reward
    from public.izandla_money_campaigns
   where id=new.campaign_id and status='active'
     and (starts_at is null or starts_at <= now())
     and (ends_at is null or ends_at > now());
  if v_reward is null then raise exception 'Campaign is not active.'; end if;
  new.reward_amount := v_reward;
  new.status := 'pending_review';
  new.reviewed_by := null;
  new.reviewed_at := null;
  return new;
end $$;
drop trigger if exists izandla_money_submission_reward on public.izandla_money_submissions;
create trigger izandla_money_submission_reward
before insert on public.izandla_money_submissions
for each row execute function public.izandla_money_set_submission_reward();


create or replace function public.izandla_money_admin_activate_campaign(p_campaign_id uuid)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_campaign public.izandla_money_campaigns%rowtype;
  v_confirmed numeric(12,2);
begin
  if lower(coalesce(auth.jwt()->>'email','')) <> 'izandla.one@gmail.com' then
    raise exception 'Administrator access required.';
  end if;
  select * into v_campaign from public.izandla_money_campaigns where id=p_campaign_id for update;
  if not found then raise exception 'Campaign not found.'; end if;
  if v_campaign.status not in ('pending_funding','paused') then raise exception 'Campaign is not awaiting activation.'; end if;
  select coalesce(sum(amount),0) into v_confirmed
    from public.izandla_money_deposits
   where campaign_id=p_campaign_id and sponsor_id=v_campaign.sponsor_id and status='confirmed';
  if v_confirmed < v_campaign.budget_total then
    raise exception 'Confirmed sponsor deposits must cover the full campaign budget before activation.';
  end if;
  update public.izandla_money_campaigns set status='active' where id=p_campaign_id;
end $$;

create or replace function public.izandla_money_admin_set_payout(p_payout_id uuid,p_status text,p_reference text default null)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_payout public.izandla_money_payouts%rowtype;
begin
  if lower(coalesce(auth.jwt()->>'email','')) <> 'izandla.one@gmail.com' then
    raise exception 'Administrator access required.';
  end if;
  if p_status not in ('paid','failed','processing') then raise exception 'Invalid payout status.'; end if;
  select * into v_payout from public.izandla_money_payouts where id=p_payout_id for update;
  if not found then raise exception 'Payout not found.'; end if;
  if v_payout.status in ('paid','failed','cancelled') then raise exception 'Payout is already finalised.'; end if;
  update public.izandla_money_payouts
     set status=p_status,
         provider_reference=coalesce(nullif(trim(p_reference),''),provider_reference),
         failure_reason=case when p_status='failed' then 'Payment failed or requires manual follow-up' else null end,
         processed_at=case when p_status in ('paid','failed') then now() else null end
   where id=p_payout_id;
  update public.izandla_money_ledger
     set status=case when p_status='paid' then 'paid' when p_status='failed' then 'reversed' else 'pending' end
   where source_type='payout' and source_id=p_payout_id::text and entry_type='debit';
end $$;

revoke all on function public.izandla_money_admin_activate_campaign(uuid) from public,anon,authenticated;
revoke all on function public.izandla_money_admin_set_payout(uuid,text,text) from public,anon,authenticated;
grant execute on function public.izandla_money_admin_activate_campaign(uuid) to authenticated;
grant execute on function public.izandla_money_admin_set_payout(uuid,text,text) to authenticated;
