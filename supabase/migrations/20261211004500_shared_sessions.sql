-- DATAMODEL v1.4: sessions.is_shared. Shared sessions are READABLE by every authenticated user;
-- writes stay owner-only (the existing "for all" owner policies are the only write paths).
alter table public.sessions add column is_shared boolean not null default false;
-- ALLOWLIST backfill: only the four demo sessions are shared; every other row stays private (default false).
update public.sessions set is_shared = true
where source_file in ('lmu-imola-2026-02-16.duckdb', 'lmu-imola-2026-04-13.duckdb',
                      'aim-streettriple-jb-0056.xrk', 'aim-streettriple-jb-0058.xrk');

create function public.session_is_shared(sid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.sessions s where s.id = sid and s.is_shared);
$$;
create function public.lap_in_shared_session(lid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.laps l join public.sessions s on s.id = l.session_id
                 where l.id = lid and s.is_shared);
$$;
revoke all on function public.session_is_shared(uuid), public.lap_in_shared_session(uuid) from public, anon;
grant execute on function public.session_is_shared(uuid), public.lap_in_shared_session(uuid) to authenticated;

create policy sessions_shared_read on public.sessions for select to authenticated using (is_shared);
create policy laps_shared_read on public.laps for select to authenticated
  using (public.session_is_shared(session_id));
create policy samples_shared_read on public.samples for select to authenticated
  using (public.lap_in_shared_session(lap_id));
create policy braking_zones_shared_read on public.braking_zones for select to authenticated
  using (public.lap_in_shared_session(lap_id));
create policy corners_shared_read on public.corners for select to authenticated
  using (public.session_is_shared(session_id));
