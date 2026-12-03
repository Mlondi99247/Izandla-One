-- Izandla Money payout destinations and automatic payout queue.
-- Bank account numbers are sent to Paystack and are NOT stored in this database.

alter table public.izandla_money_payouts
  add column if not exists provider_transfer_code text;
create unique index if not exists izandla_money_payout_provider_reference_uidx
  on public.izandla_money_payouts(provider_reference)
  where provider_reference is not null;

create table if not exists public.izandla_money_recipients (
  user_id uuid primary key references auth.users(id) on delete cascade,
  recipient_code text not null,
  account_name text not null,
  bank_name text not null,
  account_last4 text not null,
  currency text not null default 'ZAR' check (currency='ZAR'),
  verified_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.izandla_money_recipients enable row level security;
drop policy if exists "money member reads own payout destination" on public.izandla_money_recipients;
create policy "money member reads own payout destination" on public.izandla_money_recipients
for select to authenticated using (user_id=auth.uid());
drop policy if exists "money admin reads payout destinations" on public.izandla_money_recipients;
create policy "money admin reads payout destinations" on public.izandla_money_recipients
for select to authenticated using (lower(coalesce(auth.jwt()->>'email',''))='izandla.one@gmail.com');
grant select on public.izandla_money_recipients to authenticated;

create or replace function public.izandla_money_queue_auto_payout(p_user_id uuid)
returns uuid language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_available numeric(12,2);
  v_payout_id uuid;
  v_reference text;
begin
  if p_user_id is null then return null; end if;
  perform 1 from auth.users where id=p_user_id for update;
  if not exists(select 1 from public.izandla_money_recipients where user_id=p_user_id) then
    return null;
  end if;
  select coalesce(sum(case
    when entry_type='credit' and status='approved' then amount
    when entry_type='debit' and status in ('approved','pending','paid') then -amount
    else 0 end),0)
    into v_available
    from public.izandla_money_ledger where user_id=p_user_id;
  if v_available < 100 then return null; end if;
  v_payout_id := gen_random_uuid();
  v_reference := 'izm-' || replace(v_payout_id::text,'-','');
  insert into public.izandla_money_payouts(id,user_id,amount,status,provider_reference)
  values(v_payout_id,p_user_id,round(v_available,2),'queued',v_reference);
  insert into public.izandla_money_ledger(user_id,entry_type,amount,status,source_type,source_id,description)
  values(p_user_id,'debit',round(v_available,2),'pending','payout',v_payout_id::text,'Automatic payout queued after approved earnings reached R100');
  return v_payout_id;
end $$;

revoke all on function public.izandla_money_queue_auto_payout(uuid) from public,anon,authenticated;
grant execute on function public.izandla_money_queue_auto_payout(uuid) to service_role;

create or replace function public.izandla_money_auto_payout_after_credit()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public
as $$
begin
  if new.entry_type='credit' and new.status='approved' then
    perform public.izandla_money_queue_auto_payout(new.user_id);
  end if;
  return new;
end $$;
drop trigger if exists izandla_money_auto_payout_after_credit on public.izandla_money_ledger;
create trigger izandla_money_auto_payout_after_credit
after insert on public.izandla_money_ledger
for each row execute function public.izandla_money_auto_payout_after_credit();

create or replace function public.izandla_money_request_payout(p_amount numeric)
returns uuid language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_available numeric(12,2);
  v_id uuid;
  v_reference text;
begin
  if auth.uid() is null then raise exception 'Sign in first.'; end if;
  if p_amount is null or p_amount < 100 or p_amount <> round(p_amount,2) then
    raise exception 'Minimum payout is R100 and amounts must use two decimal places.';
  end if;
  if not exists(select 1 from public.izandla_money_recipients where user_id=auth.uid()) then
    raise exception 'Add and verify your South African bank account first.';
  end if;
  perform 1 from auth.users where id=auth.uid() for update;
  select coalesce(sum(case
    when entry_type='credit' and status='approved' then amount
    when entry_type='debit' and status in ('approved','pending','paid') then -amount
    else 0 end),0)
    into v_available from public.izandla_money_ledger where user_id=auth.uid();
  if p_amount > v_available then raise exception 'Requested payout exceeds your available balance.'; end if;
  v_id := gen_random_uuid();
  v_reference := 'izm-' || replace(v_id::text,'-','');
  insert into public.izandla_money_payouts(id,user_id,amount,status,provider_reference)
  values(v_id,auth.uid(),p_amount,'queued',v_reference);
  insert into public.izandla_money_ledger(user_id,entry_type,amount,status,source_type,source_id,description)
  values(auth.uid(),'debit',p_amount,'pending','payout',v_id::text,'Payout queued; awaiting secure Paystack processing');
  return v_id;
end $$;
revoke all on function public.izandla_money_request_payout(numeric) from public,anon;
grant execute on function public.izandla_money_request_payout(numeric) to authenticated;


-- Bring existing verified R10 first-referral rewards into the unified Money wallet.
create or replace function public.izandla_money_sync_referral_reward()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public
as $$
begin
  if new.status in ('approved','paid') and
     (tg_op='INSERT' or old.status is distinct from new.status) then
    insert into public.izandla_money_ledger(user_id,entry_type,amount,status,source_type,source_id,description)
    values(new.inviter_user_id,'credit',new.amount,'approved','referral_reward',new.id::text,'Verified R10 customer referral reward')
    on conflict(source_type,source_id,entry_type) do nothing;
  end if;
  if new.status='paid' and (tg_op='INSERT' or old.status is distinct from new.status) then
    insert into public.izandla_money_ledger(user_id,entry_type,amount,status,source_type,source_id,description)
    values(new.inviter_user_id,'debit',new.amount,'paid','referral_payout',new.id::text,'Previously paid referral reward')
    on conflict(source_type,source_id,entry_type) do nothing;
  end if;
  return new;
end $$;
drop trigger if exists izandla_money_referral_reward_sync on public.izandla_referral_earnings;
create trigger izandla_money_referral_reward_sync
after insert or update of status on public.izandla_referral_earnings
for each row execute function public.izandla_money_sync_referral_reward();

insert into public.izandla_money_ledger(user_id,entry_type,amount,status,source_type,source_id,description)
select inviter_user_id,'credit',amount,'approved','referral_reward',id::text,'Verified R10 customer referral reward'
from public.izandla_referral_earnings where status in ('approved','paid')
on conflict(source_type,source_id,entry_type) do nothing;

insert into public.izandla_money_ledger(user_id,entry_type,amount,status,source_type,source_id,description)
select inviter_user_id,'debit',amount,'paid','referral_payout',id::text,'Previously paid referral reward'
from public.izandla_referral_earnings where status='paid'
on conflict(source_type,source_id,entry_type) do nothing;
