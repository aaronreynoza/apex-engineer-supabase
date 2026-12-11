# Web ↔ Supabase: RPC and table call shapes (supabase-js)

All RPCs are `SECURITY INVOKER`, executable by `authenticated` only (anon gets 42501). RLS applies: a user sees
their own sessions plus those with `is_shared = true`. Argument names are stable; pass them exactly as below.

```ts
const sb = createClient(PUBLIC_SUPABASE_URL, PUBLIC_SUPABASE_ANON_KEY);
await sb.auth.signInWithPassword({ email, password });   // or signUp (email confirmation is off)
```

| call | returns |
|---|---|
| `sb.rpc('list_sessions')` | jsonb array: `session_id, track, device, vehicle, vehicle_type, driver, started_at, lap_count, source_file, best_lap_number…` |
| `sb.rpc('get_lap_summary', { p_session_id, p_lap_number? })` | `{ laps: [{lap_number, lap_time_s, is_valid, max_speed_kmh, min_speed_kmh, avg_speed_kmh, max_brake_g, max_lateral_g, max_lean_deg, full_throttle_pct, braking_zones, delta_to_best_s}], notes: [...], ... }` |
| `sb.rpc('compare_laps', { p_session_id, p_lap_a: 3, p_lap_b: 6 })` (laps by number) | `{ lap_a:{lap_id,lap_number,lap_time_s}, lap_b:{...}, corners:[{corner_index, corner_name, time_lost_s, brake_point_diff_m, drive_point_diff_m, min_speed_diff_kmh, exit_speed_diff_kmh, lean_diff_deg}] }` |
| `sb.rpc('compare_laps', { p_lap_a: uuid, p_lap_b: uuid })` (laps by id) | same shape |
| `sb.rpc('lap_delta', { p_lap_a: uuid, p_lap_b: uuid, p_step_m: 50 })` | `[{dist_m, delta_s}]` (delta_s = time(lap B) - time(lap A) at that distance: POSITIVE = lap B is BEHIND lap A, negative = B ahead; same convention as `compare_laps`: all diffs are B minus A, `time_lost_s > 0` means B slower in that corner; use a large `p_step_m` for a sample) |
| `sb.rpc('corner_report', { p_session_id, p_corner_index? })` | `{ corners: [{corner, hint, best_lap:{...}, other_laps:[...]}] }` |
| `sb.rpc('find_braking_zones', { p_session_id? , p_lap_id? })` | jsonb |
| `sb.rpc('session_engineer_report', { p_session_id })` | `{ laps:[{lap_number, lap_time_s, is_valid, is_clean, delta_to_best_s}], ... }` |

Sample (`compare_laps`, Imola 2026-04-13, lap 3 vs lap 6; abridged):

```json
{"lap_a":{"lap_id":"e69c18f3-…","lap_number":3,"lap_time_s":108.774},
 "lap_b":{"lap_id":"7aa69d34-…","lap_number":6,"lap_time_s":108.552},
 "corners":[{"corner_name":"T1","corner_index":1,"time_lost_s":0.070,"brake_point_diff_m":-10,
             "drive_point_diff_m":4,"min_speed_diff_kmh":4.5,"exit_speed_diff_kmh":0.4,"lean_diff_deg":null}]}
```

Errors surface as `{ error: { code: 'P0001', message } }` (e.g. lap not found or not yours).

## Tables (PostgREST; RLS-scoped)

```ts
sb.from('sessions').select('*').order('started_at', { ascending: false });
sb.from('laps').select('*').eq('session_id', id).order('lap_number');
sb.from('corners').select('*').eq('session_id', id).order('corner_index');
sb.from('braking_zones').select('*').eq('lap_id', lapId).order('zone_index');
sb.from('lap_summary').select('*').eq('session_id', id);
```

`samples` is large (~1000 rows per lap, PostgREST caps responses at 1000): page with `.range()`.

```ts
async function lapSamples(lapId: string) {
  const rows = [];
  for (let from = 0; ; from += 1000) {
    const { data, error } = await sb.from('samples').select('*').eq('lap_id', lapId)
      .order('i').range(from, from + 999);
    if (error) throw error;
    rows.push(...data);
    if (data.length < 1000) return rows;
  }
}
```

Nulls are normal: the bike has no throttle/brake/gear/rpm/steering; LMU has no lat/lon/lean.

## Env (web / Vercel)
`PUBLIC_SUPABASE_URL`, `PUBLIC_SUPABASE_ANON_KEY`, `PUBLIC_DEMO_EMAIL`, `PUBLIC_DEMO_PASSWORD` (see `.env.example`).
Never expose `SUPABASE_SERVICE_ROLE_KEY` or `DATABASE_URL` to the browser.
