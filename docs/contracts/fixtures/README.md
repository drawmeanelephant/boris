# Contract and release-gate fixtures

This tree owns focused compiler contract fixtures. The existing `valid/` and
invalid suites are exercised by `scripts/release-gate.sh`.

Feature 8 is shipped under `graph-native-dependencies/`. Its full generated
`graph.json` golden pins the IR 0.2 typed-edge and reverse-index semantics and is
enforced by the release gate; `edge-skeleton.json` remains the compact contract
pin for the same sorted arrays.

The `semantic-relations/` fixture pins the conditional IR 0.3 semantic-relations
shape. Relation-free fixtures remain on IR 0.2.

Feature 9 (heading-target wiki links) lives under:

| Fixture | Role |
|---------|------|
| `wiki-heading-fragments/` | Success-shape author examples (`[[id#heading]]`) |
| `wiki-heading-missing/` | Missing fragment must fail HTML with `EREFERENCEMISSING` |

The published-output fragment audit (#1022) lives under:

| Fixture | Role |
|---------|------|
| `link-fragments/` | Live, stale, same-document, non-heading, and external `#fragment` references; `EFRAGMENTMISSING` warns without failing build/validate |

Layout selection (`--layout-rule`) lives under:

| Fixture | Role |
|---------|------|
| `layout-rules/` | Multi-layout theme + exact/glob/role selection markers |
| `layout-rules/adversarial/` | Frontmatter `layout:` rejection; mixed theme roots |
| `layout-rules/hostile/` | Hostile integration harness fixtures + audit report |
| `archive-layout-audit/` | Realistic archive-shaped acceptance fixture, deterministic audit, and black-box harness |

Oliver renderer compatibility (read-only audit) lives under:

| Fixture | Role |
|---------|------|
| `oliver-compat/` | Construct matrix + classifications for the Oliver rendering seam (pin in [`oliver-renderer.md`](../oliver-renderer.md)) |

The optional Emoji Kitchen portability experiment lives under:

| Fixture | Role |
|---------|------|
| `emoji-kitchen-prototype/` | Non-rendered context cases for a future local-only parser/asset adapter |

HTML integration coverage is in `src/compile.zig` / `src/wikilink.zig`; the
release gate smokes the missing-fragment fixture for exit **1**. Fragment
existence is validated on the **HTML** path only (requires Oliver-rendered ids);
IR still projects page→page `reference` edges without heading membership checks.

The repository-root [`../../../fixtures/`](../../../fixtures/) remains the
compiler test corpus consumed by parser, pipeline, and export tests.

Normative contracts: [../README.md](../README.md),
[../heading-ids.md](../heading-ids.md).
