-- Race-engineer fixes on top of 20261211001000_engineer.sql (already applied remotely; not edited).
-- 1. Braking zone needs >= 4 samples at 10 Hz (end_i - start_i >= 3 = 0.3 s), matching duration_s.
-- 2. compare_laps validates inputs: both laps visible; cross-session only for same track + device kind;
--    cross-session corner metrics are computed against lap A's session corners.
-- Drops and recreates every engineer function so it applies on top of any earlier version of 001000.
-- After applying: re-run compute_session_analysis for each session (or re-run loader/load.py).

drop function if exists public.corner_report(uuid, int);
drop function if exists public.compare_laps(uuid, int, int);
drop function if exists public.compare_laps(uuid, uuid);
drop function if exists public.compare_laps_unchecked(uuid, uuid);
drop function if exists public.find_braking_zones(uuid, uuid);
drop function if exists public.lap_delta(uuid, uuid, real);
drop function if exists public.get_lap_summary(uuid, int);
drop function if exists public.list_sessions();
drop function if exists public.corner_metrics(uuid);
drop function if exists public.corner_metrics(uuid, uuid);
drop function if exists public.compute_session_analysis(uuid);
drop function if exists public.compute_corners(uuid);
drop function if exists public.compute_braking_zones(uuid);
drop function if exists public.time_at_ndist(uuid, real);
drop function if exists public.time_at_ndist(uuid, real, uuid);
drop function if exists public.lap_trace(uuid);
drop function if exists public.lap_trace(uuid, uuid);
drop function if exists public.lap_scale(uuid);
drop function if exists public.lap_scale(uuid, uuid);
drop function if exists public.session_best_lap(uuid);

-- ---------------------------------------------------------------- helpers

-- Best lap of a session: sessions.best_lap_id, else fastest valid lap, else fastest lap.
create or replace function public.session_best_lap(p_session_id uuid) returns uuid
language sql stable set search_path = '' as $$
  select coalesce(
    (select s.best_lap_id from public.sessions s where s.id = p_session_id),
    (select l.id from public.laps l where l.session_id = p_session_id
      order by l.is_valid desc, l.lap_time_s asc limit 1));
$$;

-- Samples of one lap with distance normalised to the session's best-lap length (ndist), so laps line up.
-- Scale factor lap -> best-lap distance (best_len / lap_len). plpgsql + single-row index lookups on
-- samples(lap_id, i) on purpose: inlined SQL versions re-evaluated subqueries per row under RLS.
-- p_ref_lap: lap whose length defines ndist (default: this lap's session best lap).
create or replace function public.lap_scale(p_lap_id uuid, p_ref_lap uuid default null) returns real
language plpgsql stable set search_path = '' as $$
declare v_best uuid := p_ref_lap; v_len real; v_ref real;
begin
  if v_best is null then
    select public.session_best_lap(l.session_id) into v_best from public.laps l where l.id = p_lap_id;
  end if;
  select s.dist into v_len from public.samples s where s.lap_id = p_lap_id order by s.i desc limit 1;
  select s.dist into v_ref from public.samples s where s.lap_id = v_best order by s.i desc limit 1;
  return coalesce(v_ref / nullif(v_len, 0), 1.0);
end $$;

-- Samples of one lap with distance normalised to the session's best-lap length (ndist), so laps line up.
create or replace function public.lap_trace(p_lap_id uuid, p_ref_lap uuid default null)
returns table (i int, t real, dist real, ndist real, x real, y real, speed real, throttle real, brake real,
               gear smallint, acc_lat real, acc_long real, steering real, lean real)
language plpgsql stable set search_path = '' as $$
declare k real := public.lap_scale(p_lap_id, p_ref_lap);
begin
  return query
  select s.i, s.t, s.dist, (s.dist * k)::real, s.x, s.y, s.speed, s.throttle,
         s.brake, s.gear, s.acc_lat, s.acc_long, s.steering, s.lean
  from public.samples s where s.lap_id = p_lap_id order by s.i;
end $$;

-- Lap time (s) at a normalised distance, linearly interpolated between the two bracketing samples.
create or replace function public.time_at_ndist(p_lap_id uuid, p_ndist real, p_ref_lap uuid default null) returns real
language plpgsql stable set search_path = '' as $$
declare d real := p_ndist / public.lap_scale(p_lap_id, p_ref_lap); i0 int; t0 real; d0 real; t1 real; d1 real;
begin
  select s.i, s.t, s.dist into i0, t0, d0 from public.samples s
   where s.lap_id = p_lap_id and s.dist <= d order by s.i desc limit 1;
  if i0 is null then return 0; end if;
  select s.t, s.dist into t1, d1 from public.samples s where s.lap_id = p_lap_id and s.i = i0 + 1;
  if t1 is null or d1 <= d0 then return t0; end if;
  return t0 + (t1 - t0) * (d - d0) / (d1 - d0);
end $$;

-- ---------------------------------------------------------------- analysis (writes derived tables)

-- Braking zones for one lap. Zone = brake > 0.1 for >= 0.3 s (>= 4 samples, duration_s = (end_i-start_i)*0.1); when brake is null (AIM bike) the
-- smoothed acc_long < -3 m/s^2 for >= 0.3 s. min_speed is the minimum within the zone + 2 s after
-- (trail-braking / apex usually follows brake release).
create or replace function public.compute_braking_zones(p_lap_id uuid) returns int
language plpgsql set search_path = '' as $$
declare n int;
begin
  delete from public.braking_zones where lap_id = p_lap_id;
  with s as (
    select i, dist, x, y, speed, acc_long,
           coalesce(brake > 0.1,
                    avg(acc_long) over (order by i rows between 2 preceding and 2 following) < -3.0) as braking
    from public.samples where lap_id = p_lap_id),
  isl as (
    select i, i - row_number() over (order by i) as grp from s where braking),
  zones as (
    select min(i) as start_i, max(i) as end_i from isl group by grp having max(i) - min(i) >= 3)  -- >= 4 samples = 0.3 s at 10 Hz
  insert into public.braking_zones (lap_id, zone_index, start_i, end_i, start_dist, entry_speed, min_speed,
                                    peak_decel, x, y)
  select p_lap_id, row_number() over (order by z.start_i), z.start_i, z.end_i, st.dist, st.speed,
         (select min(s2.speed) from s s2 where s2.i between z.start_i and z.end_i + 20),
         (select -min(s3.acc_long) from s s3 where s3.i between z.start_i and z.end_i),
         st.x, st.y
  from zones z join s st on st.i = z.start_i;
  get diagnostics n = row_count;
  return n;
end $$;

-- Corners detected from the best lap: local minima of smoothed speed (+-1.5 s window) with a real
-- slowdown before (>= 3 m/s from the max of the previous 6 s) and a pickup after (>= 2 m/s).
-- start_dist / end_dist = fastest point before / after the apex, bounded by the neighbouring apexes.
create or replace function public.compute_corners(p_session_id uuid) returns int
language plpgsql set search_path = '' as $$
declare best uuid := public.session_best_lap(p_session_id); n int;
begin
  delete from public.corners where session_id = p_session_id;
  if best is null then return 0; end if;
  create temp table _tr on commit drop as
    select i, ndist, x, y,
           avg(speed) over (order by i rows between 2 preceding and 2 following) as v
    from public.lap_trace(best);
  create temp table _apex on commit drop as
  with w as (
    select i, ndist, x, y, v,
           min(v) over (order by i rows between 15 preceding and 15 following) as vmin,
           max(v) over (order by i rows between 60 preceding and current row) as vmax_before,
           max(v) over (order by i rows between current row and 60 following) as vmax_after
    from _tr),
  cand as (
    select *, case when i - lag(i) over (order by i) > 15 then 1 else 0 end as brk
    from w where v = vmin and vmax_before - v >= 3.0 and vmax_after - v >= 2.0),
  grp as (select *, sum(brk) over (order by i) as g from cand)
  select distinct on (g) i, ndist, x, y, v from grp order by g, v, i;

  with a as (
    select i, ndist, x, y, row_number() over (order by i) as k,
           coalesce(lag(i) over (order by i), -1) as prev_i,
           coalesce(lead(i) over (order by i), 1000000) as next_i
    from _apex),
  b as (
    select a.*,
      (select t.ndist from _tr t where t.i > greatest(a.prev_i, a.i - 60) and t.i <= a.i
       order by t.v desc, t.i limit 1) as start_dist,
      (select t.ndist from _tr t where t.i >= a.i and t.i < least(a.next_i, a.i + 60)
       order by t.v desc, t.i limit 1) as end_dist
    from a)
  insert into public.corners (session_id, corner_index, name, apex_x, apex_y, start_dist, end_dist)
  select p_session_id, k, 'T' || k, x, y, start_dist, end_dist from b;
  get diagnostics n = row_count;
  drop table if exists _tr; drop table if exists _apex;
  return n;
end $$;

-- Run after loading a session. Sets best_lap_id if missing, (re)computes braking zones and corners.
create or replace function public.compute_session_analysis(p_session_id uuid) returns jsonb
language plpgsql set search_path = '' as $$
declare z int := 0; c int; r record;
begin
  update public.sessions s set best_lap_id = (
      select l.id from public.laps l where l.session_id = s.id
      order by l.is_valid desc, l.lap_time_s asc limit 1)
  where s.id = p_session_id and s.best_lap_id is null;
  for r in select id from public.laps where session_id = p_session_id loop
    z := z + public.compute_braking_zones(r.id);
  end loop;
  c := public.compute_corners(p_session_id);
  return jsonb_build_object('session_id', p_session_id, 'braking_zones', z, 'corners', c);
end $$;

-- ---------------------------------------------------------------- per-lap metrics used by the tools

-- One row per (lap, corner). is_clean = valid lap within 107% of the best (used for stats).
-- One row per (lap, corner): brake point, min/exit speed, time in corner, lean/steering, throttle pickup.
-- p_extra_lap: a lap from another session (same track/device) to measure against these corners.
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
  tr as (select l.id as lap_id, t.* from l, rl, lateral public.lap_trace(l.id, rl.id) t),
  lenr as (
    select l.id as lap_id,
           (select max(dist) from tr where tr.lap_id = l.id) as len,
           (select max(dist) from tr where tr.lap_id = public.session_best_lap(p_session_id)) as ref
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
    (select max(abs(tr.lean)) from tr where tr.lap_id = l.id and tr.ndist between c.start_dist and c.end_dist),
    (select max(abs(tr.steering)) from tr where tr.lap_id = l.id and tr.ndist between c.start_dist and c.end_dist),
    (select -min(tr.acc_long) from tr where tr.lap_id = l.id and tr.ndist between greatest(c.prev_mid, a.ndist - 400) and a.ndist),
    -- throttle pickup after apex: throttle >= 0.5 (car) or acc_long > 1 m/s^2 (bike, no throttle channel)
    (select tr.ndist from tr where tr.lap_id = l.id and tr.i >= a.i
       and coalesce(tr.throttle >= 0.5, tr.acc_long > 1.0) order by tr.i limit 1)
  from l cross join c cross join rl
  join lenr lr on lr.lap_id = l.id
  join apex a on a.lap_id = l.id and a.corner_index = c.corner_index;
$$;

-- ---------------------------------------------------------------- MCP tools (read-only)

create or replace function public.list_sessions() returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'session_id', s.id, 'device', d.kind, 'vehicle_type', d.vehicle_type, 'track', s.track,
    'vehicle', s.vehicle, 'driver', s.driver, 'started_at', s.started_at, 'lap_count', s.lap_count,
    'best_lap_number', bl.lap_number, 'best_lap_time_s', bl.lap_time_s,
    'source_file', s.source_file) order by s.started_at desc nulls last), '[]'::jsonb)
  from public.sessions s
  join public.devices d on d.id = s.device_id
  left join public.laps bl on bl.id = public.session_best_lap(s.id);
$$;

create or replace function public.get_lap_summary(p_session_id uuid, p_lap_number int default null)
returns jsonb language sql stable set search_path = '' as $$
  with best as (select lap_time_s from public.laps where id = public.session_best_lap(p_session_id)),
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
    'notes', jsonb_build_array(
      'delta_to_best_s > 0 means slower than the best lap.',
      'is_valid=false marks out/in laps or partial laps: exclude them from pace comparisons.',
      case when (select vehicle_type from dev) = 'motorcycle'
           then 'Motorcycle log: no throttle/brake channels; braking is inferred from deceleration, lean from lateral g.'
           else 'Car log: throttle/brake are pedal positions 0..1.' end));
$$;

-- Delta trace B vs A along the lap (positive delta_s = lap B behind lap A at that distance).
create or replace function public.lap_delta(p_lap_a uuid, p_lap_b uuid, p_step_m real default 50)
returns jsonb language sql stable set search_path = '' as $$
  with rl as (select public.session_best_lap(l.session_id) as id from public.laps l where l.id = p_lap_a),
  len as (select max(ndist) as m from public.lap_trace(p_lap_a, (select id from rl))),
  d as (select generate_series(0::numeric, (select m from len)::numeric, p_step_m::numeric)::real as dist)
  select coalesce(jsonb_agg(jsonb_build_object('dist_m', round(dist::numeric, 0),
    'delta_s', round((public.time_at_ndist(p_lap_b, dist, (select id from rl)) - public.time_at_ndist(p_lap_a, dist, (select id from rl)))::numeric, 3))
    order by dist), '[]'::jsonb)
  from d;
$$;

create or replace function public.compare_laps_unchecked(p_lap_a uuid, p_lap_b uuid) returns jsonb
language sql stable set search_path = '' as $$
  with la as (select * from public.laps where id = p_lap_a),
  lb as (select * from public.laps where id = p_lap_b),
  cm as (select * from public.corner_metrics((select session_id from la), p_lap_b)),
  pc as (
    select a.corner_index, a.corner_name,
      round((b.time_in_corner_s - a.time_in_corner_s)::numeric, 3) as time_lost_s,
      round((b.brake_point_m - a.brake_point_m)::numeric, 0) as brake_point_diff_m,
      round(((b.min_speed - a.min_speed) * 3.6)::numeric, 1) as min_speed_diff_kmh,
      round(((b.exit_speed - a.exit_speed) * 3.6)::numeric, 1) as exit_speed_diff_kmh,
      round((b.drive_point_m - a.drive_point_m)::numeric, 0) as drive_point_diff_m,
      round((b.max_lean_deg - a.max_lean_deg)::numeric, 1) as lean_diff_deg
    from cm a join cm b on a.corner_index = b.corner_index
    where a.lap_id = p_lap_a and b.lap_id = p_lap_b)
  select jsonb_build_object(
    'lap_a', jsonb_build_object('lap_id', la.id, 'lap_number', la.lap_number, 'lap_time_s', la.lap_time_s),
    'lap_b', jsonb_build_object('lap_id', lb.id, 'lap_number', lb.lap_number, 'lap_time_s', lb.lap_time_s),
    'total_delta_s', round(lb.lap_time_s - la.lap_time_s, 3),
    'convention', 'All diffs are lap B minus lap A. time_lost_s > 0: B slower in that corner. brake_point_diff_m > 0: B braked later. drive_point_diff_m > 0: B got on the power later.',
    'corners', coalesce((select jsonb_agg(to_jsonb(pc) order by corner_index) from pc), '[]'::jsonb),
    'biggest_losses', coalesce((select jsonb_agg(x) from (
        select jsonb_build_object('corner', corner_name, 'time_lost_s', time_lost_s, 'hint',
          concat_ws(' ',
            case when brake_point_diff_m < -5 then 'Braked ' || -brake_point_diff_m || ' m earlier.'
                 when brake_point_diff_m > 5 then 'Braked ' || brake_point_diff_m || ' m later (check if it overshot).' end,
            case when min_speed_diff_kmh < -2 then 'Min speed ' || -min_speed_diff_kmh || ' km/h lower: over-slowed the entry.'
                 when min_speed_diff_kmh > 2 then 'Carried ' || min_speed_diff_kmh || ' km/h more min speed.' end,
            case when exit_speed_diff_kmh < -2 then 'Exit ' || -exit_speed_diff_kmh || ' km/h slower: hurts the next straight.' end,
            case when drive_point_diff_m > 10 then 'Back on the power ' || drive_point_diff_m || ' m later.' end,
            case when lean_diff_deg < -3 then 'Used ' || -lean_diff_deg || ' deg less lean: more lean carries more speed.' end,
            case when abs(coalesce(brake_point_diff_m, 0)) <= 5 and abs(coalesce(min_speed_diff_kmh, 0)) <= 2
                      and coalesce(lean_diff_deg, 0) >= -3
                 then 'Similar brake point and min speed: time lost in the line/rotation mid-corner, compare the racing line on the map.' end)) as x
        from pc where time_lost_s > 0.02 order by time_lost_s desc limit 3) t), '[]'::jsonb),
    'delta_trace', public.lap_delta(p_lap_a, p_lap_b, 100))
  from la, lb;
$$;

-- Validated entry point. Both laps must be visible (RLS); different sessions only on the same track with the
-- same device kind (e.g. two LMU Imola logs), never car vs bike or different tracks.
create or replace function public.compare_laps(p_lap_a uuid, p_lap_b uuid) returns jsonb
language plpgsql stable set search_path = '' as $$
declare a record; b record; r jsonb;
begin
  select l.id, l.session_id, s.track, d.kind into a from public.laps l
    join public.sessions s on s.id = l.session_id join public.devices d on d.id = s.device_id where l.id = p_lap_a;
  select l.id, l.session_id, s.track, d.kind into b from public.laps l
    join public.sessions s on s.id = l.session_id join public.devices d on d.id = s.device_id where l.id = p_lap_b;
  if a.id is null or b.id is null then
    raise exception 'compare_laps: lap % not found (or not yours). Use get_lap_summary / list_sessions to get valid lap ids.',
      case when a.id is null then coalesce(p_lap_a::text, 'A (null)') else coalesce(p_lap_b::text, 'B (null)') end;
  end if;
  if a.session_id <> b.session_id and (a.kind <> b.kind or lower(a.track) <> lower(b.track)) then
    return jsonb_build_object('error', format(
      'Cannot compare: lap A is %s at %s, lap B is %s at %s. Laps from different sessions must be the same track and the same device kind.',
      a.kind, a.track, b.kind, b.track));
  end if;
  r := public.compare_laps_unchecked(p_lap_a, p_lap_b);
  if a.session_id <> b.session_id then
    r := r || jsonb_build_object('note', 'Cross-session comparison: corners and distances are those of lap A''s session.');
  end if;
  return r;
end $$;

-- Convenience overload by lap numbers within one session.
create or replace function public.compare_laps(p_session_id uuid, p_lap_a int, p_lap_b int) returns jsonb
language sql stable set search_path = '' as $$
  select public.compare_laps(
    (select id from public.laps where session_id = p_session_id and lap_number = p_lap_a),
    (select id from public.laps where session_id = p_session_id and lap_number = p_lap_b));
$$;

-- Braking zones of one lap (p_lap_id), or of the session's best lap (p_session_id).
create or replace function public.find_braking_zones(p_session_id uuid default null, p_lap_id uuid default null)
returns jsonb language sql stable set search_path = '' as $$
  with lap as (select id, lap_number from public.laps
               where id = coalesce(p_lap_id, public.session_best_lap(p_session_id))),
  z as (
    select bz.zone_index, round(bz.start_dist::numeric, 0) as brake_point_m,
      round((bz.entry_speed * 3.6)::numeric, 1) as entry_speed_kmh,
      round((bz.min_speed * 3.6)::numeric, 1) as min_speed_kmh,
      round(((bz.entry_speed - bz.min_speed) * 3.6)::numeric, 1) as speed_scrubbed_kmh,
      round((bz.peak_decel / 9.80665)::numeric, 2) as peak_decel_g,
      round(((bz.end_i - bz.start_i) * 0.1)::numeric, 1) as duration_s,
      round(bz.x::numeric, 1) as x, round(bz.y::numeric, 1) as y
    from public.braking_zones bz where bz.lap_id = (select id from lap))
  select jsonb_build_object(
    'lap_id', (select id from lap), 'lap_number', (select lap_number from lap),
    'zones', coalesce((select jsonb_agg(to_jsonb(z) order by zone_index) from z), '[]'::jsonb),
    'notes', 'brake_point_m is distance from the lap start. peak_decel_g near 1.0+ (bike) or 1.5+ (GT3) means the brakes are used hard; low values with long duration_s suggest soft or hesitant braking.');
$$;

-- Per-corner report across all laps: best-lap reference, each lap's numbers, consistency, hints.
create or replace function public.corner_report(p_session_id uuid, p_corner_index int default null)
returns jsonb language sql stable set search_path = '' as $$
  with cm as (select * from public.corner_metrics(p_session_id)
              where p_corner_index is null or corner_index = p_corner_index),
  best as (select public.session_best_lap(p_session_id) as id),
  ref as (select cm.* from cm, best where cm.lap_id = best.id),
  opt as (  -- theoretical best: fastest time per corner across valid laps
    select corner_index, min(time_in_corner_s) as best_time,
           (array_agg(lap_number order by time_in_corner_s))[1] as best_lap_number
    from cm where is_clean group by corner_index),
  rep as (
    select r.corner_index, r.corner_name,
      jsonb_build_object(
        'brake_point_m', round(r.brake_point_m::numeric, 0),
        'entry_speed_kmh', round((r.entry_speed * 3.6)::numeric, 1),
        'min_speed_kmh', round((r.min_speed * 3.6)::numeric, 1),
        'exit_speed_kmh', round((r.exit_speed * 3.6)::numeric, 1),
        'time_in_corner_s', round(r.time_in_corner_s::numeric, 3),
        'peak_decel_g', round((r.peak_decel / 9.80665)::numeric, 2),
        'drive_point_m', round(r.drive_point_m::numeric, 0),
        'max_lean_deg', round(r.max_lean_deg::numeric, 1),
        'max_steering', round(r.max_steering::numeric, 2)) as best_lap,
      (select jsonb_agg(jsonb_build_object(
          'lap_number', c.lap_number,
          'time_vs_best_lap_s', round((c.time_in_corner_s - r.time_in_corner_s)::numeric, 3),
          'brake_point_diff_m', round((c.brake_point_m - r.brake_point_m)::numeric, 0),
          'min_speed_diff_kmh', round(((c.min_speed - r.min_speed) * 3.6)::numeric, 1),
          'exit_speed_diff_kmh', round(((c.exit_speed - r.exit_speed) * 3.6)::numeric, 1)) order by c.lap_number)
       from cm c where c.corner_index = r.corner_index and c.is_clean and c.lap_id <> r.lap_id) as other_laps,
      (select round(stddev_samp(c.brake_point_m)::numeric, 1) from cm c
        where c.corner_index = r.corner_index and c.is_clean) as brake_point_stddev_m,
      (select round((stddev_samp(c.min_speed) * 3.6)::numeric, 1) from cm c
        where c.corner_index = r.corner_index and c.is_clean) as min_speed_stddev_kmh,
      round((r.time_in_corner_s - o.best_time)::numeric, 3) as gain_available_s,
      o.best_lap_number as fastest_through_on_lap
    from ref r join opt o using (corner_index))
  select jsonb_build_object(
    'session_id', p_session_id,
    'best_lap_number', (select lap_number from public.laps where id = (select id from best)),
    'theoretical_gain_s', (select round(sum(gain_available_s), 3) from rep),
    'corners', coalesce((select jsonb_agg(jsonb_build_object(
        'corner_index', corner_index, 'corner', corner_name, 'best_lap', best_lap, 'other_laps', other_laps,
        'brake_point_stddev_m', brake_point_stddev_m, 'min_speed_stddev_kmh', min_speed_stddev_kmh,
        'gain_available_s', gain_available_s, 'fastest_through_on_lap', fastest_through_on_lap,
        'hint', concat_ws(' ',
          case when gain_available_s > 0.05 then 'Lap ' || fastest_through_on_lap || ' was ' || gain_available_s
               || ' s quicker here than the best lap: copy that lap''s line/brake point.' end,
          case when brake_point_stddev_m > 10 then 'Brake point varies by +-' || brake_point_stddev_m
               || ' m lap to lap: pick a fixed marker.' end,
          case when min_speed_stddev_kmh > 3 then 'Min speed inconsistent (+-' || min_speed_stddev_kmh
               || ' km/h): work on a repeatable entry.' end))
        order by corner_index) from rep), '[]'::jsonb),
    'convention', 'Diffs are lap minus best lap. brake_point_diff_m > 0 = braked later. gain_available_s = best lap time in corner minus fastest valid lap through that corner.');
$$;

-- ---------------------------------------------------------------- grants

revoke all on function
  public.session_best_lap(uuid), public.lap_scale(uuid, uuid), public.lap_trace(uuid, uuid), public.time_at_ndist(uuid, real, uuid),
  public.compute_braking_zones(uuid), public.compute_corners(uuid), public.compute_session_analysis(uuid),
  public.corner_metrics(uuid, uuid), public.list_sessions(), public.get_lap_summary(uuid, int),
  public.lap_delta(uuid, uuid, real), public.compare_laps(uuid, uuid), public.compare_laps_unchecked(uuid, uuid), public.compare_laps(uuid, int, int),
  public.find_braking_zones(uuid, uuid), public.corner_report(uuid, int)
from public, anon;
grant execute on function
  public.session_best_lap(uuid), public.lap_scale(uuid, uuid), public.lap_trace(uuid, uuid), public.time_at_ndist(uuid, real, uuid),
  public.compute_braking_zones(uuid), public.compute_corners(uuid), public.compute_session_analysis(uuid),
  public.corner_metrics(uuid, uuid), public.list_sessions(), public.get_lap_summary(uuid, int),
  public.lap_delta(uuid, uuid, real), public.compare_laps(uuid, uuid), public.compare_laps_unchecked(uuid, uuid), public.compare_laps(uuid, int, int),
  public.find_braking_zones(uuid, uuid), public.corner_report(uuid, int)
to authenticated, service_role;

-- The Supabase MCP in read_only mode runs execute_sql as supabase_read_only_user: let it call the
-- read-only tools (not the compute_* writers). Guarded so the migration also runs on plain Postgres.
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'supabase_read_only_user') then
    grant execute on function
      public.session_best_lap(uuid), public.lap_scale(uuid, uuid), public.lap_trace(uuid, uuid), public.time_at_ndist(uuid, real, uuid),
      public.corner_metrics(uuid, uuid), public.list_sessions(), public.get_lap_summary(uuid, int),
      public.lap_delta(uuid, uuid, real), public.compare_laps(uuid, uuid), public.compare_laps_unchecked(uuid, uuid), public.compare_laps(uuid, int, int),
      public.find_braking_zones(uuid, uuid), public.corner_report(uuid, int)
    to supabase_read_only_user;
  end if;
end $$;
