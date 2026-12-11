-- corner_metrics brake point: skip lifts/dabs on the straight (owner: dev-engineer). Same signature: grants are kept.
-- Before: the FIRST braking zone between the previous corner's middle and the apex. On the AIM kart log a small lift
-- early on the straight was taken as the brake point (T4 brake-point spread +-47 m, real one +-2 m). Now: the first zone
-- there that scrubs >= 40% of the biggest scrub in that window. Verified on the 4 real logs: LMU car and Street Triple
-- outputs identical to before (suggestions, summaries, compare hints); kart T4 spread 47 -> 2.2 m.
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
    -- the corner's braking zone: the first zone starting between the previous corner's middle and this corner's
    -- apex that scrubs at least 40% of the biggest scrub there (skips lifts/dabs on the straight, e.g. kart T1)
    (select (z.start_dist * lr.ref / nullif(lr.len, 0))::real from (
        select bz.start_dist, bz.start_i, coalesce(bz.entry_speed - bz.min_speed, 0) as scrub,
               max(coalesce(bz.entry_speed - bz.min_speed, 0)) over () as max_scrub
        from public.braking_zones bz
        where bz.lap_id = l.id
          and bz.start_dist * lr.ref / nullif(lr.len, 0) between greatest(c.prev_mid, a.ndist - 400) and a.ndist) z
      where z.scrub >= 0.4 * z.max_scrub
      order by z.start_i limit 1),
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
