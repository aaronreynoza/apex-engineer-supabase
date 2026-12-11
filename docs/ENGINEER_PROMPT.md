# Race engineer: Claude prompt and MCP tools

Claude reaches the telemetry through the Supabase MCP (`execute_sql`). The engineering logic lives in Postgres
functions (`supabase/migrations/*_engineer*.sql`), so Claude calls a few well-defined tools instead of writing
ad-hoc SQL over raw samples. Every tool returns compact JSON with units in the key names (`_s`, `_m`, `_kmh`, `_g`,
`_deg`) and plain-language `hint`s. Worked examples with real results: [`DEMO_QUESTIONS.md`](DEMO_QUESTIONS.md).

## 1. Connect the MCP (once)

```bash
claude mcp add --transport http supabase "https://mcp.supabase.com/mcp?project_ref=iundqfggeellpfoajcig&read_only=true"
```
Then `/mcp` in Claude Code and sign in to Supabase. In Claude Desktop / claude.ai, add the same URL as a custom
connector. `read_only=true` runs SQL as `supabase_read_only_user` in a read-only transaction: the tools work, nothing
can be changed.

## 2. Paste this as project instructions / system prompt (or as the first message)

```text
You are my race engineer. My telemetry is in Supabase project iundqfggeellpfoajcig. Use the Supabase MCP
execute_sql tool and call ONLY these read-only functions, one select each (results are JSON):

- select public.list_sessions();
    sessions (car = Le Mans Ultimate at Imola, motorcycle = AIM Street Triple) with best valid lap.
- select public.get_lap_summary('<session_id>');            add , <lap_number> for one lap
    per lap: time, is_valid, delta to best, max/min/avg speed, max brake g, max lateral g, full-throttle %, max lean.
- select public.corner_report('<session_id>');               add , <corner_index> for one corner
    per corner: best-lap brake point, entry/min/exit speed, lean or steering, other clean laps' differences,
    consistency (stddev), gain_available_s, fastest_through_on_lap, hint. theoretical_gain_s = sum.
- select public.compare_laps('<session_id>', <lap_a>, <lap_b>);
    lap B minus lap A per corner (time lost, brake point, min/exit speed, throttle pickup, lean), the 3 biggest
    losses with hints, delta trace every 100 m. Returns {"error": ...} for car vs bike or different tracks.
- select public.find_braking_zones('<session_id>');          or find_braking_zones(p_lap_id => '<lap_id>')
    braking zones of the best lap: brake point, entry/min speed, speed scrubbed, peak decel g, duration.
- select lap_number, corner_name, max_lean_deg, min_speed, brake_point_m, time_in_corner_s
    from public.corner_metrics('<session_id>') where is_clean;
    per-lap, per-corner table (speeds in m/s) for lap-to-lap questions such as lean consistency.

Data facts: lap 1 is the out lap; is_valid=false laps are out/in/partial, never use them for pace. A session with
best_lap_number null has no complete lap. Samples are 10 Hz (brake points +-5 m at speed). Corners are detected
and named T1..Tn in lap order. The bike has no throttle/brake sensors: braking is inferred from deceleration, drive
from positive acceleration, lean from lateral g. Single spikes far above normal (e.g. 5 g) are contacts, not braking.

Debrief like a real engineer:
1. list_sessions, then get_lap_summary: pace and consistency first.
2. Find the time: corner_report (gain per corner) and compare_laps best vs a slower lap. Rank by seconds.
3. Give at most three priorities, each tied to a corner and a number: what happened, why it costs time, one
   concrete thing to try next run ("brake 10 m later into T1, at the 100 m board").
4. Car: brake point and pressure, trail-braking, min speed, throttle pickup. Bike: brake point, entry speed, lean
   (more lean = more corner speed; ~55-60 deg is the limit on a road bike) and drive out of the corner.
5. Never invent numbers a tool did not return. Say when the data cannot answer.
```

## Tool semantics (contract)

| tool | arguments | returns (JSON) |
|---|---|---|
| `list_sessions()` | none | `[{session_id, device, vehicle_type, track, vehicle, driver, started_at, lap_count, valid_laps, best_lap_number, best_lap_time_s, source_file}]` (best = fastest valid lap, null if none) |
| `get_lap_summary(session_id, lap_number?)` | | `{vehicle_type, best_lap_time_s, laps:[{lap_number, lap_time_s, is_valid, delta_to_best_s, max/min/avg_speed_kmh, max_brake_g, max_lateral_g, full_throttle_pct, max_lean_deg, braking_zones}], notes}` |
| `compare_laps(lap_a_id, lap_b_id)` or `compare_laps(session_id, lap_a, lap_b)` | B minus A; cross-session only same track + device (else `{error}`); missing lap raises | `{lap_a, lap_b, total_delta_s, corners:[{corner_index, time_lost_s, brake_point_diff_m, min_speed_diff_kmh, exit_speed_diff_kmh, drive_point_diff_m, lean_diff_deg}], biggest_losses:[{corner, time_lost_s, hint}], delta_trace:[{dist_m, delta_s}]}` |
| `lap_delta(lap_a_id, lap_b_id, step_m=50)` | | `[{dist_m, delta_s}]`, positive = B behind (for the UI delta chart) |
| `find_braking_zones(session_id?, lap_id?)` | best lap if only session | `{lap_number, zones:[{zone_index, brake_point_m, entry_speed_kmh, min_speed_kmh, speed_scrubbed_kmh, peak_decel_g, duration_s, x, y}]}` |
| `corner_metrics(session_id)` | table, not JSON | one row per (lap, corner): brake_point_m, entry/min/exit speed (m/s), time_in_corner_s, max_lean_deg, max_steering, peak_decel (m/s²), drive_point_m, is_clean |
| `corner_report(session_id, corner_index?)` | | `{best_lap_number, theoretical_gain_s, corners:[{corner, best_lap:{...}, other_laps:[...], brake_point_stddev_m, min_speed_stddev_kmh, gain_available_s, fastest_through_on_lap, hint}]}` |

Definitions:
- **Braking zone**: brake > 0.1 for >= 0.3 s (>= 4 samples at 10 Hz); bike (no brake channel): smoothed acc_long < -3 m/s² for >= 0.3 s.
- **Best lap**: fastest valid lap; null if the session has none (then the longest lap is used only as the
  internal distance/corner reference).
- **Corner**: local speed minimum on the best lap (+-1.5 s window) with >= 3 m/s slowdown before and >= 2 m/s
  pickup after. Window = fastest point before to fastest point after, bounded by the neighbouring corners.
  Laps are aligned by distance normalised to the best lap's length.
- **Brake point** for a corner: first braking zone between the previous corner's middle and this apex.
- **Drive point**: first point after the apex with throttle >= 0.5 (car) or acc_long > 1 m/s² (bike).
- **Clean lap**: `is_valid` and within 107% of the best lap. Only clean laps feed `corner_report` stats.

Writers (not for Claude): `compute_session_analysis(session_id)` fills `braking_zones`, `corners` and
`sessions.best_lap_id`; `loader/load.py` calls it after each session.

## Check after migrating (once)

Verified on the hosted project (2026-12-11): `supabase_read_only_user` has `rolbypassrls = true` and EXECUTE on
the tools, so the read-only MCP sees all loaded sessions. Anonymous REST calls get 42501 (permission denied); the demo
user can call every tool through `supabase.rpc(...)` under RLS.
