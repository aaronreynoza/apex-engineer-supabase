-- DATAMODEL v1.5: sessions.vehicle_type overrides devices.vehicle_type (an AIM logger can sit on a kart or a car).
-- NULL = use the device default. Effective type = coalesce(sessions.vehicle_type, devices.vehicle_type).
alter table public.sessions add column vehicle_type text check (vehicle_type in ('car','motorcycle','kart'));

-- Backfill: the two official AiM sample logs (shared demo data only); everything else stays NULL.
update public.sessions set vehicle_type = 'kart'
  where is_shared and source_file = 'aim-sample-official-test.xrk';
update public.sessions set vehicle_type = 'car'
  where is_shared and source_file = 'aim-sample-official-tesz.xrz';
