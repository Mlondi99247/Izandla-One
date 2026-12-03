-- Izandla One store workflow and driver approval repair.
-- Review this migration, then apply it in Supabase SQL Editor.
-- No service-role key is used by browser pages.

do $$
declare c record;
begin
  for c in
    select conname
    from pg_constraint
    where conrelid='public.izandla_profiles'::regclass
      and contype='c'
      and pg_get_constraintdef(oid) ilike '%role%'
  loop
    execute format('alter table public.izandla_profiles drop constraint %I',c.conname);
  end loop;
end $$;

alter table public.izandla_profiles
  add constraint izandla_profiles_role_check
  check (role in ('admin','store','driver')) not valid;

create or replace function public.izandla_admin_set_driver(p_driver_id bigint,p_approved boolean)
returns boolean
language plpgsql
security definer
set search_path=pg_catalog,public,auth
as $$
declare v_user_id uuid;
begin
  if auth.uid() is null or lower(coalesce(auth.jwt()->>'email','')) <> 'izandla.one@gmail.com' then
    raise exception 'Administrator access required.';
  end if;
  update public.izandla_drivers
     set verified=coalesce(p_approved,false),
         activated=coalesce(p_approved,false),
         available=false
   where id=p_driver_id
   returning user_id into v_user_id;
  if v_user_id is null then raise exception 'Driver application not found.'; end if;
  if coalesce(p_approved,false) then
    insert into public.izandla_profiles(user_id,role,store_id)
    values(v_user_id,'driver',null)
    on conflict(user_id) do update set role='driver',store_id=null;
  else
    update public.izandla_profiles set role='driver',store_id=null where user_id=v_user_id and role='driver';
  end if;
  return true;
end $$;
revoke all on function public.izandla_admin_set_driver(bigint,boolean) from public,anon;
grant execute on function public.izandla_admin_set_driver(bigint,boolean) to authenticated;

create or replace function public.izandla_store_orders()
returns setof public.izandla_requests
language plpgsql
security definer
set search_path=pg_catalog,public,auth
as $$
declare v_store_id public.izandla_profiles.store_id%type;
begin
  select p.store_id into v_store_id
  from public.izandla_profiles p
  where p.user_id=auth.uid() and p.role='store';
  if auth.uid() is null or v_store_id is null then
    raise exception 'This login is not linked to an approved store.';
  end if;
  return query
    select r.* from public.izandla_requests r
    where r.store_id=v_store_id
    order by r.created_at desc
    limit 100;
end $$;
revoke all on function public.izandla_store_orders() from public,anon;
grant execute on function public.izandla_store_orders() to authenticated;

create or replace function public.izandla_store_update_order(p_request_id bigint,p_status text)
returns bigint
language plpgsql
security definer
set search_path=pg_catalog,public,auth
as $$
declare v_store_id public.izandla_profiles.store_id%type; v_id bigint;
begin
  select p.store_id into v_store_id
  from public.izandla_profiles p
  where p.user_id=auth.uid() and p.role='store';
  if auth.uid() is null or v_store_id is null then
    raise exception 'Approved store login required.';
  end if;
  if p_status not in ('preparing','ready','cancelled') then
    raise exception 'Unsupported store order status.';
  end if;
  update public.izandla_requests r
     set status=case when p_status='ready' then 'available' else p_status end,
         available_to_drivers=case when p_status='ready' then true else false end,
         details=coalesce(r.details,'{}'::jsonb) ||
           jsonb_build_object('store_order_state',p_status,'store_updated_at',now())
   where r.id=p_request_id and r.store_id=v_store_id
     and r.driver_id is null
     and lower(coalesce(r.status,'')) in ('new','pending','preparing');
  if not found then raise exception 'Order not found, already assigned, or no longer editable.'; end if;
  select id into v_id from public.izandla_requests where id=p_request_id;
  return v_id;
end $$;
revoke all on function public.izandla_store_update_order(bigint,text) from public,anon;
grant execute on function public.izandla_store_update_order(bigint,text) to authenticated;

-- Realtime is optional; the store portal also polls every 15 seconds.
do $$
begin
  alter publication supabase_realtime add table public.izandla_requests;
exception when duplicate_object then null;
end $$;

-- Admin request review: unverified customer requests are held until reviewed.
create or replace function public.izandla_admin_review_request(
  p_request_id bigint,
  p_approve boolean,
  p_store_id text default null
)
returns bigint
language plpgsql
security definer
set search_path=pg_catalog,public,auth
as $$
declare v_id bigint; v_service text; v_store_id text; v_store_type text;
begin
  if auth.uid() is null or lower(coalesce(auth.jwt()->>'email','')) <> 'izandla.one@gmail.com' then
    raise exception 'Administrator access required.';
  end if;
  select service,store_id::text into v_service,v_store_id
  from public.izandla_requests where id=p_request_id;
  if not found then raise exception 'Request not found.'; end if;
  if not coalesce(p_approve,false) then
    update public.izandla_requests
       set verified=false,available_to_drivers=false,status='cancelled'
     where id=p_request_id returning id into v_id;
    return v_id;
  end if;
  if lower(coalesce(v_service,'')) like '%food%' or lower(coalesce(v_service,'')) like '%meal%' then
    v_store_id:=coalesce(p_store_id,v_store_id);
    if v_store_id is null then raise exception 'Assign an approved store before approving this food order.'; end if;
    select format_type(a.atttypid,a.atttypmod) into v_store_type
      from pg_attribute a
     where a.attrelid='public.izandla_requests'::regclass
       and a.attname='store_id' and not a.attisdropped;
    execute format('update public.izandla_requests set store_id=$1::%s,verified=true,available_to_drivers=false,status=''new'' where id=$2 returning id',v_store_type)
      into v_id using v_store_id,p_request_id;
  else
    update public.izandla_requests
       set verified=true,
           available_to_drivers=(
             lower(coalesce(v_service,'')) like '%ride%'
             or lower(coalesce(v_service,'')) like '%petrol%'
             or lower(coalesce(v_service,'')) like '%diesel%'
             or lower(coalesce(v_service,'')) like '%gas swap%'
             or lower(coalesce(v_service,'')) like '%fuel%'
           ),
           status='new'
     where id=p_request_id returning id into v_id;
  end if;
  return v_id;
end $$;
revoke all on function public.izandla_admin_review_request(bigint,boolean,text) from public,anon;
grant execute on function public.izandla_admin_review_request(bigint,boolean,bigint) to authenticated;
