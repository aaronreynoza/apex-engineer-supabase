#!/usr/bin/env bash
# Browser-import check: two throwaway users; user A imports web/static/templates/unified via the REST API
# with its own JWT (same calls as ImportSession.svelte). Needs .env (SUPABASE_URL, anon + service keys).
set -u
cd "$(dirname "$0")/../.."; set -a; . ./.env; set +a
python3 - <<'PY'
import json,csv,os,sys,time,urllib.request as u,secrets
URL=os.environ["SUPABASE_URL"]; ANON=os.environ["SUPABASE_ANON_KEY"]; SVC=os.environ["SUPABASE_SERVICE_ROLE_KEY"]
fails=[]
def req(m,path,tok=None,body=None,key=None,prefer=None):
    h={"apikey":key or ANON,"Authorization":"Bearer "+(tok or key or ANON),"Content-Type":"application/json"}
    if prefer: h["Prefer"]=prefer
    r=u.Request(URL+path,method=m,headers=h,data=json.dumps(body).encode() if body is not None else None)
    try:
        with u.urlopen(r) as f: t=f.read(); return f.status,(json.loads(t) if t else None)
    except u.HTTPError as e:
        t=e.read(); 
        try: return e.code,json.loads(t)
        except Exception: return e.code,t
def check(name,cond):
    print(("PASS " if cond else "FAIL ")+name); 
    if not cond: fails.append(name)
users=[]
def mkuser():
    em=f"tmp-imp-{secrets.token_hex(4)}@example.com"; pw=secrets.token_urlsafe(14)
    _,d=req("POST","/auth/v1/signup",body={"email":em,"password":pw}); uid=(d.get("user") or d)["id"]; users.append(uid)
    _,d=req("POST","/auth/v1/token?grant_type=password",body={"email":em,"password":pw}); return uid,d["access_token"]
try:
    A,ta=mkuser(); B,tb=mkuser()
    d="web/static/templates/unified/"
    s=json.load(open(d+"session.json")); laps=json.load(open(d+"laps.json"))
    rows=list(csv.DictReader(open(d+"samples.csv")))
    dev=req("GET","/rest/v1/devices?select=id&kind=eq."+s["device_kind"],ta)[1][0]["id"]
    base=dict(device_id=dev,source_file=s["source_file"],track=s["track"],vehicle=s["vehicle"],driver=s["driver"],started_at=s["started_at"],lap_count=len(laps),meta=s["meta"])
    # per-session vehicle type: kart accepted, unknown rejected
    c,r=req("POST","/rest/v1/sessions?select=id,vehicle_type",ta,dict(base,source_file="vt-kart",vehicle_type="kart"),prefer="return=representation"); check("vehicle_type kart accepted",c==201 and r[0]["vehicle_type"]=="kart")
    check("vehicle_type 'tractor' rejected",req("POST","/rest/v1/sessions",ta,dict(base,source_file="vt-bad",vehicle_type="tractor"))[0]>=400)
    req("DELETE","/rest/v1/sessions?source_file=eq.vt-kart",ta)
    # guards
    c,_=req("POST","/rest/v1/sessions",ta,dict(base,owner_id=B)); check("client-supplied other owner_id rejected",c in (401,403))
    c,_=req("POST","/rest/v1/sessions",ta,dict(base,is_shared=True)); check("client cannot create shared session",c>=400)
    # import
    c,r=req("POST","/rest/v1/sessions?select=id,owner_id,is_shared",ta,base,prefer="return=representation"); sid=r[0]["id"]
    check("session inserted, owner=self, private",c==201 and r[0]["owner_id"]==A and r[0]["is_shared"] is False)
    c,r=req("PATCH","/rest/v1/sessions?id=eq."+sid,ta,{"is_shared":True},prefer="return=representation"); check("owner cannot flip is_shared to true",c>=400)
    c,lr=req("POST","/rest/v1/laps?select=id,lap_number",ta,[dict(session_id=sid,**{k:l[k] for k in("lap_number","lap_time_s","is_valid")}) for l in laps],prefer="return=representation")
    lid={l["lap_number"]:l["id"] for l in lr}; check("laps inserted",c==201 and len(lid)==2)
    cols=["i","t","dist","x","y","lat","lon","speed","throttle","brake","gear","rpm","acc_lat","acc_long","steering","lean"]
    def row(r): 
        o={c:(float(r[c]) if r[c]!="" else None) for c in cols}; o["i"]=int(o["i"]); o["gear"]=None if o["gear"] is None else int(o["gear"]); o["lap_id"]=lid[int(r["lap_number"])]; return o
    ok=True
    for k in range(0,len(rows),2000):
        c,_x=req("POST","/rest/v1/samples",ta,[row(r) for r in rows[k:k+2000]]); ok&=(c==201)
        if c!=201: print("DEBUG",c,str(_x)[:300])
    check(f"samples inserted ({len(rows)})",ok)
    c,fin=req("POST","/rest/v1/rpc/finalize_import",ta,{"p_session_id":sid}); check("finalize_import ok",c==200 and fin.get("ok") is True and fin["analysis"]["corners"]>0)
    c,r=req("GET","/rest/v1/sessions?select=id,is_shared,best_lap_id&id=eq."+sid,ta); check("owner sees import, private, best lap set",len(r)==1 and not r[0]["is_shared"] and r[0]["best_lap_id"])
    c,r=req("GET","/rest/v1/lap_summary?select=lap_id&session_id=eq."+sid,ta); check("owner sees lap_summary",len(r)==2)
    # other user
    check("other user cannot see session",req("GET","/rest/v1/sessions?id=eq."+sid,tb)[1]==[])
    check("other user cannot see samples",req("GET","/rest/v1/samples?lap_id=eq."+lid[1],tb)[1]==[])
    check("other user cannot finalize it",req("POST","/rest/v1/rpc/finalize_import",tb,{"p_session_id":sid})[0]>=400)
    check("other user DELETE touches nothing",req("DELETE","/rest/v1/sessions?id=eq."+sid,tb,prefer="return=representation")[1]==[])
    check("other user cannot add samples to it",req("POST","/rest/v1/samples",tb,[dict(row(rows[0]),i=9000)])[0]>=400)
    check("other user cannot add laps to it",req("POST","/rest/v1/laps",tb,[dict(session_id=sid,lap_number=9,lap_time_s=1,is_valid=True)])[0]>=400)
    # owners cannot UPDATE child rows (e.g. move samples to another session)
    c,_=req("PATCH","/rest/v1/samples?lap_id=eq."+lid[1]+"&i=eq.0",ta,{"lap_id":lid[2]}); check("owner cannot UPDATE samples.lap_id",c>=400)
    c,_=req("PATCH","/rest/v1/laps?id=eq."+lid[1],ta,{"lap_time_s":1}); check("owner cannot UPDATE laps",c>=400)
    # limits
    codes=[req("POST","/rest/v1/sessions",ta,dict(base,source_file=f"x{k}"))[0] for k in range(5)]
    print("codes",codes); check("5-session cap enforced",codes[:4]==[201]*4 and codes[4]>=400)
    check("lap_number > 60 rejected",req("POST","/rest/v1/laps",ta,[dict(session_id=sid,lap_number=61,lap_time_s=1,is_valid=True)])[0]>=400)
    check("samples.i > 4000 rejected",req("POST","/rest/v1/samples",ta,[dict(row(rows[0]),i=4001)])[0]>=400)
    # empty import is rejected and cleaned up
    c,r=req("DELETE","/rest/v1/sessions?source_file=like.x*",ta,prefer="return=representation")
    c,r=req("POST","/rest/v1/sessions?select=id",ta,dict(base,source_file="empty"),prefer="return=representation")
    c,fin=req("POST","/rest/v1/rpc/finalize_import",ta,{"p_session_id":r[0]["id"]}); check("empty import rejected + removed",fin.get("ok") is False and req("GET","/rest/v1/sessions?id=eq."+r[0]["id"],ta)[1]==[])
    # write-path cap: direct inserts (skipping finalize_import) cannot exceed 60,000 samples per session
    req("DELETE","/rest/v1/sessions?source_file=like.x*",ta); req("DELETE","/rest/v1/sessions?source_file=eq.empty",ta)
    c,r=req("POST","/rest/v1/sessions?select=id",ta,dict(base,source_file="capbomb"),prefer="return=representation"); cid=r[0]["id"]
    c,lr=req("POST","/rest/v1/laps?select=id",ta,[dict(session_id=cid,lap_number=n,lap_time_s=90,is_valid=True) for n in range(1,21)],prefer="return=representation")
    cl=[l["id"] for l in lr]; fixed=dict(t=0,dist=0,speed=1,acc_lat=0,acc_long=0)
    allrows=[dict(lap_id=l,i=k,**fixed) for l in cl for k in range(3001)]   # 60,020 rows
    codes=[req("POST","/rest/v1/samples",ta,allrows[k:k+2000])[0] for k in range(0,len(allrows),2000)]
    check("direct inserts stop at the 60,000-sample cap",201 in codes and any(x>=400 for x in codes) and codes[:29]==[201]*29)
    n=req("GET","/rest/v1/samples?select=i&lap_id=in.("+",".join(cl)+")&limit=1",ta)  # still readable
    check("sample i > 4000 rejected",req("POST","/rest/v1/samples",ta,[dict(lap_id=cl[0],i=4001,**fixed)])[0]>=400)
    check("service role (loader path) bypasses the sample cap",req("POST","/rest/v1/samples",None,[dict(lap_id=cl[0],i=3500,**fixed)],key=SVC)[0]==201)
    req("DELETE","/rest/v1/sessions?id=eq."+cid,ta)
    # shared demo data untouched by a normal user
    shared=req("GET","/rest/v1/sessions?select=id&is_shared=eq.true",ta)[1]; check("A sees the 6 shared sessions + own import",len(shared)==6)
    check("A cannot delete a shared session",req("DELETE","/rest/v1/sessions?id=eq."+shared[0]["id"],ta,prefer="return=representation")[1]==[])
finally:
    for x in users: req("DELETE","/auth/v1/admin/users/"+x,key=SVC)
print("ALL PASS" if not fails else "FAILED: "+"; ".join(fails)); sys.exit(1 if fails else 0)
PY
