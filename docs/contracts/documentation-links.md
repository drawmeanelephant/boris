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
not an HTML string substitution pass. It runs on the root page body before
include expansion, component tokenization, and rendering. That ordering
keeps relative paths anchored to the page that authored them.

The first slice rewrites links in the root page body. Links introduced by an
`{{include …}}` fragment retain their fragment-local source context only in the
include subsystem and are therefore left unchanged until a provenance-aware
include rewrite is designed.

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
openers, nested inline links, and reference links. An escaped opening bracket
(`\[label](target.md)`) is literal text, not a link candidate. When otherwise
valid links nest, the inner link is the active one and an outer non-image
opener is inactive, so Boris must not rewrite the outer destination as though
it were the active link. The pre-render scan recognizes full, collapsed, and shortcut reference
forms when their labels resolve to root-level link-reference definitions in the same
pre-include body, using Unicode full case folding and whitespace collapse for
label matching. An unrelated definition therefore does not suppress a valid
outer inline link, while a resolving nested reference does. Rewriting may be
more conservative than recognition — multiline labels and labels containing
Boris wiki-link tokens (which become links before Oliver runs) are left
byte-for-byte unchanged — but mere include bytes or unrelated bracket shapes
are not proof of reference activation, and a conservative nonrewrite must not
make an inactive outer link look active. Include expansion happens after this
scan, so reference structure introduced by include bytes is outside this
slice, as are reference definitions inside container blocks when honoring
them would require Oliver's full block parser. Image destinations are never
rewritten, although image openers still participate in bracket nesting.

For a correctly recognized inline link, destination bytes are not link text;
for escaped and inactive nested forms, Boris leaves the authored bytes as
Oliver's literal/non-link structure. Those are the properties that protect
heading-derived ids. The incremental heading harvest cache nevertheless does
not use that reasoning as a substitute for input completeness: it caches
post-rewrite rendered structure, so its key deliberately includes the canonical
documentation-link resolution material in addition to the shared content
digest. Resolution-only changes may therefore reharvest unchanged ids. See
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
source/output paths, and frozen node order/content, and does not mutate the
graph.

Focused unit and HTML integration tests cover nested and root-relative links,
query/fragment preservation, titles and angle destinations, escaping,
structure-sensitive entity ids (including unbalanced parentheses and angle
brackets), inline/reference activation and Unicode label folding, valid labels
or titles containing include bytes, exclusions, code/fence/raw-HTML boundaries,
missing targets (including literal `.md` / `.mdx` routes at publication), and
traversal.
