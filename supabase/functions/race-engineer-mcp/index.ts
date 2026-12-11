// race-engineer-mcp: MCP (Streamable HTTP, stateless, JSON responses) over the caller's own Supabase session.
// Every tool call uses a supabase-js client carrying the CALLER's JWT and the anon key, so Postgres RLS applies.
// The service-role key is never read or used here.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { INSTRUCTIONS, TOOLS, type Json } from "./tools.ts";

const PROTOCOLS = ["2025-06-18", "2025-03-26", "2024-11-05"];
const MAX_BODY = 64 * 1024;
const MAX_OUT = 100_000; // characters returned to the model
const CORS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, mcp-session-id, mcp-protocol-version, accept",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Expose-Headers": "mcp-session-id",
};

const json = (body: unknown, status = 200, extra: Record<string, string> = {}) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json", ...extra } });
const rpcError = (id: unknown, code: number, message: string) =>
  json({ jsonrpc: "2.0", id: id ?? null, error: { code, message } });
const unauthorized = (msg: string) =>
  json({ error: "unauthorized", message: msg }, 401, {
    "WWW-Authenticate": 'Bearer realm="race-engineer-mcp", error="invalid_token"',
  });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  if (req.method !== "POST") {
    return json({ error: "method_not_allowed", message: "POST JSON-RPC to this endpoint (stateless MCP)." }, 405, { Allow: "POST, OPTIONS" });
  }

  // --- auth: the user's Supabase access token (expires after ~1 h) ---
  const auth = req.headers.get("Authorization") ?? "";
  const m = /^Bearer\s+(\S+)$/i.exec(auth);
  if (!m) return unauthorized("Missing 'Authorization: Bearer <supabase access token>'. Sign in to the web app and copy your token.");
  const url = Deno.env.get("SUPABASE_URL")!;
  const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
  const sb = createClient(url, anon, {
    global: { headers: { Authorization: `Bearer ${m[1]}` } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: u, error: uerr } = await sb.auth.getUser(m[1]);
  if (uerr || !u?.user) return unauthorized("Token is invalid or expired (tokens last about 1 hour). Sign in again and copy a fresh token.");

  // --- JSON-RPC ---
  const raw = await req.text();
  if (raw.length > MAX_BODY) return rpcError(null, -32600, "request too large");
  let msg: Json;
  try { msg = JSON.parse(raw); } catch { return rpcError(null, -32700, "parse error"); }
  if (Array.isArray(msg) || typeof msg !== "object" || msg === null) return rpcError(null, -32600, "single JSON-RPC request expected");
  const { id, method, params } = msg as { id?: unknown; method?: string; params?: Json };

  if (id === undefined) return new Response(null, { status: 202, headers: CORS }); // notification (e.g. notifications/initialized)

  switch (method) {
    case "initialize": {
      const asked = (params?.protocolVersion as string) ?? "";
      return json({
        jsonrpc: "2.0", id,
        result: {
          protocolVersion: PROTOCOLS.includes(asked) ? asked : PROTOCOLS[0],
          capabilities: { tools: { listChanged: false } },
          serverInfo: { name: "race-engineer-mcp", version: "1.0.0" },
          instructions: INSTRUCTIONS,
        },
      });
    }
    case "ping": return json({ jsonrpc: "2.0", id, result: {} });
    case "tools/list":
      return json({
        jsonrpc: "2.0", id,
        result: {
          tools: TOOLS.map((t) => ({
            name: t.name, description: t.description, inputSchema: t.inputSchema,
            annotations: { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false },
          })),
        },
      });
    case "tools/call": {
      const tool = TOOLS.find((t) => t.name === params?.name);
      if (!tool) return rpcError(id, -32602, `unknown tool: ${params?.name}`);
      const text = (s: string, isError = false) =>
        json({ jsonrpc: "2.0", id, result: { content: [{ type: "text", text: s }], isError } });
      try {
        const rpcArgs = tool.build((params?.arguments as Json) ?? {});
        const { data, error } = await sb.rpc(tool.rpc, rpcArgs);
        if (error) return text(`${tool.name} failed: ${error.message}`, true);
        let out = JSON.stringify(data);
        if (out.length > MAX_OUT) out = out.slice(0, MAX_OUT) + `\n[truncated at ${MAX_OUT} characters; ask for one lap/corner]`;
        return text(out);
      } catch (e) {
        return text(`invalid arguments: ${(e as Error).message}`, true);
      }
    }
    default: return rpcError(id, -32601, `method not found: ${method}`);
  }
});
