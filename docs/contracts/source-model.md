# Canonical source model (`boris scan`)

**Status:** normative contract — implemented first slice  
**Module:** `src/source_model.zig` (projection), `src/pipeline.zig` (canonical
compile input), `src/parser.zig` (frontmatter authority), `src/cli.zig` /
`src/main.zig` (command surface)  
**Machine schema:** [`schemas/boris-source-model-1.0.0.schema.json`](schemas/boris-source-model-1.0.0.schema.json)

`boris scan` is the canonical machine-readable **source-facing** model of one
content tree. It exists so audit tools, editors, and migrations can consume
Boris's own scanner, bounded frontmatter parser, identity rules, graph input,
and diagnostics without cloning Markdown or frontmatter grammar. It is not a
second parser and it is not publication IR.

```text
boris scan [--input DIR] [--format json] [--textile | --cooklang] [--quiet]
```

## Surface and lifecycle rules

1. The command writes exactly one UTF-8 JSON document to stdout. It has no
   output-file selector and never writes `dist/`, `.boris/`, cache, RAG,
   context, RSS, or source files.
2. `--format json` is accepted for explicitness. JSON is the only scan
   representation in schema `1.0.0`; any other `--format` value is a usage
   error (exit 2).
3. The projection is read-only. Publication/projection selectors, watch mode,
   reports, timings, targets, HTML state, and output-path selectors conflict
   with `scan` and are usage errors.
4. Exit classes are unchanged: `0` when validation succeeds, `1` for content
   or graph validation failure, `2` for usage errors, and `3` for I/O/system
   failure. Unlike `graph`, scan still emits its JSON document for class 1 and
   for per-file class-3 read failures whenever the compile result itself can
   be constructed; the document carries `ok:false` and diagnostics. If the
   compile or render cannot be constructed at all, no partial JSON object is
   invented.
5. Human diagnostics may also be written to stderr. stdout remains the single
   machine document.

## Provenance and determinism

The root object keys are emitted in stable order:

```text
format, schemaVersion, borisVersion, compiler, vcsRevision, contentRoot,
inputFormat, ok, graphFrozen, pageCount, errorCount, pages, edges, diagnostics
```

- `format` is `boris-source-model`.
- `schemaVersion` is `1.0.0`. This schema is source-facing and is versioned
  independently of publication IR (`manifest.json` / `graph.json`). A breaking
  source-model change requires a deliberate schema-version change; consumers
  must not infer compatibility from the publication IR version.
- `borisVersion` is the product version (`2026.12.0` on this line) and
  `compiler` is the base compiler id (`boris/2026.12.0` on this line).
- `vcsRevision` is the opaque baked build revision token, or `""` when the
  binary was built without one. It is provenance only and is never part of the
  compiler id.
- `contentRoot` is the exact `--input` label supplied for the run (default
  `content`); it is not canonicalized to an absolute or host-specific path.
- `inputFormat` is the whole-tree input mode: `markdown`, `textile`, or
  `cook`.
- Re-running the same binary with the same input label and unchanged input
  bytes must produce byte-identical stdout.

## Pages and identity

`pages` contains one entry for every scanner-discovered page in canonical
scanner order, including pages whose parse or validation failure prevents
promotion into the graph node list. `pageCount` is the length of this array.

Each page carries:

- `id`: the canonical identity after applying the frontmatter `id` override
  when that override was accepted by the bounded parser; otherwise the
  path-derived identity.
- `pathId`: the identity derived from the content-root-relative source path
  before any override.
- `idSource`: `path` or `frontmatter`.
- `sourcePath`: the canonical content-root-relative source path.
- `inputFamily`: `md`, `mdx`, `textile`, or `cook`, according to the exact
  source extension and selected input mode.
- `parent` and `relations`: projections of normalized frontmatter fields.
  They are present even when later graph validation rejects their targets.

Discovery order, identity derivation, path spelling, extension case, and
duplicate-id retention remain governed by [scanner.md](scanner.md) and
[identity-and-paths.md](identity-and-paths.md). Scan does not derive a second
identity rule.

## Frontmatter evidence

Each page has `frontmatter.present`, `frontmatter.complete`, `keys`, and
`normalized`.

- `present` means the source began with a recognized frontmatter fence.
- `complete` means the bounded parser consumed the frontmatter without a hard
  parser diagnostic. Body adapter/component diagnostics do not make the
  frontmatter incomplete.
- `keys` is audit evidence for physical field lines in author order up to the
  parser's fail-fast boundary. Each entry has the raw `key` (or `null` for a
  malformed line with no key token), `normalizedKey`, `recognized`, `status`,
  and 1-based `line`/`column`.
- `status` is `accepted`, `malformed`, or `unknown`. `accepted` means the key
  and value were consumed by the parser. `unknown` means the key is outside
  the closed key set. `malformed` means the line or value violated the bounded
  grammar.
- `servings`, `serves`, and `yield` are one canonical key. Their raw spelling
  remains in `key`; `normalizedKey` is `servings`.
- `normalized` contains only values accepted before the fail-fast boundary.
  Absent fields are null (or empty arrays for `tags`/`relations`). Accepted
  `servings` is the normalized object `{count, authored}`; `count` is the
  leading positive integer and `authored` is the raw source spelling.

The parser is intentionally fail-fast. Therefore keys after the first hard
frontmatter diagnostic are not represented as recognized, unknown, or
malformed; their absence is itself bounded by `complete:false` and by the
diagnostic span. Scan must not continue with a second or speculative parser to
fill in those lines. The bounded grammar remains governed by
[frontmatter.md](frontmatter.md); this contract adds only the evidence
projection of the one canonical parser.

## Edges

`edges` is a deterministic de-duplicated array sorted by `type`, `from`, `to`,
then `relation`. Entries use the same endpoint shape as the canonical
dependency graph (`{type,value}` with endpoint type `page` or `source`).

Supported first-slice types:

- `parent`: declared frontmatter parent edge (`page` → `page`, `relation:null`);
- `semantic`: declared frontmatter semantic relation (`page` → `page`, with
  `relation` set to the authored kind);
- `include`: validated direct include dependency (`page` → `source`);
- `reference`: validated wiki-link/page reference dependency (`page` → `page`).

Parent and semantic entries are **declared source edges** and are emitted even
when graph validation later rejects them. Include/reference entries are
available only after dependency resolution runs; when an earlier hard failure
prevents that phase, they are absent rather than guessed. Graph validation and
freeze semantics remain governed by [ir-schema.md](ir-schema.md),
[semantic-relations.md](semantic-relations.md), and
[includes-and-wiki-links.md](includes-and-wiki-links.md). `graphFrozen` reports
whether that canonical graph froze; scan does not freeze or repair a second
graph.

## Diagnostics

`diagnostics` is the canonical compiler diagnostic list, sorted exactly as
specified in [diagnostics.md](diagnostics.md), with the same stable codes,
messages, source paths, and 1-based line/column spans. `errorCount` counts
error-severity entries in that list. Scan must not translate parser or graph
diagnostics into a second vocabulary.

## Non-goals and consumer guidance

- Scan does not emit Markdown body bytes, rendered HTML, publication routes,
  output paths, or publication artifacts.
- Scan is not a validation-success artifact: consumers must inspect `ok`,
  `graphFrozen`, `errorCount`, and diagnostics rather than treating JSON
  emission as success.
- A missing page in downstream graph-dependent publication IR does not mean
  the source was undiscovered; malformed sources remain in `pages` here.
- Consumers must key compatibility on `format` plus `schemaVersion`, not on
  publication IR schema versions.
