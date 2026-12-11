// Engineer hints in the UI language (ES default / EN), rebuilt on the client from the structured numbers the SQL
// functions return. Same thresholds as the SQL text (supabase/migrations/*_engineer_fixes.sql compare_laps hints,
// *_engineer_report.sql suggestions/summary), so the web and the MCP say the same thing; the MCP's English text is
// translated by Claude (server instructions). Units stay km/h, m, s, g, °.
import type { Lang } from '$lib/i18n';

type N = number | null | undefined;
const has = (v: N): v is number => v !== null && v !== undefined && !Number.isNaN(Number(v));
const fmt = (lang: Lang, v: number, digits = 0) =>
	new Intl.NumberFormat(lang === 'es' ? 'es-SV' : 'en-US', { minimumFractionDigits: digits, maximumFractionDigits: digits }).format(v);

/** compare_laps corner row (lap B minus lap A). */
export type CompareCorner = {
	brake_point_diff_m: N; min_speed_diff_kmh: N; exit_speed_diff_kmh: N; drive_point_diff_m: N; lean_diff_deg: N;
};

/** Plain-language hint for why lap B lost time in a corner (mirrors compare_laps biggest_losses.hint). */
export function compareHint(c: CompareCorner, lang: Lang): string {
	const es = lang === 'es';
	const f = (v: number, d = 1) => fmt(lang, v, d);
	const out: string[] = [];
	const bp = c.brake_point_diff_m, vmin = c.min_speed_diff_kmh, vout = c.exit_speed_diff_kmh, drive = c.drive_point_diff_m, lean = c.lean_diff_deg;
	if (has(bp) && bp < -5) out.push(es ? `Frenó ${f(-bp, 0)} m antes.` : `Braked ${f(-bp, 0)} m earlier.`);
	else if (has(bp) && bp > 5) out.push(es ? `Frenó ${f(bp, 0)} m después (revisa si se pasó).` : `Braked ${f(bp, 0)} m later (check if it overshot).`);
	if (has(vmin) && vmin < -2) out.push(es ? `Velocidad mínima ${f(-vmin)} km/h menor: frenó de más en la entrada.` : `Min speed ${f(-vmin)} km/h lower: over-slowed the entry.`);
	else if (has(vmin) && vmin > 2) out.push(es ? `Llevó ${f(vmin)} km/h más de velocidad mínima.` : `Carried ${f(vmin)} km/h more min speed.`);
	if (has(vout) && vout < -2) out.push(es ? `Salida ${f(-vout)} km/h más lenta: cuesta en la recta siguiente.` : `Exit ${f(-vout)} km/h slower: hurts the next straight.`);
	if (has(drive) && drive > 10) out.push(es ? `Aceleró ${f(drive, 0)} m más tarde.` : `Back on the power ${f(drive, 0)} m later.`);
	if (has(lean) && lean < -3) out.push(es ? `${f(-lean)}° menos de inclinación: más inclinación lleva más velocidad.` : `Used ${f(-lean)}° less lean: more lean carries more speed.`);
	if (Math.abs(bp ?? 0) <= 5 && Math.abs(vmin ?? 0) <= 2 && (lean ?? 0) >= -3)
		out.push(es ? 'Punto de frenado y velocidad mínima parecidos: el tiempo se perdió en la trazada/rotación a media curva, compara la línea en el mapa.'
			: 'Similar brake point and min speed: time lost in the line/rotation mid-corner, compare the racing line on the map.');
	return out.join(' ');
}

/** session_engineer_report corner (vs_fastest = fastest clean lap minus best lap). */
export type ReportCorner = {
	corner: string; gain_s: number; fastest_lap: number;
	vs_fastest: { brake_later_m: N; min_speed_kmh: N; exit_speed_kmh: N; drive_point_m: N; lean_deg: N };
	braking?: { brake_point_sd_m: N } | null; min_speed_sd_kmh?: N; lean?: { sd_deg: N; max_deg?: N } | null;
	peak_decel_g?: N; max_lean_deg?: N;
};

/** "T6: brake 8 m later, carry +19 km/h to the apex, like lap 4 (0.743 s)." or null (mirrors report suggestion). */
export function cornerSuggestion(c: ReportCorner, bestLap: number | null | undefined, lang: Lang): string | null {
	if (!(c.gain_s >= 0.03) || c.fastest_lap === bestLap) return null;
	const es = lang === 'es';
	const f = (v: number, d = 0) => fmt(lang, v, d);
	const v = c.vs_fastest ?? ({} as ReportCorner['vs_fastest']);
	const bp = v.brake_later_m, vmin = v.min_speed_kmh, vout = v.exit_speed_kmh, drive = v.drive_point_m, lean = v.lean_deg;
	const parts: string[] = [];
	if (has(bp) && bp > 3) parts.push(es ? `frena ${f(bp)} m más tarde` : `brake ${f(bp)} m later`);
	else if (has(bp) && bp < -3) parts.push(es ? `frena ${f(-bp)} m antes` : `brake ${f(-bp)} m earlier`);
	if (has(vmin) && vmin > 1) parts.push(es ? `lleva +${f(vmin)} km/h al vértice` : `carry +${f(vmin)} km/h to the apex`);
	if (has(vout) && vout > 1) parts.push(es ? `sal con +${f(vout)} km/h` : `exit +${f(vout)} km/h`);
	if (has(drive) && drive < -5) parts.push(es ? `acelera ${f(-drive)} m antes` : `pick up the throttle ${f(-drive)} m earlier`);
	if (has(lean) && lean > 2) parts.push(es ? `usa +${f(lean)}° de inclinación` : `use +${f(lean)}° lean`);
	if (Math.abs(bp ?? 0) <= 3 && (vmin ?? 0) <= 1 && (vout ?? 0) <= 1)
		parts.push(es ? 'mismo punto de frenado y velocidades: trazada más limpia' : 'same brake point and speeds, so a tidier line');
	const like = es ? `como en la vuelta ${c.fastest_lap}` : `like lap ${c.fastest_lap}`;
	return `${c.corner}: ${parts.join(', ')}, ${like} (${fmt(lang, c.gain_s, 3)} s).`;
}

/** Consistency note for a corner (mirrors report consistency_note), or ''. */
export function consistencyNote(c: ReportCorner, lang: Lang): string {
	const es = lang === 'es';
	const f = (v: number) => fmt(lang, v, 0);
	const out: string[] = [];
	const bpsd = c.braking?.brake_point_sd_m, vsd = c.min_speed_sd_kmh, lsd = c.lean?.sd_deg;
	if (has(bpsd) && bpsd >= 10) out.push(es ? `El punto de frenado varía ±${f(bpsd)} m: elige una referencia fija.` : `Brake point spreads ±${f(bpsd)} m: pick a fixed marker.`);
	if (has(vsd) && vsd >= 4) out.push(es ? `La velocidad en el vértice varía ±${f(vsd)} km/h.` : `Apex speed varies ±${f(vsd)} km/h.`);
	if (has(lsd) && lsd >= 3) out.push(es ? `La inclinación varía ±${f(lsd)}°.` : `Lean varies ±${f(lsd)}°.`);
	return out.join(' ');
}

export type ReportForSummary = {
	session: { vehicle_type: string };
	best_lap: { lap_number: number; lap_time_s: number } | null;
	ideal_lap: { ideal_lap_time_s: number; gain_s: number } | null;
	consistency: { clean_laps: number; lap_time_stddev_s: number | null };
	corners: (ReportCorner & { braking: { brake_point_sd_m: N; peak_decel_g_avg?: N } | null })[];
};

/** Summary lines (mirrors report summary). */
export function reportSummary(r: ReportForSummary, lang: Lang): string[] {
	const es = lang === 'es';
	const f = (v: number, d = 3) => fmt(lang, v, d);
	const out: string[] = [];
	const corners = r.corners ?? [];
	if (!r.best_lap) out.push(es ? 'No hay una vuelta completa válida en esta sesión: sin tiempos de vuelta ni vuelta ideal, solo datos parciales.'
		: 'No complete valid lap in this session: no lap times or ideal lap, only partial-lap data.');
	else {
		const gain = r.ideal_lap?.gain_s ?? 0;
		const ideal = r.ideal_lap?.ideal_lap_time_s ?? r.best_lap.lap_time_s - gain;
		out.push(es
			? `Mejor vuelta ${r.best_lap.lap_number}: ${f(r.best_lap.lap_time_s)} s; vuelta ideal ${f(ideal)} s (${f(gain)} s por ganar en ${corners.length} curvas).`
			: `Best lap ${r.best_lap.lap_number}: ${f(r.best_lap.lap_time_s)} s; ideal lap ${f(ideal)} s (${f(gain)} s on the table across ${corners.length} corners).`);
	}
	if (r.consistency?.clean_laps >= 2 && has(r.consistency.lap_time_stddev_s))
		out.push(es ? `${r.consistency.clean_laps} vueltas limpias, dispersión de tiempos ±${f(r.consistency.lap_time_stddev_s)} s.`
			: `${r.consistency.clean_laps} clean laps, lap-time spread ±${f(r.consistency.lap_time_stddev_s)} s.`);
	const top = [...corners].filter((c) => c.gain_s > 0).sort((a, b) => b.gain_s - a.gain_s).slice(0, 3);
	if (top.length) out.push((es ? 'Mayores ganancias: ' : 'Biggest gains: ') + top.map((c) => `${c.corner} ${f(c.gain_s)} s`).join(', ') + '.');
	const incons = [...corners].filter((c) => has(c.braking?.brake_point_sd_m) && (c.braking!.brake_point_sd_m as number) >= 10)
		.sort((a, b) => (b.braking!.brake_point_sd_m as number) - (a.braking!.brake_point_sd_m as number))[0];
	if (incons) out.push((es ? 'Frenada menos consistente: ' : 'Least consistent braking: ') + `${incons.corner} (±${f(incons.braking!.brake_point_sd_m as number, 0)} m).`);
	if (r.session?.vehicle_type === 'motorcycle') {
		const leans = corners.map((c) => c.lean?.max_deg).filter(has);
		const max = leans.length ? f(Math.max(...leans), 1) : 'n/d';
		out.push(es ? `Registro de moto: frenada inferida de la desaceleración, inclinación de la g lateral; inclinación máxima ${max}°.`
			: `Bike log: braking inferred from deceleration, lean from lateral g; max lean ${max}°.`);
	} else if (corners.length) {
		const g = corners.map((c) => c.braking?.peak_decel_g_avg).filter(has);
		const kart = r.session?.vehicle_type === 'kart';
		if (g.length) out.push(es ? `Registro de ${kart ? 'kart' : 'auto'}: frenada pico promedio ${f(g.reduce((a, b) => a + b, 0) / g.length, 2)} g en las zonas de frenado.`
			: `${kart ? 'Kart' : 'Car'} log: average peak braking ${f(g.reduce((a, b) => a + b, 0) / g.length, 2)} g in the braking zones.`);
	}
	return out;
}
