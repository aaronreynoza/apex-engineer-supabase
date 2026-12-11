// Georeferencing for sim (LMU) world x/y -> lat/lon. Similarity transform (scale, rotation, translation)
// fitted by ICP against the OSM highway=raceway geometry of the circuit; local ENU metres around (lat0, lon0).
// Stored per session in sessions.meta.georef (same shape); falls back to the per-track table below.
export type Georef = { scale: number; R: number[][]; t: number[]; lat0: number; lon0: number; median_err_m?: number };

export const TRACK_GEOREF: Record<string, Georef> = {
	imola: {
		scale: 0.9961640577950445,
		R: [[0.9995014151337044, 0.031574058112994574], [-0.03157405811299447, 0.9995014151337042]],
		t: [2.077039387981415, 6.510115496374112],
		lat0: 44.3439, lon0: 11.7167, median_err_m: 3.5
	}
};

export function georefFor(track: string | null | undefined, meta?: any): Georef | null {
	if (meta?.georef?.R) return meta.georef as Georef;
	const k = (track ?? '').toLowerCase();
	for (const name in TRACK_GEOREF) if (k.includes(name)) return TRACK_GEOREF[name];
	return null;
}

export function xyToLatLon(x: number, y: number, g: Georef): [number, number] {
	const e = g.scale * (g.R[0][0] * x + g.R[0][1] * y) + g.t[0];
	const n = g.scale * (g.R[1][0] * x + g.R[1][1] * y) + g.t[1];
	const Rm = 6371000;
	return [g.lat0 + (n / Rm) * 180 / Math.PI, g.lon0 + (e / (Rm * Math.cos((g.lat0 * Math.PI) / 180))) * 180 / Math.PI];
}

// Fill lat/lon from x/y when the device has no GPS (LMU). Samples that already have GPS pass through.
export function withGeo<T extends { x?: number | null; y?: number | null; lat: number | null; lon: number | null }>(samples: T[], g: Georef | null): T[] {
	if (!g) return samples;
	return samples.map((s) => {
		if (s.lat !== null && s.lon !== null) return s;
		if (s.x === null || s.x === undefined || s.y === null || s.y === undefined) return s;
		const [lat, lon] = xyToLatLon(s.x, s.y, g);
		return { ...s, lat, lon };
	});
}
