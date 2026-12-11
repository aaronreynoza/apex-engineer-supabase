// Replay helpers shared by the telemetry replay (sample index cursor) and Compare (distance cursor).

/** Index of the first point whose `key` is >= value (points sorted ascending by key). */
export function indexAt<T>(points: T[], value: number, key: (p: T) => number): number {
	let lo = 0, hi = points.length - 1;
	if (hi < 0) return 0;
	while (lo < hi) {
		const mid = (lo + hi) >> 1;
		if (key(points[mid]) < value) lo = mid + 1;
		else hi = mid;
	}
	return lo;
}

/** Sample index nearest to a lap distance in metres (used to carry the cursor between tabs). */
export function indexAtDistance(samples: { dist: number }[], dist: number | null): number {
	if (dist === null || !samples.length) return 0;
	return indexAt(samples, dist, (s) => s.dist);
}
