// editor/ui/src/lib/state/preview.svelte.ts
// Preview state: /api/preview/state payload, the human status line, the
// chosen preview viewport width, and the watch-daemon refusal note.

import { api, elapsedLabel } from '../api';
import type { ErrorResponse, PreviewState } from '../types';

export type PreviewWidth = 'full' | '375' | '768' | '1440';

let hostState = $state.raw<PreviewState | null>(null);
let pending = $state(false);
let requestId = 0;
const displayed = $derived<PreviewState | null>(
  pending && hostState ? { ...hostState, phase: 'running' } : hostState
);

export const preview = $state({
  get data() { return displayed; },
  get watchActive(): boolean { return !!hostState?.watch_active || this.watchRefusal; },
  get canRebuild(): boolean { return !this.watchActive && displayed?.phase !== 'running'; },
  status: 'Preview is not running.',
  width: 'full' as PreviewWidth,
  // Explicit jumps only. Selecting a file must not interrupt site browsing.
  destination: { source: null as string | null },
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

export function previewSource(source: string) {
  preview.destination = { source };
  // Another tab may have reassigned the previous route. Do not frame it
  // while checking the host, or supersede a rebuild already in flight.
  if (pending) return;
  pending = true;
  preview.status = 'Checking the saved page with Boris...';
  return refreshPreviewState();
}

export async function requestPreviewBuild() {
  if (preview.watchActive) return refreshPreviewState();
  const id = ++requestId;
  const started = Date.now();
  pending = true;
  preview.status = 'Boris preview build is running…';
  const result = await api<PreviewState | ErrorResponse>('/api/preview/rebuild', { method: 'POST', body: '{}' });
  if (id !== requestId) return;
  if (result.response.ok) {
    pending = false;
    setPreview(result.data as PreviewState);
    preview.status += ` (${elapsedLabel(started)})`;
    return;
  }

  // A refused or interrupted rebuild is not evidence that the old output
  // is still current. Ask the host, which recorded the file change first.
  const error = (result.data as ErrorResponse).error ?? 'request failed';
  await refreshPreviewState(error);
}

export function clearWatchRefusal() {
  preview.watchRefusal = false;
}

// A Watch transition supersedes even an in-flight rebuild: its response
// describes the previous writer, not the output Watch now owns.
export async function refreshPreviewState(error?: string) {
  const id = ++requestId;
  const state = await api<PreviewState>('/api/preview/state');
  if (id !== requestId) return;
  pending = false;
  if (state.response.ok) {
    setPreview(state.data);
  } else {
    if (hostState?.phase === 'success') {
      hostState = { ...hostState, phase: 'stale', stale_reason: 'earlier_build', exit_code: null };
    }
    preview.status = 'Preview state unavailable. Rebuild to refresh.';
  }
  if (error === 'watch_daemon_active') {
    preview.watchRefusal = !state.response.ok || state.data.watch_active === undefined;
  } else if (error) {
    preview.status = `Preview host failed: ${error}. Existing output is not current.`;
  }
  if (state.response.ok) return state.data;
}
