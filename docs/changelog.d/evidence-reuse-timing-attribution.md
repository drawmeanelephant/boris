### Fixed

- Removed synthetic zero-duration `checks`, `claims`, `touches`, and `proof_pack` entries from `--timings` when incremental publication-evidence reuse skips derivation, and added the additive `evidence_state` phase (between `stage_commit` and `checks` in `boris-timings` `schemaVersion` `"1"`) to attribute reuse-state validation and post-derivation state recording. See [the CLI timings contract](/docs/contracts/cli.md#timing-report---timings) and [the publication checks contract](/docs/contracts/publication-checks.md#incremental-evidence-reuse).
