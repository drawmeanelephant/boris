### Fixed

- Graph entity-id collision validation now checks Unicode portable filesystem
  case folding (Unicode 17.0.0 full case folding `C`+`F`, NTFS dotless `ı`→`i`,
  canonical NFD decomposition including algorithmic Hangul, and canonical
  combining-mark ordering) instead of ASCII-only case folding, emitting
  `EINVALIDPATH` across `validate`, HTML, IR, and `--rag --complete` before any
  output or staging files are written. **Migration note:** sites previously
  building on case-sensitive Linux with ids that collapse under portable
  filesystem folding (such as `å`/`Å`, NFC vs NFD `café`, or `ß`/`ss`) now fail
  validation loudly rather than risking silent overwrites on APFS, NTFS, or
  casefolded ext4; rename one colliding id (no automatic migration). Links:
  [identity and paths contract](/docs/contracts/identity-and-paths.md),
  [diagnostics contract](/docs/contracts/diagnostics.md),
  [Unicode collision fixture](/docs/contracts/fixtures/unicode-id-collision/README.md).
