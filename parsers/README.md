# Parsers

Normalize raw telemetry into the unified model in `docs/DATAMODEL.md`.

```bash
parsers/normalize datalogs/lmu-imola-2026-04-13.duckdb   --out out/lmu-imola-2026-04-13/
parsers/normalize datalogs/aim-streettriple-jb-0058.xrk  --out out/aim-streettriple-jb-0058/
parsers/normalize-all        # every file in datalogs/ -> out/<name>/
```

Needs `uv`. `out/` is git-ignored. Each output folder holds:

| file | content |
|---|---|
| `session.json` | `sessions` columns minus ids: `device_kind`, `source_file`, `track`, `vehicle`, `driver`, `started_at`, `lap_count`, `meta`, plus `best_lap_number` (resolve to `best_lap_id` when loading; null if no valid lap) |
| `laps.json` | array of `{lap_number, lap_time_s, is_valid, sector_times_s}` |
| `samples.parquet`, `samples.csv` | same rows: `lap_number` + every `samples` column except `lap_id`; 10 Hz per lap; empty CSV cell = null |

## What each device provides

| column | LMU (car) | AIM (bike) |
|---|---|---|
| x, y | ENU metres from the game's GPS channels | ENU metres from GPS |
| lat, lon | null (the game's coordinates are not real-world) | GPS |
| speed | Ground Speed | GPS Speed |
| throttle, brake, gear, steering | yes | **null: not logged** |
| rpm | yes | **null: channel is all zero** |
| acc_lat, acc_long | G Force channels (labels swapped in the export, fixed here) | GPS_LateralAcc / GPS_InlineAcc |
| lean | null | estimated from lateral accel, positive = left |
| dist | integrated from speed | integrated from speed |

Signs follow the contract (acc_lat left-positive, acc_long accel-positive, steering left-negative). Each run checks
them against the driven path and records the result in `session.json -> meta.sign_checks`.

Laps: every stretch of the log is kept and numbered from 1. `is_valid` is true only for laps that start and end on
the start/finish line (LMU) or that AIM marks `full` and are not cut off. `lmu-imola-2026-02-16` has no complete lap.
