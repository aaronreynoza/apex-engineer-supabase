// Tool wiring: descriptions/schemas come from contract.ts (generated from tools.md, owned by dev-engineer).
// This file only validates arguments and maps them to the SQL function parameters (p_*).
import { INSTRUCTIONS, TOOL_DEFS } from "./contract.ts";
export { INSTRUCTIONS };
export type Json = Record<string, unknown>;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const uuid = (v: unknown, n: string) => {
  if (typeof v !== "string" || !UUID.test(v)) throw new Error(`${n} must be a uuid`);
  return v.toLowerCase();
};
const int = (v: unknown, n: string, min: number, max: number) => {
  if (typeof v !== "number" || !Number.isInteger(v) || v < min || v > max) throw new Error(`${n} must be an integer ${min}..${max}`);
  return v;
};
const num = (v: unknown, n: string, min: number, max: number) => {
  if (typeof v !== "number" || !Number.isFinite(v) || v < min || v > max) throw new Error(`${n} must be a number ${min}..${max}`);
  return v;
};

// argument validators per tool argument name; optional ones are skipped when absent (never sent as null)
const CHECK: Record<string, (v: unknown, n: string) => unknown> = {
  session_id: uuid, lap_id: uuid, lap_a_id: uuid, lap_b_id: uuid,
  lap_number: (v, n) => int(v, n, 1, 60), corner_index: (v, n) => int(v, n, 1, 60),
  lap_a: (v, n) => int(v, n, 1, 60), lap_b: (v, n) => int(v, n, 1, 60),
  step_m: (v, n) => num(v, n, 10, 1000),
};

// How to ask for less when a result is over the size cap (per tool).
const NARROW: Record<string, string> = {
  lap_delta: "pass a larger step_m (e.g. 100 or 200)",
  find_braking_zones: "pass lap_id for one lap instead of session_id",
  get_lap_summary: "pass lap_number for one lap",
  corner_report: "pass corner_index for one corner",
};

// Serialise a tool result for the model. A result is never cut mid-JSON: over the cap it becomes an error that
// says what was too big and which argument narrows it.
export function capOutput(name: string, data: unknown, max: number): { text: string; isError: boolean } {
  const out = JSON.stringify(data) ?? "null";
  if (out.length <= max) return { text: out, isError: false };
  const how = NARROW[name] ?? "ask about one lap or one corner";
  return {
    text: `${name} result too large (${out.length} characters, limit ${max}); nothing returned. Narrow the request: ${how}.`,
    isError: true,
  };
}

export const TOOLS = TOOL_DEFS.map((t) => {
  const required: string[] = (t.inputSchema.required as string[]) ?? [];
  return {
    name: t.name,
    description: t.description,
    inputSchema: t.inputSchema,
    rpc: t.sql,
    build(a: Json): Json {
      const extra = Object.keys(a).filter((k) => !(k in t.args));
      if (extra.length) throw new Error(`unknown argument(s): ${extra.join(", ")}`);
      const out: Json = {};
      for (const [arg, param] of Object.entries(t.args)) {
        const v = a[arg];
        if (v === undefined || v === null) {
          if (required.includes(arg)) throw new Error(`${arg} is required`);
          continue;
        }
        out[param] = CHECK[arg](v, arg);
      }
      if (t.name === "find_braking_zones" && out.p_session_id === undefined && out.p_lap_id === undefined) {
        throw new Error("give session_id or lap_id");
      }
      if (t.name === "lap_delta" && out.p_step_m === undefined) out.p_step_m = 100;
      return out;
    },
  };
});
