### Fixed

- Incremental page freshness now indexes prior cache-manifest entries once per
  build by `(fingerprint, entity_id, output_path)` with manifest-order chains,
  replacing the per-page linear manifest scan with expected O(1) lookup while
  preserving duplicate-entry first-match-wins semantics and content-addressed
  output digest verification
  ([HTML output contract](/docs/contracts/html-output.md)).
