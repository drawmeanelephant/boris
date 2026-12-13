# Graph-backed Markdown documentation links

**Status:** normative HTML first slice — pre-render, afterparty
**Modules:** [`src/doclink.zig`](../../src/doclink.zig), [`src/html_body.zig`](../../src/html_body.zig), [`src/link_audit.zig`](../../src/link_audit.zig)
**Related:** [html-output.md](html-output.md), [identity-and-paths.md](identity-and-paths.md), [frontmatter.md](frontmatter.md)

## Purpose

Boris may make author-facing links to discovered Markdown pages pleasant in the
published HTML without changing the renderer core. The first slice rewrites
recognized inline Markdown links before rendering, using the frozen page graph and
the existing canonical output-path functions.

This is a rendered-HTML convenience only. It does not create graph edges,
change RAG/search data, or invent pages for missing targets.

The incremental HTML cache records resolved links separately as render
dependencies. The same scan also folds each rewrite candidate's canonical
source-path resolution — missing, or the matched page's output path — into the
referrer's render fingerprint. A target page rename, output-path change,
source-path/entity identity swap, or source-path disappearance therefore
dirties affected HTML referrers without turning ordinary Markdown links into
IR, graph, or RAG semantic edges.

## Rewrite boundary

The rewriter operates on structured inline Markdown link destinations. It is
not an HTML string substitution pass. HTML rendering and dependency planning
recognize links in the **expanded** Markdown, before wiki-link rewriting and
component tokenization. A code span or fence can start or end in an include,
even when the link-shaped text comes from the root page. That text stays
literal and contributes no documentation-link dependency or resolution material.

Only root-authored destinations are eligible. Each root `{{include …}}`
marks the range it inserted, including any nested expansion. The opening
`[`, the contiguous `](` through the destination, and the final `)` must
come from the root page. Labels and titles may contain includes. Boris leaves
fragment links and destinations assembled across sources unchanged, including
paths starting with `/`. It never resolves a fragment's path against the
including page's directory.

## Recognized links

Only inline Markdown links with a destination path ending in lowercase `.md`
or `.mdx` are candidates:

```markdown
[Guide](../guide.md)
[Install](/docs/install.md?view=all#setup)
```

Relative paths resolve from the source page's content-root-relative directory.
One leading `/` resolves from the content root. The resolved source path must
match an existing graph node's `source_path` exactly. A matching node's
`entity_id` is converted with `identity.htmlOutputPath`, then
`identity.relativeHref` produces the page-relative public href. Query strings
and fragments are copied without interpretation — the rewriter does not know
whether the fragment names a real anchor. The published-output link audit
checks the rendered result instead: a local reference whose route resolves to
a published page but whose `#fragment` matches no rendered element `id` on
that page is reported as `EFRAGMENTMISSING` (warning only, never rewritten or
repaired; see [diagnostics.md](diagnostics.md)).

Boris's current output contract is `{entity_id}.html`; there is no directory
`index.html` → directory-URL mapping in this slice.

The replacement is serialized back into the inline-link destination grammar,
never concatenated as opaque bytes. When the complete replacement can remain a
valid bare Markdown destination it stays bare, preserving ordinary rewritten
bytes. Otherwise a bare-authored destination is re-emitted in angle-bracket
form; an angle-authored destination remains inside its authored brackets. In
angle form, unescaped `<` and `>` bytes in the generated path-plus-suffix are
backslash-escaped so they remain destination content rather than delimiters.
Titles and the delimiter/closing parenthesis outside the destination are
unchanged. Entity-id punctuation admitted by the identity contract — notably
unbalanced parentheses or angle brackets — therefore cannot break the inline
link open and turn destination bytes into rendered text. Query and fragment
logical bytes are preserved exactly; any added backslash is representation
escaping consumed by Markdown, not a semantic rewrite of the suffix.

Recognition follows Oliver's inline-link activation boundary for escaped
openers and nested inline links. An escaped opening bracket
(`\[label](target.md)`) is literal text, not a link candidate. When otherwise
valid inline links nest, the inner link is the active one and an outer non-image
opener is inactive, so Boris must not rewrite the outer destination as though
it were the active link.

When the `](...)` portion spans a line ending, Boris consumes the candidate
only if Oliver reports a link or image with exactly the same source span in
the Markdown being scanned. This keeps same-paragraph multiline titles and
separators eligible without treating a heading, blank line, blockquote, or
list that interrupts a paragraph as title text. A rejected candidate adds no
render dependency or resolution material. Scanning continues so a real link
in the next block can still resolve. Images still consume their own titles
without rewriting their destinations.

The same exact-span check applies when a link label contains another opening
bracket or immediately follows a closing bracket. A nested full, collapsed,
or shortcut reference link can deactivate the outer opener. For example,
in `[outer [inner] label](target.md)` with a valid `[inner]` definition,
`(target.md)` stays literal, including in heading text and derived ids.
An undefined label leaves a genuine outer link eligible. Oliver decides
which definitions apply, including across block interruptions and lazy
continuations. A definition or nested label supplied by an include can
change whether a root-authored link is active.

Both checks share a lazy index of Oliver source spans in the rendering
dialect. When an expansion can affect backtick spans or fences, the same
pass identifies code ranges, including fences in containers such as
blockquotes. With those ranges available, stray backticks cannot suppress
links in a later paragraph. Each Markdown segment is parsed at most once
per scan. Boris uses the same component tokenizer and footnote relocation
as HTML rendering. A footnote moved across an Aside or Details uses the
reference definitions of its receiving segment. Spans map back to the
expanded body before checking root provenance or collecting dependencies.
The check cannot confirm links that appear only after later preprocessing
or links without a distinct Oliver node (for example inside flattened image
descriptions). It does not extend support to multiline labels.

Rewriting may be more conservative than recognition — multiline labels and
labels containing Boris wiki-link tokens outside matching inline-code spans
(which become links before Oliver runs) are left byte-for-byte unchanged.
Wiki-shaped bytes inside matching inline-code spans are literal and do not
suppress a rewrite. An include alone does not suppress surrounding links.
Reference destinations and definitions remain unchanged. Image
destinations are never rewritten, although image openers still participate in
bracket nesting.

For a correctly recognized inline link, destination bytes are not link text;
for escaped and inactive nested inline forms, Boris leaves the authored bytes
as Oliver's literal/non-link structure. Those are the properties that protect
heading-derived ids. The incremental heading harvest cache nevertheless does
not use that reasoning as a substitute for input completeness: it caches
post-rewrite rendered structure, so its key deliberately composes the shared
content digest with a fixed-size digest of the canonical documentation-link
resolution material. Resolution-only changes may therefore reharvest unchanged
ids. See
[heading-ids.md](heading-ids.md).

## Unchanged inputs

The following remain byte-for-byte unchanged:

- external URLs with a scheme, protocol-relative URLs, `mailto:` and `tel:`;
- image links, raw HTML tags/attributes, code spans, and fenced code;
- fragment-only/query-only destinations;
- non-Markdown files and uppercase/noncanonical extensions;
- missing graph targets remain literal during the pre-render rewrite; the
  published-output link audit still rejects a local destination that does not
  resolve to an intended output route;
- lexical or percent-encoded traversal, backslashes, malformed escapes, and
  paths that leave the content root;
- reference-style links and other forms outside the first inline-link parser.

There is no frontmatter opt-out key in this slice. The closed frontmatter
grammar remains unchanged, and absence of a policy field is the compatible
default.

## Safety and determinism

Public hrefs are built only from validated graph entity IDs and the canonical
URL-relative helper. The resolver never joins a public href as a filesystem
path. Traversal is rejected before graph lookup, including decoded dot/slash
escapes; rejected candidates remain literal. Output depends only on the body,
transitive include bytes, source/output paths, and frozen node order/content,
and does not mutate the graph.

Focused unit and HTML integration tests cover nested and root-relative links,
query/fragment preservation, titles and angle destinations, escaping,
structure-sensitive entity ids (including unbalanced parentheses and angle
brackets), escaped and nested inline-link activation, wiki-shaped bytes inside
and outside inline-code label spans, bounded opener-overflow recovery, valid
labels or titles containing include bytes, nested reference activation,
component-local definitions, reference-shaped bytes across
blank-line and lazy container boundaries, exclusions, code/fence/raw-HTML
boundaries, missing targets (including literal `.md` / `.mdx` routes at
publication), and traversal.
