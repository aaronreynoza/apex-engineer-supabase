-- Unified telemetry schema (docs/DATAMODEL.md contract v1)

create table public.devices (
  id uuid primary key default gen_random_uuid(),
  kind text not null unique check (kind in ('lmu','aim_xrk')),
  name text not null,
  vehicle_type text not null check (vehicle_type in ('car','motorcycle'))
);

create table public.sessions (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  device_id uuid not null references public.devices(id),
  source_file text not null,
  track text not null,
  vehicle text not null,
  driver text,
  started_at timestamptz,
  lap_count int not null default 0,
  best_lap_id uuid,
  meta jsonb not null default '{}'::jsonb
);
create index sessions_owner_idx on public.sessions(owner_id);

create table public.laps (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.sessions(id) on delete cascade,
  lap_number int not null,
  lap_time_s numeric not null,
  is_valid boolean not null default true,
  sector_times_s numeric[],
  unique (session_id, lap_number)
);
create index laps_session_idx on public.laps(session_id);

alter table public.sessions
  add constraint sessions_best_lap_fk foreign key (best_lap_id)
  references public.laps(id) on delete set null;

create table public.samples (
  lap_id uuid not null references public.laps(id) on delete cascade,
  i int not null,
  t real not null,
  dist real not null,
  x real, y real,
  lat double precision, lon double precision,
  speed real not null,
  throttle real,
  brake real,
  gear smallint,
  rpm real not null,
  acc_lat real not null,
  acc_long real not null,
  steering real,
  lean real,
  primary key (lap_id, i)
);

create table public.braking_zones (
  id uuid primary key default gen_random_uuid(),
  lap_id uuid not null references public.laps(id) on delete cascade,
  zone_index int not null,
  start_i int not null,
  end_i int not null,
  start_dist real,
  entry_speed real,
  min_speed real,
  peak_decel real,
  x real, y real,
  unique (lap_id, zone_index)
);
create index braking_zones_lap_idx on public.braking_zones(lap_id);

create table public.corners (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.sessions(id) on delete cascade,
  corner_index int not null,
  name text,
  apex_x real, apex_y real,
  start_dist real, end_dist real,
  unique (session_id, corner_index)
);
create index corners_session_idx on public.corners(session_id);

-- RLS helpers: security definer so policies don't recurse through RLS on sessions.
create function public.owns_session(sid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.sessions s where s.id = sid and s.owner_id = (select auth.uid()));
$$;
create function public.owns_lap(lid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.laps l join public.sessions s on s.id = l.session_id
                 where l.id = lid and s.owner_id = (select auth.uid()));
$$;
revoke all on function public.owns_session(uuid), public.owns_lap(uuid) from public, anon;
grant execute on function public.owns_session(uuid), public.owns_lap(uuid) to authenticated;

alter table public.devices enable row level security;
alter table public.sessions enable row level security;
alter table public.laps enable row level security;
alter table public.samples enable row level security;
alter table public.braking_zones enable row level security;
alter table public.corners enable row level security;

create policy devices_read on public.devices for select to authenticated using (true);

create policy sessions_owner on public.sessions for all to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
create policy laps_owner on public.laps for all to authenticated
  using (public.owns_session(session_id)) with check (public.owns_session(session_id));
create policy samples_owner on public.samples for all to authenticated
  using (public.owns_lap(lap_id)) with check (public.owns_lap(lap_id));
create policy braking_zones_owner on public.braking_zones for all to authenticated
  using (public.owns_lap(lap_id)) with check (public.owns_lap(lap_id));
create policy corners_owner on public.corners for all to authenticated
  using (public.owns_session(session_id)) with check (public.owns_session(session_id));

-- Grants: nothing for anon; devices read-only.
revoke all on all tables in schema public from anon;
grant select on public.devices to authenticated;
grant select, insert, update, delete on public.sessions, public.laps, public.samples,
  public.braking_zones, public.corners to authenticated;

-- Derived view; security_invoker so RLS on samples/laps applies.
create view public.lap_summary with (security_invoker = true) as
select l.id as lap_id, l.session_id, l.lap_number, l.lap_time_s,
       max(s.speed) as max_speed, min(s.speed) as min_speed, avg(s.speed) as avg_speed,
       -min(s.acc_long) as max_brake_decel,
       100.0 * avg((s.throttle >= 0.95)::int) as full_throttle_pct
from public.laps l left join public.samples s on s.lap_id = l.id
group by l.id;
grant select on public.lap_summary to authenticated;

insert into public.devices (kind, name, vehicle_type) values
  ('lmu', 'Le Mans Ultimate', 'car'),
  ('aim_xrk', 'Triumph Street Triple (AIM)', 'motorcycle');
