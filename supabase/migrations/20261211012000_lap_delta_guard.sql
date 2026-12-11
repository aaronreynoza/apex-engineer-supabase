-- lap_delta refuses laps that cannot be compared, like compare_laps (owner: dev-engineer). Same signature: grants kept.
-- Through the MCP, lap_delta takes two lap ids, so it is the one tool that can cross sessions; a kart lap vs a bike lap
-- on another track returned a meaningless trace. Different sessions must now share the track, device kind and
-- effective vehicle type (coalesce(sessions.vehicle_type, devices.vehicle_type), 20261211009000); otherwise the result
-- is {"error": ...} (the same shape compare_laps returns). A missing or invisible lap raises, as in compare_laps.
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
  if p_step_m is null or p_step_m <= 0 then
    raise exception 'lap_delta: p_step_m must be > 0 (got %)', p_step_m;
  end if;
  ref := public.session_best_lap(a.session_id);
  select max(t.ndist) into len from public.lap_trace(p_lap_a, ref) t;
  select coalesce(jsonb_agg(jsonb_build_object('dist_m', round(g.dist::numeric, 0),
           'delta_s', round((public.time_at_ndist(p_lap_b, g.dist, ref) - public.time_at_ndist(p_lap_a, g.dist, ref))::numeric, 3))
           order by g.dist), '[]'::jsonb)
    into r
    from (select generate_series(0::numeric, len::numeric, p_step_m::numeric)::real as dist) g;
  return r;
end $$;
