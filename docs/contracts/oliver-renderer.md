# Oliver renderer contract (pin, seam, upgrade)

**Status:** normative — Markdown → HTML rendering, the semantic plain-text
projection, and the Cooklang seam  \
**Module:** [`src/render.zig`](../../src/render.zig) (Markdown → HTML and
plain text) and
[`src/cooklang_seam.zig`](../../src/cooklang_seam.zig) (`.cook` parsing). Both
consume the single `oliver` pin.  \
**Upstream:** <https://github.com/drawmeanelephant/oliver>  \
**Related:** [html-output.md](html-output.md), [heading-ids.md](heading-ids.md),
[plain-text-projection.md](plain-text-projection.md),
[parallel-rendering.md](parallel-rendering.md),
[includes-and-wiki-links.md](includes-and-wiki-links.md),
[embedding.md](embedding.md) (`wasm32-freestanding` render spike)

---

## What Oliver is, and the boundary

Oliver is a freestanding Zig markup library: source bytes → normalized typed
document → deterministic HTML. It is pure Zig (no libc, no host tools, no
filesystem/clock/network access, no global state), consumed natively as a Zig
module — never a subprocess, never a shell-out to a CLI.

Boris owns everything outside the seam, exactly as before:

- filesystem discovery, frontmatter, include expansion, wiki-link rewriting,
  content-local asset rewriting, Aside tokenization
- graph semantics, layout/template assembly, publication paths, routing
- evidence/provenance, diagnostics, site-level policy

`src/render.zig` is the **only** place Boris touches Oliver's Markdown
rendering API. The Cooklang seam (`src/cooklang_seam.zig`,
`src/recipe_scale.zig`) consumes the same pin for `.cook` parsing — see
[`cooklang-compatibility.md`](cooklang-compatibility.md). Production
Markdown bodies go through `render.render(md, arena)` with the same Whiteboard
arena lifetime contract the previous renderer's `Html` view had: returned bytes
are valid until `arena.reset(.free_all)`. The same typed document also feeds
`render.renderPlainText(md, arena)`, which walks it (never re-parses Markdown,
never strips HTML) into the deterministic semantic plain-text projection — see
[`plain-text-projection.md`](plain-text-projection.md).

## Pinned revision (exact)

| Field | Value |
|-------|-------|
| Repository | <https://github.com/drawmeanelephant/oliver> |
| Branch | `main` |
| Commit | `8ce7c34d4a57a67a8ebce6115dd26077f30e639b` |
| Package hash | `oliver-1.3.1-LOsZkPxrLwA_bF9KV7uiPVhOr24F79roMmq46E4-kDhv` |
| Zig | 0.17.0 |

The pin lives in `build.zig.zon` (`.dependencies.oliver.url` + `.hash`). Zig
verifies the content hash at fetch time, so a checkout is reproducible with no
globally installed `oliver` executable, no PATH tricks, no environment-specific
clone, and no network access at runtime (the package is fetched once at build
time and cached by Zig).

### Why this revision

Oliver 1.3.1 is CommonMark 0.31.2 (652/652 conformance) plus GFM tables.
The release tag includes the previously pinned parser changes; later upstream
changes concern the Oliver CLI, C ABI, and documentation.
The pin exposes authored inline destination ranges (#225), fixes emphasis
and code block separators (#226), and parses multiline payloads and Unicode
labels from logical lines (#227). Boris uses these ranges for both rewriting
and dependency discovery. The renderer revision participates in the shared
page and heading digest so upgrades invalidate both caches together.

This revision retains the Oliver #210 change, punctuation inside braced
Cooklang token names (oliver#209), on top of #205 token-marker name
termination and nested-delimiter degradation (boris#1123), the #131 merge's
HTML 4.01 Strict fragment profile, and the expanded typed error set. It
retains the
#907 Cooklang brace-adjacency fix and everything from oliver#77's merge:
public Cooklang string-quantity classify/scale (`classifyQuantity`,
`parseFactor`, `scaleAmount`) and mixed numbers (`1 1/2`), on the same
single pin that already carries the Markdown renderer extensions
(oliver#39). Boris publishes five dialect extensions Oliver added for the
renderer migration, all off by default in Oliver and opted into by Boris
(so Oliver's own conformance corpus stays byte-exact):

| Extension | Oliver option | Boris uses for |
|-----------|---------------|----------------|
| GFM heading auto-ids | `render.heading_ids` | wiki fragments + `{{toc}}` anchors (`heading-ids.md`) |
| Heading attribute lists (`{#id .class}`) | `parse.markdown.heading_attributes` | manual ids such as `{#exit-codes}` in `reference/commands.md` |
| Footnotes (`[^label]` + definitions) | `parse.markdown.footnotes` + `render.footnotes` | footnote refs/sections in published pages |
| Definition lists (`Term` + `: def`) | `parse.markdown.definition_lists` | definition lists in published pages |
| GFM strikethrough (`~~x~~`) | `parse.markdown.strikethrough` | Textile `-deleted-` and authored `~~x~~` (`textile-compatibility.md`) |

`src/render.zig` pins these options in one place:

```zig
const markdown_options = oliver.MarkdownOptions{
    .footnotes = true,
    .definition_lists = true,
    .heading_attributes = true,
    .strikethrough = true,
};
const render_options = oliver.html.RenderOptions{
    .heading_ids = true,
    .footnotes = true,
    // .profile = .html (default) | .xhtml | .html4_strict
};
```

The default profile is `.html` and its output is byte-identical to
pre-profile renders. An XHTML target opts in per publication target
(`--target-profile NAME=xhtml`); the profile is a serializer switch and does
not touch `heading_ids`/`footnotes` (heading ids are plain attributes —
XML-legal). See [XHTML output profile](#xhtml-output-profile) below.
The `html4-strict` target is a **whole-document** opt-in: Boris checks the
assembled layout, generated chrome, body and proof page, not just Oliver's
fragment. See [the HTML 4.01 Strict contract](html4-strict.md).

### Explicit dialect allowlist and footnote pairing

`src/render.zig` **MUST** stay on the explicit `oliver.MarkdownOptions`
allowlist above (`footnotes`, `definition_lists`, `heading_attributes`,
`strikethrough`) and **MUST NOT** adopt Oliver's `obsidian` parse preset
(`oliver.markdown.obsidian` / `--obsidian`).

Oliver's `obsidian` preset turns on nine extensions at once
(`wikilinks`, `embeds`, `callouts`, `highlights`, `comments`, `math`,
`strikethrough`, `task_lists`, `footnotes`) while leaving `definition_lists`
and `heading_attributes` off. Adopting it would silently change existing Boris
corpus semantics on seven constructs Boris does not delegate to Oliver:

| Construct | Oliver `obsidian` behavior | Boris contract |
|-----------|----------------------------|----------------|
| `==x==` | `<mark>` (`highlights`) | stays literal text |
| `$…$` / `$$…$$` | math spans and display blocks (`math`) | stays literal text |
| `[[x]]` | Oliver-side wikilink `<a>` (`wikilinks`) | stays literal in Oliver; Boris owns wiki-link resolution upstream ([includes-and-wiki-links.md](includes-and-wiki-links.md)) |
| `![[x]]` | Oliver embed placeholder (`embeds`) | stays literal text |
| `%%x%%` / `%%` blocks | stripped silently (`comments`) | stays literal text |
| `> [!x]` | callout wrapper (`callouts`) | ordinary `<blockquote>` |
| `- [x] item` / `- [ ] item` | `<input type="checkbox">` (`task_lists`) | ordinary `<ul><li>` item |

All non-allowlisted boolean options in `oliver.MarkdownOptions` (including the
seven Obsidian-only extensions above and `smartypants`) **MUST** stay `false`
unless a dedicated contract change and corpus audit explicitly opts one in.

`parse.markdown.footnotes = true` and `render.footnotes = true` **MUST** remain
paired in `src/render.zig` across every output profile (`.html`, `.xhtml`, and
`.html4_strict`). Leaving `render.footnotes = false` while parsing footnotes
suppresses the footnotes container and degrades `[^label]` references to
bare/literal text instead of emitting numbered `<sup class="footnote-ref">`
links paired with the rendered footnotes list (`<section class="footnotes">`
under `.html`/`.xhtml`, `<div class="footnotes">` under `.html4_strict`).

GFM table delimiter rows follow Oliver's `:?-+:?` grammar (at least three
hyphens, or at least one hyphen when a colon is present: `| --- |`, `| :- |`,
`| -: |`, `| :-: |`). All three invariants are pinned by `zig build test-render`.

## XHTML output profile

The pinned Oliver revision carries Oliver's XHTML serializer profile
(`oliver.html.RenderOptions.profile`), which serializes the *same* normalized
document in XML-compatible bytes — same semantics, different markup. By
Oliver contract it emits **fragments only**: no DOCTYPE, no
`<html>/<head>/<body>` wrapper. Boris's layouts own the document wrapper, so an
XHTML *document* means the layout template emits the XML declaration +
`<html xmlns="http://www.w3.org/1999/xhtml">` and the page-body slot receives
the XHTML fragment. The fragment serializer is never given fake wrappers.

The profile **fails closed** on verbatim raw HTML (`error.RawHtmlNotXmlWellFormed`
— never repaired, never rewritten). An XHTML target whose content contains raw
HTML hard-fails the build with the typed error surfaced with page/offset
context in the diagnostics surface; flipping a target to XHTML requires a
raw-HTML sweep of its content first. The same bytes render fine under the
`html` profile.

The XHTML evidence guard (`zig build test-xhtml-evidence`) pins an
independently parsed complete document. Strict uses separate
whole-document checks and does not change XHTML output bytes.

## Cooklang seam (same pin)

Boris consumes Oliver's Cooklang stack through the **same** `.oliver` pin for
the `.cook` input mode. Until oliver#39 merged, the Cooklang stack lived on
Oliver `main` while the renderer extensions were embargoed on the
`boris-markdown-extensions` branch, so Boris carried a second `.oliver_cooklang`
dependency (previously pinned at `bcf167fa`, Oliver main pre-#39). With the
embargo lifted and oliver#39 on `main`, the two revisions converged and the
split dependency was deleted.

The Cooklang parser is a pure typed `Recipe` frontend (ingredients, cookware,
timers, steps, sections, notes, frontmatter fence) — see
[`cooklang-compatibility.md`](cooklang-compatibility.md) for how Boris consumes
it.

## Upgrade procedure (mechanical)

Because Oliver is young and moves quickly, upgrades are a deliberate, boring
process:

1. **Update the pin.** Edit `build.zig.zon`:
   `zig fetch --save https://github.com/drawmeanelephant/oliver/archive/<NEW_COMMIT>.tar.gz`
   (or bump the URL/hash by hand and run `zig build` once to print the expected
   hash). If a new Oliver feature is needed, land it upstream first, then pin
   the commit that contains it.
2. **Run the renderer contract fixtures:** `zig build test-render`.
3. **Run the full suite:** `zig build test` (includes the byte-exact
   `compile.zig` golden `L<h1 id="alpha">Alpha</h1>\n`, the html fixture goldens
   under `test/fixtures/html/`, and `test/fixtures/doc-links/`).
4. **Run the corpus/evidence gates:** `zig build test-publication-conformance`
   and the seeded-fixture harnesses (`test-publication-proof-pack-fixture`,
   `test-publication-touches-fixture`), which pin SHA-256 digests of rendered
   output. A renderer change that alters HTML bytes will fail these — refresh
   the golden hashes only after reviewing the actual output delta.
5. **Review intentional output deltas.** Use the compatibility wall below as
   the checklist; classify any new difference before accepting it.
6. **Commit the new pin** with a note of what changed and which goldens moved.

## Compatibility wall (ApexMarkdown Unified → Oliver)

Boris's previous renderer was ApexMarkdown v1.1.13 Unified via a C host adapter
(`vendor/apex/apex.c`). This migration replaced it with Oliver. A differential
corpus run over all published `content/*.md` bodies (same input through both
engines, using Boris's exact option sets) found **4 of 24 files byte-identical;
20 differing only in the categories below**. The differential also surfaced
and fixed **two genuine Oliver defects** (see rows 9–10), and the
publication-conformance `c01` Textile case pinned a missing GFM strikethrough
to `<del>`, implemented in Oliver as an opt-in extension (row 11). Every
remaining difference is a classified, intended delta or a harmless formatting
choice.

| # | Category | Old (Apex) | New (Oliver) | Classification |
|---|----------|-----------|--------------|----------------|
| 1 | Fenced-code info attribute | `<pre lang="bash"><code>` | `<pre><code class="language-bash">` | Harmless formatting; the `class="language-"` convention is the CommonMark-recommended form. Content that relies on `lang=` styling is updated (none does). |
| 2 | Smart typography | `'` → `’`, `"` → `“ ”` (Unified default) | Source bytes kept literal | Apex extension removed. Oliver keeps author bytes; no Boris contract required smart quotes. |
| 3 | Table captions | `Table: X` / `: X` consumed into `<figure class="table-figure"><table data-caption="X">` | Caption line renders as ordinary paragraph text | Apex extension removed. Caption lines in published content were converted to visible bold lead-ins. |
| 4 | Footnote anchor naming | `fn-<label>` / `fnref-<label>` (e.g. `fn-speed`) | `fn-<n>` / `fnref-<n>` (first-reference order) | Harmless internal naming; footnote links and back-refs are renderer-generated and self-consistent within a page. The rereference scheme (`fnref-N` then `fnref-N-2`, one backref per reference) matches GFM/GitHub's `micromark-extension-gfm-footnote` (which "matches github.com"); Pandoc is number-based like Oliver's `fnref-<n>` but still emits duplicate ids for repeated references — the defect Oliver fixes (see `docs/MARKDOWN-EXTENSIONS.md` §1 provenance). |
| 5 | Footnotes inside definition-list bodies | Ref left as literal `[^label]` text and **no footnote section emitted** | Ref renders as `<sup class="footnote-ref">` and the section renders | **Oliver fixes an Apex gap.** Footnotes are a published Boris construct; they now actually render inside `<dd>` bodies (see `technology-and-rationale.md`). |
| 6 | Paragraph structure | Merged consecutive paragraphs whose next line starts with `**…**`; lazy `</p>` placement | One `<p>` per paragraph (CommonMark-correct) | Oliver standards correction. |
| 7 | Table false-positive | A paragraph containing `—|—|` was misparsed as a table | Plain paragraph | Oliver correct (no delimiter row present). |
| 8 | Images with title | `<figure><img …><figcaption>title</figcaption></figure>` | `<p><img …></p>` | Apex extension (`enable_image_captions`) removed; no published content uses titled images. |
| 9 | Inline content after a link/image | **Dropped** — `[x](/u) and more` rendered `<a href="/u">x</a>` with everything after the link missing | `<a href="/u">x</a> and more` | **Oliver bug fixed** (`5a3f0c6`). Oliver's link/image splice clobbered the trailing text item during discovery; fixed and locked by the `link-trailing-text` fixture upstream. (The initial differential understated this: pages whose first inline link sat early in the body were truncated, so several "formatting" rows were partially affected.) |
| 10 | GFM strikethrough (`~~x~~`) | `<del>x</del>` (Apex GFM) | `<del>x</del>` (Oliver extension, pinned `18dc5ff`) | **Restored for Boris's Textile contract** (`-deleted-` → `~~deleted~~` → `<del>`, `docs/contracts/textile-compatibility.md`). Oliver's markdown dialect gained an opt-in `strikethrough` extension per GFM spec §6.5; CommonMark conformance stays 652/652. |

### Constructs still covered (Boris publishes them; Oliver supports them)

Ordinary paragraphs; ATX and Setext headings (with auto-ids and IAL ids);
emphasis/strong; inline and reference links; inline and reference images; code
spans; fenced and indented code; block quotes; ordered/unordered/nested lists;
thematic breaks; entities; autolinks; raw inline HTML and HTML blocks (Boris's
raw-HTML policy is unchanged — trusted author content passes through); GFM
tables; hard/soft breaks; escaping; Unicode; footnotes; definition lists; GFM
strikethrough (two-tilde runs, GFM spec §6.5).

### Constructs deliberately disabled (not part of Boris's Markdown dialect)

Math, callouts (`> [!NOTE]`), task lists, highlights (`==x==`), comments
(`%%x%%`), Oliver-side wikilinks (`[[x]]`) and embeds (`![[x]]`), fenced divs
(`:::`), bracket spans, critic markup, smart typography, and image/table
captions. Oliver 1.3.0 ships opt-in extensions for several of these (including
its `obsidian` preset and `smartypants`), and Boris keeps every one disabled as
documented in [Explicit dialect allowlist and footnote pairing](#explicit-dialect-allowlist-and-footnote-pairing).
`> [!NOTE]`-style lines render as ordinary blockquotes. If a future Boris
feature genuinely needs one of these, opt in explicitly through the seam with a
contract update and corpus check — never by swapping in a preset or adding a
Boris-side parser hack.

## Determinism

Oliver's core (source, document, diagnostics, frontends, renderer) has no
clock, network, filesystem, environment, thread, or global-state behavior, so
identical input produces byte-identical HTML and builds do not depend on
iteration or hash order. `src/render.zig` allocates through the caller's
Whiteboard arena and writes to a single writer; nothing is cached or
retained between documents. The evidence-chain harnesses and the two-build
byte comparison in this migration confirm repeated full builds are
byte-identical.

## Raw HTML policy

On the default HTML target, raw HTML in trusted author content passes through
unescaped (CommonMark HTML blocks + inline HTML). Boris does not sanitize; the
boundary between trusted and untrusted content is a Boris policy concern, not
a renderer concern. XHTML and HTML 4.01 Strict instead reject verbatim raw
HTML, with different typed Oliver errors. Fenced code is always escaped.

## Diagnostics and errors

Oliver reports input-size violations as `error.InputTooLarge` before any
markup interpretation; the seam also surfaces `OutOfMemory`, writer failures,
and typed profile-specific rejections. On the Strict target, Boris maps
`RawHtmlNotHtml4Strict`, `OrderedListStartNotHtml4Strict`,
`InvalidHtml4StrictId`, `DuplicateHtml4StrictId` and
`EmptyTableNotHtml4Strict` to `EHTML4STRICT`, with page/source/layout context
and a content exit. Other markup interpretation is lenient (CommonMark).
