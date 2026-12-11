#!/usr/bin/env python3
"""Independent RLS proof of race-engineer-mcp: two fresh signup users A and B each own one PRIVATE clone of a real
session. Through every MCP tool, A must see shared + own A only, never B's. Cleans up users and clones.
Never prints keys or tokens."""
import json, os, secrets, subprocess, sys, urllib.request as u

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
env = {}
for line in open(ROOT + "/.env"):
    line = line.strip()
    if line and not line.startswith("#") and "=" in line:
        k, v = line.split("=", 1); env[k] = v.strip().strip('"').strip("'")
URL, ANON, SVC, DB = env["SUPABASE_URL"], env["SUPABASE_ANON_KEY"], env["SUPABASE_SERVICE_ROLE_KEY"], env["DATABASE_URL"]
F = URL + "/functions/v1/race-engineer-mcp"
SRC_FILE = "aim-streettriple-jb-0056.xrk"  # small bike session (3 laps), cloned privately per user
fails = []

def http(method, url, tok=None, body=None, key=ANON):
    h = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
    if key: h["apikey"] = key
    if tok: h["Authorization"] = "Bearer " + tok
    r = u.Request(url, method=method, headers=h, data=json.dumps(body).encode() if body is not None else None)
    try:
        with u.urlopen(r) as f:
            t = f.read(); return f.status, (json.loads(t) if t else None)
    except u.HTTPError as e:
        t = e.read()
        try: return e.code, json.loads(t)
        except Exception: return e.code, t

def call(tok, name, args):
    c, r = http("POST", F, tok, {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": args}}, key=None)
    res = r["result"]; t = res["content"][0]["text"]
    return res["isError"], t

def psql(sql):
    r = subprocess.run(["psql", DB, "-v", "ON_ERROR_STOP=1", "-Atqc", sql], capture_output=True, text=True)
    if r.returncode: raise RuntimeError("psql failed: " + r.stderr.strip()[:500])
    return r.stdout.strip()

def check(name, ok, detail=""):
    print(("PASS " if ok else "FAIL ") + name + (f"  [{detail}]" if detail and not ok else ""))
    if not ok: fails.append(name)

def clone_for(uid, tag):
    return psql(f"""
create temp table lm as select id old, gen_random_uuid() new from laps where session_id='{SRC}';
create temp table sm as select gen_random_uuid() new;
insert into sessions(id, owner_id, device_id, source_file, track, vehicle, vehicle_type, driver, started_at, lap_count, best_lap_id, meta, is_shared)
  select (select new from sm), '{uid}', device_id, 'mcp-rls-proof-{tag}', track, vehicle, vehicle_type, driver, started_at, lap_count,
         null, meta, false from sessions where id='{SRC}';
insert into laps(id, session_id, lap_number, lap_time_s, is_valid, sector_times_s)
  select lm.new, (select new from sm), lap_number, lap_time_s, is_valid, sector_times_s from laps join lm on lm.old=laps.id;
insert into samples(lap_id,i,t,dist,x,y,lat,lon,speed,throttle,brake,gear,rpm,acc_lat,acc_long,steering,lean)
  select lm.new,i,t,dist,x,y,lat,lon,speed,throttle,brake,gear,rpm,acc_lat,acc_long,steering,lean from samples join lm on lm.old=samples.lap_id;
insert into braking_zones(lap_id,zone_index,start_i,end_i,start_dist,entry_speed,min_speed,peak_decel,x,y)
  select lm.new,zone_index,start_i,end_i,start_dist,entry_speed,min_speed,peak_decel,x,y from braking_zones join lm on lm.old=braking_zones.lap_id;
insert into corners(session_id,corner_index,name,apex_x,apex_y,start_dist,end_dist)
  select (select new from sm),corner_index,name,apex_x,apex_y,start_dist,end_dist from corners where session_id='{SRC}';
update sessions set best_lap_id=(select new from lm where old=(select best_lap_id from sessions where id='{SRC}')) where id=(select new from sm);
select new from sm;""").splitlines()[-1]

def drop(sid):
    psql(f"""delete from samples where lap_id in (select id from laps where session_id='{sid}');
delete from braking_zones where lap_id in (select id from laps where session_id='{sid}');
delete from corners where session_id='{sid}'; update sessions set best_lap_id=null where id='{sid}';
delete from laps where session_id='{sid}'; delete from sessions where id='{sid}';""")

SRC = psql(f"select id from sessions where source_file='{SRC_FILE}' and is_shared")
users, sess = [], []
try:
    toks, uids = {}, {}
    for tag in "AB":
        em, pw = f"tmp-mcp-proof-{secrets.token_hex(4)}@example.com", secrets.token_urlsafe(16)
        c, r = http("POST", URL + "/auth/v1/signup", body={"email": em, "password": pw})
        uid = (r.get("user") or r)["id"]; users.append(uid); uids[tag] = uid
        toks[tag] = http("POST", URL + "/auth/v1/token?grant_type=password", body={"email": em, "password": pw})[1]["access_token"]
        sid = clone_for(uid, tag); sess.append(sid); uids[tag + "s"] = sid
    shared = set(psql("select id from sessions where is_shared").split())
    A, B, As, Bs = toks["A"], toks["B"], uids["As"], uids["Bs"]
    Blaps = psql(f"select id from laps where session_id='{Bs}' order by lap_number").split()

    e, t = call(A, "list_sessions", {}); ids = {s["session_id"] for s in json.loads(t)}
    check("list_sessions: A sees own private session", As in ids)
    check("list_sessions: A does NOT see B's private session", Bs not in ids)
    check("list_sessions: A sees nothing outside shared + own", ids <= shared | {As}, str(ids - shared - {As}))
    e, t = call(B, "list_sessions", {}); idsB = {s["session_id"] for s in json.loads(t)}
    check("list_sessions: B sees own, not A's", Bs in idsB and As not in idsB)

    # own data works through every tool
    e, t = call(A, "session_engineer_report", {"session_id": As}); check("A session_engineer_report on own", not e and json.loads(t).get("best_lap"), t[:120])
    e, t = call(A, "get_lap_summary", {"session_id": As}); check("A get_lap_summary on own", not e and len(json.loads(t)["laps"]) == 3, t[:120])
    e, t = call(A, "compare_laps", {"session_id": As, "lap_a": 2, "lap_b": 3}); check("A compare_laps on own", not e and json.loads(t).get("corners"), t[:120])
    e, t = call(A, "corner_report", {"session_id": As}); check("A corner_report on own", not e and json.loads(t).get("corners"), t[:120])
    e, t = call(A, "find_braking_zones", {"session_id": As}); check("A find_braking_zones on own", not e and json.loads(t).get("zones"), t[:120])

    # B's private data is invisible to A through every tool
    def empty(e, t):
        if e: return True
        try: d = json.loads(t)
        except Exception: return False
        if d is None: return True
        if isinstance(d, dict):
            for k in ("laps", "corners", "zones", "points", "lap_a", "lap_b", "best_lap", "ideal_lap"):
                if d.get(k): return False
        return not (isinstance(d, list) and d)
    for name, args in [("session_engineer_report", {"session_id": Bs}), ("get_lap_summary", {"session_id": Bs}),
                       ("get_lap_summary", {"session_id": Bs, "lap_number": 2}), ("compare_laps", {"session_id": Bs, "lap_a": 2, "lap_b": 3}),
                       ("corner_report", {"session_id": Bs}), ("find_braking_zones", {"session_id": Bs}),
                       ("find_braking_zones", {"lap_id": Blaps[1]}), ("lap_delta", {"lap_a_id": Blaps[1], "lap_b_id": Blaps[2]})]:
        e, t = call(A, name, args); check(f"A cannot read B via {name}({','.join(args)})", empty(e, t), t[:160])
    # sanity: B CAN read its own via lap_delta (so the empty result above is RLS, not a broken tool)
    e, t = call(B, "lap_delta", {"lap_a_id": Blaps[1], "lap_b_id": Blaps[2]}); check("B lap_delta on own returns data", not empty(e, t), t[:160])
    # shared still usable by a fresh user
    sh = psql("select id from sessions where source_file='aim-streettriple-jb-0058.xrk' and is_shared")
    e, t = call(A, "session_engineer_report", {"session_id": sh}); check("A can use a shared session", not e and json.loads(t).get("ideal_lap"), t[:120])
finally:
    for s in sess: drop(s)
    for x in users: http("DELETE", URL + f"/auth/v1/admin/users/{x}", SVC, key=SVC)
    left = psql("select count(*) from sessions where source_file like 'mcp-rls-proof-%'")
    print("cleanup: proof sessions left =", left, "; users deleted =", len(users))
print("ALL PASS" if not fails else "FAILED: " + "; ".join(fails)); sys.exit(1 if fails else 0)
