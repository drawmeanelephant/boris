# Boris Editor

The Boris Editor is a local browser-served authoring environment and a clean
consumer of Boris. The Zig host owns loopback transport, safe local file
operations, session state, and fixed Boris CLI invocations. Boris remains the
only parser, graph, validation, completion, rendering, and publication
authority; Oliver remains the markup authority.

## Accessibility posture

The editor's accessibility is a **keyboard-first, semantic-HTML** contract, and
that is what CI certifies: Playwright asserts the accessibility tree, focus
order, dialog trapping, and the absence of pointer-only core flows, while
[`check-key-hints.mjs`](ui/scripts/check-key-hints.mjs) asserts that every
rendered key hint is backed by a handler. The recorded 14-action matrix lives in
[`accessibility-certification.md`](accessibility-certification.md).

Spoken OS voice control (macOS Voice Control / Windows Voice Access) is
**descoped from v1** — sub-issue #677 is closed as not planned. Every workflow
already completes by keyboard and exposes stable accessible names, and no
workflow was ever voice-only, so the descope removes no shipped capability. The
semantic-HTML plus native-`<textarea>` foundation that makes spoken control
reachable is deliberately unchanged, so re-opening it later is additive work
rather than a rewrite.

## M0 scaffold

Build the static Svelte UI and the independent Zig host:

```bash
cd editor/ui
npm ci
npm run check
npm run build
cd ../..
zig build
zig build --build-file editor/build.zig test
zig build --build-file editor/build.zig
./editor/zig-out/bin/boris-editor . \
  --boris ./zig-out/bin/boris \
  --ui-dir editor/ui/dist
```

The host binds an ephemeral port on `127.0.0.1`, prints a launch URL containing
a random session token in its URL fragment, and serves:

- `GET /` and `/assets/*`: compiled editor shell;
- `GET /api/health`: host/project-discovery health;
- `GET /api/version`: the result of the fixed `boris --version` invocation and
  the editor's supported artifact-version matrix.

Every API request requires the random token and a loopback `Host`; any supplied
`Origin` must match the session origin. The state-root path is computed from the
canonical project path under the OS user cache directory. M0 does not create
that directory and has no project-content write endpoint. A path-like `--boris`
value is canonicalized against the editor's current directory at startup (so
`./zig-out/bin/boris` keeps working from inside the project); a bare command
name is resolved through `PATH` instead.

The adapter accepts only the published Boris versions for `completion.json`,
`build-report.json`, `manifest.json`, `graph.json`, Documentation Intelligence,
publication plans, and the frontmatter JSON Schema. Compiler identifiers are
opaque and may carry Boris-owned variant suffixes.

## Launch line contract

Embedders (a native `WKWebView`, a test harness, another desktop shell) spawn
`boris-editor` as a subprocess and discover the session URL from the process
contract below. Both pieces are pinned by `editor/scripts/test-host.sh`.

**Launch line.** After the loopback listener is bound, the host prints exactly
one line to **stderr**:

```text
BORIS_EDITOR_URL=http://127.0.0.1:<port>/#token=<32 hex chars>
```

The `BORIS_EDITOR_URL=` prefix, the loopback URL shape, and the `#token=`
fragment are fixed (an optional `open=` fragment parameter may follow — see
below). `--port 0` (the default) selects an ephemeral port and the
printed port is the bound one. The token is 32 lowercase hex characters and is
random per process. The token lives in the URL **fragment**, not a query
string — fragments are never sent to the server on navigation, and the host
accepts the same token via the `x-boris-editor-token` header for API calls.

**Optional `open=` fragment parameter (UI contract).** An embedder may append
`&open=<project-relative path>` to the printed URL, for example
`BORIS_EDITOR_URL=http://127.0.0.1:<port>/#token=<32 hex>&open=content/foo.md`.
The shell opens that file on launch through its ordinary open path, so dirty
tracking, undo, `activePath`, and save behavior are exactly as if the author
opened it by hand. The value must obey the same author-owned rule as the file
API ([`file_api.validatePath`](src/file_api.zig)): exactly `boris.json` or a
regular file below `content/` or `themes/`, with no leading `/`, no `..`
segments, and no backslashes. An invalid path is ignored with a status message;
a well-formed but missing path surfaces the host's `file_not_found`; either way
the editor still boots to the project file list. **`open=` wins:** a present
fragment, even an ignored unsafe one, is never overridden by a restored path.
Without `open=`, the shell restores `last_open` from `GET /api/files` when that
path is still author-owned and still in the list, otherwise it opens
`content/index.md` when that file is present. Unsafe recorded paths are ignored
the same way as an unsafe fragment. The fragment is consumed only
by the shell — the host keeps printing the token-only launch line and never
reads a file from the URL, so the token/CSP/loopback posture is unchanged.

**Flags.** `boris-editor [DIR] [--boris PATH] [--ui-dir DIR] [--port PORT]`.
`DIR` is the project root (default `.`); `--boris` is the compiler binary used
for fixed invocations (a path-like value is canonicalized against the
editor's cwd, a bare command name is resolved through `PATH`); `--ui-dir` is
the built UI shell (default `editor/ui/dist`); `--port 0` means ephemeral.

**Security posture is not relaxed by the contract.** The host binds
`127.0.0.1` only. Every API request requires the token (fragment or
`x-boris-editor-token`) and a loopback `Host`; any supplied `Origin` must
match the session origin; the CSP frames only the editor's own preview port.

**Shutdown.** `SIGINT` and `SIGTERM` stop accepting, close the listener, and
exit `0` — the same shutdown contract as `boris watch`, so an embedder treats
`terminationReason == .uncaughtSignal` as cancel, not a crash. No new flags;
no drain of in-flight HTTP beyond what the single-request accept loop already
implies.

## Full editor gate

[`editor/scripts/test-editor-gate.sh`](scripts/test-editor-gate.sh) runs the
whole editor acceptance surface against a product `boris` binary in one shot:
editor-host Zig tests, UI static checks and build, the mocked Playwright e2e
suite, and the live integration scripts (contract fixture, host contract
conformance, host safe-editing, diagnostics, validation daemon, watch daemon,
live preview, publication)
against the given binary. The CI `editor-test` lane invokes this same script (deps installed in
the lane with the npm cache and `--with-deps` Chromium), so the local and CI
editor validation cannot drift; the lane renders the gate's trailing NDJSON
line as the job summary and uploads it (with the full log) as the
`editor-gate-summary` artifact.

```bash
./editor/scripts/test-editor-gate.sh ./zig-out/bin/boris
./editor/scripts/test-editor-gate.sh --deps /path/to/released/boris   # fresh checkout
```

`--deps` installs the UI npm dependencies and the Playwright Chromium browser
once (omit it when they are already present). The gate fails loudly if the
binary is missing or does not answer `--version` with a `boris/<x.y.z>` id,
and every outcome ends with exactly one machine-readable NDJSON summary line
on stdout — `{"event":"editor-gate","ok":…,"boris":…,"total_ms":…,
"stages":[{"stage":…,"ok":…,"ms":…},…]}` (a `reason` object replaces
`stages` on guard failures) — so logs and dashboards can `tail -1` it.
The per-surface scripts below remain available individually;
`test-cooklang.sh` (the Cooklang-corpus variant) is not part of the lane.

[`scripts/test-host-contract.sh`](scripts/test-host-contract.sh) is the
executable form of [`docs/contracts/editor-host.md`](/docs/contracts/editor-host.md):
it parses the contract's endpoint table (§4) and error taxonomy (§9) out of the
Markdown, reconciles both against the host's own route table and error set in
both directions, probes every documented endpoint for its exact method set,
rejects a generated set of near-miss and plausible-but-absent `/api/*` paths,
and drives **every** code in the taxonomy to its documented status with a live
request: a 50 000-file fixture for `too_many_files`, a directory where a page is
expected for `io_error`, a non-executable `--boris` for `boris_unavailable`,
`/bin/echo` for `invalid_boris_version`, and stub compilers for
`unsupported_boris_artifact`, `unsafe_artifact_path`, `watch_unsupported`, and
`watch_schema_unsupported`. A route or code added to the host without a contract
row fails it, a documented row the host does not implement fails it, and a
documented code that no request can raise fails it — so there is no `reserved`
row to rot.

## M0 gates

```bash
npm --prefix editor/ui ci
npm --prefix editor/ui run check
npm --prefix editor/ui run build
npm --prefix editor/ui run test:e2e
zig fmt --check editor/build.zig editor/build.zig.zon editor/src
zig build --build-file editor/build.zig test
zig build --build-file editor/build.zig
./editor/scripts/test-contract-fixture.sh \
  ./zig-out/bin/boris ./editor/zig-out/bin/boris-editor-contract-probe
./editor/scripts/test-host.sh \
  ./zig-out/bin/boris ./editor/zig-out/bin/boris-editor editor/ui/dist
./editor/scripts/test-publication.sh \
  ./zig-out/bin/boris ./editor/zig-out/bin/boris-editor editor/ui/dist
```

M0 deliberately does not edit files, display diagnostics, preview a site, or
provide completion UI.

## M2 safe file editing

The safe-editing slice exposes only author-owned project files: `boris.json`
and regular files below `content/` or `themes/`. Generated output, editor state,
absolute paths, traversal, and symlinks are excluded. API reads and mutations
continue to require the loopback session token, valid `Host`, and matching
`Origin` when one is supplied.

The editor now supports explicit open/save, create, no-clobber rename, confirmed
delete, and session-local content undo/redo. Save is never autosave: the host
compares the open-time fingerprint (mtime, size, and content hash), writes a
temporary file in the destination directory, flushes and fsyncs it, and then
atomically renames it. A changed, deleted, or read-only disk file is reported
without replacing it. The conflict dialog keeps both the unsaved editor buffer
and current disk version visible and requires an explicit choice. The Create
and Rename dialogs disable their submit action while the path field is empty,
so a cleared field and Enter state the condition (native form invalidity)
instead of failing silently.

**New page** creates a Markdown file with a title, optional parent ID and
matching heading. It suggests a path in the open content folder and stops
changing the suggestion once you edit it. Parents come from the latest
successful Preview's page IDs or the Boris graph. **Load parents from Boris**
runs Build diagnostics when neither is available. Creation uses the same
no-clobber endpoint as **Create file**. Enter places the caret below the
heading. A collision keeps the form open with your choices intact.

Dirty buffers are periodically snapshotted to the disposable OS user-cache
state root. A later editor process labels them as recovered and requires an
explicit Restore or Discard action; recovery data never becomes repository
truth unless the author explicitly saves it.

The authenticated file API is intentionally small:

- `GET /api/files` and `POST /api/files/open` enumerate and open safe files
  (`last_open` on the list is the disposable last author-owned path);
- `POST /api/files/probe` compares the open-file fingerprint to disk without
  writing; transient filesystem errors stay in-session;
- `POST /api/files/save`, `/create`, `/rename`, and `/delete` perform explicit
  project mutations with conflict/no-clobber checks;
- `GET /api/recovery` and `POST /api/recovery/snapshot` or `/clear` manage
  disposable dirty-buffer recovery.

The M2 gate remains the M0 gate list above. Its host integration now exercises
the real filesystem failure paths and a host restart, while Playwright covers
the semantic tree, keyboard shortcuts, visible accessible names, native
dialogs, conflict comparison, and recovered-state labeling.

M2 deliberately does not invoke Boris, parse frontmatter or Markdown, provide
completion, autosave, Git integration, diagnostics, or preview.

## CLI to editor capability matrix

The editor is a closed allowlist of Boris invocations, not a second compiler
or a deploy console. This table is the map for allowlist growth. Wire argv
lives in [`docs/contracts/editor-host.md`](../docs/contracts/editor-host.md)
§6; this table records whether a CLI surface has an editor entrypoint.

| CLI / surface | Editor entrypoint | Status | Notes |
|---|---|---|---|
| `validate` | Problems → Validate project | done | Uses `--profile boris.json` when present, otherwise the validation daemon when available. |
| `build --out .boris` | Problems → Build diagnostics | done | Creates `graph.json` / completion for the Graph pane. |
| `build` | Problems → Build HTML; Preview → Rebuild preview | done | Both use `boris.json` when present. Preview is incremental and serves only `dist/`. |
| `check` | Problems → Check graph | done | |
| `impact` | Problems / Graph → Run impact | done | |
| `plan --profile` | Publication → Run publication plan | done | Declaration only; not a deploy. |
| `recipe-scale` | Recipe pane → Scale recipe | done | Compiler-owned view; the editor does not multiply amounts. |
| `graph` (Mermaid / DOT) | Graph → Export graph | done | Default Mermaid, optional Graphviz DOT. Boris remains the renderer. |
| Graph map of frozen `graph.json` | Graph pane map | related | Visual aid of the last IR graph; not the `boris graph` CLI. |
| `proof verify` | Problems / Publication → Verify proof | done | Read-only; default policy; no credentials. |
| `watch` / Watch daemon | Watch pane | partial | Host-managed start/stop/event stream for the fixed `boris watch --watch-json` argv. Not the full watch flag matrix. |
| IR / RAG / context / llms / rss / sitemap exports | — | missing | Stay on the CLI until a later allowlisted wrapper. |
| `standard-site *` / `nostr *` publish or login | — | non-goal | No secrets and no deploy in the editor. |
| `init` | — | non-goal | Project bootstrap stays a CLI / `boris init` concern. |
| Full `build` flag matrix | — | non-goal | Each mode has one host-fixed argv. |
| `serve` | Preview origin | non-goal | Loopback preview of committed `dist/` is the fallback while compiler-owned `boris serve` is in flight. |

Statuses are `done`, `partial`, `missing`, or `non-goal`. Non-goals stay
non-goals until a contract change says otherwise.

## M3 Boris commands and problems

The host exposes one authenticated `POST /api/commands/run` endpoint backed by
a fixed command allowlist: validate, IR build, HTML build, check, impact,
plan, recipe-scale, graph export, and proof verify.
The UI cannot supply argv or a working directory. Commands run against saved
repository files, so all controls are disabled while the active buffer is
dirty.

IR build diagnostics come only from Boris's `.boris/build-report.json`.
Check and impact consume Boris Documentation Intelligence reports under
`.boris/`. Validate consumes the machine-readable `html-build-report-0.2.0`
(`.boris/html-build-report.json`), so problems carry exact positions and never
fall back to stderr; HTML build uses the same report with a bounded stderr
adapter as a compatibility fallback. Exit 1 (content), 2 (usage/configuration),
and 3 (I/O/system) remain distinct.

Problems are grouped by content-relative source, severity, and Boris code.
Named buttons navigate to Boris-reported UTF-8 byte positions and copy a
bounded, metadata-only diagnostic packet. Packets contain no source excerpt or
absolute project root. Analysis findings and impact endpoints are displayed as
Boris-owned facts; the editor does not infer either.

The M3 gate adds:

```bash
./editor/scripts/test-diagnostics.sh \
  ./zig-out/bin/boris ./editor/zig-out/bin/boris-editor editor/ui/dist
```

The seeded black-box test compares the host response with Boris's generated
build report, exercises the stderr fallback, and preserves real CLI exits 1,
2, and 3. Playwright covers keyboard invocation, visible accessible names,
accessibility grouping, exact UTF-8 navigation, fallback labeling, and packet
copying.

M3 deliberately does not add layout diagnostics, LSP, autofix, arbitrary
commands, source parsing, autosave, or preview serving.

## Validation daemon (#652)

Projects with `boris.json` use one-shot `validate --profile boris.json`
and `build --profile boris.json`. Both write the HTML report to
`.boris/html-build-report.json`. Boris selects the theme and input format
from the profile and does not accept `--watch` with profile validation.

Without a profile, when the installed compiler accepts `validate --watch` (probed once via
`boris validate --help`), the host runs **one zero-write validation daemon per
project** instead of spawning a fresh `boris validate` subprocess per request:

```text
boris validate --input content --report .boris/html-build-report.json --watch [--cooklang]
```

The daemon re-runs the preflight on its own debounced cycle after every change
and rewrites the report file each cycle (replacement, never append), staying
alive across recoverable content failures. The host watches that file
(mtime + size) and adapts the newest report through the same structured-
diagnostic path as the one-shot runner, so the report file is the single
authority and `/api/commands/run` validate responses stay byte-compatible:
per-cycle outcomes map to the same convention as the one-shot exit codes
(0 success, 1 content failure), and `report_version` is
`html-build-report-0.2.0`.

- **Lazy start.** The daemon spawns on the first eligible validate demand.
  `GET /api/version` advertises
  `supported.validate_watch` so the shell knows the daemon is available.
- **Lifecycle.** Unexpected daemon death (recoverable content failures keep it
  alive) is reaped non-blockingly and recovered with bounded exponential
  backoff (1s → 30s, reset on a completed cycle). On host shutdown the daemon
  is SIGTERM'd and reaped, leaving no orphan compiler process. Process
  management is POSIX-only; on Windows the probe reports unsupported and the
  one-shot validate path is used unchanged.
- **Shell state channel.** `GET /api/validate-state` returns
  `{supported, state, cycle, failure_class, problems_count, report_age_ms}`;
  `cycle` is the newest completed daemon cycle and `report_age_ms` is the
  bounded age of that cycle's report, or `null` before the first report. The
  shell polls it cheaply and re-runs validate only when the cycle counter
  moves, so the problems surface reflects the newest report within the
  daemon's debounce. The validation status line keeps the state label beside
  `Cycle N · Report age: …`, making a quiet or delayed daemon visible without
  inventing a compiler result.
  The Problems section also names the last reported state verbatim —
  `Validation is idle.`, `Validation is running the first cycle…`,
  `Validation passed (cycle N).`, `Validation failed — N problem(s) (cycle N).`,
  or `Validation daemon is restarting with backoff.` — and, when the open
  buffer is dirty, notes that the shown problems reflect saved files. The
  pane body also names its own empty states (#658), derived only from state
  the host already sends: before any completed cycle it says *"No validation
  report yet."* (daemon: `validate-state` `idle`/`running`; one-shot: no
  command has run), and after a clean cycle it says *"No problems in the
  newest report (cycle N)."* — so an empty pane never silently means both
  "not checked" and "passed".
- **Per-problem staleness (#660, #662).** While the open buffer is dirty, a
  problem whose own source region changed since the last report is marked
  *"Possibly stale — the open buffer changed this region since the report."*
  in the pane card and the Source pane inline list — but only when the caret
  sits inside that region, so editing elsewhere leaves accurate problems
  unflagged and rewriting a failing line flags the report's complaint about
  it as not-yet-trusted. The check compares the buffer against `baseline`
  (the last loaded/saved content, i.e. the report-time snapshot); moving the
  caret off the region or saving clears the mark. #662 adds **line-number
  drift**: when the buffer's line count changed and the first divergence
  from `baseline` sits strictly above the problem's line, the reported line
  number may address moved text even when the text at that line happens to
  match (e.g. adjacent identical lines) — so deleting a line above a problem
  also flags it. That is a documented approximation that errs toward honesty
  (the mark clears on save); identical-line insertion above stays ambiguous
  from text alone.
- **Validation tracks the newest save (#656).** The four file-mutating
  endpoints (save / create / rename / delete) retire the cached report.
  **Validate project** waits up to 3 s for a new daemon report. If the wait
  expires, validation is unavailable until a new report arrives. The old
  result stays retired. The shell refreshes active validation 300 ms
  after the last change. One-shot
  projects refresh only when validation is the active result or request.
  A late response cannot restore an obsolete report.
- **Fallback.** With a pre-daemon compiler (or a refused `--watch`), behavior
  is byte-identical to the one-shot path: the daemon never spawns, and every
  validate request runs `boris validate` once with the bounded 120 s timeout.

The daemon gate adds:

```bash
./editor/scripts/test-validation-daemon.sh \
  ./zig-out/bin/boris ./editor/zig-out/bin/boris-editor editor/ui/dist
```

The seeded black-box test pins one daemon across repeated validates, a
save → report rewrite → failure → fix → recovery cycle without a host restart,
bounded-backoff recovery after `kill -9`, and SIGTERM reaping on editor exit
(no orphan). Playwright covers the shell's cycle-driven refresh of the
problems surface.

## M4 schema and completion-aware authoring

The source pane exposes an ARIA combobox whose categories are explicit, so it
does not need to parse frontmatter or Markdown. Frontmatter keys, enums, and
bounds come from the canonical `boris-frontmatter-1.schema.json`, embedded
verbatim in the host at build time and checked through the contract adapter.
Entity ids, wiki-link targets, parents, relation kinds/targets, and layout slots
come from a successful Boris `.boris/completion.json` only.

Schema suggestions remain available before an IR artifact exists. Graph-backed
categories then explain that Build diagnostics is required. After a successful
IR build, the UI reloads `completion.json` without restarting. The native source
textarea remains the editing surface; completion insertion is explicit and
undoable, with no typing-time rewrite.

The diagnostics integration gate deep-compares the authoring endpoint with the
canonical schema and a real compiler-generated completion index. Playwright
covers listbox/combobox semantics, arrow/Enter insertion, visible accessible
names, schema-only startup, and refresh after a successful graph build.

M4 deliberately does not add a frontmatter grammar, Markdown parser, LSP,
heading-fragment completion, typing-time autocomplete, or editor-owned graph.

## M5 live preview fallback

The compiler's own local preview **is now shipped**, as `boris watch --serve
[--port N]` ([CLI contract](/docs/contracts/cli.md), [watch-mode
contract](/docs/contracts/watch-mode.md)): it reuses the watch coordinator's
debounced rebuild cycle, serves the built tree on loopback, and pushes an SSE
`reload` event after every successful rebuild.

The editor serves committed `dist/` bytes on a second loopback origin.
With `boris.json`, it checks `boris plan --profile boris.json` for a `dist`
target before running `boris build --profile boris.json --incremental`.
If no target writes to `dist/`, preview keeps any old page marked stale.
**Build HTML** can still build the profile's other outputs. Without a profile,
preview runs `boris build --input content --incremental --html-dir dist`,
adding `--cooklang` for a Cooklang project.

This section was originally justified by a compiler serve mode not existing
yet, and that rationale has expired — the two paths now overlap on
serve-and-reload. They differ on posture: the editor's origin requires the
session token, validates `Host` and any supplied `Origin`, rejects traversal
and symlinks, and scopes generated subresources with an HttpOnly cookie, while
`watch --serve` is an untokened static server on its own port. Reconciling them
— delegate to `watch --serve`, or record why the preview origin's posture is
worth keeping a second server — is **open work**. `AGENTS.md` treats the
compiler's live server as *the* dev server and says not to invent a second one,
so delegation is the default answer until the posture argument is written down.

Saving, creating, renaming, or deleting a file marks a successful preview
stale and requests a build. Authors can also use **Rebuild preview**.
**Preview this page** in Source opens the compiler's route for the saved
file. The host takes the source and output paths from the incremental
manifest, not the filename or a previous graph. If no route is available,
the pane explains why it opens the homepage. **Browse site** returns to
the homepage. Preview follows a renamed page and returns to site browsing
when that page is deleted. The width controls follow the frame. At a fixed width,
**Focus preview** returns keyboard focus to the scrollable region.
The host never watches or renders source,
and its preview origin terminates with the editor process.

The UI reports idle, running, success, failed, and stale distinctly. If an
existing `dist/index.html` is present at startup, it remains `stale` and the
banner says that the output is from an earlier build; use **Rebuild preview**
to refresh it. The host names which `stale` it means in `stale_reason`: that
`earlier_build` at startup or after a file change reads as a warning, and a `failed_rebuild` (a rebuild
that failed, timed out, or could not run, and kept the last valid tree) reads
as a failure, because it is one. Against an older host without the field, the
shell falls back to the exit code: none reads as a warning, non-zero as a
failure. Boris's staged output commit preserves the last valid `dist/` tree
after a failed rebuild; the iframe generation advances only on success.
While #421 remains open, failures show bounded Boris stderr and identify that
fallback. Embedded preview content is sandboxed; a named link opens the exact
site origin in a new tab for full behavior.

The M5 gate adds:

```bash
./editor/scripts/test-preview.sh \
  ./zig-out/bin/boris ./editor/zig-out/bin/boris-editor editor/ui/dist
```

It verifies save/rebuild behavior, byte identity with a plain Boris build,
last-good preservation, loopback/header/token/traversal defenses, real-browser
frame rendering through the host CSP, and server shutdown with the editor.
Playwright covers keyboard names and accessible names, reload generation, and
honest stale/failure states.

M5 deliberately does not add HMR, CSS injection, a watcher, a daemon, a second
renderer, typing-triggered builds, or editor-side HTML transformation. Replace
this fallback with compiler-owned `boris serve` when #392 lands.

## M6 graph-aware navigation

The Graph pane is a read-only inspector of Boris `.boris/graph.json`, with
relation rows taken from `.boris/completion.json`. The host exposes
`GET /api/graph` and forwards the validated artifact; it does not invent
nodes, edges, or backlinks. Wiki-link tokens in the open buffer are scanned
as `[[id]]` text and resolved against graph entities — the editor does not
parse Markdown.

The graph is a project-level artifact, so the pane is too: in Review density
it is a top-level pane in the workspace rail (after Watch, before
Publication), not a sub-pane of Source (#1067), and it is mounted whether or
not a file is open (#970).

From the current page the inspector can go to the parent, children, siblings,
outgoing reference/include edges, reverse-index backlinks, and completion
relations. The command palette jumps to an entity by id or title and can run
`boris impact` on the open page. All of those actions are named buttons.

The pane also renders a deterministic SVG map of the frozen graph above the
lists: pages layer by hierarchy, `parent` edges are solid, references dashed,
and node borders scale with topology (direct children plus incoming
references). The SVG is `aria-hidden` — it is a pointer convenience, and the
lists remain the keyboard path. The map viewport is a focusable scroll
container (wheel, touch, arrow keys), and its zoom controls fit the graph to
the pane width, zoom in and out, or restore actual size. **Export graph**
runs the fixed `boris graph` invocation (Mermaid by default, DOT as the
second option) and offers copy or download of that document.

The diagnostics integration gate deep-compares `/api/graph` with the real
compiler-generated `graph.json`. Playwright covers parent/backlink/wiki-link
navigation, title jump, impact-on-this-page, and refresh after a successful
graph build.

M6 deliberately does not add an editable graph database, a second graph
model, heading-fragment navigation, or theme/layout diagnostics.

## M7 Cooklang / restaurant authoring

A content tree of only `.cook` pages is a Cooklang project. Health reports
`input_mode: cooklang`. Commands that compile without a profile add
`--cooklang`. Profile-driven commands use the declared input format instead.
`plan` and `proof verify` do not add this flag. Mixed trees stay mixed and
fail the way Boris fails; the editor does not guess a dialect.

The Recipe pane is a read-only view of the compiler `recipe` facet on
`graph.json` (IR 0.4.0): ingredients, cookware, timers, string quantities, and
`recipeRef` navigation. `.cook` remains the source of truth. **Scale recipe**
spawns `boris recipe-scale`; the editor does not classify or multiply amounts
([Boris issue 554](https://github.com/drawmeanelephant/boris/issues/554) S3).
Graph diagnostics on `.cook` pages that are not `ECOOKLANG` keep the existing
best-effort confidence and are labeled as approximate (adapted Markdown locus).

The M7 gate adds:

```bash
./editor/scripts/test-cooklang.sh \
  ./zig-out/bin/boris ./editor/zig-out/bin/boris-editor editor/ui/dist
```

M7 / S3 deliberately does not add editor-local scaling, structured write-back,
pantry, `.menu`, shopping lists, or nutrition/allergen claims.

## M8 theme authoring

Opening a `themes/**/*.html` layout shows a Theme pane: closed slots from
`completion.json`, which of those tokens appear in the buffer, theme assets,
and `ILAYOUTSELECTED` findings from the HTML `--report` after Validate or
Build HTML, including fallback winners on targets that have layout rules.

Validate and HTML build now pass `--report .boris/html-build-report.json` so
`ELAYOUT*` and `ILAYOUTSELECTED` are structured problems, not stderr-only.
Preview widths 375 / 768 / 1440 resize the iframe only. The accessibility
list is a review aid and says so.

M8 deliberately does not invent layout-selection evidence, change the layout
model, or claim an accessibility certification beyond the review aid (see the
[accessibility posture](#accessibility-posture)).

## Watch admin backend

The Watch pane controls one managed `boris watch` daemon per project.
At startup the host selects the first command if the project has a root
`boris.json`, otherwise the second. Restart Watch to pick up profile edits.
If Boris rejects the profile, the pane shows the error instead of falling
back to default settings.

```text
boris watch --profile boris.json --watch-json
boris watch --input content --html-dir dist --watch-json [--cooklang]
```

Under `--watch-json` the compiler streams
[the contracted NDJSON build-event stream](/docs/contracts/watch-mode.md)
(`hello` → `build-started` → `build-succeeded` / `build-failed` →
`watcher-started`, then per-rebuild events) exclusively on stderr. The host
redirects that stream to a spool file under the editor state root and parses
appended lines on demand from request handlers — the same file-watch
philosophy as the validation daemon's report file. Nothing in the
single-request accept loop blocks on daemon output: `start` returns right
after the spawn and events surface through polling. There is no thread.

The authenticated endpoints (same session token, loopback `Host`, and
`Origin` discipline as every other endpoint):

- `POST /api/watch/start` — idempotent start; wraps the state object with
  `"status": "started" | "already-running" | "backing-off"`. On a compiler
  without `--watch-json` it refuses with `409 {"error":"watch_unsupported"}`;
  after a refused schema handshake, with `watch_schema_unsupported`.
- `POST /api/watch/stop` — graceful SIGTERM + reap (no orphan), mirroring the
  validation daemon's shutdown contract; `"stopped"` or `"not-running"`.
- `GET /api/watch/state` — `{supported, state, seq, cycle, events_count,
  oldest_seq, dropped_lines, last_event, compiler_id, hello_schema,
  last_error}`. `state` is named exactly like `/api/validate-state` and is
  never fabricated into a mid-cycle state: `idle` (no managed daemon),
  `running` (process alive or a build in flight per the daemon's own event),
  `success` / `failed` (the last completed build's outcome), `stale` (the
  daemon died unexpectedly; supervision restarts it with bounded backoff,
  1s → 30s, reset on a completed build).
- `GET /api/watch/events?after=<seq>` — the newest buffered events with
  `seq > after`, each `{seq, event}` where `event` is the compiler's exact
  NDJSON object. `seq` values are assigned by the host, strictly increasing
  across daemon restarts for the host session; a cursor client never sees an
  event twice and detects eviction through `gap: true` plus `oldest_seq`
  (the ring keeps ~100 events / ~4 MiB, evicting the oldest first). Malformed
  cursors are `400 invalid_query`; unparseable spool lines are counted in
  `dropped_lines` and never consume a `seq`. That counter is scoped to the
  host session — it restarts at 0 with each editor process — so a client that
  persists an `after` cursor across a host restart must resync from
  `/api/watch/state`'s `seq` / `oldest_seq` instead of assuming one
  monotonic stream across restarts.

While Watch owns the output (including its restart window), Preview rebuild
and Build HTML return `409 {"error":"watch_daemon_active"}`.
`/api/preview/state` carries a `watch_active` flag. While it is set, the
editor disables manual Preview rebuilds and checks Preview state on save
instead of starting a competing build. Stop Watch and rebuild
Preview to confirm the served `dist/` matches the profile.

Validation-daemon coexistence: both daemons may run. The watch daemon (HTML
mode) never writes `.boris/html-build-report.json` — `--report` is a usage
error with the `watch` command — so the zero-write validation daemon remains
the only thing keeping the Problems surface's report fresh, and the two are
write-disjoint (the report file lives under `.boris/`, which the watch loop
ignores). Neither replaces the other.

`GET /api/version` advertises `supported.watch_json` alongside
`supported.validate_watch`, probed once via `boris watch --help`. On Windows
the probe reports unsupported and the daemon never spawns; every one-shot
path (including preview rebuild) is unchanged.

The watch daemon gate adds:

```bash
./editor/scripts/test-watch-daemon.sh \
  ./zig-out/bin/boris ./editor/zig-out/bin/boris-editor editor/ui/dist
```

The seeded black-box test pins one daemon across idempotent starts, the
contracted event shapes with strictly increasing `seq`, the rebuild refusal
and its re-enable after stop, validation-daemon coexistence, failure → fix →
recovery without a restart, bounded-backoff recovery after `kill -9`, and
SIGTERM reaping on both the explicit stop and editor shutdown (no orphan).

**Watch pane.** The endpoints above are surfaced: the Watch pane shows the
daemon's own state label (`idle`, `running`, `success`, `failed`, `stale`, or
an unsupported compiler named as unsupported rather than as an error), the
compiler/cycle meta line — which also reports `dropped_lines` once it is
non-zero — the last daemon error, and **Start** / **Stop** as named buttons
that are enabled only when the action would mean something. Under them sits a
bounded, newest-first event feed (a 50-event window) driven by
`GET /api/watch/events`: each row shows its host-assigned `seq` and the
compiler's own event, and a ring eviction renders as an explicit boundary row
rather than a silently contiguous stream.

The pane is presentation over the host's spool. It never invents an event, a
cycle, or a phase, and it never claims a build happened because a poll
timed out.

Deliberate non-goals: the host's own preview origin rather than delegating to
the compiler's `watch --serve` (see M5 for that open reconciliation), and no
event filtering, search, or replay controls — the feed is the tail, not a log
viewer.

## Focus writing mode

The editor's full-page writing experience. The **Focus** button in the Source
pane header (or `Enter focus writing mode` in the Ctrl+K command palette)
expands the open buffer into a full-screen, word-processor style overlay;
**Esc** (or `Exit focus`) returns to the workspace, restoring focus to the
button that opened it. An open Typography or Writing aids panel takes the
first **Esc** instead (see **Chrome panels** below).

- **One buffer, one truth.** The overlay binds the same buffer state as the
  Source pane: edits made in focus mode are the workspace's edits, undo/redo
  and recovery snapshots are the shell's existing machinery, and saving
  goes through the same fingerprinted save path (external-change conflicts
  still route through the same dialogs).
- **Layouts.** Write (writing surface only), Split (writing and reading side
  by side), and Preview (reading only). The choice persists in
  `localStorage` and is restored on the next session.
- **Typography.** A disclosure in the overlay header controls the writing
  surface's text size (S/M/L/XL), reading measure (Narrow/Medium/Wide —
  Wide removes the cap and keeps prose honest with a per-paragraph guard),
  and typeface (Serif/Sans). Choices persist per browser, are validated
  field-by-field on load (a stale or corrupted entry falls back to the
  default for that field), and apply identically to the writing and
  reading surfaces.
- **Writing aids.** Two opt-in aids under a second disclosure, both
  persisted and validated on load. **Typewriter scrolling** keeps the
  line being typed vertically centered (clamped honestly at the document
  start and end, where centering is impossible). **Paragraph dimming**
  veils the surface and keeps a bright window over the paragraph holding
  the caret, driven by a hidden mirror element that measures paragraph
  bands with identical wrapping metrics to the writing surface. The veil
  is a masked overlay on the writing surface only — it never intercepts
  clicks, and it lifts entirely when the caret's paragraph fills the
  view. Both aids pause by construction in Preview layout (no writing
  surface to assist) and honor the reduced-motion posture.
- **Chrome panels.** Typography and Writing aids stay native `<details>`
  disclosures, but an open panel hangs under its summary as an overlay
  (`--layer-focus-popover`) instead of expanding inside the header, so opening
  one never reflows the chrome or resizes the writing surface (#1066). The two
  act as one light-dismiss menu: opening one closes the other, a press outside
  the open panel closes it, focus leaving it (Tab past the last control or
  Shift+Tab before the summary) closes it without pulling focus back, and
  **Esc** closes it and returns focus to its
  summary — only an **Esc** with no panel open exits focus mode. A panel near
  the right edge slides left just far enough to stay inside the chrome.
- **The reading aid is a reading aid.** Split/Preview render a bounded,
  dependency-free subset of the authoring grammar — ATX headings,
  paragraphs, emphasis, inline code, fenced code blocks, block quotes,
  flat lists, thematic breaks (including the spaced `* * *` and `- - -`
  forms), wiki links, and the Aside tokens — so the page takes shape
  while typing. A leading frontmatter block renders once as a muted,
  collapsed band instead of leaking YAML into the prose. It never claims
  to be the compiled page:
  wiki links render as non-navigable spans (the aid has no route graph),
  and the honest compiled preview stays in the workspace Preview pane (the
  overlay's Rebuild preview button runs the same rebuild and reports the
  build phase in its status bar).
- **Safety.** All rendered text is escaped and only `http(s)` link targets
  become real anchors — both halves pinned by e2e assertions. The aid
  renders into the top document, not a sandboxed iframe: the invariant
  that makes that sound is total escaping plus the anchor policy, so any
  future change that relaxes either half must move the reading surface
  into a sandboxed frame first.
- **Empty state.** With no file open the overlay says so honestly instead
  of showing an editor bound to nothing.

The overlay is presentation-only: no new endpoints, no parallel pipeline,
and no second buffer.

## Reading hierarchy and pane headers

The editor's chrome is one type scale, defined in
[`ui/src/lib/tokens.css`](ui/src/lib/tokens.css) and consumed by
[`ui/src/styles.css`](ui/src/styles.css). Reading order has to be carried by
size, not only by weight and color, or every label competes with the prose it
labels.

- **Scale.** The order is written down once, in `--scale-type` in
  [`ui/src/lib/tokens.css`](ui/src/lib/tokens.css), and nothing else keeps a
  copy of it. Two meta steps sit below body copy (`--text-2xs` for kbd chips and
  micro labels, `--text-xs` for eyebrows and status meta), then `--text-sm` for
  ledes and field labels and `--text-md` for the 16px body itself, and one step
  per heading level above it: `--text-lg` for sub-pane titles (h3), `--text-xl`
  for pane titles (h2), `--text-2xl-compact` for the app title (h1) in Author's
  calmer band, and `--text-2xl` for that title in Review. The ratio is ~1.2
  pairwise, which is what makes a pane title read as a heading beside body copy.
  `--text-code` is the monospace working size for the source surface, and it is
  listed as off-chain because it is an orthographic axis: it may interleave with
  the steps but never coincide with one. Every step stays ordered at every
  viewport, so a mode may choose a different step but two levels never collapse
  onto one size.
- **No off-scale sizes.** Component rules must consume a token rather than a
  raw `rem`. An off-scale size is exactly how the surface drifted into
  everything-is-16px, and it is how a sub-pane heading ended up rendering
  *larger* than the pane title above it (unstyled `h3` inherits the user
  agent's `1.17em`). Extend the chain in `tokens.css` instead.
- **Enforced, not checked by eye.** A new `--text-*` token must be classified
  in the type scale, and this section must name `--scale-type` —
  [`ui/scripts/check-scales.mjs`](ui/scripts/check-scales.mjs) fails
  `npm run check` otherwise, with no browser needed.
  `ui/tests/scales.spec.ts` then resolves the chain out of the *applied*
  stylesheet at four widths, asserting strict ascent with no collisions, and
  `ui/tests/reading-hierarchy.spec.ts` measures the rendered heading levels in
  *both* density modes. The prose, the stylesheet, and the browser are all held
  to the one list.
- **Reading rhythm.** `:root` sets `--leading-normal` (1.55) so prose gets a
  real line-height by default; headings take `--leading-tight` and controls
  opt in explicitly. `--measure-prose` caps a lede's line length.
- **Heading roles.** `h1`–`h3` are app/pane/sub-pane titles. The group-label
  role (`.group-label`) is deliberately not a fourth size: it names a set
  inside a pane or sub-pane (`Children`, `Backlinks`, `Ingredients`,
  `Targets`), so it renders as a small-caps label instead of competing with
  the body copy it introduces. Its element follows the outline — `h3`
  directly under a pane title (Graph, Publication), `h4` under a sub-pane
  title (Recipe, Theme) — so no heading level is ever skipped. Authored
  Markdown rendered by Focus mode's reading surface resets that treatment —
  it is document content, not UI.
- **One pane header row (`.pane-heading`).** Every pane and sub-pane header is
  the same flex row: a title, an optional one-line lede, and an optional action
  cluster. The text block declares a flex basis and the row wraps, so a wide
  action cluster (or the Problems result chip) drops to its own line instead of
  squeezing the lede into a word-or-two column. The action cluster is allowed
  to shrink so its own `flex-wrap` wraps the buttons; a non-shrinking cluster
  overflows its section box and paints over the neighbouring pane.
- **Focus writing mode.** The reading surface previews the author's document,
  so its heading steps are relative (`em`) to the chosen text size: at XL the
  document's own hierarchy scales with its body text rather than the body
  outgrowing every heading.

Presentation only: no endpoint, no Boris surface, and no pipeline change.

## Spacing, radius, and stacking

Three more ordered scales sit beside the type chain, declared the same way and
in the same block of [`ui/src/lib/tokens.css`](ui/src/lib/tokens.css): the order
lives in one `--scale-*` list, and nothing else keeps a copy.

- **Spacing (`--scale-space`).** Eight steps on a 0.25rem base, `--space-1`
  through `--space-8` (0.25rem to 3rem). Padding and gaps come from these, and
  every step is a whole multiple of the base — that is what keeps a surface on
  one rhythm instead of drifting into one-off values. The base is declared too,
  as `--scale-space-base`, so the checks read it rather than trusting this
  sentence.
- **Radius (`--scale-radius`).** `--radius-sm`, `--radius-md`, `--radius-lg`,
  and `--radius-pill`: three corner steps plus the pill, ascending.
- **Stacking (`--scale-layer`).** One ladder for the whole editor,
  `--layer-focus-mirror` < `--layer-focus-editor` < `--layer-focus-zen` <
  `--layer-focus-popover` < `--layer-nav` < `--layer-skip-link` <
  `--layer-overlay`. The first three order elements inside the focus editor's
  own stacking context — the measuring mirror, the text above it, the dimming
  veil over both; `--layer-focus-popover` lifts the Focus chrome's Typography
  and Writing aids panels over all three, so an open panel overlays the writing
  surface instead of reflowing the chrome (#1066); the last three are global
  chrome: the sticky section nav, the skip link, and the full-viewport focus
  overlay. `z-index` in `styles.css` must name a layer, because a bare number
  is how two layers silently swap places.

Elevation tiers (`--shadow-1`, `--shadow-2`, `--shadow-3`) are deliberately not
a declared scale: a shadow list has no scalar order for a list to protect.

[`ui/scripts/check-scales.mjs`](ui/scripts/check-scales.mjs) enforces all of this
from `npm run check` — every declared token of each family is classified, every
listed name exists, each list ascends (numerically where a value is resolvable
without a viewport, and reported as deferred where it is a `clamp`), spacing
steps are whole multiples of the base, the layer ladder holds bare numbers, and
this section names each scale's list. It also holds `styles.css` to the scales
(#1044): `font`/`font-size` take a `--text-*` step, `padding`/`margin`/`gap` a
`--space-*` step, and `border-radius` a `--radius-*` step, so an absolute
length (`px`, `rem`) in any of them fails, as does a step borrowed by another
family's property. Relative units pass because they are proportions, not
steps: `em` is how the Focus reading surface scales the author's document
typography with the chosen text size, and viewport units place the command
palette. Named component geometry (the tree's caret gutter, the measured nav
height, the Focus text-size choice) stays a local custom property, never a
spacing step. Then
[`ui/tests/scales.spec.ts`](ui/tests/scales.spec.ts) re-reads the same lists out
of the *applied* stylesheet: that is the half which catches what no file parse
can, namely a value overridden in a later block, a media query, or the dark
theme.

## Component vocabulary and state honesty

The design pass (#1044) gave the shell one small vocabulary, styled once in the
vocabulary block of [`ui/src/styles.css`](ui/src/styles.css); panes add layout,
not a parallel look.

- **Buttons.** One base (secondary) and three intents: `primary` (at most one
  per cluster), `danger`, and `ghost` for the rarer actions in a cluster.
  `compact` sizes a button for dense rows (graph zoom, recipe table, Project
  file actions), `row-button` makes a navigating list row (graph links, theme
  assets, problems in this file), and `chrome-button` is the pill for controls
  on the dark header bands (theme, connection, Focus actions). A link that
  acts as a button (`button-link`) shares the base. A field and the action it
  feeds share a `field-row`; in a card too narrow for both, the action wraps
  below the field instead of overflowing.
- **Badge** — a short status label (a command's exit class, the preview phase,
  the buffer state). **Status text** — a sentence-length state with a tone dot
  (validation and watch daemon states); sentences wrap, so they never sit in a
  pill.
- **Notice** — a callout for a reachable state: neutral information, `ok`,
  `warn` (act on it), or `danger` (a failure). **Empty state** — nothing to show
  yet, said plainly behind a dashed edge; its loading variant adds a busy ring.
- **Cards** — `pane` for a top-level section (Project, Source, and the Review
  rail's Problems, Preview, Watch, Graph, and Publication), `subpane` for a
  card nested in one (Recipe, Theme, authoring hints, problems in this file,
  analysis results). **Toolbar** — every row of actions. **Row list** — a list
  whose rows navigate or name one fact each. **Disclosure** — an in-pane
  `<details>` whose summary reads as a link.

Tones only restate what the host sent; they never add a verdict. A problem
group's tone is its Boris severity (error → danger, warning → warn, info →
neutral), so a warning is not painted as an error. Status colors come only from
`--color-ok`, `--color-warn`, and `--color-danger`, and the state is always in
the text as well.

Every pane renders a designed state for each one it can reach through the
existing API, and makes no claim from a payload it does not have. Before the
first host answer the panes say they are loading (Project, Source, Problems,
Graph, Publication); when the host never connects (a failed connect or a
missing token) they say they are unavailable instead of loading forever, the
header chip turns loud, and Publication stops claiming "no profile" or "no
Proof Pack". An artifact the host reports as `build_required` is a neutral
notice, `unsupported` (stale) a warning, and a failed request a danger notice —
including a refresh after a successful build that the host could not adapt,
where the previous payload stays on screen under that error.
A host refusal of a command colors the command status line; a Boris exit code
stays in the result badge.

[`ui/tests/design-vocabulary.spec.ts`](ui/tests/design-vocabulary.spec.ts) pins
the honest pre-connection and unavailable states, the severity and preview
tones, and primary-button legibility (label and key-hint chip) in both themes.

## Density modes and the writing surface

The shell has two density modes (#990), persisted per browser under
`boris-editor-density` and validated on load like the other editor
preferences. The mode is disposable UI state, never project truth:

- **Author** (the cold-open default): Source + Project. The review panes
  (Problems, Preview, Watch, Graph, Publication) are not mounted, and the
  authoring hints fold into a single disclosure under the writing surface
  instead of a second card. A section-nav link whose pane lives in Review
  switches modes and then lands on the real pane — it stays enabled, muted,
  and titled, so the nav never claims a hidden pane is present. A landing
  that clamps at max scroll keeps the target's `aria-current` while the
  target's box still covers the reading line; scrolling off it releases the
  marker.
  - The residual-flat polish (#993) carries the same intent through the
    chrome: Project recedes to a file drawer under the writing page (it no
    longer stretches to the page's height, and drops the card elevation and
    heavy edge for a recessed neutral surface with tighter padding), the nav
    leads with Project and Source while the Review destinations recede into a
    captioned, faint cluster (emphasis only — those links stay live, so
    activating one still switches modes and lands), and Source takes page
    material rather than a wider dashboard tile. The top band quiets too: the
    header drops its decorative eyebrow so the product mark and the live
    connection status share one baseline row, the connection readout collapses
    to a compact state chip whose honest sentence is one activation away (the
    region is text-only and announces the short label, not a sentence re-read
    on every host blip), the theme control states only its state
    ("Dark"/"Light", matching its accessible name) and carries no
    `aria-pressed` — a pressed state presumes a name that does not change with
    it — and Author takes a smaller product mark and tighter header/nav bands
    than Review.
- **Review**: the full diagnostics chrome. Project and Source sit beside the
  workspace rail, which holds every project-level pane as a peer (#1067):
  Problems, Preview, Watch, Graph, and Publication, top to bottom, each a
  top-level `pane` with an `h2` title. Source carries only the writing
  surface and what belongs to the open file (its status, problems in this
  file, authoring hints, Recipe, Theme), so it no longer grows into a tall
  column beside a short rail. Problems leads the rail, and Problems and
  Preview stay beside the editor above the fold at desktop widths (#463).
  At 80rem and wider the rail is its own scroll container; below that it
  spans the full width under Project and Source. The Project column is wide
  enough for its compact file actions to pair up instead of stacking one per
  line.

Source is the hero in both modes (#989): the writing column outweighs the
file and rail columns, and the editing surface is a bordered shell whose
chrome is presentation only. It keeps its elevation in Review; in Author the
card edge and drop shadow give way to a quiet hairline and a `:focus-within`
ring the shell owns alone (the focused textarea keeps no second ring inside
it), and the pane itself is capped at a readable measure (~80 monospace
columns) and centered in its grid column — the pane edge is the page edge, so
heading, editor, gutter, and status line share one column instead of a narrow
measure stretched across a wide tile. Below the cap the pane just fills its
column, and the cap is Author-only: Review keeps the wide working surface
beside its rail. The chrome is presentation only:

- a measured **line gutter** — numbers for the visible window are placed at
  each line's measured position and the current line is highlighted, so
  wrapped lines cannot drift them (a fixed-rhythm number column would lie on
  wrapped prose);
- a **current-line band** behind the text;
- a **frontmatter/body seam** drawn when the buffer opens with a recognized
  `---` … `---` fence pair. It reads fence shape only and validates nothing;
  Boris remains the frontmatter authority.

The geometry comes from a hidden mirror that holds the buffer verbatim with
the textarea's exact font, padding, and wrapping metrics, the same technique
Focus writing mode uses for its paragraph bands. The native textarea remains
the editing authority; typing, undo/redo, save, and recovery are the shell's
existing machinery.

Problems now carries an action hierarchy (#991): a primary **Build and
validate** group (Validate project, Build diagnostics, Build HTML) and a
secondary **Analysis** group (Check graph, Verify proof), with Run impact in
its named row. The in-flight command carries `aria-busy` plus an in-button
progress affordance, and a proof report over 24 lines starts collapsed behind
a `Show …` disclosure. The allowlist and exit-class reporting are unchanged.

## Project file tree

The Project pane renders an indented directory tree over the host's file list.
The host's `/api/files` list stays **flat** — the editor holds no directory
model that could disagree with the paths Boris owns. The tree is derived
presentation, built from the path segments of the files that actually survive
the filter and the 200-file cap, so a directory never appears without a file
under it, and filtering prunes the tree instead of leaving empty branches.

- **One segment per row.** A row shows its own segment (`frontmatter.md`), and
  indentation plus a guide rule carry the rest of the path. That is what stops
  a long project path from breaking mid-token, and it is why rows can be denser
  than the old full-path rows. A segment wider than the column truncates to one
  line with an ellipsis (#1044) instead of wrapping mid-word; every row's
  tooltip is its full project-relative path, so nothing is hidden.
- **The full path is still the name.** Each file row's accessible name
  (`aria-label`) and tooltip are the complete project-relative path, so every
  name this pane has ever exposed to tests, keyboard users, and screen readers
  still resolves, and two files that share a basename in different directories
  stay distinguishable. Directory rows are ordinary labels, never controls, so
  the tree's control count equals its file count (the bounded-tree contract
  asserts 200 buttons for a 251-file project).
- **Sibling order** is directories first, then files, each alphabetically —
  stable regardless of the order the host enumerates in. Because the tree sorts
  its own rows, the active file's guaranteed presence no longer depends on it
  being pinned to the top of the list.
- **Folder rows are disclosure buttons.** Each carries `aria-expanded` and a
  CSS-only caret, so the accessible name is exactly the visible segment (a caret
  baked into the name would be read into the label a screen reader announces)
  and the row is reachable by pointer, keyboard, and assistive tech through
  native button behavior. Folder rows are
  counted separately from file rows: the 200-file budget applies to files.
- **Alignment.** Folder names start after their caret, and file rows reserve the
  same gutter as padding, so a folder and a file at the same level begin their
  names at the same x. The gutter is in absolute units on purpose — the two row
  types set different font sizes, so an em-based caret would resolve to
  different widths and the alignment would drift with depth.
- **Collapsed state persists** per browser under
  `boris-editor-project-collapsed`, and is treated as untrusted input on load:
  every entry must be a plain relative directory path (no absolute paths, no
  `..`, `\`, empty, or `//` segments, bounded count and length), and anything
  that fails is dropped rather than repaired. The worst case is a folder that
  reads expanded again.
- **Opening a file always reveals it.** When the active path *changes*, the
  folders above it are expanded, so opening from the command palette, a graph
  link, or a problem always lands on a visible row. Because the reveal is keyed
  to the change and not to each render, deliberately re-collapsing the folder
  that holds the open file sticks until another file is opened.
- **The filter matches whole paths**, not visible segments: typing `reference`
  finds `content/reference/cli.md` from the root even though no file row shows
  the word `reference`. Filtering prunes the tree, so only folders that still
  hold a match are rendered.

Per-segment match highlighting is a deliberate non-goal here: it would want a
second source of truth for what matched. Add it with that in mind.

## Section navigation feedback

The section nav under the header stays reachable and tells you where you
landed. Links remain plain hash anchors (no-JS fallback); the component
layers feedback on top:

- **Sticky.** The nav pins below the viewport top; landed sections sit just
  under it via a `scroll-margin-top` sized from the measured nav height
  (`--section-nav-h`), not a hardcoded offset.
- **Order.** Links follow the visual order (#1067): Project, Source, then the
  workspace rail top to bottom — Problems, Preview, Watch, Graph, Publication.
  In Author the rail destinations recede behind a `Review` caption, and each
  of them switches to Review before it lands.
- **Arrival highlight.** Activating a link focuses the target section and
  pulses it briefly. Under `prefers-reduced-motion` the pulse collapses to
  a static highlight, and transitions take `0s` rather than a token
  `0.01ms`: with the default `transition-property: all`, any non-zero
  duration makes every layout change trail by a few frames, so a jump right
  after a mode switch would park its target on the previous mode's layout.
- **Scrollspy.** The link for the section at the reading top carries
  `aria-current="true"` and an active pill. A jump target keeps it while it
  stays where the jump left it: on the reading line, or — when the window
  runs out of scroll first, as Review's short page does at wide viewports —
  resting on screen below the line. Otherwise a bottom rule keeps the last
  section current where the page clamps at max scroll, as long as that
  section is on screen. At 80rem and wider the workspace rail is a second
  scroll container, and the spy listens to it as well as the window — bound
  whenever Review mounts the rail, including after a cold Author open; a
  rail scroll releases a jump target outside the rail. On narrow viewports
  links wrap rather than scrolling out of view.
- **Focus hand-off.** Every nav target is a programmatic focus target
  (`tabindex="-1"`); after a jump, the next Tab continues from the landed
  section. Source focuses the open textarea at the existing caret.
  Modifier-clicks keep native hash-link behavior.
- **Launch fragment is preserved.** The fragment is the editor's launch
  channel (the session token rides in it), so a nav click rewrites it as
  `#token=…&section=<id>` instead of a bare `#<id>` — reloading after a
  jump stays authenticated. The consumed `open=` launch path is dropped,
  not carried forward, so a reload never re-opens the file.
- **Unavailable targets say so.** A nav link whose pane is currently
  absent is presented disabled (`aria-disabled`, muted style, tooltip)
  and activating it reports the reason through the editing status instead
  of silently doing nothing. Graph is a project-level `graph.json` view
  and stays reachable with no file open; neighborhood lists appear once
  a page is selected.

The Graph pane is always `id="graph"` (the former `graph-empty` stub is
gone) and the Publication pane `id="publication"`; the shell mounts both in
the Review rail, not inside Source (#1067). Presentation-only: no new
endpoints, no pipeline changes.
