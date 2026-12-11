import { writable, derived, get } from 'svelte/store';

import es from './es';
import en from './en';

export type Lang = 'es' | 'en';
export const DEFAULT_LANG: Lang = 'es';
const dicts: Record<Lang, Record<string, string>> = { es, en };
const KEY = 'apex.lang';

export const lang = writable<Lang>(DEFAULT_LANG);

/** Call once on mount (browser only): restores the saved language and keeps <html lang> + storage in sync. */
export function initLang() {
	if (typeof window === 'undefined') return;
	const saved = localStorage.getItem(KEY);
	if (saved === 'es' || saved === 'en') lang.set(saved);
	lang.subscribe((l) => {
		document.documentElement.lang = l;
		localStorage.setItem(KEY, l);
	});
}

function translate(l: Lang, key: string, params?: Record<string, string | number>): string {
	let s = dicts[l][key] ?? dicts.en[key] ?? key;
	if (params) for (const [k, v] of Object.entries(params)) s = s.replaceAll(`{${k}}`, String(v));
	return s;
}

/** Reactive: use `$t('key')` or `$t('key', { n: 3 })` in components. */
export const t = derived(lang, (l) => (key: string, params?: Record<string, string | number>) => translate(l, key, params));

/** Non-reactive helper for scripts: `tr('key')`. */
export const tr = (key: string, params?: Record<string, string | number>) => translate(get(lang), key, params);

/** Locale-aware number formatting; es-SV uses comma decimals. Units are appended by the caller (km/h, m, g, s). */
export const numberFormat = derived(lang, (l) => (n: number, digits = 1) =>
	new Intl.NumberFormat(l === 'es' ? 'es-SV' : 'en-US', { minimumFractionDigits: digits, maximumFractionDigits: digits }).format(n)
);
