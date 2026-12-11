-- lap_delta: bounded input and output (owner: dev-engineer; review-r1 MUST-FIX). Same signature: grants kept.
-- p_step_m must be 5..2000 m and the trace at most 2000 points, so an authenticated client calling the RPC directly
-- (not through the MCP validator) cannot force a huge generate_series + JSON aggregate. errcode 22023
-- (invalid_parameter_value) -> PostgREST answers HTTP 400 with the message.
-- The other engineer RPCs take no size argument: compare_laps / corner_report / get_lap_summary take lap and corner
-- numbers that only filter, and their output is bounded by the import caps (<= 60 laps per session, sample i <= 4000).

create or replace function public.lap_delta(p_lap_a uuid, p_lap_b uuid, p_step_m real default 50)
returns jsonb language plpgsql stable set search_path = '' as $$
declare a record; b record; ref uuid; len real; r jsonb;
begin
  select l.id, l.session_id, s.track, d.kind, coalesce(s.vehicle_type, d.vehicle_type) as vt into a from public.laps l
    join public.sessions s on s.id = l.session_id join public.devices d on d.id = s.device_id where l.id = p_lap_a;
  select l.id, l.session_id, s.track, d.kind, coalesce(s.vehicle_type, d.vehicle_type) as vt into b from public.laps l
    join public.sessions s on s.id = l.session_id join public.devices d on d.id = s.device_id where l.id = p_lap_b;
  if a.id is null or b.id is null then
    raise exception 'lap_delta: lap % not found (or not yours). Use compare_laps / get_lap_summary to get lap ids.',
      case when a.id is null then coalesce(p_lap_a::text, 'A (null)') else coalesce(p_lap_b::text, 'B (null)') end;
  end if;
  if a.session_id <> b.session_id
     and (a.kind <> b.kind or a.vt is distinct from b.vt or lower(a.track) <> lower(b.track)) then
    return jsonb_build_object('error', format(
      'Cannot compare: lap A is %s (%s) at %s, lap B is %s (%s) at %s. Laps from different sessions must be the same track, device kind and vehicle type.',
      a.kind, a.vt, a.track, b.kind, b.vt, b.track));
  end if;
  -- Bounded input and output: the web uses 20-50 m, the MCP 100 m (its validator allows 10-1000).
  if p_step_m is null or p_step_m < 5 or p_step_m > 2000 then
    raise exception 'lap_delta: p_step_m must be between 5 and 2000 m (got %)', p_step_m
      using errcode = '22023';
  end if;
  ref := public.session_best_lap(a.session_id);
  select max(t.ndist) into len from public.lap_trace(p_lap_a, ref) t;
  if coalesce(len, 0) / p_step_m > 2000 then
    raise exception 'lap_delta: % m / % m step = more than 2000 points; use a larger p_step_m', round(len::numeric), p_step_m
      using errcode = '22023';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('dist_m', round(g.dist::numeric, 0),
           'delta_s', round((public.time_at_ndist(p_lap_b, g.dist, ref) - public.time_at_ndist(p_lap_a, g.dist, ref))::numeric, 3))
           order by g.dist), '[]'::jsonb)
    into r
    from (select generate_series(0::numeric, len::numeric, p_step_m::numeric)::real as dist) g;
  return r;
end $$;
