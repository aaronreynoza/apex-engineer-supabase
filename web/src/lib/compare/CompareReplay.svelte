<script lang="ts">
	// Replay transport for Compare: plays lap A in real time and moves the shared distance cursor,
	// so both racing-line markers, every overlay chart and the corner table follow along.
	import { indexAt } from '$lib/replay';
	import { t } from '$lib/i18n';

	let {
		points = [],
		cursor = $bindable(null),
		oncursor
	}: { points?: { t: number; dist: number }[]; cursor?: number | null; oncursor?: (dist: number | null) => void } = $props();

	let playing = $state(false);
	let rate = $state(1);
	const rates = [0.5, 1, 2, 4];
	const t0 = $derived(points.length ? points[0].t : 0);
	const tEnd = $derived(points.length ? points[points.length - 1].t : 0);
	const lapLen = $derived(points.length ? points[points.length - 1].dist : 0);
	const timeAt = (d: number) => {
		if (!points.length) return 0;
		const i = indexAt(points, d, (p) => p.dist);
		return points[i].t;
	};
	const distAt = (t: number) => {
		if (!points.length) return 0;
		const i = indexAt(points, t, (p) => p.t);
		return points[i].dist;
	};
	const elapsed = $derived(cursor === null ? 0 : timeAt(cursor) - t0);

	function set(d: number | null) {
		cursor = d;
		oncursor?.(d);
	}

	$effect(() => {
		if (!playing || points.length < 2) return;
		const speed = rate;
		let frame = 0, previous = 0;
		let clock = cursor === null ? t0 : timeAt(cursor);
		const step = (now: number) => {
			if (previous) clock += ((now - previous) / 1000) * speed;
			previous = now;
			if (clock >= tEnd) { set(lapLen); playing = false; return; }
			set(distAt(clock));
			frame = requestAnimationFrame(step);
		};
		frame = requestAnimationFrame(step);
		return () => cancelAnimationFrame(frame);
	});

	function toggle() {
		if (points.length < 2) return;
		if (!playing && (cursor === null || cursor >= lapLen)) set(0);
		playing = !playing;
	}
	function fmt(s: number) {
		const m = Math.floor(s / 60);
		return `${m}:${(s - m * 60).toFixed(3).padStart(6, '0')}`;
	}
</script>

<div class="replay" aria-label={$t('replay.aria')}>
	<button type="button" class="play" onclick={toggle} disabled={points.length < 2} aria-label={playing ? $t('replay.pause') : $t('replay.play')}>
		{#if playing}<span class="pause"><i></i><i></i></span>{:else}<span class="tri"></span>{/if}
	</button>
	<div class="rates">{#each rates as r}<button type="button" class:on={rate === r} onclick={() => (rate = r)}>{r}×</button>{/each}</div>
	<span class="clock"><b>{fmt(elapsed)}</b> / {fmt(Math.max(0, tEnd - t0))}</span>
	<input type="range" aria-label={$t('replay.position')} min="0" max={Math.max(1, Math.round(lapLen))} step="1"
		value={cursor ?? 0} disabled={points.length < 2} style={`--p:${lapLen ? ((cursor ?? 0) / lapLen) * 100 : 0}%`}
		oninput={(e) => { playing = false; set(Number(e.currentTarget.value)); }} />
	<span class="dist">{cursor === null ? '—' : Math.round(cursor).toLocaleString()} m</span>
</div>

<style>
	.replay{display:flex;align-items:center;gap:10px;background:#151a17;border:1px solid #29302c;border-radius:7px;padding:8px 12px}
	.play{width:29px;height:29px;flex:none;display:grid;place-items:center;border-radius:50%;border:1px solid #318e60;background:#173a2a;color:#3ecf8e;cursor:pointer}
	.play:disabled{opacity:.4;cursor:not-allowed}
	.tri{width:0;height:0;border-top:6px solid transparent;border-bottom:6px solid transparent;border-left:9px solid currentColor;margin-left:2px}
	.pause{display:flex;gap:3px}.pause i{width:3px;height:11px;border-radius:1px;background:currentColor}
	.rates{display:flex;gap:2px;background:#101411;border:1px solid #2a322d;border-radius:5px;padding:2px}
	.rates button{border:0;background:transparent;color:#78847d;border-radius:3px;padding:4px 6px;font:9px 'DM Mono',monospace;cursor:pointer}
	.rates button.on{background:#29362e;color:#3ecf8e}
	.clock,.dist{font:10px 'DM Mono',monospace;color:#748078;white-space:nowrap}.clock b{color:#dce5df;font-weight:500}
	input{flex:1;min-width:80px;height:4px;appearance:none;border-radius:4px;outline:0;background:linear-gradient(to right,#3ecf8e var(--p),#303934 var(--p));cursor:pointer}
	input::-webkit-slider-thumb{appearance:none;width:11px;height:11px;border-radius:50%;background:#3ecf8e;border:2px solid #112219}
	input::-moz-range-thumb{width:8px;height:8px;border-radius:50%;background:#3ecf8e;border:2px solid #112219}
</style>
