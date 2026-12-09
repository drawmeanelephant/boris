# Unicode 17.0.0 table generator (`tools/ucd-tablegen`)

Maintainer-only Zig generator for [`src/unicode_caseless_tables.zig`](../../src/unicode_caseless_tables.zig).
It stays outside the root `build.zig` product build graph: normal `zig build` and
`zig build test` never download Unicode data or run this tool.

## Pinned Unicode 17.0.0 inputs

- `CaseFolding.txt`:
  - URL: `https://www.unicode.org/Public/17.0.0/ucd/CaseFolding.txt`
  - SHA-256: `ff8d8fefbf123574205085d6714c36149eb946d717a0c585c27f0f4ef58c4183`
- `UnicodeData.txt`:
  - URL: `https://www.unicode.org/Public/17.0.0/ucd/UnicodeData.txt`
  - SHA-256: `2e1efc1dcb59c575eedf5ccae60f95229f706ee6d031835247d843c11d96470c`

The generator verifies both SHA-256 digests before parsing and fails closed on
any mismatch.

## Regenerate tables

```bash
curl -fsSL -o /tmp/CaseFolding.txt https://www.unicode.org/Public/17.0.0/ucd/CaseFolding.txt
curl -fsSL -o /tmp/UnicodeData.txt https://www.unicode.org/Public/17.0.0/ucd/UnicodeData.txt

zig build --build-file tools/ucd-tablegen/build.zig test
zig build --build-file tools/ucd-tablegen/build.zig run -- \
  --case-folding /tmp/CaseFolding.txt \
  --unicode-data /tmp/UnicodeData.txt \
  --out src/unicode_caseless_tables.zig
```

## Generated table policy

- **Case folding:** Unicode `CaseFolding.txt` statuses `C` and `F` only (`S` and
  `T` excluded), plus the single NTFS portability supplement
  `U+0131` (dotless `ı`) → `U+0069` (`i`).
- **Canonical decomposition:** `UnicodeData.txt` canonical decompositions only
  (excluding `<...>` compatibility decompositions), recursively pre-expanded.
  Hangul syllables (`U+AC00..U+D7A3`) are decomposed algorithmically at runtime.
- **Canonical combining class:** non-zero `ccc` entries merged into sorted
  contiguous ranges.
