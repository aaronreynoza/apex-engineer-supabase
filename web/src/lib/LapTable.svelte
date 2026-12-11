<script lang="ts">
	import { formatLapTime, type Lap } from '$lib/telemetry';
	import { t, numberFormat } from '$lib/i18n';

	let {
		laps = [],
		bestLapId = null,
		selectedLapId = null,
		onselect
	}: { laps?: Lap[]; bestLapId?: string | null; selectedLapId?: string | null; onselect?: (lapId: string) => void } = $props();

	const valid = $derived(laps.filter((lap) => lap.is_valid));
	const fastest = $derived(valid.length ? [...valid].sort((a, b) => a.lap_time_s - b.lap_time_s)[0] : null);
	const bestId = $derived(bestLapId ?? fastest?.id ?? null);
	const bestTime = $derived(bestId ? laps.find((lap) => lap.id === bestId)?.lap_time_s ?? fastest?.lap_time_s ?? null : null);
</script>

<section class="lap-table-panel" aria-label={$t("laps.aria")}>
	<header><div><span class="overline">{$t("laps.overline")}</span><h2>{$t("laps.title")}</h2></div><span>{$t("laps.count", { valid: valid.length, total: laps.length })}</span></header>
	{#if !laps.length}<div class="empty">{$t("laps.empty")}</div>{:else}
		<div class="table-scroll"><table>
			<thead><tr><th>{$t("laps.lap")}</th><th>{$t("laps.time")}</th><th>{$t("laps.delta")}</th><th>{$t("laps.status")}</th><th></th></tr></thead>
			<tbody>{#each [...laps].sort((a, b) => a.lap_number - b.lap_number) as lap (lap.id)}
				{@const isBest = lap.id === bestId && lap.is_valid}
				{@const delta = bestTime === null ? null : lap.lap_time_s - bestTime}
				<tr class:best={isBest} class:selected={lap.id === selectedLapId}>
					<td><span class="lap-number">{String(lap.lap_number).padStart(2, '0')}</span>{#if isBest}<span class="best-tag">{$t("laps.best")}</span>{/if}</td>
					<td class="time">{formatLapTime(lap.lap_time_s)}</td>
					<td class:gain={delta !== null && delta <= 0.001} class:loss={delta !== null && delta > 0.001}>{!lap.is_valid || delta === null ? '—' : delta <= 0.001 ? $t('laps.best') : `+${$numberFormat(delta, 3)}`}</td>
					<td><span class:valid={lap.is_valid} class:invalid={!lap.is_valid} class="status">{lap.is_valid ? $t('laps.valid') : $t('laps.invalid')}</span></td>
					<td><button type="button" onclick={() => onselect?.(lap.id)}>{$t("laps.view")}</button></td>
				</tr>
			{/each}</tbody>
		</table></div>
	{/if}
</section>

<style>
	.lap-table-panel{background:#151a17;border:1px solid #29302c;border-radius:7px;color:#e2e9e4;overflow:hidden}.lap-table-panel header{padding:11px 14px;border-bottom:1px solid #272f2a;display:flex;align-items:center;justify-content:space-between}.overline{font:8px 'DM Mono',monospace;letter-spacing:.9px;color:#69766e}.lap-table-panel h2{font-size:12px;margin:4px 0 0}.lap-table-panel header>span{color:#78847b;font:8px 'DM Mono',monospace;letter-spacing:.4px}.table-scroll{max-height:270px;overflow:auto}table{border-collapse:collapse;width:100%;text-align:left}th{position:sticky;top:0;background:#171c19;color:#657169;font:8px 'DM Mono',monospace;letter-spacing:.6px;padding:8px 10px;border-bottom:1px solid #28302b}td{padding:7px 10px;border-bottom:1px solid #252c28;color:#8c9890;font-size:9px}tr:last-child td{border-bottom:0}tr.best{background:#14231a}tr.selected{box-shadow:inset 2px 0 #3ecf8e}.lap-number{font:10px 'DM Mono',monospace;color:#c4cec7}.best-tag{margin-left:6px;color:#3ecf8e;font:7px 'DM Mono',monospace}.time{font:10px 'DM Mono',monospace;color:#dce5df}.best .time{color:#3ecf8e}.gain{color:#3ecf8e!important}.loss{color:#ef8068!important}.status{font:7px 'DM Mono',monospace}.status.valid{color:#70917a}.status.invalid{color:#7b6d67}td button{border:1px solid #303934;background:transparent;border-radius:3px;padding:3px 5px;color:#89958d;font:7px 'DM Mono',monospace;cursor:pointer}td button:hover{border-color:#3ecf8e;color:#3ecf8e}.empty{padding:26px 12px;text-align:center;color:#707c73;font-size:10px}
</style>
