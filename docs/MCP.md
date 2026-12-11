# Race Engineer MCP: your telemetry, debriefed by Claude

`race-engineer-mcp` is an MCP server (a Supabase Edge Function) that gives Claude seven race-engineering tools over
**your own** laps: Le Mans Ultimate car sessions and AIM motorcycle sessions, in one data model. Ask *"what should I
fix first?"* and Claude answers like an engineer, with corners, metres and km/h, because the analysis runs in Postgres
on your data, not in the model's imagination.

```mermaid
flowchart LR
  C[Claude<br/>Code / Desktop / claude.ai] -- "MCP (Streamable HTTP)<br/>Authorization: Bearer &lt;your JWT&gt;" --> E[Edge Function<br/>race-engineer-mcp]
  E -- "supabase.rpc() as you" --> F[Postgres functions<br/>session_engineer_report, compare_laps, ...]
  F -- "RLS: your sessions + shared" --> T[(sessions / laps / samples<br/>braking_zones / corners)]
```

- **Per-user**: the server runs every query with *your* access token, so Row Level Security applies; you see your
  sessions and sessions shared with you, nothing else. No service key is involved.
- **Read-only**: every tool wraps a `SECURITY INVOKER`, read-only SQL function
  (`supabase/migrations/*_engineer*.sql`). The analysis (braking zones, corners, ideal lap) is computed in the database
  when a session is loaded.
- Server URL: `https://iundqfggeellpfoajcig.supabase.co/functions/v1/race-engineer-mcp`

## Tools

| tool | what it answers | example question |
|---|---|---|
| `list_sessions` | your sessions, device, track, best valid lap | "What sessions do I have?" |
| `session_engineer_report` | full debrief: ideal lap, corners ranked by time available, braking/lean consistency, suggestions | "What should I fix first?" / "What's my ideal lap?" |
| `get_lap_summary` | per-lap time, delta to best, speeds, max brake/lateral g, full throttle %, max lean | "How consistent were my laps?" |
| `compare_laps` | lap B minus lap A per corner, biggest losses with hints, delta trace | "Where did I lose time on lap 5 vs my best?" |
| `corner_report` | one corner across all clean laps: brake point spread, apex speed, lean, best lap through it | "How consistent is my lean in T3?" |
| `find_braking_zones` | braking zones: brake point, entry/min speed, peak g, duration | "Which braking zone matters most?" |
| `lap_delta` | time gap along the lap every N metres | "Where exactly did the gap open?" |

Full contract (schemas, SQL mapping, descriptions): [`supabase/functions/race-engineer-mcp/tools.md`](../supabase/functions/race-engineer-mcp/tools.md).
Conventions: km/h for people; all comparisons are **lap B minus lap A** (positive = B slower/later); lap 1 is the
out lap. Vehicle type is per session (`car`, `motorcycle`, `kart`; an AIM logger can sit on any of them): lean is
reported only for motorcycles, and AIM logs without pedal channels infer braking from deceleration. Claude answers in
your language, **Spanish by default** (tool output is English; the server instructions tell Claude to translate it and
keep km/h, m, s and T1..Tn). In Spanish: *"¿Qué debo corregir primero?"*, *"¿Dónde perdí tiempo en la vuelta 5?"*

## Real examples (hosted data, demo user)

These are the results the tools return on the hosted project (the same SQL functions; captured 2026-12-11).

**"What should I fix first in the car at Imola?"** → `session_engineer_report`
```json
{"ideal_lap": {"ideal_lap_time_s": 107.081, "gain_s": 1.471},
 "suggestions": ["T6: brake 8 m later, carry +19 km/h to the apex, like lap 4 (0.743 s).",
                 "T8: brake 12 m earlier, carry +13 km/h to the apex, exit +2 km/h, pick up the throttle 9 m earlier, like lap 5 (0.238 s).",
                 "T5: brake 9 m earlier, carry +6 km/h to the apex, like lap 4 (0.204 s)."]}
```
> Your best lap is 1:48.552 and the ideal lap from your own corners is 1:47.081: 1.47 s on the table. Half of it is
> T6, the Variante Alta chicane: on lap 4 you braked 8 m later and carried 19 km/h more to the apex, and that lap was
> 0.74 s quicker through it. Use lap 4's brake marker there first. Then T8 (0.24 s) and T5 (0.20 s).

**"On the bike, where did I lose time on lap 5 vs my best lap?"** → `compare_laps(session, 6, 5)`
```json
{"total_delta_s": 1.843,
 "biggest_losses": [
   {"corner": "T1", "time_lost_s": 0.447, "hint": "Braked 20 m earlier. Min speed 5.3 km/h lower: over-slowed the entry. Exit 14.0 km/h slower: hurts the next straight."},
   {"corner": "T4", "time_lost_s": 0.411, "hint": "Min speed 3.6 km/h lower: over-slowed the entry."},
   {"corner": "T3", "time_lost_s": 0.307, "hint": "Min speed 4.8 km/h lower: over-slowed the entry. Used 5.2 deg less lean: more lean carries more speed."}]}
```
> Lap 5 was 1.84 s off, and 1.17 s of it is in three corners. T1 is the big one: you braked 20 m early, over-slowed
> the entry and came out 14 km/h slower, so you paid for it all the way down the next straight. In T3 you also had 5°
> less lean than on your best lap.

**"How does braking on the bike compare with the car?"** → `get_lap_summary` on both, then `compare_laps` across them
> The GT3 peaks at 2.25 g on the brakes; the Street Triple at about 1.1-1.25 g, which is the stoppie limit. A direct
> comparison is refused (`Cannot compare: lap A is lmu at Imola, lap B is aim_xrk at El Jabali...`): different
> vehicle, different track.

More questions with full results: [`DEMO_QUESTIONS.md`](DEMO_QUESTIONS.md).

## Verified with real clients (2026-12-11)

**Claude Code**, added with the one-liner below (demo user token), then asked headless in Spanish:
```bash
claude -p "En la sesión de la moto en El Jabalí, ¿dónde pierde tiempo la vuelta 5 frente a la mejor vuelta? Dame las 3 curvas principales con números y qué cambiar." \
  --allowedTools "mcp__race-engineer__*"
```
Claude called `list_sessions` → `compare_laps(session, lap_a=6, lap_b=5)` → `get_lap_summary` → `corner_report`
(6 turns, about $0.33) and answered in Spanish (abridged):

> **Vuelta 5 frente a la mejor (vuelta 6): El Jabalí, Street Triple.** La vuelta 5 marcó 1:45.836, 1.843 s más que la
> vuelta 6 (1:43.993). Casi toda la diferencia sale entre los 500 m y los 1500 m (T1 a T4).
>
> **1. T1: pierdes 0.447 s.** Frenaste 20 m antes (413 m contra 433 m). Mínima 86.7 contra 92.0 km/h; salida 99.1
> contra 113.1 km/h, y eso te cuesta toda la recta hasta T2. *Qué cambiar:* frena a los 433 m y entra con unos 92 km/h;
> el punto de frenada varía ±14 m entre vueltas, elige una referencia fija.
>
> **2. T4: pierdes 0.411 s.** Mínima 3.6 km/h menor (73.6 contra 77.2). En la vuelta 6 no se detectó un punto de
> frenada claro para T4, por eso no te doy un metro exacto.
>
> **3. T3: pierdes 0.307 s.** 5.2° menos de inclinación (49.9° contra 55.1°) y 4.8 km/h menos de mínima. Ya llegaste a
> 55° aquí en la vuelta 6: hay margen.
>
> **Lo que la vuelta 5 hizo mejor:** T8, 0.286 s más rápido que la vuelta 6. Nota: la moto no tiene sensores de freno
> ni de acelerador; los puntos de frenada salen de la deceleración (±5 m).

Every number above comes from a tool result. The same question in English gets the same numbers in English.

**Claude Desktop path**: `mcp-remote` 0.18.1 driven over stdio exactly as Claude Desktop runs it (config below):
initialize (protocol 2025-06-18) → notifications/initialized → tools/list (7 tools) → tools/call `list_sessions`
(6 sessions) all go through the bridge with the static `Authorization` header; no OAuth prompt while the token is valid.

**Access control**: `supabase/tests/mcp_rls_proof.py` signs up two throwaway users, gives each a private copy of a real
session, and checks through all 7 tools that each sees the shared sessions plus their own, and nothing of the other's
(19/19, users and copies removed afterwards). `supabase/tests/mcp_function.sh` covers auth, protocol, validation, vehicle
types and size limits (30/30).

## Connect it

You need a Supabase **access token** for your account (it expires after **1 hour**). The easiest way: sign in to the
web app, open **Connect Claude** in the sidebar, and copy the ready-made command (token filled in).

### Claude Code (one line)
```bash
claude mcp add --transport http race-engineer https://iundqfggeellpfoajcig.supabase.co/functions/v1/race-engineer-mcp \
  --header "Authorization: Bearer <your access token>"
```
Then ask: *"Use race-engineer: list my sessions and tell me what to fix first."*
When the token expires, remove and re-add: `claude mcp remove race-engineer`, then the command above with a new token.

### Claude Desktop
Claude Desktop's config file can launch the `mcp-remote` bridge, which forwards the header. Settings → Developer →
Edit Config (`claude_desktop_config.json`), add the entry, then restart Claude Desktop:
```json
{
  "mcpServers": {
    "race-engineer": {
      "command": "npx",
      "args": ["-y", "mcp-remote", "https://iundqfggeellpfoajcig.supabase.co/functions/v1/race-engineer-mcp",
               "--header", "Authorization: Bearer <your access token>"]
    }
  }
}
```
(Needs Node.js. When the token expires, paste a fresh one and restart.)

### claude.ai custom connectors
claude.ai's **Add custom connector** (Settings → Connectors) takes a URL and signs in with OAuth. This server
authenticates with a bearer token instead, so use Claude Code or Claude Desktop above. If your plan lets you set
request headers on a connector, the same URL plus `Authorization: Bearer <token>` works.

### Other MCP clients
Any client that speaks MCP over Streamable HTTP and can send a custom header works: POST JSON-RPC to the URL with
`Authorization: Bearer <token>` and `Accept: application/json, text/event-stream`. Quick check without a client:
```bash
curl -s -X POST https://iundqfggeellpfoajcig.supabase.co/functions/v1/race-engineer-mcp \
  -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

## Troubleshooting

| symptom | cause | fix |
|---|---|---|
| `401 Unauthorized` / "JWT expired" | access tokens last 1 hour | get a fresh token (Connect Claude → Refresh token) and re-add the server |
| tools work but `list_sessions` is `[]` | wrong account, or nothing loaded yet | sign in as the user who owns the sessions; import a session |
| `compare_laps` returns `{"error": ...}` | laps from different tracks or car vs bike | compare laps of the same track and device |
| "lap ... not found (or not yours)" | wrong lap number, or a lap you cannot see | check lap numbers with `get_lap_summary` (lap 1 = out lap) |
| `best_lap_number` is null | the session has no complete valid lap | use another session; partial laps carry no pace data |

## Security

- The token is **your** short-lived Supabase JWT; the server forwards it to Postgres, so RLS decides what each tool
  can read. The Edge Function holds no service key.
- All tools are read-only SQL functions; nothing in the MCP can write.
- Treat the token like a password for one hour: do not paste it into shared chats or commit it.

## Alternative for the project owner: the hosted Supabase MCP

The project owner can also connect Supabase's own MCP server read-only
(`claude mcp add --transport http supabase "https://mcp.supabase.com/mcp?project_ref=iundqfggeellpfoajcig&read_only=true"`)
and call the same functions through `execute_sql` (prompt in [`ENGINEER_PROMPT.md`](ENGINEER_PROMPT.md)). That
connection is the owner's admin tool: its read-only role **bypasses RLS** and sees every user's rows, so it is not for
end users. Use `race-engineer-mcp` for that.
