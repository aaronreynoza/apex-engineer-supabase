// deno test supabase/functions/race-engineer-mcp/tools_test.ts
import { capOutput } from "./tools.ts";

const assert = (c: unknown, m: string) => { if (!c) throw new Error(m); };

Deno.test("under the cap: full JSON, not an error", () => {
  const r = capOutput("corner_report", { corners: [1, 2, 3] }, 1000);
  assert(!r.isError, "should not be an error");
  assert(JSON.parse(r.text).corners.length === 3, "should round-trip");
});

Deno.test("over the cap: error with a narrowing hint, never partial JSON", () => {
  const big = { points: Array.from({ length: 5000 }, (_, i) => ({ d: i, gap: i / 1000 })) };
  const r = capOutput("lap_delta", big, 1000);
  assert(r.isError, "should be an error");
  assert(r.text.includes("step_m"), "should say which argument narrows it");
  assert(!r.text.includes("{"), "should not contain a JSON fragment");
});

Deno.test("null result serialises as null", () => {
  const r = capOutput("list_sessions", null, 1000);
  assert(!r.isError && r.text === "null", "null stays valid JSON");
});
