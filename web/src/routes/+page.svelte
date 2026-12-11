<script lang="ts">
	import { onMount, tick } from 'svelte';
	import { env } from '$env/dynamic/public';
	import { createClient, type SupabaseClient } from '@supabase/supabase-js';
	import CompareTab from '$lib/CompareTab.svelte';
	import ConnectClaude from '$lib/ConnectClaude.svelte';
	import EngineerTab from '$lib/EngineerTab.svelte';
	import ImportSession from '$lib/ImportSession.svelte';
	import MapLayer from '$lib/MapLayer.svelte';
	import { georefFor, withGeo } from '$lib/map/georef';
	import PlayControls from '$lib/PlayControls.svelte';
	import { indexAtDistance } from '$lib/replay';
	import LangToggle from '$lib/LangToggle.svelte';
	import LoginHero from '$lib/LoginHero.svelte';
	import { initLang, t, tr, lang, numberFormat } from '$lib/i18n';
	import { effectiveVehicleType, formatLapTime, type BrakingZone, type Lap, type Sample, type Session } from '$lib/telemetry';

	let supabase: SupabaseClient | null = null;
	let configured = Boolean(env.PUBLIC_SUPABASE_URL && env.PUBLIC_SUPABASE_ANON_KEY);
	let userEmail = '';
	let currentUserId = '';
	let loadGeneration = 0;
	let email = '';
	let password = '';
	let authError = '';
	let loading = false;
	let telemetryLoading = Boolean(env.PUBLIC_SUPABASE_URL && env.PUBLIC_SUPABASE_ANON_KEY);
	// No built-in sample data: the page shows real sessions, or says plainly why it cannot.
	const emptySession: Session = { id: '', track: '', vehicle: '', driver: null, started_at: null, lap_count: 0, laps: [] };
	let sessions: Session[] = [];
	let selectedSession: Session = emptySession;
	let selectedLapId = '';
	let compareLapId = '';
	let loadError = '';
	let authMode: 'signin' | 'signup' = 'signin';
	let authNotice = '';
	let showImport = false;
	let detailTab: 'telemetry' | 'compare' | 'engineer' = 'telemetry';
	let compareCursor: number | null = null;
	let mapView: 'track' | 'real' = 'real';
	let playIndex = 0;
	let ready = false;
	const demoEmail = env.PUBLIC_DEMO_EMAIL ?? '';
	const demoPassword = env.PUBLIC_DEMO_PASSWORD ?? '';
	let showCompare = true;
	let comparisonMode: 'speed' | 'delta' = 'speed';
	let deltaPoints: { dist_m: number; delta_s: number }[] = [];
	let view: 'sessions' | 'detail' | 'connect' = 'sessions';
	let menuOpen = false;

	$: laps = selectedSession?.laps ?? [];
	$: selectedLap = laps.find((lap) => lap.id === selectedLapId) ?? laps[0];
	$: compareLap = laps.find((lap) => lap.id === compareLapId) ?? laps[1];
	$: samples = selectedLap?.samples ?? [];
	$: playSample = samples[playIndex] ?? null;
	$: playMarker = validPoints.length && playSample && playSample.x !== null && playSample.y !== null ? mapPosition(playSample.x, playSample.y) : null;
	// dev-replay: the replay cursor follows you between tabs: Telemetry (sample index) <-> Compare (lap distance, m).
	$: syncReplayCursor(detailTab);
	function syncReplayCursor(tab: typeof detailTab) {
		if (tab === 'compare') compareCursor = playSample ? playSample.dist : compareCursor;
		else if (compareCursor !== null && samples.length) playIndex = indexAtDistance(samples, compareCursor);
	}
	$: accelCursorX = samples.length > 1 ? 48 + (playIndex / (samples.length - 1)) * 540 : null;
	$: speedCursorX = playSample && samples.length ? 20 + (playSample.dist / (samples[samples.length - 1].dist || 1)) * 570 : null;
	$: geoSamples = withGeo(samples, georefFor(selectedSession?.track));
	$: hasGps = geoSamples.some((sample) => sample.lat !== null && sample.lon !== null);
	$: validPoints = samples.filter((sample) => sample.x !== null && sample.y !== null);
	$: mapSegments = makeSegments(validPoints);
	$: mapBrakingZones = selectedLap?.braking_zones ?? [];
	$: bestLap = [...laps].filter((lap) => lap.is_valid).sort((a, b) => a.lap_time_s - b.lap_time_s)[0];
	$: accelerationPath = chartPath(samples, 'acc_long', 48, 20, 540, 192, -3 * 9.80665, 3 * 9.80665);
	$: lateralPath = chartPath(samples, 'acc_lat', 48, 20, 540, 192, -3 * 9.80665, 3 * 9.80665);
	$: comparePath = compareLap ? linePath(compareLap.samples ?? [], 20, 20, 570, 168) : '';
	$: currentPath = linePath(samples, 20, 20, 570, 168);
	$: deltaPath = deltaLinePath(deltaPoints, 20, 20, 570, 168);

	onMount(() => {
		initLang();
		ready = true;
		const url = env.PUBLIC_SUPABASE_URL;
		const key = env.PUBLIC_SUPABASE_ANON_KEY;
		if (url && key) {
			configured = true;
			supabase = createClient(url, key);
			supabase.auth.getSession().then(({ data }) => {
				userEmail = data.session?.user.email ?? '';
				if (userEmail) { currentUserId = data.session?.user.id ?? ''; void loadSessions(); }
				else telemetryLoading = false;
			});
			supabase.auth.onAuthStateChange((_event, session) => {
				userEmail = session?.user.email ?? '';
				const nextUserId = session?.user.id ?? '';
				// Token refreshes keep the same user: leave state alone. A different account
				// (sign out/in, or a switch made in another tab) must never see the previous
				// account's cached sessions, so drop everything account-scoped and reload.
				if (_event === 'SIGNED_OUT' || nextUserId !== currentUserId) {
					sessions = [];
					selectedSession = emptySession;
					view = 'sessions';
					currentUserId = nextUserId;
					loadGeneration += 1;
					if (nextUserId) void loadSessions();
					else telemetryLoading = false;
				}
			});
		}
	});

	async function signIn() {
		if (!supabase) return;
		loading = true;
		authError = '';
		authNotice = '';
		const { error } = await supabase.auth.signInWithPassword({ email, password });
		if (error) authError = friendlyAuthError(error.message);
		loading = false;
	}

	async function signUp() {
		if (!supabase) return;
		authError = '';
		authNotice = '';
		if (password.length < 6) { authError = tr('auth.pw6'); return; }
		loading = true;
		const { data, error } = await supabase.auth.signUp({ email, password });
		if (error) authError = /registered|exists/i.test(error.message) ? tr('auth.exists') : error.message;
		else if (!data.session) { authNotice = tr('auth.created'); authMode = 'signin'; }
		loading = false;
	}

	function friendlyAuthError(message: string) {
		return /invalid login credentials/i.test(message) ? tr('auth.wrong') : message;
	}

	async function importDone() {
		showImport = false;
		await loadSessions();
	}

	async function useDemoAccount() {
		authMode = 'signin';
		email = demoEmail;
		password = demoPassword;
		await signIn();
	}

	async function signOut() {
		await supabase?.auth.signOut();
		userEmail = '';
		password = '';
		sessions = [];
		selectedSession = emptySession;
		view = 'sessions';
	}

	async function loadSessions() {
		if (!supabase) return;
		const generation = ++loadGeneration;
		telemetryLoading = true;
		const { data, error } = await supabase.from('sessions')
			.select('id, track, vehicle, vehicle_type, driver, started_at, lap_count, best_lap_id, devices(kind,name,vehicle_type), laps!laps_session_id_fkey(id,session_id,lap_number,lap_time_s,is_valid)')
			.order('started_at', { ascending: false })
			.order('lap_number', { ascending: true, referencedTable: 'laps' });
		// A newer load or an account switch happened while this request was in flight: drop the stale result.
		if (generation !== loadGeneration) return;
		if (error || !data) { loadError = tr('load.sessions', { msg: error?.message ?? tr('load.noData') }); telemetryLoading = false; return; }
		loadError = '';
		sessions = data.map((row: any) => {
			const session = { ...row, device: Array.isArray(row.devices) ? row.devices[0] : row.devices, laps: (row.laps ?? []).map((lap: Lap) => ({ ...lap, samples: [], braking_zones: [] })) } as Session;
			return { ...session, effective_vehicle_type: effectiveVehicleType(session) };
		});
		if (view === 'detail' && !sessions.some((entry) => entry.id === selectedSession.id)) view = 'sessions';
		telemetryLoading = false;
	}

	async function loadLap(session: Session, lap: Lap) {
		if (!supabase) return;
		const current = sessions.find((entry) => entry.id === session.id)?.laps?.find((l) => l.id === lap.id);
		if (current?.samples?.length) return; // already loaded
		const sampleRows: Sample[] = [];
		for (let from = 0; ; from += 1000) {
			const { data, error } = await supabase.from('samples')
				.select('i,t,dist,x,y,lat,lon,speed,throttle,brake,gear,rpm,acc_lat,acc_long,steering,lean')
				.eq('lap_id', lap.id).order('i').range(from, from + 999);
			if (error || !data) { loadError = tr('load.samples', { n: lap.lap_number, msg: error?.message ?? tr('load.noData') }); return; }
			sampleRows.push(...(data as Sample[]));
			if (data.length < 1000) break;
		}
		const { data: zones, error: zoneError } = await supabase.from('braking_zones').select('*').eq('lap_id', lap.id).order('zone_index');
		if (zoneError) { loadError = tr('load.zones', { n: lap.lap_number, msg: zoneError.message }); return; }
		// Merge into the CURRENT state by lap id. Laps load concurrently, so writing back a copy of the
		// session captured before the await would drop whichever lap finished first.
		const merge = (entry: Session): Session => entry.id !== session.id ? entry
			: { ...entry, laps: (entry.laps ?? []).map((l) => l.id === lap.id ? { ...l, samples: sampleRows, braking_zones: (zones ?? []) as BrakingZone[] } : l) };
		sessions = sessions.map(merge);
		selectedSession = merge(selectedSession);
	}

	function defaultLapIds(session: Session) {
		const allLaps = session.laps ?? [];
		const validLaps = allLaps.filter((lap) => lap.is_valid).sort((a, b) => a.lap_time_s - b.lap_time_s);
		const linkedBest = allLaps.find((lap) => lap.id === session.best_lap_id && lap.is_valid);
		const primary = linkedBest ?? validLaps[0] ?? [...allLaps].sort((a, b) => b.lap_time_s - a.lap_time_s)[0];
		const comparison = validLaps.find((lap) => lap.id !== primary?.id);
		return { selectedId: primary?.id ?? '', compareId: comparison?.id ?? '' };
	}

	async function chooseLap(id: string) {
		selectedLapId = id;
		playIndex = 0;
		if (id === compareLapId) compareLapId = laps.find((entry) => entry.id !== id)?.id ?? '';
		const lap = laps.find((entry) => entry.id === id);
		if (lap) await loadLap(selectedSession, lap);
		const comparison = laps.find((entry) => entry.id === compareLapId);
		if (comparison) await loadLap(selectedSession, comparison);
		await loadDelta();
	}

	async function chooseCompareLap(id: string) {
		compareLapId = id;
		const lap = laps.find((entry) => entry.id === id);
		if (lap) await loadLap(selectedSession, lap);
		await loadDelta();
	}

	async function loadDelta() {
		deltaPoints = [];
		if (!supabase || !selectedLap || !compareLap) return;
		const { data, error } = await supabase.rpc('lap_delta', { p_lap_a: selectedLap.id, p_lap_b: compareLap.id });
		if (!error && data) deltaPoints = data as { dist_m: number; delta_s: number }[];
	}

	function makeSegments(points: Sample[]) {
		if (points.length < 2) return [];
		const xs = points.map((p) => p.x as number), ys = points.map((p) => p.y as number);
		const minX = Math.min(...xs), maxX = Math.max(...xs), minY = Math.min(...ys), maxY = Math.max(...ys);
		const sx = (x: number) => 50 + ((x - minX) / (maxX - minX || 1)) * 700;
		const sy = (y: number) => 35 + (1 - (y - minY) / (maxY - minY || 1)) * 350;
		const minSpeed = Math.min(...points.map((point) => point.speed));
		const maxSpeed = Math.max(...points.map((point) => point.speed));
		return points.slice(0, -1).map((p, i) => {
			const q = points[i + 1];
			const t = Math.max(0, Math.min(1, (p.speed - minSpeed) / (maxSpeed - minSpeed || 1)));
			const hue = 8 + t * 125;
			return { x1: sx(p.x as number), y1: sy(p.y as number), x2: sx(q.x as number), y2: sy(q.y as number), color: `hsl(${hue} 82% 58%)` };
		});
	}

	function mapPosition(x: number | null, y: number | null) {
		if (x === null || y === null || !validPoints.length) return { x: 0, y: 0 };
		const xs = validPoints.map((p) => p.x as number), ys = validPoints.map((p) => p.y as number);
		return { x: 50 + ((x - Math.min(...xs)) / (Math.max(...xs) - Math.min(...xs) || 1)) * 700,
			y: 35 + (1 - (y - Math.min(...ys)) / (Math.max(...ys) - Math.min(...ys) || 1)) * 350 };
	}

	function chartPath(data: Sample[], key: 'acc_long' | 'acc_lat', left: number, top: number, width: number, height: number, min: number, max: number) {
		if (!data.length) return '';
		return data.map((p, i) => `${i ? 'L' : 'M'} ${left + (i / Math.max(1, data.length - 1)) * width} ${top + height - Math.max(0, Math.min(1, (p[key] - min) / (max - min))) * height}`).join(' ');
	}

	function linePath(data: Sample[], left: number, top: number, width: number, height: number) {
		if (!data.length) return '';
		const maxDist = data[data.length - 1].dist || 1;
		return data.map((p, i) => `${i ? 'L' : 'M'} ${left + (p.dist / maxDist) * width} ${top + height - Math.min(1, (p.speed * 3.6) / 300) * height}`).join(' ');
	}

	function deltaLinePath(data: { dist_m: number; delta_s: number }[], left: number, top: number, width: number, height: number) {
		if (!data.length) return '';
		const maxDist = data[data.length - 1].dist_m || 1;
		return data.map((point, i) => `${i ? 'L' : 'M'} ${left + (point.dist_m / maxDist) * width} ${top + height / 2 - (point.delta_s / 1.5) * (height / 2)}`).join(' ');
	}

	async function selectSession(session: Session) {
		selectedSession = session;
		view = 'detail';
		comparisonMode = 'speed';
		deltaPoints = [];
		playIndex = 0;
		telemetryLoading = true;
		const defaults = defaultLapIds(session);
		selectedLapId = defaults.selectedId;
		compareLapId = defaults.compareId;
		const defaultsToLoad = session.laps?.filter((lap) => lap.id === selectedLapId || lap.id === compareLapId) ?? [];
		await Promise.all(defaultsToLoad.map((lap) => loadLap(session, lap)));
		await tick();
		await loadDelta();
		telemetryLoading = false;
	}
</script>

<svelte:head>
	<title>{view === 'detail' ? `${selectedSession.track} · Apex Engineer` : $lang === 'es' ? 'Apex Engineer · Ingeniero de carreras con IA en Supabase' : 'Apex Engineer · AI race engineer on Supabase'}</title>
	<meta name="description" content={$lang === 'es' ? 'Telemetría de carreras LMU + AIM unificada en Supabase, con Claude como tu ingeniero de pista vía MCP.' : 'Unified LMU + AIM racing telemetry on Supabase, with Claude as your race engineer via MCP.'} />
	<meta property="og:title" content={view === 'detail' ? `${selectedSession.track} · Apex Engineer` : $lang === 'es' ? 'Apex Engineer · Ingeniero de carreras con IA en Supabase' : 'Apex Engineer · AI race engineer on Supabase'} />
	<meta property="og:description" content={$lang === 'es' ? 'Telemetría de carreras LMU + AIM unificada en Supabase, con Claude como tu ingeniero de pista vía MCP.' : 'Unified LMU + AIM racing telemetry on Supabase, with Claude as your race engineer via MCP.'} />
	<meta property="og:locale" content={$lang === 'es' ? 'es_SV' : 'en_US'} />
	<meta property="og:locale:alternate" content={$lang === 'es' ? 'en_US' : 'es_SV'} />
	<meta property="og:site_name" content="Apex Engineer" />
	<meta property="og:type" content="website" />
	<meta property="og:url" content="https://apex-engineer-zeta.vercel.app" />
	<meta property="og:image" content="https://apex-engineer-zeta.vercel.app/og-apex-engineer.png" />
	<meta name="twitter:card" content="summary_large_image" />
	<meta name="twitter:title" content={view === 'detail' ? `${selectedSession.track} · Apex Engineer` : $lang === 'es' ? 'Apex Engineer · Ingeniero de carreras con IA en Supabase' : 'Apex Engineer · AI race engineer on Supabase'} />
	<meta name="twitter:description" content={$lang === 'es' ? 'Telemetría de carreras LMU + AIM unificada en Supabase, con Claude como tu ingeniero de pista vía MCP.' : 'Unified LMU + AIM racing telemetry on Supabase, with Claude as your race engineer via MCP.'} />
	<meta name="twitter:image" content="https://apex-engineer-zeta.vercel.app/og-apex-engineer.png" />
</svelte:head>

{#if !configured}
	<main class="login-shell">
		<div class="login-card">
			<div class="brand-mark">A</div>
			<div class="eyebrow">APEX ENGINEER</div>
			<h1>{$t('cfg.title')}</h1>
			<div class="error">{$t('cfg.body')}</div>
		</div>
	</main>
{:else if !userEmail}
	<main class="login-shell split">
		<LoginHero />
		<div class="login-card">
			<div class="brand-mark">A</div>
			<div class="eyebrow">APEX ENGINEER</div>
			<h1>{$t('login.title')}</h1>
			<p>{$t('login.sub')}</p>
			<div class="auth-toggle" role="tablist"><button type="button" role="tab" aria-selected={authMode === 'signin'} class:active={authMode === 'signin'} on:click={() => { authMode = 'signin'; authError = ''; }}>{$t('login.signin')}</button><button type="button" role="tab" aria-selected={authMode === 'signup'} class:active={authMode === 'signup'} on:click={() => { authMode = 'signup'; authError = ''; authNotice = ''; }}>{$t('login.create')}</button></div>
			<form on:submit|preventDefault={() => authMode === 'signin' ? signIn() : signUp()}>
				<label>{$t('login.email')}<input type="email" bind:value={email} autocomplete="email" required /></label>
				<label>{$t('login.password')}<input type="password" bind:value={password} autocomplete={authMode === 'signin' ? 'current-password' : 'new-password'} minlength="6" required /></label>
				{#if authMode === 'signup'}<div class="auth-hint">{$t('login.hint')}</div>{/if}
				{#if authNotice}<div class="notice">{authNotice}</div>{/if}
				{#if authError}<div class="error">{authError}</div>{/if}
				<button class="primary wide" disabled={loading || !ready}>{loading ? $t('login.wait') : authMode === 'signin' ? $t('login.signin') : $t('login.create')}</button>
			</form>
			{#if demoEmail && demoPassword}
				<div class="demo-card">
					<div class="demo-title">{$t('login.demo')}</div>
					<p>{$t('login.demoBlurb')}</p>
					<div class="demo-email">{demoEmail}</div>
					<button type="button" class="secondary wide demo-button" disabled={loading || !ready} on:click={useDemoAccount}>{$t('login.useDemo')}</button>
				</div>
			{/if}
			<div class="login-foot">{$t('login.foot')}</div>
		</div>
	</main>
{:else}
	<div class="app-shell">
		<aside class:open={menuOpen} class="sidebar">
			<a class="brand" href="/" aria-label={$t("nav.home")}><span class="brand-mark small">A</span><span>apex<span class="brand-muted">engineer</span></span></a>
			<div class="workspace-label">{$t("nav.workspaceCaps")}</div>
			<button class:active={view === 'sessions'} class="nav-item" on:click={() => view = 'sessions'}><span class="nav-icon">▤</span> {$t('nav.sessions')} <span class="nav-count">{sessions.length}</span></button>
			<button class:active={view === 'connect'} class="nav-item" on:click={() => view = 'connect'}><span class="nav-icon">✦</span> {$t('nav.connect')}</button>
			<div class="side-spacer"></div>
			<div class="device-card"><span class="online-dot"></span><div><strong>{$t('side.connected')}</strong><small>{$t('side.live')}</small></div></div>
			<div class="profile"><div class="avatar">{userEmail.slice(0, 1).toUpperCase()}</div><div class="profile-copy"><strong>{userEmail}</strong><small>{$t('side.signedIn')}</small></div>{#if userEmail}<button class="icon-button" title={$t("auth.logout")} on:click={signOut}>↗</button>{/if}</div>
		</aside>
		<main class="main-area">
			<header class="topbar"><button class="mobile-menu" on:click={() => menuOpen = !menuOpen}>☰</button><div class="breadcrumbs"><span>{$t('nav.workspace')}</span><span class="crumb-slash">/</span>{#if view === 'sessions'}<strong>{$t('nav.sessions')}</strong>{:else}<button on:click={() => view = 'sessions'}>{$t('nav.sessions')}</button><span class="crumb-slash">/</span><strong>{selectedSession.track}</strong>{/if}</div><div class="top-actions"><span class="live-state"><i></i>{$t('status.connected')}</span><LangToggle /><button class="logout-button" on:click={signOut}>{$t('auth.logout')}</button></div></header>
			<div class="content">
			{#if loadError}<div class="load-error" role="alert">{loadError}</div>{/if}
			{#if telemetryLoading}
				<div class="data-loading"><span class="loading-pulse"></span>{$t('load.telemetry')}</div>
			{:else if view === 'connect'}
				<ConnectClaude {supabase} session={selectedSession.id ? selectedSession : undefined} />
			{:else if view === 'sessions'}
					<section class="page-heading"><div><div class="eyebrow">{$t("sessions.eyebrow")}</div><h1>{$t("nav.sessions")}</h1><p>{$t("sessions.tagline")}</p></div><div class="heading-actions"><button class="primary import-button" on:click={() => showImport = !showImport}>{showImport ? $t('sessions.closeImport') : $t('sessions.import')}</button>{#if sessions.length}<button class="secondary" on:click={() => selectSession(sessions[0])}>{$t('sessions.openLatest')} <span>↗</span></button>{/if}</div></section>
					{#if showImport && supabase}<section class="panel import-panel"><ImportSession {supabase} onDone={importDone} /></section>{/if}
					<div class="session-toolbar"><div class="search-box"><span>⌕</span><input placeholder={$t("sessions.search")} /></div><button class="filter-button">{$t('sessions.allDevices')} <span>⌄</span></button><span class="result-count">{$t('sessions.count', { n: sessions.length })}</span></div>
					<div class="session-list">
						{#if !sessions.length && !loadError}<div class="empty-state" role="status"><strong>{$t('sessions.none')}</strong><span>{$t('sessions.noneSub')}</span></div>{/if}
						{#each sessions as session}
							<button class="session-row" on:click={() => selectSession(session)}>
								<div class="track-thumb"><svg viewBox="0 0 72 48"><path d="M13 27c-4-7 4-14 10-12l7 5 9-8c5-4 10 1 8 6l-3 6 8 1c7 1 7 10 0 11H30c-5 0-6-5-3-8l-7 2c-3 1-6 0-7-3z" /></svg></div>
								<div class="session-main"><strong>{session.track}</strong><span>{session.vehicle} <b>·</b> {session.device?.name ?? $t('sessions.device')}</span></div>
								<div class="session-date"><span>{session.started_at ? new Date(session.started_at).toLocaleDateString($lang === 'es' ? 'es-SV' : 'en-US', { month: 'short', day: 'numeric', year: 'numeric' }) : $t('sessions.recent')}</span><small>{session.started_at ? new Date(session.started_at).toLocaleTimeString($lang === 'es' ? 'es-SV' : 'en-US', { hour: 'numeric', minute: '2-digit' }) : $t('sessions.today')}</small></div>
								<div class="session-stat"><strong>{session.lap_count}</strong><small>{$t('sessions.laps')}</small></div>
								<div class="session-stat best-stat"><strong>{session.laps?.some((lap) => lap.is_valid) ? formatLapTime(Math.min(...session.laps.filter((lap) => lap.is_valid).map((lap) => lap.lap_time_s))) : '—'}</strong><small>{$t('eng.bestLap')}</small></div><span class="row-arrow">→</span>
							</button>
						{/each}
					</div>
				{:else}
					<section class="page-heading detail-heading"><div><div class="eyebrow"><button on:click={() => view = 'sessions'}>{$t('nav.sessions').toUpperCase()}</button><span> / {$t('detail.crumb')}</span></div><h1>{selectedSession.track}</h1><p>{selectedSession.vehicle} <span class="dot-sep">·</span> {selectedSession.driver ?? $t('detail.noDriver')} <span class="dot-sep">·</span> {selectedSession.started_at ? new Date(selectedSession.started_at).toLocaleDateString($lang === 'es' ? 'es-SV' : 'en-US', { month: 'long', day: 'numeric', year: 'numeric' }) : $t('detail.noDate')}</p></div><div class="heading-actions"><button class="secondary"><span class="download-icon">↓</span> {$t('detail.export')}</button><button class="primary" on:click={() => view = 'sessions'}>{$t('detail.all')}</button></div></section>
					<div class="detail-tabs" role="tablist"><button role="tab" aria-selected={detailTab === 'telemetry'} class:active={detailTab === 'telemetry'} on:click={() => detailTab = 'telemetry'}>{$t('tab.telemetry')}</button><button role="tab" aria-selected={detailTab === 'compare'} class:active={detailTab === 'compare'} on:click={() => detailTab = 'compare'}>{$t('tab.compare')}</button><button role="tab" aria-selected={detailTab === 'engineer'} class:active={detailTab === 'engineer'} on:click={() => detailTab = 'engineer'}>{$t('tab.engineer')}</button></div>
					{#if detailTab === 'compare'}
						{#key selectedSession.id}<CompareTab {supabase} session={selectedSession} bind:cursor={compareCursor} defaultA={selectedLapId} defaultB={compareLapId} />{/key}
					{:else if detailTab === 'engineer'}
						{#key selectedSession.id}<EngineerTab {supabase} sessionId={selectedSession.id} />{/key}
					{:else}
					<div class="stat-grid">
						<div class="stat-card"><div class="stat-label">{$t('eng.bestLap')} <span>↗</span></div><div class="stat-value">{bestLap ? formatLapTime(bestLap.lap_time_s) : '—'}</div><div class="stat-foot"><span class="positive">●</span> {$t('eng.lapN', { n: bestLap?.lap_number ?? '—' })} <span class="muted">· {$t('stat.pb')}</span></div></div>
						<div class="stat-card"><div class="stat-label">{$t('stat.sessionLaps')} <span>◷</span></div><div class="stat-value">{selectedSession.lap_count}</div><div class="stat-foot">{laps.filter((lap) => lap.is_valid).length || '—'} {$t('stat.validLaps')} <span class="muted">· {laps.length ? $t('stat.loaded', { n: laps.length }) : $t('stat.awaiting')}</span></div></div>
						<div class="stat-card"><div class="stat-label">{$t('stat.top')} <span>⌁</span></div><div class="stat-value">{samples.length ? Math.max(...samples.map((p) => p.speed)).toFixed(0) : '—'}<em> m/s</em></div><div class="stat-foot">{samples.length ? `${(Math.max(...samples.map((p) => p.speed)) * 3.6).toFixed(0)} km/h` : $t('stat.noGps')}</div></div>
						<div class="stat-card"><div class="stat-label">{$t('stat.device')} <span>⌗</span></div><div class="device-value">{selectedSession.device?.kind === 'aim_xrk' ? 'AIM XRK' : selectedSession.device?.kind?.toUpperCase() ?? $t('stat.telemetry')}</div><div class="stat-foot">{$t(selectedSession.effective_vehicle_type === 'motorcycle' ? 'stat.moto' : selectedSession.effective_vehicle_type === 'kart' ? 'stat.kart' : 'stat.car')}</div></div>
					</div>
					<div class="detail-toolbar"><div><span class="toolbar-title">{$t('lap.analysis')}</span><span class="lap-count">{$t('lap.available', { n: laps.length })}</span></div><div class="lap-controls"><label for="lap-select">{$t('laps.lap')}</label><select id="lap-select" value={selectedLapId} on:change={(event) => chooseLap(event.currentTarget.value)}>{#each laps as lap}<option value={lap.id}>{$t('eng.lapN', { n: lap.lap_number })} · {formatLapTime(lap.lap_time_s)}{lap.is_valid ? '' : ' · ' + $t('cmp.invalid')}</option>{/each}</select><button class:compare-on={showCompare} class="compare-toggle" on:click={() => showCompare = !showCompare}><span class="toggle-dot"></span> {$t('tab.compare')}</button>{#if showCompare && laps.length > 1}<select aria-label={$t("lap.compareWith")} value={compareLapId} on:change={(event) => chooseCompareLap(event.currentTarget.value)}>{#each laps.filter((lap) => lap.id !== selectedLapId) as lap}<option value={lap.id}>{$t('eng.lapN', { n: lap.lap_number })}</option>{/each}</select>{/if}</div></div>
					<div class="analysis-grid">
						<section class="panel map-panel"><div class="panel-heading"><div><h2>{$t('map.title')}</h2><p>{$t('map.speedTrace')} <span class="hint-dot">ⓘ</span></p></div>{#if hasGps}<div class="map-switch" role="tablist"><button role="tab" aria-selected={mapView === 'real'} class:active={mapView === 'real'} on:click={() => mapView = 'real'}>{$t('map.real')}</button><button role="tab" aria-selected={mapView === 'track'} class:active={mapView === 'track'} on:click={() => mapView = 'track'}>{$t('map.speedTrace')}</button></div>{/if}<div class="map-legend"><span class="legend-low"></span> {$t('map.low')} <span class="legend-high"></span> {$t('map.high')} <span class="legend-brake"></span> {$t('map.braking')}</div></div>
							{#if hasGps && mapView === 'real'}<div class="real-map"><MapLayer samples={geoSamples} brakingZones={mapBrakingZones} cursorIndex={playIndex} /></div>{:else}<div class="track-map"><svg viewBox="0 0 800 420" role="img" aria-label={$t("map.aria")}><defs><filter id="glow"><feGaussianBlur stdDeviation="3" result="blur"/><feMerge><feMergeNode in="blur"/><feMergeNode in="SourceGraphic"/></feMerge></filter></defs><path class="track-shadow" d={mapSegments.length ? `M ${mapSegments[0].x1} ${mapSegments[0].y1} ` + mapSegments.map((s) => `L ${s.x2} ${s.y2}`).join(' ') : ''} /><g filter="url(#glow)">{#each mapSegments as segment}<line x1={segment.x1} y1={segment.y1} x2={segment.x2} y2={segment.y2} stroke={segment.color} stroke-width="4" stroke-linecap="round" />{/each}</g>{#each mapBrakingZones as zone}<g transform={`translate(${mapPosition(zone.x, zone.y).x},${mapPosition(zone.x, zone.y).y})`}><circle r="11" class="brake-marker"/><text y="4" text-anchor="middle" class="brake-number">{zone.zone_index}</text></g>{/each}{#if playMarker}<circle cx={playMarker.x} cy={playMarker.y} r="8" class="play-marker" />{/if}</svg><div class="map-empty-note">{validPoints.length ? '' : $t('map.noPos')}</div></div>{/if}
							<div class="play-wrap"><PlayControls {samples} bind:cursorIndex={playIndex} /></div>
							<div class="map-footer"><span><i class="coordinate-dot"></i> {selectedSession.track.toUpperCase()} · {$t('laps.lap')} {selectedLap?.lap_number ?? '—'}</span><span>{$t('map.zones', { n: selectedLap?.braking_zones?.length ?? 0 })} <b>·</b> {$t('map.gps', { n: validPoints.length })}</span></div>
						</section>
						<section class="panel accel-panel"><div class="panel-heading"><div><h2>{$t('acc.title')}</h2><p>{$t('acc.sub')}</p></div><button class="more-button" title={$t("acc.options")}>···</button></div><div class="chart-legend"><span><i class="legend-lat"></i> {$t('acc.lat')} <small>acc_lat</small></span><span><i class="legend-long"></i> {$t('acc.long')} <small>acc_long</small></span></div><div class="chart-wrap"><div class="y-axis"><span>3</span><span>1.5</span><span>0</span><span>−1.5</span><span>−3</span></div><svg viewBox="0 0 600 230" preserveAspectRatio="none" aria-label={$t("acc.aria")}><g class="grid-lines"><line x1="48" y1="20" x2="588" y2="20"/><line x1="48" y1="68" x2="588" y2="68"/><line x1="48" y1="116" x2="588" y2="116"/><line x1="48" y1="164" x2="588" y2="164"/><line x1="48" y1="212" x2="588" y2="212"/></g><path d={lateralPath} class="chart-line lateral-line"/>{#if accelCursorX !== null}<line x1={accelCursorX} y1="20" x2={accelCursorX} y2="212" class="play-cursor"/>{/if}<path d={accelerationPath} class="chart-line long-line"/></svg></div><div class="x-axis"><span>0 m</span><span>{samples.length ? `${Math.round(samples.at(-1)?.dist ?? 0) / 2} m` : '—'}</span><span>{samples.length ? `${Math.round(samples.at(-1)?.dist ?? 0)} m` : '—'}</span></div><div class="chart-caption"><span>{$t('acc.caps')} <b>g</b></span><span><i class="chart-baseline"></i> 0 g</span></div></section>
						<section class="panel compare-panel"><div class="panel-heading"><div><h2>{$t('lc.title')}</h2><p>{comparisonMode === 'speed' ? $t('lc.speed') : $t('lc.delta')} <span class="hint-dot">ⓘ</span></p></div><div class="compare-labels">{#if comparisonMode === 'speed' && compareLap}<span><i class="lap-current"></i> {$t('eng.lapN', { n: selectedLap?.lap_number })}</span><span><i class="lap-compare"></i> {$t('eng.lapN', { n: compareLap.lap_number })}</span>{:else}<button class="mode-toggle" on:click={() => comparisonMode = 'speed'}>{$t('lc.speedBtn')}</button>{/if}<button class="mode-toggle" on:click={() => comparisonMode = comparisonMode === 'speed' ? 'delta' : 'speed'}>{comparisonMode === 'speed' ? $t('lc.deltaBtn') : $t('lc.deltaBtn') + ' ✓'}</button></div></div><div class="compare-chart"><div class="compare-y">{#if comparisonMode === 'speed'}<span>300</span><span>200</span><span>100</span><span>0 km/h</span>{:else}<span>+1.5s</span><span>+0.75s</span><span>0s</span><span>−0.75s</span>{/if}</div><svg viewBox="0 0 600 220" preserveAspectRatio="none" aria-label={comparisonMode === 'speed' ? $t('lc.ariaSpeed') : $t('lc.ariaDelta')}><g class="grid-lines"><line x1="20" y1="20" x2="590" y2="20"/><line x1="20" y1="76" x2="590" y2="76"/><line x1="20" y1="132" x2="590" y2="132"/><line x1="20" y1="188" x2="590" y2="188"/></g>{#if comparisonMode === 'speed'}{#if compareLap && showCompare}<path d={comparePath} class="chart-line compare-line"/>{/if}<path d={currentPath} class="chart-line current-line"/>{#if speedCursorX !== null}<line x1={speedCursorX} y1="20" x2={speedCursorX} y2="188" class="play-cursor"/>{/if}{:else}<line x1="20" y1="104" x2="590" y2="104" class="delta-zero"/><path d={deltaPath} class="chart-line current-line"/>{/if}</svg></div><div class="compare-x"><span>START</span><span>SECTOR 2</span><span>FINISH</span></div><div class="delta-footer"><div><span class="delta-label">LAP DELTA</span><strong class:positive={selectedLap && compareLap && selectedLap.lap_time_s <= compareLap.lap_time_s} class:negative={selectedLap && compareLap && selectedLap.lap_time_s > compareLap.lap_time_s}>{selectedLap && compareLap ? `${selectedLap.lap_time_s <= compareLap.lap_time_s ? '−' : '+'}${Math.abs(selectedLap.lap_time_s - compareLap.lap_time_s).toFixed(3)}s` : '—'}</strong></div><span>{comparisonMode === 'delta' && !deltaPoints.length ? 'Delta data unavailable' : selectedLap && compareLap ? `Lap ${selectedLap.lap_number} ${selectedLap.lap_time_s <= compareLap.lap_time_s ? 'ahead of' : 'behind'} lap ${compareLap.lap_number}` : 'Select two laps to compare'}</span></div></section>
						<section class="panel lap-details"><div class="panel-heading"><div><h2>{$t('ld.title')}</h2><p>{$t('ld.sub')}</p></div><span class="lap-time-chip">{selectedLap ? formatLapTime(selectedLap.lap_time_s) : '—'}</span></div><div class="channel-list"><div><span>{$t('cmp.ch.throttle')}</span><strong>{samples.some((sample) => sample.throttle !== null) ? `${(samples.filter((sample) => sample.throttle !== null && sample.throttle > .95).length / Math.max(1, samples.filter((sample) => sample.throttle !== null).length) * 100).toFixed(0)}%` : $t('ld.na')}</strong><small>{samples.some((sample) => sample.throttle !== null) ? $t('ld.full') : $t('ld.notAim')}</small></div><div><span>{$t('ld.brakeEvents')}</span><strong>{mapBrakingZones.length || '—'}</strong><small>{samples.some((sample) => sample.brake !== null) ? $t('ld.brakeCh') : $t('ld.derived')}</small></div><div><span>{$t('ld.maxLat')}</span><strong>{samples.length ? (Math.max(...samples.map((sample) => Math.abs(sample.acc_lat))) / 9.80665).toFixed(2) : '—'}<small> g</small></strong><small>{$t('ld.corner')}</small></div><div><span>{$t('ld.lean')}</span><strong>{samples.some((sample) => sample.lean !== null) ? `${Math.max(...samples.map((sample) => Math.abs(sample.lean ?? 0))).toFixed(0)}°` : $t('ld.na')}</strong><small>{samples.some((sample) => sample.lean !== null) ? $t('ld.peakLean') : $t('ld.notRec')}</small></div></div><div class="channel-foot"><span class="channel-source">{selectedSession.device?.kind === 'aim_xrk' ? 'AIM XRK' : 'LMU'} {$t('ld.data')}</span><span>10 Hz sample rate</span></div></section>
					</div>
					{/if}
				{/if}
			</div>
		</main>
	</div>
{/if}

<style>
	@import url('https://fonts.googleapis.com/css2?family=DM+Mono:wght@400;500&family=Inter:wght@400;500;600;700&display=swap');
	:global(*){box-sizing:border-box} :global(body){margin:0;background:#101312;color:#e8eeeb;font-family:Inter,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;font-size:13px;-webkit-font-smoothing:antialiased} :global(button),:global(input),:global(select){font:inherit} :global(button){color:inherit;cursor:pointer}
	.app-shell{min-height:100vh;display:flex;background:#101312}.sidebar{width:236px;background:#141816;border-right:1px solid #252b28;display:flex;flex-direction:column;padding:25px 14px 15px;flex-shrink:0}.brand{display:flex;align-items:center;gap:10px;text-decoration:none;color:#f2f6f3;font-size:15px;font-weight:700;padding:0 8px 38px;letter-spacing:-.5px}.brand-muted{color:#94a09a;font-weight:500}.brand-mark{display:grid;place-items:center;width:38px;height:38px;border-radius:12px;background:#163c2d;border:1px solid #266144;color:#3ecf8e;font-size:21px;font-weight:700;font-style:italic}.brand-mark.small{width:30px;height:30px;border-radius:9px;font-size:16px}.workspace-label,.eyebrow{font-family:'DM Mono',monospace;font-size:10px;letter-spacing:1.5px;color:#76817b}.workspace-label{padding:0 10px 10px}.nav-item{height:38px;border:0;background:transparent;text-align:left;padding:0 10px;display:flex;align-items:center;gap:11px;border-radius:6px;color:#98a39d;font-size:12px}.nav-item.active,.nav-item:hover{background:#202723;color:#e8eeeb}.nav-icon{font-size:15px}.nav-count{margin-left:auto;background:#2a332e;color:#8e9b93;border-radius:4px;font:10px 'DM Mono',monospace;padding:3px 6px}.side-spacer{flex:1}.device-card{border:1px solid #29312d;background:#191e1b;border-radius:7px;padding:11px 10px;display:flex;gap:9px;align-items:flex-start;margin:0 2px 14px}.online-dot{width:7px;height:7px;border-radius:50%;background:#3ecf8e;box-shadow:0 0 8px #3ecf8e77;margin-top:4px}.device-card strong,.device-card small,.profile-copy strong,.profile-copy small{display:block}.device-card strong{font-size:10px;font-weight:600;color:#cad2cd}.device-card small{font-size:9px;color:#76817b;margin-top:4px}.profile{border-top:1px solid #282f2b;padding:14px 3px 0;display:flex;align-items:center;gap:9px}.avatar{width:29px;height:29px;background:#4a554e;border-radius:50%;display:grid;place-items:center;font-size:10px;font-weight:600;color:#e3e9e5}.profile-copy{min-width:0;flex:1}.profile-copy strong{font-size:10px;overflow:hidden;text-overflow:ellipsis}.profile-copy small{color:#77827c;font-size:9px;margin-top:3px}.icon-button,.help-button,.more-button{border:1px solid #313934;background:transparent;color:#98a39d;border-radius:5px}.icon-button{width:25px;height:25px}.main-area{flex:1;min-width:0}.topbar{height:58px;border-bottom:1px solid #252b28;display:flex;align-items:center;padding:0 38px;justify-content:space-between}.breadcrumbs{display:flex;align-items:center;gap:11px;color:#78837d;font-size:11px}.breadcrumbs button,.eyebrow button{border:0;background:none;color:inherit;padding:0}.breadcrumbs strong{color:#d8dfda;font-weight:500}.crumb-slash{color:#48514c}.top-actions{display:flex;align-items:center;gap:19px}.live-state{font:9px 'DM Mono',monospace;letter-spacing:.8px;color:#75817a;display:flex;align-items:center;gap:7px}.live-state i{width:6px;height:6px;background:#3ecf8e;border-radius:50%}.help-button{width:20px;height:20px;font-size:11px}.mobile-menu{display:none}.content{max-width:1510px;margin:0 auto;padding:33px 40px 48px}.page-heading{display:flex;justify-content:space-between;align-items:flex-end;margin-bottom:27px}.page-heading h1{margin:7px 0 7px;font-size:27px;letter-spacing:-.8px;font-weight:600;color:#eef3f0}.page-heading p{margin:0;color:#85918a;font-size:11px}.heading-actions{display:flex;gap:8px}.primary,.secondary{height:33px;border-radius:5px;padding:0 13px;font-size:10px;font-weight:600}.primary{border:1px solid #37b77b;background:#3ecf8e;color:#072315}.primary:hover{background:#58d99e}.secondary{background:#191e1b;border:1px solid #323a35;color:#c3ccc6}.secondary span{color:#748078;margin-left:7px}.stat-grid{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px;margin-bottom:20px}.stat-card,.panel{background:#151a17;border:1px solid #29302c;border-radius:7px}.stat-card{height:112px;padding:14px 15px}.stat-label{font:9px 'DM Mono',monospace;letter-spacing:.8px;color:#7e8982;display:flex;justify-content:space-between}.stat-label span{font-family:Inter,sans-serif;color:#536059;font-size:13px}.stat-value{font:24px 'DM Mono',monospace;color:#e9efeb;margin-top:9px;letter-spacing:-1px}.stat-value em{font:10px Inter,sans-serif;color:#8c9890;font-style:normal;letter-spacing:0}.stat-foot{margin-top:7px;color:#9aa59e;font-size:9px}.muted{color:#69756e}.positive{color:#3ecf8e}.device-value{font-size:19px;font-weight:600;margin-top:11px;letter-spacing:.2px}.detail-toolbar{height:48px;border-top:1px solid #29302c;display:flex;justify-content:space-between;align-items:center}.toolbar-title{font-size:12px;font-weight:600}.lap-count{margin-left:8px;color:#718078;font-size:10px}.lap-controls{display:flex;align-items:center;gap:8px}.lap-controls label{font:9px 'DM Mono',monospace;color:#738078;letter-spacing:.7px}.lap-controls select{height:29px;background:#1a201c;border:1px solid #303934;color:#d5ddd8;border-radius:4px;font-size:10px;padding:0 25px 0 8px;max-width:190px}.compare-toggle{height:29px;padding:0 9px;background:#1a201c;border:1px solid #303934;border-radius:4px;color:#87938c;font-size:10px;display:flex;align-items:center;gap:7px}.compare-toggle.compare-on{color:#c5d0c9}.toggle-dot{width:7px;height:7px;background:#3ecf8e;border-radius:50%}.analysis-grid{display:grid;grid-template-columns:minmax(0,1.47fr) minmax(340px,1fr);gap:13px}.panel{min-width:0;overflow:hidden}.map-panel{grid-row:span 2}.panel-heading{height:63px;padding:15px 16px 10px;display:flex;align-items:flex-start;justify-content:space-between}.panel-heading h2{font-size:12px;margin:0 0 5px;font-weight:600;color:#e1e8e3}.panel-heading p{font-size:9px;margin:0;color:#77837c}.hint-dot{color:#536057;margin-left:3px}.map-legend{display:flex;align-items:center;gap:6px;color:#768179;font-size:9px;margin-top:7px}.legend-low,.legend-high{height:3px;width:21px;border-radius:3px}.legend-low{background:#f06445}.legend-high{background:#3ecf8e}.legend-brake{width:8px;height:8px;border-radius:50%;background:#111;border:1px solid #f5f5f5;margin-left:6px}.track-map{height:400px;position:relative;background-image:linear-gradient(#ffffff04 1px,transparent 1px),linear-gradient(90deg,#ffffff04 1px,transparent 1px);background-size:44px 44px;background-position:center}.track-map svg{width:100%;height:100%;overflow:visible}.track-shadow{fill:none;stroke:#242e28;stroke-width:13;stroke-linecap:round;stroke-linejoin:round}.brake-marker{fill:#101312;stroke:#f1f5f2;stroke-width:1.5}.brake-number{fill:#f5f7f5;font:8px 'DM Mono',monospace}.map-empty-note{position:absolute;inset:0;display:grid;place-items:center;color:#5f6c64;font-size:11px;pointer-events:none}.map-footer{height:37px;border-top:1px solid #242b27;display:flex;align-items:center;justify-content:space-between;padding:0 15px;color:#78847d;font-size:9px}.map-footer b{color:#49534d;padding:0 3px}.coordinate-dot{display:inline-block;width:6px;height:6px;border:1px solid #3ecf8e;border-radius:50%;margin-right:6px}.accel-panel{height:285px}.more-button{width:24px;height:20px;line-height:10px}.chart-legend{display:flex;gap:17px;padding:0 16px 3px;color:#9da8a1;font-size:9px}.chart-legend span{display:flex;align-items:center;gap:5px}.chart-legend i{width:7px;height:7px;border-radius:50%}.chart-legend small{font:8px 'DM Mono',monospace;color:#68746c}.legend-lat{background:#a77bf4}.legend-long{background:#3ecf8e}.chart-wrap{height:160px;display:flex;position:relative;padding:3px 10px 0 35px}.chart-wrap svg{width:100%;height:100%;overflow:visible}.y-axis{position:absolute;left:15px;top:0;bottom:5px;display:flex;flex-direction:column;justify-content:space-between;color:#69756d;font:8px 'DM Mono',monospace}.grid-lines line{stroke:#252d28;stroke-width:1;stroke-dasharray:2 4}.chart-line{fill:none;stroke-width:1.8;stroke-linejoin:round;stroke-linecap:round}.lateral-line{stroke:#a77bf4}.long-line{stroke:#3ecf8e}.x-axis{display:flex;justify-content:space-between;margin:2px 14px 0 43px;color:#667269;font:8px 'DM Mono',monospace}.chart-caption{border-top:1px solid #242b27;margin-top:8px;padding:8px 15px 0;display:flex;justify-content:space-between;color:#79857e;font:8px 'DM Mono',monospace;letter-spacing:.5px}.chart-caption b{color:#aab4ae;font-weight:400}.chart-baseline{display:inline-block;width:10px;border-top:1px dashed #718078;vertical-align:middle;margin-right:5px}.compare-panel{height:270px}.compare-labels{display:flex;gap:11px;color:#929d96;font-size:9px;padding-top:4px}.compare-labels span{display:flex;align-items:center;gap:5px}.compare-labels i{width:7px;height:7px;border-radius:50%;background:#3ecf8e}.compare-labels .lap-compare{background:#8d75e8}.compare-chart{height:153px;display:flex;padding:0 10px 0 32px;position:relative}.compare-chart svg{width:100%;height:100%;overflow:visible}.compare-y{position:absolute;left:13px;top:8px;bottom:13px;display:flex;flex-direction:column;justify-content:space-between;color:#69756d;font:8px 'DM Mono',monospace}.compare-line{stroke:#8d75e8;stroke-dasharray:4 3;stroke-width:1.6}.current-line{stroke:#3ecf8e;stroke-width:1.8}.compare-x{display:flex;justify-content:space-between;margin:0 16px 0 40px;color:#68746b;font:8px 'DM Mono',monospace}.delta-footer{border-top:1px solid #242b27;margin-top:9px;height:49px;display:flex;align-items:center;justify-content:space-between;padding:0 15px;color:#77837b;font-size:9px}.delta-footer>div{display:flex;align-items:center;gap:11px}.delta-label{font:8px 'DM Mono',monospace;letter-spacing:.7px}.delta-footer strong{font:15px 'DM Mono',monospace}.negative{color:#ef8068}.lap-details{height:270px}.lap-time-chip{font:10px 'DM Mono',monospace;color:#3ecf8e;background:#183527;border:1px solid #285b3e;padding:5px 7px;border-radius:4px}.channel-list{padding:2px 16px}.channel-list>div{display:grid;grid-template-columns:1fr auto;align-items:center;border-bottom:1px solid #242b27;padding:8px 0}.channel-list>div>span{color:#a6b0aa;font-size:9px}.channel-list strong{font:12px 'DM Mono',monospace;color:#dfe7e1}.channel-list strong small{font:9px Inter,sans-serif;color:#88948d}.channel-list div>small{grid-column:1/-1;color:#68756d;font-size:8px;margin-top:4px}.channel-foot{display:flex;justify-content:space-between;padding:10px 16px;color:#6f7b73;font:8px 'DM Mono',monospace}.channel-source{letter-spacing:.7px;color:#8b978f}.session-toolbar{display:flex;gap:9px;align-items:center;margin:28px 0 13px}.search-box{height:34px;display:flex;align-items:center;gap:9px;padding:0 10px;background:#171c19;border:1px solid #2b332e;border-radius:5px;width:min(350px,50%);color:#6e7a72}.search-box span{font-size:18px}.search-box input{background:none;border:0;outline:none;color:#dce4de;width:100%;font-size:10px}.search-box input::placeholder{color:#69756e}.filter-button{height:34px;background:#171c19;border:1px solid #2b332e;border-radius:5px;padding:0 10px;color:#aab4ad;font-size:10px}.filter-button span{margin-left:14px;color:#707c74}.result-count{margin-left:auto;color:#758078;font-size:10px}.session-list{border:1px solid #29302c;border-radius:7px;overflow:hidden}.session-row{display:grid;grid-template-columns:68px minmax(190px,1fr) 130px 76px 110px 25px;align-items:center;width:100%;min-height:78px;background:#151a17;border:0;border-bottom:1px solid #29302c;text-align:left;padding:10px 16px;gap:13px}.session-row:last-child{border-bottom:0}.session-row:hover{background:#1a201c}.track-thumb{width:56px;height:45px;border:1px solid #303a33;border-radius:5px;background:#19211c;display:grid;place-items:center}.track-thumb svg{width:45px;height:32px}.track-thumb path{fill:none;stroke:#3ecf8e;stroke-width:2;stroke-linecap:round;stroke-linejoin:round}.session-main strong,.session-main span,.session-date span,.session-date small,.session-stat strong,.session-stat small{display:block}.session-main strong{font-size:11px;font-weight:600;color:#dce4de}.session-main span{margin-top:6px;color:#839087;font-size:9px}.session-main b{color:#4c5a51;padding:0 4px}.session-date span{font-size:10px;color:#bec8c1}.session-date small{font-size:9px;color:#738078;margin-top:5px}.session-stat strong{font:11px 'DM Mono',monospace;color:#dce4de}.session-stat small{font:8px 'DM Mono',monospace;letter-spacing:.7px;color:#718078;margin-top:5px}.best-stat strong{color:#3ecf8e}.row-arrow{color:#68746d;font-size:15px}.dot-sep{color:#526057;padding:0 4px}.detail-heading .eyebrow button{cursor:pointer}.login-shell{min-height:100vh;background:radial-gradient(ellipse at 50% 40%,#1b2b22 0,#101312 52%);display:grid;place-items:center;padding:24px}.login-card{width:min(390px,100%);padding:35px;background:#151a17;border:1px solid #2c3830;border-radius:11px;box-shadow:0 24px 80px #0005}.login-card .brand-mark{margin-bottom:24px}.login-card h1{font-size:25px;letter-spacing:-.7px;margin:9px 0}.login-card p{font-size:11px;line-height:1.65;color:#87938b;margin:0 0 25px}.login-card form{display:grid;gap:15px}.login-card label{display:grid;gap:7px;color:#b3beb6;font-size:10px}.login-card input{height:38px;background:#101411;border:1px solid #303a33;border-radius:5px;padding:0 10px;color:#e5ede7;outline:none}.login-card input:focus{border-color:#3ecf8e}.wide{width:100%;height:38px;margin-top:3px}.login-foot{margin-top:21px;text-align:center;color:#647168;font-size:9px}.error{color:#ff9d88;font-size:10px}.download-icon{font-size:14px;margin-right:5px!important}
	.mode-toggle{border:1px solid #354139;background:#1b211d;color:#8e9b92;border-radius:4px;padding:4px 6px;font:8px 'DM Mono',monospace;letter-spacing:.4px}.mode-toggle:hover{color:#3ecf8e;border-color:#3ecf8e}.delta-zero{stroke:#87948b;stroke-width:1;stroke-dasharray:3 4}
	.data-loading{height:300px;display:flex;align-items:center;justify-content:center;gap:10px;color:#87938b;font-size:11px}.loading-pulse{width:8px;height:8px;border-radius:50%;background:#3ecf8e;box-shadow:0 0 12px #3ecf8e88;animation:pulse 1s infinite alternate}@keyframes pulse{to{opacity:.3}}
	@media(max-width:1050px){.content{padding:28px 23px}.topbar{padding:0 24px}.sidebar{width:205px}.analysis-grid{grid-template-columns:minmax(0,1.25fr) minmax(300px,1fr)}.track-map{height:340px}.stat-card{padding:12px}.stat-value{font-size:21px}}
	@media(max-width:760px){.sidebar{position:fixed;z-index:5;left:-240px;top:0;bottom:0;width:230px;transition:left .2s}.sidebar.open{left:0;box-shadow:12px 0 35px #0008}.mobile-menu{display:block;background:none;border:0;color:#9da9a1;font-size:17px;margin-right:10px}.topbar{height:52px;padding:0 15px;justify-content:flex-start}.breadcrumbs{flex:1}.top-actions{gap:10px}.content{padding:25px 15px}.page-heading{align-items:flex-start;gap:12px}.page-heading h1{font-size:23px}.page-heading p{max-width:70vw;line-height:1.5}.heading-actions .secondary{display:none}.stat-grid{grid-template-columns:repeat(2,minmax(0,1fr));gap:8px}.stat-card{height:100px}.stat-label{font-size:8px}.stat-value{font-size:20px}.analysis-grid{grid-template-columns:1fr}.map-panel{grid-row:auto}.track-map{height:320px}.accel-panel,.compare-panel,.lap-details{height:auto;min-height:260px}.chart-wrap{height:160px}.detail-toolbar{height:auto;min-height:55px;align-items:flex-start;padding:10px 0;gap:8px;flex-direction:column}.lap-controls{max-width:100%;flex-wrap:wrap}.lap-controls select{max-width:130px}.session-row{grid-template-columns:45px minmax(110px,1fr) 55px 18px;gap:8px;padding:9px}.track-thumb{width:42px;height:38px}.session-date{display:none}.session-stat{display:none}.session-main strong{font-size:10px}.session-main span{font-size:8px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;max-width:56vw}.session-toolbar{margin-top:20px}.search-box{width:auto;flex:1}.filter-button{padding:0 7px}.result-count{display:none}.map-legend{gap:4px;font-size:8px}.map-footer{font-size:8px;padding:0 9px}.compare-labels{gap:6px;font-size:8px}.detail-heading .heading-actions .primary{padding:0 8px}.device-value{font-size:16px}}
	.demo-card{margin-top:18px;padding:16px;border:1px solid #2c3a33;border-radius:12px;background:#151b18;text-align:left}.demo-title{font-size:11px;letter-spacing:1.4px;color:#7fd6a4;font-weight:700;margin-bottom:6px}.demo-card p{margin:0 0 10px;font-size:13px;line-height:1.45;color:#9da9a1}.demo-email{font-family:ui-monospace,monospace;font-size:12px;color:#d7e0da;margin-bottom:12px;word-break:break-all}.demo-button{width:100%;cursor:pointer}
	.logout-button{background:none;border:1px solid #2c3431;color:#c9d3cd;border-radius:8px;padding:6px 12px;font-size:12px;cursor:pointer}.logout-button:hover{border-color:#4a5650;color:#fff}
	.load-error{margin:0 0 18px;padding:14px 16px;border:1px solid #7a2f2a;background:#2a1513;color:#ffb4ab;border-radius:10px;font-size:14px}
	.auth-toggle{display:flex;gap:4px;padding:4px;margin:18px 0 14px;background:#151b18;border:1px solid #29322e;border-radius:10px}.auth-toggle button{flex:1;padding:8px 10px;border:0;border-radius:7px;background:none;color:#9da9a1;font-size:13px;font-weight:600;cursor:pointer}.auth-toggle button.active{background:#26302b;color:#f2f6f3}
	.auth-hint{font-size:12px;color:#8c9891;margin:-4px 0 10px;text-align:left}.notice{margin:0 0 12px;padding:10px 12px;border:1px solid #2f5a42;background:#13231a;color:#a5e3c0;border-radius:8px;font-size:13px;text-align:left}
	.detail-tabs{display:flex;gap:6px;margin:0 0 18px;border-bottom:1px solid #252b28}.detail-tabs button{background:none;border:0;border-bottom:2px solid transparent;color:#9da9a1;padding:9px 14px;font-size:13px;font-weight:600;cursor:pointer}.detail-tabs button.active{color:#f2f6f3;border-bottom-color:#7fd6a4}
	.import-panel{margin:0 0 18px;padding:18px}.import-button{margin-right:8px}
	.empty-state{display:flex;flex-direction:column;gap:6px;align-items:center;padding:44px 20px;border:1px dashed #2c3431;border-radius:12px;color:#9da9a1;font-size:14px}.empty-state strong{color:#f2f6f3;font-size:16px}
	.map-switch{display:flex;gap:4px;padding:3px;background:#151b18;border:1px solid #29322e;border-radius:9px;margin-right:12px}.map-switch button{padding:5px 10px;border:0;border-radius:6px;background:none;color:#9da9a1;font-size:11px;font-weight:600;cursor:pointer;white-space:nowrap}.map-switch button.active{background:#26302b;color:#f2f6f3}.real-map{border-radius:10px;overflow:hidden}
	.play-marker{fill:#fff;stroke:#101312;stroke-width:3}.play-cursor{stroke:#fff;stroke-width:1.5;opacity:.75;vector-effect:non-scaling-stroke}.play-wrap{margin-top:12px}
</style>
