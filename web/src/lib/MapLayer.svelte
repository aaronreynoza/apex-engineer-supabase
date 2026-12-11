<script lang="ts" module>
	// Leaflet is loaded from a pinned CDN build in the browser only (SSR/Vercel-safe, no npm dependency).
	const LEAFLET = 'https://unpkg.com/leaflet@1.9.4/dist/';
	let leafletPromise: Promise<any> | null = null;
	function loadLeaflet(): Promise<any> {
		if (typeof window === 'undefined') return Promise.reject(new Error('Leaflet needs a browser'));
		if ((window as any).L) return Promise.resolve((window as any).L);
		if (leafletPromise) return leafletPromise;
		leafletPromise = new Promise((resolve, reject) => {
			const css = document.createElement('link');
			css.rel = 'stylesheet';
			css.href = LEAFLET + 'leaflet.css';
			css.integrity = 'sha256-p4NxAoJBhIIN+hmNHrzRCf9tD/miZyoHS5obTRR9BMY=';
			css.crossOrigin = '';
			document.head.appendChild(css);
			const js = document.createElement('script');
			js.src = LEAFLET + 'leaflet.js';
			js.integrity = 'sha256-20nQCchB9co0qIjJZRGuk2/Z9VM+kNiyxNV1lvTlZBo=';
			js.crossOrigin = '';
			js.onload = () => resolve((window as any).L);
			js.onerror = () => { leafletPromise = null; reject(new Error('Could not load Leaflet')); };
			document.head.appendChild(js);
		});
		return leafletPromise;
	}
</script>

<script lang="ts">
	// Real map backdrop (satellite / street) under the racing line, for sessions with GPS (AIM).
	// Renders nothing when the samples have no lat/lon (LMU): keep the x/y SVG map there.
	import { onMount } from 'svelte';
	import { t } from '$lib/i18n';

	type GeoSample = { lat: number | null; lon: number | null; speed: number };
	type Zone = { start_i: number; zone_index: number; entry_speed?: number | null; min_speed?: number | null };

	let {
		samples = [],
		brakingZones = [],
		cursorIndex = null,
		mode = $bindable<'satellite' | 'street'>('satellite'),
		height = 400
	}: { samples?: GeoSample[]; brakingZones?: Zone[]; cursorIndex?: number | null; mode?: 'satellite' | 'street'; height?: number } = $props();

	const hasGeo = $derived(samples.some((s) => s.lat !== null && s.lon !== null && s.lat !== 0 && s.lon !== 0));

	let el = $state<HTMLDivElement | null>(null);
	let L: any = null;
	let map: any = null;
	let tiles: { satellite: any; street: any } | null = null;
	let lineLayer: any = null;
	let carMarker: any = null;
	let ready = $state(false);
	let loadError = $state('');

	const speedColor = (v: number, lo: number, hi: number) => {
		const t = Math.max(0, Math.min(1, (v - lo) / (hi - lo || 1)));
		return `hsl(${8 + t * 125} 85% 55%)`;
	};

	onMount(() => {
		let disposed = false;
		loadLeaflet().then((leaflet) => {
			if (disposed || !el) return;
			L = leaflet;
			map = L.map(el, { zoomControl: true, attributionControl: true, preferCanvas: true });
			tiles = {
				satellite: L.tileLayer('https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}', {
					maxZoom: 20, maxNativeZoom: 19,
					attribution: 'Tiles &copy; Esri &mdash; Source: Esri, Maxar, Earthstar Geographics, and the GIS User Community'
				}),
				street: L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
					maxZoom: 20, maxNativeZoom: 19,
					attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors'
				})
			};
			ready = true;
		}).catch((e) => { loadError = e.message; });
		return () => { disposed = true; map?.remove(); map = null; };
	});

	// Base layer follows `mode`.
	$effect(() => {
		const m = mode;
		if (!ready || !map || !tiles) return;
		const on = tiles[m], off = tiles[m === 'satellite' ? 'street' : 'satellite'];
		if (map.hasLayer(off)) map.removeLayer(off);
		if (!map.hasLayer(on)) on.addTo(map);
	});

	// Racing line coloured by speed (consecutive samples in the same colour bucket share one polyline),
	// braking-zone markers, fit to the lap.
	$effect(() => {
		const pts = samples;
		const zones = brakingZones;
		if (!ready || !map) return;
		lineLayer?.remove();
		lineLayer = L.layerGroup().addTo(map);
		const geo = pts.map((s, i) => ({ i, ll: s.lat !== null && s.lon !== null ? [s.lat, s.lon] : null, v: s.speed }));
		const valid = geo.filter((g) => g.ll);
		if (valid.length < 2) return;
		const speeds = valid.map((g) => g.v);
		const lo = Math.min(...speeds), hi = Math.max(...speeds);
		const buckets = 14;
		let run: number[][] = [], runBucket = -1;
		const flush = () => {
			if (run.length > 1) L.polyline(run, { color: speedColor(lo + ((runBucket + 0.5) / buckets) * (hi - lo), lo, hi), weight: 4, opacity: 0.95, lineCap: 'round' }).addTo(lineLayer);
		};
		for (const g of geo) {
			if (!g.ll) { flush(); run = []; runBucket = -1; continue; }
			const b = Math.min(buckets - 1, Math.floor(((g.v - lo) / (hi - lo || 1)) * buckets));
			if (b !== runBucket && run.length) { run.push(g.ll); flush(); run = [run[run.length - 1]]; }
			else run.push(g.ll);
			runBucket = b;
		}
		flush();
		for (const z of zones) {
			const s = pts[z.start_i];
			if (!s || s.lat === null || s.lon === null) continue;
			L.circleMarker([s.lat, s.lon], { radius: 5, color: '#f5f7f5', weight: 1.5, fillColor: '#101312', fillOpacity: 1 })
				.bindTooltip(`Brake ${z.zone_index}${z.entry_speed ? ` · ${(z.entry_speed * 3.6).toFixed(0)}→${((z.min_speed ?? 0) * 3.6).toFixed(0)} km/h` : ''}`)
				.addTo(lineLayer);
		}
		map.fitBounds(L.latLngBounds(valid.map((g) => g.ll)), { padding: [18, 18] });
		carMarker = null;
	});

	// Car position, driven by cursorIndex (play button / scrubbing).
	$effect(() => {
		const idx = cursorIndex;
		if (!ready || !map || !lineLayer) return;
		const s = idx === null || idx === undefined ? null : samples[Math.max(0, Math.min(samples.length - 1, Math.round(idx)))];
		if (!s || s.lat === null || s.lon === null) { carMarker?.remove(); carMarker = null; return; }
		if (!carMarker) carMarker = L.circleMarker([s.lat, s.lon], { radius: 7, color: '#101312', weight: 2, fillColor: '#3ecf8e', fillOpacity: 1 }).addTo(lineLayer);
		else carMarker.setLatLng([s.lat, s.lon]);
	});
</script>

{#if hasGeo}
	<div class="maplayer" style={`height:${height}px`}>
		<div class="leaflet-host" bind:this={el}></div>
		<div class="toggle" role="group" aria-label={$t("ml.style")}>
			<button class:on={mode === 'satellite'} onclick={() => (mode = 'satellite')}>{$t('ml.sat')}</button>
			<button class:on={mode === 'street'} onclick={() => (mode = 'street')}>{$t('ml.street')}</button>
		</div>
		{#if loadError}<div class="err">Map unavailable: {loadError}</div>{/if}
	</div>
{/if}

<style>
	.maplayer{position:relative;width:100%;border-radius:0 0 7px 7px;overflow:hidden;background:#101312}
	.leaflet-host{position:absolute;inset:0}
	.toggle{position:absolute;top:10px;right:10px;z-index:500;display:flex;background:#151a17e6;border:1px solid #303934;border-radius:5px;overflow:hidden}
	.toggle button{border:0;background:transparent;color:#98a39d;font:9px 'DM Mono',monospace;letter-spacing:.6px;padding:6px 10px;cursor:pointer}
	.toggle button.on{background:#183527;color:#3ecf8e}
	.err{position:absolute;inset:0;display:grid;place-items:center;color:#ff9d88;font-size:11px;z-index:600;pointer-events:none}
	.maplayer :global(.leaflet-container){background:#101312;font-family:Inter,sans-serif}
	.maplayer :global(.leaflet-control-attribution){background:#101312cc;color:#8c9890;font-size:9px}
	.maplayer :global(.leaflet-control-attribution a){color:#3ecf8e}
	.maplayer :global(.leaflet-bar a){background:#151a17;color:#d5ddd8;border-color:#303934}
</style>
