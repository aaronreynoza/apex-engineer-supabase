-- Clients never update laps/samples/braking_zones/corners (only insert/delete). Removing UPDATE stops an owner
-- from moving rows between their sessions past the per-session sample cap. service_role/postgres are unaffected.
revoke update on public.laps, public.samples, public.braking_zones, public.corners from authenticated;
