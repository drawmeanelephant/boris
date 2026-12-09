### Fixed

- Site-freeze page synchronization now locates frozen graph nodes with binary
  search over the id-sorted node slice instead of a linear scan per page,
  eliminating the O(n²) freeze-sync lookup while preserving byte-identical
  outputs ([IR schema contract](/docs/contracts/ir-schema.md)).
