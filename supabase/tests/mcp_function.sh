#!/usr/bin/env bash
# End-to-end check of the race-engineer-mcp Edge Function. Needs .env (SUPABASE_URL, anon + service keys,
# LOADER_OWNER_ID, DEMO_EMAIL/DEMO_PASSWORD). Creates a throwaway user and a private session, removes both.
set -u
cd "$(dirname "$0")/../.."; set -a; . ./.env; set +a
python3 - <<'PY'
import json,os,sys,secrets,urllib.request as u
URL=os.environ["SUPABASE_URL"]; ANON=os.environ["SUPABASE_ANON_KEY"]; SVC=os.environ["SUPABASE_SERVICE_ROLE_KEY"]
F=URL+"/functions/v1/race-engineer-mcp"; fails=[]
def http(m,url,tok=None,body=None,key=ANON,hdr=None,raw=None):
    h={"Content-Type":"application/json","Accept":"application/json, text/event-stream"}
    if key: h["apikey"]=key
    if tok: h["Authorization"]="Bearer "+tok
    h.update(hdr or {})
    data=raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
    r=u.Request(url,method=m,headers=h,data=data)
    try:
        with u.urlopen(r) as f: t=f.read(); return f.status,(json.loads(t) if t else None)
    except u.HTTPError as e:
        t=e.read()
        try: return e.code,json.loads(t)
        except Exception: return e.code,t
def rpc(tok,method,params=None,i=1): return http("POST",F,tok,{"jsonrpc":"2.0","id":i,"method":method,**({"params":params} if params else {})},key=None)
def call(tok,name,args): 
    c,r=rpc(tok,"tools/call",{"name":name,"arguments":args}); res=r.get("result",{}); 
    return res.get("isError"), (res.get("content") or [{}])[0].get("text","")
def check(n,c):
    print(("PASS " if c else "FAIL ")+n)
    if not c: fails.append(n)
def login(em,pw): return http("POST",URL+"/auth/v1/token?grant_type=password",body={"email":em,"password":pw})[1]["access_token"]
users=[];priv=None
try:
    td=login(os.environ["DEMO_EMAIL"],os.environ["DEMO_PASSWORD"])
    check("no token -> 401",http("POST",F,None,{},key=None)[0]==401)
    check("garbage token -> 401",rpc("not-a-jwt","tools/list")[0]==401)
    check("anon key as bearer -> 401",rpc(ANON,"tools/list")[0]==401)
    check("GET -> 405",http("GET",F,td,key=None)[0]==405)
    check("OPTIONS (CORS preflight) ok",http("OPTIONS",F,key=None)[0] in (200,204))
    c,r=rpc(td,"initialize",{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}})
    check("initialize returns instructions",c==200 and len(r["result"]["instructions"])>200)
    c,r=rpc(td,"tools/list"); names=[t["name"] for t in r["result"]["tools"]]
    check("tools/list has the 7 tools",sorted(names)==sorted(["list_sessions","session_engineer_report","get_lap_summary","compare_laps","corner_report","find_braking_zones","lap_delta"]))
    check("bad json -> parse error",http("POST",F,td,raw=b"{nope",key=None)[1]["error"]["code"]==-32700)
    check("unknown method -> -32601",rpc(td,"nope")[1]["error"]["code"]==-32601)
    # demo user: sees every shared session (count taken from the DB)
    nshared=len(http("GET",URL+"/rest/v1/sessions?select=id&is_shared=eq.true",SVC,key=SVC)[1])
    e,t=call(td,"list_sessions",{}); sess=json.loads(t); check(f"demo sees the {nshared} shared sessions",not e and len(sess)==nshared)
    sid=[s for s in sess if s["best_lap_number"] and "2026-04" in s["source_file"]][0]["session_id"]
    e,t=call(td,"session_engineer_report",{"session_id":sid}); d=json.loads(t); check("session_engineer_report ideal gain 1.471",not e and abs(d["ideal_lap"]["gain_s"]-1.471)<0.01)
    e,t=call(td,"compare_laps",{"session_id":sid,"lap_a":6,"lap_b":3}); check("compare_laps B minus A has corners",not e and "corners" in json.loads(t))
    e,t=call(td,"get_lap_summary",{"session_id":sid,"lap_number":6}); check("get_lap_summary lap 6",not e and json.loads(t)["laps"][0]["lap_number"]==6)
    e,t=call(td,"corner_report",{"session_id":sid,"corner_index":1}); check("corner_report T1",not e)
    e,t=call(td,"find_braking_zones",{"session_id":sid}); check("find_braking_zones",not e)
    # largest real results: always complete JSON or a clean isError, never a cut-off payload
    lid=json.loads(call(td,"compare_laps",{"session_id":sid,"lap_a":6,"lap_b":3})[1])
    for nm,a in [("lap_delta",{"lap_a_id":lid["lap_a"]["lap_id"],"lap_b_id":lid["lap_b"]["lap_id"],"step_m":10}),("corner_report",{"session_id":sid}),("find_braking_zones",{"session_id":sid}),("session_engineer_report",{"session_id":sid})]:
        e,t=call(td,nm,a)
        try: ok=e is True or json.loads(t) is not None
        except Exception: ok=False
        check(f"{nm} biggest call is valid JSON or isError ({len(t)} chars)",ok)
    # vehicle types: kart / car / bike come from sessions.vehicle_type (009000) and the tools use it (010000)
    vt={x["source_file"]:x for x in sess}
    kart=vt.get("aim-sample-official-test.xrk",{}); bike=vt.get("aim-streettriple-jb-0058.xrk",{})
    check("list_sessions: official AIM sample is a kart",kart.get("vehicle_type")=="kart")
    e,t=call(td,"session_engineer_report",{"session_id":kart.get("session_id")}); d=json.loads(t) if not e else {}
    check("kart report: session.vehicle_type kart",(d.get("session") or {}).get("vehicle_type")=="kart")
    check("kart report: no corner lean",not any(c.get("lean_deg") or (c.get("best_lap") or {}).get("max_lean_deg") for c in d.get("corners") or []))
    check("kart report: summary says Kart log","Kart log" in json.dumps(d.get("summary")))
    # cross-vehicle: the MCP compare_laps takes one session, so kart vs bike goes through lap_delta (lap uuids)
    lid=lambda sid: http("GET",URL+f"/rest/v1/laps?select=id&session_id=eq.{sid}&lap_number=eq.2",td)[1][0]["id"]
    e,t=call(td,"lap_delta",{"lap_a_id":lid(kart["session_id"]),"lap_b_id":lid(bike["session_id"])})
    check("lap_delta kart vs bike is refused (error), not a trace",e is True or "error" in t[:200].lower())
    # validation
    check("non-uuid rejected",call(td,"get_lap_summary",{"session_id":"x'; drop table sessions;--"})[0] is True)
    check("lap out of range rejected",call(td,"compare_laps",{"session_id":sid,"lap_a":0,"lap_b":99})[0] is True)
    check("unknown argument rejected",call(td,"list_sessions",{"evil":1})[0] is True)
    # throwaway user: shared only, private invisible
    em=f"tmp-mcp-{secrets.token_hex(4)}@example.com"; pw=secrets.token_urlsafe(14)
    users.append(http("POST",URL+"/auth/v1/signup",body={"email":em,"password":pw})[1]); uid=(users[0].get("user") or users[0])["id"]; users[0]=uid
    tb=login(em,pw)
    dev=http("GET",URL+"/rest/v1/devices?select=id&kind=eq.lmu",SVC,key=SVC)[1][0]["id"]
    c,r=http("POST",URL+"/rest/v1/sessions?select=id",SVC,{"owner_id":os.environ["LOADER_OWNER_ID"],"device_id":dev,"source_file":"mcp-private","track":"x","vehicle":"x"},key=SVC,hdr={"Prefer":"return=representation"}); priv=r[0]["id"]
    e,t=call(tb,"list_sessions",{}); s2=json.loads(t); check(f"fresh user sees only the {nshared} shared",not e and len(s2)==nshared and priv not in t)
    e,t=call(tb,"get_lap_summary",{"session_id":priv}); check("fresh user cannot read someone's private session",("laps" not in t) or json.loads(t).get("laps") in ([],None))
    e,t=call(tb,"session_engineer_report",{"session_id":sid}); check("fresh user can use shared session",not e and "ideal_lap" in t)
finally:
    if priv: http("DELETE",URL+f"/rest/v1/sessions?id=eq.{priv}",SVC,key=SVC)
    for x in users: http("DELETE",URL+f"/auth/v1/admin/users/{x}",SVC,key=SVC)
print("ALL PASS" if not fails else "FAILED: "+"; ".join(fails)); sys.exit(1 if fails else 0)
PY
