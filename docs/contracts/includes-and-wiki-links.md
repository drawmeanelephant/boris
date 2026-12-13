# Includes and wiki-links (Boris-mediated)

**Status:** normative contract — HTML implemented (product v0.2+); IR 0.2 edge
publication implemented in Feature 8.1–F8.2
**Modules:** [`src/include.zig`](../../src/include.zig), [`src/wikilink.zig`](../../src/wikilink.zig),
wired from [`src/compile.zig`](../../src/compile.zig)  
**Related:** [html-output.md](html-output.md), [diagnostics.md](diagnostics.md),
[oliver-renderer.md](oliver-renderer.md), [scanner.md](scanner.md)

---

## Goals

- Expand Markdown includes and resolve wiki-links **in Zig before Oliver**.
- The renderer never reads files: includes are Boris-mediated (`{{include}}`),
  and Oliver has no filesystem access.
- Fail loud on missing targets, illegal paths, and include cycles.
- Include file bytes contribute to the parent page’s HTML cache fingerprint.
- Under historical IR schema `0.1.0`, include/reference edges were not published.
- Under IR schema `0.2.0`, validate these dependencies before freeze and publish
  direct `include` / `reference` edges plus the canonical reverse index defined
  by [ir-schema.md](ir-schema.md).

---

## Author syntax

### Includes

```markdown
{{include path/to/fragment.md}}
```

| Rule | Detail |
|------|--------|
| Form | `{{include` + whitespace + path + `}}` |
| Path | Content-root relative; segments `[A-Za-z0-9._-]`; no `..`, no absolute, no `\` |
| Target body | If target has closed frontmatter fences, use **body only** |
| Nesting | Includes may include further includes |
| Cycles | Hard error `EINCLUDECYCLE` |
| Missing | Hard error `EINCLUDEMISSING` |
| Code | No expansion inside fenced code blocks or matching backtick-run inline code spans |
| Discovery | Content-root directory **`includes/`** is **not** discovered as pages |

Recommended layout: fragment files under `content/includes/**`. Nested
directories named `includes` elsewhere (e.g. `guides/includes/`) remain normal
pages if they contain `.md` / `.mdx`.

### Wiki-links

```markdown
[[entity-id]]
[[entity-id|display label]]
[[entity-id#heading-id]]
[[entity-id#heading-id|display label]]
```

| Rule | Detail |
|------|--------|
| Target | Exact **entity id** (same space as `parent`) |
| Display | Optional `\|label`; default = page `title` if set, else entity id |
| Output | Rewritten to `[label](relative-href)` using HTML output paths; with fragment → `relative-href#fragment` |
| Missing entity | Hard error `EREFERENCEMISSING` |
| Missing heading | Hard error `EREFERENCEMISSING` (no silent fall-back to page-only URL) |
| Code | No rewrite inside fenced code or matching backtick-run inline code spans |
| Sections | `[[id#heading-id]]` — fragment is the **exact rendered heading `id`** on the target page; see [heading-ids.md](heading-ids.md) |

The scanner reserves brackets, `#`, `|` and line endings for wiki syntax.
Other punctuation belongs to the target and passes through the shared entity
id validator. For example, `[[x(y#one|wiki]]` refers to the complete id
`x(y`. Boris uses the same [destination escaping](documentation-links.md)
as ordinary links, so an unmatched parenthesis remains part of the href.

---

## Resolve order (HTML)

1. Fence- and inline-code-aware **include expansion** (depth limit 32 + cycle stack).
   [Documentation links](documentation-links.md) use the expanded code boundaries
   but rewrite only destinations authored by the root page.
2. Build per-page **heading id index** from Oliver-rendered body HTML (see
   [heading-ids.md](heading-ids.md)); used only to validate wiki fragments.
3. Fence- and inline-code-aware **wiki rewrite** against frozen graph nodes (+ optional fragment).
4. **Aside** tokenize.
5. **Oliver** render markdown segments.

Coordinator phases (discover, parent graph freeze, include plan, heading index,
fingerprint) stay sequential. Workers only render with precomputed deps.

---

## IR 0.2 dependency projection

IR dependency discovery is fence- and inline-code-aware and uses the same syntax, target
resolution, depth bound, and diagnostic categories as HTML planning. It runs
sequentially before graph freeze and does not render Markdown.

| Authored locus | Syntax | IR edge |
|----------------|--------|---------|
| Discovered page body | `{{include path}}` | `page:<entity-id>` → `source:<canonical-path>` (`include`) |
| Included source body | `{{include path}}` | `source:<locus-path>` → `source:<canonical-path>` (`include`) |
| Discovered page body | `[[entity-id]]` or `[[entity-id#heading]]` | `page:<source-id>` → `page:<target-id>` (`reference`) |
| Included source body | `[[entity-id]]` or `[[entity-id#heading]]` | `source:<locus-path>` → `page:<target-id>` (`reference`) |

The `page:` / `source:` notation above is explanatory shorthand. JSON uses
typed endpoint objects (`{"type":"page","value":"…"}`), as specified by
the IR contract.

- Edges represent direct active syntax only; nested/transitive dependency
  closure is recovered by reverse traversal.
- Repeated directives to the same target in one locus do not duplicate an edge.
- Syntax inside fenced code or matching backtick-run inline code spans produces
  no expansion, dependency edge, diagnostic, heading-target request, or
  fingerprint / incremental dirty-set input.
- Wiki labels and heading fragments do not affect edge identity (still page→page).
- Include targets remain source endpoints and are not discovered as page nodes
  merely because they occur in the IR graph.
- Any include/wiki diagnostic prevents `graph.json` publication, matching other
  graph validation failures.

---

## Fingerprints

Page fingerprint inputs (see `cache.computePageFingerprint`) include:

- Source file bytes (directives still present in source).
- Transitive include **file** bytes (stable path order).
- Compact **reference material** for wiki targets: entity id, output path, and
  title, sorted by id. Targets are the **union** of wiki-links in the page body
  **and** in every transitive include fragment body (`referenceMaterialMulti`).
  A title/path rename of a page that is only wiki-linked via an include still
  dirties the including parent.
- Layout bytes and optional site-nav material when `{{nav}}` is present.

---

## Diagnostics

| Code | When |
|------|------|
| `EINCLUDESYNTAX` | Malformed `{{include …}}` |
| `EINCLUDEMISSING` | Target path not found / unreadable |
| `EINCLUDECYCLE` | Transclusion cycle (or depth exceeded) |
| `EREFERENCESYNTAX` | Malformed `[[…]]` (including empty `#` fragment) |
| `EREFERENCEMISSING` | Wiki target entity id not in graph, **or** fragment not among target’s rendered heading ids |
| `EINVALIDPATH` | Illegal include path segments |

HTML path emits **structured** text diagnostics via `diag.formatText`:

```text
error: EINCLUDEMISSING: path/to/page.md:line:col: message [remediation]
```

- Codes above map from include/wiki failures (not bare `@errorName`).
- Fields are **retain-owned** (copied into fail buffers / duped for print; no
  views into temporary include file bytes).
- **Locus:** nested include/wiki failures report the fragment path where the
  directive or wiki-link actually appears (e.g. `includes/outer.md:2:1`), not
  only the parent page. Root-page failures keep the page source path.
- Line/column are 1-based positions in the locus file. Count any closed
  frontmatter lines in that file when determining the line number.
- Printed at **plan-time** (`SharedCompileState` transitive include collect) and
  at **render-time** (expand / wiki rewrite) and fingerprint wiki material when
  a missing/malformed reference is discovered.
- Process exit **1** for content failures. CLI does not re-print a generic
  `IncludeFailed` / `ReferenceFailed` / `GraphValidationFailed` line after a
  structured diagnostic has already been written.

---

## Non-goals (this contract)

- Renderer-native includes or wiki plugins (Oliver has no such features).
- Soft warnings for broken links.
- Re-implementing Oliver heading slug rules in Zig (see [heading-ids.md](heading-ids.md)).
- Emitting internal `layout` or `asset` dependency kinds in IR 0.2.
- Fragment-aware IR edge kinds or schema changes.
