<script lang="ts">
  import { fade } from 'svelte/transition';
  import { motionMs } from '../lib/motion';
  import { previewTone } from '../lib/utils';
  import { buffer, dirty } from '../lib/state/buffer.svelte';
  import { preview } from '../lib/state/preview.svelte';

  let {
    onRebuild
  }: {
    onRebuild: () => void;
  } = $props();

  const tone = $derived(previewTone(preview.data));
  let viewport = $state<HTMLDivElement>();
  const source = $derived(preview.destination.source);
  const route = $derived(preview.data?.phase === 'success' && !preview.watchActive
    ? preview.data.routes?.find(entry => entry.source_path === source)
    : undefined);
  const destination = $derived.by(() => {
    if (!preview.data?.preview_url) return '';
    const url = new URL(preview.data.preview_url);
    if (route) url.pathname = `/${route.output_path}`;
    return url.href;
  });
</script>

<section id="preview" class="pane" tabindex="-1" aria-labelledby="preview-heading">
  <div class="pane-heading">
    <h2 id="preview-heading">Preview</h2>
    <div class="preview-actions toolbar" aria-label="Preview actions">
      {#if preview.data?.phase === 'success' || preview.data?.phase === 'stale'}
        <button type="button" class="compact" onclick={() => preview.destination = { source: null }}>Browse site</button>
      {/if}
      <button type="button" class="compact" disabled={!preview.canRebuild} onclick={onRebuild}>Rebuild preview</button>
    </div>
  </div>
  {#key preview.data?.phase ?? 'idle'}
    <p class="preview-state notice" data-tone={tone} in:fade={{ duration: motionMs('fast') }}>
      <strong class="badge" data-tone={tone}>{preview.data?.phase ?? 'idle'}<span class="visually-hidden-text">:</span></strong>
      {#if preview.watchActive}
        <span role="status" aria-label="Watch daemon active note">
          Watch controls HTML output.
          {#if source && preview.data?.phase === 'stale'}Preview opens at the homepage.{/if}
          To verify the saved page, stop Watch in the Watch pane and rebuild Preview.
        </span>
      {:else}
        {preview.status}
      {/if}
    </p>
  {/key}
  {#if source === buffer.activePath && dirty()}
    <p class="notice" data-tone="warn">Unsaved edits are not in Preview. Save to see your changes.</p>
  {/if}
  {#if source && !route && !preview.watchActive && (preview.data?.phase === 'success' || preview.data?.phase === 'stale')}
    <p class="notice" data-tone="warn" role="status">
      {#if preview.data.phase === 'stale'}
        Rebuild Preview to locate this page. The site opens at the previous homepage.
      {:else if !preview.data.routes}
        Page links are unavailable for this build. Opening the site homepage instead.
      {:else}
        No rendered page for {source} in this build. Opening the site homepage instead.
      {/if}
    </p>
  {/if}
  {#if preview.data?.used_stderr_fallback}
    <p class="notice" data-tone="warn">Rich HTML diagnostics are unavailable; this failure message comes from bounded Boris stderr.</p>
  {/if}
  {#if preview.data && (preview.data.phase === 'success' || preview.data.phase === 'stale')}
    <!-- Native arrow-key scrolling needs a focusable scroll container. -->
    <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
    <div
      class="preview-viewport"
      bind:this={viewport}
      role="region"
      aria-label="Scrollable site preview"
      aria-describedby="preview-size-note"
      tabindex={preview.width === 'full' ? undefined : 0}
    >
      <div class="preview-frame" style:width={preview.width === 'full' ? '100%' : `${preview.width}px`}>
        {#key preview.destination}
          <iframe
            title="Boris site preview"
            src={`${destination}&generation=${preview.data.generation}`}
            sandbox="allow-same-origin"
          ></iframe>
        {/key}
      </div>
    </div>
    <a class="button-link" href={destination} target="_blank" rel="noreferrer">Open preview in new tab</a>
    <p id="preview-size-note" class="preview-size-note">
      {#if preview.width === 'full'}
        Responsive CSS viewport: fills the pane.
      {:else}
        {preview.width}px CSS viewport, at actual size. Scroll horizontally to inspect the rest.
      {/if}
    </p>
  {:else}
    <p class="empty-state" class:is-loading={preview.data?.phase === 'running'}>No valid Boris preview output is available yet.</p>
  {/if}
  <fieldset class="preview-viewports" aria-label="Preview width">
    <legend>Preview width</legend>
    <label><input type="radio" name="preview-width" value="full" checked={preview.width === 'full'} onchange={() => (preview.width = 'full')} /> Full pane</label>
    <label><input type="radio" name="preview-width" value="375" checked={preview.width === '375'} onchange={() => (preview.width = '375')} /> 375px</label>
    <label><input type="radio" name="preview-width" value="768" checked={preview.width === '768'} onchange={() => (preview.width = '768')} /> 768px</label>
    <label><input type="radio" name="preview-width" value="1440" checked={preview.width === '1440'} onchange={() => (preview.width = '1440')} /> 1440px</label>
    {#if viewport && preview.width !== 'full'}
      <button type="button" class="compact" onclick={() => viewport?.focus()}>Focus preview</button>
    {/if}
  </fieldset>
  <details class="preview-a11y disclosure">
    <summary>Accessibility review aid</summary>
    <p>This list does not replace a screen reader or a real audit.</p>
    <ul>
      <li>Open the preview in a new tab and read the page with your screen reader.</li>
      <li>Tab through the compiled page without a pointer.</li>
      <li>Check that status is not color-only.</li>
    </ul>
  </details>
</section>
