-- Driver online/offline state and atomic request claiming.
-- Uses the existing izandla_drivers.id type for izandla_requests.driver_id.

create or replace function public.izandla_set_driver_availability(p_available boolean)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_driver_id public.izandla_drivers.id%TYPE;
begin
  if auth.uid() is null then
    raise exception 'Sign in as a driver first.';
  end if;

  update public.izandla_drivers
     set available = coalesce(p_available, false)
   where user_id = auth.uid()
     and verified = true
     and activated = true
  returning id into v_driver_id;

  if v_driver_id is null then
    raise exception 'Your driver account must be verified and activated before going online.';
  end if;

  return coalesce(p_available, false);
end;
$$;

create or replace function public.izandla_claim_order(p_order_id bigint)
returns bigint
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_driver_id public.izandla_drivers.id%TYPE;
  v_claimed_id bigint;
begin
  if auth.uid() is null then
    raise exception 'Sign in as a driver first.';
  end if;

  select d.id into v_driver_id
    from public.izandla_drivers d
   where d.user_id = auth.uid()
     and d.verified = true
     and d.activated = true
     and d.available = true
   limit 1;

  if v_driver_id is null then
    raise exception 'Go online with an approved driver account before accepting a request.';
  end if;

  update public.izandla_requests r
     set driver_id = v_driver_id,
         accepted_at = now(),
         status = 'accepted',
         available_to_drivers = false
   where r.id = p_order_id
     and r.driver_id is null
     and r.available_to_drivers = true
     and r.verified = true
     and lower(coalesce(r.status, '')) in ('new','pending','available')
  returning r.id into v_claimed_id;

  if v_claimed_id is null then
    raise exception 'This request is no longer available. Refresh your jobs.';
  end if;

  return v_claimed_id;
end;
$$;

revoke all on function public.izandla_set_driver_availability(boolean) from public, anon;
revoke all on function public.izandla_claim_order(bigint) from public, anon;
grant execute on function public.izandla_set_driver_availability(boolean) to authenticated;
grant execute on function public.izandla_claim_order(bigint) to authenticated;
