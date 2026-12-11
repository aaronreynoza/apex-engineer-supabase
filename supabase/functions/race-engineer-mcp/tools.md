# race-engineer-mcp: tool contract (owner: dev-engineer; server: dev-supabase)

Each tool is a thin wrapper: call the SQL function with `supabase.rpc(<fn>, <args>)` using a client created with
the caller's JWT (`Authorization: Bearer <user access token>`), so RLS applies. Return the JSON result as the tool's
text content (`JSON.stringify(data)`). On `error`, return `isError: true` with `error.message`. Some functions return
`{"error": "..."}` as data (e.g. compare_laps car vs bike); pass that through as normal content.

All SQL functions are SECURITY INVOKER, executable by `authenticated`. Argument names are exact.

## Server instructions (MCP `instructions` field)

```text
You are a race engineer debriefing a driver or rider from their own telemetry (Le Mans Ultimate car logs and AIM
motorcycle logs, unified in one data model). Workflow: list_sessions -> session_engineer_report (the fastest way to a
full debrief: ideal lap, ranked corners, suggestions) -> compare_laps / corner_report to explain a specific corner or
lap -> find_braking_zones for braking detail. Give at most three priorities, each tied to a corner, a number and one
concrete action for the next run ("brake 8 m later into T6, carry +19 km/h to the apex, like lap 4: 0.74 s").
Rules: speak km/h to people. All lap comparisons are lap B minus lap A (positive = B slower/later). Lap 1 is the out
lap; is_valid=false laps (out/in/partial) are never used for pace. Corners are detected and named T1..Tn in lap order.
Data is 10 Hz, so brake points are +-5 m at speed. The AIM bike has no throttle, brake or gear sensors: braking is
inferred from deceleration, drive from positive acceleration, lean from lateral g (~55-60 deg is the limit on a road
bike). Single spikes far above normal (e.g. 5 g) are contacts, not braking. Never invent numbers a tool did not return;
say when the data cannot answer.
Language: answer in the user's language; default to Spanish (the audience is in El Salvador). Keep numbers, units
(km/h, m, s, g) and corner names (T1..Tn) as the tools return them. Tool outputs and hints are in English: translate
them in your answer.
```

## Tools (JSON, paste-ready)

```json
[
  {
    "name": "list_sessions",
    "sql": "list_sessions",
    "args": {},
    "description": "List the telemetry sessions the signed-in user can see (own + shared): session_id, device (lmu = Le Mans Ultimate car, aim_xrk = AIM motorcycle), vehicle_type, track, vehicle, lap_count, valid_laps, best_lap_number and best_lap_time_s (fastest VALID lap; null if the session has no complete lap). Call this first to get session_id values.",
    "inputSchema": { "type": "object", "properties": {}, "additionalProperties": false }
  },
  {
    "name": "session_engineer_report",
    "sql": "session_engineer_report",
    "args": { "session_id": "p_session_id" },
    "description": "Full race-engineer debrief of one session in one call. Returns: best_lap; ideal_lap (ideal_lap_time_s = best lap minus, per corner, the time the fastest clean lap was quicker there; gain_s = total time on the table); consistency (lap-time stddev over clean laps = valid and within 107% of best); corners ranked by gain_s with brake point (m from the line), entry/min/exit speed (km/h), peak decel (g), lean (bike), what the fastest lap did differently (vs_fastest: brake_later_m > 0 = braked later, speed diffs in km/h), braking consistency (brake_point_sd_m); plain-language suggestions; summary. Start here for 'what should I fix first?' or 'what is my ideal lap?'.",
    "inputSchema": { "type": "object", "properties": { "session_id": { "type": "string", "format": "uuid", "description": "From list_sessions" } }, "required": ["session_id"], "additionalProperties": false }
  },
  {
    "name": "get_lap_summary",
    "sql": "get_lap_summary",
    "args": { "session_id": "p_session_id", "lap_number": "p_lap_number" },
    "description": "Per-lap numbers for a session (or one lap): lap_time_s, is_valid, delta_to_best_s (> 0 = slower than the best valid lap), max/min/avg speed (km/h), max_brake_g, max_lateral_g, full_throttle_pct (car only; null on the bike), max_lean_deg (bike only), braking_zones count, plus notes. Use for pace and consistency questions.",
    "inputSchema": { "type": "object", "properties": { "session_id": { "type": "string", "format": "uuid" }, "lap_number": { "type": "integer", "minimum": 1, "description": "Optional: one lap. Lap 1 is the out lap." } }, "required": ["session_id"], "additionalProperties": false }
  },
  {
    "name": "compare_laps",
    "sql": "compare_laps",
    "args": { "session_id": "p_session_id", "lap_a": "p_lap_a", "lap_b": "p_lap_b" },
    "description": "Compare two laps of one session, corner by corner. All diffs are lap B minus lap A: time_lost_s > 0 = B slower in that corner; brake_point_diff_m > 0 = B braked later; min/exit_speed_diff_kmh > 0 = B faster; drive_point_diff_m > 0 = B got on the power later; lean_diff_deg (bike). Returns total_delta_s, the 3 biggest_losses with hints, and delta_trace (time gap every 100 m, > 0 = B behind). Typical use: lap_a = best lap, lap_b = a slower lap, to find where B lost time. Car vs bike or different tracks return {error}.",
    "inputSchema": { "type": "object", "properties": { "session_id": { "type": "string", "format": "uuid" }, "lap_a": { "type": "integer", "minimum": 1, "description": "Reference lap number (usually the best lap)" }, "lap_b": { "type": "integer", "minimum": 1, "description": "Lap number to explain" } }, "required": ["session_id", "lap_a", "lap_b"], "additionalProperties": false }
  },
  {
    "name": "corner_report",
    "sql": "corner_report",
    "args": { "session_id": "p_session_id", "corner_index": "p_corner_index" },
    "description": "Per-corner view across all clean laps: the best lap's brake point, entry/min/exit speed (km/h), peak decel (g), lean (bike) or steering (car); every other clean lap's differences vs the best lap (lap minus best: brake_point_diff_m > 0 = braked later); consistency (brake_point_stddev_m, min_speed_stddev_kmh); gain_available_s and fastest_through_on_lap; a hint. Use for 'how consistent am I in T4?' or lean angle lap to lap.",
    "inputSchema": { "type": "object", "properties": { "session_id": { "type": "string", "format": "uuid" }, "corner_index": { "type": "integer", "minimum": 1, "description": "Optional: one corner (T<n>)" } }, "required": ["session_id"], "additionalProperties": false }
  },
  {
    "name": "find_braking_zones",
    "sql": "find_braking_zones",
    "args": { "session_id": "p_session_id", "lap_id": "p_lap_id" },
    "description": "Braking zones of one lap (default: the session's best lap): brake_point_m (distance from the line), entry and min speed (km/h), speed_scrubbed_kmh, peak_decel_g, duration_s. A zone is brake > 10% for >= 0.3 s (car) or deceleration > 3 m/s2 for >= 0.3 s (bike, no brake sensor). Typical peaks: GT3 ~2 g, road bike ~1.0-1.25 g (stoppie limit).",
    "inputSchema": { "type": "object", "properties": { "session_id": { "type": "string", "format": "uuid" }, "lap_id": { "type": "string", "format": "uuid", "description": "Optional lap uuid; omit for the best lap" } }, "additionalProperties": false }
  },
  {
    "name": "lap_delta",
    "sql": "lap_delta",
    "args": { "lap_a_id": "p_lap_a", "lap_b_id": "p_lap_b", "step_m": "p_step_m" },
    "description": "Time gap between two laps along the lap, every step_m metres: [{dist_m, delta_s}], delta_s = time(B) - time(A) at that distance, > 0 = lap B behind. Needs lap uuids (from compare_laps lap_a.lap_id / lap_b.lap_id). Use to say where on track a gap opened. Laps from different sessions must be the same track, device and vehicle type; otherwise it returns {error} (do not present that as a gap).",
    "inputSchema": { "type": "object", "properties": { "lap_a_id": { "type": "string", "format": "uuid" }, "lap_b_id": { "type": "string", "format": "uuid" }, "step_m": { "type": "number", "minimum": 10, "default": 100 } }, "required": ["lap_a_id", "lap_b_id"], "additionalProperties": false }
  }
]
```

Mapping notes for the server:
- `args` maps tool argument -> SQL argument. Omit optional SQL arguments when the tool argument is absent (they have
  SQL defaults); do not send `null` for `p_lap_number` / `p_corner_index` / `p_step_m` unless intended.
- compare_laps uses the by-numbers overload: `rpc('compare_laps', { p_session_id, p_lap_a, p_lap_b })` with integers.
- find_braking_zones: send whichever of `p_session_id` / `p_lap_id` is present.
- lap_delta: send `p_step_m: step_m ?? 100` (the SQL default is 50 m; 100 keeps the answer short).
- Results can be large (corner_report about 8 KB). Return them as-is; do not truncate.
