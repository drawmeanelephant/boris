# HTML output contract (default CLI — milestone 9 + P2/P3 + Feature 2)

**Status:** default product CLI surface / test-driven  
Bare `boris` builds an HTML site under `dist/`. JSON IR remains available via
`--out` / `--no-rag`. Optional RAG is unchanged (`--rag` / `--rag-dir`).

Coordinator phases (discover, parse, graph freeze, fingerprint, dirty-set) are
**sequential**. Independent HTML page render/publish may use bounded workers
when `--jobs N` is set — see [parallel-rendering.md](parallel-rendering.md).

This document is **normative for the HTML path** implemented in
`src/compile.zig` and `src/assemble.zig`. Claims below distinguish **mechanically
tested** behavior from **platform-qualified** publication notes.
The opt-in whole-document HTML 4.01 Strict compatibility target has additional
validation and changed chrome; see [html4-strict.md](html4-strict.md).

---

## Scope

| In scope | Out of scope |
|----------|--------------|
| Layout load + closed plan (`{{content}}` + optional slots / `asset-url`) | Process-RSS guarantees |
| Whiteboard per-page arena lifecycle | Generic component HTML / MDX |
| Ordered body stream: pre-render link/image rewrites + Oliver(markdown) + Aside HTML | Mega-string assembly |
| Three-write layout splice | Cross-volume atomic rename claims |
| Temp-file publish via Zig 0.17 Atomic API | Full YAML frontmatter / MDX |
| PageDb durable metadata only | Multi-OS CI atomicity matrix for every FS |
| Fixture goldens under `test/fixtures/html/` | |
| Bare `boris` default → `dist/` (Feature 2) | |

Modules:

- `src/compile.zig` — site loop, PageDb promote, Whiteboard, Oliver render
- `src/assemble.zig` — closed layout plan, zero-copy splice, Atomic publish
- `src/theme.zig` — theme root, asset inventory/copy, collision checks (F9.1)
- `src/static_files.zig` — static passthrough directory discovery, collision
  checks, staged copy, and stale-file scrub (#804)
- `src/artifact_inventory.zig` — deterministic target-owned payload inventory
- `themes/boris/layouts/main.html` — default managed theme template (exactly
  one `{{content}}`); its copied stylesheet is emitted as
  `assets/css/boris.css`
- `src/render.zig` — the Oliver seam: in-process markdown → HTML (see
  [oliver-renderer.md](oliver-renderer.md))
- `src/cache.zig` / `src/dependency.zig` — fingerprints and indexes (P2)
- `src/watch.zig` — opt-in watch loop (P3.2)
- `src/target.zig` — multi-target isolation (P3.3)
- `src/sitemap.zig` — optional staged XML Sitemap Protocol projection

Theme/layout vocabulary detail: [templating-and-themes.md](templating-and-themes.md).
The same staged target transaction publishes the first-slice payload inventory;
see [publication-artifacts.md](publication-artifacts.md).

CLI entry: bare `boris` (default), or `--html` / `--html-dir` / `--target`
(and related flags). Library API: `compile.compileHtmlSite` (and multi-target
helpers). Related contracts: [parallel-rendering.md](parallel-rendering.md),
[watch-mode.md](watch-mode.md),
[multi-target-isolated-output.md](multi-target-isolated-output.md).

## Table presentation

The shared HTML-body publication path places each complete table inside
`div.table-viewport` after Oliver and components have rendered. The original
table, rows, cells, alignment attributes and authored bytes remain unchanged.
The existing HTML scanner skips comments, quoted attributes and raw-text
elements, so documented or scripted `<table>` strings are not annotated.
Malformed or unbalanced table markup is left unchanged rather than repaired.
The Oliver render API and semantic plain-text projection are unchanged.

HTML and XHTML use a focusable, named region:
`<div class="table-viewport" tabindex="0" role="region" aria-label="Table data">`.
HTML 4.01 Strict uses an ordinary `div` containing
`<p class="table-entry"><a tabindex="0">Table data. Scroll horizontally when needed.</a></p>`.
That anchor is a keyboard entry, not a fake hyperlink; it has no `href`,
generated identifier, script or unsupported Strict attribute.

Every table, including one that fits, has one keyboard entry. This is the
explicit accessibility tradeoff for engines without automatic focus on
overflowing containers. Catalog CSS scrolls the outer container and retains
the native inner table grid; print hides the Strict entry and wraps data
without clipping columns. The Strict entry text is compiler chrome excluded
from rendered search. Custom themes can style these same class hooks.
The cache discriminator is bumped so earlier unwrapped bodies cannot be reused.

## Hosted publication locations

HTML remains target-relative by default: navigation, theme assets, and
content-local assets are emitted relative to the page that carries them. A
hosted build may supply the normalized Pages identity
`{base_url, origin, base_path, site_kind}` through `--pages-base-url`,
`--pages-origin`, and `--pages-base-path`. The pre-commit output gate then
requires that:

- a root-relative local URL includes the declared `base_path` for a project
  site and is stripped back to a target-relative route before manifest checking;
- same-origin absolute URLs and Boris-owned canonical/public metadata use the
  declared origin and base path, except that an ordinary hyperlink to a
  same-origin absolute URL outside a project site's `base_path` (a sibling
  project site such as `https://owner.github.io/oliver/` from `/boris/`) is an
  external link; root-relative URLs and public metadata stay strict;
- the first effective `<base href>` is validated against the declared location
  and becomes the resolution base for later relative, query-only,
  fragment-only, and empty-reference URLs; when those latter references use a
  base that names another document, the audit checks that document route and,
  when the route is a rendered `.html` page, its fragment against that page's
  rendered ids (`EFRAGMENTMISSING`, warning only). The `<base>` element itself
  is context, not an artifact that must exist in the output manifest;
- recognized document-location metadata is limited to canonical links,
  `og:url`, `twitter:url`, and `meta name="url"`; `itemprop="url"` is not
  classified without microdata context because it may describe a nested entity;
- unrelated external links remain external links and are not rewritten; and
- a mismatch emits `EPUBLICATIONLOCATION` and prevents target replacement.

This validates generated bytes in the local target transaction. It does not
fetch the deployed Pages site or claim post-deploy HTTP/browser success.

---

## Memory model

### PageDb (long-lived)

Long-lived retain arena holds **narrowly promoted** metadata only, for example:

- `entity_id`, `source_path`, `output_path`
- `title`, `parent`, `status`, `tags`
- `body_offset` (integer, not a live buffer)
- graph role fields when populated by other paths

**Forbidden on PageDb:** any raw slice into a source buffer, parser view,
Oliver-rendered HTML, buffered writer storage, or Whiteboard allocation.

Promotion duplicates strings into the retain arena **before** the source buffer
is freed (or before Whiteboard `free_all`).

### Whiteboard (document-local)

For each page:

1. Document-local `std.heap.ArenaAllocator` (“Whiteboard”).
2. Read source, parse frontmatter, tokenize body segments (markdown + Aside),
   render through Oliver (`src/render.zig`) / `aside.renderHtml` — all transient
   bytes live on the Whiteboard.
3. Assemble/publish while slices remain valid.
4. `arena.reset(.free_all)` after every page on **success and error** paths.

### Reset ordering (hard invariant)

Reset only after **all** of:

1. Oliver has returned;
2. all buffered writes are flushed;
3. temporary output has been closed/finalized;
4. publication attempt has finished (success or failure cleanup);
5. no caller-owned object retains a Whiteboard slice.

`assemble.writePage` returns only after flush + `Atomic.replace` (or failure
cleanup). `compile` runs `free_all` in a per-page `defer` **after** that return.

### What is tested vs not claimed

| Tested | Not claimed |
|--------|-------------|
| Whiteboard `queryCapacity() == 0` after `free_all` in unit/harness loops | Process RSS stays flat under all OS allocators |
| PageDb strings remain valid after each page `free_all` | No fragmentation outside the arena (GPA, libc) |
| Hold-until-flush sink: invalidate-before-flush fails; flush-then-reset succeeds | Kernel page-cache alone proves flush ordering |

---

## Layout

1. Template (e.g. `themes/boris/layouts/main.html`) is scanned once for **known** markers.
   Load layout once at startup into **long-lived** ownership.
2. **Required marker:** exactly one `{{content}}` (page body: Oliver + Aside HTML).
3. **Optional slot markers** (each at most once; full vocabulary in
   `templating-and-themes.md` §3.1):

   | Marker | Value |
   |--------|--------|
   | `{{nav}}` | Site forest (root Trunks id-ascending, recursively nested children id-ascending; draft-rooted subtrees pruned). Accepts optional single-space-separated arguments `depth=N` (N ≥ 1, capping rendered levels with level 1 = root Trunks) and/or `scope=section` (rendering only the owning root Trunk and its non-draft subtree), in either order; plain `{{nav}}` stays unbounded site-wide. All spellings are one slot under the at-most-once rule. |
   | `{{breadcrumb}}` | Parent chain root → current page (inclusive) |
   | `{{title}}` | Page title, or entity id when title is absent (HTML-escaped text) |
   | `{{toc}}` | In-page outline from **this page’s** body headings (h1–h3 with `id`) |
   | `{{children}}` | Direct frozen children of the current page (or empty) |
   | `{{metadata}}` | Status / tags fragment; unset fields omitted |
   | `{{tags}}` | Per-tag `<ul class="page-tags">` list from closed frontmatter (or empty) |
   | `{{parent}}` | Resolved direct-parent link from the frozen graph (or empty on Trunks) |
   | `{{relations}}` | Outgoing validated semantic relations (or empty) |
   | `{{backlinks}}` | Incoming relations derived from the validated set (or empty) |
   | `{{footer}}` | Theme `footer.html` contents, or empty when the theme has none |
   | `{{head}}` | Compiler-owned Standard.site/Nostr fragments plus opt-in [canonical/social metadata and RSS autodiscovery](head-metadata.md) |

   The `{{asset-url PATH}}` helper is **repeatable** — it may appear more
   than once (up to 16 occurrences per layout; total layout segments ≤ 32;
   beyond either bound the layout fails to load with
   `LayoutTooManyAssetUrls` / `LayoutTooManySegments`) and is not subject
   to the at-most-once slot rule. The `{{page-status}}` token is likewise
   **repeatable** (each occurrence is one segment; no separate bound) and
   emits the closed `status` name — `draft`, `published`, or `archived` —
   or the empty string, attribute-safe by construction
   (`templating-and-themes.md` §3.3).

4. Missing `{{content}}` → hard error **before** content compilation.
5. Duplicate of any slot marker → hard error **before** content compilation.
6. Unknown `{{…}}` token → hard error **before** content compilation (fail loud).
7. Split into an ordered list of **static** slices and **slot** placeholders
   (`assemble.Layout`), all views into the long-lived layout buffer.
8. Final assembly streams sequential writes only: static segments and per-page
   slot fragments (content, and any of nav/breadcrumb/title/toc/children/
   metadata/tags/parent/relations/backlinks/footer present in the layout), one
   status token per `{{page-status}}` occurrence, plus one URL
   per `asset-url` occurrence. **No** full-page mega-string concatenation in
   the product assembly path.

### Graph gate (HTML path)

Before any page render, the HTML path:

1. Maps promoted PageDb metadata to graph nodes (views into retain-owned strings).
2. Runs the same `graph.validate` rules as IR/RAG (`EPARENT*`, duplicates, cycles).
3. On any error diagnostic: **do not** publish HTML pages; exit **1** (content).
4. On success: freeze the graph, build navigation indices (`breadcrumb` and
   `children` only — HTML compilation does not materialize unused IR
   `siblings` arrays), and use the frozen snapshot for
   `{{nav}}` / `{{breadcrumb}}` / `{{children}}` / `{{parent}}` (and
   fingerprint material when graph chrome is present).

### Status gating on the default HTML target (#738)

`status` is a document fact; each projection owns its eligibility rule. On the
default HTML target a `status: draft` page is **emitted but not advertised**:

| Surface | Draft behavior |
|---------|----------------|
| Page HTML at its normal route | **Emitted.** A draft is unlisted, not absent: wiki-links and Markdown links to it keep resolving, and the output link audit keeps auditing the complete output set. |
| `{{nav}}` | **Pruned**, including the whole subtree below a drafted page (no re-rooting; publish the trunk to re-advertise its section). An all-draft forest still emits the empty `<nav>` wrapper shape. |
| `{{children}}` | Direct draft children are **omitted**; an all-draft child list emits the empty fragment. |
| `{{breadcrumb}}` | Unchanged — per-page context, not advertising; a drafted ancestor stays a crumb. |
| `{{parent}}` | Unchanged — same rule as `{{breadcrumb}}`; a drafted direct parent still emits its link. |
| Search index / sitemap / RSS | Excluded (same rule as before this section existed). The publication-checks report applies the same eligibility rule: an emitted draft is not a `rendered-search` check subject, so its absence from the index cannot fail that check (#752; inventory records the fact as `"advertised": false`). |
| `{{metadata}}` on the drafted page itself | Unchanged (own-page context). |
| `archived` | Treated exactly like published on the HTML target, consistent with Standard.site and Nostr eligibility. |
| IR (`graph.json`) / RAG | Keep every validated page regardless of status; they are source-derived corpora, not publication advertisements. |

The frozen graph is unchanged by status gating: drafts remain graph nodes,
`graph.json` keeps its shape, and no `schemaVersion` bump occurs.

### Site nav HTML (normative shape)

When `{{nav}}` is present, emit a deterministic rooted forest (no hash-map order):
draft-rooted subtrees are pruned per [status gating](#status-gating-on-the-default-html-target-738).

- With the plain `{{nav}}` spelling the forest is site-wide and unbounded:
  every level of every non-draft Trunk subtree renders.
- With `{{nav depth=N}}` (N ≥ 1, ASCII digits), exactly the first `N` levels
  render (level 1 = root Trunks); deeper nodes and their nested lists are
  omitted from every page's nav, while every page still builds at its route.
- With `{{nav scope=section}}`, only the current page's owning root Trunk
  (`nav[current_index].breadcrumb[0]`) and its non-draft subtree render. If
  that owning root Trunk is drafted, both the Trunk and every Satellite below
  it emit the empty wrapper shape with no re-rooting (HTML emits
  `<nav class="site-nav" aria-label="Site">\n<ul>\n</ul>\n</nav>`;
  `html4_strict` emits `<div class="site-nav">\n</div>` with no empty `<ul>`).
- `scope=section` and `depth=N` compose in either order
  (`{{nav scope=section depth=2}}` and `{{nav depth=2 scope=section}}` emit
  byte-identical output), capping the owning root Trunk's subtree at `N`
  levels.
- Ordering, DOM/CSS classes, ARIA attributes, escaping, relative-href rules,
  draft pruning, and `html4_strict` wrapper rules are identical across all
  spellings. Plain `{{nav}}` and `{{nav depth=N}}` are preserved byte-for-byte;
  a single-Trunk site emits identical nav bytes under site and section scopes,
  and a depth beyond tree height renders byte-identical output to the
  unbounded form of the same scope.
- Malformed, duplicate, unknown, or whitespace-padded arguments (`depth=0`,
  non-numeric, `scope=site`, duplicate `depth=` or `scope=`, extra tokens)
  fail layout load with `ELAYOUTNAVDEPTH`; any two nav-form tokens are the
  duplicate-slot error (`ELAYOUTDUPLICATEMARKER`).

**Scaling boundary and migration (#1210):**

- Plain `{{nav}}` repeats every advertised page on every page (`O(N²)` total
  HTML bytes across `N` pages). On multi-section sites, switching a layout
  from `{{nav}}` to `{{nav scope=section}}` (or `{{nav scope=section depth=N}}`)
  bounds per-page nav bytes to the owning root Trunk's subtree (`O(S)` per
  page, `O(N)` total across bounded sections) with no CSS, ARIA, or
  frontmatter changes.
- A single root Trunk with `N − 1` direct Satellites still has section size
  `N` under `{{nav scope=section}}` (and level-2 breadth `N − 1` under
  `{{nav depth=2}}`). Flat star topologies should split content into multiple
  section Trunks or use `{{breadcrumb}}` + `{{children}}` (or `{{parent}}`)
  instead of `{{nav}}`.
- Shipped catalog themes keep plain `{{nav}}` by default; adopting
  `scope=section` is an explicit layout opt-in.

```html
<nav class="site-nav" aria-label="Site">
  <ul>
    <li class="site-nav__trunk[ is-current]"><a href="REL">TITLE</a>
      <ul>
        <li class="site-nav__satellite[ is-current| is-ancestor]"><a href="REL">TITLE</a>
          <ul>… recursively nested children …</ul>
        </li>
      </ul>
    </li>
  </ul>
</nav>
```

- `REL` is a **site-relative path from the current page’s output path** to the
  target (e.g. from `guides/x.html` to `index.html` → `../index.html`). Never
  a leading-`/` site-absolute path.
- Titles (and link text) are HTML-escaped (`& < > "`).
- `is-current` marks the `li` for the page being rendered; the current link may
  use `aria-current="page"`.
- The named `nav` landmark and nested `ul` / `li` structure are part of the
  emitted HTML contract; every direct child list is nested inside its owning
  page list item. `is-ancestor` marks the current page's validated ancestors.

When `{{breadcrumb}}` is present:

```html
<nav class="breadcrumb" aria-label="Breadcrumb">
  <ol>
    <li><a href="REL">TITLE</a></li>
    <li aria-current="page">TITLE</li>
  </ol>
</nav>
```

Last crumb is the current page (unlinked text). Earlier crumbs are links.

### Direct-children HTML (normative shape)

When `{{children}}` is present, Boris emits only the current frozen node's
**direct** children, in canonical entity-id ascending order (draft direct
children omitted; see [status gating](#status-gating-on-the-default-html-target-738)):

```html
<nav class="page-children" aria-label="Children">
  <ul>
    <li><a href="REL">TITLE</a></li>
  </ul>
</nav>
```

- `REL` uses the same page-relative output-path behavior as `{{nav}}`; it is
  never a leading-`/` site-absolute path.
- `TITLE` is the child title when set, otherwise its entity id. Link text and
  `href` are HTML-escaped.
- A page with no direct children emits the empty fragment (no wrapper).
- The non-empty fragment is a named `nav` landmark containing one unordered
  list; each child is a list item containing its link.
- This slot does not create virtual pages, recursive graph navigation,
  filtering, pagination, queries, or runtime behavior. `{{nav}}` semantics are
  unchanged.

### Direct-parent HTML (normative shape, #1007)

When `{{parent}}` is present, Boris emits a link to the current frozen node's
**direct** parent only — not the whole breadcrumb chain:

```html
<nav class="page-parent" aria-label="Parent"><a href="REL">TITLE</a></nav>
```

- `REL` uses the same page-relative output-path behavior as `{{nav}}`; it is
  never a leading-`/` site-absolute path.
- `TITLE` is the parent title when set, otherwise its entity id. Link text and
  `href` are HTML-escaped.
- A Trunk page (no parent) emits the empty fragment — no wrapper.
- Under `html4_strict` the same fragment renders as
  `<div class="page-parent"><a href="REL">TITLE</a></div>` (no `nav`/`aria`).
- The raw parent id still appears in `{{metadata}}`; this slot is additive.
  The `nav` / `div` element is compiler chrome for rendered search
  ([rendered-search.md](rendered-search.md)).

### Per-tag list HTML (normative shape, #1007)

When `{{tags}}` is present, Boris emits one list item per closed `tags`
frontmatter entry, in declared order:

```html
<ul class="page-tags">
<li>TAG</li>
</ul>
```

- `TAG` text is HTML-escaped; the shape is identical under `html4_strict`.
- A page with no tags emits the empty fragment — no empty `<ul>` is produced.
- The list is fed from frontmatter, never parsed out of the `{{metadata}}`
  `<dl>`; it is compiler chrome for rendered search
  ([rendered-search.md](rendered-search.md)).

### Incremental fingerprints and graph chrome

When the layout contains `{{nav}}`, `{{breadcrumb}}`, `{{title}}`,
`{{children}}`, or `{{parent}}`, each such page fingerprint includes a
**site nav material** digest derived from the frozen ordered list of
`(id, title, parent, role, status)` for
every page: the raw material is hashed once per build, and each page
fingerprint folds in that fixed-size SHA-256 digest rather than rehashing the
per-page-count material. This conservative shared material keeps title, output-path, parent,
and direct-child changes correct across incremental builds; a title or parent
change on any page dirties every page using graph chrome. The status field is
load-bearing: flipping a page between `draft` and published-equivalent states
changes what `{{nav}}`/`{{children}}` render and must dirty chrome pages.
The shared page and heading digest includes the Oliver revision. Changing it
forces one cold render and heading harvest without changing either file format.
Layouts without graph chrome also include page-local fingerprint inputs
(source, includes, selected layout path + digest, entity id, target identity,
the optional documentation-link resolution digest, and optional theme digest).
Selected layout bytes and per-layout theme material (footer plus referenced
theme assets) are hashed once per build per distinct selected layout and mixed into per-page
fingerprints as fixed-size, domain-separated SHA-256 digests
(`boris-const:layout` and `boris-const:theme`) instead of rehashing the full
layout and theme payloads on every page.

Resolved inline Markdown links to discovered pages are also recorded as
render-only cache dependencies. For every rewrite candidate, Boris records
canonical source-path-keyed resolution material: missing, or the matched page's
output path. When a page has at least one candidate, the compiler hashes that
variable-length material once into a fixed-size, domain-separated digest and
reuses the digest in the referrer fingerprint and heading-harvest key
composition. A target page source-path or output-path change, a
source-path/entity identity swap, or disappearance of a previously linked
source path therefore dirties its HTML referrers, including when the current
graph no longer carries the old reverse edge. These cache dependencies and
fingerprint materials are not published as IR or RAG semantic edges.

### Incremental cache freshness (output digest)

On `--incremental`, a page is **reused** only when all of the following hold:

1. Prior `dist/.boris-cache/manifest.json` parses and its `format_version`
   equals the fingerprint discriminator (`boris-cache-v7-doclink-resolution`,
   which folds the optional fixed-size documentation-link resolution digest
   alongside the shared per-page content digest and the once-per-build constant
   layout/theme digests).
2. A manifest entry matches the page’s `entity_id`, `output_path`, effective
   `selected_layout`, and current **input** fingerprint (source / includes /
   selected layout path + digest / target / nav digest / documentation-link
   resolution digest / theme digest).
3. The on-disk HTML file exists and is non-empty.
4. The file’s **SHA-256** (lowercase hex) equals the entry’s `output_digest`.

`output_size` is recorded as a **cheap prefilter** only.
On unchanged builds the publication-evidence chain may additionally be reused
without re-derivation under its own digest gate; see
[publication-checks](publication-checks.md#incremental-evidence-reuse).
`--refresh-evidence` forces full re-derivation. Same-length
corruption of published HTML must still fail the digest check and force a
re-render. Older manifests with a different `format_version` (including
`boris-cache-v1-multitarget` through `boris-cache-v6-content-digest`) force a
single cold rebuild.

A `boris-cache-v6-content-digest` manifest is never eligible for v7 render or
cache reuse, but a well-formed entry may still nominate a **retirement
candidate only** during the v6→v7 upgrade. The nomination is not deletion
authority. Before deleting such a candidate, cleanup must require all of the
following:

- a validated entity id whose canonical output path is exactly
  `{entity_id}.html`, plus well-formed v6 fingerprint, byte-count, and digest
  fields;
- a `committed` prior artifact-inventory record for the same target-relative
  path with canonical kind `html-page` and producer `html-render`;
- agreement between the v6 entry's byte count/digest and that inventory
  record, then exact agreement between the live file's byte count and SHA-256
  and the inventory record;
- no structural or runtime-filesystem conflict with any current output; and
- confined, no-follow inspection and deletion beneath the target root.

Missing, malformed, inconsistent, digest-mismatched, aliasing, or otherwise
unproven legacy candidates are preserved fail-closed and do not fail the
publication merely because ownership cannot be proven. Unrecorded files in the
target are not scan-selected merely because the cache format changed. Ordinary
v7 entries remain governed by the current-format cleanup rules; this narrow
migration rule only prevents the format transition itself from stranding a
genuinely retired, still inventory-proven page.

An unsafe inspection boundary is not an ownership mismatch. If confined
inspection of a well-formed, inventory-corroborating candidate reaches a
symlinked or non-directory parent, migration fails before committing the v7
cache and inventory. The legacy evidence therefore remains available after the
operator corrects the path, and a later retry can still retire or preserve the
candidate under the same proof rules.

A valid target-relative output path in the legacy manifest is also same-run
protection evidence for the shared victim-selection boundary. It never
authorizes deletion by itself: when the html-page proof above does not
authorize retirement, non-html producer cleanup and scan cleanup must not use
another pass or another inventory kind to delete that path during the v6→v7
migration run. Protection recognizes the exact legacy spelling and any
filesystem spelling that resolves to the same runtime object; such a spelling
is not a way around the fail-closed decision. This makes the decision
authoritative across static, theme, content-local, and scan cleanup in that
run.

The protection is transitional, not a tombstone or durable quarantine. A
successful v7 commit writes a cache and inventory that omit the retired page.
Later runs therefore evaluate any remaining file under the ordinary
current-inventory and namespace rules: outside scan-owned namespaces it remains
in place unless independent ownership is proven; inside a documented
scan-owned namespace it is an unrecorded namespace candidate and may be removed
on the next green run even when its bytes were foreign. Boris does not retain a
permanent ownership marker for bytes it never proved it owned.

Manifest entry shape (deterministic field order; entries follow PageDb order):

`source_path` is the content-root-relative path from PageDb. This additive
field connects a source to its rendered route even when `id` overrides the
filename. It is not a cache key or deletion authority. Older v7 entries
without the field remain readable and gain it on the next incremental build.

```json
{
  "entity_id": "guides/intro",
  "source_path": "guides/intro.md",
  "fingerprint": "<64 hex chars>",
  "output_path": "guides/intro.html",
  "selected_layout": "layouts/main.html",
  "output_size": 1234,
  "output_digest": "<64 hex chars>"
}
```

Two incremental runs with identical inputs and intact outputs must produce
byte-identical manifests. Truncation, replacement, or same-size bit flips of
published HTML must re-render the affected page while leaving truly unchanged
siblings cached.

### Includes and wiki-links (pre-render)

Before Aside tokenize and Oliver, the HTML path:

1. Expands `{{include path}}` (Boris-mediated; the renderer never reads files).
2. Rewrites `[[entity-id]]` / `[[entity-id#heading-id]]` wiki-links to relative
   Markdown links (fragments match Oliver-rendered heading ids; see
   [heading-ids.md](heading-ids.md)).
3. Rewrites safe relative Markdown image destinations into the page’s sibling
   content-local asset tree (see [content-local-assets.md](content-local-assets.md)).
   Theme-owned `assets/` and raw HTML `<img>` are out of scope for this step.

Included headings participate in `{{toc}}` (TOC is built from rendered body
HTML after expansion). Normative syntax and errors:
[includes-and-wiki-links.md](includes-and-wiki-links.md).

`{{toc}}` is **page-local** (derived from that page’s body). It does **not**
add global fingerprint material; source/layout inputs already cover heading
edits on the same page.

### In-page `{{toc}}` (normative shape)

When `{{toc}}` is present, after body render (Oliver + Aside stream):

1. Scan the **rendered body HTML** for `h1`–`h3` elements that have an `id`
   attribute (document order). Do **not** re-slug Markdown independently —
   anchors must match Oliver-emitted ids.
2. Levels `h4`–`h6` are omitted from the outline (still render in the body).
3. Headings without `id` are omitted.
4. When zero qualifying headings exist, emit an **empty** fragment (no empty
   chrome wrapper).
5. Otherwise emit:

```html
<nav class="page-toc" aria-label="On this page">
  <ul>
    <li class="page-toc__lN"><a href="#ID">TEXT</a></li>
  </ul>
</nav>
```

- `N` is the heading level (`1`–`3`).
- `ID` is HTML-escaped for the attribute.
- `TEXT` is the heading’s inner text with tags stripped; HTML entities already
  present in the body (e.g. `&amp;`) are **not** double-escaped.
- Nested `<ul>` structure is **not** required in v0; level classes allow CSS
  indent. Flat list preserves document order.
- The non-empty outline is a named `nav` landmark containing one unordered
  list; each heading link is contained by a list item.

---

## Publication

### API used (Zig 0.17)

1. Standalone/direct `assemble.writePage*` calls write into their destination
   directory via `Io.Dir.createFileAtomic(io, output_path, .{ .replace = true, .make_path = true })`
   (unique hex `u64` temp basename), stack-buffered segment writes
   (`write_buffer_size` = 64 KiB) + `flush`, then `Io.File.Atomic.replace(io)`
   (same-directory rename) with `Atomic.deinit(io)` cleanup on failure.
2. Staged target publication (`compilePagesInner`) renders dirty pages into the
   freshly created, private sibling staging tree (`{dist}.boris-stage`) with
   exclusive direct file creation (`createFile(..., .{ .exclusive = true })`),
   stack-buffered segment writes, `flush`, and `close` (deleting the partial
   staged file and discarding the entire staging tree on any error before
   commit), eliminating the redundant intra-stage rename.
3. On incremental builds, a dirty page that passed pre-expansion freshness
   verification (non-symlink parent path and file matching the prior manifest's
   size and SHA-256) compares its newly assembled segment stream's length and
   SHA-256 against the verified live file without concatenating in memory and
   skips staging/commit when the bytes are identical. Reused unchanged pages
   are not counted in `pages_written` (or logged as `wrote` in non-quiet output,
   where they log as `unchanged`) and are attributed separately via
   `pages_reused` (`CompileStats`) and `unchanged_page_reuses` (`--timings`).
4. Target commit publishes the completed staging tree into the target root:
   - When the target root did not exist prior to publication, the coordinator
     re-checks symlink safety along the target path and commits the whole
     staging tree with a single atomic non-replacing directory rename
     (`renamePreserve`), falling back to per-file commit if the target appeared
     concurrently or the host OS/filesystem does not support genuine
     non-replacing directory rename (never falling back to plain POSIX
     `rename`, which could atomically clobber an empty target directory).
   - When the target root already exists, `publishStageTree` walks the staging
     tree directory by directory, validating and opening each destination
     subdirectory once with no-follow semantics (`H-03`), renaming staged files
     into their destination directories, and committing
     `_boris/proof/artifacts.json` strictly last.

### Output path derivation

Final relative paths come from centralized
`identity.safeOutputRelativePath` / discovery PageDb `output_path`
(e.g. `guides/intro.html`). No ad-hoc path joining that can escape the output
root.

When `--sitemap` or `--sitemap-path` is selected, sitemap URLs come from the
complete current staged/live page overlay rather than a directory walk.
Sitemap publication and previous-path ownership cleanup are part of the staged
target transaction. See [xml-sitemap.md](xml-sitemap.md).

### Guarantees claimed (host-tested)

On the OS/filesystem where `zig build test` runs:

- Successful publish leaves the final file with full prefix|html|suffix bytes.
- Failed write/flush/publish deletes only the current temp; **prior final file
  is preserved** (fault-injection tests).
- Orphan temp cleanup (`assemble.scrubStaleAtomicTemps`) is confined strictly
  to direct children of a real `.boris-cache/` directory opened with no-follow
  semantics. A symlinked or non-directory `.boris-cache/` fails closed with
  `TargetOutputSymlink` before any scrub; nested symlinks are never entered.
  Live published user and theme assets (such as `assets/0123456789abcdef` or
  `assets/worker.tmp`) are preserved across rebuilds.
- No leftover hex temp names after success or injected publish failure.
- Flush completes before Whiteboard reset in the compile loop.

### Deliberately not claimed

- Universal cross-platform atomic replacement without multi-OS CI.
- Cross-device / cross-volume **atomic** rename (stage commit falls back to
  copy+delete on `error.CrossDevice`; completeness only, not atomicity).
- Whole-target rollback after a mid-tree replacement failure. The staged
  publisher replaces files one at a time; an I/O or filesystem failure after
  an earlier replacement may leave that replacement visible while later staged
  paths remain from the prior target. A failed run is not a successful
  publication and must be rerun; the publication artifact inventory is
  deferred until the final staged payload replacement but is not a rollback
  journal for the other payloads.
- Windows: Zig std documents a brief window where concurrent openers of the
  destination may see `error.AccessDenied` during replace.
- IR JSON publication atomicity (separate staging path under `.boris/`).

### Environment and review notes

- HTML (and IR/RAG when applicable) publication uses staging and same-directory
  rename where the filesystem supports it; cross-volume whole-tree atomicity is
  not claimed (see above).
- Generated directories (`dist/`, `rag/`, `source-rag/`, `.boris-cache/`, and
  temporary release-gate output) are not source-of-truth or review currency;
  only tracked sources determine correctness.
- `--jobs` is bounded HTML rendering; graph discovery, resolution, and commit
  phases remain coordinated for deterministic output (see
  [parallel-rendering.md](parallel-rendering.md)).
- Symlink-related tests may be skipped on hosts that deny symlink creation.
- Default HTML assumes trusted author input because raw HTML passes through
  unchanged per [oliver-renderer.md](oliver-renderer.md) (author policy, not a
  renderer bug).

### Symlink safety below output root (H-03)

During staged file publication (`publishStageTree`), every destination parent path component relative to the output root is validated with no-follow semantics (`statFile` with `follow_symlinks = false`). If any parent component along the destination path is a symlink or a non-directory file, publication immediately fails with `error.TargetOutputSymlink`. Symlinked parent directories below the output root are rejected and never traversed or followed.

Cleanup of prior page, static passthrough, RSS, compiler-owned Standard.site well-known, and orphan theme/content asset outputs uses the same confinement rule: parent components are opened with no-follow semantics and the final unlink is performed through the resulting parent directory handle. The sitemap previous-path backup/restore transaction opens the target-side parent for each leaf rename with the same no-follow confinement; the sibling backup path itself remains compiler-owned staging/recovery state outside the committed target. Cleanup does not create missing parent directories. Orphan-asset walkers never follow symlinked directories; a symlink leaf itself may be unlinked without being followed, but a symlinked directory is never entered. A symlinked or non-directory parent on a candidate deletion or rename path fails loudly rather than making the publication evidence silently green; a genuinely retired output inside real parent directories is still removed. Empty theme `assets/` trees are pruned component-wise after per-file ownership decisions rather than by wholesale recursive deletion. As with other local filesystem validation, this does not claim race-freedom against a concurrent writer replacing path components, but these cleanup operations never request symlink traversal.

### Runtime output identity for cleanup

The current-output set is derived from the same target-relative producer inputs used for the transaction inventory, plus the active Standard.site well-known/evidence artifacts and reserved proof paths. It is not a separate hand-maintained producer list.

Every prior-output or scan-derived deletion candidate determines aliasing by resolving the candidate and current spellings in the committed target at runtime, not by inferring path identity from the host operating system and not by using Unicode or portable-key overlap as a correctness gate. Byte-exact `/`-bounded file/directory overlaps are structural conflicts. Byte-exact live-path and producer skip lists in the full-rebuild page walker and orphan asset walkers are fast paths only; they are not the ownership boundary for a scanned spelling. Every other existing deletion candidate is stat'ed through the confined target path. Missing prior output is not a conflict. Outside a structural overlap, a symlinked candidate leaf is not a conflict either: unlinking that leaf removes the link itself, never its target. Other non-file candidate output suppresses deletion because the post-commit target state is not the state cleanup expects.

A regular-file candidate's runtime inode is compared with the runtime identities of current regular-file outputs, which are stat'ed once per cleanup batch. On a case-insensitive, normalizing, or otherwise aliasing target filesystem those spellings resolve to the same filesystem object and the legacy or old directory-entry spelling is left alone rather than deleting live output. This includes filesystem-specific folding rules Boris does not model, such as Linux `nfdicf` removal of Default_Ignorable_Code_Points. On a case-sensitive target filesystem genuinely distinct case-variant outputs are distinct objects, so the retired spelling is removed. If two spellings report the same runtime file identity, cleanup cannot portably prove that they are independent hard links and conservatively preserves the prior spelling. Portable runtime metadata does not expose a device or volume identifier, so an inode-number collision across mounted filesystems below the target can also conservatively suppress deletion. Ordinary retired output on a case-sensitive filesystem is a separate filesystem object with distinct runtime identity, so it is still removed.

### Prior-run ownership evidence

Cache and prior-run metadata are hints, not independent deletion authority.
On an incremental build with a v7 manifest or no manifest, the prior
inventory nominates committed HTML pages with canonical `{entity_id}.html`
paths for retirement. A full build may have left no render cache or one from
an earlier generation. Boris never scans unrelated HTML for this transition.
An unreadable, malformed or unknown manifest cannot trigger this fallback.
The stricter v6 migration rules above still apply.

Boris checks eligible retired pages through confined paths before committing
the new cache and inventory. An unsafe parent fails the build while both
prior records are still available for a corrected retry. After commit Boris
rechecks live bytes and runtime conflicts before unlinking.

Prior page, static-file and RSS paths and the sitemap ownership marker
may select a candidate only when the prior
committed artifact inventory parses through a confined target path and contains
a `committed` record for the same target-relative path with the canonical kind
and producer (`html-page`/`html-render`, `static-file`/`static-files`,
`rss`/`rss`, or `sitemap`/`sitemap`). The live candidate must also be a regular
file whose exact byte count and SHA-256 still match that inventory record, and
the runtime current-output conflict decision above must not protect it. Only
then may cleanup delete it or, for the sitemap transaction, move it into the
compiler-owned sibling backup.

Missing, unreadable, malformed, inconsistent, or byte-stale ownership evidence
means **no destructive ownership transfer**: the candidate is left in place as
deployment-owned rather than guessed at. This is deliberately conservative for
damaged-cache cases; genuine unchanged retired pages, static files, RSS output,
and obsolete sitemaps still satisfy the chain and are removed. Scan-derived
full-rebuild and orphan-asset cleanup still uses namespace membership rather
than prior cache metadata to select candidates, but scan victim selection is
not independent deletion authority. Before deleting a scan candidate, cleanup
consults the same parsed prior committed artifact inventory. If the exact
target-relative path has a `committed` artifact record whose kind/producer pair
is canonical, or if a scanned regular file resolves at runtime to the same
filesystem object as such a record's path, the candidate is a protected
prior-inventory candidate: it may be deleted only when its exact byte count and
SHA-256 still match that record and the runtime current-output conflict
decision permits deletion. As with current-output aliasing, runtime file
identity is the probe; Unicode, portable-key, or host-case inference is not a
correctness gate, and genuinely distinct variants on a case-sensitive
filesystem remain distinct. A byte-replaced, unreadable, non-regular, or
otherwise unproven candidate is preserved as deployment-owned. A scan candidate
with no committed prior record remains
subject to the documented namespace cleanup; if no valid prior inventory is
available, it supplies no protected-candidate records. Empty directories are
pruned only when actually empty after those per-file decisions, so preserving a
foreign file also preserves its non-empty ancestors.

The compiler-owned Standard.site well-known file is a fixed special case
because verification evidence is reserved rather than inventoried as a payload:
after its ownership marker says the prior build emitted the file, deletion also
requires exact equality with the deterministic publication AT-URI bytes for the
same current projection identity plus the runtime current-output check. If the
publication identity changes, the old bytes cannot be proven compiler-owned by
this chain and are left in place.

### Zero-page sites

A content root that scans to **zero pages** is still a successful publication
(empty sites are valid; see [rendered-search.md](rendered-search.md)): the
target commits proof, search, and theme assets and exits 0 without page
output. That success is easy to misread as a populated build, so the compiler
prints a stderr warning naming the content root — also under `--quiet`,
matching the publication-evidence warning policy. A `--timings` report on
such a run honestly shows every counter at zero (#775): no page was read,
fingerprinted, rendered, or audited.

---

## Static passthrough directory (`--static-dir`, #804)

`--static-dir DIR` declares a project-relative directory of site-owned static
files (the profile equivalent is the per-target `static.dir` field). Its
contents are copied **byte-identically** into the root of each selected HTML
target: `robots.txt`, `humans.txt`, `favicon.ico`, `.well-known/…`, and any
other file that must be served at the target root. This generalizes the
well-known-file precedent (`--llms`, the Standard.site
`.well-known/site.standard.publication` emission) to arbitrary author-owned
files.

Normative rules:

- **Fail-loud discovery.** A missing directory (`StaticDirMissing`), a
  directory path that is a regular file (`StaticDirNotDirectory`), any
  symlink inside the tree — file or directory, never followed
  (`StaticSymlink`), and any path failing the safe-relative grammar
  (`StaticPathUnsafe`) fail the build before any page is rendered. The same
  checks run in the zero-write `validate` preflight.
- **Safe paths only.** Every emitted path must pass the shared
  target-relative grammar (UTF-8, no absolute, no `.`/`..`/empty segments, no
  backslash, no control characters) and may never enter the compiler-owned
  `.boris-cache/` or `_boris/` namespaces. Dot-prefixed paths are allowed:
  `.well-known/security.txt` is a first-class use case.
- **Declared collisions.** A passthrough path that duplicates another
  passthrough path or collides with a page route, theme asset, content-local
  asset, the search index, the selected sitemap path, or an active
  compiler-emitted Standard.site well-known file is `StaticPathCollision`
  (exit 2, usage class). A simultaneous root Standard.site emission and static
  producer at `.well-known/site.standard.publication` is therefore rejected
  before target mutation. The handoff remains legal when verification is
  inactive or limited because the compiler does not emit that project file in
  either mode. Standard.site
  evidence under `_boris/proof/` is already excluded by the compiler-owned
  namespace rule above. Passthrough files must be declared, not incidental.
  Collision validation uses the portable filesystem case-fold key defined in
  [identity-and-paths](identity-and-paths.md):
  exact folded file-key equality and segment-wise file-vs-directory overlap
  are collisions, while byte-prefix siblings such as `assets-image.png` and
  `assets/image.png` are not.
- **Deterministic staging.** Entries sort bytewise by relative path and are
  staged into the target transaction like theme assets, before the artifact
  inventory is collected. Each file is declared in
  `_boris/proof/artifacts.json` with kind `static-file`, producer
  `static-files`, and `semantics: "static"`.
- **Stale-file scrub.** After a successful commit, prior-inventory
  `static-file` records that are no longer in the current set are deleted
  from the live target only when the exact size and SHA-256 recorded in that
  inventory still match the live candidate and the runtime current-output
  conflict decision permits deletion. The static-file scrub never selects
  unrecorded deployment-owned files as static candidates, and recorded paths
  whose bytes have since been replaced are never touched.
  Prior cleanup ownership is read with a migration parser that also accepts
  inventories valid under the byte-exact path rules in effect before
  portable-key hardening, so renaming a legacy colliding file does not strand
  its old output; malformed or incompatible inventories still declare no
  static ownership (no scrub; the next successful commit self-heals). This
  compatibility read does not relax validation of newly produced inventories.
  Cleanup ownership and aliasing decisions use the runtime output-identity
  rules above, including filesystem-specific aliasing that Boris does not model
  and conservative hard-link preservation.
- **Empty directory.** A declared but empty directory commits no
  `static-file` records and is not an error.
- **One target.** `--static-dir` is invalid with non-HTML projections and
  with an explicit multi-target configuration, mirroring the sitemap flags.
- **Input, not output.** Like `--input`, the static directory's location is
  not workspace-contained; only the emitted paths are validated as above.

Deliberately not claimed: copying is a plain byte copy through the staged
transaction (not a per-file atomic replace guarantee), and passthrough files
are not link-audited, fingerprinted per page, or rewritten in any way.

---

## Testing matrix (release-relevant)

| Case | Location |
|------|----------|
| Layout missing marker | `assemble` + `compile` tests; `test/fixtures/layouts/` |
| Layout duplicate marker | same |
| Unknown / multi-slot layout markers | `assemble` multi-slot tests |
| Graph gate on HTML (bad parent) | `compile` Feature 6 tests |
| Site nav + breadcrumb + relative href | `html_nav` + `compile` Feature 6 tests |
| In-page `{{toc}}` from body heading ids | `html_toc` + `compile` Feature 6 follow-on tests |
| Output equals prefix + HTML + suffix | `compile` + `assemble` (content-only layouts) |
| Premature invalidation before flush fails | `assemble.HoldUntilFlush` |
| Correct flush-then-reset succeeds | `assemble` + `compile` |
| Render failure: free_all + no final publish | `compile` |
| Write failure: prior final intact + temp cleaned | `assemble` + `compile` |
| Success publish then Whiteboard reset | `compile` |
| PageDb metadata survives each free_all | `compile` |
| Many small + one large (allocator observation) | `compile.observeWhiteboardLifecycle` |
| Fixture goldens | `test/fixtures/html/` |
| Incremental same-size corruption / truncation / reuse / full=inc / manifest determinism | `compile` P4 cache freshness test |
| Sitemap overlay, exclusion, collisions, rollback, cleanup, and clean/incremental/parallel bytes | `sitemap` + `compile` tests |
| Static passthrough copy/inventory/scrub, missing dir, symlinks, unsafe paths, collisions | `static_files` + `compile_static_files_test` tests |

Run: `zig build test` (includes assemble + compile modules).

---

## CLI contract

**Default (Feature 2):** bare `boris` (and HTML-only flags such as `--jobs`,
`--watch`, `--incremental`) builds an HTML site under `dist/` (or
`--html-dir` / `--target` roots).

**IR opt-in:** `--out <DIR>` or `--no-rag` selects JSON IR under `--out`
(default `.boris`). Explicit `--html` / `--html-dir` / `--target` with `--out`
or RAG flags is a usage error (exit 2).

IR `schemaVersion` is unchanged by the default flip unless JSON IR shape
changes.

---

## Related

- [`oliver-renderer.md`](oliver-renderer.md) — Oliver pin, render seam, upgrade procedure
- [`identity-and-paths.md`](identity-and-paths.md) — safe output paths
- Narrative seeds: `docs/rag/system/05-memory-whiteboard.md`,
  `07-zero-copy-assembly.md` (descriptive; this file wins on conflict)
