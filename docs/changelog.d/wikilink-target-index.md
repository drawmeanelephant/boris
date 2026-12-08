### Changed

- Dependency resolution now indexes wiki-link target entity ids once per pass
  instead of linearly scanning all pages per hit, removing O(links × pages)
  lookup scaling while preserving output bytes, first-wins membership,
  did-you-mean hints, and diagnostic ordering. Links:
  [includes and wiki-links contract](/docs/contracts/includes-and-wiki-links.md),
  [diagnostics contract](/docs/contracts/diagnostics.md).
