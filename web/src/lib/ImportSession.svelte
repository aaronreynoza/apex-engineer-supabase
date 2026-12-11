<script lang="ts">
	import { t, tr } from '$lib/i18n';
	// Import a unified-format session (session.json + laps.json + samples.csv) with the user's own JWT.
	// Mount: <ImportSession {supabase} onDone={() => reloadSessions()} />
	import type { SupabaseClient } from '@supabase/supabase-js';

	let { supabase, onDone }: { supabase: SupabaseClient; onDone: (sessionId: string) => void } = $props();

	const MAX_LAPS = 60;
	const MAX_SAMPLES = 60000;
	const BATCH = 2000;
	const MAX_CSV_BYTES = 25 * 1024 * 1024;
	const MAX_JSON_BYTES = 1024 * 1024;
	const COLS = ['lap_number','i','t','dist','x','y','lat','lon','speed','throttle','brake','gear','rpm',
		'acc_lat','acc_long','steering','lean'] as const;
	const REQUIRED = ['lap_number','i','t','dist','speed','acc_lat','acc_long'];
	// [min, max] sanity ranges; columns not listed only need to be finite numbers
	const RANGE: Record<string, [number, number]> = {
		i: [0, 4000], t: [0, 3600], dist: [0, 100000], speed: [0, 150], throttle: [0, 1], brake: [0, 1],
		gear: [0, 12], rpm: [0, 30000], acc_lat: [-100, 100], acc_long: [-100, 100], steering: [-1.5, 1.5],
		lean: [-90, 90], lat: [-90, 90], lon: [-180, 180]
	};

	let files: Record<string, File | null> = $state({ session: null, laps: null, samples: null });
	let errors: string[] = $state([]);
	let progress = $state(0);
	let status = $state('');
	let busy = $state(false);

	function pick(kind: 'session' | 'laps' | 'samples', e: Event) {
		files[kind] = (e.target as HTMLInputElement).files?.[0] ?? null;
	}

	function parseLine(line: string): string[] {
		const out: string[] = [];
		let cur = '', q = false;
		for (let k = 0; k < line.length; k++) {
			const c = line[k];
			if (q) {
				if (c === '"' && line[k + 1] === '"') { cur += '"'; k++; }
				else if (c === '"') q = false;
				else cur += c;
			} else if (c === '"') q = true;
			else if (c === ',') { out.push(cur); cur = ''; }
			else cur += c;
		}
		out.push(cur);
		return out;
	}

	// Yields lines one at a time without splitting the whole file into an array.
	function* lines(text: string) {
		let pos = 0;
		while (pos < text.length) {
			let nl = text.indexOf('\n', pos);
			if (nl === -1) nl = text.length;
			const line = text.slice(pos, text[nl - 1] === '\r' ? nl - 1 : nl);
			pos = nl + 1;
			if (line) yield line;
		}
	}

	const isNum = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v);

	async function validate() {
		const errs: string[] = [];
		const add = (m: string) => { if (errs.length < 15) errs.push(m); };
		if (!files.session || !files.laps || !files.samples) { return { errs: ['Choose all three files.'] }; }
		if (files.session.size > MAX_JSON_BYTES || files.laps.size > MAX_JSON_BYTES)
			return { errs: ['session.json / laps.json must each be under 1 MB.'] };
		if (files.samples.size > MAX_CSV_BYTES)
			return { errs: [`samples.csv is too large (${(files.samples.size / 1048576).toFixed(1)} MB, max 25 MB).`] };
		let session: any, laps: any[];
		try { session = JSON.parse(await files.session.text()); } catch { return { errs: ['session.json is not valid JSON.'] }; }
		try { laps = JSON.parse(await files.laps.text()); } catch { return { errs: ['laps.json is not valid JSON.'] }; }

		for (const k of ['device_kind','source_file','track','vehicle'])
			if (typeof session[k] !== 'string' || !session[k]) add(`session.json: "${k}" is required (text)`);
		if (session.vehicle_type != null && !['car','motorcycle','kart'].includes(session.vehicle_type)) add('session.json: vehicle_type must be "car", "motorcycle" or "kart" (or omitted)');
		if (!['lmu','aim_xrk'].includes(session.device_kind)) add('session.json: device_kind must be "lmu" or "aim_xrk"');
		if (session.started_at != null && Number.isNaN(Date.parse(session.started_at))) add('session.json: started_at is not a date');
		if (!Array.isArray(laps) || laps.length === 0) add('laps.json must be a non-empty array');
		else if (laps.length > MAX_LAPS) add(`laps.json: at most ${MAX_LAPS} laps (got ${laps.length})`);
		const lapNums = new Set<number>();
		for (const l of Array.isArray(laps) ? laps : []) {
			if (!Number.isInteger(l.lap_number) || l.lap_number < 1) add(`laps.json: bad lap_number ${l.lap_number}`);
			else if (lapNums.has(l.lap_number)) add(`laps.json: duplicate lap_number ${l.lap_number}`);
			else lapNums.add(l.lap_number);
			if (!isNum(l.lap_time_s) || l.lap_time_s <= 0) add(`laps.json: lap ${l.lap_number} lap_time_s must be a positive number`);
			if (typeof l.is_valid !== 'boolean') add(`laps.json: lap ${l.lap_number} is_valid must be true/false`);
		}

		const it = lines(await files.samples.text());
		const first = it.next();
		if (first.done) return { errs: [...errs, 'samples.csv is empty'] };
		const header = parseLine(first.value).map((h) => h.trim());
		const empty = header.some((h) => h === '');
		const dups = header.filter((h, k) => h !== '' && header.indexOf(h) !== k);
		const missing = (COLS as readonly string[]).filter((c) => !header.includes(c));
		const unknown = header.filter((h) => h !== '' && !(COLS as readonly string[]).includes(h));
		if (empty || dups.length || missing.length || unknown.length) {
			const parts: string[] = [];
			if (empty) parts.push('empty column name');
			if (dups.length) parts.push(`duplicate columns: ${[...new Set(dups)].join(', ')}`);
			if (missing.length) parts.push(`missing columns: ${missing.join(', ')}`);
			if (unknown.length) parts.push(`unknown columns: ${unknown.join(', ')}`);
			return { errs: [...errs, `samples.csv header must be exactly: ${COLS.join(',')} (${parts.join('; ')})`] };
		}

		const idx = Object.fromEntries(header.map((h, k) => [h, k]));
		const samples: Record<string, number | null>[] = [];
		const seen = new Set<string>();
		let r = 1;
		for (const line of it) {
			r++;
			if (samples.length >= MAX_SAMPLES) { add(`samples.csv: more than ${MAX_SAMPLES.toLocaleString()} rows (limit). Split the session or trim the file.`); break; }
			if (errs.length >= 15) break;
			const row = parseLine(line);
			if (row.length !== header.length) { add(`samples.csv line ${r}: expected ${header.length} columns`); continue; }
			const o: Record<string, number | null> = {};
			for (const c of COLS) {
				const raw = row[idx[c]].trim();
				if (raw === '') {
					if (REQUIRED.includes(c)) add(`samples.csv line ${r}: "${c}" must not be empty`);
					o[c] = null; continue;
				}
				const v = Number(raw);
				if (!Number.isFinite(v)) { add(`samples.csv line ${r}: "${c}" is not a number ("${raw}")`); continue; }
				const rg = RANGE[c];
				if (rg && (v < rg[0] || v > rg[1])) add(`samples.csv line ${r}: "${c}"=${v} outside ${rg[0]}..${rg[1]}`);
				o[c] = v;
			}
			if (!lapNums.has(o.lap_number as number)) add(`samples.csv line ${r}: lap_number ${o.lap_number} is not in laps.json`);
			const key = `${o.lap_number}:${o.i}`;
			if (seen.has(key)) add(`samples.csv line ${r}: duplicate (lap_number, i) = ${key}`);
			seen.add(key);
			samples.push(o);
		}
		if (samples.length === 0 && errs.length === 0) add('samples.csv has no data rows');
		const withSamples = new Set(samples.map((s) => s.lap_number));
		for (const n of lapNums) if (!withSamples.has(n) && errs.length < 15) add(`lap ${n} has no samples`);
		return { errs, session, laps, samples };
	}

	async function run() {
		errors = []; progress = 0; busy = true; status = tr('imp.validating');
		let sessionId: string | null = null;
		try {
			const v = await validate();
			if (v.errs.length) { errors = v.errs; return; }
			const { session, laps, samples } = v as any;

			status = tr('imp.creating');
			const { data: dev, error: de } = await supabase.from('devices').select('id').eq('kind', session.device_kind).single();
			if (de) throw de;
			// whitelist columns: never send owner_id / is_shared / best_lap_id from the file
			const { data: s, error: se } = await supabase.from('sessions').insert({
				device_id: dev.id, source_file: session.source_file, track: session.track, vehicle: session.vehicle,
				driver: session.driver ?? null, started_at: session.started_at ?? null, lap_count: laps.length,
				meta: session.meta ?? {}, vehicle_type: session.vehicle_type ?? null
			}).select('id').single();
			if (se) throw se;
			sessionId = s.id;

			const { data: lr, error: le } = await supabase.from('laps').insert(laps.map((l: any) => ({
				session_id: sessionId, lap_number: l.lap_number, lap_time_s: l.lap_time_s, is_valid: l.is_valid,
				sector_times_s: l.sector_times_s ?? null
			}))).select('id, lap_number');
			if (le) throw le;
			const lapId = new Map<number, string>(lr.map((l: any) => [l.lap_number, l.id]));

			status = tr('imp.uploading');
			for (let k = 0; k < samples.length; k += BATCH) {
				const batch = samples.slice(k, k + BATCH).map((o: any) => {
					const { lap_number, ...rest } = o;
					return { lap_id: lapId.get(lap_number), ...rest };
				});
				const { error } = await supabase.from('samples').insert(batch);
				if (error) throw error;
				progress = Math.min(100, Math.round(((k + batch.length) / samples.length) * 95));
			}

			status = tr('imp.analysing');
			const { data: fin, error: fe } = await supabase.rpc('finalize_import', { p_session_id: sessionId });
			if (fe) throw fe;
			if (!fin?.ok) { sessionId = null; errors = [fin?.error ?? 'Import rejected']; return; }
			progress = 100; status = tr('imp.done'); sessionId = null;
			onDone(fin.session_id);
		} catch (e: any) {
			errors = [e?.message ?? String(e)];
			if (sessionId) await supabase.from('sessions').delete().eq('id', sessionId); // cascade cleans partial import
		} finally {
			busy = false;
		}
	}
</script>

<div class="import">
	<h3>{$t('imp.title')}</h3>
	<p>
		{$t('imp.unified')} <a href="/templates/unified/session.json" download>session.json</a>,
		<a href="/templates/unified/laps.json" download>laps.json</a>,
		<a href="/templates/unified/samples.csv" download>samples.csv</a> — {$t('imp.template')}
		{$t('imp.limits', { laps: MAX_LAPS, samples: MAX_SAMPLES.toLocaleString() })}
	</p>
	<label>session.json <input type="file" accept=".json" onchange={(e) => pick('session', e)} disabled={busy} /></label>
	<label>laps.json <input type="file" accept=".json" onchange={(e) => pick('laps', e)} disabled={busy} /></label>
	<label>samples.csv <input type="file" accept=".csv" onchange={(e) => pick('samples', e)} disabled={busy} /></label>
	<button onclick={run} disabled={busy || !files.session || !files.laps || !files.samples}>
		{busy ? status : $t('imp.title')}
	</button>
	{#if busy || progress}<progress max="100" value={progress}></progress>{/if}
	{#if errors.length}
		<ul class="errors">{#each errors as e}<li>{e}</li>{/each}</ul>
	{/if}
</div>

<style>
	.import { display: grid; gap: 0.5rem; max-width: 36rem; }
	label { display: flex; justify-content: space-between; gap: 1rem; }
	.errors { color: #b00020; margin: 0; padding-left: 1.2rem; }
	progress { width: 100%; }
</style>
