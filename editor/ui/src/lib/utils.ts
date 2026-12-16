// editor/ui/src/lib/utils.ts
// Pure helpers extracted from App.svelte. No fetch, no DOM, no closure.
// Each function is a deliberate pure extraction so it can be unit-tested
// outside Playwright and reused by future scoped components.

import type {
  AnalysisFinding,
  AuthoringPayload,
  CommandMode,
  CommandResult,
  CompletionKind,
  FailureClass,
  GraphDocument,
  GraphEndpoint,
  GraphLink,
  GraphNav,
  GraphNode,
  JsonSchemaProperty,
  PaletteItem,
  PreviewState,
  Problem,
  ProblemGroup,
  RecipeQuantity,
  RecipeScaleQuantity,
  Suggestion,
  ValidateState,
  WatchStatePayload,
} from './types';
import { visibleFileLimit } from './types';

export function commandLabel(mode: CommandMode): string {
  return (
    {
      validate: 'Validate project',
      ir_build: 'Build diagnostics',
      html_build: 'Build HTML',
      check: 'Check graph',
      impact: 'Run impact',
      plan: 'Run publication plan',
      recipe_scale: 'Scale recipe',
      graph_export: 'Export graph',
      proof_verify: 'Verify proof',
    } satisfies Record<CommandMode, string>
  )[mode];
}

export function versionLabel(version: { compiler_id: string; supported?: { ir?: string[] } }): string {
  const ir = version.supported?.ir;
  const range = ir && ir.length > 0 ? `; IR ${ir[0]}${ir.length > 1 ? `–${ir[ir.length - 1]}` : ''}` : '';
  return `Compiler: ${version.compiler_id}${range}`;
}

export function failureLabel(result: CommandResult): string {
  const { failure_class: failure, exit_code: exitCode } = result;
  if (result.mode === 'validate' && failure === 'terminated' && result.problems.some(p => p.origin === 'process')) {
    return 'Validation unavailable';
  }
  const labels: Record<FailureClass, string> = {
    success: 'Success',
    content: 'Content or graph failure',
    usage: 'Usage or configuration failure',
    io: 'I/O or system failure',
    terminated: 'Process terminated',
  };
  return exitCode === null ? labels[failure] : `${labels[failure]} (exit ${exitCode})`;
}

export function groupProblems(problems: Problem[]): ProblemGroup[] {
  const groups = new Map<string, ProblemGroup>();
  for (const problem of problems) {
    const source = problem.source_path ?? 'Project';
    const code = problem.code ?? 'Unstructured Boris output';
    const key = `${source}\u0000${problem.severity}\u0000${code}`;
    const existing = groups.get(key);
    if (existing) {
      existing.problems.push(problem);
    } else {
      groups.set(key, { key, label: `${source} · ${problem.severity} · ${code}`, problems: [problem] });
    }
  }
  const severityOrder = { error: 0, warning: 1, info: 2 };
  return [...groups.values()].sort((left, right) => {
    const source = (left.problems[0].source_path ?? '\uffff').localeCompare(right.problems[0].source_path ?? '\uffff');
    if (source !== 0) return source;
    const severity = severityOrder[left.problems[0].severity] - severityOrder[right.problems[0].severity];
    return severity !== 0 ? severity : left.label.localeCompare(right.label);
  });
}

export function projectPathForProblem(sourcePath: string): string {
  if (sourcePath === 'boris.json' || sourcePath.startsWith('content/') || sourcePath.startsWith('themes/'))
    return sourcePath;
  return `content/${sourcePath}`;
}

export function projectPathForGraphSource(sourcePath: string): string {
  return projectPathForProblem(sourcePath);
}

export function nodeForPath(graph: GraphDocument | null, path: string): GraphNode | null {
  if (!graph || !path) return null;
  return graph.nodes.find((node) => projectPathForGraphSource(node.sourcePath) === path) ?? null;
}

export function nodeForId(graph: GraphDocument | null, id: string): GraphNode | null {
  if (!graph) return null;
  return graph.nodes.find((node) => node.id === id) ?? null;
}

export function navForNode(graph: GraphDocument | null, node: GraphNode | null): GraphNav | null {
  if (!graph || !node) return null;
  return graph.nav.find((entry) => entry.id === node.id) ?? null;
}

export function graphLinksForIndices(graph: GraphDocument | null, indices: number[]): GraphLink[] {
  if (!graph) return [];
  return indices.flatMap((index) => {
    const node = graph.nodes.find((entry) => entry.index === index);
    if (!node) return [];
    return [
      {
        label: node.title ? `${node.id} · ${node.title}` : node.id,
        path: projectPathForGraphSource(node.sourcePath),
        kind: 'page',
      },
    ];
  });
}

export function endpointPath(graph: GraphDocument | null, endpoint: GraphEndpoint): string | null {
  if (endpoint.type === 'page') {
    const node = nodeForId(graph, endpoint.value);
    return node ? projectPathForGraphSource(node.sourcePath) : null;
  }
  return projectPathForGraphSource(endpoint.value);
}

export function outgoingGraphLinks(graph: GraphDocument | null, node: GraphNode | null): GraphLink[] {
  if (!graph || !node) return [];
  return graph.edges.flatMap((edge) => {
    if (edge.from.type !== 'page' || edge.from.value !== node.id || edge.kind === 'parent') return [];
    const path = endpointPath(graph, edge.to);
    if (!path) return [];
    return [{ label: `${edge.kind} → ${edge.to.value}`, path, kind: edge.kind }];
  });
}

export function incomingGraphLinks(graph: GraphDocument | null, node: GraphNode | null): GraphLink[] {
  if (!graph || !node) return [];
  const incoming = graph.reverseIndex.find((entry) => entry.target.type === 'page' && entry.target.value === node.id);
  if (!incoming) return [];
  return incoming.incomingEdges.flatMap((index) => {
    const edge = graph.edges[index];
    if (!edge) return [];
    const path = endpointPath(graph, edge.from);
    if (!path) return [];
    return [{ label: `${edge.kind} ← ${edge.from.value}`, path, kind: edge.kind }];
  });
}

export function wikiLinksInSource(source: string): string[] {
  const ids: string[] = [];
  const seen = new Set<string>();
  const pattern = /\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|[^\]]*)?\]\]/g;
  let match: RegExpExecArray | null;
  while ((match = pattern.exec(source))) {
    const id = match[1].trim();
    if (!id || seen.has(id)) continue;
    seen.add(id);
    ids.push(id);
  }
  return ids;
}

export function quantityLabel(quantity: RecipeQuantity): string {
  return [quantity.amount, quantity.unit].filter((part) => part.trim() !== '').join(' ');
}

export function displayQuantity(
  authored: RecipeQuantity,
  scaled: RecipeScaleQuantity | undefined,
  timer: boolean,
): string {
  const original = quantityLabel(authored);
  if (timer || !scaled || scaled.amount.scaled === scaled.amount.original) return original || '—';
  const scaledLabel = [scaled.amount.scaled, scaled.unit].filter((part) => part.trim() !== '').join(' ');
  if (!original) return scaledLabel || '—';
  return `${original} → ${scaledLabel}`;
}

export function escapeHtml(value: string): string {
  return value.replace(/[&<>"']/g, (character) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[character] ?? character));
}

export function sourceOffset(source: string, line: number | null, column: number | null): number {
  if (!line || line < 1) return 0;
  let lineStart = 0;
  for (let currentLine = 1; currentLine < line; currentLine += 1) {
    const newline = source.indexOf('\n', lineStart);
    if (newline < 0) return source.length;
    lineStart = newline + 1;
  }
  if (!column || column <= 1) return lineStart;
  const lineEnd = source.indexOf('\n', lineStart);
  const text = source.slice(lineStart, lineEnd < 0 ? source.length : lineEnd);
  const wantedBytes = column - 1;
  let consumedBytes = 0;
  let codeUnits = 0;
  const encoder = new TextEncoder();
  for (const character of text) {
    const bytes = encoder.encode(character).length;
    if (consumedBytes + bytes > wantedBytes) break;
    consumedBytes += bytes;
    codeUnits += character.length;
  }
  return lineStart + codeUnits;
}

export function packetCopyKey(problem: Problem): string {
  return `${problem.code ?? ''}\0${problem.source_path ?? ''}\0${problem.line ?? ''}\0${problem.column ?? ''}\0${problem.packet}`;
}

export function packetCopyLabel(problem: Problem): string {
  return `Copy packet for ${problem.code ?? 'unstructured Boris output'} at ${problem.source_path ?? 'project'}`;
}

export function problemLocationLabel(problem: Problem | AnalysisFinding): string {
  if (!problem.source_path) return 'project';
  if (!problem.line) return problem.source_path;
  return `${problem.source_path} line ${problem.line}${problem.column ? ` column ${problem.column}` : ''}`;
}

export function schemaHint(property: JsonSchemaProperty): string {
  const type = Array.isArray(property.type)
    ? property.type.filter((value) => value !== 'null').join(' or ')
    : (property.type ?? 'value');
  const bounds = property.maxLength
    ? ` · at most ${property.maxLength} characters`
    : property.maxItems
      ? ` · at most ${property.maxItems} items`
      : '';
  return `${type}${bounds}`;
}

export function completionSuggestions(
  payload: AuthoringPayload | null,
  kind: CompletionKind,
  query: string,
): Suggestion[] {
  if (!payload) return [];
  const schema = payload.frontmatter_schema.properties;
  const index = payload.completion;
  let values: Suggestion[] = [];
  if (kind === 'frontmatter_key')
    values = Object.entries(schema).map(([name, property]) => ({
      value: name,
      insert: `${name}: `,
      detail: schemaHint(property),
    }));
  if (kind === 'status')
    values = (schema.status?.enum ?? [])
      .filter((value): value is string => typeof value === 'string')
      .map((value) => ({ value, insert: value, detail: 'Closed enum from Boris frontmatter schema' }));
  if (kind === 'entity' || kind === 'relation_target')
    values = (index?.entities ?? []).map((entity) => ({
      value: entity.id,
      insert: entity.id,
      detail: `${entity.role}${entity.title ? ` · ${entity.title}` : ''}`,
    }));
  if (kind === 'wiki_link')
    values = (index?.entities ?? []).map((entity) => ({
      value: entity.id,
      insert: `[[${entity.id}]]`,
      detail: entity.title ?? entity.role,
    }));
  if (kind === 'parent')
    values = (index?.parent_targets ?? []).map((value) => ({
      value,
      insert: value,
      detail: 'Observed parent target from completion.json',
    }));
  if (kind === 'relation_kind')
    values = (index?.relation_kinds ?? []).map((value) => ({
      value,
      insert: `${value}=`,
      detail: 'Relation kind from completion.json',
    }));
  if (kind === 'layout_slot')
    values = (index?.layout_slots ?? []).map((value) => ({
      value,
      insert: `{{${value}}}`,
      detail: 'Closed layout slot from completion.json',
    }));
  const needle = query.trim().toLocaleLowerCase();
  return values.filter((item) => !needle || item.value.toLocaleLowerCase().startsWith(needle)).slice(0, 50);
}

// --- status tones (#1044) ---
// One mapping from host-reported state to the shared badge/notice tones. A
// tone only restates the state name the host sent; it never adds a verdict.

export type Tone = 'neutral' | 'busy' | 'ok' | 'warn' | 'danger';

export function stateTone(state: 'idle' | 'running' | 'success' | 'failed' | 'stale' | undefined): Tone {
  switch (state) {
    case 'running':
      return 'busy';
    case 'success':
      return 'ok';
    case 'failed':
      return 'danger';
    case 'stale':
      return 'warn';
    default:
      return 'neutral';
  }
}

// `stale` covers two host facts, named by `stale_reason`: output from an
// earlier build and a failed rebuild that kept the last valid tree.
// Only the second is a failure, so only it reads as one. A host without the
// field leaves the exit code to tell them apart (null → earlier build).
export function previewTone(state: Pick<PreviewState, 'phase' | 'exit_code' | 'stale_reason'> | null): Tone {
  if (!state) return 'neutral';
  if (state.phase !== 'stale') return stateTone(state.phase);
  const failed = state.stale_reason === undefined
    ? state.exit_code !== null && state.exit_code !== 0
    : state.stale_reason === 'failed_rebuild';
  return failed ? 'danger' : 'warn';
}

export function severityTone(severity: Problem['severity'] | undefined): Tone {
  if (severity === 'error') return 'danger';
  if (severity === 'warning') return 'warn';
  return 'neutral';
}

// --- validation helpers (honest state naming #654) ---

export function validationStatusLabel(state: ValidateState | null): string {
  if (!state) return '';
  const cycle = state.cycle ?? 0;
  const count = state.problems_count ?? 0;
  switch (state.state) {
    case 'idle':
      return 'Validation is idle. Run Validate project to start the daemon.';
    case 'running':
      return cycle ? 'Waiting for an updated validation report…' : 'Validation is running the first cycle…';
    case 'success':
      return `Validation passed (cycle ${cycle}).`;
    case 'failed':
      return `Validation failed — ${count} problem${count === 1 ? '' : 's'} (cycle ${cycle}).`;
    case 'stale':
      return 'Validation daemon is restarting with backoff.';
    default:
      return '';
  }
}

export function reportAgeLabel(ageMs: number | null | undefined): string {
  if (ageMs == null) return 'Report age: —';
  if (ageMs < 1000) return 'Report age: <1s';
  if (ageMs < 60_000) return `Report age: ${Math.floor(ageMs / 1000)}s`;
  const minutes = Math.floor(ageMs / 60_000);
  const seconds = Math.floor((ageMs % 60_000) / 1000);
  return `Report age: ${minutes}m ${seconds}s`;
}

export function validationCycleLabel(state: ValidateState | null): string {
  if (!state || state.cycle === undefined) return 'Cycle: — · Report age: —';
  return `Cycle ${state.cycle} · ${reportAgeLabel(state.report_age_ms)}`;
}

// --- watch daemon helpers (honest event + state naming) ---

export type WatchEventTone = 'ok' | 'failure' | 'info';

// Summarizes one compiler --watch-json NDJSON object for the bounded feed.
// Shapes come from docs/contracts/watch-mode.md §8; unknown future events pass
// through honestly named instead of being dropped or guessed.
export function watchEventSummary(event: Record<string, unknown>): { kind: string; label: string; tone: WatchEventTone } {
  const kind = typeof event.event === 'string' ? event.event : 'unknown';
  if (kind === 'hello') {
    const compiler = typeof event.compiler === 'string' ? event.compiler : 'unknown compiler';
    return {
      kind,
      label: `Handshake: ${compiler} speaks watch events schema ${String(event.watch_events_schema ?? '?')}.`,
      tone: 'info'
    };
  }
  if (kind === 'build-started') {
    return { kind, label: `Build started (${String(event.phase ?? 'build')}).`, tone: 'info' };
  }
  if (kind === 'build-succeeded') {
    const pages = event.pages_written;
    const pagesLabel = typeof pages === 'number'
      ? `${pages} page${pages === 1 ? '' : 's'} written`
      : 'no page count reported';
    const duration = event.duration_ms;
    const durationLabel = typeof duration === 'number' ? `${duration} ms` : 'duration not reported';
    const changed = Array.isArray(event.changed) && event.changed.length > 0
      ? ` Changed: ${(event.changed as unknown[]).map(String).join(', ')}.`
      : '';
    return { kind, label: `Build succeeded: ${pagesLabel} in ${durationLabel}.${changed}`, tone: 'ok' };
  }
  if (kind === 'build-failed') {
    const errors = typeof event.errors === 'number' ? event.errors : null;
    const count = errors !== null ? `${errors} error${errors === 1 ? '' : 's'}` : 'errors reported';
    const first = firstWatchDiagnostic(event.diagnostics);
    const recovery = event.recoverable === false
      ? ' Not recoverable; supervision restarts the daemon.'
      : '';
    return { kind, label: `Build failed: ${count}${first ? ` — ${first}` : ''}.${recovery}`, tone: 'failure' };
  }
  if (kind === 'watcher-started') {
    return { kind, label: 'Watcher is polling for changes.', tone: 'info' };
  }
  if (kind === 'serve-started') {
    return { kind, label: `Watch serve bound ${String(event.url ?? 'a loopback port')}.`, tone: 'info' };
  }
  if (kind === 'watch-error') {
    return { kind, label: `Watch error: ${String(event.message ?? 'unknown error')}.`, tone: 'failure' };
  }
  if (kind === 'watch-stopped') {
    return { kind, label: `Watch stopped (${String(event.reason ?? 'shutdown')}).`, tone: 'info' };
  }
  return { kind, label: `Unrecognized watch event “${kind}” passed through by the compiler.`, tone: 'info' };
}

// First diagnostic line of a build-failed event: code + source + message,
// byte-faithful to the build-report diagnostic shape (sourcePath, line).
function firstWatchDiagnostic(diagnostics: unknown): string {
  if (!Array.isArray(diagnostics)) return '';
  const first = diagnostics.find(entry => typeof entry === 'object' && entry !== null) as Record<string, unknown> | undefined;
  if (!first) return '';
  const code = typeof first.code === 'string' ? first.code : '';
  const line = typeof first.line === 'number' ? `:${first.line}` : '';
  const source = typeof first.sourcePath === 'string' ? `${first.sourcePath}${line}` : '';
  const message = typeof first.message === 'string' ? first.message : '';
  return [code, source, message].filter(part => part !== '').join(' ');
}

export function watchUnsupportedLabel(): string {
  return 'This Boris build does not support the watch daemon.';
}

export function watchStatusLabel(state: WatchStatePayload | null, supported: boolean | null): string {
  if (supported === false) return watchUnsupportedLabel();
  if (supported === null) return 'Checking whether this Boris build supports the watch daemon…';
  if (!state) return 'Waiting for the watch daemon state…';
  switch (state.state) {
    case 'idle':
      return 'Watch daemon is idle. Start it to build on change.';
    case 'running':
      return 'Watch daemon is running.';
    case 'success':
      return `Watch build succeeded (cycle ${state.cycle ?? 0}).`;
    case 'failed':
      return `Watch build failed (cycle ${state.cycle ?? 0}).`;
    case 'stale':
      return 'Watch daemon is restarting with backoff.';
    default:
      return 'Waiting for the watch daemon state…';
  }
}

export function watchMetaLabel(state: WatchStatePayload | null): string {
  if (!state) return '';
  const parts = [`Compiler: ${state.compiler_id ?? '—'}`, `Cycle: ${state.cycle ?? '—'}`];
  if (typeof state.dropped_lines === 'number' && state.dropped_lines > 0) {
    parts.push(`Dropped lines: ${state.dropped_lines}`);
  }
  return parts.join(' · ');
}

// --- palette helpers ---

export function paletteItemMatches(item: PaletteItem, needle: string): boolean {
  if (!needle) return true;
  return (
    paletteItemLabel(item).toLocaleLowerCase().includes(needle) ||
    paletteItemDetailPure(item, null).toLocaleLowerCase().includes(needle)
  );
}

// Pure label (no closure).
export function paletteItemLabel(item: PaletteItem): string {
  if (item.kind === 'create') return 'Create file';
  if (item.kind === 'rename') return 'Rename file';
  if (item.kind === 'delete') return 'Delete file';
  if (item.kind === 'save') return 'Save file';
  if (item.kind === 'command') return commandLabel(item.mode);
  if (item.kind === 'preview') return 'Rebuild preview';
  if (item.kind === 'source') return 'Focus source pane';
  if (item.kind === 'focus-enter') return 'Enter focus writing mode';
  if (item.kind === 'focus-exit') return 'Exit focus writing mode';
  if (item.kind === 'parent') return 'Go to parent';
  if (item.kind === 'impact-here') return 'Run impact on this page';
  if (item.kind === 'watch-start') return 'Start watch daemon';
  if (item.kind === 'watch-stop') return 'Stop watch daemon';
  if (item.kind === 'watch-go') return 'Go to watch';
  if (item.kind === 'entity') return `Go to ${item.id}`;
  return 'Open file';
}

// Pure detail that takes resolved context explicitly so components can remain
// prop-drilled without calling fetch. The App orchestrator will supply the
// App-closed values (activePath, parentNode, activeNode, graph) via wrapper.
export function paletteItemDetailPure(
  item: PaletteItem,
  ctx: {
    activePath?: string;
    parentNode?: { id: string; title: string | null } | null;
    activeNode?: { id: string } | null;
    graphPayload?: { graph: GraphDocument | null } | null;
  } | null,
): string {
  if (item.kind === 'create') return 'New project-relative path';
  if (item.kind === 'rename' || item.kind === 'delete' || item.kind === 'save') return ctx?.activePath ?? '';
  if (item.kind === 'command') return 'Boris command';
  if (item.kind === 'preview') return 'Rebuild the published output';
  if (item.kind === 'source') return 'Jump to the editor';
  if (item.kind === 'focus-enter') return 'Full-screen writing surface';
  if (item.kind === 'focus-exit') return 'Back to the workspace';
  if (item.kind === 'parent')
    return ctx?.parentNode ? `${ctx.parentNode.id}${ctx.parentNode.title ? ` · ${ctx.parentNode.title}` : ''}` : 'No parent in the Boris graph';
  if (item.kind === 'impact-here') return ctx?.activeNode ? ctx.activeNode.id : 'No graph page is open';
  if (item.kind === 'watch-start') return 'Managed boris watch daemon';
  if (item.kind === 'watch-stop') return 'Stop the managed watch daemon';
  if (item.kind === 'watch-go') return 'Open the Watch pane';
  if (item.kind === 'entity') {
    const node = ctx?.graphPayload?.graph ? nodeForId(ctx.graphPayload.graph, item.id) : null;
    return node?.title ?? 'Boris graph entity';
  }
  return item.path;
}

// Back-compat wrapper used by App.svelte until it is fully prop-drilled.
// Keeps dir-ty closure signatures stable for slice 1 (zero template change).
// App.svelte's local paletteItemDetail will delegate here.
export function paletteItemDetailWrapper(
  item: PaletteItem,
  activePath: string,
  parentNode: { id: string; title: string | null } | null,
  activeNode: { id: string } | null,
  graphPayload: { graph: GraphDocument | null } | null,
): string {
  return paletteItemDetailPure(item, { activePath, parentNode, activeNode, graphPayload });
}

export function paletteItemKey(item: PaletteItem): string {
  if (item.kind === 'open') return `open:${item.path}`;
  if (item.kind === 'entity') return `entity:${item.id}`;
  if (item.kind === 'command') return `command:${item.mode}`;
  return item.kind;
}

// Palette gating lives in ONE place: `paletteEnabled` in
// `lib/state/palette.svelte.ts`. The former `paletteItemEnabledPure` twin in
// this file was deleted: it had drifted (focus-enter/exit returned true
// unconditionally) and had no callers. `App.svelte` consumes the state
// module's map; new palette kinds must extend `paletteEnabled`.
export function fileTreeAnnouncement(total: number, matched: number, shown: number, query: string): string {
  if (total === 0) return '';
  const needle = query.trim();
  if (needle) {
    if (matched === 0) return `No project files match “${needle}”.`;
    if (matched > shown)
      return `Showing ${shown} of ${matched} project files matching “${needle}”. Filter further to find the rest.`;
    return `${matched} project file${matched === 1 ? ' matches' : 's match'} “${needle}”.`;
  }
  if (matched > visibleFileLimit) return `Showing ${shown} of ${total} project files. Filter to find the rest.`;
  return '';
}

export function defaultCreatePath(inputMode: string): string {
  if (inputMode === 'cooklang') return 'content/new-recipe.cook';
  if (inputMode === 'textile') return 'content/new-page.textile';
  return 'content/new-page.md';
}
