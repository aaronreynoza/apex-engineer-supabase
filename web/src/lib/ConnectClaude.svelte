<script lang="ts">
	// Connect Claude: hands the signed-in user a ready-to-paste MCP command for race-engineer-mcp.
	// The access token only lives in this component's state: never logged, never stored, masked on screen.
	import type { SupabaseClient } from '@supabase/supabase-js';
	import { env } from '$env/dynamic/public';
	import { lang } from '$lib/i18n';

	const COPY = {
		es: {
			title: 'Conecta a Claude, tu ingeniero de pista', sub: 'Servidor MCP · solo lectura · corre como tú (RLS)',
			lead1: 'le da a Claude siete herramientas sobre tus propias vueltas: informe de sesión y vuelta ideal, comparación de vueltas, informe por curva, zonas de frenado y delta de vuelta. Claude las llama con',
			lead2: 'tu', lead3: 'token de acceso, así que ve exactamente lo que ves aquí (tus sesiones y las compartidas) y no puede cambiar nada. Pregúntale en tus palabras: responde con curvas, metros y km/h de tus datos.',
			url: 'URL DEL SERVIDOR', copy: 'Copiar', copied: 'Copiado', signin: 'Inicia sesión para obtener tu comando de conexión.',
			tokTitle: '1 · Tu token de acceso', signedAs: 'sesión de', expires: 'vence en {n} min', refresh: 'Renovar token', refreshing: 'Renovando…',
			token: 'TOKEN', reveal: 'Mostrar', hide: 'Ocultar',
			tokNote1: 'El token dura 1 hora. Si Claude recibe', tokNote2: ', pulsa', tokNote3: 'y vuelve a agregar el servidor. Trátalo como una contraseña: no lo pegues en chats compartidos.',
			codeSub: 'una línea en tu terminal', copyCmd: 'Copiar comando', expired: '¿Venció el token?', expired2: ', y pega un comando nuevo.',
			deskSub: 'Settings → Developer → Edit Config, y reinicia', copyCfg: 'Copiar config',
			deskNote1: 'Agrégalo a', deskNote2: '(necesita Node.js para', deskNote3: '). Los conectores personalizados de claude.ai usan OAuth: usa Claude Code o Desktop.',
			askTitle: '3 · Pregúntale a tu ingeniero', askSub: 'clic para copiar', clip: 'Portapapeles no disponible: muestra el token y cópialo a mano.', notSigned: 'Sin sesión.',
			q: ['Lista mis sesiones y dime qué debo corregir primero.', '¿Cuál es mi vuelta ideal{at}, y en qué curva está el mayor tiempo?', 'Compara mi mejor vuelta con mi vuelta limpia más lenta: ¿dónde se fue el tiempo?', 'En la moto: ¿qué tan consistente es mi ángulo de inclinación vuelta a vuelta, y dónde puedo inclinar más?'],
			at: ' en {track}'
		},
		en: {
			title: 'Connect Claude, your race engineer', sub: 'MCP server · read-only · runs as you (RLS)',
			lead1: 'gives Claude seven tools over your own laps: session report and ideal lap, lap comparison, corner report, braking zones, lap delta. Claude calls them with',
			lead2: 'your', lead3: 'access token, so it sees exactly what you see here (your sessions and shared ones) and cannot change anything. Ask in plain words; it answers with corners, metres and km/h from your data.',
			url: 'SERVER URL', copy: 'Copy', copied: 'Copied', signin: 'Sign in to get your connection command.',
			tokTitle: '1 · Your access token', signedAs: 'signed in as', expires: 'expires in {n} min', refresh: 'Refresh token', refreshing: 'Refreshing…',
			token: 'TOKEN', reveal: 'Reveal', hide: 'Hide',
			tokNote1: 'Tokens last 1 hour. When Claude gets', tokNote2: ', press', tokNote3: "and re-add the server. Treat it like a password: don't paste it into shared chats.",
			codeSub: 'one line in your terminal', copyCmd: 'Copy command', expired: 'Token expired?', expired2: ', then paste a fresh command.',
			deskSub: 'Settings → Developer → Edit Config, then restart', copyCfg: 'Copy config',
			deskNote1: 'Merge into', deskNote2: '(needs Node.js for', deskNote3: '). claude.ai custom connectors use OAuth, so use Claude Code or Desktop.',
			askTitle: '3 · Ask your engineer', askSub: 'click to copy', clip: 'Clipboard not available: reveal the token and copy it by hand.', notSigned: 'Not signed in.',
			q: ['List my sessions and tell me what to fix first.', 'What is my ideal lap{at}, and which corner has the most time in it?', 'Compare my best lap with my slowest clean lap: where did the time go?', 'On the bike: how consistent is my lean angle lap to lap, and where can I lean more?'],
			at: ' at {track}'
		}
	};
	const c = $derived(COPY[$lang] ?? COPY.es);

	let { supabase, session = null }: { supabase: SupabaseClient | null; session?: { id: string; track?: string } | null } = $props();

	const base = (env.PUBLIC_SUPABASE_URL ?? 'https://iundqfggeellpfoajcig.supabase.co').replace(/\/$/, '');
	const serverUrl = `${base}/functions/v1/race-engineer-mcp`;

	let token = $state('');
	let expiresAt = $state<number | null>(null); // epoch seconds
	let email = $state('');
	let now = $state(Date.now() / 1000);
	let reveal = $state(false);
	let copied = $state('');
	let busy = $state(false);
	let error = $state('');

	async function readSession(refresh = false) {
		if (!supabase) return;
		busy = true;
		error = '';
		const { data, error: err } = refresh ? await supabase.auth.refreshSession() : await supabase.auth.getSession();
		busy = false;
		if (err || !data.session) {
			token = '';
			error = err?.message ?? c.notSigned;
			return;
		}
		token = data.session.access_token;
		expiresAt = data.session.expires_at ?? null;
		email = data.session.user?.email ?? '';
	}

	$effect(() => {
		if (supabase) readSession();
	});
	$effect(() => {
		const t = setInterval(() => (now = Date.now() / 1000), 15000);
		return () => clearInterval(t);
	});

	const minutesLeft = $derived(expiresAt ? Math.max(0, Math.round((expiresAt - now) / 60)) : null);
	const masked = $derived(token ? `${token.slice(0, 12)}…${token.slice(-6)}` : '');
	const shown = (t: string) => (reveal ? t : masked);
	const cliCommand = (t: string) =>
		`claude mcp add --transport http race-engineer ${serverUrl} --header "Authorization: Bearer ${t}"`;
	const desktopConfig = (t: string) =>
		JSON.stringify({ mcpServers: { 'race-engineer': { command: 'npx', args: ['-y', 'mcp-remote', serverUrl, '--header', `Authorization: Bearer ${t}`] } } }, null, 2);

	async function copy(label: string, text: string) {
		try {
			await navigator.clipboard.writeText(text);
			copied = label;
			setTimeout(() => (copied = copied === label ? '' : copied), 1800);
		} catch {
			error = c.clip;
		}
	}

	const questions = $derived(c.q.map((q) => q.replace('{at}', session?.track ? c.at.replace('{track}', session.track) : '')));
</script>

<section class="cc">
	<div class="panel intro">
		<div class="head">
			<h2>{c.title}</h2>
			<p>{c.sub}</p>
		</div>
		<p class="lead"><b>race-engineer-mcp</b> {c.lead1} <em>{c.lead2}</em> {c.lead3}</p>
		<div class="kv"><span>{c.url}</span><code>{serverUrl}</code><button onclick={() => copy('url', serverUrl)}>{copied === 'url' ? c.copied : c.copy}</button></div>
	</div>

	{#if !supabase}
		<div class="panel empty">{c.signin}</div>
	{:else}
		<div class="panel">
			<div class="head row">
				<div><h2>{c.tokTitle}</h2><p>{email ? `${c.signedAs} ${email}` : ''}</p></div>
				<div class="exp {minutesLeft !== null && minutesLeft < 10 ? 'warn' : ''}">
					{#if minutesLeft !== null}{c.expires.replace('{n}', String(minutesLeft))}{/if}
					<button class="ghost" disabled={busy} onclick={() => readSession(true)}>{busy ? c.refreshing : c.refresh}</button>
				</div>
			</div>
			{#if token}
				<div class="kv">
					<span>{c.token}</span><code class="tok">{shown(token)}</code>
					<button class="ghost" onclick={() => (reveal = !reveal)}>{reveal ? c.hide : c.reveal}</button>
					<button onclick={() => copy('token', token)}>{copied === 'token' ? c.copied : c.copy}</button>
				</div>
				<p class="note">{c.tokNote1} <code>401</code>{c.tokNote2} <b>{c.refresh}</b> {c.tokNote3}</p>
			{/if}
			{#if error}<p class="err">{error}</p>{/if}
		</div>

		{#if token}
			<div class="grid">
				<div class="panel">
					<div class="head"><h2>2 · Claude Code</h2><p>{c.codeSub}</p></div>
					<pre>{cliCommand(reveal ? token : masked)}</pre>
					<div class="actions"><button onclick={() => copy('cli', cliCommand(token))}>{copied === 'cli' ? c.copied : c.copyCmd}</button></div>
					<p class="note">{c.expired} <code>claude mcp remove race-engineer</code>{c.expired2}</p>
				</div>
				<div class="panel">
					<div class="head"><h2>2 · Claude Desktop</h2><p>{c.deskSub}</p></div>
					<pre>{desktopConfig(reveal ? token : masked)}</pre>
					<div class="actions"><button onclick={() => copy('desktop', desktopConfig(token))}>{copied === 'desktop' ? c.copied : c.copyCfg}</button></div>
					<p class="note">{c.deskNote1} <code>claude_desktop_config.json</code> {c.deskNote2} <code>mcp-remote</code>{c.deskNote3}</p>
				</div>
			</div>
		{/if}

		<div class="panel">
			<div class="head"><h2>{c.askTitle}</h2><p>{c.askSub}</p></div>
			<ul class="qs">
				{#each questions as q, i}
					<li><button class="q" onclick={() => copy(`q${i}`, q)}>{q}<span>{copied === `q${i}` ? c.copied : '⧉'}</span></button></li>
				{/each}
			</ul>
		</div>
	{/if}
</section>

<style>
	.cc{display:grid;gap:13px;font-family:Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;color:#e8eeeb}
	.panel{background:#151a17;border:1px solid #29302c;border-radius:7px;min-width:0;padding-bottom:6px}
	.grid{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:13px}
	.head{padding:15px 16px 8px}.head.row{display:flex;justify-content:space-between;align-items:flex-start;gap:12px}
	.head h2{font-size:12px;margin:0 0 5px;font-weight:600;color:#e1e8e3}
	.head p{font-size:9px;margin:0;color:#77837c}
	.lead{margin:0 16px 12px;font-size:11px;line-height:1.7;color:#b9c3bd;max-width:860px}
	.lead b{color:#3ecf8e;font-weight:600}
	.kv{display:flex;align-items:center;gap:9px;margin:0 16px 10px;padding:8px 10px;background:#101411;border:1px solid #29302c;border-radius:5px}
	.kv span{font:9px 'DM Mono',monospace;letter-spacing:.8px;color:#76817b;flex-shrink:0}
	.kv code{font:10.5px 'DM Mono',monospace;color:#dfe7e1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;flex:1;min-width:0}
	.kv code.tok{color:#3ecf8e}
	button{height:27px;border-radius:4px;padding:0 11px;font:600 10px Inter,sans-serif;border:1px solid #37b77b;background:#3ecf8e;color:#072315;cursor:pointer;flex-shrink:0}
	button:hover{background:#58d99e}
	button.ghost{background:#1a201c;border:1px solid #323a35;color:#c3ccc6}
	button.ghost:hover{border-color:#3ecf8e;color:#3ecf8e}
	button:disabled{opacity:.6;cursor:default}
	.exp{display:flex;align-items:center;gap:10px;font:9px 'DM Mono',monospace;color:#87938b}
	.exp.warn{color:#f0b45e}
	pre{margin:0 16px;padding:10px 12px;background:#101411;border:1px solid #29302c;border-radius:5px;font:10px/1.6 'DM Mono',monospace;color:#cfd8d2;white-space:pre-wrap;word-break:break-all}
	.actions{display:flex;justify-content:flex-end;margin:8px 16px 0}
	.note{margin:8px 16px 10px;color:#6f7b73;font-size:9.5px;line-height:1.55}
	.note code{font-family:'DM Mono',monospace;color:#aab4ae}
	.err{margin:4px 16px 10px;color:#ff9d88;font-size:10px}
	.empty{padding:40px;text-align:center;color:#87938b;font-size:11px}
	.qs{list-style:none;margin:0;padding:0 16px 8px;display:grid;gap:6px}
	.q{width:100%;height:auto;min-height:34px;display:flex;justify-content:space-between;align-items:center;gap:10px;text-align:left;background:#1a201c;border:1px solid #2c3530;color:#dfe7e1;font:500 11px Inter,sans-serif;padding:8px 11px}
	.q:hover{background:#1e2621;border-color:#3ecf8e;color:#eef3f0}
	.q span{color:#3ecf8e;font:10px 'DM Mono',monospace}
	@media(max-width:900px){.grid{grid-template-columns:1fr}}
</style>
