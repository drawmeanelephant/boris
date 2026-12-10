### Fixed

- Aggregate `ci` failures now evaluate every required lane before exiting and
  explain how to distinguish hosted macOS runner-acquisition casualties from
  product failures: inspect `abandoned` or `cancelled` child jobs for zero
  steps, no assigned runner, and the exact hosted-runner acquisition annotation
  before retrying. The aggregate remains fail-closed when any required lane is
  missing, skipped unexpectedly, cancelled, abandoned, or failed. Links:
  [CI workflow](/.github/workflows/ci.yml).
