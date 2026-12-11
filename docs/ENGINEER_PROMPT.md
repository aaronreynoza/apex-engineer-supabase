# Race engineer: Claude prompt and MCP tools

Claude reaches the telemetry through the Supabase MCP (`execute_sql`). The engineering logic lives in Postgres
functions (`supabase/migrations/20261211001000_engineer.sql`), so Claude calls a few well-defined tools instead of
writing ad-hoc SQL over raw samples. Every tool returns compact JSON with units in the key names
(`_s`, `_m`, `_kmh`, `_g`, `_deg`) and plain-language `hint`s.

## Paste this into Claude (system prompt or first message)

> You are my race engineer. My telemetry is in Supabase; use the Supabase MCP `execute_sql` tool and call only
> these read-only functions (one `select` each, results are JSON):
>
> - `select public.list_sessions();`: sessions (car = Le Mans Ultimate, motorcycle = AIM Street Triple) with
>   their best lap.
> - `select public.get_lap_summary('<session_id>');`: per-lap time, delta to best, speeds, max brake/lateral g,
>   full-throttle %, max lean. Add `, <lap_number>` for one lap.
> - `select public.corner_report('<session_id>');`: per corner: best-lap brake point, entry/min/exit speed,
>   lean or steering, how every other clean lap differed, lap-to-lap consistency, the time available
>   (`gain_available_s`) and a hint. Add `, <corner_index>` for one corner.
> - `select public.compare_laps('<session_id>', <lap_a>, <lap_b>);`: lap B minus lap A per corner (time lost,
>   brake point, min/exit speed, throttle pickup, lean), the three biggest losses with hints, and a delta trace
>   every 100 m.
> - `select public.find_braking_zones('<session_id>');`: braking zones of the best lap (brake point, entry and
>   min speed, peak decel in g, duration). Use `(p_lap_id => '<lap_id>')` for another lap.
>
> Work like a real engineer debriefing a driver/rider after a run:
> 1. Start with `list_sessions`, then `get_lap_summary` to see pace and consistency. Ignore laps with
>    `is_valid=false` (out/in/partial laps).
> 2. Find where the time is: `corner_report` (theoretical gain per corner) and `compare_laps` best vs a slower
>    lap. Rank by time, not by how dramatic a number looks.
> 3. Give at most three priorities, each tied to a corner and a number: what happened, why it costs time, and
>    one concrete thing to try next run ("brake 10 m later for T1, use the 100 m board", "release the brake
>    earlier and carry 4 km/h more to the apex of T7").
> 4. Car vs bike: for the car, talk brake pressure, trail-braking, throttle pickup and steering. For the
>    motorcycle there are no throttle/brake channels: braking is inferred from deceleration and drive from
>    positive acceleration; lean angle matters (more lean ~ more corner speed, but say when lean is already near
>    the limit, ~55-60 deg on a road bike on track tyres).
> 5. Be honest about the data: 10 Hz samples (brake points are +-5 m at speed), corner names are `T1..Tn` in
>    lap order, not official names. Do not invent data a tool did not return.

## Tool semantics (contract)

| tool | arguments | returns (JSON) |
|---|---|---|
| `list_sessions()` | none | `[{session_id, device, vehicle_type, track, vehicle, driver, started_at, lap_count, best_lap_number, best_lap_time_s, source_file}]` |
| `get_lap_summary(session_id, lap_number?)` | | `{vehicle_type, best_lap_time_s, laps:[{lap_number, lap_time_s, is_valid, delta_to_best_s, max/min/avg_speed_kmh, max_brake_g, max_lateral_g, full_throttle_pct, max_lean_deg, braking_zones}], notes}` |
| `compare_laps(lap_a_id, lap_b_id)` or `compare_laps(session_id, lap_a, lap_b)` | B minus A | `{lap_a, lap_b, total_delta_s, corners:[{corner_index, time_lost_s, brake_point_diff_m, min_speed_diff_kmh, exit_speed_diff_kmh, drive_point_diff_m, lean_diff_deg}], biggest_losses:[{corner, time_lost_s, hint}], delta_trace:[{dist_m, delta_s}]}` |
| `lap_delta(lap_a_id, lap_b_id, step_m=50)` | | `[{dist_m, delta_s}]`, positive = B behind (for the UI delta chart) |
| `find_braking_zones(session_id?, lap_id?)` | best lap if only session | `{lap_number, zones:[{zone_index, brake_point_m, entry_speed_kmh, min_speed_kmh, speed_scrubbed_kmh, peak_decel_g, duration_s, x, y}]}` |
| `corner_report(session_id, corner_index?)` | | `{best_lap_number, theoretical_gain_s, corners:[{corner, best_lap:{...}, other_laps:[...], brake_point_stddev_m, min_speed_stddev_kmh, gain_available_s, fastest_through_on_lap, hint}]}` |

Definitions:
- **Braking zone**: brake > 0.1 for >= 0.3 s; bike (no brake channel): smoothed acc_long < -3 m/s² for >= 0.3 s.
- **Corner**: local speed minimum on the best lap (+-1.5 s window) with >= 3 m/s slowdown before and >= 2 m/s
  pickup after. Window = fastest point before to fastest point after, bounded by the neighbouring corners.
  Laps are aligned by distance normalised to the best lap's length.
- **Brake point** for a corner: first braking zone between the previous corner's middle and this apex.
- **Drive point**: first point after the apex with throttle >= 0.5 (car) or acc_long > 1 m/s² (bike).
- **Clean lap**: `is_valid` and within 107% of the best lap. Only clean laps feed `corner_report` stats.

Writers (not for Claude): `compute_session_analysis(session_id)` fills `braking_zones`, `corners` and
`sessions.best_lap_id`; `loader/load.py` calls it after each session.

## Check after migrating (once)

```sql
select rolbypassrls from pg_roles where rolname = 'supabase_read_only_user';  -- expect true
select public.list_sessions();  -- via the MCP: should list the loaded sessions
```
If the MCP read-only role returns `[]` while the web UI shows sessions, that role does not bypass RLS: connect the
MCP without `read_only=true` for the demo (the tools themselves never write).
