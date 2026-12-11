<script lang="ts">
	import type { Lap, Sample } from '$lib/telemetry';
	import GGPlot from '$lib/GGPlot.svelte';
	import LapTable from '$lib/LapTable.svelte';
	import PlayControls from '$lib/PlayControls.svelte';
	import TelemetryScope from '$lib/TelemetryScope.svelte';

	let {
		samples = [],
		laps = [],
		bestLapId = null,
		selectedLapId = null,
		cursorIndex = $bindable(0),
		onlapselect
	}: { samples?: Sample[]; laps?: Lap[]; bestLapId?: string | null; selectedLapId?: string | null;
		cursorIndex?: number; onlapselect?: (lapId: string) => void } = $props();
</script>

<section class="overview-dashboard">
	<PlayControls {samples} bind:cursorIndex />
	<div class="analysis-row">
		<TelemetryScope {samples} bind:cursorIndex />
		<GGPlot {samples} {cursorIndex} />
	</div>
	<LapTable {laps} {bestLapId} {selectedLapId} onselect={onlapselect} />
</section>

<style>
	.overview-dashboard{display:grid;gap:12px;min-width:0}.analysis-row{display:grid;grid-template-columns:minmax(0,1fr) 250px;gap:12px;align-items:start}
	@media(max-width:850px){.analysis-row{grid-template-columns:1fr}}
</style>
