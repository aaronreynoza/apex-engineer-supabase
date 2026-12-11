-- Best lap = fastest VALID lap only; null when a session has none (lmu-imola-2026-02-16 has only partial laps,
-- and was reporting a 65 s "best lap"). Signatures unchanged, so create or replace is enough.
-- After applying: select public.compute_session_analysis(id) from public.sessions;

-- Reference lap for distance alignment and corner detection (internal): fastest valid lap, else the longest lap.
create or replace function public.session_best_lap(p_session_id uuid) returns uuid
language sql stable set search_path = '' as $$
  select coalesce(
    (select l.id from public.laps l join public.sessions s on s.id = l.session_id
      where s.id = p_session_id and l.id = s.best_lap_id and l.is_valid),
    (select l.id from public.laps l where l.session_id = p_session_id and l.is_valid
      order by l.lap_time_s asc limit 1),
    (select l.id from public.laps l where l.session_id = p_session_id
      order by (select max(s.i) from public.samples s where s.lap_id = l.id) desc nulls last limit 1));
$$;

-- best_lap_id: fastest valid lap or null. Clears a previously stored invalid best lap.
create or replace function public.compute_session_analysis(p_session_id uuid) returns jsonb
language plpgsql set search_path = '' as $$
declare z int := 0; c int; r record;
begin
  update public.sessions s set best_lap_id = (
      select l.id from public.laps l where l.session_id = s.id and l.is_valid
      order by l.lap_time_s asc limit 1)
  where s.id = p_session_id;
  for r in select id from public.laps where session_id = p_session_id loop
    z := z + public.compute_braking_zones(r.id);
  end loop;
  c := public.compute_corners(p_session_id);
  return jsonb_build_object('session_id', p_session_id, 'braking_zones', z, 'corners', c);
end $$;

create or replace function public.list_sessions() returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'session_id', s.id, 'device', d.kind, 'vehicle_type', d.vehicle_type, 'track', s.track,
    'vehicle', s.vehicle, 'driver', s.driver, 'started_at', s.started_at, 'lap_count', s.lap_count,
    'valid_laps', (select count(*) from public.laps v where v.session_id = s.id and v.is_valid),
    'best_lap_number', bl.lap_number, 'best_lap_time_s', bl.lap_time_s,
    'source_file', s.source_file) order by s.started_at desc nulls last), '[]'::jsonb)
  from public.sessions s
  join public.devices d on d.id = s.device_id
  left join lateral (select l.lap_number, l.lap_time_s from public.laps l
                     where l.session_id = s.id and l.is_valid order by l.lap_time_s limit 1) bl on true;
$$;

create or replace function public.get_lap_summary(p_session_id uuid, p_lap_number int default null)
returns jsonb language sql stable set search_path = '' as $$
  with best as (select min(lap_time_s) as lap_time_s from public.laps
                where session_id = p_session_id and is_valid),
  dev as (select d.vehicle_type from public.sessions s join public.devices d on d.id = s.device_id
          where s.id = p_session_id),
  per as (
    select l.lap_number, l.lap_time_s, l.is_valid,
      round(l.lap_time_s - (select lap_time_s from best), 3) as delta_to_best_s,
      round((max(s.speed) * 3.6)::numeric, 1) as max_speed_kmh,
      round((min(s.speed) * 3.6)::numeric, 1) as min_speed_kmh,
      round((avg(s.speed) * 3.6)::numeric, 1) as avg_speed_kmh,
      round((-min(s.acc_long) / 9.80665)::numeric, 2) as max_brake_g,
      round((max(abs(s.acc_lat)) / 9.80665)::numeric, 2) as max_lateral_g,
      round((100.0 * avg((s.throttle >= 0.95)::int))::numeric, 1) as full_throttle_pct,
      round(max(abs(s.lean))::numeric, 1) as max_lean_deg,
      (select count(*) from public.braking_zones bz where bz.lap_id = l.id) as braking_zones
    from public.laps l left join public.samples s on s.lap_id = l.id
    where l.session_id = p_session_id and (p_lap_number is null or l.lap_number = p_lap_number)
    group by l.id)
  select jsonb_build_object(
    'session_id', p_session_id,
    'vehicle_type', (select vehicle_type from dev),
    'best_lap_time_s', (select lap_time_s from best),
    'laps', coalesce((select jsonb_agg(to_jsonb(per) order by lap_number) from per), '[]'::jsonb),
    'notes', jsonb_path_query_array(jsonb_build_array(
      'delta_to_best_s > 0 means slower than the best valid lap.',
      'is_valid=false marks out/in laps or partial laps: exclude them from pace comparisons.',
      case when (select lap_time_s from best) is null
           then 'This session has NO complete valid lap: no lap times or pace conclusions, only partial-lap observations.' end,
      case when (select vehicle_type from dev) = 'motorcycle'
           then 'Motorcycle log: no throttle/brake channels; braking is inferred from deceleration, lean from lateral g.'
           else 'Car log: throttle/brake are pedal positions 0..1.' end), '$[*] ? (@ != null)'));
$$;

-- Clear stored invalid best laps now (compute_session_analysis also does it on the next run).
update public.sessions s set best_lap_id = null
where best_lap_id is not null
  and not exists (select 1 from public.laps l where l.id = s.best_lap_id and l.is_valid);
