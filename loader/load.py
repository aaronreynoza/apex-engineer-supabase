#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.10"
# dependencies = ["psycopg[binary]>=3.1"]
# ///
"""Load normalized sessions (out/<name>/) into Postgres/Supabase.

Usage: loader/load.py out/<name> [out/<name> ...]
Env (from .env or shell): DATABASE_URL (Supabase direct/pooler connection string, postgres role),
LOADER_OWNER_ID (auth.users.id that will own the sessions).
Re-running replaces the session with the same (owner, source_file).
"""
import csv, json, os, sys
from pathlib import Path
import psycopg

COLS = ["lap_number","i","t","dist","x","y","lat","lon","speed","throttle","brake","gear",
        "rpm","acc_lat","acc_long","steering","lean"]

def load_env():
    p = Path(__file__).resolve().parent.parent / ".env"
    if p.exists():
        for line in p.read_text().splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                os.environ.setdefault(k.strip(), v.strip().strip('"').strip("'"))

def load_one(conn, owner, d: Path):
    s = json.loads((d / "session.json").read_text())
    laps = json.loads((d / "laps.json").read_text())
    with conn.transaction(), conn.cursor() as cur:
        # Replacing a session keeps its sharing flag; first load uses LOADER_SHARED (default: private).
        cur.execute("delete from public.sessions where owner_id=%s and source_file=%s returning is_shared, vehicle_type",
                    (owner, s["source_file"]))
        prev = cur.fetchone()
        shared = prev[0] if prev else os.environ.get("LOADER_SHARED", "").lower() in ("1", "true", "yes")
        vt = s.get("vehicle_type") or (prev[1] if prev else None)   # replacing keeps a previously set type
        if vt is not None and vt not in ("car", "motorcycle", "kart"):
            raise SystemExit(f"{d.name}: vehicle_type must be car, motorcycle or kart (got {vt!r})")
        cur.execute("select id from public.devices where kind=%s", (s["device_kind"],))
        device_id = cur.fetchone()[0]
        cur.execute("""insert into public.sessions(owner_id,device_id,source_file,track,vehicle,driver,
                       started_at,lap_count,meta,is_shared,vehicle_type) values (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s) returning id""",
                    (owner, device_id, s["source_file"], s["track"], s["vehicle"], s.get("driver"),
                     s.get("started_at"), s["lap_count"], json.dumps(s.get("meta") or {}), shared, vt))
        sid = cur.fetchone()[0]
        lap_ids = {}
        for l in laps:
            cur.execute("""insert into public.laps(session_id,lap_number,lap_time_s,is_valid,sector_times_s)
                           values (%s,%s,%s,%s,%s) returning id""",
                        (sid, l["lap_number"], l["lap_time_s"], l["is_valid"], l.get("sector_times_s")))
            lap_ids[l["lap_number"]] = cur.fetchone()[0]
        best = s.get("best_lap_number")
        if best is not None:
            cur.execute("update public.sessions set best_lap_id=%s where id=%s", (lap_ids[best], sid))
        n = 0
        with cur.copy("copy public.samples (lap_id,i,t,dist,x,y,lat,lon,speed,throttle,brake,gear,"
                      "rpm,acc_lat,acc_long,steering,lean) from stdin") as cp:
            with open(d / "samples.csv", newline="") as f:
                for row in csv.DictReader(f):
                    vals = [row[c] if row[c] != "" else None for c in COLS]
                    vals[0] = lap_ids[int(vals[0])]
                    cp.write_row(vals)
                    n += 1
        # Race-engineer analysis (braking_zones, corners, best_lap_id): supabase/migrations/*_engineer.sql
        cur.execute("select public.compute_session_analysis(%s)", (sid,))
        analysis = cur.fetchone()[0]
    print(f"{d.name}: session {sid}, {len(laps)} laps, {n} samples, "
          f"{analysis['braking_zones']} braking zones, {analysis['corners']} corners")

def main():
    load_env()
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    owner, url = os.environ.get("LOADER_OWNER_ID"), os.environ.get("DATABASE_URL")
    if not owner or not url:
        sys.exit("Set DATABASE_URL and LOADER_OWNER_ID (see .env.example)")
    with psycopg.connect(url) as conn:
        for p in sys.argv[1:]:
            load_one(conn, owner, Path(p))

if __name__ == "__main__":
    main()
