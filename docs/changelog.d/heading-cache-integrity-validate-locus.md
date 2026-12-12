### Fixed

- Incremental wiki-heading validation now reharvests damaged cached heading IDs instead of reversing valid/invalid fragment decisions, and `validate` reports missing fragments at the authored include file, line, and column. Links: [heading IDs contract](/docs/contracts/heading-ids.md), [includes and wiki links contract](/docs/contracts/includes-and-wiki-links.md).
