// editor/ui/src/lib/state/preview.svelte.ts
// Preview state: /api/preview/state payload, the human status line, the
// chosen preview viewport width, and the watch-daemon refusal note.

import { api, elapsedLabel } from '../api';
import type { ErrorResponse, PreviewState } from '../types';

export type PreviewWidth = 'full' | '375' | '768' | '1440';

let hostState = $state.raw<PreviewState | null>(null);
let building = $state(false);
let buildId = 0;
const displayed = $derived<PreviewState | null>(
  building && hostState ? { ...hostState, phase: 'running' } : hostState
);

export const preview = $state({
  get data() { return displayed; },
  status: 'Preview is not running.',
  width: 'full' as PreviewWidth,
  // True after the host refused a rebuild with watch_daemon_active. Cleared
  // by a fresh authoritative preview payload or by the watch state module
  // when the daemon is observed stopping.
  watchRefusal: false
});

export function setPreview(state: PreviewState) {
  hostState = state;
  preview.status = state.message;
  preview.watchRefusal = false;
}

export async function requestPreviewBuild() {
  const id = ++buildId;
  const started = Date.now();
  building = true;
  preview.status = 'Boris preview build is running…';
  const result = await api<PreviewState | ErrorResponse>('/api/preview/rebuild', { method: 'POST', body: '{}' });
  if (id !== buildId) return;
  if (result.response.ok) {
    building = false;
    setPreview(result.data as PreviewState);
    preview.status += ` (${elapsedLabel(started)})`;
    return;
  }

  // A refused or interrupted rebuild is not evidence that the old output
  // is still current. Ask the host, which recorded the file change first.
  const error = (result.data as ErrorResponse).error ?? 'request failed';
  const state = await api<PreviewState>('/api/preview/state');
  if (id !== buildId) return;
  building = false;
  if (state.response.ok) {
    setPreview(state.data);
  } else if (hostState?.phase === 'success') {
    hostState = { ...hostState, phase: 'stale', stale_reason: 'earlier_build', exit_code: null };
  }
  if (error === 'watch_daemon_active') {
    preview.watchRefusal = true;
    preview.status = 'Preview rebuild was refused: the watch daemon owns the dist/ writer while it runs. Stop the watch daemon in the Watch pane to rebuild manually.';
  } else {
    preview.status = `Preview host failed: ${error}. Existing output is not current.`;
  }
}

export function clearWatchRefusal() {
  preview.watchRefusal = false;
}

// Re-reads the authoritative preview payload; used by the watch state module
// when the daemon starts or stops so `watch_active` follows the daemon
// without waiting for the next rebuild.
export async function refreshPreviewState() {
  if (building) return;
  const id = buildId;
  const result = await api<PreviewState>('/api/preview/state');
  if (result.response.ok && id === buildId && !building) setPreview(result.data as PreviewState);
}
