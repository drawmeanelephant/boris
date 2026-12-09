### Fixed

- Graph validation now detects case-only entity id collisions with an
  ASCII-fold hash index instead of scanning all prior ids per node, making
  duplicate-id detection expected-linear on large corpora while preserving
  first-wins ordering and byte-identical diagnostics and outputs
  ([IR schema contract](/docs/contracts/ir-schema.md),
  [diagnostics contract](/docs/contracts/diagnostics.md)).
