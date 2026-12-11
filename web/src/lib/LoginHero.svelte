<script lang="ts">
	import { t } from '$lib/i18n';
</script>

<div class="hero">
	<picture>
		<source media="(max-width: 899px)" srcset="/login-rider-640.webp" type="image/webp" />
		<source srcset="/login-rider.webp" type="image/webp" />
		<img src="/login-rider.jpg" alt={$t('login.heroAlt')} loading="eager" fetchpriority="high" width="1080" height="1080" decoding="async" />
	</picture>
	<div class="fade"></div>
	<div class="seam"></div>
	<div class="caption">
		<span>{$t('login.heroCaption')}</span>
		<small>{$t('login.heroCredit')}</small>
	</div>
</div>

<style>
	.hero { position: relative; overflow: hidden; background: #101312; height: 38vh; width: 100%; }
	picture, img { display: block; width: 100%; height: 100%; }
	img { object-fit: cover; object-position: 35% center; }
	.fade { position: absolute; inset: 0; background: linear-gradient(to bottom, transparent 40%, #101312 100%); pointer-events: none; }
	.seam { display: none; }
	.caption { position: absolute; left: 18px; bottom: 16px; right: 18px; display: grid; gap: 4px; font-family: 'DM Mono', monospace; color: #f2f6f3; text-shadow: 0 1px 6px #000c; }
	.caption span { font-size: 11px; letter-spacing: 1.4px; }
	.caption small { font-size: 10px; letter-spacing: 0.6px; color: #d4dcd7; }
	@media (min-width: 900px) {
		.hero { height: 100vh; min-height: 560px; }
		.fade { background: linear-gradient(to right, transparent 55%, #101312 100%); }
		.seam { display: block; position: absolute; top: 0; bottom: 0; right: 0; width: 1px; background: linear-gradient(to bottom, transparent, #3ecf8e, transparent); box-shadow: 0 0 22px 3px #3ecf8e66; }
		.caption { left: 28px; bottom: 26px; right: auto; }
	}
	:global(.login-shell.split) { padding: 0; display: grid; grid-template-columns: 1fr; place-items: start center; align-content: start; background: #101312; }
	:global(.login-shell.split .login-card) { position: relative; margin: -44px 20px 32px; width: min(390px, calc(100% - 40px)); }
	@media (min-width: 900px) {
		:global(.login-shell.split) { grid-template-columns: 55fr 45fr; place-items: center; min-height: 100vh; }
		:global(.login-shell.split .login-card) { margin: 24px; }
	}
</style>
