import { sveltekit } from '@sveltejs/kit/vite';
import { defineConfig } from 'vite';

// Env comes from the repo-root .env. Only PUBLIC_* names reach the browser (via $env/dynamic/public);
// nothing is injected with `define`, so server-only keys cannot end up in the bundle.
export default defineConfig({
	envDir: '..',
	plugins: [sveltekit()]
});
