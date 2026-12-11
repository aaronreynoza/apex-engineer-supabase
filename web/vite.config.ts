import { sveltekit } from '@sveltejs/kit/vite';
import { defineConfig, loadEnv } from 'vite';

export default defineConfig(({ mode }) => {
	const localEnv = loadEnv(mode, '..', '');
	return {
		envDir: '..',
		plugins: [sveltekit()],
		define: {
			'import.meta.env.SUPABASE_URL': JSON.stringify(localEnv.SUPABASE_URL ?? ''),
			'import.meta.env.SUPABASE_ANON_KEY': JSON.stringify(localEnv.SUPABASE_ANON_KEY ?? '')
		}
	};
});
