### Changed

- Incremental HTML fingerprinting now hashes each distinct selected layout's
  bytes and per-layout theme material once per build and mixes fixed-size,
  domain-separated SHA-256 digests into per-page fingerprints instead of
  rehashing full layout and theme payloads per page. The cache manifest format
  bumps from `boris-cache-v4-table-viewport` to
  `boris-cache-v5-constant-digests`, causing one intentional cold rebuild on
  existing caches ([HTML output contract](/docs/contracts/html-output.md),
  [templating and themes contract](/docs/contracts/templating-and-themes.md),
  [multi-target isolation contract](/docs/contracts/multi-target-isolated-output.md)).
