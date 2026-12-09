### Fixed

- Made `--timings` phase-scope regression tests robust under CI scheduler contention while strengthening deterministic overlap detection across IR, single-target HTML, multi-target HTML, validate, watch, and incremental (`dependency_expand`) builds, and fixed an active-timer overlap between `render` and `link_audit` on the HTML `validate` path. `timings.Recorder` now tracks cross-phase overlaps and supports a deterministic monotonic-clock test seam without sleeps, retries, or wall-clock tolerances; see [CLI contract § Timing report](/docs/contracts/cli.md#timing-report---timings).
