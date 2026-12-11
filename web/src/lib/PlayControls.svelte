<script lang="ts">
	import type { Sample } from '$lib/telemetry';
	import { t } from '$lib/i18n';

	let {
		samples = [],
		cursorIndex = $bindable(0),
		oncursor
	}: { samples?: Sample[]; cursorIndex?: number; oncursor?: (index: number) => void } = $props();

	let playing = $state(false);
	let rate = $state(1);
	const rates = [0.5, 1, 2, 4];
	const current = $derived(samples[cursorIndex] ?? null);
	const maxIndex = $derived(Math.max(0, samples.length - 1));
	const progress = $derived(samples.length > 1 ? cursorIndex / (samples.length - 1) * 100 : 0);
	const elapsed = $derived(current ? formatTime(current.t) : '0:00.000');
	const lapLength = $derived(samples.length ? samples[samples.length - 1].dist : 0);
	const totalTime = $derived(samples.length ? samples[samples.length - 1].t : 0);
	const lateralG = $derived(current ? current.acc_lat / 9.80665 : null);
	const longitudinalG = $derived(current ? current.acc_long / 9.80665 : null);
	const resultantG = $derived(current ? Math.hypot(current.acc_lat, current.acc_long) / 9.80665 : null);
	const hasLean = $derived(samples.some((sample) => sample.lean !== null));

	$effect(() => {
		const max = samples.length - 1;
		if (max < 0) cursorIndex = 0;
		else if (cursorIndex > max) cursorIndex = max;
	});

	$effect(() => {
		const count = samples.length;
		const speed = rate;
		if (!playing || count < 2) return;
		let frame = 0;
		let previous = 0;
		let carry = 0;
		const advance = (now: number) => {
			if (!previous) previous = now;
			carry += ((now - previous) / 1000) * 10 * speed;
			previous = now;
			const steps = Math.floor(carry);
			if (steps > 0) {
				carry -= steps;
				const next = Math.min(count - 1, cursorIndex + steps);
				cursorIndex = next;
				oncursor?.(next);
				if (next >= count - 1) {
					playing = false;
					return;
				}
			}
			frame = requestAnimationFrame(advance);
		};
		frame = requestAnimationFrame(advance);
		return () => cancelAnimationFrame(frame);
	});

	function setCursor(index: number) {
		cursorIndex = Math.max(0, Math.min(maxIndex, index));
		oncursor?.(cursorIndex);
	}

	function togglePlayback() {
		if (samples.length < 2) return;
		if (!playing && cursorIndex >= maxIndex) setCursor(0);
		playing = !playing;
	}

	function formatTime(seconds: number) {
		const minutes = Math.floor(seconds / 60);
		return `${minutes}:${(seconds - minutes * 60).toFixed(3).padStart(6, '0')}`;
	}

	function percent(value: number | null) {
		return value === null ? 'N/A' : `${Math.round(value * 100)}%`;
	}
</script>

<section class="play-controls" aria-label={$t("pc.aria")}>
	<div class="transport">
		<button class="play-button" type="button" onclick={togglePlayback} disabled={samples.length < 2} aria-label={playing ? $t('replay.pause') : $t('replay.play')}>
			{#if playing}<span class="pause-icon"><i></i><i></i></span>{:else}<span class="play-icon"></span>{/if}
		</button>
		<div class="rate-group" aria-label={$t("pc.speed")}>
			{#each rates as option}<button type="button" class:chosen={rate === option} onclick={() => rate = option}>{option}×</button>{/each}
		</div>
		<div class="clock"><strong>{elapsed}</strong><span> / {formatTime(totalTime)}</span></div>
		<div class="distance">{current ? `${Math.round(current.dist).toLocaleString()} m` : '— m'} <small>/ {Math.round(lapLength).toLocaleString()} m</small></div>
	</div>
	<div class="scrubber-row">
		<span class="scrub-start">{$t("pc.start")}</span>
		<input aria-label={$t("pc.pos")} type="range" min="0" max={maxIndex} step="1" value={cursorIndex} style={`--progress:${progress}%`} disabled={!samples.length} oninput={(event) => { playing = false; setCursor(Number(event.currentTarget.value)); }} />
		<span class="scrub-end">{$t("pc.finish")}</span>
	</div>
	<div class="readouts" aria-live="polite">
		<div class="readout speed"><span>{$t("pc.rSpeed")}</span><strong>{current ? (current.speed * 3.6).toFixed(0) : '—'}<small> km/h</small></strong></div>
		<div class="readout"><span>{$t("pc.rThrottle")}</span><strong>{percent(current?.throttle ?? null)}</strong></div>
		<div class="readout"><span>{$t("pc.rBrake")}</span><strong>{percent(current?.brake ?? null)}</strong></div>
		<div class="readout"><span>{$t("pc.rGear")}</span><strong>{current?.gear === null || current?.gear === undefined ? $t('ld.na') : current.gear === 0 ? 'N' : current.gear}</strong></div>
		<div class="readout g-readout"><span>{$t("pc.g")}</span><strong>{lateralG === null ? '—' : `${lateralG.toFixed(2)} / ${longitudinalG?.toFixed(2)}`}<small> g</small></strong><em>{resultantG === null ? $t('pc.total') + ' —' : `${$t('pc.total')} ${resultantG.toFixed(2)} g`}</em></div>
		{#if hasLean}<div class="readout"><span>{$t('replay.lean')}</span><strong>{current?.lean === null || current?.lean === undefined ? '—' : `${Math.abs(current.lean).toFixed(0)}° ${current.lean > 0 ? $t('replay.leanLeft') : current.lean < 0 ? $t('replay.leanRight') : ''}`}</strong></div>{/if}
	</div>
</section>

<style>
	.play-controls{background:#151a17;border:1px solid #29302c;border-radius:7px;padding:12px 15px;color:#e4ebe6;display:grid;gap:9px}.transport{display:flex;align-items:center;gap:11px;min-width:0}.play-button{width:31px;height:31px;display:grid;place-items:center;border-radius:50%;border:1px solid #318e60;background:#173a2a;color:#3ecf8e;flex:none}.play-button:hover:not(:disabled){background:#205538}.play-button:disabled{opacity:.42;cursor:not-allowed}.play-icon{width:0;height:0;border-top:6px solid transparent;border-bottom:6px solid transparent;border-left:9px solid currentColor;margin-left:2px}.pause-icon{display:flex;gap:3px}.pause-icon i{width:3px;height:11px;border-radius:1px;background:currentColor}.rate-group{display:flex;align-items:center;gap:2px;background:#101411;border:1px solid #2a322d;border-radius:5px;padding:2px}.rate-group button{border:0;background:transparent;color:#78847d;border-radius:3px;padding:4px 6px;font:9px 'DM Mono',monospace}.rate-group button.chosen{background:#29362e;color:#3ecf8e}.clock{font:10px 'DM Mono',monospace;color:#748078;white-space:nowrap}.clock strong{color:#dce5df;font-weight:500}.distance{margin-left:auto;color:#c2cdc5;font:10px 'DM Mono',monospace;white-space:nowrap}.distance small{color:#6f7c73;font-size:9px}.scrubber-row{display:flex;align-items:center;gap:9px}.scrub-start,.scrub-end{font:8px 'DM Mono',monospace;letter-spacing:.6px;color:#657168}.scrubber-row input{flex:1;height:4px;appearance:none;border-radius:4px;outline:0;background:linear-gradient(to right,#3ecf8e var(--progress),#303934 var(--progress));cursor:pointer}.scrubber-row input:disabled{opacity:.5;cursor:default}.scrubber-row input::-webkit-slider-thumb{appearance:none;width:11px;height:11px;border-radius:50%;background:#3ecf8e;border:2px solid #112219;box-shadow:0 0 0 1px #3ecf8e}.scrubber-row input::-moz-range-thumb{width:8px;height:8px;border-radius:50%;background:#3ecf8e;border:2px solid #112219;box-shadow:0 0 0 1px #3ecf8e}.readouts{display:flex;align-items:stretch;border-top:1px solid #262e29;padding-top:8px;gap:0;overflow-x:auto}.readout{display:flex;flex-direction:column;justify-content:center;padding:0 14px;border-left:1px solid #28302b;min-width:82px}.readout:first-child{padding-left:0;border-left:0}.readout>span{font:8px 'DM Mono',monospace;letter-spacing:.7px;color:#718078;white-space:nowrap}.readout strong{margin-top:4px;color:#dce5df;font:12px 'DM Mono',monospace;white-space:nowrap}.readout strong small{font:9px Inter,sans-serif;color:#849087}.readout.speed strong{color:#3ecf8e;font-size:16px}.g-readout{min-width:145px}.g-readout em{margin-top:2px;color:#728077;font:8px 'DM Mono',monospace;font-style:normal}
	@media(max-width:700px){.play-controls{padding:10px}.transport{gap:7px}.rate-group button{padding:4px}.readout{padding:0 9px;min-width:72px}.g-readout{min-width:135px}.clock{font-size:9px}}
</style>
