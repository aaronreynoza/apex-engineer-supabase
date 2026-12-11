<script lang="ts">
	// Engineer tab: renders public.session_engineer_report(p_session_id) (supabase/migrations/*_engineer_report.sql).
	// Self-contained: give it the signed-in Supabase client and a session id. RLS applies (security invoker rpc).
	import type { SupabaseClient } from '@supabase/supabase-js';
	import { lang } from '$lib/i18n';
	import { cornerSuggestion, consistencyNote, reportSummary } from '$lib/engineerHints';

	type Corner = {
		corner_index: number;
		corner: string;
		gain_s: number;
		fastest_lap: number;
		time_in_corner_s: number;
		brake_point_m: number | null;
		entry_speed_kmh: number | null;
		min_speed_kmh: number | null;
		exit_speed_kmh: number | null;
		drive_point_m: number | null;
		peak_decel_g: number | null;
		max_lean_deg: number | null;
		vs_fastest: { brake_later_m: number | null; min_speed_kmh: number | null; exit_speed_kmh: number | null; drive_point_m: number | null; lean_deg: number | null };
		braking: { brake_point_sd_m: number | null; brake_point_range_m: number | null; peak_decel_g_avg: number | null; peak_decel_g_max: number | null };
		min_speed_sd_kmh: number | null;
		lean: { avg_deg: number; sd_deg: number | null; max_deg: number } | null;
		suggestion: string | null;
		consistency_note: string | null;
	};
	type ReportLap = { lap_number: number; lap_time_s: number; is_valid: boolean; is_clean: boolean | null; delta_to_best_s: number | null };
	type Report = {
		session: { track: string; vehicle: string; vehicle_type: 'car' | 'motorcycle'; device: string };
		best_lap: { lap_number: number; lap_time_s: number } | null;
		ideal_lap: { ideal_lap_time_s: number; gain_s: number; method: string } | null;
		consistency: { valid_laps: number; clean_laps: number; lap_time_stddev_s: number | null };
		laps: ReportLap[];
		corners: Corner[];
		suggestions: string[];
		summary: string[];
	};

	let { supabase, sessionId }: { supabase: SupabaseClient | null; sessionId: string } = $props();

	let report = $state<Report | null>(null);
	const suggestionsL = $derived(report ? [...report.corners].sort((a, b) => b.gain_s - a.gain_s).map((c) => cornerSuggestion(c, report?.best_lap?.lap_number, $lang)).filter((x): x is string => !!x) : []);
	let loading = $state(false);
	let error = $state('');

	$effect(() => {
		const client = supabase;
		const id = sessionId;
		if (!client || !id) return;
		let cancelled = false;
		loading = true;
		error = '';
		client.rpc('session_engineer_report', { p_session_id: id }).then(({ data, error: err }) => {
			if (cancelled) return;
			loading = false;
			if (err) error = err.message;
			else report = data as Report;
		});
		return () => { cancelled = true; };
	});

	const isBike = $derived(report?.session.vehicle_type === 'motorcycle');
	const maxGain = $derived(Math.max(0.001, ...(report?.corners ?? []).map((c) => c.gain_s ?? 0)));

	// Lap-time consistency chart: valid laps only (out/in/partial laps would flatten the scale).
	const chartLaps = $derived((report?.laps ?? []).filter((l) => l.is_valid));
	const chart = $derived.by(() => {
		const laps = chartLaps;
		if (!laps.length) return null;
		// Scale on clean laps (within 107%): a standing-start or spin lap would flatten everything else.
		const cleanTimes = laps.filter((l) => l.is_clean).map((l) => l.lap_time_s);
		const times = cleanTimes.length ? cleanTimes : laps.map((l) => l.lap_time_s);
		const best = Math.min(...times);
		const worst = Math.max(...times);
		const span = Math.max(0.5, worst - best);
		const W = 560, H = 156, left = 64, bottom = 22, top = 24;
		const bw = Math.min(46, (W - left - 10) / laps.length - 8);
		const bars = laps.map((l, i) => {
			const h = 12 + Math.min(1, (l.lap_time_s - best) / span) * (H - top - bottom - 12);
			const x = left + 6 + i * ((W - left - 10) / laps.length);
			return { x, y: H - bottom - h, h, w: bw, lap: l, best: l.lap_time_s === best };
		});
		return { W, H, left, bottom, bars, best, worst };
	});

	function fmtLap(s: number | null | undefined) {
		if (s === null || s === undefined) return '–';
		const m = Math.floor(s / 60);
		return `${m}:${(s - m * 60).toFixed(3).padStart(6, '0')}`;
	}
	function num(v: number | null | undefined, digits = 0, unit = '') {
		return v === null || v === undefined ? '–' : `${Number(v).toFixed(digits)}${unit}`;
	}
	function brakeText(m: number | null | undefined) {
		if (m === null || m === undefined) return 'no brake zone';
		if (Math.abs(m) <= 2) return 'same brake point';
		return m > 0 ? `brakes ${m} m later` : `brakes ${-m} m earlier`;
	}
	function signed(v: number | null | undefined, digits = 0, unit = '') {
		if (v === null || v === undefined) return '–';
		const n = Number(v);
		return `${n > 0 ? '+' : ''}${n.toFixed(digits)}${unit}`;
	}
</script>

<section class="eng">
	{#if !supabase}
		<div class="eng-empty">Sign in to Supabase to see the engineer report.</div>
	{:else if loading && !report}
		<div class="eng-empty"><span class="pulse"></span>Running the race-engineer analysis…</div>
	{:else if error}
		<div class="eng-empty eng-error">Engineer report failed: {error}</div>
	{:else if report}
		<div class="cards">
			<div class="card">
				<div class="label">BEST LAP</div>
				<div class="value">{fmtLap(report.best_lap?.lap_time_s)}</div>
				<div class="foot">{report.best_lap ? `lap ${report.best_lap.lap_number}` : 'no complete valid lap'}</div>
			</div>
			<div class="card">
				<div class="label">IDEAL LAP</div>
				<div class="value accent">{fmtLap(report.ideal_lap?.ideal_lap_time_s)}</div>
				<div class="foot">best corners stitched together</div>
			</div>
			<div class="card">
				<div class="label">ON THE TABLE</div>
				<div class="value">{report.ideal_lap ? `${report.ideal_lap.gain_s.toFixed(3)} s` : '–'}</div>
				<div class="foot">{report.corners.filter((c) => c.gain_s >= 0.03).length} corners with ≥ 0.03 s</div>
			</div>
			<div class="card">
				<div class="label">CONSISTENCY</div>
				<div class="value">{report.consistency.lap_time_stddev_s !== null ? `±${report.consistency.lap_time_stddev_s.toFixed(3)} s` : '–'}</div>
				<div class="foot">{report.consistency.clean_laps} clean of {report.consistency.valid_laps} valid laps</div>
			</div>
		</div>

		<div class="grid">
			<div class="panel">
				<div class="head"><h2>Engineer's notes</h2><p>{report.session.vehicle} · {report.session.track}</p></div>
				<ul class="summary">
					{#each reportSummary(report, $lang) as line}<li>{line}</li>{/each}
				</ul>
				{#if suggestionsL.length}
					<div class="sub">WHAT TO TRY NEXT RUN</div>
					<ol class="suggestions">
						{#each suggestionsL.slice(0, 5) as s}<li>{s}</li>{/each}
					</ol>
				{/if}
			</div>

			<div class="panel">
				<div class="head"><h2>Lap-time consistency</h2><p>valid laps · best lap highlighted</p></div>
				{#if chart}
					<svg viewBox={`0 0 ${chart.W} ${chart.H}`} class="lapchart" role="img" aria-label="Lap times">
						<line x1={chart.left} x2={chart.W - 4} y1={chart.H - chart.bottom} y2={chart.H - chart.bottom} class="axis" />
						<text x={chart.left - 6} y={chart.H - chart.bottom} class="tick" text-anchor="end">{fmtLap(chart.best)}</text>
						<text x={chart.left - 6} y={22} class="tick" text-anchor="end">+{(chart.worst - chart.best).toFixed(2)} s</text>
						{#each chart.bars as b}
							<rect x={b.x} y={b.y} width={b.w} height={b.h} rx="3"
								class={b.best ? 'bar best' : b.lap.is_clean ? 'bar' : 'bar dirty'} />
							<text x={b.x + b.w / 2} y={b.y - 4} class="barlabel" text-anchor="middle">
								{b.best ? fmtLap(b.lap.lap_time_s) : signed(b.lap.delta_to_best_s, 2)}
							</text>
							<text x={b.x + b.w / 2} y={chart.H - 7} class="tick" text-anchor="middle">L{b.lap.lap_number}</text>
						{/each}
					</svg>
					<p class="note">Bars grow with time lost to the best lap, scaled to the clean laps. Grey: outside 107% of best (bar capped, not used for corner stats).</p>
				{:else}
					<div class="eng-empty small">No valid laps to chart.</div>
				{/if}
			</div>
		</div>

		<div class="panel">
			<div class="head">
				<h2>Corners ranked by time available</h2>
				<p>Best lap vs the fastest clean lap through each corner · speeds km/h · distances m from the line</p>
			</div>
			{#if report.corners.length}
				<div class="table-wrap">
					<table>
						<thead>
							<tr>
								<th>Corner</th><th class="gaincol">Gain</th><th>Fastest</th><th>Brake pt</th>
								<th>Entry / Min / Exit</th><th>Peak g</th><th>Brake pt ±</th><th>Min speed ±</th>
								<th>{isBike ? 'Lean max (±)' : 'Throttle at'}</th><th>Fastest lap did</th>
							</tr>
						</thead>
						<tbody>
							{#each report.corners as c}
								<tr>
									<td class="corner">{c.corner}</td>
									<td class="gaincol">
										<div class="gainbar"><i style={`width:${Math.max(2, (c.gain_s / maxGain) * 100)}%`}></i></div>
										<span class={c.gain_s >= 0.1 ? 'hot' : ''}>{c.gain_s.toFixed(3)} s</span>
									</td>
									<td>L{c.fastest_lap}</td>
									<td>{num(c.brake_point_m)}</td>
									<td class="mono">{num(c.entry_speed_kmh)} / <b>{num(c.min_speed_kmh)}</b> / {num(c.exit_speed_kmh)}</td>
									<td>{num(c.peak_decel_g, 2)}</td>
									<td class={(c.braking.brake_point_sd_m ?? 0) > 10 ? 'warn' : ''}>±{num(c.braking.brake_point_sd_m, 0)}</td>
									<td class={(c.min_speed_sd_kmh ?? 0) > 4 ? 'warn' : ''}>±{num(c.min_speed_sd_kmh, 1)}</td>
									<td>{isBike ? (c.lean ? `${c.lean.max_deg.toFixed(1)}° (±${num(c.lean.sd_deg, 1)})` : '–') : num(c.drive_point_m)}</td>
									<td class="did">
										{#if c.gain_s < 0.03}<span class="muted">best lap was already fastest here</span>
										{:else}
											{brakeText(c.vs_fastest.brake_later_m)},
											{signed(c.vs_fastest.min_speed_kmh, 1, ' km/h min')},
											{signed(c.vs_fastest.exit_speed_kmh, 1, ' exit')}{#if isBike && c.vs_fastest.lean_deg !== null}, {signed(c.vs_fastest.lean_deg, 1, '° lean')}{/if}
										{/if}
										{#if consistencyNote(c, $lang)}<small>{consistencyNote(c, $lang)}</small>{/if}
									</td>
								</tr>
							{/each}
						</tbody>
					</table>
				</div>
				<p class="note">
					{isBike
						? 'Bike log: no brake or throttle sensors, so braking comes from deceleration and lean from lateral g.'
						: 'Brake point = first braking zone before the apex. Throttle at = first point after the apex with ≥ 50% throttle.'}
					Corners are detected from the best lap (T1…Tn in lap order).
				</p>
			{:else}
				<div class="eng-empty small">No corner analysis: this session has no complete valid lap.</div>
			{/if}
		</div>
	{/if}
</section>

<style>
	.eng{display:grid;gap:13px;font-family:Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;color:#e8eeeb}
	.cards{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px}
	.card,.panel{background:#151a17;border:1px solid #29302c;border-radius:7px;min-width:0}
	.card{padding:14px 15px;min-height:100px}
	.label,.sub{font:9px 'DM Mono',monospace;letter-spacing:.8px;color:#7e8982}
	.value{font:24px 'DM Mono',monospace;color:#e9efeb;margin-top:9px;letter-spacing:-1px}
	.value.accent{color:#3ecf8e}
	.foot{margin-top:7px;color:#9aa59e;font-size:9px}
	.grid{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:13px}
	.head{padding:15px 16px 8px}
	.head h2{font-size:12px;margin:0 0 5px;font-weight:600;color:#e1e8e3}
	.head p{font-size:9px;margin:0;color:#77837c}
	.summary{margin:4px 0 10px;padding:0 16px 0 32px;color:#c9d2cc;font-size:11px;line-height:1.7}
	.sub{padding:6px 16px 0;border-top:1px solid #242b27;margin-top:4px}
	.suggestions{margin:8px 0 14px;padding:0 16px 0 34px;font-size:11px;line-height:1.75;color:#e1e8e3}
	.suggestions li::marker{color:#3ecf8e;font-family:'DM Mono',monospace}
	.lapchart{width:100%;height:auto;display:block;padding:0 12px}
	.axis{stroke:#2c3530;stroke-width:1}
	.bar{fill:#2b6b4c}.bar.best{fill:#3ecf8e}.bar.dirty{fill:#3a423e}
	.tick,.barlabel{fill:#7c8881;font:9px 'DM Mono',monospace}.barlabel{fill:#b9c3bd}
	.note{margin:6px 16px 14px;color:#6f7b73;font-size:9px;line-height:1.5}
	.table-wrap{overflow-x:auto;padding:0 8px}
	table{width:100%;border-collapse:collapse;font-size:10px}
	th{font:8.5px 'DM Mono',monospace;letter-spacing:.6px;color:#76817b;text-align:left;font-weight:400;padding:8px;border-bottom:1px solid #29302c;white-space:nowrap}
	td{padding:9px 8px;border-bottom:1px solid #222925;color:#c9d2cc;font-family:'DM Mono',monospace;white-space:nowrap;vertical-align:top}
	td.corner{color:#eef3f0;font-weight:600}
	td b{color:#eef3f0;font-weight:500}
	.gaincol{min-width:120px}
	.gainbar{height:5px;background:#1f2622;border-radius:3px;margin:4px 0 5px;overflow:hidden}
	.gainbar i{display:block;height:100%;background:#3ecf8e;border-radius:3px}
	.hot{color:#3ecf8e}
	.warn{color:#f0b45e}
	td.did{white-space:normal;min-width:220px;font-family:Inter,sans-serif;color:#aeb8b2}
	td.did small{display:block;color:#f0b45e;margin-top:3px;font-size:9px}
	.muted{color:#5f6c64}
	.eng-empty{min-height:160px;display:flex;align-items:center;justify-content:center;gap:10px;color:#87938b;font-size:11px;background:#151a17;border:1px solid #29302c;border-radius:7px}
	.eng-empty.small{min-height:80px;margin:0 16px 16px}
	.eng-error{color:#ff9d88}
	.pulse{width:8px;height:8px;border-radius:50%;background:#3ecf8e;box-shadow:0 0 12px #3ecf8e88;animation:pulse 1s infinite alternate}
	@keyframes pulse{to{opacity:.3}}
	@media(max-width:900px){.cards{grid-template-columns:repeat(2,minmax(0,1fr))}.grid{grid-template-columns:1fr}}
</style>
