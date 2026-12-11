# Unified telemetry data model (contract v1)

Two sources, one schema: Le Mans Ultimate (LMU, DuckDB export, car) and AIM .xrk (Triumph Street Triple, motorcycle).
Everything below lives in Supabase Postgres, schema `public`. Build against this; propose changes to the lead.

Conventions: SI units unless noted. Time `t` is seconds from the start of the **lap** (not the session).
`uuid` primary keys (`gen_random_uuid()`), `timestamptz` for wall-clock. Nullable means "device doesn't provide it".

## Tables

### `devices`
| column | type | notes |
|---|---|---|
| id | uuid pk | |
| kind | text | `lmu` \| `aim_xrk` |
| name | text | e.g. "Le Mans Ultimate", "Triumph Street Triple (AIM)" |
| vehicle_type | text | `car` \| `motorcycle` |

### `sessions`
| column | type | notes |
|---|---|---|
| id | uuid pk | |
| owner_id | uuid | `auth.users.id`, default `auth.uid()`; RLS key |
| device_id | uuid fk devices | |
| source_file | text | original filename (file itself is never stored in git) |
| track | text | e.g. "Imola" |
| vehicle | text | car/bike name |
| driver | text null | |
| started_at | timestamptz null | |
| lap_count | int | |
| best_lap_id | uuid null | fk laps |
| meta | jsonb | source-specific extras |
| vehicle_type | text null | `car` \| `motorcycle` \| `kart`; overrides `devices.vehicle_type` (NULL = device default) |
| is_shared | bool | default false. true = readable by every authenticated user (read-only); only the owner can write/flip it |

### `laps`
| column | type | notes |
|---|---|---|
| id | uuid pk | |
| session_id | uuid fk sessions on delete cascade | |
| lap_number | int | 1-based, unique per session |
| lap_time_s | numeric | |
| is_valid | bool | false for out/in laps, cuts |
| sector_times_s | numeric[] null | |
| | | unique (session_id, lap_number) |

### `samples`  (one row per sample, resampled to a fixed 10 Hz grid per lap)
| column | type | unit / notes |
|---|---|---|
| lap_id | uuid fk laps on delete cascade | |
| i | int | sample index within lap, 0..n |
| t | real | s since lap start |
| dist | real | m since lap start (integrated if missing) |
| x, y | real null | local metres (ENU projected from lat/lon, or LMU world X/Z). Used for the track map |
| lat, lon | double precision null | AIM has GPS; LMU may leave null |
| speed | real | **m/s** |
| throttle | real null | 0..1. AIM Street Triple: null (no channel) |
| brake | real null | 0..1. AIM: null if the log has no brake channel |
| gear | smallint null | 0 = neutral. AIM: null if absent |
| rpm | real null | AIM log RPM channel is all zeros: null |
| acc_lat | real | m/s², left-positive |
| acc_long | real | m/s², accel-positive, braking negative |
| steering | real null | LMU: steering wheel, -1..1 (left negative). AIM: null, use `lean` |
| lean | real null | AIM only: lean angle, degrees; derived from yaw rate x speed if no direct channel |
| | | primary key (lap_id, i) |

`sessions.owner_id` is the only RLS pivot. `laps` and `samples` policies join up to `sessions` (use a
`security definer` helper or an indexed `exists` subquery; index `laps(session_id)`).

## Derived tables (written by the engineer's analysis, read by UI and MCP)

### `braking_zones`
`id, lap_id fk, zone_index int, start_i int, end_i int, start_dist real, entry_speed real, min_speed real,
peak_decel real (m/s²), x real, y real` — zone = brake > 0.1 sustained ≥ 0.3 s; where `brake` is null (AIM) use acc_long < -3 m/s² sustained ≥ 0.3 s.

### `corners`
`id, session_id fk, corner_index int, name text null, apex_x real, apex_y real, start_dist real, end_dist real`
— detected from the best lap, shared by all laps of the session.

## Views
- `lap_summary`: lap_id, session_id, lap_number, lap_time_s, max_speed, min_speed, avg_speed, max_brake_decel,
  full_throttle_pct (all derived from `samples`).

## Normalized file format (parser output → loader input)
`dev-telemetry` emits per session: `session.json` (matches `sessions` columns minus ids, plus `device_kind`),
`laps.json` (array matching `laps`), and `samples.parquet` or `samples.csv` with columns `lap_number` + every
`samples` column above except `lap_id`. Loader (dev-supabase) assigns uuids and `owner_id`.

## MCP tool contract (dev-engineer owns semantics)
`list_sessions`, `get_lap_summary(session_id, lap_number?)`, `compare_laps(lap_a, lap_b)`,
`find_braking_zones(session_id|lap_id)`, `corner_report(session_id, corner_index?)`. All read-only. Via the web UI / REST they run as the
signed-in user (RLS applies). Via the hosted Supabase MCP in read_only mode they run as `supabase_read_only_user`, which bypasses RLS and can read EVERY owner's rows (including private user imports). That MCP is the PROJECT OWNER's admin tool: it is authenticated by the owner's Supabase account (OAuth) and must never be exposed to app users or shared. Per-user, RLS-respecting access to the same tools is the web UI / REST path above.

## Changelog
- v1.1: throttle/brake/gear nullable (AIM log lacks them); lean derived for AIM; braking-zone fallback on acc_long. UI must tolerate nulls.
- v1.2 (note): source channel mapping gotchas. LMU 'G Force Lat/Long' channels are swapped; AIM IMU is rotated, so use GPS_InlineAcc / GPS_LateralAcc for acc_long / acc_lat. Normalised output must follow the contract signs. dev-engineer sent the exact mapping to dev-telemetry.
- v1.3: samples.rpm nullable (AIM). AIM lean = atan(acc_lat/g) from smoothed GPS lateral accel, positive = left. dist is integrated from speed on both devices. LMU lat/lon are null (x/y provided). lmu-imola-2026-02-16 has no complete lap.
- v1.4: `sessions.is_shared`. Shared sessions (and their laps/samples/braking_zones/corners/lap_summary) are SELECT-able by any authenticated user; owner-only writes. New sessions are private by default; the 4 demo sessions are shared.
- v1.5: `sessions.vehicle_type` (nullable) overrides the device's type; effective type = coalesce(sessions.vehicle_type, devices.vehicle_type). session.json may carry `vehicle_type`.
