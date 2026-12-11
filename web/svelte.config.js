import adapter from '@sveltejs/adapter-vercel';
import { vitePreprocess } from '@sveltejs/vite-plugin-svelte';

export default {
	preprocess: vitePreprocess(),
	kit: {
		adapter: adapter(),
		// Local web config lives here; deployment reads PUBLIC_* from Vercel's runtime environment.
		env: { dir: '.' }
	}
};
