-- Izandla One Shared Rides
-- Drivers publish long-distance trips; customers reserve seats.
-- Fare per seat is fixed from the published vehicle capacity, so early
-- passengers are not charged more than later passengers.
create table if not exists public.izandla_shared_trips (
  id uuid primary key default gen_random_uuid(),
  driver_user_id uuid not null references auth.users(id) on delete cascade,
  origin text not null,
  destination text not null,
  departure_at timestamptz not null,
  distance_km numeric(10,2) not null check (distance_km > 0),
  total_fare numeric(12,2) not null check (total_fare >= 0),
  seat_capacity integer not null check (seat_capacity between 1 and 7),
  seats_booked integer not null default 0 check (seats_booked >= 0),
  status text not null default 'open' check (status in ('open','full','departed','completed','cancelled')),
  google_maps_url text,
  openstreetmap_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint shared_trip_seats_not_over_capacity check (seats_booked <= seat_capacity)
);

create table if not exists public.izandla_shared_bookings (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.izandla_shared_trips(id) on delete cascade,
  customer_user_id uuid not null references auth.users(id) on delete cascade,
  passenger_name text not null,
  passenger_phone text not null,
  seats integer not null check (seats between 1 and 7),
  fare_per_seat numeric(12,2) not null check (fare_per_seat >= 0),
  total_amount numeric(12,2) not null check (total_amount >= 0),
  status text not null default 'confirmed' check (status in ('confirmed','cancelled','completed')),
  created_at timestamptz not null default now(),
  unique (trip_id, customer_user_id)
);

create index if not exists izandla_shared_trips_search_idx
  on public.izandla_shared_trips (status, departure_at, origin, destination);
create index if not exists izandla_shared_bookings_customer_idx
  on public.izandla_shared_bookings (customer_user_id, created_at desc);

alter table public.izandla_shared_trips enable row level security;
alter table public.izandla_shared_bookings enable row level security;

drop policy if exists "Anyone can view open shared trips" on public.izandla_shared_trips;
create policy "Anyone can view open shared trips"
on public.izandla_shared_trips for select
to anon, authenticated
using (true);

drop policy if exists "Customers and trip drivers can view shared bookings" on public.izandla_shared_bookings;
create policy "Customers and trip drivers can view shared bookings"
on public.izandla_shared_bookings for select
to authenticated
using (
  customer_user_id = auth.uid()
  or exists (
    select 1 from public.izandla_shared_trips t
    where t.id = trip_id and t.driver_user_id = auth.uid()
  )
);

create or replace function public.izandla_publish_shared_trip(
  p_origin text,
  p_destination text,
  p_departure_at timestamptz,
  p_distance_km numeric,
  p_seat_capacity integer,
  p_google_maps_url text default null,
  p_openstreetmap_url text default null
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_trip_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in as a driver first.'; end if;
  if not exists (
    select 1 from public.izandla_drivers d
    where d.user_id = auth.uid() and d.verified = true and d.activated = true
  ) then
    raise exception 'Only approved and activated Izandla drivers can publish shared trips.';
  end if;
  if length(trim(coalesce(p_origin,''))) < 2 or length(trim(coalesce(p_destination,''))) < 2 then
    raise exception 'Enter both towns or pickup and destination.';
  end if;
  if p_departure_at <= now() then raise exception 'Choose a future departure time.'; end if;
  if p_distance_km is null or p_distance_km <= 0 then raise exception 'A verified road distance is required.'; end if;
  if p_seat_capacity is null or p_seat_capacity < 1 or p_seat_capacity > 7 then
    raise exception 'Passenger seats must be between 1 and 7. Do not include the driver seat.';
  end if;

  insert into public.izandla_shared_trips (
    driver_user_id, origin, destination, departure_at, distance_km,
    total_fare, seat_capacity, google_maps_url, openstreetmap_url
  ) values (
    auth.uid(), trim(p_origin), trim(p_destination), p_departure_at,
    round(p_distance_km,2), round(20 + (p_distance_km * 5),2),
    p_seat_capacity, p_google_maps_url, p_openstreetmap_url
  ) returning id into v_trip_id;

  return v_trip_id;
end;
$$;

create or replace function public.izandla_book_shared_seats(
  p_trip_id uuid,
  p_passenger_name text,
  p_passenger_phone text,
  p_seats integer
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_trip public.izandla_shared_trips%rowtype;
  v_per_seat numeric(12,2);
  v_booking_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in to reserve seats.'; end if;
  if p_seats is null or p_seats < 1 or p_seats > 7 then raise exception 'Choose between 1 and 7 seats.'; end if;
  if length(trim(coalesce(p_passenger_name,''))) < 2 or length(trim(coalesce(p_passenger_phone,''))) < 7 then
    raise exception 'Enter your name and a valid contact number.';
  end if;

  select * into v_trip
  from public.izandla_shared_trips
  where id = p_trip_id
  for update;

  if not found or v_trip.status <> 'open' then raise exception 'This shared ride is no longer available.'; end if;
  if v_trip.departure_at <= now() then raise exception 'This trip has already reached its departure time.'; end if;
  if v_trip.driver_user_id = auth.uid() then raise exception 'A driver cannot book their own trip.'; end if;
  if v_trip.seat_capacity - v_trip.seats_booked < p_seats then
    raise exception 'Not enough seats remain. Refresh the shared rides list.';
  end if;

  v_per_seat := round(v_trip.total_fare / v_trip.seat_capacity, 2);

  insert into public.izandla_shared_bookings (
    trip_id, customer_user_id, passenger_name, passenger_phone,
    seats, fare_per_seat, total_amount
  ) values (
    p_trip_id, auth.uid(), trim(p_passenger_name), trim(p_passenger_phone),
    p_seats, v_per_seat, round(v_per_seat * p_seats, 2)
  )
  on conflict (trip_id, customer_user_id) do update
    set seats = public.izandla_shared_bookings.seats + excluded.seats,
        total_amount = public.izandla_shared_bookings.total_amount + excluded.total_amount
  returning id into v_booking_id;

  update public.izandla_shared_trips
  set seats_booked = seats_booked + p_seats,
      status = case when seats_booked + p_seats >= seat_capacity then 'full' else 'open' end,
      updated_at = now()
  where id = p_trip_id;

  return jsonb_build_object(
    'booking_id', v_booking_id,
    'fare_per_seat', v_per_seat,
    'total_amount', round(v_per_seat * p_seats, 2),
    'seats_remaining', v_trip.seat_capacity - v_trip.seats_booked - p_seats
  );
end;
$$;

revoke all on function public.izandla_publish_shared_trip(text,text,timestamptz,numeric,integer,text,text) from public, anon;
revoke all on function public.izandla_book_shared_seats(uuid,text,text,integer) from public, anon;
grant execute on function public.izandla_publish_shared_trip(text,text,timestamptz,numeric,integer,text,text) to authenticated;
grant execute on function public.izandla_book_shared_seats(uuid,text,text,integer) to authenticated;
