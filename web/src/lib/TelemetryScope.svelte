<script lang="ts">
	import type { Sample } from '$lib/telemetry';
	import { t } from '$lib/i18n';

	type Channel = 'speed' | 'throttle' | 'brake' | 'acc_long' | 'acc_lat' | 'lean';
	const definitions: { key: Channel; name: string; unit: string; color: string; min?: number; max?: number }[] = [
		{ key: 'speed', name: 'cmp.ch.speed', unit: 'km/h', color: '#3ecf8e' },
		{ key: 'throttle', name: 'cmp.ch.throttle', unit: '%', color: '#e5c56f', min: 0, max: 1 },
		{ key: 'brake', name: 'cmp.ch.brake', unit: '%', color: '#ef8068', min: 0, max: 1 },
		{ key: 'acc_long', name: 'ts.long', unit: 'g', color: '#5ab7e8' },
		{ key: 'acc_lat', name: 'ts.lat', unit: 'g', color: '#ac85ed' },
		{ key: 'lean', name: 'ld.lean', unit: '°', color: '#63b5bd' }
	];

	let {
		samples = [],
		cursorIndex = $bindable(0),
		channels = $bindable<Channel[]>(['speed', 'throttle', 'brake', 'acc_long', 'acc_lat']),
		oncursor
	}: { samples?: Sample[]; cursorIndex?: number; channels?: Channel[]; oncursor?: (index: number) => void } = $props();

	const selected = $derived(definitions.filter((channel) => channels.includes(channel.key)));
	const current = $derived(samples[cursorIndex] ?? null);

	function value(sample: Sample, key: Channel): number | null {
		const raw = sample[key];
		if (raw === null || raw === undefined) return null;
		if (key === 'speed') return raw * 3.6;
		if (key === 'acc_long' || key === 'acc_lat') return raw / 9.80665;
		return raw;
	}

	function range(key: Channel) {
		const definition = definitions.find((channel) => channel.key === key)!;
		if (definition.min !== undefined && definition.max !== undefined) return [definition.min, definition.max] as const;
		const values = samples.map((sample) => value(sample, key)).filter((entry): entry is number => entry !== null);
		if (!values.length) return [-1, 1] as const;
		const low = Math.min(...values), high = Math.max(...values);
		const padding = Math.max((high - low) * 0.08, key === 'speed' ? 5 : 0.1);
		return [low - padding, high + padding] as const;
	}

	function pathFor(key: Channel, width: number, height: number) {
		const [low, high] = range(key);
		let path = '', penDown = false;
		for (let index = 0; index < samples.length; index++) {
			const sampleValue = value(samples[index], key);
			if (sampleValue === null) { penDown = false; continue; }
			const x = samples.length > 1 ? (index / (samples.length - 1)) * width : 0;
			const y = 7 + (1 - (sampleValue - low) / (high - low || 1)) * (height - 14);
			path += `${penDown ? 'L' : 'M'}${x.toFixed(1)},${y.toFixed(1)}`;
			penDown = true;
		}
		return path;
	}

	function moveCursor(event: PointerEvent) {
		const svg = event.currentTarget as SVGSVGElement;
		const rect = svg.getBoundingClientRect();
		const x = Math.max(0, Math.min(1, (event.clientX - rect.left) / rect.width));
		cursorIndex = Math.round(x * Math.max(0, samples.length - 1));
		oncursor?.(cursorIndex);
	}

	function keyCursor(event: KeyboardEvent) {
		if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
		event.preventDefault();
		cursorIndex = Math.max(0, Math.min(samples.length - 1, cursorIndex + (event.key === 'ArrowRight' ? 1 : -1)));
		oncursor?.(cursorIndex);
	}

	function toggle(key: Channel) {
		channels = channels.includes(key) ? channels.filter((entry) => entry !== key) : [...channels, key];
	}

	function readout(sample: Sample | null, key: Channel) {
		if (!sample) return '—';
		const number = value(sample, key);
		if (number === null) return 'N/A';
		return `${number.toFixed(key === 'speed' ? 0 : 2)} ${definitions.find((channel) => channel.key === key)?.unit ?? ''}`;
	}
</script>

<section class="scope" aria-label={$t("ts.aria")}>
	<header class="scope-head"><div><span class="overline">{$t("ts.overline")}</span><h2>{$t("ts.channels")}</h2></div><div class="channel-select" aria-label={$t("ts.visible")}>{#each definitions as channel}<button type="button" class:enabled={channels.includes(channel.key)} style={`--channel:${channel.color}`} onclick={() => toggle(channel.key)}>{$t(channel.name)}</button>{/each}</div></header>
	{#if !samples.length}
		<div class="scope-empty">{$t("ts.load")}</div>
	{:else if !selected.length}
		<div class="scope-empty">{$t("ts.choose")}</div>
	{:else}
		<div class="graphs">
			{#each selected as channel (channel.key)}
				<div class="graph-row"><div class="graph-label"><i style={`--channel:${channel.color}`}></i><span>{$t(channel.name)}</span><strong>{readout(current, channel.key)}</strong></div><svg viewBox="0 0 900 66" preserveAspectRatio="none" role="slider" tabindex="0" aria-label={`${channel.name} cursor`} aria-valuemin="0" aria-valuemax={Math.max(0, samples.length - 1)} aria-valuenow={cursorIndex} onkeydown={keyCursor} onpointermove={moveCursor} onpointerdown={moveCursor}><line x1="0" x2="900" y1="33" y2="33" class="midline"/><line x1={samples.length > 1 ? (cursorIndex / (samples.length - 1)) * 900 : 0} x2={samples.length > 1 ? (cursorIndex / (samples.length - 1)) * 900 : 0} y1="0" y2="66" class="cursor-line"/><path d={pathFor(channel.key, 900, 66)} style={`stroke:${channel.color}`} class="trace"/></svg></div>
			{/each}
		</div>
		<div class="distance-axis"><span>0 m</span><span>{Math.round((samples.at(-1)?.dist ?? 0) / 2).toLocaleString()} m</span><span>{Math.round(samples.at(-1)?.dist ?? 0).toLocaleString()} m</span></div>
	{/if}
</section>

<style>
	.scope{background:#151a17;border:1px solid #29302c;border-radius:7px;color:#e2e9e4;overflow:hidden}.scope-head{padding:11px 14px;border-bottom:1px solid #272f2a;display:flex;justify-content:space-between;align-items:flex-start;gap:12px}.overline{font:8px 'DM Mono',monospace;letter-spacing:1px;color:#69766e}.scope-head h2{font-size:12px;margin:4px 0 0;font-weight:600}.channel-select{display:flex;flex-wrap:wrap;justify-content:flex-end;gap:4px}.channel-select button{border:1px solid #303934;background:#111613;color:#66736a;border-radius:4px;padding:4px 6px;font-size:8px;cursor:pointer}.channel-select button.enabled{border-color:color-mix(in srgb,var(--channel) 55%,#303934);color:var(--channel)}.graphs{padding:4px 13px}.graph-row{display:grid;grid-template-columns:125px minmax(0,1fr);align-items:center;min-height:53px;border-bottom:1px solid #222a25}.graph-row:last-child{border-bottom:0}.graph-label{display:grid;grid-template-columns:7px 1fr;align-items:center;gap:5px;min-width:0}.graph-label i{width:6px;height:6px;border-radius:50%;background:var(--channel)}.graph-label span{font-size:9px;color:#aab5ad;white-space:nowrap}.graph-label strong{grid-column:2;font:9px 'DM Mono',monospace;color:#dce5df}.graph-row svg{width:100%;height:45px;touch-action:none;cursor:crosshair}.midline{stroke:#2a332d;stroke-width:1;stroke-dasharray:2 4}.cursor-line{stroke:#e8eee9;stroke-width:1;stroke-dasharray:2 3;opacity:.72}.trace{fill:none;stroke-width:1.5;stroke-linejoin:round;stroke-linecap:round}.distance-axis{display:flex;justify-content:space-between;padding:0 14px 9px 139px;color:#67746b;font:8px 'DM Mono',monospace}.scope-empty{padding:28px 15px;color:#758178;font-size:10px;text-align:center}
	@media(max-width:700px){.scope-head{display:block}.channel-select{justify-content:flex-start;margin-top:9px}.graph-row{grid-template-columns:92px minmax(0,1fr)}.graph-label span{font-size:8px}.distance-axis{padding-left:105px}}
</style>
