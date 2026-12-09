### Changed

- Incremental dirty-set expansion now snapshots the fingerprint seed set before
  mutating dirty flags and walks reverse dependencies once through a direct
  boolean-marking traversal (`cache.markAffectedNodesIndexed`) with a shared
  visited set instead of re-walking expansion-marked pages and copying, sorting,
  and freeing affected entity-id lists per dirty page. Reverse traversal checks
  both entity-id and source-path keys for each reached page node while
  preserving parent, reference, HTML-link, include, multi-target, cache
  migration, and `--timings` `dependency_expand` semantics
  ([HTML output contract](/docs/contracts/html-output.md),
  [CLI timings contract](/docs/contracts/cli.md#timing-report---timings)).
