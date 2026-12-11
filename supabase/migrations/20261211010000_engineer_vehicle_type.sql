-- Engineer functions use the EFFECTIVE vehicle type (owner: dev-engineer). Needs 20261211009000_session_vehicle_type.
-- An AIM logger can sit on a bike, a kart or a car: effective type = coalesce(sessions.vehicle_type, devices.vehicle_type).
-- Lean (derived from lateral g in the AIM parser) is only reported for motorcycles, so karts and cars get no lean
-- wording in compare_laps / corner_report / session_engineer_report / get_lap_summary. Same signatures: grants are kept.

create or replace function public.session_vehicle_type(p_session_id uuid) returns text
language sql stable set search_path = '' as $$
  select coalesce(s.vehicle_type, d.vehicle_type)
  from public.sessions s join public.devices d on d.id = s.device_id where s.id = p_session_id;
$$;
revoke all on function public.session_vehicle_type(uuid) from public, anon;
grant execute on function public.session_vehicle_type(uuid) to authenticated, service_role;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'supabase_read_only_user') then
    grant execute on function public.session_vehicle_type(uuid) to supabase_read_only_user;
  end if;
end $$;

create or replace function public.list_sessions() returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'session_id', s.id, 'device', d.kind, 'vehicle_type', coalesce(s.vehicle_type, d.vehicle_type), 'track', s.track,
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
  dev as (select coalesce(s.vehicle_type, d.vehicle_type) as vehicle_type, d.kind from public.sessions s join public.devices d on d.id = s.device_id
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
      case when (select vehicle_type from dev) = 'motorcycle' then round(max(abs(s.lean))::numeric, 1) end as max_lean_deg,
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
           when (select kind from dev) = 'lmu'
           then 'Car log: throttle/brake are pedal positions 0..1.'
           else initcap(coalesce((select vehicle_type from dev), 'vehicle')) || ' log (AIM): braking is inferred from deceleration when there is no brake channel; no lean (not a motorcycle).' end), '$[*] ? (@ != null)'));
$$;

create or replace function public.corner_metrics(p_session_id uuid, p_extra_lap uuid default null)
returns table (lap_id uuid, lap_number int, lap_time_s numeric, is_clean boolean, corner_index int,
               corner_name text, brake_point_m real, entry_speed real, min_speed real, exit_speed real,
               time_in_corner_s real, max_lean_deg real, max_steering real, peak_decel real, drive_point_m real)
language sql stable set search_path = '' as $$
  with c as (
    select co.*, coalesce(lag((co.start_dist + co.end_dist) / 2) over (order by co.corner_index), 0) as prev_mid
    from public.corners co where co.session_id = p_session_id),
  l as (select * from public.laps where session_id = p_session_id or id = p_extra_lap),
  rl as (select public.session_best_lap(p_session_id) as id),
  vt as (select public.session_vehicle_type(p_session_id) as t),  -- lean only means something on a motorcycle
  tr as (select l.id as lap_id, t.* from l, rl, lateral public.lap_trace(l.id, rl.id) t),
  ref_len as (select max(tr.dist) as ref from tr where tr.lap_id = (select id from rl)),
  lenr as (  -- reference lap resolved once (was a per-row session_best_lap() call: 7 s under RLS)
    select l.id as lap_id, (select max(dist) from tr where tr.lap_id = l.id) as len, (select ref from ref_len) as ref
    from l),
  apex as (  -- per lap: slowest point inside the corner window
    select distinct on (tr.lap_id, c.corner_index) tr.lap_id, c.corner_index, tr.i, tr.ndist, tr.speed
    from tr join c on tr.ndist between c.start_dist and c.end_dist
    order by tr.lap_id, c.corner_index, tr.speed, tr.i)
  select l.id, l.lap_number, l.lap_time_s,
    -- clean = valid and within 107% of the best valid lap (drops standing starts, spins, pit laps)
    (l.is_valid and l.lap_time_s <= 1.07 * (select min(l2.lap_time_s) from l l2 where l2.is_valid and l2.session_id = p_session_id)),
    c.corner_index, c.name,
    -- first braking zone starting between the previous corner's middle and this corner's apex
    (select (bz.start_dist * lr.ref / nullif(lr.len, 0))::real from public.braking_zones bz
      where bz.lap_id = l.id
        and bz.start_dist * lr.ref / nullif(lr.len, 0) between greatest(c.prev_mid, a.ndist - 400) and a.ndist
      order by bz.start_i limit 1),
    (select tr.speed from tr where tr.lap_id = l.id and tr.ndist >= c.start_dist order by tr.i limit 1),
    a.speed,
    (select tr.speed from tr where tr.lap_id = l.id and tr.ndist >= c.end_dist order by tr.i limit 1),
    (public.time_at_ndist(l.id, c.end_dist::real, (select id from rl)) - public.time_at_ndist(l.id, c.start_dist::real, (select id from rl)))::real,
    case when vt.t = 'motorcycle' then (select max(abs(tr.lean)) from tr where tr.lap_id = l.id and tr.ndist between c.start_dist and c.end_dist) end,
    (select max(abs(tr.steering)) from tr where tr.lap_id = l.id and tr.ndist between c.start_dist and c.end_dist),
    (select -min(tr.acc_long) from tr where tr.lap_id = l.id and tr.ndist between greatest(c.prev_mid, a.ndist - 400) and a.ndist),
    -- throttle pickup after apex: throttle >= 0.5 (car) or acc_long > 1 m/s^2 (bike, no throttle channel)
    (select tr.ndist from tr where tr.lap_id = l.id and tr.i >= a.i
       and coalesce(tr.throttle >= 0.5, tr.acc_long > 1.0) order by tr.i limit 1)
  from l cross join c cross join rl cross join vt
  join lenr lr on lr.lap_id = l.id
  join apex a on a.lap_id = l.id and a.corner_index = c.corner_index;
$$;

create or replace function public.session_engineer_report(p_session_id uuid) returns jsonb
language sql stable set search_path = '' as $$
  with ses as (
    select s.id, s.track, s.vehicle, s.source_file, d.kind as device, coalesce(s.vehicle_type, d.vehicle_type) as vehicle_type
    from public.sessions s join public.devices d on d.id = s.device_id where s.id = p_session_id),
  lp as (select l.id, l.lap_number, l.lap_time_s, l.is_valid from public.laps l where l.session_id = p_session_id),
  best as (select id, lap_number, lap_time_s from lp where is_valid order by lap_time_s, lap_number limit 1),
  cm as materialized (select * from public.corner_metrics(p_session_id)),
  clean as (select * from cm where is_clean),
  ref as (select cm.* from cm join best on best.id = cm.lap_id),
  fast as (select distinct on (corner_index) * from clean order by corner_index, time_in_corner_s, lap_number),
  st as (
    select corner_index,
      stddev_samp(brake_point_m) as bp_sd, max(brake_point_m) - min(brake_point_m) as bp_range,
      avg(peak_decel) / 9.80665 as decel_g_avg, max(peak_decel) / 9.80665 as decel_g_max,
      stddev_samp(min_speed) * 3.6 as vmin_sd_kmh, stddev_samp(exit_speed) * 3.6 as vexit_sd_kmh,
      avg(max_lean_deg) as lean_avg, stddev_samp(max_lean_deg) as lean_sd, max(max_lean_deg) as lean_max,
      count(*) as laps
    from clean group by corner_index),
  c as (
    select r.corner_index, r.corner_name, f.lap_number as fastest_lap,
      greatest(r.time_in_corner_s - f.time_in_corner_s, 0) as gain,
      r.time_in_corner_s as t_best, r.brake_point_m as bp, r.entry_speed * 3.6 as vin, r.min_speed * 3.6 as vmin,
      r.exit_speed * 3.6 as vout, r.drive_point_m as drive, r.max_lean_deg as lean, r.peak_decel / 9.80665 as decel_g,
      f.brake_point_m - r.brake_point_m as d_bp, (f.min_speed - r.min_speed) * 3.6 as d_vmin,
      (f.exit_speed - r.exit_speed) * 3.6 as d_vout, f.drive_point_m - r.drive_point_m as d_drive,
      f.max_lean_deg - r.max_lean_deg as d_lean, st.bp_sd, st.bp_range, st.decel_g_avg, st.decel_g_max,
      st.vmin_sd_kmh, st.vexit_sd_kmh, st.lean_avg, st.lean_sd, st.lean_max, st.laps
    from ref r join fast f using (corner_index) join st using (corner_index)),
  cj as (
    select c.*,
      case when gain >= 0.03 and fastest_lap <> (select lap_number from best) then
        corner_name || ': ' || concat_ws(', ',
          case when d_bp > 3 then 'brake ' || round(d_bp::numeric) || ' m later'
               when d_bp < -3 then 'brake ' || round(-d_bp::numeric) || ' m earlier' end,
          case when d_vmin > 1 then 'carry +' || round(d_vmin::numeric) || ' km/h to the apex' end,
          case when d_vout > 1 then 'exit +' || round(d_vout::numeric) || ' km/h' end,
          case when d_drive < -5 then 'pick up the throttle ' || round(-d_drive::numeric) || ' m earlier' end,
          case when d_lean > 2 then 'use +' || round(d_lean::numeric) || ' deg lean' end,
          case when abs(coalesce(d_bp, 0)) <= 3 and coalesce(d_vmin, 0) <= 1 and coalesce(d_vout, 0) <= 1
               then 'same brake point and speeds, so a tidier line' end)
        || ', like lap ' || fastest_lap || ' (' || to_char(gain, 'FM0.000') || ' s).'
      end as suggestion,
      concat_ws(' ',
        case when bp_sd > 10 then 'Brake point spreads +-' || round(bp_sd::numeric) || ' m: pick a fixed marker.' end,
        case when vmin_sd_kmh > 4 then 'Apex speed varies +-' || round(vmin_sd_kmh::numeric) || ' km/h.' end,
        case when lean_sd > 3 then 'Lean varies +-' || round(lean_sd::numeric) || ' deg.' end) as consistency_note
    from c),
  lapstats as (
    select count(*) filter (where is_valid) as valid_laps,
      stddev_samp(lap_time_s) filter (where is_valid and lap_time_s <= 1.07 * (select lap_time_s from best)) as sd,
      count(*) filter (where is_valid and lap_time_s <= 1.07 * (select lap_time_s from best)) as clean_laps
    from lp),
  tot as (select coalesce(sum(gain), 0) as gain from cj),
  top3 as (select corner_name, gain from cj where gain >= 0.03 order by gain desc limit 3),
  incons as (select corner_name, bp_sd from cj where bp_sd > 10 order by bp_sd desc limit 1)
  select jsonb_build_object(
    'session', (select jsonb_build_object('session_id', id, 'track', track, 'vehicle', vehicle,
                  'device', device, 'vehicle_type', vehicle_type, 'source_file', source_file) from ses),
    'best_lap', (select jsonb_build_object('lap_number', lap_number, 'lap_time_s', lap_time_s) from best),
    'ideal_lap', case when (select id from best) is null then null else jsonb_build_object(
        'ideal_lap_time_s', round((select lap_time_s from best) - (select gain from tot)::numeric, 3),
        'gain_s', round((select gain from tot)::numeric, 3),
        'method', 'best lap minus, per corner, the time the fastest clean lap was quicker through that corner') end,
    'consistency', jsonb_build_object(
        'valid_laps', (select valid_laps from lapstats), 'clean_laps', (select clean_laps from lapstats),
        'lap_time_stddev_s', (select round(sd, 3) from lapstats)),
    'laps', coalesce((select jsonb_agg(jsonb_build_object(
        'lap_number', lap_number, 'lap_time_s', lap_time_s, 'is_valid', is_valid,
        'is_clean', is_valid and lap_time_s <= 1.07 * (select lap_time_s from best),
        'delta_to_best_s', round(lap_time_s - (select lap_time_s from best), 3)) order by lap_number) from lp), '[]'::jsonb),
    'corners', coalesce((select jsonb_agg(jsonb_build_object(
        'corner_index', corner_index, 'corner', corner_name, 'gain_s', round(gain::numeric, 3),
        'fastest_lap', fastest_lap, 'time_in_corner_s', round(t_best::numeric, 2),
        'brake_point_m', round(bp::numeric), 'entry_speed_kmh', round(vin::numeric, 1),
        'min_speed_kmh', round(vmin::numeric, 1), 'exit_speed_kmh', round(vout::numeric, 1),
        'drive_point_m', round(drive::numeric), 'peak_decel_g', round(decel_g::numeric, 2),
        'max_lean_deg', round(lean::numeric, 1),
        'vs_fastest', jsonb_build_object('brake_later_m', round(d_bp::numeric), 'min_speed_kmh', round(d_vmin::numeric, 1),
            'exit_speed_kmh', round(d_vout::numeric, 1), 'drive_point_m', round(d_drive::numeric),
            'lean_deg', round(d_lean::numeric, 1)),
        'braking', jsonb_build_object('brake_point_sd_m', round(bp_sd::numeric, 1), 'brake_point_range_m', round(bp_range::numeric),
            'peak_decel_g_avg', round(decel_g_avg::numeric, 2), 'peak_decel_g_max', round(decel_g_max::numeric, 2)),
        'min_speed_sd_kmh', round(vmin_sd_kmh::numeric, 1), 'exit_speed_sd_kmh', round(vexit_sd_kmh::numeric, 1),
        'lean', case when lean_avg is null then null else jsonb_build_object('avg_deg', round(lean_avg::numeric, 1),
            'sd_deg', round(lean_sd::numeric, 1), 'max_deg', round(lean_max::numeric, 1)) end,
        'laps_compared', laps, 'suggestion', suggestion, 'consistency_note', nullif(consistency_note, ''))
        order by gain desc, corner_index) from cj), '[]'::jsonb),
    'suggestions', coalesce((select jsonb_agg(suggestion order by gain desc) from cj where suggestion is not null), '[]'::jsonb),
    'summary', jsonb_path_query_array(jsonb_build_array(
      case when (select id from best) is null
           then 'No complete valid lap in this session: no lap times or ideal lap, only partial-lap data.'
           else 'Best lap ' || (select lap_number from best) || ': ' || to_char((select lap_time_s from best), 'FM990.000') || ' s; ideal lap '
                || to_char((select lap_time_s from best) - (select gain from tot)::numeric, 'FM990.000') || ' s (' || to_char((select gain from tot), 'FM0.000')
                || ' s on the table across ' || (select count(*) from cj) || ' corners).' end,
      case when (select clean_laps from lapstats) >= 2 then
        (select clean_laps from lapstats) || ' clean laps, lap-time spread +-' || to_char((select sd from lapstats), 'FM0.000') || ' s.' end,
      case when exists (select 1 from top3) then
        'Biggest gains: ' || (select string_agg(corner_name || ' ' || to_char(gain, 'FM0.000') || ' s', ', ' order by gain desc) from top3) || '.' end,
      case when exists (select 1 from incons) then
        'Least consistent braking: ' || (select corner_name || ' (+-' || round(bp_sd::numeric) || ' m)' from incons) || '.' end,
      case when (select vehicle_type from ses) = 'motorcycle' then
        'Bike log: braking inferred from deceleration, lean from lateral g; max lean ' ||
        coalesce((select round(max(lean_max)::numeric, 1)::text from cj), 'n/a') || ' deg.'
      when exists (select 1 from cj) then (select initcap(vehicle_type) from ses) || ' log: average peak braking ' || (select round(avg(decel_g_avg)::numeric, 2) from cj) || ' g in the braking zones.' end),
      '$[*] ? (@ != null)'));
$$;

-- Guard: different sessions must also share the effective vehicle type (AIM kart vs AIM bike is refused).
create or replace function public.compare_laps(p_lap_a uuid, p_lap_b uuid) returns jsonb
language plpgsql stable set search_path = '' as $$
declare a record; b record; r jsonb;
begin
  select l.id, l.session_id, s.track, d.kind, coalesce(s.vehicle_type, d.vehicle_type) as vt into a from public.laps l
    join public.sessions s on s.id = l.session_id join public.devices d on d.id = s.device_id where l.id = p_lap_a;
  select l.id, l.session_id, s.track, d.kind, coalesce(s.vehicle_type, d.vehicle_type) as vt into b from public.laps l
    join public.sessions s on s.id = l.session_id join public.devices d on d.id = s.device_id where l.id = p_lap_b;
  if a.id is null or b.id is null then
    raise exception 'compare_laps: lap % not found (or not yours). Use get_lap_summary / list_sessions to get valid lap ids.',
      case when a.id is null then coalesce(p_lap_a::text, 'A (null)') else coalesce(p_lap_b::text, 'B (null)') end;
  end if;
  if a.session_id <> b.session_id and (a.kind <> b.kind or a.vt is distinct from b.vt or lower(a.track) <> lower(b.track)) then
    return jsonb_build_object('error', format(
      'Cannot compare: lap A is %s (%s) at %s, lap B is %s (%s) at %s. Laps from different sessions must be the same track, device kind and vehicle type.',
      a.kind, a.vt, a.track, b.kind, b.vt, b.track));
  end if;
  r := public.compare_laps_unchecked(p_lap_a, p_lap_b);
  if a.session_id <> b.session_id then
    r := r || jsonb_build_object('note', 'Cross-session comparison: corners and distances are those of lap A''s session.');
  end if;
  return r;
end $$;
