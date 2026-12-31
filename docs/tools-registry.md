# Tools registry

One table mapping every `tools/` member to its build wiring, product coupling,
CI lane, and audience. It complements
[`SOURCE-MAP.md`](SOURCE-MAP.md) (which maps `src/`): a reader should not have
to open each `build.zig` to learn which tools are product surfaces and which
are standalone.

## Coupling classes

| Class | Meaning |
|-------|---------|
| **product CLI** | Built by the root `build.zig`; ships from the repository root |
| **in-process product-module import** | Imports product `src/*.zig` modules directly into its own build graph (shares code with the product, not with the `boris` binary) |
| **product-binary black-box** | Never imports product code; spawns a built `boris` executable as a child process |
| **fully standalone** | No product-module import and no `boris` binary dependency |

## Registry

| Tool | Binary | Build wiring | Coupling class | CI lane | Audience | Why it exists |
|------|--------|--------------|----------------|---------|----------|---------------|
| [`benchmark/`](../tools/benchmark/) | `boris-benchmark` | own `build.zig` | product-binary black-box (builds and snapshots `boris` in `ReleaseFast` and spawns it as a child process) | `benchmark-gate` (Linux-only ReleaseFast lane; gate `scripts/gate-benchmark.sh`), required in `ci` | compiler & performance maintainers | Deterministic corpus runner, `--timings` phase/counter collection, ReleaseFast CI regression gate (`check`), and auditable baseline maintenance (`update-baseline`) |
| [`bloodmark-parser/`](../tools/bloodmark-parser/) | `bloodmark-parser` | own `build.zig` | fully standalone | none — opt-in standalone parser adapter, not part of the root build or CI gate | Blood Mark maintainers | Syntax-only stdin adapter for the reviewed Blood Mark parser contract and golden fixtures (issue #4) |
| [`bloodmark-structured/`](../tools/bloodmark-structured/) | `bloodmark-structured` | own `build.zig` | fully standalone | none — opt-in standalone structured page adapter, not part of the root build or CI gate | Blood Mark maintainers | Structured page inspector adapter producing canonical body, provenance, dependencies, sources, and HTML for the reviewed IR and acceptance fixtures (issue #4) |
| [`docs-maintenance/`](../tools/docs-maintenance/) | `boris-docs-maintenance` | own `build.zig` | fully standalone | `standalone-tools-test` (macOS + Linux; gate `scripts/gate-standalone-tools.sh`), path-gated on `tools/docs-maintenance/**` | documentation maintainers | Inventories documentation evidence, validates source dossier markers, publishes deterministic status reports |
| [`github-pages-audit/`](../tools/github-pages-audit/) | `boris-github-pages-audit` | own `build.zig` | in-process product-module import (`src/github_pages.zig`, `src/artifact_inventory.zig`) | `build-and-test` (both OS) runs its fixture tests on every push — the redirect-policy regression is guarded on the ordinary baseline, not only when the observer changes | release/observability | Deployment observer for the GitHub Pages publication flow; verifies redirect policy without a live deploy |
| [`scale-smoke/`](../tools/scale-smoke/) | `boris-scale-smoke` | own `build.zig` | product-binary black-box (`--boris PATH`, default `./zig-out/bin/boris`) | none — intentionally not part of the root build or CI gate; opt-in local harness | performance work | Synthetic N-page site generator + timed `boris` builds (`--pages 100`…`10000`) for local scale checks |
| [`search-index/`](../tools/search-index/) | `boris-search-index` | own `build.zig` | in-process product-module import (`src/search_index.zig`) | `standalone-tools-test` (macOS + Linux; gate `scripts/gate-standalone-tools.sh`), path-gated on `tools/search-index/**` and `src/search_index.zig` | site operators | Consumes final rendered HTML (never Markdown/IR) and emits the deterministic `search-index.json` |
| [`source-rag/`](../tools/source-rag/) | `boris-source-rag` | root `build.zig` (`zig build source-rag`) | fully standalone | `build-and-test` (both OS) — its unit + mini-export tests are wired into the root `zig build test` aggregate | agents / LLM notebooks | Packs project source into a deterministic markdown corpus for upload (profiles, bundles, `--token-budget`) |
| [`testdata-generator/`](../tools/testdata-generator/) | `boris-testdata` | both: own `build.zig` CLI, and root `build.zig` imports `src/generator.zig` as a module for product fixture tests | product-binary black-box in `run` mode (`--boris PATH` spawns the built binary); the generator module itself is imported in-process by root fixture tests | `testdata-generator-test` (Linux), path-gated on `tools/testdata-generator/**` | test authors | Deterministic fixture generation (sites, manifests, barbs) and bounded companion runs against a built `boris` |
| [`ucd-tablegen/`](../tools/ucd-tablegen/) | `boris-ucd-tablegen` | own `build.zig` | fully standalone (maintainer generator for checked-in `src/unicode_caseless_tables.zig`) | none — maintainer-only regeneration tool; never fetched or run by root `zig build` / `zig build test` | compiler maintainers | Verifies pinned Unicode 17.0.0 UCD SHA-256 digests and regenerates static case-folding, canonical-decomposition, and CCC range tables |

## Reading the wiring

- **Own `build.zig`** tools are invoked as `zig build --build-file tools/<name>/build.zig [test]`. `source-rag` is the exception: it is declared in the root `build.zig` and run via `zig build source-rag`.
- The root `build.zig` reaches into `tools/` in exactly two places: the `source-rag` executable/test declaration, and `testdata-generator/src/generator.zig` as the shared `fixture_generator` module for publication fixture tests. Everything else under `tools/` is invisible to the root build graph except through the explicit `zig build --build-file` step for `test-github-pages-audit`.
- **Split-vs-keep**: the registry makes the seam visible. `search-index` and `github-pages-audit` are the only tools that import product modules — moving them out of tree would take their `src/*.zig` counterparts with them (both already keep that surface narrow). `docs-maintenance` and `source-rag` have no product coupling and could graduate without touching the product. `scale-smoke` and `testdata-generator` depend only on a built `boris` binary, so they move freely as long as the CLI contract holds.
- [Content audit](https://github.com/drawmeanelephant/boris-content-audit) and
  [migration lab](https://github.com/drawmeanelephant/boris-migration-lab)
  own their builds and CI. The lab owns [returning the parser and CI binary to a release tag](https://github.com/drawmeanelephant/boris-migration-lab#boris-pins).
  Check [lab issues](https://github.com/drawmeanelephant/boris-migration-lab/issues)
  before transferring any remaining lab work from Boris
  ([original follow-ups](https://github.com/drawmeanelephant/boris/blob/95f0537b23d464ad4ecc964f8e448ca794ecaf26/docs/plans/migration-lab-standalone-repo.md#L3-L10)).

## Keeping this file true

Every column is derived from the tree: build wiring from the `build.zig`
presence/imports, coupling from `@import`/`b.path("../../src/…")` and child
process spawns, CI lanes from `.github/workflows/ci.yml` and
`scripts/gate-*.sh`. When adding a `tools/<name>/` directory, add its row in
the same change.
