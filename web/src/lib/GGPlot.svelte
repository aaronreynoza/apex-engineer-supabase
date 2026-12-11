<script lang="ts">
	import type { Sample } from '$lib/telemetry';
	import { t } from '$lib/i18n';

	let { samples = [], cursorIndex = 0 }: { samples?: Sample[]; cursorIndex?: number } = $props();
	const center = 100;
	const radius = 78;
	const maxG = 1.5;
	const current = $derived(samples[cursorIndex] ?? null);
	const points = $derived(samples.filter((_, index) => index % 5 === 0 || index === cursorIndex).map((sample) => ({
		x: center + (sample.acc_lat / 9.80665 / maxG) * radius,
		y: center - (sample.acc_long / 9.80665 / maxG) * radius
	})));
	const latG = $derived(current ? current.acc_lat / 9.80665 : null);
	const longG = $derived(current ? current.acc_long / 9.80665 : null);
	const totalG = $derived(current ? Math.hypot(current.acc_lat, current.acc_long) / 9.80665 : null);
</script>

<section class="gg-panel" aria-label={$t("gg.aria")}>
	<header><div><span class="overline">{$t("gg.overline")}</span><h2>{$t("gg.title")}</h2></div>{#if current}<strong>{totalG?.toFixed(2)} g</strong>{/if}</header>
	{#if !samples.length}<div class="empty">{$t("gg.none")}</div>{:else}
		<svg class="plot" viewBox="0 0 200 200" role="img" aria-label={$t("gg.circle")}>
			<circle cx="100" cy="100" r="78" class="limit"/><circle cx="100" cy="100" r="52" class="ring"/><circle cx="100" cy="100" r="26" class="ring"/>
			<line x1="22" x2="178" y1="100" y2="100" class="axis"/><line x1="100" x2="100" y1="22" y2="178" class="axis"/>
			{#each points as point}<circle cx={point.x} cy={point.y} r="1.45" class="history"/>{/each}
			{#if current}<circle cx={center + (current.acc_lat / 9.80665 / maxG) * radius} cy={center - (current.acc_long / 9.80665 / maxG) * radius} r="4.4" class="now"/>{/if}
			<text x="100" y="12" text-anchor="middle">{$t("gg.brake")}</text><text x="100" y="196" text-anchor="middle">{$t("gg.accel")}</text><text x="9" y="103" text-anchor="middle">{$t("gg.right")}</text><text x="191" y="103" text-anchor="middle">{$t("gg.left")}</text>
		</svg>
		<div class="gg-values"><span>{$t("gg.lat")} <b>{latG === null ? '—' : `${latG.toFixed(2)} g`}</b></span><span>{$t("gg.long")} <b>{longG === null ? '—' : `${longG.toFixed(2)} g`}</b></span></div>
	{/if}
</section>

<style>
	.gg-panel{background:#151a17;border:1px solid #29302c;border-radius:7px;padding:11px 13px;color:#e2e9e4}.gg-panel header{display:flex;align-items:flex-start;justify-content:space-between}.overline{font:8px 'DM Mono',monospace;letter-spacing:.8px;color:#69766e}.gg-panel h2{font-size:12px;margin:4px 0 0}.gg-panel header strong{font:13px 'DM Mono',monospace;color:#3ecf8e}.plot{display:block;width:min(100%,230px);height:auto;margin:0 auto}.limit{fill:#101411;stroke:#3a483f;stroke-width:1;stroke-dasharray:3 3}.ring{fill:none;stroke:#27312a;stroke-width:1}.axis{stroke:#303a33;stroke-width:1}.history{fill:#638c72;opacity:.48}.now{fill:#3ecf8e;stroke:#dcffeb;stroke-width:1.5;filter:drop-shadow(0 0 4px #3ecf8e)}.plot text{fill:#607067;font:6px 'DM Mono',monospace;letter-spacing:.4px}.gg-values{display:flex;justify-content:center;gap:15px;border-top:1px solid #252d28;padding-top:8px;color:#68756c;font:8px 'DM Mono',monospace}.gg-values b{color:#c2cdc5;font-weight:400;margin-left:3px}.empty{padding:40px 10px;text-align:center;color:#718077;font-size:10px}
</style>
