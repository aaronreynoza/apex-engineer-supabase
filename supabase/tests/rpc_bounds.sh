#!/usr/bin/env bash
# Direct REST calls to the engineer RPCs (bypassing the MCP validator): oversized requests are rejected in SQL,
# normal ones work. Needs .env (SUPABASE_URL, SUPABASE_ANON_KEY, DEMO_EMAIL/DEMO_PASSWORD). Read-only.
set -u
cd "$(dirname "$0")/../.."; set -a; . ./.env; set +a
python3 - <<'PY'
import json,os,sys,urllib.request as u
URL=os.environ["SUPABASE_URL"]; ANON=os.environ["SUPABASE_ANON_KEY"]; fails=[]
def post(path,body,tok=None):
    h={"Content-Type":"application/json","apikey":ANON}
    if tok: h["Authorization"]="Bearer "+tok
    r=u.Request(URL+path,method="POST",headers=h,data=json.dumps(body).encode())
    try:
        with u.urlopen(r) as f: return f.status,json.loads(f.read() or b"null")
    except u.HTTPError as e:
        t=e.read()
        try: return e.code,json.loads(t)
        except Exception: return e.code,t
def check(n,c):
    print(("PASS " if c else "FAIL ")+n)
    if not c: fails.append(n)
tok=post("/auth/v1/token?grant_type=password",{"email":os.environ["DEMO_EMAIL"],"password":os.environ["DEMO_PASSWORD"]})[1]["access_token"]
ss=post("/rest/v1/rpc/list_sessions",{},tok)[1]
sid=[s["session_id"] for s in ss if "0058" in (s.get("source_file") or "")][0]
cmp=post("/rest/v1/rpc/compare_laps",{"p_session_id":sid,"p_lap_a":6,"p_lap_b":5},tok)[1]
a,b=cmp["lap_a"]["lap_id"],cmp["lap_b"]["lap_id"]
for step in (0.0001,1,4.9,2001,1e9):
    c,r=post("/rest/v1/rpc/lap_delta",{"p_lap_a":a,"p_lap_b":b,"p_step_m":step},tok)
    check(f"lap_delta p_step_m={step} rejected (400)",c==400 and "between 5 and 2000" in str(r))
c,r=post("/rest/v1/rpc/lap_delta",{"p_lap_a":a,"p_lap_b":b,"p_step_m":20},tok)
check("lap_delta p_step_m=20 (web) works",c==200 and isinstance(r,list) and len(r)>100)
c,r=post("/rest/v1/rpc/lap_delta",{"p_lap_a":a,"p_lap_b":b},tok)
check("lap_delta default step (50 m) works",c==200 and isinstance(r,list) and len(r)>50)
c,r=post("/rest/v1/rpc/lap_delta",{"p_lap_a":a,"p_lap_b":b,"p_step_m":100},tok)
check("lap_delta p_step_m=100 (MCP) works, ends at +1.9 s",c==200 and abs(r[-1]["delta_s"]-1.914)<0.05)
check("compare_laps (uses lap_delta 100 m) still works",abs(cmp["total_delta_s"]-1.843)<0.01 and len(cmp.get("delta_trace") or [])>10)
print(f"{'ALL PASS' if not fails else str(len(fails))+' FAIL'}")
sys.exit(1 if fails else 0)
PY
