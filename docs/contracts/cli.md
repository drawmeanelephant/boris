# Boris CLI contract

**Status:** normative command-routing contract for the v0.8 afterparty line.

Boris exposes the stable top-level commands below. A missing command is
equivalent to `build` for backwards compatibility. The `standard-site`
family is an additional explicit network family, not a build mode.

```text
boris build [build options]
boris validate [HTML source and target options]
boris check [--input DIR] [--format human|json] [--report PATH]
            [--as-of YYYY-MM-DD --max-age-days N]
            [--fail-on-unreferenced] [--fail-on-unlinked]
            [--fail-on-flat-graph] [--fail-on-zero-includes]
            [--fail-on-zero-relations] [--fail-on-draft] [--fail-on-stale]
boris impact ID [--input DIR] [--format human|json] [--report PATH]
boris watch [build options]
boris plan --profile PATH [plan overrides]
boris recipe-scale --input DIR --id PAGE (--factor TEXT | --servings N) [--cooklang] [--out PATH]
boris graph [--input DIR] [--format mermaid|dot] [--out PATH]
boris scan [--input DIR] [--format json] [--textile | --cooklang]
```

## Commands

| Command | Purpose | Writes by default |
|---------|---------|-------------------|
| `build` | Compile the configured site or explicitly selected export | HTML `dist/`, or the selected `--out`, `--rag-dir`, `--context-dir`, `--llms`, or `--rss` path |
| `validate` | Run the selected HTML input/configuration through the canonical prepublication compiler phases | Nothing; `--report PATH` writes the HTML-path diagnostics JSON |
| `check` | Validate the frozen graph and emit a deterministic health report | Nothing unless `--report` is supplied |
| `impact ID` | Emit the transitive dependents of a page or source endpoint | Nothing unless `--report` is supplied |
| `watch` | Run an HTML build, then rebuild after debounced source/layout changes | HTML output selected by build options |
| `init` | Materialize a deterministic starter site and verify that it compiles | Starter tree into `DIR` (must be empty); probe output is removed again |
| `plan` | Parse and normalize one publication profile without executing it | Nothing; normalized declaration JSON is written to stdout |
| `standard-site <subcommand>` | Explicit Standard.site family (plan / records / verify / login / sessions / logout / publish / smoke) | Plan/records/verify/publish-evidence/smoke artifacts on stdout or `--out PATH`; login writes a `0600` session document under the session root |
| `nostr plan` | Emit the offline NIP-23 publication plan for the selected profile (no key, no signature, no relay) | Nothing; plan JSON on stdout |
| `nostr sign` | Sign a plan artifact into a signed-event bundle; the key is read once from stdin (hex or nsec) and never from argv/profile/env | Nothing; bundle JSON on stdout or `--out PATH` |
| `nostr publish` | Send the exact signed events from a bundle to the plan's relays over RFC-6455 WebSocket (no key; the bundle was signed offline). Every relay interaction is bounded and produces per-relay evidence; the run always reaches a `complete`/`partial`/`failed`/`incomplete` verdict | Nothing; the report JSON on stdout or `--out PATH` |
| `recipe-scale` | Compile the selected tree and print a derived Cooklang scale view for one page | Nothing; view JSON on stdout or `--out PATH`. Never rewrites `.cook` or `graph.json` |
| `graph` | Render the frozen content graph as Mermaid (default) or Graphviz DOT | Nothing; the render on stdout or `--out PATH`. Read-only; see [graph-formats.md](graph-formats.md) |
| `scan` | Emit the canonical source-model JSON projection, including partial parser evidence and diagnostics on invalid trees | Nothing; exactly one JSON document on stdout. Read-only; see [source-model.md](source-model.md) |
| `proof verify` | Apply the publication-check severity policy to the committed `checks.json` of one target (the #840 enforcement surface) | Nothing; verdict report on stderr |

`boris standard-site` with no subcommand is a usage error (exit 2) that
prints the family list, not the full compiler help. `boris standard-site
--help` / `-h` prints the same family list and exits 0. First testers
should start at the non-normative [operator path](../standard-site.md).
Against bsky.social the working live path is
`login --app-password`; browser OAuth requests granular `repo:` scopes and the
live smoke verifies the grant. `smoke` accepts `--did` or
`--handle`. See [standard-site.md](standard-site.md),
[atproto-sessions.md](atproto-sessions.md), and
[atproto-live-smoke.md](atproto-live-smoke.md).

`watch` is the command spelling for local development. The existing
`build --watch` / bare `--watch` form remains accepted as a compatibility alias
and has identical behavior. Watch is HTML-only and implies incremental mode.

`boris validate --watch` is the zero-write validation daemon (issue #647): the
same debounced coordinator re-runs the `validate` preflight on every change,
writes nothing except the optional `--report` file (replaced each cycle), emits
`--watch-json` events with `mode` `"validate"` and `pages_written` `null`, and
exits `0` on SIGINT/SIGTERM. `--html-dir`, `--target`, `--serve`, and `--port`
are usage errors with it; see the
[validation contract](validation.md) and
[watch-mode contract](watch-mode.md).

### Local preview (`watch --serve`)

`boris watch --serve [--port N]` serves the built HTML tree over loopback HTTP
on `127.0.0.1` (default port `8090`; `--port 0` selects an ephemeral port). It
reuses the watch coordinator — the same debounced rebuild cycle — and pushes an
SSE `reload` event to connected clients after every successful rebuild.

Every route requires exactly one `Host` header naming `127.0.0.1:<bound port>`
or `localhost:<bound port>`. When supplied, exactly one `Origin` header must
name either loopback alias at that same port over HTTP. Invalid, missing, or
duplicate authorities and foreign, opaque, or duplicate origins receive `403`
before any route is served. An absent `Origin` remains valid for same-origin
navigations and non-browser clients.

Served routes:

| Route | Behavior |
|-------|----------|
| `/` | Static files under the built output directory (`index.html` for the root; directory-style targets fall back to `index.html` under the prefix). While the last completed build failed, every served HTML response carries an injected fixed-position `__boris-stale` banner naming the first error diagnostic |
| `/__boris/` | Helper page (site iframe + EventSource) that auto-reloads the preview after each completed rebuild and flags its bar while the last build failed |
| `/__boris/events` | SSE stream; `event: reload` with a generation counter `data` payload on each successful rebuild, `event: stale` with the same payload on each failed one |
| `/__boris/status` | Build-state JSON: `{"state":"ok"\|"failed","stale_reason":null\|"failed_rebuild","last_error":null\|"<first error diagnostic in prose form>","last_build_ms":null\|<ms>}`. `stale_reason` shares vocabulary with the editor host's `/api/preview/state` ([editor-host contract](editor-host.md)) |

The stale signal (#1114) closes the loop the terminal failure path cannot: a
recoverable rebuild failure preserves the last good tree (watch-mode §5), and
the preview now says so — the status endpoint reports `state:"failed"` with
`stale_reason:"failed_rebuild"`, SSE clients get `stale` instead of `reload`
(connecting clients get `stale` as their sync event while the state holds),
and served pages display the banner until a successful rebuild clears it.

Boundaries: loopback-only, static file serving (no HMR, CSS injection, or
build-time script injection), and strictly no changes to artifacts,
diagnostics, or exit codes. The helper page, SSE stream, status response, and
the stale banner are generated by the server process at response time, never
written to the output directory. With multiple targets
the first (canonical-order) target's output directory is served and the URL is
printed on startup. `--serve` / `--port` require watch mode; `--port` implies
`--serve`.

`validate`, `check`, and `impact` are read-only, but they are not aliases.
`validate` covers the selected HTML source/configuration through the shared
prepublication render boundary. `check` and `impact` operate on a valid frozen
graph and add Documentation Intelligence analysis rather than layout/theme/HTML
preflight. See the normative [validation contract](validation.md).

`validate` does not create HTML, IR, RAG, context, RSS, cache, search, or
publication-evidence artifacts. Without `--profile` it accepts applicable
existing HTML options, including target/layout/theme and sitemap
configuration, and rejects export selectors, `--incremental`,
`--refresh-evidence`, `--jobs`, `--format`, and `--out`; `--report PATH`
writes the shared `html-build-report-0.2.0` JSON (additive; see
[Machine-readable reports](#machine-readable-reports)). With `--watch` it
becomes the zero-write validation daemon described above. `check` and
`impact` likewise create no product artifacts; only their explicit
`--report` path may be written.

`validate --profile PATH` is profile-driven validation: the selected
profile's declared HTML targets, layouts, layout rules, static directory,
sitemap path, input, and site URL drive the same zero-write prepublication
pass, and competing HTML CLI selectors (`--theme`, `--target`,
`--layout-rule`, `--sitemap-path`, `--static-dir`, `--site-url`, pages
location, `--watch`) are conflicts named as typed. `--input` and
`--textile`/`--cooklang` remain the documented profile-mode overrides.
Declarations the validator cannot execute refuse with exit 2 and a named
field: profile editions (`editions.ir`/`editions.rag`/`editions.context`),
per-target `rss` or `llms`, sitemap/static or publication metadata on a
multi-target profile, and a sitemap declaration without `site.url`. The
run is zero-write: the only file `validate --profile` may produce is an
explicit `--report`.

With no HTML selectors, `build --profile PATH` and
`watch --profile PATH [--serve]` execute that same declared HTML configuration.
Paths resolve against the profile workspace, not invocation CWD. Watch retains
the existing incremental rebuild, last-good preservation, and shutdown
behavior. The profile is a startup snapshot; restart after changing it.
Standard.site verification under watch is refused because its projection
cannot yet be refreshed each cycle. Unsupported entries fail before any output
is written, never by publishing a subset. See
[the profile execution boundary](publication-profile.md#html-execution).

With explicit HTML selectors, `build --profile PATH` retains the Standard.site
verification and Nostr head-link metadata opt-in. Before compilation it
checks the profile's selected input, targets, and target settings against the
effective CLI flags and rejects any unselected declaration with exit 2 and a
field-specific error. If the profile supports a profile-driven HTML build,
the diagnostic prints a `build --profile PATH` command that uses the declared
configuration. The explicit-selector path also refuses profile editions and
target RSS/llms declarations.
[Profile contract](publication-profile.md#existing-explicit-selector-metadata-opt-in)

### `scan`: canonical source model on stdout

`boris scan` compiles the selected content tree through the same scanner,
bounded parser, identity resolution, graph validation, and dependency
resolution used by the compiler, then writes one deterministic
`boris-source-model` JSON document to stdout. The command is read-only and has
no `--out` form. `--format json` is accepted explicitly; it is currently the
only representation. Invalid content still produces the partial model when the
compile result can be constructed, and the process exits nonzero according to
the normal classes. Publication/projection selectors, watch state, reports,
timings, targets, and output-path selectors conflict with `scan`. The full
object shape and compatibility rules are normative in
[source-model.md](source-model.md).

### `init`: deterministic starter scaffold with self-verification

`boris init [DIR] [--type NAME]` (default `.`) writes a fixed starter tree
into `DIR`, which must not exist or must be empty. `--type` selects one
archetype; the flag names are exactly the enum values the CLI reports. The
[init theme coverage matrix](../init-theme-matrix.md) names the alternate
catalog themes that fit each one.

- `docs` (default) — a Markdown documentation starter under the catalog
  `boris` theme: three content pages exercising the graph (trunk `index`,
  two `guides/` satellites, wiki links, and one `relates_to` edge), and
  the two publication profiles. The theme's `main.html` ships the
  [rendered-search browser client](rendered-search.md) and renders
  `{{metadata}}`, `{{children}}`, `{{relations}}`, and `{{backlinks}}`, so
  the relation is visible on both of its pages. Before
  [#1063](https://github.com/drawmeanelephant/boris/issues/1063) `docs`
  wrote a private two-file starter theme that lacked those four slots; it
  now writes the catalog theme's full file set, so its bytes differ from
  earlier releases.
- `garden` — a flat-ish digital garden: dense wiki links, semantic
  relations, `{{include}}` composition from `content/includes/`, and a
  registered `<Aside>` component, under the shipped `ledger` theme.
- `cookbook` — a Cooklang recipe box (`.cook` pages exercising ingredients,
  cookware, timers, and sub-recipe references) under `cards`; its profile
  declares `"input_format": "cook"`. Its `layout_rules` send `id:index` to
  `themes/cards/layouts/home.html`, whose `{{children}}` deck lists the
  three recipes (each a direct satellite of `index`); selectors match
  `.cook` pages by entity id like any other input.
- `blog` — dated posts on a parent chain (`index` → `posts` → three
  published posts plus one `status: draft` post, each with `published_at`
  + `summary`) under `cozy`. Its single target enables `head` (with
  `base_url` equal to `site.url`) and declares `rss` (`feed.xml`) and
  `sitemap` (`sitemap.xml`), so the first profile build emits
  `dist/feed.xml` (the three published posts) and `dist/sitemap.xml`, and
  every non-draft page head carries the feed's autodiscovery link through
  the [single-target RSS rider](head-metadata.md#bounded-rss-rider-and-execution-boundary).
  The `status: draft` post renders at its route for local preview while
  staying out of `feed.xml`, `sitemap.xml`, the search index, `{{nav}}`,
  and `{{children}}` per [status gating](html-output.md); its emitted
  `boris.json` is the canonical `site.url` + `head` + `rss` + `sitemap`
  composition annotated in the [profile cookbook](../profile-cookbook.md).
- `textile` — `.textile` pages through the native adapter under `press`;
  its profile declares `"input_format": "textile"`.
- `photo-gallery` — an image gallery under `gallery`: trunk `index` with a
  cover image and two `photos/` album satellites with two images each.
  Every page keeps its PNG plates in its own sibling `{stem}.assets/`
  folder ([content-local assets](content-local-assets.md)) and captions
  them with raw `<figure>` around a Markdown image, so each image URL is
  rewritten page-relative at every depth and published byte-identical
  beside its page. Boris does no resizing or thumbnailing. Its profile's
  `layout_rules` send `id:index` to `themes/gallery/layouts/home.html`,
  whose `{{children}}` is the album grid.

Each archetype ships its own theme (byte-identical to the `themes/` catalog
copy) and a `boris.json` publication profile that declares its input format
and theme, so `boris --profile boris.json` builds the materialized tree
through the normal profile-driven path — the compiler has no per-archetype
branches. An unknown `--type` is a usage error (exit `2`) that lists the
valid names. Every tree is byte-deterministic across runs.

Before checking whether `DIR` is empty, `init` claims it by creating
`.boris-init.lock` with exclusive create, so two `init` runs on the same
target cannot both materialize: the loser refuses (exit `2`) before writing
anything, and the winner's cleanup only ever removes its own tree. The claim
file is removed on success or refusal; a claim left behind by an interrupted
run makes `DIR` non-empty like any other file — remove `.boris-init.lock`
to retry.

After materializing, `init` compiles the fresh tree through the normal HTML
pipeline — in the input format the archetype's profile declares, with the
theme's `main.html` as the only layout (profile `layout_rules` are
exercised by `boris --profile boris.json`, not by the probe) — into a
probe output directory (`DIR/.boris-init-probe`) and removes
it again. Exit `0` therefore means "materialized **and** compiled": the
success report includes the verified page count. Probe paths are resolved
relative to the process working directory like every other generated output
tree; when `DIR` resolves outside the workspace, the probe is skipped and the
success report says so. A probe failure is a compiler/starter drift bug:
`init` removes the tree it just wrote (the target was empty before it ran),
prints the reason, and exits `1` (content class). `--quiet` suppresses the
success chatter, never errors. `init` writes nothing to stdout and never
touches the network. The first command in the success report is a
`build --profile` command for the generated `boris.json`. It uses the same
executable spelling and runs from the directory where `init` ran. The report
also gives a `validate --profile` command for HTML preflight and labels
`check` as graph analysis. Copyable profile commands use POSIX shell syntax
on Unix and PowerShell syntax on Windows.

`boris init --help` / `-h` prints init-specific help
(exit 0), the same narrow-help behavior as the `standard-site` family.

## Exit codes

| Code | Meaning |
|-----:|---------|
| `0` | Successful build, validation, plan, watch shutdown, valid impact query, or check with no enabled policy failure |
| `1` | Content/graph failure, an opted-in `check` policy finding such as an unreferenced page, or `proof verify` policy failure (findings exceed the configured caps) |
| `2` | Usage error: unknown command/flag, missing value, invalid ID, or conflicting mode |
| `3` | I/O or system failure |

The command parser must reject unknown positional arguments and conflicting
mode flags before touching the content tree. `--help` exits `0` without reading
content or writing artifacts. `--version` / `-V` exit `0` printing the compiler
id (`pipeline.compiler_id`, e.g. `boris/2026.12.3`) to stdout without reading
content or writing artifacts.

Usage diagnostics on the exit-2 path are self-attributing (issues #761 and
#764). When a value rejection has a parser-known flag — the layout/theme path
grammar shared by `--theme` and `--html-layout` — the diagnostic names that
flag with the grammar rule, never a different flag guessed by scanning argv.
When a conflicting-options rejection has one unambiguous offending pair, both
tokens are named as typed, e.g. `error: check conflicts with --theme`;
ambiguous multi-cause conflicts keep the generic `conflicting options (try
--help)` form. The `--help` conflict matrix lists the analyzer×HTML-selector
family and the HTML-selector×explicit-`--out` family alongside the rest.
Exit codes, exit-code classes, and accepted argv are unchanged by attribution;
the frontmatter `status:` enum semantics (draft renders but is excluded from
nav, search, sitemap, RSS, and publication projections) are stated in `--help`
and remain normative in [frontmatter.md](frontmatter.md).

The argument parser keeps exit-2 errors short (#777). Each parse error prints its
self-attributing cause line plus one synopsis line (`usage: boris <command>
[options] …`) and nothing else — the full option help appears only on an
explicit `--help`. The `standard-site` family is the exception: its bare,
unknown-subcommand, missing-profile/identity, and conflicting-flag errors
print the subcommand-family list instead of the generic synopsis, as
specified above.

## stdout machine surface

stdout is a real machine surface, not a void. A closed set of commands and
flags emit one machine-readable document on stdout; everything else keeps
stdout empty, so a consumer can distinguish "stdout is empty by contract"
from "stdout is empty because nothing was requested". Progress, diagnostics
(text form), `--help`, and the human analysis summary stay on **stderr**.

The closed stdout-emitting set, with each entry's default document:

| Command / flag | stdout document |
|---|---|
| `--version` / `-V` | One line: the base compiler id |
| `--build-info` | One line: the `boris-build-info` provenance document (#776) |
| `--timings` | `boris-timings` JSON report (appended after the run, including failed runs) |
| `plan` | Normalized publication declaration JSON |
| `standard-site plan` | Standard.site plan JSON |
| `standard-site records` | Standard.site records JSON |
| `standard-site verify` | Standard.site verify result JSON |
| `standard-site publish` | Standard.site publish evidence JSON |
| `standard-site smoke` | Standard.site smoke result JSON |
| `nostr plan` | Offline NIP-23 plan JSON |
| `nostr sign` | Signed-event bundle JSON |
| `nostr publish` | Publish report JSON |
| `recipe-scale` | Derived Cooklang scale-view JSON |
| `graph` | Mermaid (default) or Graphviz DOT render of the frozen graph |

Where a command defines `--out PATH`, that flag writes the same document to a
file instead of stdout; without `--out`, the document is stdout-only for that
command. `plan` is the exception: it always writes its single document to
stdout and rejects `--timings`, because its stdout is reserved for one JSON
document and no trailing timing report may be appended.

Everything not listed here — including `build`, `validate`, `check`, `impact`,
`watch`, `init`, `standard-site login|sessions|logout`, and all bare HTML/IR/
RAG/Context/llms/RSS/sitemap builds — leaves stdout empty. `check` and
`impact` without `--report` print the human or JSON analysis to **stderr**,
never stdout.

## Workspace containment

Without profile-driven HTML execution, every generated **output tree** — HTML (`--html-dir` / `--target`), IR
(`--out`), RAG (`--rag-dir`), context (`--context-dir`), and `llms.txt`
(`--llms-path`) — is confined to the **workspace**, defined as the process
current working directory. Profile-driven HTML execution instead confines
targets to the selected profile's parent directory and resolves its paths
there, even when invoked from a different CWD. A misconfigured build can never clobber an
arbitrary tree outside the project. Output paths are resolved lexically
against the cwd and checked with a **path-component boundary**: the resolved
absolute path must equal the workspace or be `workspace/` + more (so `dist`
never matches `distribution/…`). A violation fails with `WorkspaceEscape`
(exit 2, usage class) before any content is read or artifact is written.

The containment rule is uniform across every output tree. Absolute output
paths are accepted when they resolve inside the workspace; relative paths
(including `..` segments that stay inside the workspace) are equivalent
spellings of the same destination. There is no exporter-specific absolute-path
rule: IR `--out /abs/path` behaves exactly like HTML `--html-dir /abs/path`.
Because the check is lexical, a spelling that does not match the workspace's
canonical path is rejected even when the filesystem would resolve it to the
same place — e.g. on macOS, where `/tmp` is a symlink to `/private/tmp`, an
absolute output under `/tmp/…` is `WorkspaceEscape` while the same directory
spelled `/private/tmp/…` is accepted.

| Case | Result |
|------|--------|
| `--html-dir`, `--target`, `--out`, `--rag-dir`, `--context-dir`, `--llms-path` pointing outside cwd | `WorkspaceEscape`, exit 2 |
| Relative output paths inside cwd (`--out ir`, `--out ./ir`, `--out ../x/ir` where `../x` is under cwd) | accepted |
| Absolute output paths resolving inside cwd (any exporter, `--target name=/abs/…` included) | accepted |
| The workspace root itself as an output tree (`--html-dir .`, `--out .`) | `TargetOutputCollision`, exit 2 |
| Output tree equal to or nested under the content root (`--out content`) | `TargetOutputCollision`, exit 2 |
| Output tree equal to or nested under another target, a declared layout, or its parent | `TargetOutputCollision`, exit 2 |
| `--report PATH` / `--analysis-report` (single files) | not constrained; any path the process may write |
| `--input PATH` (content root) | not constrained; `--input` names the source tree, not an output |

Single-file report flags (`--report` on `build`/`validate`, and
`check`/`impact --report`) are deliberately outside containment: they write
one explicit file, never a tree, so an absolute path is accepted as-is.
`boris graph --out PATH` is the same shape: a single explicit render file, not
an output tree, so it is likewise accepted anywhere the process may write.
`--input` is likewise unconstrained: the compiler reads the content root but
never writes into it as an output tree (outputs that would land inside the
content root are `TargetOutputCollision`).

The same boundary and exit-2 mapping apply to `watch` (each watch target is
validated as an HTML target), and to the multi-target plan; the per-target
rules are specified in
[multi-target-isolated-output.md](multi-target-isolated-output.md).

## Machine-readable reports

Consumers should invoke:

```text
boris check --input CONTENT --format json --report REPORT.json
boris impact ID --input CONTENT --format json --report REPORT.json
```

`boris check` reports `unreferenced_page` and advisory findings
(`unlinked_page`, `flat_graph`, `zero_includes`, `zero_relations`,
`draft_page`, and — when `--as-of YYYY-MM-DD` and `--max-age-days N` are
supplied together — `stale_page`; see
[documentation-intelligence.md](documentation-intelligence.md) § Advisory
findings) without failing by default. `--as-of` accepts only a real Gregorian
UTC date `YYYY-MM-DD` (never reads the wall clock) and `--max-age-days`
accepts a non-negative integer; passing only one of the pair, or passing
`--fail-on-stale` without both, is a usage error (exit 2). CI that treats a
finding class as fatal may add its opt-in flag — `--fail-on-unreferenced`,
`--fail-on-unlinked`, `--fail-on-flat-graph`, `--fail-on-zero-includes`,
`--fail-on-zero-relations`, `--fail-on-draft`, or `--fail-on-stale`; each
policy and freshness flag is rejected for other commands, and `--fail-on-*`
flags do not change the report schema or bytes.

These reports use the versioned `boris-documentation-intelligence` schema
defined in [`documentation-intelligence.md`](documentation-intelligence.md).
The report is deterministic for the same content bytes, relative paths,
compiler version, and host filesystem semantics. Arrays are sorted; it contains
no timestamps, hostnames, absolute source identities, or random IDs.

The existing compiler export remains a separate, richer artifact contract:
`build --out DIR` writes IR `manifest.json`, `graph.json`, `completion.json`,
and `build-report.json` under the versioned [`ir-schema.md`](ir-schema.md)
contract. `build-report.json` is authoritative for compiler diagnostics and
source locations; `graph.json` is authoritative for frozen nodes and edges;
`completion.json` is the deterministic editor completion surface (entity ids,
relation kinds, parent targets, layout slots). Nova and other editor
integrations must consume these published contracts rather than
reimplementing frontmatter or graph resolution.

The HTML path has its own machine-readable diagnostics report: `boris build
--report PATH` and `boris validate --report PATH` write a deterministic JSON
report on both success and failure (`html-build-report-0.2.0` schema, same
diagnostic-object shape as the IR report). It covers every HTML-path
diagnostic class — parse/graph, component, include, wiki-link, asset,
link-audit, and layout/theme — and is the surface the preview server and
editor consume. `--report` is rejected on `watch` and on non-HTML build modes;
`--format` remains analysis-only. See
[`diagnostics.md`](diagnostics.md#html-path-machine-readable-report).

### `--report` per mode

`--report PATH` has two meanings, one per command family:

| Command | What `--report PATH` writes | Without `--report` |
|---|---|---|
| `check` / `impact` | The Documentation Intelligence analysis report (human or JSON per `--format`) | The same report prints to **stderr** |
| `build` / `validate` | The HTML-path diagnostics report (`html-build-report-0.2.0` JSON) | No report file; diagnostics stay on stderr as text |

On `build`/`validate` the file is additive: stderr text and exit codes are
unchanged with or without it. On `check`/`impact` the file replaces the
stderr print of the report. `--report` is rejected on `watch` and on non-HTML
build modes (IR/RAG/Context/llms/RSS/sitemap).

## Version query

`boris --version` (or `boris -V`) prints the compiler id and exits `0` without
reading content or writing artifacts, short-circuiting exactly like `--help`
(invalid trailing flags are ignored; the first of `--version`/`--help` seen
wins). The output is exactly one line on **stdout**:

```text
boris/2026.12.3
```

The id is `pipeline.compiler_id` (`src/pipeline.zig`): the base compiler id,
never suffixed. Artifacts record the base id, or a variant-suffixed id when
the corpus engages the Cooklang or semantic-relations stack — the IR
`manifest.json` (`compiler` field), the IR `build-report.json` (`compiler`
field, success and failure alike), and the editor `completion.json`
(`compiler_id` field) write e.g. `boris/2026.12.3` for a Markdown corpus and
`boris/2026.12.3+cooklang` for a Cooklang corpus. Scripts and CI can therefore
pin the compiler, and provenance checks must accept the base or a
`+`-suffixed artifact id:

```bash
# Pin: refuse to build with an unexpected compiler.
BORIS_VERSION="$(boris --version)"
[ "$BORIS_VERSION" = "boris/2026.12.3" ] || exit 2

# Verify an artifact set's provenance: the recorded id is the base id,
# possibly suffixed for variant corpora (e.g. boris/2026.12.3+cooklang).
ARTIFACT_ID="$(sed -n 's/.*"compiler": "\([^"]*\)".*/\1/p' .boris/manifest.json)"
case "$ARTIFACT_ID" in
  "$BORIS_VERSION" | "$BORIS_VERSION"+*) ;;  # base or variant-suffixed id
  *) echo "compiler mismatch: $ARTIFACT_ID" >&2; exit 2 ;;
esac
```

Treat all ids as opaque `name/version` text: compare them exactly rather than
substring-matching on the version portion, since suffixes are possible.

### Product version scheme

From `2026.11.0`, product releases use calendar versions `YYYY.M.PATCH`:

- `YYYY` is the four-digit year of the release date in UTC.
- `M` is the month of the release date in UTC, `1` through `12`, with no
  leading zero.
- `PATCH` is `0` for the first release of that month and increments for each
  later release in the same month.

December 2026 releases start at `2026.12.0` and increment through
`2026.12.1`, `2026.12.2`, and `2026.12.3`. The release tag is `v` plus the version
(`v2026.12.3`), the compiler id is `boris/` plus the version
(`boris/2026.12.3`), and `build.zig.zon`'s `.version`,
`pipeline.boris_version`, and the hosted runner's `runner_version` all carry
the bare version. Releases through `0.9.0` used `0.MINOR.PATCH`.

The version is semver-shaped on purpose: `build.zig.zon` requires a
`std.SemanticVersion` (three numeric components, no leading zeros, which is why
the month is unpadded), and semver-aware tools order `2026.11.0` after
`0.9.0`. The product version identifies **provenance and recency only**; it
makes no compatibility promise, and a month or patch step may include a
breaking CLI or output change, which the release notes name under
**Upgrade notes**. Compatibility is carried by the versioned contracts, which
keep their own semantic versions and change only by their own rules: IR
`schemaVersion` ([ir-schema.md](ir-schema.md)), report, evidence, and
completion formats, `watch_events_schema` ([watch-mode.md](watch-mode.md)),
and the [editor host](editor-host.md) schemas. Consumers that need
compatibility checks should check those fields rather than compare product
versions.

### Build info query (`--build-info`)

`boris --version` deliberately stays byte-stable across builds of the same
release, so it cannot distinguish two binaries compiled from different
commits (#776). `boris --build-info` is the additive provenance query: it
joins the `--help`/`--version` short-circuit family (invalid trailing flags
ignored; first flag seen wins; exits `0`, reads no content, writes no
artifacts) and prints exactly one JSON line on stdout:

```text
{"format": "boris-build-info", "schemaVersion": "1", "version": "boris/2026.12.3", "vcsRevision": "a8ef247"}
```

`vcsRevision` is an opaque token baked in at compile time by `build.zig`
(auto-detected from git, overridable with `-Dvcs-revision=…`; a dirty
worktree appends `.dirty`; tarball builds without git carry `""`). It never
alters the compiler id, exit codes, or any artifact schema. The HTML-path
`--report` document mirrors the same token as its additive `vcsRevision`
field ([diagnostics.md](diagnostics.md#html-path-machine-readable-report)).

**Provenance carriers and the IR decision (#781).** Three further surfaces
copy the same token verbatim (with the `""` sentinel when undetected), each
as an additive field that no upstream digest covers:

- complete-mode RAG `catalog_meta.json` — trailing `vcs_revision`
  ([rag-export.md](rag-export.md#catalog_metajson-complete-mode-only));
- `boris-recipe-scale` view envelopes — `vcsRevision` after `compiler`
  ([cooklang-compatibility.md](cooklang-compatibility.md));
- publication Proof Packs — `vcs_revision` between `target` and `inputs`,
  mirrored in `_boris/proof/index.html`
  ([publication-proof-pack.md](publication-proof-pack.md));

The **IR artifact set** (`manifest.json`, `graph.json`, `completion.json`,
`build-report.json`) deliberately does not carry it — decision recorded for
#781. IR bytes are pinned by path-stability, packaging-determinism, and
evidence-chain goldens that exist precisely to catch unintended drift; they
must stay byte-stable for the same content regardless of worktree state. A
commit-varying field inside that set would break those guarantees at every
commit. Attribution for an IR compile remains binary-level: pair a given IR
artifact set with `--build-info`, `--version`, or the HTML-path `--report`.
Reversing this decision would require redesigning what the evidence chain
hashes, not a schema-field addition.

## Timing report (`--timings`)

`--timings` is an opt-in, observation-only flag accepted alongside any command
or mode that runs a compiler phase. When present, Boris appends one
machine-readable JSON report to **stdout** after the run — including failed
runs, where the report shows the phases that completed. It never changes
stderr diagnostics, exit codes, published artifacts, or `--quiet` semantics:
the option is off unless requested, and the report is never a source of truth
for correctness.

`plan` is the one exception: it runs no compiler phase, and its stdout is
reserved for the single normalized declaration JSON document, so
`plan --timings` is rejected as a conflicting-options usage error (exit 2)
rather than corrupting the plan stream with trailing data.

The report uses the versioned `boris-timings` schema:

```json
{
  "format": "boris-timings",
  "schemaVersion": "1",
  "mode": "html",
  "phases": {
    "scan": 123456,
    "fingerprint": 234567,
    "dependency_expand": 34567,
    "render": 654321,
    "stage_commit": 45678,
    "evidence_state": 12345
  },
  "counters": {
    "page_reads": 4,
    "include_reads": 0,
    "hash_bytes": 39064,
    "link_resolutions": 7,
    "fast_path_hits": 0,
    "dirty_pages": 1,
    "cached_page_skips": 0,
    "output_reads": 4,
    "output_hashes": 3,
    "committed_files": 3,
    "staged_page_writes": 1,
    "unchanged_page_reuses": 0,
    "stage_renames": 3
  },
  "totalNs": 44142167
}
```

`phases` contains only phases that ran, in canonical order: `scan`, `parse`,
`graph_validate`, `dependency_resolve`, `fingerprint`, `dependency_expand`,
`render`, `heading_harvest`, `search`, `link_audit`, `inventory`,
`stage_commit`, `evidence_state`, `checks`, `claims`, `touches`, `proof_pack`.
IR, RAG, context, llms, and RSS modes stop at the compiler-core phases; the HTML
publication phases are recorded on the HTML path. `dependency_expand` runs in
every incremental HTML build to attribute reverse-dependency expansion
(including builds where no pages are dirty); non-incremental and non-HTML builds
omit it. `stage_commit` runs when HTML target publication commits its staged
tree into the target output directory; validation-only, non-HTML, and
pre-commit-failed builds omit it. `evidence_state` measures publication
evidence-reuse state validation (before evidence derivation, unless
`--refresh-evidence` is set) and post-derivation evidence-state recording (on
incremental builds), not evidence derivation itself; it may aggregate those
disjoint pre-derivation and post-derivation spans. Validation-only, non-HTML,
pre-commit-failed, and non-incremental `--refresh-evidence` builds omit
`evidence_state`. When publication-evidence reuse succeeds, `checks`, `claims`,
`touches`, and `proof_pack` do not run and **must be absent** from `phases` —
never emitted as zero-duration or synthetic entries. Durations and `totalNs` are
integer nanoseconds from the monotonic clock, so the shape and key order are
deterministic even though wall times vary between runs.

`counters` always appears with every key in canonical order:

- `page_reads`: every page-source file read across compilation and fallback
  paths; normal single-pass HTML, IR, RAG, context, and `llms.txt` runs reuse
  the already-read page bytes and record one read per discovered page.
- `include_reads`: transitive include file reads (each unique fragment counted
  once per build via memoization).
- `hash_bytes`: payload bytes fed into page fingerprints.
- `link_resolutions`: local references resolved by the output link audit.
- `fast_path_hits`: aggregate fast-path hits covering heading-harvest cache-key
  hits, pre-expansion fingerprint freshness hits, and link-audit references
  resolved in caller-owned scratch. Because this mixes multiple fast paths and
  counts pre-expansion freshness hits before reverse-dependency cascade, it
  **must not** be interpreted as a dirty-page or final cached-page count.
- `dirty_pages`: HTML publication pages marked dirty and sent to render after
  fingerprinting and any incremental reverse-dependency expansion (`0` in
  validation-only and non-HTML runs).
- `cached_page_skips`: HTML publication pages whose HTML render was skipped
  because their cached output remained fresh after fingerprinting and
  reverse-dependency expansion (`0` in validation-only and non-HTML runs).
- `output_reads`: completed reads of generated, staged, or committed target-tree
  output and cache/ownership files across HTML publication and verification
  (prior sitemap/Standard.site ownership markers, incremental cache metadata,
  freshness digest verification, incremental cache manifest hashing, rendered
  search indexing, output link audit, artifact inventory collection, committed
  inventory prior-ownership lookups, evidence-reuse state load and verification,
  publication checks/claims/touches/proof-pack input reads, Proof Pack staged
  pair byte verification, and evidence-state recording).
- `output_hashes`: SHA-256 hashes computed over generated, staged, or committed
  output files across those passes (freshness digest verification, incremental
  cache manifest hashing, artifact inventory collection, evidence-reuse
  verification, publication checks/claims/touches/proof-pack input hashing,
  generated Proof Pack JSON digest, and evidence-state recording).
- `committed_files`: staged files committed into the target output directory by
  the staged payload transaction (including the deferred artifact inventory).
- `staged_page_writes`: dirty HTML pages actually written into the target
  staging directory during `render` (`0` in validation-only, non-HTML, and
  fully cached/reused builds).
- `unchanged_page_reuses`: dirty HTML pages that were re-rendered, matched
  their already-verified live target file by exact length and SHA-256, and
  skipped staging and commit (`0` on cold builds, shared-include edits that
  change every page, validation-only runs, and non-HTML runs).
- `stage_renames`: filesystem rename operations executed to stage and commit
  the target payload transaction — covering intra-stage atomic replaces of
  staged files plus commit-time file or whole-tree directory renames into the
  live target (excluding cross-device copy fallbacks and post-commit evidence
  reports).

**Schema versioning decision (`schemaVersion: "1"`):** Adding
`dependency_expand` between `fingerprint` and `render` and `stage_commit` and
`evidence_state` between `inventory` and `checks` in `phases` (each emitted only
when that phase runs, preserving the relative order of all existing phase keys)
and appending
`dirty_pages`, `cached_page_skips`, `output_reads`, `output_hashes`,
`committed_files`, `staged_page_writes`, `unchanged_page_reuses`, and
`stage_renames` after `fast_path_hits` in `counters` (preserving the exact
prefix and relative order of all existing counter keys) is strictly additive
under the [Compatibility rule](#compatibility-rule). Every existing key keeps
its name, type, relative order, and semantics (including `fast_path_hits`), so
`boris-timings` retains `schemaVersion` `"1"` without breaking existing
consumers.

## RSS mode

`--rss` and `--rss-path PATH` select the deterministic RSS-only projection.
It requires `--site-url`, `--rss-title`, and `--rss-description`; `--rss-limit`
is 1–500 (default 20). RSS is incompatible with every other build projection,
`validate`, `check`, and `impact`. The feed uses no HTML layout, so the HTML
layout/theme/target selectors are conflicts as well; a single offending
companion is named as the pair (e.g. `--rss conflicts with --html-layout`),
while several offenders keep the generic `conflicting options` form. See the
normative [RSS 2.0 contract](rss-2.0.md).

## Nostr NIP-23 publication

Three subcommands publish documentation pages as NIP-23 long-form-content
events. The secret and the network are never mixed: `nostr sign` is the only
command that reads a key (once, from stdin), and `nostr publish` is the only
command that contacts a relay. A bare `boris build` never needs a key, a
relay, or the network.

```text
boris nostr plan --profile PATH
boris nostr sign --plan PLAN.json --key-stdin [--out BUNDLE.json] [--prior PRIOR.json] [--created-at N]
boris nostr publish --plan PLAN.json --bundle BUNDLE.json [--out REPORT.json]
boris nostr sign --auth-session --plan PLAN.json --bundle BUNDLE.json --key-stdin [--report-out REPORT.json]
```

| Command | Key | Network | Writes by default |
|---------|-----|---------|-------------------|
| `nostr plan` | never | never | Plan JSON on stdout |
| `nostr sign` | once, from stdin | never | Bundle JSON on stdout or `--out PATH` |
| `nostr publish` | never | the plan's relays | Report JSON on stdout or `--out PATH` |
| `nostr sign --auth-session` | once, from stdin, after child ready | supervisor never; keyless child only | Child report on stdout or `--report-out PATH` |

Session mode is a separate explicit mode, currently macOS-only. It requires
an opt-in schema-2 plan and its already-signed schema-2 bundle, and rejects
`--prior`, `--created-at`, and bundle `--out`. A direct opt-in `nostr publish`
without the private live session refuses with exit 2 before opening sockets.
Unsupported platforms refuse session mode, never approximate descriptor
custody. `--auth-pipes 3,4` is a private launcher control, not a signer plugin
or public helper-command interface. The child gets `/dev/null` stdin.
Cancellation/channel loss is exit 3, not a fabricated publish report. See
the [approved boundary and implementation notes](nostr-publication.md#approved-nip-42-boundary-phase-1-1002)
for proactive-only compatibility and scoped macOS process-test evidence.
Malformed/overlong key input, invalid secret scalars and wrong identity are
content refusals (exit 1) before `begin`, with no report or relay connection.

`nostr sign` options: `--plan PATH` (required), `--key-stdin` (required; the
key is 64 hex digits or a NIP-19 `nsec`, read once and zeroed best-effort —
never from argv, profile, environment, or diagnostics), `--out PATH` (bundle
output path; default stdout), `--prior PATH` (prior signed bundle for the
same `(kind, pubkey, d)` address, to reuse unchanged evidence and enforce
strict `created_at` update ordering), and `--created-at N` (explicit unix
seconds; test/recovery only). `nostr publish` options: `--plan PATH`
(required), `--bundle PATH` (required; verified against the plan before
anything is sent), and `--out PATH` (report output path; default stdout).

Exit codes: `0` success (`nostr sign` wrote a bundle; `nostr publish`
wrote a report — the publish verdict lives in the report, not the code,
even when relays emit `ENOSTRRELAY`); `1` content failure, including
`ENOSTRSIGN` refusals and `ENOSTRTIME` ordering violations (no bundle or
report is written); `2` usage error (missing `--plan`/`--key-stdin`/
`--bundle`, an invalid `--created-at`, relay configuration refused by the
strict profile parser, or a plan/bundle over the size bound); `3` I/O or
system failure. See the normative
[`nostr-publication` contract](nostr-publication.md) for the plan, signed
bundle, and report artifacts, the `created_at` update-ordering rules, and
the hostile mock-relay conformance matrix.

## Proof verify (`boris proof verify`)

`boris proof verify [--html-dir DIR] [--max-errors N] [--max-warnings N] [--block-code CODE]... [--quiet]`
is the #840 enforcement surface: it reads the committed publication-check
report at `DIR/_boris/proof/checks.json` (`DIR` defaults to `dist`) and
applies an explicit severity policy. The report is target-bound — the
command verifies against the target name the committed bytes declare.

- `--max-errors N` (default `0`): more than `N` error findings fail.
- `--max-warnings N` (default unlimited): more than `N` warning findings
  fail; warnings are always counted and reported. Tightening to `0` is
  explicit operator intent.
- `--block-code CODE` (repeatable): any finding with that code fails the
  verification regardless of severity or count.

`incomplete` check verdicts and not-applicable checks are always reported
(never silent, never conflated with errors). The command mutates nothing.

Exit codes: `0` when the policy passes; `1` when findings exceed the
configured caps or a blocked code is present; `2` for usage errors; `3`
when the proof report is missing or unparsable — missing evidence never
passes (fail-closed). `--quiet` suppresses the report but a nonzero exit
still names the breached policy.

## HTML sitemap flags

`--sitemap` adds `sitemap.xml` to a single HTML target.
`--sitemap-path PATH` implies sitemap publication and selects another
target-root-relative file. Both require the reusable `--site-url` HTTP(S) base.
Sitemap flags are valid for `build` and `validate` on one selected HTML target.
They are invalid with non-HTML projections, `check`, `impact`, or an ambiguous
multi-target configuration. `--site-url` without RSS or sitemap selection is
also a usage error. Validation renders sitemap bytes in memory and discards
them; only `build` publishes the file. See the normative
[XML sitemap contract](xml-sitemap.md).

## Static passthrough flag (`--static-dir`)

`--static-dir DIR` copies a project-relative directory of site-owned static
files byte-identically into the root of the selected HTML target and declares
each file as a `static-file` record in the target's artifact inventory
(#804). It is an HTML-target option valid for `build`, `validate`, and
`watch`, and is rejected with IR, RAG, Context, llms.txt, RSS, `check`, and
`impact`, and with an explicit multi-target configuration (same rules as the
sitemap flags). A missing directory, symlinks, unsafe paths, and collisions
with compiler-owned outputs fail loudly with exit 2 before publication; see
the normative [HTML output contract](html-output.md#static-passthrough-directory---static-dir-804).
The declared-profile equivalent is the per-target `static.dir` field
([publication profile](publication-profile.md)).

## Serialization profile (`--target-profile`)

`--target-profile NAME=PROFILE` selects the output profile for one
HTML target (`NAME` must match a `--target` or the synthetic `default`;
repeatable). `PROFILE` is `html` (default, byte-identical to pre-profile
output), `xhtml` (XML-compatible serialization of the same normalized
document), or `html4-strict` (a checked whole-document compatibility target;
see [HTML 4.01 Strict](html4-strict.md)).


An XHTML *document* is a layout concern: the layout template emits the XML
declaration + `<html xmlns="http://www.w3.org/1999/xhtml">` and the page-body
slot receives the XHTML fragment. The profile fails closed — verbatim raw
HTML in content is a hard build error on an XHTML target
(`error.RawHtmlNotXmlWellFormed`, surfaced with page/offset context in the
diagnostics surface); the same bytes render fine under `html`. Flipping a
target to XHTML requires a raw-HTML sweep of its content first. See the
[multi-target contract](multi-target-isolated-output.md) and
[Oliver renderer contract](oliver-renderer.md).


`--target-profile` implies HTML mode, is valid for `build` and `validate`
(the no-publication HTML path renders with the selected profile in memory),
and is rejected by non-HTML projections, `check`, and `impact`.

## Hosted publication location flags

`--pages-base-url URL`, `--pages-origin URL`, and `--pages-base-path PATH`
select one normalized GitHub Pages identity for HTML, RSS, or `llms.txt`
output. All three are required together; `PATH` may be explicitly empty for a
root site or custom domain. The parser applies the same shape, origin, and
base-path checks as the publication profile. The flags are accepted by
`validate` for HTML preflight and rejected with IR, RAG, Context, `check`, and
`impact`, whose current artifacts have no applicable public URL field.

When selected, the identity is execution configuration, not a deployment claim.
Applicable generated URLs are checked locally and a mismatch fails the
publication with `EPUBLICATIONLOCATION`; no post-deploy HTTP request is made.

## Compatibility rule

Adding a flag or report field is additive only when it preserves existing
command routing, exit behavior, key order, and deterministic sorting. Changing
the meaning of a command, exit code, report field, or path policy requires an
amended contract and a versioned schema change.
