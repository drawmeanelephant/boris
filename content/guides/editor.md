---
title: Boris Editor
parent: guides/overview
status: published
tags: [guides, editor, authoring, completion, preview]
---

<p class="eyebrow">Authoring surface</p>

# Boris Editor: compiler-backed authoring {#boris-editor}

The Boris Editor is a local, browser-served authoring environment for Boris
projects. It is not another Markdown tool with its own opinions about meaning:
it is a thin interaction layer over the compiler. Boris remains the only
parser, graph, validation, completion, rendering, and publication authority,
and Oliver remains the markup authority. The editor owns interaction only.

This guide covers the advanced surface: safe project editing, schema- and
graph-aware completion, compiler-backed commands and problems, and live
preview. Each capability is deliberately grounded in Boris artifacts — the
editor never re-derives meaning from prose.

<Aside kind="info">

The editor is an **authoring** surface: generated output (`dist/`, `.boris/`),
editor state, and anything outside `boris.json`, `content/`, and `themes/` are
intentionally excluded from file operations. See
[Safe project editing](#safe-project-editing) below.

</Aside>

---

## Launching the editor

The editor host is a separate Zig binary (`boris-editor`) that runs the
Boris CLI. Build both binaries and the editor UI from the repository root.
The UI build requires Node.js and npm.

```bash
zig build                                   # builds ./zig-out/bin/boris
npm --prefix editor/ui ci
npm --prefix editor/ui run build
zig build --build-file editor/build.zig     # builds editor/zig-out/bin/boris-editor
```

Launch the editor on the repository sample. Replace `.` with `my-site` to
open a starter you created with `boris init my-site`.

```bash
./editor/zig-out/bin/boris-editor . \
  --boris ./zig-out/bin/boris \
  --ui-dir editor/ui/dist
```

The host binds an ephemeral port on `127.0.0.1` and prints a launch URL whose
URL **fragment** carries a random session token. Open that URL in your browser;
every API request must repeat the token, and any supplied `Origin` must match
the session origin. A bare `--boris` command name is resolved through `PATH`;
a path-like value is canonicalized against the directory you launched from.
Without an `open=` fragment the editor restores the last author-owned file
you had open, or `content/index.md` when that file is present. An `open=`
fragment still wins, including when it is ignored as unsafe.

`Ctrl+K` (or `Cmd+K`) opens a command palette for file actions, Boris
commands, preview rebuild, and jumping to a project file. Esc, the palette's
**Cancel** button, or a click on the dimmed backdrop closes it without running
anything.

- [[guides/cli-and-modes|CLI and modes]] — the compiler surface the editor drives
- [[guides/themes-and-layouts|Themes and layouts]] — what `Build HTML` produces

---

## Safe project editing

Choose **New page** in Project to start a Markdown page. Enter a title,
choose a parent if you want one, and check the suggested file path.
On a fresh project, **Load parents from Boris** builds the graph for the
parent list. Press Enter to create the file and start typing below the
heading. Escape cancels. **Create file** still opens a blank file by path.

Saving is explicit and never automatic. The host compares the open-time
fingerprint (mtime, size, and content hash) against disk before writing: it
writes a temporary file in the destination directory, flushes and fsyncs it,
then atomically renames it into place.

- **Open / save** — only `boris.json` and regular files under `content/` or
  `themes/` are listed and editable.
- **Create / rename / delete** — rename refuses to clobber an existing file;
  delete requires confirmation and applies immediately.
- **Conflict detection** — if a file changed, was deleted, or became read-only
  on disk after you opened it, the editor reports the problem and writes
  nothing. The conflict dialog keeps both your unsaved buffer and the current
  disk version visible and requires an explicit choice (keep editing, load the
  disk version, or replace it). The open file is probed while you work and
  when the window is focused, so an external edit, delete, or permission
  change does not wait for Save. Transient filesystem errors are skipped and
  retried.
- **Undo / redo** — session-local, keyboard-driven (`Ctrl/Cmd+Z`, `Ctrl/Cmd+
  Shift+Z`) and via the toolbar. Consecutive inserts coalesce into one undo
  step until a pause, a word boundary, or a non-insert (delete, paste,
  undo/redo).
- **Recovery snapshots** — dirty buffers are snapshotted to the disposable OS
  user-cache state root on the first unsaved change, then periodically, and
  again when the tab hides. A later editor process labels them as *recovered
  unsaved work* and requires an explicit **Restore** or **Discard** action;
  recovery data never becomes repository truth unless you save it. If the
  editor host stops, the tab says to restart `boris-editor` and open the new
  launch URL.

There is no autosave: an explicit save is the only path from your buffer to
disk.

---

## Schema- and graph-aware completion

The source pane exposes an ARIA combobox whose completion categories are
explicit, so the editor does not need to parse frontmatter or Markdown. Every
suggestion comes from one of two published machine twins:

| Category | Source |
|---|---|
| Frontmatter key | `boris-frontmatter-1.schema.json`, embedded verbatim in the host at build time |
| Status value | `status.enum` from the frontmatter schema |
| Entity id | a successful Boris `.boris/completion.json` |
| Wiki link (`[[id]]`) | `.boris/completion.json` entities |
| Parent target | `completion.json` observed parent targets |
| Relation kind / target | `completion.json` relation kinds and entity targets |
| Layout slot (`{{slot}}`) | `completion.json` layout slots |

Schema suggestions are available before any IR artifact exists. Graph-backed
categories (entities, wiki-links, parents, relations, layout slots) explain
that **Build diagnostics** is required to create the completion index; after a
successful IR build the UI reloads `completion.json` without a restart.
Opening the project, saving, running a Boris command, rebuilding preview,
and refreshing completion name the wait and how long it took.

Insertion is explicit and undoable — there is no typing-time rewrite of your
source. The native textarea remains the editing surface.

- [[guides/building-pages|Building and writing pages]] — the frontmatter and
  wiki-link vocabulary these suggestions complete
- [[reference/frontmatter|Frontmatter reference]] — the closed key set

---

## Graph-aware navigation

The **Graph** pane is a read-only inspector of the last successful Boris
`graph.json`. It never edits the graph. The map is a project-level view: it
is available before any file is open. After **Build diagnostics**, selecting
a page (from the map or by opening a file) shows that page's parent, children,
siblings, outgoing references and includes, reverse-index backlinks, and any
`relations` from `completion.json`. Wiki-link tokens (`[[id]]`) in the current
buffer are listed and resolved against that same graph.

Above those lists the pane draws a deterministic visual map of the frozen
graph: pages layer by hierarchy, `parent` edges are solid, references dashed,
and a node's border scales with topology (direct children plus incoming
references). The map is a review aid — keyboard navigation stays on the named
lists, and selecting a map node is a pointer convenience that opens the page.
The viewport scrolls with the wheel, touch, or arrow keys after it is focused,
and its controls fit the graph to the pane width, zoom in and out, or restore
actual size.

Named buttons open the target file. **Run impact on this page** fills the
impact field and runs the same `boris impact` command as the Problems pane.
**Export graph** runs the fixed `boris graph` command (Mermaid by default,
Graphviz DOT as the documented second option) and offers copy or download of
that document. The map is not a second layout engine. `Ctrl+K` also jumps to
an entity by id or title (`Go to guides/intro`).

If diagnostics have not been built yet, the pane says so instead of guessing,
and Export graph stays disabled until **Build diagnostics** has produced a
graph.

- [[guides/building-pages|Building and writing pages]] — parent, children, and wiki links
- [[reference/relationships|Relationships]] — parent, children, and relations this pane displays

---

## Cooklang recipes

If `content/` is a `.cook`-only tree, the editor treats it as a Cooklang
project. Commands that compile without a profile use `--cooklang`. With a
profile, Boris uses its declared input format. Opening a recipe
shows a read-only **Recipe** pane from the compiler `recipe` facet:
ingredients, cookware, timers, and `recipeRef` links to other recipes. Print
uses that facet, not a second renderer.

Quantities stay the strings the author wrote. **Scale factor** plus **Scale
recipe** asks `boris recipe-scale` and shows the derived view next to the
authored amounts. **Reset scale** drops that view. Neither button writes the
`.cook` file; scaling stays compiler-owned ([[guides/cooklang]]).
Graph diagnostics that are not `ECOOKLANG` are marked **position
approximate** because Boris locates them on adapted Markdown.

- [[guides/building-pages|Building and writing pages]] — frontmatter and relations on recipe pages too

---

## Theme authoring

Open a file under `themes/` to see the closed layout-slot vocabulary next to
the buffer. **Build HTML** or **Validate project** now read Boris's HTML
`--report`, so layout errors (`ELAYOUT*`) and layout winners
(`ILAYOUTSELECTED`) show in Problems. Fallback winners appear when the
target has layout rules and a page missed them.

Preview can be constrained to 375px, 768px, or 1440px. The accessibility
notes next to the frame are a review aid, not a certification.

- [[guides/themes-and-layouts|Themes and layouts]] — slots and assets the compiler owns

---

## Publication plan

The Publication pane lists existing `boris-publication-profile` files at the
project root (`boris.json`, and `standard-site.json` after `boris init`).
**Run publication plan** invokes `boris plan --profile PATH` and shows the
normalized declaration: input, declared target, public location, and HTML
targets. That command does not compile or publish.

Local evidence at `dist/_boris/proof/proof-pack.json` is shown when a previous
HTML build left a Proof Pack. That pack is target-local presentation. It is
not deployment verification. **Verify proof** runs the fixed
`boris proof verify --html-dir dist` command and surfaces the contracted
stderr verdict plus the compiler exit class. GitHub Pages deploy stays in the
official Actions workflow; Standard.site publish stays on the CLI. The editor
does not store secrets or run a deployer.

- [[guides/publishing|Publishing targets]] — profile, plan, and verified targets

---

## Density modes and the writing surface

The shell opens in **Author** mode: Source and Project only, with the
authoring hints folded into one disclosure under the editor. **Review** mode
restores the full chrome — Problems, Preview, Watch, Graph, and Publication.
The choice is a per-browser preference, not project state; switching modes
never touches your buffer or unsaved changes.

Source is the hero in both modes. Around the native textarea the editor draws
presentation chrome: a line gutter measured against the real text geometry
(numbers for the visible window sit where their lines actually are, so
wrapped lines cannot drift them, and the current line is highlighted), a
current-line band, and a seam under a recognized leading frontmatter fence. The seam reads fence *shape* only — it
does not parse YAML or keys, and **Build diagnostics** and Boris remain the
authority on frontmatter.

A section-nav link for a pane that lives in Review switches modes and then
jumps to that pane, so no link pretends a hidden pane is on screen.

Author mode carries that promise through the chrome as well. Project recedes
to a file drawer under the writing page instead of a second equal card, the
section nav leads with Project and Source while the Review destinations recede
into a captioned, faint cluster — still live links, so activating one still
switches modes and lands — and Source is drawn as the page itself: the card
edge and drop shadow give way to one focus ring, worn by the page rather than
doubled inside it, and on a wide window the page is capped at a comfortable
reading measure and centered, so you get a column to write in rather than a
wider dashboard tile. The top band quiets as well: the
title and the connection status share one row under a smaller product mark, the
connection readout is a compact state chip whose full sentence is one
activation away, and the theme control shows just the current theme. Review
keeps the wide working surface beside its rail.

## Compiler-backed commands and problems

The Problems pane runs a fixed allowlist of Boris invocations against saved
repository files. The UI cannot supply argv or a working directory, and all
controls are disabled while the active buffer is dirty (Boris reads files from
disk, not from your buffer). The table below is the standing CLI to editor
capability matrix — the map for what is in the editor, what is still missing,
and what is a deliberate non-goal. The developer copy lives in the
[editor README](https://github.com/drawmeanelephant/boris/blob/main/editor/README.md#cli-to-editor-capability-matrix).

**Validate project** and **Build HTML** use the `boris.json` in your project
root. They respect the starter's theme, layout rules, and input format.
Validation runs once per request. Without a profile, both commands use
`content/` and the default theme, and validation uses the daemon when available.
While Problems shows a validation report, the editor refreshes it when you
save, create, rename, or delete a file. If the refresh fails, run **Validate
project** again.

| Button | Boris command | Status | Reads |
|---|---|---|---|
| Validate project | `boris validate --profile boris.json` or `boris validate --input content` | done | `html-build-report.json` |
| Build diagnostics | `boris build --input content --out .boris` | done | `build-report.json` |
| Build HTML | `boris build --profile boris.json` or `boris build --input content --html-dir dist` | done | `html-build-report.json` |
| Check graph | `boris check --input content --format json --report .boris/editor-check.json` | done | Documentation Intelligence report |
| Run impact | `boris impact <id> --input content --format json --report .boris/editor-impact.json` | done | Documentation Intelligence report |
| Run publication plan | `boris plan --profile PATH` | done | stdout `boris-publication-plan` |
| Scale recipe | `boris recipe-scale --input content --id ID --factor FACTOR` | done | stdout `boris-recipe-scale` |
| Export graph | `boris graph --input content --format mermaid\|dot` | done | stdout Mermaid or DOT |
| Verify proof | `boris proof verify --html-dir dist` | done | contracted stderr verdict |
| Watch daemon | `boris watch --profile boris.json --watch-json` or `boris watch --input content --html-dir dist --watch-json` | partial | NDJSON event stream |
| IR / RAG / context / llms / rss / sitemap | — | missing | stay on the CLI |
| `standard-site *` / `nostr *` publish or login | — | non-goal | no secrets, no deploy |
| `init`, full build flag matrix, `watch --serve` | — | non-goal | `watch --serve` is the compiler-owned server |

Boris exit codes stay distinct: **1** content/graph failure, **2**
usage/configuration failure, **3** I/O/system failure. The editor surfaces the
class plus the raw exit code.

Commands are laid out by how often an author runs them: **Validate project**
and **Build diagnostics** lead in a primary group, **Build HTML** sits with
them, and **Check graph**, **Verify proof**, and **Run impact** recede into
the analysis row — all still named, visible, and reachable from the command
palette. The command in flight shows an in-button progress affordance and
`aria-busy`, not only the status sentence, and a proof report longer than a
screenful starts collapsed behind **Show proof verify report**.

Diagnostics are grouped by content-relative source, severity, and Boris code.
Each problem card offers:

- **Go to location** — navigates the source pane to the exact Boris-reported
  UTF-8 byte position (labeled *exact* when the compiler reported it, and
  *best-effort* when the editor adapted stderr).
- **Copy packet** — copies a bounded, metadata-only diagnostic packet with no
  source excerpt and no absolute project root.

**Validate project** and **Build HTML** read `.boris/html-build-report.json`.
When the editor falls back to compiler stderr, a notice marks those positions
as best-effort. Analysis findings and impact endpoints are
displayed as Boris-owned facts — the editor never infers either.

- [[reference/diagnostics|Diagnostics reference]] — the error codes you will
  see here
- [[guides/overview|Content model and pipeline]] — what the graph checks

---

## Live preview

Choose **Preview this page** in Source to open the saved page, even when
its ID differs from the filename. **Browse site** starts at the homepage.
You can follow links inside the preview. Choose **Source** in the sticky
navigation to return to your caret. On small screens the links wrap so
you can see every destination. Width presets are below the rendered page.

Preview serves the **committed `dist/` output** from a separate local origin.
When you save, create, rename, or delete a file, the editor requests an
incremental build. For a starter with
`boris.json`, the build command is:

```text
boris build --profile boris.json --incremental
```

The profile must include a target that writes to `dist/`. If it builds
elsewhere, use **Build HTML** to build those outputs. Preview will not mark
an older `dist/` page as current. Without a profile, preview builds
`content/` into `dist/` using the default layout.

Watch reads the project profile at startup. Restart Watch after changing
`boris.json`. While Watch runs, it owns the HTML output. Check the Watch
event feed for the result of a save. Stop Watch before using **Build HTML**
or **Rebuild preview** to verify the saved page.

You can also trigger a build with **Rebuild preview**. The UI reports
`idle`, `running`, `success`, `failed`, and `stale` distinctly. If
`dist/index.html` already exists when the editor starts, preview is `stale`
with that content in the iframe rather than an empty idle pane. Boris's staged
output commit preserves the last valid `dist/` tree after a failed rebuild, so
the preview iframe advances only on success. Embedded preview content is
sandboxed; a named link opens the exact site origin in a new tab for full
behavior.

`boris watch --serve` is the compiler-owned loopback server with automatic
browser reload; the editor preview is the authoring-side counterpart: it
serves the committed `dist/` output and rebuilds after file changes in the
editor or on request. Failures show bounded Boris stderr. There is no HMR,
CSS injection, watcher, or typing-triggered build.

---

## What the editor deliberately does not do

- No autosave, Git integration, or editor-owned graph.
- No LSP, frontmatter grammar, Markdown parser, or heading-fragment completion.
- No arbitrary commands: only the fixed allowlist above.
- No preview daemon or renderer: a fixed, visible rebuild command only.
- No deploy, deployment secrets, or hosting dashboard.
- This editor does not classify or multiply recipe amounts locally. Scale
  recipe only spawns `boris recipe-scale` ([[guides/cooklang]]).
- No layout diagnostics or autofix.

When a capability is missing, the editor says so instead of guessing — the
authoring hints, problem labels, and preview states are honest about their
source and confidence.

---

## Keyboard and voice names

Every core control is a named button, link, or standard field. The 14 #418
actions are exercised keyboard-only in CI. Create File offers `.md`,
`.textile`, or `.cook` from the same dialog; a Cooklang-only or Textile-only
tree prefills the matching extension.

Spoken macOS Voice Control and Windows Voice Access are not recorded as
passing in this tree. The accessibility-tree names are the Show-names analog.
Recipe scaling stays labeled unavailable.

If `graph.json`, `completion.json`, or a Proof Pack is corrupt or from an
unsupported schema, the editor stays open and tells you to Build diagnostics
or Build HTML. It does not rewrite the artifact. The Project pane also names
the IR versions this editor adapter accepts.

A single author file may be at most 8 MiB. A project may list at most 50,000
author-owned files. Those bounds are spoken in the status line. If a Boris
command is killed or times out, the same named button retries it.

The Project pane paints at most 200 file buttons. **Filter project files**
narrows the list by path. The command palette shows at most 50 files and
graph entities until you type a filter; a filter can surface up to 200
matches. The open file stays in the tree even when it is outside the
visible window.

Save is one in-flight write at a time. A second Save or Ctrl+S during that
write is ignored so the fingerprint cannot race. If a crash-recovery snapshot
is unreadable, valid snapshots still appear and the status line says how many
were ignored.

<Details summary="The editor is not a second compiler">

It does not own frontmatter grammar, Markdown, the graph, or publication.
Boris and Oliver stay the authorities. Saving is explicit. There is no
autosave.

</Details>

---

## Next steps

- [[guides|User guides]] — back to the guide index
- [[guides/oliver-markdown|Markdown syntax]] — what the source pane accepts
- [[guides/publishing|Publishing targets]] — what a successful HTML build is for
- [[reference/commands|CLI reference]] — every compiler command the editor wraps
