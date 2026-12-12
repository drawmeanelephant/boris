# Publication artifact inventory (schema v1)

**Status:** normative first runtime-evidence slice for one HTML target.

The publication artifact inventory records the Boris-owned payload files that
the HTML target transaction is about to commit. It is a declared inventory of
committed bytes, not a proof pack, quality score, check report, or deployment
manifest.

## Output and scope

Each selected HTML target publishes:

```
{target}/_boris/proof/artifacts.json
```

The inventory covers the current HTML transaction's:

- HTML pages;
- theme assets;
- content-local page assets;
- static passthrough files (when a static directory is declared, #804);
- rendered search index; and
- XML sitemap when sitemap publication is selected.

When a hosted publication identity is configured, these generated HTML and
sitemap bytes pass the pre-commit publication-location gate as part of the
same transaction. The inventory records exact local target bytes; it does not
add a deployment URL field or claim that the deployed host served them.

The shared record vocabulary also reserves `rss` and `llms` kinds for a future
coordinated HTML publication transaction. The current standalone `--rss` and
`--llms` commands have separate publication transactions and do not write this
HTML-target inventory. They remain separate projections rather than being
silently inferred from their standalone outputs.

IR, RAG, and Context Bundle outputs are not included in this first inventory.
The current coordinator does not commit them in the same target transaction;
their projection contracts remain independent.

The inventory file does not inventory itself, nor any later proof-pack
envelope, check, claim, limitation, or touch-map file. A later envelope may
inventory evidence files as a separately versioned artifact. Every
compiler-reserved evidence, presentation, temporary, and recovery path under
`_boris/proof/` is rejected as a producer-owned path, including the inventory
and checks reports, claims and touch-map reports, the proof-pack JSON/HTML
pair, and their temporary and recovery siblings.

## Format

The root object is `boris-publication-artifacts`, schema version `1`, with the
fixed key order shown here:

```json
{
  "format": "boris-publication-artifacts",
  "schema_version": 1,
  "target": "public",
  "artifacts": [
    {
      "path": "guides/install.html",
      "kind": "html-page",
      "producer": "html-render",
      "required": true,
      "status": "committed",
      "bytes": 4567,
      "sha256": "lowercase-64-hex-digest",
      "format_version": null,
      "dimensions": null,
      "semantics": "static",
      "advertised": true
    }
  ]
}
```

The published schema is [`publication-artifacts-1.schema.json`](schemas/publication-artifacts-1.schema.json).
Every first-slice record has these fields, in this order (the `dimensions`, `semantics`, and `advertised` keys are optional-on-parse so inventories written before they existed round-trip as `null`):

| Field | Meaning |
|---|---|
| `path` | Target-relative path using `/`; never an absolute or staging path. |
| `kind` | Closed stable kind name such as `html-page`, `theme-asset`, `content-asset`, `rendered-search`, `sitemap`, `rss`, `llms`, or `static-file`. |
| `producer` | Plain stable producing phase name, not arbitrary prose. |
| `required` | Whether the selected publication requires this payload. |
| `status` | First-slice records are `committed`; the vocabulary also reserves `omitted-by-plan` and `not-applicable` for later plan-aware inventories. |
| `bytes` | Exact byte length of the payload bytes read for the transaction. |
| `sha256` | Lowercase hexadecimal SHA-256 of those exact bytes. |
| `format_version` | A known producer format/schema version, or explicit `null` when the payload has no such version. |
| `dimensions` | Pixel `{width, height}` for image assets where determinable from the payload header (PNG, GIF, WebP, JPEG, SVG); `null` for non-images, unsupported formats, and malformed headers. |
| `semantics` | Explicit asset ownership semantics: `static` for theme-owned `assets/` files and declared `static.dir` passthrough files copied verbatim, `content-reference` for content-local `.assets/` trees owned by page content and pointed at by rewritten Markdown destinations, or `null` for non-asset records such as rendered pages and projections. |
| `advertised` | Publication-surface eligibility (#752): `false` marks an emitted `html-page` that is deliberately unadvertised (`status: draft`) — committed HTML excluded from public projections such as search and sitemap; `true` for every other rendered page; `null` for non-page records. |

Records sort by target-relative `path` using bytewise ordering, then by `kind`
when a future producer vocabulary permits multiple records at one path.
Duplicate paths are rejected under the portable filesystem key defined in
[identity-and-paths](identity-and-paths.md); segment-wise file-vs-directory
overlap is rejected as an invalid inventory path. Object key order, array
order, path separators, and lowercase digest encoding are deterministic.

Strict parsing applies to current inventory evidence. A narrower migration
compatibility parser may read a prior committed inventory under the byte-exact
path rules accepted before portable-key hardening solely to recover prior
artifact cleanup ownership, protected scan candidates, and v6→v7 HTML
retirement corroboration; it never validates current evidence and never permits
newly produced colliding outputs. Even a successful migration parse is only
ownership evidence, not deletion authority: producer-selected cleanup must
still match the requested canonical kind/producer, exact byte count and SHA-256
against the confined live candidate, and the current-output runtime-conflict
decision before deleting or moving anything. Scan cleanup treats any committed
record at the exact scanned path—or a record whose path resolves to the same
runtime filesystem object—as a protected candidate under the same byte/digest
and runtime-conflict proof, while truly unrecorded namespace candidates remain
scan-owned. During the v6→v7 cache migration, a valid legacy cache output path
additionally acts as same-run protection evidence only: it never authorizes
deletion, but it prevents another cleanup kind or pass from overriding the
migration proof's fail-closed decision. Protection applies to the exact legacy
spelling and to filesystem spellings resolving to the same runtime object.
That transitional protection ends with the successful v7 commit; subsequent
runs apply the ordinary current-inventory scan ownership rules.

## Authoritative collection

The inventory is assembled from producer facts already held by the compiler:

| Payload | Authoritative source | Byte source | Producer |
|---|---|---|---|
| HTML page | PageDb `output_path` | staged page, or live target for a valid incremental cache hit | `html-render` |
| Theme asset | loaded theme asset inventory | newly staged asset | `theme-assets` |
| Content-local asset | loaded sibling-asset inventory | newly staged asset | `content-assets` |
| Rendered search | `search_index.output_path` | newly staged search file | `rendered-search` |
| Sitemap | selected sitemap path | newly staged sitemap file | `sitemap` |
| Static passthrough file | declared static directory inventory | newly staged file | `static-files` |

The collector does not crawl the target directory, parse human reports, infer
artifacts from directory names, or claim unrelated deployment-owned files.
Generated projections and copied assets are stage-only inputs: a stale live
file cannot satisfy a new selected record. Cached HTML is the deliberate
exception because incremental publication reuses the exact live page bytes.

Removed pages and stale assets are absent because the inventory is built from
the current PageDb and current producer inventories, not from the previous
target tree.

## Transaction and failure behavior

The inventory is collected after selected producers have staged their bytes and
before `publishStageTree` commits the target. `artifacts.json` is itself
atomically staged under the target-owned `_boris/proof/` namespace and then
committed last by the same target transaction, after every other staged payload
replacement succeeds. Therefore:

- a render, asset, search, sitemap, inventory-write, or target-commit failure
  does not replace a prior valid inventory;
- a successful incremental build emits the complete current inventory,
  including cached pages, rather than only dirty records;
- a successful rebuild omits removed pages and stale assets;
- sequential, parallel, clean, and no-change incremental builds use the same
  producer paths and exact bytes, so their inventories are byte-identical when
  payload bytes are identical; and
- the inventory is deferred until the final staged payload replacement, but
  the underlying HTML publisher is per-file rather than a whole-tree rollback
  journal. A mid-tree target-commit failure can therefore leave an earlier
  payload replacement visible beside the prior inventory; that failed run is
  not a successful publication and must be rerun; and
- the normal staged-publish and cross-volume limitations documented by the
  [HTML output contract](html-output.md) continue to apply. No stronger
  universal filesystem atomicity claim is made here.

The inventory is visible with `status: "committed"` only after the surrounding
target commit succeeds. A failed pre-commit collection or write removes only
the current stage and leaves the previous target untouched.

## Projection boundary

This inventory says which Boris-owned payload bytes were committed and who
produced them. It does not establish semantic correctness, link integrity,
accessibility, schema conformance, deployment correctness, prose quality, or
universal reproducibility. Those are independent checks and claims governed by
the [publication model contract](publication-model.md) and each projection's
own contract.
