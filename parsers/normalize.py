"""Normalize raw telemetry (LMU DuckDB export, AIM .xrk) into the unified data model.

Output per session (see docs/DATAMODEL.md, "Normalized file format"):
  session.json, laps.json, samples.parquet, samples.csv

Samples are resampled to a 10 Hz grid per lap, SI units. A channel the device does not
provide is null for every sample; nothing is invented. Derived values (AIM lean) are
flagged in session.json -> meta.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import sys
from pathlib import Path

import numpy as np
import pyarrow as pa
import pyarrow.csv as pacsv
import pyarrow.parquet as pq

G = 9.80665
HZ = 10.0
SAMPLE_COLS = ["lap_number", "i", "t", "dist", "x", "y", "lat", "lon", "speed", "throttle", "brake",
               "gear", "rpm", "acc_lat", "acc_long", "steering", "lean"]
INT_COLS = {"lap_number": pa.int32(), "i": pa.int32(), "gear": pa.int16()}
F64_COLS = {"lat", "lon"}


# ---------- shared helpers ----------

class Series:
    """A channel on the session clock: times (s) and values."""

    def __init__(self, t, v, step=False):
        t = np.asarray(t, dtype=float)
        v = np.asarray(v, dtype=float)
        ok = np.isfinite(t) & np.isfinite(v)
        self.t, self.v, self.step = t[ok], v[ok], step

    def at(self, grid):
        if len(self.t) == 0:
            return np.full(len(grid), np.nan)
        if self.step:  # hold last value (gear)
            idx = np.clip(np.searchsorted(self.t, grid, side="right") - 1, 0, len(self.t) - 1)
            return self.v[idx]
        return np.interp(grid, self.t, self.v)


def enu(lat, lon, lat0, lon0):
    """Local metres east (x) / north (y) of a fixed origin (equirectangular, fine at track scale)."""
    r = 6378137.0
    x = np.radians(lon - lon0) * r * math.cos(math.radians(lat0))
    y = np.radians(lat - lat0) * r
    return x, y


def smooth(v, n):
    if n <= 1 or len(v) < n:
        return v
    return np.convolve(np.pad(v, n // 2, mode="edge"), np.ones(n) / n, mode="valid")[: len(v)]


def path_reference(t, x, y, speed):
    """Lateral (left-positive) and longitudinal accel implied by the driven path. Used only to
    detect the sign convention of the device's own channels, never written to the output."""
    xs, ys = smooth(x, 5), smooth(y, 5)
    heading = np.unwrap(np.arctan2(np.gradient(ys, t), np.gradient(xs, t)))
    yaw = smooth(np.gradient(heading, t), 5)
    return speed * yaw, smooth(np.gradient(speed, t), 5), yaw


def sign_vs(ref, v, mask):
    """+1 if v agrees in sign with ref, -1 if opposed, and the correlation behind that call."""
    m = mask & np.isfinite(ref) & np.isfinite(v)
    if m.sum() < 50 or np.std(v[m]) == 0 or np.std(ref[m]) == 0:
        return 1.0, None
    c = float(np.corrcoef(ref[m], v[m])[0, 1])
    return (1.0 if c >= 0 else -1.0), round(c, 3)


def build(segments, channels, out_dir, session, sector_times=None):
    """segments: [(t_start, t_end, lap_time_s, is_valid)] on the session clock.
    channels: {column: Series}; a missing column is written as null."""
    laps, cols = [], {c: [] for c in SAMPLE_COLS}
    for n, (t0, t1, lap_time, valid) in enumerate(segments, start=1):
        count = int(math.floor((t1 - t0) * HZ + 1e-6)) + 1
        rel = np.arange(count) / HZ
        grid = t0 + rel
        cols["lap_number"].append(np.full(count, n))
        cols["i"].append(np.arange(count))
        cols["t"].append(rel)
        for c in SAMPLE_COLS[3:]:
            s = channels.get(c)
            v = s.at(grid) if s is not None else np.full(count, np.nan)
            cols[c].append(v)
        # Distance since lap start, integrated from speed: the devices' own lap-distance channels
        # reset at slightly different instants than the lap boundary, which would go negative.
        spd = np.nan_to_num(cols["speed"][-1])
        cols["dist"][-1] = np.concatenate([[0.0], np.cumsum((spd[1:] + spd[:-1]) / 2 / HZ)])
        laps.append({"lap_number": n, "lap_time_s": round(float(lap_time), 3), "is_valid": bool(valid),
                     "sector_times_s": (sector_times or {}).get(n)})

    arrays = {}
    for c in SAMPLE_COLS:
        v = np.concatenate(cols[c]) if cols[c] else np.array([])
        if c in INT_COLS:
            mask = ~np.isfinite(v.astype(float))
            arrays[c] = pa.array(np.where(mask, 0, v).astype("int64"), mask=mask).cast(INT_COLS[c])
        else:
            typ = pa.float64() if c in F64_COLS else pa.float32()
            arrays[c] = pa.array(v, mask=~np.isfinite(v)).cast(typ)
    table = pa.table(arrays)

    valid_laps = [l for l in laps if l["is_valid"]]
    best = min(valid_laps, key=lambda l: l["lap_time_s"]) if valid_laps else None
    session["lap_count"] = len(laps)
    session["best_lap_number"] = best["lap_number"] if best else None
    session["meta"]["null_columns"] = [c for c in SAMPLE_COLS if table[c].null_count == table.num_rows]
    session["meta"]["sample_hz"] = HZ

    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "session.json").write_text(json.dumps(session, indent=2) + "\n")
    (out_dir / "laps.json").write_text(json.dumps(laps, indent=2) + "\n")
    pq.write_table(table, out_dir / "samples.parquet")
    pacsv.write_csv(table, out_dir / "samples.csv")
    return session, laps, table


# ---------- Le Mans Ultimate (DuckDB export) ----------

def parse_lmu(path: Path):
    import duckdb

    con = duckdb.connect(str(path), read_only=True)
    meta = dict(con.execute("select key, value from metadata").fetchall())
    freq = {n: (f, u) for n, f, u in con.execute("select channelName, frequency, unit from channelsList").fetchall()}
    clock = np.array(con.execute('select value from "GPS Time"').fetchall(), dtype=float)[:, 0]
    t_first, t_last = float(clock[0]), float(clock[-1])

    def chan(name, col="value", scale=1.0, step=False):
        """Fixed-rate channels carry no timestamps: sample k is at t_first + k / frequency."""
        v = np.array(con.execute(f'select "{col}" from "{name}"').fetchall(), dtype=float)[:, 0]
        return Series(t_first + np.arange(len(v)) / freq[name][0], v * scale, step)

    def event(name):
        rows = con.execute(f'select ts, value from "{name}" order by ts').fetchall()
        return [(float(a), float(b)) for a, b in rows]

    lat, lon = chan("GPS Latitude"), chan("GPS Longitude")
    lat0, lon0 = round(float(np.median(lat.v)), 1) + 0.0, round(float(np.median(lon.v)), 1) + 0.0
    x, y = enu(lat.v, lon.v, lat0, lon0)
    speed = chan("Ground Speed", scale=1 / 3.6)
    steer_unit = freq["Steering Pos"][1]
    steering = chan("Steering Pos", scale=0.01 if steer_unit == "%" else 1.0)
    # The export's labels are swapped: "G Force Lat" tracks d(speed)/dt (|r| ~ 0.99) and
    # "G Force Long" tracks speed * yaw rate. Map by what the channels measure, not their names.
    acc_lat, acc_long = chan("G Force Long", scale=G), chan("G Force Lat", scale=G)

    # Sign conventions: compare the game's channels to the driven path.
    ref_lat, ref_long, yaw = path_reference(lat.t, x, y, speed.at(lat.t))
    moving = speed.at(lat.t) > 10
    s_lat, c_lat = sign_vs(ref_lat, acc_lat.v, moving)
    s_long, c_long = sign_vs(ref_long, acc_long.v, moving)
    s_steer, c_steer = sign_vs(-yaw, steering.at(lat.t), moving)  # contract: left negative
    acc_lat.v, acc_long.v, steering.v = acc_lat.v * s_lat, acc_long.v * s_long, steering.v * s_steer

    # Gear is an event stream; drop the ~40 ms neutral blip the game logs during each shift.
    gear_ev = event("Gear")
    gear_ev = [g for k, g in enumerate(gear_ev)
               if not (g[1] == 0 and k + 1 < len(gear_ev) and gear_ev[k + 1][0] - g[0] < 0.3)]
    gear = Series([g[0] for g in gear_ev], [g[1] for g in gear_ev], step=True)

    # Lap boundaries: "Lap" events, plus start/finish crossings they miss (lap distance wraps
    # without a Lap event when the car first takes the start from the grid).
    lap_dist = chan("Lap Dist")
    bounds = [ts for ts, _ in event("Lap")[1:]]
    wraps = lap_dist.t[1:][np.diff(lap_dist.v) < -1000]
    bounds += [float(w) for w in wraps if all(abs(w - b) > 1.0 for b in bounds)]
    bounds = sorted(bounds)
    official = {round(ts, 2): v for ts, v in event("Lap Time") if v > 0}
    edges = [t_first] + bounds + [t_last]
    segments = []
    for k in range(len(edges) - 1):
        a, b = edges[k], edges[k + 1]
        complete = 0 < k < len(edges) - 2  # starts and ends on the start/finish line
        segments.append((a, b, official.get(round(b, 2), b - a) if complete else b - a, complete))

    started = dt.datetime.strptime(meta["RecordingTime"], "%Y-%m-%dT%H_%M_%SZ").replace(tzinfo=dt.timezone.utc)
    track_full = meta.get("TrackName", "")
    session = {
        "device_kind": "lmu",
        "vehicle_type": "car",
        "source_file": path.name,
        "track": "Imola" if "Enzo e Dino Ferrari" in track_full else track_full,
        "vehicle": meta.get("CarName"),
        "driver": meta.get("DriverName"),
        "started_at": started.isoformat(),
        "meta": {
            "track_full_name": track_full, "track_layout": meta.get("TrackLayout"),
            "session_type": meta.get("SessionType"), "car_class": meta.get("CarClass"),
            "weather": meta.get("WeatherConditions"),
            "xy_origin": {"lat": lat0, "lon": lon0},
            "xy_source": "ENU projection of the game's GPS channels; the game's lat/lon are not real-world "
                         "coordinates, so lat/lon are left null",
            "sign_checks": {"acc_lat": [s_lat, c_lat], "acc_long": [s_long, c_long], "steering": [s_steer, c_steer]},
            "acc_source": "acc_long <- 'G Force Lat', acc_lat <- 'G Force Long' (export labels are swapped; "
                          "verified against d(speed)/dt and the driven path, see sign_checks)",
            "steering_source_unit": steer_unit or "fraction",
            "lap_notes": "laps not starting and ending on the start/finish line (grid/formation, unfinished "
                         "last lap) are kept with is_valid=false",
        },
    }
    channels = {
        "x": Series(lat.t, x), "y": Series(lat.t, y),
        "speed": speed, "throttle": chan("Throttle Pos", scale=0.01), "brake": chan("Brake Pos", scale=0.01),
        "gear": gear, "rpm": chan("Engine RPM"), "acc_lat": acc_lat, "acc_long": acc_long, "steering": steering,
    }
    return segments, channels, session


# ---------- AIM .xrk (Triumph Street Triple) ----------

def parse_aim(path: Path):
    from libxrk import aim_xrk

    log = aim_xrk(str(path))
    md = log.metadata

    def chan(name, scale=1.0):
        if name not in log.channels:
            return None
        tbl = log.channels[name]
        t = tbl.column("timecodes").cast(pa.float64()).to_numpy() / 1000.0
        return Series(t, tbl.column(name).cast(pa.float64()).to_numpy() * scale)

    lat, lon, speed = chan("GPS Latitude"), chan("GPS Longitude"), chan("GPS Speed")
    lat0, lon0 = round(float(np.median(lat.v)), 1) + 0.0, round(float(np.median(lon.v)), 1) + 0.0
    x, y = enu(lat.v, lon.v, lat0, lon0)

    # GPS-derived accelerations: the logger's own accelerometer axes are not aligned with the
    # bike (InlineAcc never goes positive), so the GPS ones are the usable pair.
    acc_lat, acc_long = chan("GPS_LateralAcc", G), chan("GPS_InlineAcc", G)
    ref_lat, ref_long, _ = path_reference(lat.t, x, y, speed.at(lat.t))
    moving = speed.at(lat.t) > 8
    s_lat, c_lat = sign_vs(ref_lat, acc_lat.at(lat.t), moving)
    s_long, c_long = sign_vs(ref_long, acc_long.at(lat.t), moving)
    acc_lat.v, acc_long.v = acc_lat.v * s_lat, acc_long.v * s_long

    # Lean is not logged. Estimate it from steady-state cornering: tan(lean) = lateral accel / g.
    lean = Series(acc_lat.t, np.degrees(np.arctan2(smooth(acc_lat.v, 13), G)))

    def first(*names, scale=1.0):
        for n in names:
            c = chan(n, scale)
            if c is not None and len(c.v):
                return c, n
        return None, None

    # Channel names differ per AIM installation; map the common ones, leave the rest null.
    rpm, rpm_name = first("RPM", "RPM_ENG")
    throttle, throttle_name = first("POS_THROTTLE", "TPS", "Throttle", scale=0.01)
    gear, gear_name = first("GEAR", "Gear")
    if gear is not None:
        gear.step = True
    brake, brake_name = first("P_BRK_FRONT", "Brake Press", "BrakePress")
    brake_note = None
    if brake is not None:
        peak = float(np.percentile(brake.v, 99.5)) if len(brake.v) else 0.0
        if peak > 0:
            brake.v = np.clip(brake.v / peak, 0.0, 1.0)
            brake_note = f"{brake_name} normalised to 0..1 by the session's 99.5th percentile ({peak:.1f} bar)"
        else:
            brake = None
    rpm_note = None
    if rpm is not None and not np.any(rpm.v > 0):
        rpm, rpm_note = None, "RPM channel present but all zero (logger not wired to the ECU); written as null"

    raw_laps = log.laps.to_pylist()
    full = [l["end_time"] - l["start_time"] for l in raw_laps if l["lap_type"] == "full"]
    longest = max(full) if full else 0
    segments = []
    for l in raw_laps:
        a, b = l["start_time"] / 1000.0, l["end_time"] / 1000.0
        valid = l["lap_type"] == "full" and (b - a) * 1000 >= 0.7 * longest  # drop cut-off final laps
        segments.append((a, b, b - a, valid))

    started = None
    if "GPS_Week" in log.channels and "GPS_ITOW" in log.channels:
        week, itow = chan("GPS_Week"), chan("GPS_ITOW")
        gps = dt.datetime(1980, 1, 6, tzinfo=dt.timezone.utc) + dt.timedelta(
            weeks=float(week.v[0]), milliseconds=float(itow.v[0]) - itow.t[0] * 1000.0)
        started = (gps - dt.timedelta(seconds=18)).replace(microsecond=0).isoformat()  # GPS -> UTC leap seconds

    venue = md.get("Venue")
    vehicle_raw = (md.get("Vehicle") or "").strip()
    is_street_triple = "street triple" in vehicle_raw.lower()
    vehicle = "Triumph Street Triple" if is_street_triple else (vehicle_raw or "Unknown vehicle (AIM log)")
    names = {n.lower() for n in log.channels}
    four_wheels = sum(1 for n in names if n.startswith("v_whl_") or n.startswith("wheel speed")) >= 4
    if is_street_triple:
        vehicle_type, vehicle_type_basis = "motorcycle", "vehicle name in the log"
    elif "kart" in f"{venue or ''} {vehicle_raw} {md.get('Series') or ''}".lower():
        vehicle_type, vehicle_type_basis = "kart", "venue/vehicle/series name mentions kart"
    elif four_wheels or "a_ste" in names or "steering" in names:
        vehicle_type, vehicle_type_basis = "car", "log has four wheel-speed or steering-angle channels"
    else:
        vehicle_type, vehicle_type_basis = None, "the log does not say"
    if vehicle_type != "motorcycle":
        lean = None  # lean from lateral accel only means something on a motorcycle
    session = {
        "device_kind": "aim_xrk",
        "vehicle_type": vehicle_type,
        "source_file": path.name,
        "track": "El Jabali" if venue == "JB" else venue,
        "vehicle": vehicle,
        "driver": md.get("Driver"),
        "started_at": started,
        "meta": {
            "venue": venue, "session_name": md.get("Session"), "series": md.get("Series"),
            "log_date_local": md.get("Log Date"), "log_time_local": md.get("Log Time"),
            "gps_receiver": md.get("GPS Receiver"), "logger_id": md.get("Logger ID"),
            "xy_origin": {"lat": lat0, "lon": lon0},
            "acc_source": "GPS_LateralAcc / GPS_InlineAcc",
            "sign_checks": {"acc_lat": [s_lat, c_lat], "acc_long": [s_long, c_long]},
            "lean_source": ("estimated: atan(acc_lat / g) on 0.5 s smoothed GPS lateral accel (= speed x yaw rate), "
                            "positive = leaning left; not a measured channel") if lean is not None
                           else "not computed: vehicle is not a known motorcycle",
            "vehicle_type_basis": vehicle_type_basis,
            "channel_map": {"rpm": rpm_name, "throttle": throttle_name, "gear": gear_name, "brake": brake_name},
            "brake_note": brake_note,
            "not_logged": [n for n, c in [("throttle", throttle), ("brake", brake), ("gear", gear), ("rpm", rpm)] if c is None]
                          + ["steering"],
            "rpm_note": rpm_note,
            "lap_types": [l["lap_type"] for l in raw_laps],
        },
    }
    channels = {
        "x": Series(lat.t, x), "y": Series(lat.t, y), "lat": lat, "lon": lon,
        "speed": speed, "rpm": rpm, "throttle": throttle, "brake": brake, "gear": gear,
        "acc_lat": acc_lat, "acc_long": acc_long, "lean": lean,
    }
    return segments, {k: v for k, v in channels.items() if v is not None}, session


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("file", type=Path)
    ap.add_argument("--out", type=Path, required=True, help="output directory, e.g. out/<name>/")
    args = ap.parse_args(argv)
    suffix = args.file.suffix.lower()
    if suffix == ".duckdb":
        segments, channels, session = parse_lmu(args.file)
    elif suffix in (".xrk", ".xrz"):
        segments, channels, session = parse_aim(args.file)
    else:
        sys.exit(f"unsupported file type: {args.file}")
    session, laps, table = build(segments, channels, args.out, session)
    print(f"{args.file.name}: {len(laps)} laps ({sum(l['is_valid'] for l in laps)} valid), "
          f"{table.num_rows} samples -> {args.out}")
    print("  null columns:", ", ".join(session["meta"]["null_columns"]) or "none")
    print("  sign checks [applied sign, correlation with path]:", session["meta"]["sign_checks"])


if __name__ == "__main__":
    main()
