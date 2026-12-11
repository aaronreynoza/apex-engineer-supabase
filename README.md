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
cp .env.example .env      # fill in every value; names and where to find them are in the file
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

Open http://localhost:5173 and sign in with the demo user. The web app reads `PUBLIC_SUPABASE_URL` and
`PUBLIC_SUPABASE_ANON_KEY` from the repo-root `.env`; nothing else is exposed to the browser.

## 5. Connect Claude (Supabase MCP)

```bash
claude mcp add --transport http supabase "https://mcp.supabase.com/mcp?project_ref=iundqfggeellpfoajcig&read_only=true"
```

Run `/mcp` in Claude Code and sign in to Supabase (in Claude Desktop or claude.ai, add the same URL as a custom
connector). Then paste the prompt block from [`docs/ENGINEER_PROMPT.md`](docs/ENGINEER_PROMPT.md) (section 2) as
project instructions or as your first message, and ask e.g. *"What should I fix first in the car at Imola?"*.
Five ready demo questions with the real answers are in [`docs/DEMO_QUESTIONS.md`](docs/DEMO_QUESTIONS.md).

`read_only=true` runs SQL as Supabase's `supabase_read_only_user` in a read-only transaction: Claude can call the
race-engineer functions (`list_sessions`, `get_lap_summary`, `corner_report`, `compare_laps`,
`find_braking_zones`) but cannot change data. That role bypasses RLS, so it sees every loaded session; that's fine
for this single-user demo, and the web UI always goes through RLS.

Do not commit `.mcp.json`; the `claude mcp add` command above is the documented setup.

## Import your own session

- **Browser:** sign in, choose "Import session", and pick `session.json`, `laps.json` and `samples.csv` in the
  unified format (template: `web/static/templates/unified/`). Imports use your own login, stay private to you, and
  are capped at 5 sessions per user, 60 laps and 60,000 samples per session.
- **CLI:** `parsers/normalize <file> --out out/<name>/`, then `loader/load.py out/<name>` (set `LOADER_OWNER_ID`;
  add `LOADER_SHARED=true` to make a first load visible to every user).

## Demo script

1. Sign in to the web UI with the demo user.
2. Session list: four sessions, two per device, in the same list.
3. Open `lmu-imola-2026-04-13`: track map with the racing line coloured by speed, braking points on the map.
4. Acceleration chart for the best lap (lap 6, 1:48.55); compare it with lap 3.
5. Open `aim-streettriple-jb-0058`: same views on the bike, with lean angle in place of steering.
6. In Claude: *"Look at my Imola session. Where am I losing time compared with my best lap, and what should I
   change at the biggest braking zone?"*
