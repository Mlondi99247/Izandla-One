-- Izandla One ride lifecycle: assigned driver can start and complete a ride.
-- Run this migration in Supabase SQL Editor before enabling the driver buttons.

create or replace function public.izandla_driver_update_ride_status(
  p_request_id text,
  p_status text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_driver_id text;
  v_customer_user_id uuid;
  v_service text;
  v_current_status text;
begin
  if auth.uid() is null then
    raise exception 'Sign in as an approved Izandla driver.';
  end if;

  if p_status not in ('in_progress', 'completed') then
    raise exception 'Unsupported ride status.';
  end if;

  select d.id::text
    into v_driver_id
    from public.izandla_drivers d
   where d.user_id = auth.uid()
     and d.verified = true
     and d.activated = true
   limit 1;

  if v_driver_id is null then
    raise exception 'Only an approved and activated driver can update a ride.';
  end if;

  select r.customer_user_id, r.service, r.status
    into v_customer_user_id, v_service, v_current_status
    from public.izandla_requests r
   where r.id::text = p_request_id
     and r.driver_id::text = v_driver_id
   for update;

  if not found then
    raise exception 'This ride is not assigned to your driver account.';
  end if;

  if coalesce(v_service, '') !~* 'ride' then
    raise exception 'This action is only available for ride requests.';
  end if;

  if p_status = 'in_progress' and v_current_status <> 'accepted' then
    raise exception 'A ride can start only after it has been accepted.';
  end if;

  if p_status = 'completed' and v_current_status not in ('in_progress', 'picked_up') then
    raise exception 'Complete the ride only after it has started.';
  end if;

  update public.izandla_requests
     set status = p_status,
         available_to_drivers = false
   where id::text = p_request_id
     and driver_id::text = v_driver_id;

  if v_customer_user_id is not null then
    insert into public.izandla_notifications (user_id, title, body)
    values (
      v_customer_user_id,
      case when p_status = 'in_progress' then 'Your Izandla ride has started' else 'Your Izandla ride is complete' end,
      case when p_status = 'in_progress' then 'Your driver has started the trip. Follow your journey in Izandla One.' else 'Your driver marked the trip complete. Thank you for riding with Izandla One.' end
    );
  end if;

  return jsonb_build_object('success', true, 'request_id', p_request_id, 'status', p_status);
end;
$$;

revoke all on function public.izandla_driver_update_ride_status(text, text) from public;
grant execute on function public.izandla_driver_update_ride_status(text, text) to authenticated;
