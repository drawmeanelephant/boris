### Added

- Layouts may now write `{{nav scope=section}}` — composable with `depth=N` in
  either argument order (`{{nav scope=section depth=2}}` or
  `{{nav depth=2 scope=section}}`) — to render only the current page's owning
  root Trunk and its non-draft subtree, bounding per-page navigation bytes on
  multi-section sites while preserving plain `{{nav}}` and `{{nav depth=N}}`
  byte-for-byte. Malformed, unknown, or duplicate nav arguments fail layout
  load with `ELAYOUTNAVDEPTH`. HTML compilation also skips materializing unused
  `NavEntry.siblings` arrays (retained for IR `graph.json`), and
  `boris-testdata` adds the `section-nav-v1` (`"nav": "section"`) profile while
  keeping `tools/benchmark` `{{parent}}`-only. See
  [the HTML output contract](/docs/contracts/html-output.md),
  [the templating contract](/docs/contracts/templating-and-themes.md),
  [the diagnostics contract](/docs/contracts/diagnostics.md),
  [the testdata generator](/tools/testdata-generator/README.md), and
  [the benchmark harness](/tools/benchmark/README.md).
