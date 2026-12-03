# Frontmatter grammar (v0.1)

**Status:** normative contract — **implemented** on the shared IR/RAG compile path  
**Module:** `src/parser.zig` (product frontmatter); pipeline invokes parse before
Aside tokenize and graph validation.

**Machine-readable twin:** the parsed field set as a JSON object is published
as [`schemas/boris-frontmatter-1.schema.json`](schemas/boris-frontmatter-1.schema.json)
(draft 2020-12). Frontmatter source is not JSON, so tools convert parsed
fields to that object shape before validating — the same conversion the
schema-conformance test applies to every fixture tree. Key order is
irrelevant; the closed key set (`additionalProperties: false`) and the
bounds below are normative.

Two caveats for schema consumers, because JSON Schema cannot express the
parser's exact rules:

1. **Length units.** The schema's `maxLength` counts **Unicode code points**
   (JSON Schema semantics); the parser's limits in the bounds table are
   **UTF-8 bytes**. A multibyte value can therefore pass the schema and still
   exceed the parser's byte bound — treat the parser as the authority and the
   schema as a looser pre-check.
2. **Calendar validity.** The `published_at` pattern checks shape only; the
   parser additionally requires a **real Gregorian calendar date** (via
   `rss_date.parse`, e.g. `2026-02-29T…` is rejected). Editors validating
   against the pattern alone will not catch invalid calendar dates.

Boris frontmatter is a **deliberately closed, bounded grammar**. It is **not**
general YAML and must never be documented or implemented as “YAML support.”
Implementations must not grow into a YAML 1.1/1.2 subset by accident.

---

## Encoding and BOM policy

1. Source must be **valid UTF-8** before any frontmatter or body handling.
2. **BOM policy (chosen):** a leading UTF-8 BOM (`EF BB BF`) is **rejected**
   (never stripped, never tolerated mid-file as a “second BOM”) →
   [`EINVALIDUTF8`](diagnostics.md). There is no “optional one BOM” mode.
3. Invalid UTF-8 sequences **anywhere** in the file → [`EINVALIDUTF8`](diagnostics.md).
4. Line endings: **LF** and **CRLF** are accepted on fence and field lines.
   Isolated CR without LF is treated as part of the line content (not a line
   break). Body bytes after the closing fence are returned **verbatim** (no
   line-ending rewrite).

---

## Machine evidence projection

The parser remains the single authority for this grammar. `boris scan` may
project per-key evidence (`accepted`, `malformed`, `unknown`; raw and
normalized key spellings; source line/column) and the accepted normalized
values that precede its fail-fast diagnostic. That projection is descriptive
evidence, not permission for a second parser: no consumer or implementation
may continue scanning a rejected frontmatter block with another grammar to
invent additional Boris keys. The projection contract and schema are owned by
[source-model.md](source-model.md).

## Ownership of parsed metadata

At the parser layer, field values (`id`, `title`, `parent`, `published_at`,
`summary`, tag tokens, and the
body slice) are **views into the caller-supplied source buffer**. The parser
does not allocate copies of field text. Callers that need durable storage
(PageDb / retain arena) must **dupe** before releasing the source buffer.

---

## Presence and fences

Frontmatter is **optional**.

- Recognized **only** when an opening fence is a **complete first line** of the
  file: exactly `---` at **byte zero / column zero** (optional trailing `\r`
  before the line’s `\n`). Because BOM is rejected first, “byte zero” is also
  the first content byte of a BOM-free file.
- Files that do not begin that way have **no** frontmatter; the entire file is
  body (`body_offset` = `0`).
- A leading space (or any non-fence first line) means “no frontmatter” — **not**
  an error.
- Closing fence: a complete line that is exactly `---` at column zero
  (optional trailing `\r`).
- Body begins at the first byte after the closing fence’s newline (the byte
  immediately following `\n`, including when the line was `---\r\n`).
- Missing closing fence ⇒ unclosed frontmatter → [`EFRONTMATTER`](diagnostics.md).
- A file that is only `---` (no newline / no close) is unclosed →
  [`EFRONTMATTER`](diagnostics.md).
- Empty frontmatter (open + immediate close) is valid; fields default as below.

```text
---
<zero or more field lines>
---
<body bytes…>
```

---

## Field lines

Each non-empty line inside the fences is a **field**:

```text
key: value
```

Informal grammar:

```text
field      := key ":" [ " " | "\t" ]* value-part
key        := <non-empty token without leading indent>
value-part := plain | dquoted | tags-list | relations-list
                                             ; bounded lists only on their named keys
plain      := <non-empty run; leading/trailing space/tab trimmed>
dquoted    := '"' <chars without raw "> '"'
tags-list  := "[" [ tag-item ( "," tag-item )* ] "]"
tag-item   := plain-token | dquoted
relations-list := "[" [ relation ( "," relation )* ] "]"
relation   := relation-kind "=" entity-id
```

### Rules

1. **One-line scalars only.** No multiline values, no continuation lines.
2. **First `:` on the line** separates key from value. Further `:` characters
   belong to the plain value (`title: Foo: Bar` → value `Foo: Bar`).
3. Keys are **case-sensitive**.
4. Empty or whitespace-only lines are skipped.
5. Lines without `:` ⇒ malformed field → [`EFRONTMATTER`](diagnostics.md).
6. Lines with leading space/tab ⇒ nested mapping form ⇒ **unsupported** →
   [`EFRONTMATTER`](diagnostics.md).
7. Lines starting with `- ` ⇒ YAML sequence form ⇒ **unsupported**.
8. Inline comments (`# …`) are **not** supported; `#` is ordinary value text.
9. **Duplicate keys** (same recognized key twice) ⇒ hard error →
   [`EFRONTMATTER`](diagnostics.md) (subcategory: duplicate key).
10. **Unknown keys** ⇒ hard error → [`EFRONTMATTER`](diagnostics.md). The key
    set is closed; no silent “extras for forward compatibility.”

### Quoted values

| Form | Behavior |
|------|----------|
| Plain | Trim leading/trailing ASCII space/tab; must be non-empty after trim |
| Double-quoted `"…"` | Surrounding `"` stripped; **no** escape sequences; embedded raw `"` illegal; empty `""` illegal |
| Single-quoted `'…'` | **Rejected** (do not partially parse) |

### Explicitly rejected YAML-looking forms

Do **not** half-parse these; emit [`EFRONTMATTER`](diagnostics.md):

- Nested mappings (indented keys)
- Block scalars (`|` and `>` as the value)
- Anchors / aliases (`&name`, `*name`)
- Flow mappings `{ … }`
- Flow sequences `[ … ]` on any key **except** the deliberately supported
  `tags: [ … ]` and `relations: [kind=target, …]` forms
- Multiline scalar forms
- Multiple documents mid-file

---

## Canonical author-facing keys (closed set)

Exactly these nine keys are accepted. This is still a closed grammar, not
open YAML. The ninth key is a documented Cooklang-convention exception.

| Key | Required | Value | Notes |
|-----|----------|-------|-------|
| `id` | no | plain/dquoted entity id | Override path-derived id; shape rules in [identity-and-paths.md](identity-and-paths.md) |
| `title` | no | plain/dquoted string | ≤512 UTF-8 bytes |
| `parent` | no | plain/dquoted entity id | Foreign key to a direct parent page; ≤255 bytes |
| `status` | no | `draft` \| `published` \| `archived` | Exact spellings only. Eligibility is projection-specific: on the default HTML target a draft is emitted but not advertised (see [html-output.md](html-output.md) § Status gating); Standard.site, Nostr, RSS, sitemap, and search exclude drafts; IR and RAG keep every page. |
| `tags` | no | `[a, b, "c"]` only | Bracket list; plain or double-quoted items |
| `relations` | no | `[kind=target, …]` only | ≤128 bounded semantic relations; token grammar and validation in [semantic-relations.md](semantic-relations.md) |
| `published_at` | no | `YYYY-MM-DDTHH:MM:SSZ` | Explicit UTC calendar time only; requires `summary` when present |
| `summary` | no | plain/dquoted string | One line, 1–1,024 UTF-8 bytes; may occur without `published_at` |
| `servings` | no | leading positive integer, optional units | Cooklang convention count; see below |

### Cooklang exception: `servings` / `serves` / `yield`

Cooklang [canonical metadata](https://cooklang.org/docs/conventions/) names
`servings`, `serves`, and `yield` as the keys for “how many people this is
for,” used to scale quantities. Boris accepts those three **author spellings**
as one field. They are not a second grammar and they do not open the door:

- The stored field is always `servings`.
- `serves` and `yield` are input aliases for that same field. Two of them on
  one page is a duplicate key → [`EFRONTMATTER`](diagnostics.md).
- The value is a **leading positive integer**, optionally a space/tab and
  units text (`2`, `15 cups worth`). `0`, `many`, `2.5`, and `1/2` fail.
- Missing `servings` means current count **1** at `recipe-scale --servings`
  time. The page still builds.
- Every other Cooklang metadata name stays unknown: `source`, `author`,
  `course`, `locale`, `time`, `prep time`, `cook time`, `difficulty`,
  `cuisine`, `diet`, `image`, and the rest → [`EFRONTMATTER`](diagnostics.md).
- `servings` is not written into `graph.json`. Scale remains a command
  ([cooklang-compatibility.md](cooklang-compatibility.md)).

This is **not** Astro-style open YAML. Adding another Cooklang metadata name
requires the same explicit contract change.

### Forbidden key names and forms

Implementations **must not** accept or silently map:

| Forbidden | Reason |
|-----------|--------|
| `parentEntry` | Legacy alias — **not** part of v0.1 compiler grammar |
| `parent_entry` | Legacy alias — **not** part of v0.1 compiler grammar |
| `aliases` | Out of scope |
| YAML anchors / aliases | Out of scope |
| Multiline scalars | Out of scope |
| Nested objects / mappings | Out of scope |
| Arbitrary extra keys | Closed set only |

If content uses `parentEntry` or `parent_entry`, the compiler treats them as
**unknown keys** → [`EFRONTMATTER`](diagnostics.md).

### Migration / compatibility note (`parent` vs legacy names)

| Surface | Behavior |
|---------|----------|
| **Author source frontmatter** | Sole key: **`parent`**. New content, fixtures, and features must use `parent`. |
| **Product parse path** (`src/parser.zig`) | Shared by IR, RAG **input**, and experimental HTML. `parentEntry` / `parent_entry` are **not** aliases: they fail as unknown keys → [`EFRONTMATTER`](diagnostics.md). No silent map to `parent`. |
| **IR JSON** | Field name is always `parent` (never `parentEntry`). |
| **RAG export** | Catalog column and exported page metadata may use the name **`parent_entry`** for the same parent entity-id string (or `""`). That is **export packaging only**, not author grammar. See [rag-export.md](rag-export.md). |
| **Non-product tools** | Standalone review and migration tools may inspect source for reporting, but they are not author-grammar authorities and must not accept a dialect that the product parser would reject. Prefer `parent` only. |

Historical notes and older code sometimes described a second dialect that accepted `parentEntry` on HTML/RAG helpers. **Active product source input does not.** Accepting those keys as aliases would not change Trunk/Satellite semantics (same foreign-key id string), but would create a dual grammar that can diverge — which this contract forbids.

There is **no** scheduled removal date in repository planning material for the RAG export field name `parent_entry` (catalog schema). Author-key rejection of `parentEntry` / `parent_entry` is already the product behavior.

---

## Role of `parent` (field-level)

| Condition | Role after resolution |
|-----------|------------------------|
| `parent` omitted or null | **Trunk** |
| `parent` present (non-empty entity id) | **Satellite** |

Further graph rules (missing parent, self-parent, cycles, duplicate ids) are
specified in [ir-schema.md](ir-schema.md) and
diagnostics in [diagnostics.md](diagnostics.md).

A **Trunk** has no `parent` field (or omits it). A **Satellite** has exactly
one `parent` naming another page in the hierarchy. A Satellite may itself have
Satellites; parent chains are finite and must be acyclic.

---

## Defaults when frontmatter is absent or a key is omitted

| Field | Default |
|-------|---------|
| `title` | `null` — **not** derived from filename or Markdown headings in v0.1 |
| `parent` | `null` → page is a **Trunk** (role resolution is a later stage) |
| `id` | `null` at parse time; pipeline later uses path-derived entity id ([identity-and-paths.md](identity-and-paths.md)) |
| `status` | `null` (unset) |
| `tags` | empty list |
| `published_at` | `null` |
| `summary` | `null` |
| `servings` | `null` (scale treats missing current as `1`) |

### Empty page with no frontmatter

Allowed. Example: a file whose entire contents are empty, or only body text
with no opening `---` fence.

| Property | Expected |
|----------|----------|
| Frontmatter | absent |
| `bodyOffset` | `0` |
| `id` | path-derived (e.g. `empty-no-fm.md` → `empty-no-fm`) |
| `title` | `null` |
| `parent` | `null` |
| `role` | `trunk` |
| `status` | `null` |
| `tags` | `[]` |

---

## Body

Everything after the closing fence (or the entire file if no frontmatter) is
**opaque body bytes** for the metadata / IR stage. Markdown AST, render,
and component tokenization (`<Aside>`) are **out of scope** for the v0.1 IR
compiler surface.

---

## Limits (normative bounds)

All limit overflows use a **stable category** (not a distinct code per limit).
Unless noted, overflow → [`EFRONTMATTER`](diagnostics.md).

| Limit | Bound | On overflow |
|-------|------:|-------------|
| Total source size accepted by parser | 1 MiB (1 048 576 bytes) | [`EFRONTMATTER`](diagnostics.md) |
| Frontmatter block bytes (inside fences, excluding fence lines) | 64 KiB | [`EFRONTMATTER`](diagnostics.md) |
| Frontmatter field count (non-blank field lines) | 32 | [`EFRONTMATTER`](diagnostics.md) |
| Title bytes | 512 | [`EFRONTMATTER`](diagnostics.md) |
| Summary bytes | 1,024 | [`EFRONTMATTER`](diagnostics.md) |
| Servings value bytes | 64 | [`EFRONTMATTER`](diagnostics.md) |
| Entity id / parent value bytes | 255 | length → [`EFRONTMATTER`](diagnostics.md); illegal **id** shape → [`EINVALIDPATH`](diagnostics.md) |
| Tag count | 32 | [`EFRONTMATTER`](diagnostics.md) |
| Tag token bytes (after quote strip) | 64 | [`EFRONTMATTER`](diagnostics.md) |

Constants live on `page.zig` (`max_source_bytes`, `max_frontmatter_bytes`,
`max_frontmatter_fields`, `max_title_bytes`, `max_summary_bytes`,
`max_servings_bytes`, `max_entity_id_bytes`, `max_tag_count`, `max_tag_bytes`)
and are re-exported by `parser.zig`.

Authoring-page readers enforce the total-source bound before parsing: they
allocate at most `max_source_bytes + 1` bytes, with the extra byte preserving
the parser's stable `EFRONTMATTER` oversized-source diagnostic. Include
fragments retain their separate expansion budget.

---

## Examples

Valid:

```markdown
---
id: guides/intro
title: Introduction
status: published
tags: [guide, intro]
---

# Body starts here
```

Valid satellite:

```markdown
---
title: Intro Tips
parent: guides/intro
---
```

Valid (no frontmatter):

```markdown
# Just a page
```

Invalid (unknown key):

```markdown
---
title: X
category: docs
---
```

Invalid (nested mapping):

```markdown
---
title:
  en: Hello
---
```

Invalid (legacy parent alias — unknown key):

```markdown
---
parentEntry: guides/intro
---
```

---

## Explicit non-support

- YAML 1.1 / 1.2 parsers
- Nested keys, multi-line strings, multiple documents mid-file
- Arbitrary extra keys for forward compatibility
- Escape sequences inside double quotes
- Single-quoted scalars
- `parentEntry` / `parent_entry` aliases
- Full Markdown / MDX / executable component frontmatter
