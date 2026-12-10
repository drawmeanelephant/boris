### Changed

- Incremental HTML builds now reuse digest-keyed, checksummed per-page rendered-search reductions and Doctor publication-check analysis for unchanged exact output bytes, while still reopening, counting, and hashing every committed payload on every evidence derivation; malformed cache bytes fall back to full extraction/scanning and artifacts/reports remain byte-identical. Links: [rendered search](/docs/contracts/rendered-search.md), [publication checks](/docs/contracts/publication-checks.md).
