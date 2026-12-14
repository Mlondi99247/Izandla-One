-- Fix Supabase table privileges for Shared Rides.
-- RLS policies already restrict row visibility; SQL grants allow the API roles
-- to reach the tables so those policies can be evaluated.
grant usage on schema public to anon, authenticated;

grant select on table public.izandla_shared_trips to anon, authenticated;
grant select on table public.izandla_shared_bookings to authenticated;

-- Keep trip publishing and seat booking behind the approved RPC functions.
revoke insert, update, delete on table public.izandla_shared_trips from anon, authenticated;
revoke insert, update, delete on table public.izandla_shared_bookings from anon, authenticated;

grant execute on function public.izandla_publish_shared_trip(text,text,timestamptz,numeric,integer,text,text) to authenticated;
grant execute on function public.izandla_book_shared_seats(uuid,text,text,integer) to authenticated;
revoke execute on function public.izandla_publish_shared_trip(text,text,timestamptz,numeric,integer,text,text) from anon;
revoke execute on function public.izandla_book_shared_seats(uuid,text,text,integer) from anon;
