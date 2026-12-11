# Apex Engineer: race telemetry on Supabase

Telemetry from two very different devices, unified into **one data model**, stored in **Supabase**, shown in a
**SvelteKit** web UI, and opened to **Claude** through the Supabase MCP so it can act as your race engineer.

| device | vehicle | source |
|---|---|---|
| Le Mans Ultimate (sim) | GT3 car (Vista AF Corse) at Imola | DuckDB export |
| AIM logger | Triumph Street Triple at El Jabalí | `.xrk` log |

```mermaid
flowchart LR
  A[LMU .duckdb] --> P[parsers/normalize]
  B[AIM .xrk] --> P
  P -->|session.json, laps.json, samples.csv| L[loader/load.py]
  L --> DB[(Supabase Postgres<br/>sessions, laps, samples<br/>RLS by owner)]
  DB --> W[SvelteKit web UI<br/>track map, braking, accel]
  DB --> M[Supabase MCP] --> C[Claude as race engineer]
```

The schema contract is [`docs/DATAMODEL.md`](docs/DATAMODEL.md). Both devices land in the same `sessions`, `laps`
and `samples` tables (10 Hz, SI units); a channel a device does not log is null (the bike has no throttle, brake,
gear or rpm channel).

## Prerequisites

- [`uv`](https://docs.astral.sh/uv/) (Python parsers and loader), Node 20+ and npm (web), `psql`
- A Supabase project, and one user created in it (Authentication -> Users) to own the demo data
- The raw logs in `datalogs/` (git-ignored, never committed)

## Setup

```bash
cp .env.example .env      # fill in SUPABASE_URL, SUPABASE_ANON_KEY, DATABASE_URL, LOADER_OWNER_ID
```

`LOADER_OWNER_ID` is the `auth.users.id` of the demo user. `SUPABASE_SERVICE_ROLE_KEY` and `DATABASE_URL` stay on
your machine; they are never used by the browser.

## 1. Normalize the logs

```bash
parsers/normalize-all
# or one file: parsers/normalize datalogs/lmu-imola-2026-04-13.duckdb --out out/lmu-imola-2026-04-13/
```

Writes `out/<name>/session.json`, `laps.json`, `samples.csv` and `samples.parquet` for each log
(details in [`parsers/README.md`](parsers/README.md)). Expected:

```
lmu-imola-2026-02-16.duckdb: 2 laps (0 valid), 1356 samples
lmu-imola-2026-04-13.duckdb: 7 laps (5 valid), 6740 samples
aim-streettriple-jb-0056.xrk: 3 laps (1 valid), 2618 samples
aim-streettriple-jb-0058.xrk: 7 laps (5 valid), 7710 samples
```

## 2. Apply the migrations

```bash
set -a; . ./.env; set +a
for f in supabase/migrations/*.sql; do psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f "$f"; done
```

## 3. Load into Supabase

```bash
loader/load.py out/*/
```

Prints one line per session (`session <uuid>, N laps, M samples`). Re-running replaces a session with the same
source file. With all four logs loaded: 4 sessions, 19 laps, 18,424 samples.

## 4. Run the web UI

```bash
cd web
npm install
npm run dev
```

Open http://localhost:5173 and sign in with the demo user. The web app reads `SUPABASE_URL` and
`SUPABASE_ANON_KEY` from the repo-root `.env`; nothing else is exposed to the browser.

## 5. Connect Claude (Supabase MCP)

```bash
claude mcp add --transport http supabase "https://mcp.supabase.com/mcp?project_ref=<project-ref>&read_only=true"
```

Then run `/mcp` in Claude Code and sign in to Supabase. `read_only=true` keeps the engineer from changing data.
Paste the race-engineer prompt from [`docs/ENGINEER_PROMPT.md`](docs/ENGINEER_PROMPT.md) as the first message; it
tells Claude which tools to call and how to debrief.

Notes:
- `<project-ref>` is the subdomain of `SUPABASE_URL` (`https://<project-ref>.supabase.co`).
- The hosted MCP runs SQL as Supabase's read-only database role, not as the signed-in web user, so it sees all
  loaded sessions. That is fine for this single-user demo. The race-engineer tools are SQL functions
  (`list_sessions`, `get_lap_summary`, `compare_laps`, `find_braking_zones`, `corner_report`) that Claude calls
  through `execute_sql`; the web UI always goes through RLS.
- Do not commit `.mcp.json`; the `claude mcp add` command above is the documented setup.

## Demo script

1. Sign in to the web UI with the demo user.
2. Session list: four sessions, two per device, in the same list.
3. Open `lmu-imola-2026-04-13`: track map with the racing line coloured by speed, braking points on the map.
4. Acceleration chart for the best lap (lap 6, 1:48.55); compare it with lap 3.
5. Open `aim-streettriple-jb-0058`: same views on the bike, with lean angle in place of steering.
6. In Claude: *"Look at my Imola session. Where am I losing time compared with my best lap, and what should I
   change at the biggest braking zone?"*
