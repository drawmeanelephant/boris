### Changed

- Heading-harvest cache keys now reuse a shared per-page content digest
  (entity id, source bytes, sorted transitive includes, wiki reference target
  material, and input-adapter identity) computed once during fingerprinting
  and folded into the outer page fingerprint, avoiding redundant source/include
  hashing, disk re-reads, and fragment-target rescans without over-invalidating
  on layout, theme, or site-nav changes; explicit cache migrations bump
  `boris-heading-harvest-v1` → `boris-heading-harvest-v2` and
  `boris-cache-v5-constant-digests` → `boris-cache-v6-content-digest`
  ([heading ids contract](/docs/contracts/heading-ids.md),
  [HTML output contract](/docs/contracts/html-output.md)).
