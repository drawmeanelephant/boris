# Changelog

All notable changes to Boris are documented here.

Format inspired by [Keep a Changelog](https://keepachangelog.com/).
Versioning: the release candidate is **v2026.12.3** (2026-12-13) with
base IR `schemaVersion` **`0.2.0`** and compiler id **`boris/2026.12.3`**.
From v2026.11.0, product releases use calendar versions `YYYY.M.PATCH`
(release year, unpadded month, per-month counter from `0`); releases through
v0.9.0 used `0.MINOR.PATCH`. The product version identifies provenance and
recency, not compatibility; see the
[product version scheme](docs/contracts/cli.md#product-version-scheme).
Breaking IR changes must bump `schemaVersion` and update `docs/contracts/`.
Product version bumps may update `compiler_id` / `boris_version` without
changing IR schema. The historical `v0.8.0` tag is preserved as erroneous
evidence.

## Release history

- [0.8.0 through 2026.12.2](docs/archived/CHANGELOG-0.8.0-2026.12.2.md)
- [Before 0.8.0](docs/archived/CHANGELOG-pre-0.8.md)

## Release policy

- Feature/fix PRs add one fragment under
  [`docs/changelog.d/`](docs/changelog.d/README.md); do not edit the shared
  **`[Unreleased]`** section.
- At release cut, the release owner assembles the fragments into a dated section,
  in the documented deterministic order, then removes or archives them and resets
  Unreleased.
- Prefer one short bullet per user-visible or contract-visible change.
- Each fragment includes at least one repository-root-relative Markdown link;
  link the relevant contract when the IR or acceptance surface moves.

---

## [Unreleased]

New fragments land under
[`docs/changelog.d/`](docs/changelog.d/README.md); the release owner assembles
them into a dated section at the next release cut. The `[2026.12.3]` section
was assembled from those fragments on 2026-12-13.

## [2026.12.3] — 2026-12-13

### Upgrade notes

- The Oliver pin changes and the HTML cache advances from v6 to v7, so incremental page and heading caches refresh once. The IR schema versions remain unchanged.

### Changed

- Refreshed the [six init starters](/docs/init-theme-matrix.md) with connected sample sites, original artwork and responsive catalog themes.

- Upgraded the [Oliver renderer](/docs/contracts/oliver-renderer.md) pin to the 1.3.1 release. Cached pages and heading results refresh once after the upgrade.

### Fixed

- [Documentation links](/docs/contracts/documentation-links.md) now leave literal destinations unchanged across Markdown block boundaries while still rewriting multiline titles that Oliver recognizes as links.

- [Documentation links](/docs/contracts/documentation-links.md) now stay literal in code spans and fenced blocks formed by includes. Nearby page links still resolve from the page that authored them.

- Preserve literal [documentation-link destinations](/docs/contracts/documentation-links.md) and heading anchors when a nested reference deactivates the outer link. Resolve active links in moved footnotes and after include-created code preceded by a stray backtick. Keep code samples literal when moving a footnote splits their source.

- Incremental wiki-heading validation now reharvests damaged cached heading IDs instead of reversing valid/invalid fragment decisions, and `validate` reports missing fragments at the authored include file, line, and column. Links: [heading IDs contract](/docs/contracts/heading-ids.md), [includes and wiki links contract](/docs/contracts/includes-and-wiki-links.md).

- Incremental HTML freshness now follows canonical Markdown-link source-path resolution, preventing stale hrefs after explicit-ID swaps and matching clean-build route failures when linked paths move. Markdown-link recognition now leaves escaped and outer-nested inline non-links unchanged like Oliver while preserving valid inline links whose labels or titles contain include bytes or unrelated reference-shaped brackets, generated links remain Markdown-structure-safe for punctuation-bearing page ids, and heading-harvest cache keys compose the shared content digest with a fixed-size documentation-link resolution digest hashed once per page; pre-resolution v3 raw-content harvest keys naturally reharvest once and older v1/v2 harvest files are ignored and rebuilt once, then verified entries reuse unchanged inputs. Wiki-shaped bytes inside inline-code label spans no longer suppress valid rewrites, real wiki tokens outside code still suppress unsafe outer rewrites, and bounded bracket-opener eviction keeps later independent links scannable after extreme unmatched-opener input. During v6→v7 upgrades, well-formed prior manifest entries can nominate retired HTML pages for cleanup without becoming render-reuse candidates; deletion additionally requires canonical entity/path consistency, matching committed artifact-inventory ownership, exact live byte-count and SHA-256 corroboration, no current-output/runtime conflict, and confined no-follow path handling, while replaced or unproven files remain preserved. A symlinked or non-directory parent reached while proving or deleting such a candidate fails loudly; the migration proof is preflighted before the v7 cache commit so the proven symlinked-parent case cannot produce green evidence that forgets the still-present victim. Those fail-closed migration decisions are same-run protection evidence across every cleanup pass rather than independent deletion authority; they are not durable tombstones, so after a successful v7 commit any remaining file in a scan-owned namespace follows the ordinary unrecorded-namespace rule on later runs. Links: [documentation links](/docs/contracts/documentation-links.md), [heading IDs](/docs/contracts/heading-ids.md), [HTML output](/docs/contracts/html-output.md).
- Focus-mode chrome panels no longer mistake browser/platform focus transitions with a null `relatedTarget` for focus leaving the panel; dismissal is decided from the settled focus target while immediate outside moves still close the panel.

- Incremental and scan-based stale-output cleanup now requires internally consistent prior page records, protects the complete committed producer and active Standard.site evidence set (including an emitted Standard.site well-known file), resolves producer aliases solely by runtime filesystem identity rather than a Unicode prefilter or byte-exact directory-entry spelling, and performs prior-output and orphan-asset deletion plus Standard.site/sitemap ownership moves through no-follow parent directories. Empty theme asset trees are pruned component-wise after the same ownership decisions. Static handoffs and case-renamed pages, theme assets, and content-local assets are preserved on aliasing targets, genuinely retired case-variant outputs are removed on case-sensitive targets, and deployment-owned files outside the output root are not traversed, moved, or deleted. A simultaneous root Standard.site well-known emission and static passthrough producer is rejected as `StaticPathCollision` instead of silently overwriting and mislabeling the bytes. Links: [HTML output contract](/docs/contracts/html-output.md), [XML sitemap contract](/docs/contracts/xml-sitemap.md), [Standard.site contract](/docs/contracts/standard-site.md).
- Atomic-temp scrubbing now proves `.boris-cache/` is a real no-follow directory before inspecting it, so a symlinked or non-directory cache root fails closed instead of deleting temp-shaped files outside the target. Prior page, static-file, RSS, and sitemap cache/inventory paths are ownership hints rather than deletion authority: cleanup additionally requires the matching committed artifact-inventory record, exact live size/SHA-256 corroboration, and the shared current-output runtime-conflict decision. A corrupted valid-shape sitemap marker can therefore no longer move or delete foreign deployment files or active pages, while genuine unchanged obsolete output is still removed. The Standard.site well-known ownership marker likewise requires exact publication AT-URI byte corroboration before limited-mode cleanup. Links: [HTML output contract](/docs/contracts/html-output.md), [XML sitemap contract](/docs/contracts/xml-sitemap.md), [publication artifacts contract](/docs/contracts/publication-artifacts.md), [Standard.site contract](/docs/contracts/standard-site.md).
- Full-rebuild `.html` cleanup and orphan theme/content asset scans now share the same victim-selection boundary instead of acting as independent deletion authority. A scanned path with a prior committed artifact record—including a filesystem spelling that resolves to the same runtime file object—is removed only when its live bytes still exactly match that record and no current-output/runtime conflict protects it, so foreign replacements beneath `assets/`, `*.assets/`, or a retired static `.html` survive byte-for-byte while genuine unchanged retired output is still removed. Truly unrecorded files in compiler-claimed scan namespaces remain subject to the documented namespace cleanup, and non-empty parent directories are preserved after protected files are skipped. Links: [HTML output contract](/docs/contracts/html-output.md), [publication artifacts contract](/docs/contracts/publication-artifacts.md), [templating and themes contract](/docs/contracts/templating-and-themes.md), [content-local assets contract](/docs/contracts/content-local-assets.md).

- [Incremental builds](/docs/contracts/html-output.md#prior-run-ownership-evidence)
  retire proven pages after full builds and preserve evidence across unsafe
  path retries. [Documentation links](/docs/contracts/documentation-links.md)
  follow [Oliver](/docs/contracts/oliver-renderer.md) in code and after comparisons,
  and [wiki links](/docs/contracts/includes-and-wiki-links.md) accept punctuation
  such as an unmatched parenthesis. The renderer update refreshes cached pages
  and [headings](/docs/contracts/heading-ids.md) once.
