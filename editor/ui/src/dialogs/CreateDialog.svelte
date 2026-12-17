<script lang="ts">
  import { tick } from 'svelte';
  import { dialogs } from '../lib/state/dialogs.svelte';
  import { graph } from '../lib/state/graph.svelte';
  import { preview } from '../lib/state/preview.svelte';
  import { problems } from '../lib/state/problems.svelte';

  let {
    dialog = $bindable(),
    onKeydown,
    onClose,
    onCreate,
    onLoadParents,
    onCancel
  }: {
    dialog: HTMLDialogElement | undefined;
    onKeydown: (event: KeyboardEvent) => void;
    onClose: () => void;
    onCreate: (content: string) => void;
    onLoadParents: () => Promise<void>;
    onCancel: () => void;
  } = $props();

  const page = $derived(dialogs.page);
  let parentPicker = $state<HTMLSelectElement>();
  const parents = $derived(preview.data?.phase === 'success' && preview.data.routes
    ? preview.data.routes.map(route => ({ id: route.entity_id, title: null }))
    : graph.payload?.graph?.nodes ?? []);
  const submitReady = $derived(!dialogs.creating && dialogs.createPath.trim() && (!page || page.title.trim()));

  function updateTitle(title: string) {
    if (!page) return;
    page.title = title;
    dialogs.createError = '';
    if (page.pathEdited) return;
    const stem = title.toLowerCase().replace(/[^\p{L}\p{N}\p{M}]+/gu, '-').replace(/^-|-$/g, '');
    dialogs.createPath = title.trim() ? `${page.folder}${stem || 'new-page'}.md` : '';
  }

  function submit() {
    if (!submitReady) return;
    if (!page) return onCreate('');
    const title = page.title.trim();
    // Boris quotes have no escape sequences. Use plain scalars where possible.
    const scalar = (value: string) => /^[|>['"{&*]/.test(value) ? `"${value}"` : value;
    if ([title, page.parent].some(value => /[\r\n]/.test(value) || (scalar(value) !== value && value.includes('"')))) {
      dialogs.createError = 'Boris cannot quote this title or parent. Use curly quotes instead of straight double quotes.';
      return;
    }
    const parent = page.parent ? `parent: ${scalar(page.parent)}\n` : '';
    onCreate(`---\ntitle: ${scalar(title)}\n${parent}---\n\n# ${title}\n\n`);
  }
</script>

<dialog bind:this={dialog} class:new-page={page !== null} onkeydown={onKeydown} onclose={onClose} oncancel={event => { if (dialogs.creating) event.preventDefault(); }} aria-labelledby="create-heading">
  <h2 id="create-heading">{page ? 'New page' : 'Create file'}</h2>
  <form onsubmit={(event) => { event.preventDefault(); submit(); }}>
    {#if page}
      <label for="page-title">Title</label>
      <input id="page-title" value={page.title} oninput={event => updateTitle(event.currentTarget.value)} />
      <label for="page-parent">Parent (optional)</label>
      <select id="page-parent" bind:this={parentPicker} bind:value={page.parent}>
        <option value="">No parent</option>
        {#each parents as parent}
          <option value={parent.id}>{parent.title ? `${parent.title} (${parent.id})` : parent.id}</option>
        {/each}
      </select>
      {#if !parents.length}
        <button type="button" class="compact" disabled={problems.running} onclick={async () => {
          const current = page;
          await onLoadParents();
          await tick();
          if (!dialog?.open || current !== page) return;
          if (!parents.length) dialogs.createError = 'Could not load parents. Check Problems or create a page without a parent.';
          else if (document.activeElement === document.body) parentPicker?.focus();
        }}>Load parents from Boris</button>
      {/if}
    {:else}
      <p>Use a project-relative path under content/ or themes/, or boris.json. Markdown (<code>.md</code>), Textile (<code>.textile</code>), and Cooklang (<code>.cook</code>) pages are valid.</p>
    {/if}
    <label for="create-path">New file path</label>
    <input
      id="create-path"
      value={dialogs.createPath}
      aria-invalid={dialogs.createError ? 'true' : undefined}
      aria-describedby={dialogs.createError ? 'create-error' : undefined}
      oninput={(e) => {
        if (page) page.pathEdited = true;
        dialogs.createPath = (e.currentTarget as HTMLInputElement).value;
        dialogs.createError = '';
      }}
    />
    {#if dialogs.createError}
      <p id="create-error" class="notice" data-tone="danger" role="alert">{dialogs.createError}</p>
    {/if}
    <div class="dialog-actions toolbar">
      <button type="button" disabled={dialogs.creating} aria-keyshortcuts="Escape" onclick={onCancel}>Cancel<kbd aria-hidden="true">Esc</kbd></button>
      <button type="submit" class="primary" disabled={!submitReady} aria-keyshortcuts="Enter">{page ? 'Create page' : 'Create file'}<kbd aria-hidden="true">Enter</kbd></button>
    </div>
  </form>
</dialog>
