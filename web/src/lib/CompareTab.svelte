<script lang="ts">
	// Compare tab: lap A vs lap B of one session. Self-contained: fetches samples (paged past the 1000-row REST cap),
	// rpc lap_delta and rpc compare_laps, and corners. Shared distance cursor: bind:cursor or listen with oncursor.
	// Sign conventions (from the SQL): delta_s = time(B) - time(A) at the same distance, so > 0 means B is behind.
	import type { SupabaseClient } from '@supabase/supabase-js';
	import { lang } from '$lib/i18n';
	import { compareHint } from '$lib/engineerHints';
	import CompareReplay from '$lib/compare/CompareReplay.svelte';
	import { t, tr } from '$lib/i18n';
	import { effectiveVehicleType, type Session } from '$lib/telemetry';

	type LapRef = { id: string; lap_number: number; lap_time_s: number; is_valid: boolean };
	type SessionRef = Pick<Session, 'id' | 'best_lap_id' | 'vehicle_type' | 'effective_vehicle_type' | 'device'> & { laps?: LapRef[] };
	type Pt = { i: number; t: number; dist: number; x: number | null; y: number | null; speed: number; throttle: number | null;
		brake: number | null; acc_long: number; lean: number | null };
	type CornerRow = { corner_index: number; corner_name: string; time_lost_s: number | null; brake_point_diff_m: number | null;
		min_speed_diff_kmh: number | null; exit_speed_diff_kmh: number | null; drive_point_diff_m: number | null; lean_diff_deg: number | null };
	type Compare = { total_delta_s: number; corners: CornerRow[]; biggest_losses: { corner: string; time_lost_s: number; hint: string }[]; error?: string };
	type CornerGeo = { corner_index: number; name: string | null; apex_x: number | null; apex_y: number | null; start_dist: number; end_dist: number };

	let {
		supabase,
		session,
		cursor = $bindable(null),
		oncursor,
		defaultA = '',
		defaultB = ''
	}: { supabase: SupabaseClient | null; session: SessionRef; cursor?: number | null; oncursor?: (dist: number | null) => void;
		defaultA?: string; defaultB?: string } = $props();

	const validLaps = $derived((session?.laps ?? []).filter((l) => l.is_valid).sort((a, b) => a.lap_number - b.lap_number));
	const allLaps = $derived([...(session?.laps ?? [])].sort((a, b) => a.lap_number - b.lap_number));
	const isBike = $derived(effectiveVehicleType(session) === 'motorcycle');

	let lapA = $state('');
	let lapB = $state('');
	// Defaults: the pair picked on the Telemetry tab (defaultA/defaultB), else A = best valid lap, B = most recent other valid lap.
	$effect(() => {
		const laps = validLaps;
		if (!laps.length) return;
		if (!lapA && defaultA && defaultB && defaultA !== defaultB && allLaps.some((l) => l.id === defaultA) && allLaps.some((l) => l.id === defaultB)) {
			lapA = defaultA;
			lapB = defaultB;
		}
		if (!lapA || !allLaps.some((l) => l.id === lapA)) {
			const best = laps.find((l) => l.id === session.best_lap_id) ?? [...laps].sort((a, b) => a.lap_time_s - b.lap_time_s)[0];
			lapA = best.id;
		}
		if (!lapB || lapB === lapA || !allLaps.some((l) => l.id === lapB)) {
			lapB = [...laps].reverse().find((l) => l.id !== lapA)?.id ?? '';
		}
	});

	let ptsA = $state<Pt[]>([]);
	let ptsB = $state<Pt[]>([]);
	let delta = $state<{ dist_m: number; delta_s: number }[]>([]);
	let cmp = $state<Compare | null>(null);
	let corners = $state<CornerGeo[]>([]);
	let loading = $state(false);
	let error = $state('');

	const cache = new Map<string, Pt[]>();
	async function samples(client: SupabaseClient, lapId: string): Promise<Pt[]> {
		if (cache.has(lapId)) return cache.get(lapId)!;
		const rows: Pt[] = [];
		for (let from = 0; ; from += 1000) {
			const { data, error: err } = await client.from('samples')
				.select('i,t,dist,x,y,speed,throttle,brake,acc_long,lean').eq('lap_id', lapId).order('i').range(from, from + 999);
			if (err) throw new Error(err.message);
			rows.push(...((data ?? []) as Pt[]));
			if (!data || data.length < 1000) break;
		}
		cache.set(lapId, rows);
		return rows;
	}

	$effect(() => {
		const client = supabase, a = lapA, b = lapB, sid = session?.id;
		if (!client || !a || !b || !sid) return;
		let cancelled = false;
		loading = true;
		error = '';
		(async () => {
			try {
				const [sa, sb, d, c, co] = await Promise.all([
					samples(client, a),
					samples(client, b),
					client.rpc('lap_delta', { p_lap_a: a, p_lap_b: b, p_step_m: 20 }),
					client.rpc('compare_laps', { p_lap_a: a, p_lap_b: b }),
					client.from('corners').select('corner_index,name,apex_x,apex_y,start_dist,end_dist').eq('session_id', sid).order('corner_index')
				]);
				if (cancelled) return;
				if (d.error) throw new Error(d.error.message);
				if (c.error) throw new Error(c.error.message);
				ptsA = sa; ptsB = sb;
				delta = (d.data ?? []) as typeof delta;
				cmp = c.data as Compare;
				corners = (co.data ?? []) as CornerGeo[];
			} catch (e) {
				if (!cancelled) error = e instanceof Error ? e.message : String(e);
			} finally {
				if (!cancelled) loading = false;
			}
		})();
		return () => { cancelled = true; };
	});

	// ---- geometry: x axis = lap A distance; lap B distance is scaled to lap A's length so corners line up.
	const lenA = $derived(ptsA.length ? ptsA[ptsA.length - 1].dist : 1);
	const scaleB = $derived(ptsB.length && ptsB[ptsB.length - 1].dist > 0 ? lenA / ptsB[ptsB.length - 1].dist : 1);
	const W = 760, PL = 46, PR = 12;
	const xOf = (d: number) => PL + (d / Math.max(1, lenA)) * (W - PL - PR);
	const dOfX = (x: number) => Math.max(0, Math.min(lenA, ((x - PL) / (W - PL - PR)) * lenA));

	function path(points: { d: number; v: number | null }[], lo: number, hi: number, H: number, top = 6, bottom = 6) {
		let out = '', pen = false;
		for (const p of points) {
			if (p.v === null || Number.isNaN(p.v)) { pen = false; continue; }
			const y = top + (1 - (p.v - lo) / (hi - lo || 1)) * (H - top - bottom);
			out += `${pen ? 'L' : 'M'}${xOf(p.d).toFixed(1)},${y.toFixed(1)}`;
			pen = true;
		}
		return out;
	}
	function series(pts: Pt[], scale: number, f: (p: Pt) => number | null) {
		return pts.map((p) => ({ d: p.dist * scale, v: f(p) }));
	}
	// 5-sample moving average (display only): the bike's GPS-derived accel is noisy at 10 Hz.
	function smooth(pts: { d: number; v: number | null }[], k = 2) {
		return pts.map((p, i) => {
			const w = pts.slice(Math.max(0, i - k), i + k + 1).map((q) => q.v).filter((v): v is number => v !== null);
			return { d: p.d, v: w.length ? w.reduce((a, b) => a + b, 0) / w.length : null };
		});
	}
	function range(vals: (number | null)[], pad = 0.05, floor?: number) {
		const v = vals.filter((x): x is number => x !== null && !Number.isNaN(x));
		if (!v.length) return [0, 1];
		let lo = Math.min(...v), hi = Math.max(...v);
		if (floor !== undefined) lo = Math.min(lo, floor);
		const p = (hi - lo) * pad || 1;
		return [lo - p, hi + p];
	}

	// Channel definitions: car = throttle % + brake %; bike (no pedal sensors) = longitudinal g + lean.
	const charts = $derived.by(() => {
		const speedA = series(ptsA, 1, (p) => p.speed * 3.6), speedB = series(ptsB, scaleB, (p) => p.speed * 3.6);
		const [slo, shi] = range([...speedA, ...speedB].map((p) => p.v));
		const dl = delta.map((p) => ({ d: p.dist_m, v: p.delta_s }));
		const dmax = Math.max(0.1, ...dl.map((p) => Math.abs(p.v ?? 0)));
		const list = [
			{ key: 'delta', title: tr('cmp.ch.delta'), unit: 's', H: 92, lo: -dmax * 1.1, hi: dmax * 1.1, a: dl, b: null as null | { d: number; v: number | null }[], zero: true },
			{ key: 'speed', title: tr('cmp.ch.speed'), unit: 'km/h', H: 120, lo: slo, hi: shi, a: speedA, b: speedB, zero: false }
		];
		if (!isBike) {
			list.push({ key: 'throttle', title: tr('cmp.ch.throttle'), unit: '%', H: 70, lo: -4, hi: 104, a: series(ptsA, 1, (p) => p.throttle === null ? null : p.throttle * 100), b: series(ptsB, scaleB, (p) => p.throttle === null ? null : p.throttle * 100), zero: false });
			list.push({ key: 'brake', title: tr('cmp.ch.brake'), unit: '%', H: 70, lo: -4, hi: 104, a: series(ptsA, 1, (p) => p.brake === null ? null : p.brake * 100), b: series(ptsB, scaleB, (p) => p.brake === null ? null : p.brake * 100), zero: false });
		} else {
			const ga = smooth(series(ptsA, 1, (p) => p.acc_long / 9.80665)), gb = smooth(series(ptsB, scaleB, (p) => p.acc_long / 9.80665));
			const [glo, ghi] = range([...ga, ...gb].map((p) => p.v));
			list.push({ key: 'accel', title: tr('cmp.ch.accel'), unit: 'g', H: 80, lo: glo, hi: ghi, a: ga, b: gb, zero: true });
			const la = series(ptsA, 1, (p) => p.lean), lb = series(ptsB, scaleB, (p) => p.lean);
			const [llo, lhi] = range([...la, ...lb].map((p) => p.v));
			list.push({ key: 'lean', title: tr('cmp.ch.lean'), unit: '°', H: 80, lo: llo, hi: lhi, a: la, b: lb, zero: true });
		}
		return list.map((c) => ({ ...c, pa: path(c.a, c.lo, c.hi, c.H), pb: c.b ? path(c.b, c.lo, c.hi, c.H) : '',
			zeroY: 6 + (1 - (0 - c.lo) / (c.hi - c.lo || 1)) * (c.H - 12) }));
	});

	// ---- track map: both racing lines, same projection.
	const MW = 520, MH = 360;
	const map = $derived.by(() => {
		const pts = [...ptsA, ...ptsB].filter((p) => p.x !== null && p.y !== null);
		if (pts.length < 2) return null;
		const xs = pts.map((p) => p.x!), ys = pts.map((p) => p.y!);
		const minX = Math.min(...xs), maxX = Math.max(...xs), minY = Math.min(...ys), maxY = Math.max(...ys);
		const s = Math.min((MW - 30) / (maxX - minX || 1), (MH - 30) / (maxY - minY || 1));
		const ox = (MW - (maxX - minX) * s) / 2, oy = (MH - (maxY - minY) * s) / 2;
		const P = (x: number, y: number) => [ox + (x - minX) * s, MH - (oy + (y - minY) * s)];
		const line = (arr: Pt[]) => arr.filter((p) => p.x !== null && p.y !== null)
			.map((p, k) => { const [X, Y] = P(p.x!, p.y!); return `${k ? 'L' : 'M'}${X.toFixed(1)},${Y.toFixed(1)}`; }).join('');
		return { P, a: line(ptsA), b: line(ptsB) };
	});

	function at(pts: Pt[], scale: number, d: number | null) {
		if (d === null || !pts.length) return null;
		const target = d / scale;
		let lo = 0, hi = pts.length - 1;
		while (lo < hi) { const m = (lo + hi) >> 1; if (pts[m].dist < target) lo = m + 1; else hi = m; }
		return pts[lo];
	}
	const curA = $derived(at(ptsA, 1, cursor));
	const curB = $derived(at(ptsB, scaleB, cursor));
	const curDelta = $derived.by(() => {
		if (cursor === null || !delta.length) return null;
		let best = delta[0];
		for (const p of delta) if (Math.abs(p.dist_m - cursor) < Math.abs(best.dist_m - cursor)) best = p;
		return best.delta_s;
	});

	function setCursor(d: number | null) {
		cursor = d;
		oncursor?.(d);
	}
	function onMove(e: PointerEvent) {
		const svg = e.currentTarget as SVGSVGElement;
		const r = svg.getBoundingClientRect();
		setCursor(dOfX(((e.clientX - r.left) / r.width) * W));
	}

	const lapLabel = (id: string) => {
		const l = allLaps.find((x) => x.id === id);
		return l ? `L${l.lap_number}` : '–';
	};
	function fmtLap(s: number | null | undefined) {
		if (s === null || s === undefined) return '–';
		const m = Math.floor(s / 60);
		return `${m}:${(s - m * 60).toFixed(3).padStart(6, '0')}`;
	}
	function signed(v: number | null | undefined, digits = 0, unit = '') {
		if (v === null || v === undefined) return '–';
		const n = Number(v);
		return `${n > 0 ? '+' : ''}${n.toFixed(digits)}${unit}`;
	}
	const ranked = $derived([...(cmp?.corners ?? [])].sort((x, y) => (y.time_lost_s ?? 0) - (x.time_lost_s ?? 0)));
	const hintFor = (name: string) => {
		if (!cmp?.biggest_losses?.some((h) => h.corner === name)) return '';
		const row = cmp.corners.find((c) => c.corner_name === name);
		return row ? compareHint(row, $lang) : '';
	};
	const maxLoss = $derived(Math.max(0.01, ...ranked.map((c) => Math.abs(c.time_lost_s ?? 0))));
	const cornerMid = (idx: number) => { const c = corners.find((k) => k.corner_index === idx); return c ? (c.start_dist + c.end_dist) / 2 : null; };
</script>

<section class="cmp">
	<div class="bar">
		<label>{$t('cmp.lapA')} <select bind:value={lapA}>{#each allLaps as l}<option value={l.id}>L{l.lap_number} · {fmtLap(l.lap_time_s)}{l.is_valid ? '' : ' ' + $t('cmp.invalid')}</option>{/each}</select></label>
		<span class="vs">{$t("cmp.vs")}</span>
		<label>{$t('cmp.lapB')} <select bind:value={lapB}>{#each allLaps as l}<option value={l.id} disabled={l.id === lapA}>L{l.lap_number} · {fmtLap(l.lap_time_s)}{l.is_valid ? '' : ' ' + $t('cmp.invalid')}</option>{/each}</select></label>
		<div class="readout">
			{#if cmp && !cmp.error}
				<span class="tot {cmp.total_delta_s > 0 ? 'lose' : 'gain'}">{lapLabel(lapB)} {signed(cmp.total_delta_s, 3, ' s')} {$t('cmp.vs')} {lapLabel(lapA)}</span>
			{/if}
			{#if cursor !== null}
				<span>@ {cursor.toFixed(0)} m</span>
				<span class="a">A {curA ? (curA.speed * 3.6).toFixed(0) : '–'} km/h</span>
				<span class="b">B {curB ? (curB.speed * 3.6).toFixed(0) : '–'} km/h</span>
				<span class={curDelta !== null && curDelta > 0 ? 'lose' : 'gain'}>Δ {signed(curDelta, 2, ' s')}</span>
			{/if}
			{#if loading}<span class="muted">{$t('cmp.loading')}</span>{/if}
		</div>
	</div>

	{#if ptsA.length > 1}<CompareReplay points={ptsA} bind:cursor {oncursor} />{/if}

	{#if !supabase}
		<div class="empty">{$t('cmp.signIn')}</div>
	{:else if validLaps.length < 2 && allLaps.length < 2}
		<div class="empty">{$t('cmp.needTwo')}</div>
	{:else if error}
		<div class="empty err">{$t('cmp.failed')}: {error}</div>
	{:else if cmp?.error}
		<div class="empty err">{cmp.error}</div>
	{:else}
		<div class="grid">
			<div class="panel">
				<div class="head"><h2>{$t('cmp.lines')}</h2><p><i class="sw a"></i>{lapLabel(lapA)} <i class="sw b"></i>{lapLabel(lapB)} · {$t('cmp.cornersFromBest')}</p></div>
				{#if map}
					<svg viewBox={`0 0 ${MW} ${MH}`} class="map">
						<path d={map.a} class="ln-shadow" />
						<path d={map.a} class="ln a" />
						<path d={map.b} class="ln b" />
						{#each corners as c}
							{#if c.apex_x !== null && c.apex_y !== null}
								{@const p = map.P(c.apex_x, c.apex_y)}
								<g class="corner" role="button" tabindex="0" onclick={() => setCursor((c.start_dist + c.end_dist) / 2)}
									onkeydown={(e) => e.key === 'Enter' && setCursor((c.start_dist + c.end_dist) / 2)}>
									<circle cx={p[0]} cy={p[1]} r="8" /><text x={p[0]} y={p[1] + 3} text-anchor="middle">{c.name ?? `T${c.corner_index}`}</text>
								</g>
							{/if}
						{/each}
						{#if curA && curA.x !== null && curA.y !== null}{@const p = map.P(curA.x, curA.y)}<circle cx={p[0]} cy={p[1]} r="5" class="cur a" />{/if}
						{#if curB && curB.x !== null && curB.y !== null}{@const p = map.P(curB.x, curB.y)}<circle cx={p[0]} cy={p[1]} r="5" class="cur b" />{/if}
					</svg>
				{:else}
					<div class="empty small">{loading ? 'Loading laps…' : 'No position data.'}</div>
				{/if}
			</div>

			<div class="panel">
				<div class="head"><h2>{$t('cmp.where')}</h2><p>{$t('cmp.whereSub')}</p></div>
				<div class="table-wrap">
					<table>
						<thead><tr><th>{$t('eng.th.corner')}</th><th class="losscol">{$t('cmp.th.time')}</th><th>{$t('eng.th.brake')}</th><th>{$t('cmp.th.min')}</th><th>{$t('cmp.th.exit')}</th><th>{isBike ? $t('cmp.th.lean') : $t('cmp.th.throttle')}</th></tr></thead>
						<tbody>
							{#each ranked as c}
								<tr onclick={() => setCursor(cornerMid(c.corner_index))} class:sel={cursor !== null && cornerMid(c.corner_index) !== null && Math.abs((cornerMid(c.corner_index) ?? 0) - cursor) < 60}>
									<td class="cn">{c.corner_name}</td>
									<td class="losscol">
										<div class="lossbar"><i class={(c.time_lost_s ?? 0) > 0 ? 'lose' : 'gain'} style={`width:${Math.max(2, (Math.abs(c.time_lost_s ?? 0) / maxLoss) * 100)}%`}></i></div>
										<span class={(c.time_lost_s ?? 0) > 0.02 ? 'lose' : (c.time_lost_s ?? 0) < -0.02 ? 'gain' : ''}>{signed(c.time_lost_s, 3, ' s')}</span>
									</td>
									<td>{c.brake_point_diff_m === null ? '–' : c.brake_point_diff_m > 0 ? `${c.brake_point_diff_m} m later` : c.brake_point_diff_m < 0 ? `${-c.brake_point_diff_m} m earlier` : 'same'}</td>
									<td>{signed(c.min_speed_diff_kmh, 1)}</td>
									<td>{signed(c.exit_speed_diff_kmh, 1)}</td>
									<td>{isBike ? signed(c.lean_diff_deg, 1, '°') : signed(c.drive_point_diff_m, 0, ' m')}</td>
								</tr>
								{#if hintFor(c.corner_name)}<tr class="hint"><td></td><td colspan="5">{hintFor(c.corner_name)}</td></tr>{/if}
							{/each}
						</tbody>
					</table>
				</div>
				<p class="note">Speeds in km/h. Brake pt "later" = lap B braked later. {isBike ? 'Lean' : 'Throttle'}: {isBike ? 'B − A peak lean' : 'B − A distance to throttle pickup (> 0 = later)'}.</p>
			</div>
		</div>

		<div class="panel">
			<div class="head"><h2>{$t('cmp.channels')}</h2><p><i class="sw a"></i>{lapLabel(lapA)} <i class="sw b"></i>{lapLabel(lapB)} · {$t('cmp.hover')}{isBike ? ' · ' + $t('cmp.bikeNote') : ''}</p></div>
			<div class="stack">
				{#each charts as c (c.key)}
					<div class="row">
						<div class="lab">{c.title}<small>{c.unit}</small>{#if c.key === 'delta'}<small class="dl lose">▲ {$t('compare.behind', { lap: lapLabel(lapB) })}</small><small class="dl gain">▼ {$t('compare.ahead', { lap: lapLabel(lapB) })}</small>{/if}</div>
						<svg viewBox={`0 0 ${W} ${c.H}`} preserveAspectRatio="none" style={`height:${c.H}px`} class="ch"
							onpointermove={onMove} onpointerdown={onMove} role="presentation">
							{#each corners as k}
								<rect x={xOf(k.start_dist)} y="0" width={Math.max(1, xOf(k.end_dist) - xOf(k.start_dist))} height={c.H} class="cband" />
							{/each}
							{#if c.zero}<line x1={PL} x2={W - PR} y1={c.zeroY} y2={c.zeroY} class="zero" />{/if}
							{#if c.pb}<path d={c.pb} class="cl b" vector-effect="non-scaling-stroke" />{/if}
							<path d={c.pa} class={c.key === 'delta' ? 'cl d' : 'cl a'} vector-effect="non-scaling-stroke" />
							<text x="4" y="11" class="tk">{c.hi.toFixed(c.unit === 'g' || c.unit === 's' ? 1 : 0)}</text>
							<text x="4" y={c.H - 3} class="tk">{c.lo.toFixed(c.unit === 'g' || c.unit === 's' ? 1 : 0)}</text>
							{#if cursor !== null}<line x1={xOf(cursor)} x2={xOf(cursor)} y1="0" y2={c.H} class="cur-line" vector-effect="non-scaling-stroke" />{/if}
						</svg>
					</div>
				{/each}
				<div class="xaxis">
					{#each corners as k}<span style={`left:${(xOf((k.start_dist + k.end_dist) / 2) / W) * 100}%`}>{k.name ?? `T${k.corner_index}`}</span>{/each}
				</div>
			</div>
			<p class="note">Δ above zero: lap B is behind lap A at that distance. Lap B's distance is scaled to lap A's length so corners line up. Shaded bands are the detected corners.</p>
		</div>
	{/if}
</section>

<style>
	.cmp{display:grid;gap:13px;font-family:Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;color:#e8eeeb}
	.bar{display:flex;flex-wrap:wrap;align-items:center;gap:10px}
	.bar label{font:9px 'DM Mono',monospace;letter-spacing:.7px;color:#738078;display:flex;align-items:center;gap:7px}
	.bar select{height:29px;background:#1a201c;border:1px solid #303934;color:#d5ddd8;border-radius:4px;font:10px Inter,sans-serif;padding:0 8px}
	.vs{color:#5f6c64;font-size:10px}
	.readout{margin-left:auto;display:flex;gap:12px;align-items:center;font:10px 'DM Mono',monospace;color:#9aa59e}
	.tot{padding:4px 8px;border-radius:4px;border:1px solid #2c3530}
	.a{color:#3ecf8e}.b{color:#a98bf5}.lose{color:#ef8068}.gain{color:#3ecf8e}.muted{color:#5f6c64}
	.grid{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1.1fr);gap:13px}
	.panel{background:#151a17;border:1px solid #29302c;border-radius:7px;min-width:0;overflow:hidden}
	.head{padding:15px 16px 8px}
	.head h2{font-size:12px;margin:0 0 5px;font-weight:600;color:#e1e8e3}
	.head p{font-size:9px;margin:0;color:#77837c;display:flex;align-items:center;gap:6px}
	.sw{display:inline-block;width:14px;height:3px;border-radius:2px}.sw.a{background:#3ecf8e}.sw.b{background:#a98bf5}
	.map{width:100%;height:auto;display:block;background-image:linear-gradient(#ffffff04 1px,transparent 1px),linear-gradient(90deg,#ffffff04 1px,transparent 1px);background-size:40px 40px}
	.ln{fill:none;stroke-linecap:round;stroke-linejoin:round}
	.ln-shadow{fill:none;stroke:#242e28;stroke-width:11;stroke-linecap:round;stroke-linejoin:round}
	.ln.a{stroke:#3ecf8e;stroke-width:2.2}.ln.b{stroke:#a98bf5;stroke-width:1.6;stroke-dasharray:5 3}
	.corner{cursor:pointer}.corner circle{fill:#101312;stroke:#5b6a61;stroke-width:1}.corner text{fill:#cdd6d0;font:7.5px 'DM Mono',monospace}
	.corner:hover circle{stroke:#3ecf8e}
	.cur{stroke:#101312;stroke-width:1.5}.cur.a{fill:#3ecf8e}.cur.b{fill:#a98bf5}
	.table-wrap{overflow-x:auto;padding:0 8px}
	table{width:100%;border-collapse:collapse;font-size:10px}
	th{font:8.5px 'DM Mono',monospace;letter-spacing:.6px;color:#76817b;text-align:left;font-weight:400;padding:7px 8px;border-bottom:1px solid #29302c;white-space:nowrap}
	td{padding:7px 8px;border-bottom:1px solid #222925;color:#c9d2cc;font-family:'DM Mono',monospace;white-space:nowrap}
	tbody tr{cursor:pointer}tbody tr:hover td,tr.sel td{background:#1a211d}
	td.cn{color:#eef3f0;font-weight:600}
	tr.hint td{font:9.5px Inter,sans-serif;color:#aeb8b2;white-space:normal;padding-top:0;border-bottom:1px solid #222925}
	tr.hint{cursor:default}
	.losscol{min-width:110px}
	.lossbar{height:4px;background:#1f2622;border-radius:3px;margin:3px 0 4px;overflow:hidden}
	.lossbar i{display:block;height:100%;border-radius:3px}.lossbar i.lose{background:#ef8068}.lossbar i.gain{background:#3ecf8e}
	.stack{padding:0 12px 4px;position:relative}
	.row{display:grid;grid-template-columns:92px minmax(0,1fr);align-items:stretch;border-top:1px solid #1f2622}
	.lab{font:9px 'DM Mono',monospace;color:#8c9890;padding:8px 6px 0 4px;letter-spacing:.4px}
	.lab small{display:block;color:#5f6c64;margin-top:3px}.lab small.dl{font-size:8px;margin-top:4px}.lab small.dl.lose{color:#ef8068}.lab small.dl.gain{color:#3ecf8e}
	.ch{width:100%;display:block;cursor:crosshair;touch-action:none}
	.cband{fill:#ffffff05}
	.zero{stroke:#3a443e;stroke-dasharray:3 4;stroke-width:1}
	.cl{fill:none;stroke-linejoin:round}.cl.a{stroke:#3ecf8e;stroke-width:1.6}.cl.b{stroke:#a98bf5;stroke-width:1.3;stroke-dasharray:4 2}.cl.d{stroke:#f0b45e;stroke-width:1.8}
	.tk{fill:#5f6c64;font:8px 'DM Mono',monospace}
	.cur-line{stroke:#e8eeeb;stroke-width:1;opacity:.55}
	.xaxis{position:relative;height:16px;margin-left:92px}
	.xaxis span{position:absolute;transform:translateX(-50%);font:8px 'DM Mono',monospace;color:#6f7b73;top:3px}
	.note{margin:6px 16px 12px;color:#6f7b73;font-size:9px;line-height:1.5}
	.empty{min-height:140px;display:flex;align-items:center;justify-content:center;color:#87938b;font-size:11px;background:#151a17;border:1px solid #29302c;border-radius:7px}
	.empty.small{min-height:200px;border:0}
	.err{color:#ff9d88}
	@media(max-width:1000px){.grid{grid-template-columns:1fr}.readout{margin-left:0}}
</style>
