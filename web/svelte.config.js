import adapter from '@sveltejs/adapter-auto';
import { vitePreprocess } from '@sveltejs/vite-plugin-svelte';

export default {
	preprocess: vitePreprocess(),
	kit: {
		adapter: adapter(),
		// One .env at the repo root serves the parsers, loader and web app. Only PUBLIC_* reaches the browser.
		env: { dir: '..' }
	}
};
