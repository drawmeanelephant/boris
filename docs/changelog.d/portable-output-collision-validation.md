### Fixed

- Output collision validation now uses the Unicode portable filesystem
  case-fold key across static passthrough files, page/theme/content assets,
  sitemap, feed, and head image paths, reserved artifact-inventory paths, and
  target root overlap checks on case-insensitive hosts. Arbitrary-length output
  paths are compared with allocator-aware keys, including ASCII/Unicode case variants,
  full case-fold expansions, canonical equivalents, and segment-wise
  file-vs-directory overlap; byte-prefix siblings that do not align to a path
  boundary remain valid. **Migration note:** sites previously building on
  case-sensitive Linux with output paths that collapse under portable filesystem
  folding now fail validation loudly rather than risking silent overwrites on
  APFS, NTFS, or casefolded ext4; rename one colliding output (no automatic
  migration). Links: [identity and paths contract](/docs/contracts/identity-and-paths.md),
  [HTML output contract](/docs/contracts/html-output.md), and
  [multi-target output contract](/docs/contracts/multi-target-isolated-output.md).
