# Apex Engineer: race telemetry on Supabase

🇸🇻 [Leer en español](README.es.md)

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
  U[Browser import] -->|own JWT, RLS| DB
  L --> DB[(Supabase Postgres, hosted<br/>sessions, laps, samples, zones, corners<br/>RLS: owner + is_shared)]
  DB --> F[Engineer SQL functions<br/>compare_laps, corner_report, ...]
  F --> W[SvelteKit web UI on Vercel]
  F --> R[race-engineer-mcp<br/>Edge Function, your JWT, RLS] --> C[Claude as race engineer]
  F -.owner only.-> M[hosted Supabase MCP]
```

The schema contract is [`docs/DATAMODEL.md`](docs/DATAMODEL.md). Both devices land in the same `sessions`, `laps`
and `samples` tables (10 Hz, SI units); a channel a device does not log is null. The web call shapes are in
[`docs/WEB_RPC.md`](docs/WEB_RPC.md).

## Ask Claude: your race engineer over MCP

Seven race-engineering tools over **your own** laps, served by the `race-engineer-mcp` Edge Function with your
Supabase token (RLS applies). Sign in to the web app, open **Connect Claude**, copy the command:

```bash
claude mcp add --transport http race-engineer https://iundqfggeellpfoajcig.supabase.co/functions/v1/race-engineer-mcp \
  --header "Authorization: Bearer <your access token>"
```

> **You:** What should I fix first in the car at Imola?
>
> **Claude** *(session_engineer_report)*: Your best lap is 1:48.552; stitching your best corners gives 1:47.081, so
> 1.47 s is on the table. Half of it is T6, the Variante Alta: on lap 4 you braked 8 m later and carried 19 km/h more
> to the apex, and it was 0.74 s quicker through there. Use lap 4's brake marker first, then T8 (0.24 s) and T5 (0.20 s).
>
> **You:** And on the bike, where did lap 5 go wrong?
>
> **Claude** *(compare_laps 6 vs 5)*: 1.84 s slower, 1.17 s of it in three corners. T1: braked 20 m early, 5 km/h
> under at the apex, 14 km/h slower on exit. T3: 5° less lean than your best lap.

(Answers built from real tool output on the hosted data.) Tools, examples, Claude Desktop setup, troubleshooting and
security: [`docs/MCP.md`](docs/MCP.md).

## Live demo

**https://apex-engineer-zeta.vercel.app**

1. The login page shows the public demo account; use it, or **Create account** (email confirmation is off).
2. Everyone sees the six **shared demo sessions** (two LMU at Imola, two AIM at El Jabalí, and the two official AiM sample logs: a kart at Adria and an Audi TT Cup car at the Red Bull Ring). Sessions you import
   are private to you.
3. Open a session: **Telemetry** (track map with the racing line coloured by speed, braking points, charts),
   **Compare** (two laps, time delta and per-corner loss) and **Engineer** (per-corner time loss, ideal lap, plain-language hints from the SQL functions).
4. **Import session** takes a unified-format session (`session.json`, `laps.json`, `samples.csv`). Template to
   download: `web/static/templates/unified/` (a synthetic oval). Limits: 5 sessions per user, 60 laps and 60,000
   samples per session, samples.csv up to 25 MB, sample index 0..4000 per lap.

## Run it yourself

Prerequisites: [`uv`](https://docs.astral.sh/uv/), Node 20+ with npm, `psql`, a Supabase project, and the raw logs in
`datalogs/` (git-ignored, never committed).

```bash
cp .env.example .env     # loader/migrations/tests config; the web app has its own web/.env (see step 4)
```

1. **Normalize the logs**

   ```bash
   parsers/normalize-all    # writes out/<name>/session.json, laps.json, samples.csv (+ parquet), git-ignored
   ```

   Expected: LMU 2026-02-16 2 laps (0 valid), LMU 2026-04-13 7 laps (5 valid), AIM 0056 3 laps (1 valid), AIM 0058
   7 laps (5 valid); 18,424 samples in total. Details: [`parsers/README.md`](parsers/README.md).

2. **Apply the migrations** to an empty project (they are not re-runnable):

   ```bash
   set -a; . ./.env; set +a
   for f in supabase/migrations/*.sql; do psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -1 -f "$f"; done
   ```

   `DATABASE_URL` is the Supabase Postgres connection string (session pooler works). Later migrations after the
   first load can be applied one at a time the same way.

3. **Create the seed owner and load the data.** Create a dedicated user (Authentication -> Users, a random
   password nobody uses) and put its id in `LOADER_OWNER_ID`. It owns the shared demo data, so nobody who logs in
   can modify it.

   ```bash
   LOADER_SHARED=true loader/load.py out/lmu-imola-* out/aim-*   # shared = readable by every signed-in user
   ```

   Prints one line per session with laps, samples, braking zones and corners. Re-running replaces a session and
   keeps its sharing flag. With all six logs expect 6 sessions (the first four: 19 laps, 18,424 samples; plus the two official samples: 14 laps,
   8,515 samples). `parsers/normalize-all` also picks up `.xrz` logs; only load what you want to show.

4. **Web UI**

   ```bash
   cd web && npm install
   npm run dev          # http://localhost:5173
   npm run build        # production build (Vercel adapter)
   ```

   The web app reads its config from **`web/.env`** (git-ignored), not the repo-root `.env`. Create it once with
   `cp web/.env.example web/.env` and fill `PUBLIC_SUPABASE_URL` and `PUBLIC_SUPABASE_ANON_KEY` (plus optionally
   `PUBLIC_DEMO_EMAIL` / `PUBLIC_DEMO_PASSWORD` to show the demo login). Only these `PUBLIC_*` names exist for the
   web app; on Vercel (root directory `web/`) set exactly those four variables.

5. **Tests** (against the hosted project in `.env`; they create and delete throwaway users):

   ```bash
   supabase/tests/shared_rls.sh    # sharing + owner isolation + write denial
   supabase/tests/import_rls.sh    # browser-import path, caps, cross-user isolation
   ```

### Import a session from the CLI

`parsers/normalize <file> --out out/<name>/`, then `loader/load.py out/<name>` (without `LOADER_SHARED` it is
private to `LOADER_OWNER_ID`). Raw `.duckdb`/`.xrk` files cannot be uploaded from the browser, only the normalized
format.

## Project-owner alternative: hosted Supabase MCP

End users connect `race-engineer-mcp` (above). The project owner can also use Supabase's own MCP server:

```bash
claude mcp add --transport http supabase "https://mcp.supabase.com/mcp?project_ref=<project-ref>&read_only=true"
```

`<project-ref>` is the subdomain of `PUBLIC_SUPABASE_URL`. Run `/mcp` in Claude Code and sign in to Supabase
(OAuth); in Claude Desktop or claude.ai add the same URL as a custom connector. Then paste the prompt from
[`docs/ENGINEER_PROMPT.md`](docs/ENGINEER_PROMPT.md) (section 2) and try the five questions with real answers in
[`docs/DEMO_QUESTIONS.md`](docs/DEMO_QUESTIONS.md).

The race-engineer tools are SQL functions (`list_sessions`, `get_lap_summary`, `compare_laps`, `lap_delta`,
`corner_report`, `find_braking_zones`, `session_engineer_report`) that Claude calls through `execute_sql`.

> **The MCP is the project owner's admin tool.** It signs in as the Supabase account owner and runs SQL as
> `supabase_read_only_user`, which **bypasses RLS** and sees every session, including users' private imports. Do
> not hand this connection to other people, and do not commit `.mcp.json`.

## Security notes

- **RLS everywhere.** `sessions.owner_id = auth.uid()` is the only pivot; laps, samples, braking zones and corners
  follow their session. Owners have full access to their own rows. `sessions.is_shared = true` adds read-only
  access for every signed-in user; clients cannot set the flag, so only the service path (the loader with
  `LOADER_SHARED=true`) can publish data. `anon` has no access. The engineer functions are `SECURITY INVOKER`, so
  RLS applies to them too.
- **Abuse caps** at the database: 5 sessions per user, lap numbers 1..60, sample index <= 4000, 60,000 samples per
  session (trigger), enforced for browser clients; the service-role loader is exempt.
- **The demo credentials are public by design** (shown on the login page). The demo account is an ordinary user:
  it reads the shared sessions but cannot change or delete them, and it is capped like everyone else.
- Secrets live in `.env` (git-ignored); only `.env.example` is committed. The browser bundle only gets the anon
  key. The service-role key and `DATABASE_URL` stay on your machine and are never used by the web app.
- Raw telemetry in `datalogs/` and the generated `out/` are git-ignored.

## Honest limits

- The raw `.duckdb` / `.xrk` browser upload was cut: browser import takes the unified format only; raw logs go
  through the CLI.
- LMU has no real-world georeferencing (the game's coordinates are not lat/lon), so LMU gets no map backdrop; the
  track map is drawn from local x/y.
- The AIM logger on the Street Triple has no throttle, brake, gear or rpm channel (the UI and tools tolerate the
  nulls; lean angle replaces steering, and braking zones fall back to longitudinal deceleration).
- Open signup relies on Supabase's default auth rate limits; the demo project is not hardened for public scale.
