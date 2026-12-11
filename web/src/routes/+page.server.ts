export function load() {
	const localEnv = import.meta.env as ImportMetaEnv & { SUPABASE_URL?: string; SUPABASE_ANON_KEY?: string };
	return {
		supabaseUrl: localEnv.SUPABASE_URL ?? '',
		supabaseAnonKey: localEnv.SUPABASE_ANON_KEY ?? ''
	};
}
