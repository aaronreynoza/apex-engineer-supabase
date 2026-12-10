# Race Telemetry (Supabase Hackathon)

Unifies telemetry from Le Mans Ultimate (DuckDB export) and AIM (.xrk) into one data model, stored in Supabase,
shown in a SvelteKit web UI (track map, racing line, braking points, acceleration), and exposed through a
Supabase-hosted MCP so Claude can act as a race engineer.

Stack: SvelteKit + TypeScript, Supabase (Postgres, Auth, MCP).
