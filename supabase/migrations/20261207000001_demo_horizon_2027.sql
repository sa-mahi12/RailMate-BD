-- P46 — demo horizon through 2027-12-31 (coordinator, owner request 2026-12-07).
-- Applies AFTER 20261002000001_v4_richness.sql. Re-runnable: every insert is
-- guarded by ON CONFLICT; no existing row is deleted or rewritten.
-- DEMONSTRATION ONLY — synthetic timetable/fares/occupancy, NOT real railway
-- data. Every generated train_name carries "(Demo)"; ticket artifacts keep
-- stating DEMONSTRATION ONLY.
--
-- Why: the P12 horizon generator was only ever called with its default 20 days
-- and the last call ran on 2026-11-14, so `trips` ended 2026-12-04 and every
-- search from 2026-12-05 onward honestly returned "No trains". The owner needs
-- a timetable that stays populated for the whole presentation window.
--
-- What this file does:
--   1. Replaces refresh_demo_horizon(integer) with a set-based implementation.
--      Same signature, same 32 service templates, same demo_key namespace
--      (CODE|YYYY-MM-DD), same deterministic md5 occupancy roll, same cap 82.
--      The 60-day cap becomes 800 days so one call can cover through
--      2027-12-31. Per-service date ranges are inserted as single statements
--      (32 services x 2 statements) instead of one row at a time, which is
--      what makes a 390-day horizon finish inside a normal statement timeout.
--   2. Safety invariants unchanged:
--        - trips ON CONFLICT (demo_key) DO NOTHING: existing rows, fares and
--          departures are never rewritten, so live bookings stay valid.
--        - demo_reserved is only (re)set WHERE booking_id IS NULL.
--        - booking_id is never written here.
--        - past trips are kept (they are simply outside the new range).
--        - owner/admin only: grants on the function are preserved by
--          CREATE OR REPLACE and no grant is added for anon/authenticated.
--
-- Row cost of a 390-day call: ~10.7k trips and ~428k seat rows. Seats are the
-- bulk: 40 per trip (A1..D10), same layout as every existing demo trip.
--
-- Verification (run after applying):
--   select public.refresh_demo_horizon(389);       -- today .. 2027-12-31
--   select count(*) from public.trips
--    where demo_key is not null
--      and split_part(demo_key, '|', 2)::date
--          between (now() at time zone 'Asia/Dhaka')::date and date '2027-12-31';
--   select count(*) from public.trips
--    where demo_key like 'RM702|%'
--      and split_part(demo_key, '|', 2)::date = date '2026-12-12';
-- ---------------------------------------------------------------------------

create or replace function public.refresh_demo_horizon(p_days integer default 20)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_today date := (now() at time zone 'Asia/Dhaka')::date;
  v_until date;
  v_svc record;
  v_origin uuid;
  v_dest uuid;
  v_c integer;
  v_trips integer;
begin
  if p_days is null or p_days < 0 or p_days > 800 then
    raise exception 'INVALID_HORIZON';
  end if;
  v_until := v_today + p_days;

  for v_svc in
    select * from (values
      ('RM701', 'Subarna Express (Demo)',   'DAC', 'CGP', time '07:00', 330, 625, 44, array[1,2,3,4,5,6,7]),
      ('RM702', 'Subarna Express (Demo)',   'CGP', 'DAC', time '15:30', 330, 625, 49, array[1,2,3,4,5,6,7]),
      ('RM703', 'Sonar Bangla (Demo)',      'DAC', 'CGP', time '16:45', 315, 690, 58, array[1,2,3,4,5,6]),
      ('RM704', 'Sonar Bangla (Demo)',      'CGP', 'DAC', time '07:15', 315, 690, 51, array[1,2,3,4,5,6]),
      ('RM705', 'Turna Night (Demo)',       'DAC', 'CGP', time '23:05', 390, 625, 63, array[1,2,3,4,5,6,7]),
      ('RM706', 'Turna Night (Demo)',       'CGP', 'DAC', time '23:20', 390, 625, 63, array[1,2,3,4,5,6,7]),
      ('RM709', 'Parabat Express (Demo)',   'DAC', 'SYL', time '06:40', 390, 540, 47, array[1,2,3,4,5,6,7]),
      ('RM710', 'Parabat Express (Demo)',   'SYL', 'DAC', time '15:10', 390, 540, 52, array[1,2,3,4,5,6,7]),
      ('RM711', 'Upaban Express (Demo)',    'DAC', 'SYL', time '21:50', 430, 510, 59, array[1,2,3,4,5,6,7]),
      ('RM712', 'Upaban Express (Demo)',    'SYL', 'DAC', time '22:00', 430, 510, 59, array[1,2,3,4,5,6,7]),
      ('RM713', 'Jayantika Express (Demo)', 'DAC', 'SYL', time '11:15', 420, 520, 46, array[1,2,3,4,5,6]),
      ('RM714', 'Jayantika Express (Demo)', 'SYL', 'DAC', time '10:30', 420, 520, 46, array[1,2,3,4,5,6]),
      ('RM721', 'Silkcity Express (Demo)',  'DAC', 'RJH', time '14:40', 350, 515, 49, array[1,2,3,4,5,6]),
      ('RM722', 'Silkcity Express (Demo)',  'RJH', 'DAC', time '07:30', 350, 515, 50, array[1,2,3,4,5,6]),
      ('RM723', 'Padma Express (Demo)',     'DAC', 'RJH', time '23:00', 365, 500, 61, array[1,2,3,4,5,6,7]),
      ('RM724', 'Padma Express (Demo)',     'RJH', 'DAC', time '16:00', 365, 500, 55, array[1,2,3,4,5,6,7]),
      ('RM725', 'Sundarban Express (Demo)', 'DAC', 'KHL', time '08:15', 510, 700, 50, array[1,2,3,4,5,6,7]),
      ('RM726', 'Sundarban Express (Demo)', 'KHL', 'DAC', time '19:10', 510, 700, 56, array[1,2,3,4,5,6,7]),
      ('RM727', 'Chitra Express (Demo)',    'DAC', 'KHL', time '19:00', 500, 680, 57, array[1,2,3,4,5,6,7]),
      ('RM728', 'Chitra Express (Demo)',    'KHL', 'DAC', time '09:00', 500, 680, 50, array[1,2,3,4,5,6,7]),
      ('RM731', 'Ekota Express (Demo)',     'DAC', 'DIN', time '10:15', 620, 780, 48, array[1,2,3,4,5,6,7]),
      ('RM732', 'Ekota Express (Demo)',     'DIN', 'DAC', time '21:10', 620, 780, 60, array[1,2,3,4,5,6,7]),
      ('RM733', 'Drutajan Express (Demo)',  'DAC', 'DIN', time '20:00', 600, 760, 61, array[1,2,3,4,5,6,7]),
      ('RM734', 'Drutajan Express (Demo)',  'DIN', 'DAC', time '08:00', 600, 760, 51, array[1,2,3,4,5,6,7]),
      ('RM743', 'Nilsagar Express (Demo)',  'DAC', 'SDP', time '06:45', 560, 720, 48, array[1,2,3,4,5,6,7]),
      ('RM744', 'Nilsagar Express (Demo)',  'SDP', 'DAC', time '20:00', 560, 720, 58, array[1,2,3,4,5,6,7]),
      ('RM751', 'Coastal Express (Demo)',   'CGP', 'CXB', time '07:30', 210, 390, 54, array[1,2,3,4,5,6,7]),
      ('RM752', 'Coastal Express (Demo)',   'CXB', 'CGP', time '15:30', 210, 390, 54, array[1,2,3,4,5,6,7]),
      ('RM761', 'Haor Express (Demo)',      'DAC', 'MYM', time '07:20', 165, 260, 43, array[1,2,3,4,5,6,7]),
      ('RM762', 'Haor Express (Demo)',      'MYM', 'DAC', time '17:30', 165, 260, 49, array[1,2,3,4,5,6,7]),
      ('RM771', 'Meghna Express (Demo)',    'CGP', 'NOA', time '08:10', 230, 360, 45, array[1,2,3,4,5,6]),
      ('RM772', 'Meghna Express (Demo)',    'NOA', 'CGP', time '16:25', 230, 360, 49, array[1,2,3,4,5,6])
    ) as t(code, train_name, origin_code, dest_code, dep_time, dur_min, fare_bdt, base_occ, dow)
  loop
    select id into v_origin from public.stations where code = v_svc.origin_code;
    select id into v_dest from public.stations where code = v_svc.dest_code;
    if v_origin is null or v_dest is null then
      raise exception 'DEMO_STATION_MISSING (%)', v_svc.code;
    end if;

    -- One statement per service: every operating day in the range.
    insert into public.trips
      (train_name, origin_station_id, destination_station_id,
       departure_at, arrival_at, fare_bdt, active, demo_key)
    select v_svc.train_name, v_origin, v_dest,
           (((g.day_ts::date)::text || ' ' || v_svc.dep_time::text)::timestamp
              at time zone 'Asia/Dhaka'),
           ((((g.day_ts::date)::text || ' ' || v_svc.dep_time::text)::timestamp
              at time zone 'Asia/Dhaka') + make_interval(mins => v_svc.dur_min)),
           v_svc.fare_bdt, true,
           v_svc.code || '|' || to_char(g.day_ts::date, 'YYYY-MM-DD')
    from generate_series(v_today, v_until, interval '1 day') as g(day_ts)
    where extract(isodow from g.day_ts)::integer = any (v_svc.dow)
    on conflict (demo_key) where demo_key is not null do nothing;

    -- One statement per service: seats for every trip of this service in the
    -- range, new and pre-existing. Deterministic hold from md5(code|date|seat)
    -- against the same occupancy thresholds as before (cap 82).
    insert into public.trip_seats as ts (trip_id, seat_code, demo_reserved)
    select s.trip_id, s.seat_code,
           (
             (get_byte(dg.digest, 0) * 256 + get_byte(dg.digest, 1))::double precision
             / 65535.0 * 100.0
           ) < least(
             v_svc.base_occ
             + case when extract(isodow from s.local_date)::integer in (5, 6)
                    then 12 else 0 end
             + case when extract(isodow from s.local_date)::integer = 4
                     and v_svc.dep_time >= time '18:00'
                    then 8 else 0 end
             + case when s.local_date = v_today then 12
                    when s.local_date <= v_today + 2 then 6
                    else 0 end,
             82)
    from (
      select tr.id as trip_id,
             (tr.departure_at at time zone 'Asia/Dhaka')::date as local_date,
             chr(ascii('A') + c.i - 1) || n.i::text as seat_code
      from public.trips tr
      cross join generate_series(1, 4) as c(i)
      cross join generate_series(1, 10) as n(i)
      where tr.demo_key like v_svc.code || '|%'
        and (tr.departure_at at time zone 'Asia/Dhaka')::date
            between v_today and v_until
    ) s
    cross join lateral (
      select decode(
        md5(v_svc.code || '|' || to_char(s.local_date, 'YYYY-MM-DD')
            || '|' || s.seat_code), 'hex') as digest
    ) dg
    on conflict (trip_id, seat_code) do update
      set demo_reserved = excluded.demo_reserved
      where ts.booking_id is null;
  end loop;

  select count(*) into v_trips
  from public.trips
  where demo_key is not null
    and split_part(demo_key, '|', 2)::date between v_today and v_until;

  return v_trips;
end;
$$;

comment on function public.refresh_demo_horizon(integer) is
  'P46: set-based demo horizon (today..+p_days, default 20, cap 800) over 32 '
  'service templates. DEMONSTRATION ONLY data. Deterministic demo_reserved '
  'holds from md5(service|date|seat) against per-service base occupancy '
  '(cap 82); never writes booking_id, never rewrites existing trips. '
  'Non-operating weekdays skipped. Owner/admin only: no grant to '
  'anon/authenticated. Past trips are kept (protects bookings).';
