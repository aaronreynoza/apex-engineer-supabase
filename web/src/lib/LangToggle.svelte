<script lang="ts">
	import { lang, t } from '$lib/i18n';
</script>

<div class="lang-toggle" role="group" aria-label={$t('lang.toggle')}>
	<button class:on={$lang === 'es'} on:click={() => lang.set('es')}>ES</button>
	<button class:on={$lang === 'en'} on:click={() => lang.set('en')}>EN</button>
</div>

<style>
	.lang-toggle { display: inline-flex; border: 1px solid #ffffff33; border-radius: 6px; overflow: hidden; }
	button { background: transparent; color: inherit; border: 0; padding: 4px 9px; font: inherit; font-size: 12px; cursor: pointer; opacity: 0.6; }
	button.on { background: #ffffff22; opacity: 1; font-weight: 700; }
</style>
