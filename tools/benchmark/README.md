# Measure Boris builds

This standalone Zig tool implements the Boris-only measurement stage of
[issue #1183](https://github.com/drawmeanelephant/boris/issues/1183), the
incremental scenario split and attribution from
[issue #1203](https://github.com/drawmeanelephant/boris/issues/1203), and the
ReleaseFast CI performance regression gate and baseline maintenance from
[issue #1218](https://github.com/drawmeanelephant/boris/issues/1218). It stays
outside the root `zig build` / `zig build test` graph while running on CI in a
bounded Linux-only lane (`benchmark-gate` via
[`scripts/gate-benchmark.sh`](../../scripts/gate-benchmark.sh)). No comparative
results are published. The cross-generator shootout remains separate work.

## Run the measurements

Use Linux, macOS, or Windows with Zig 0.17+, git, and curl. Linux and macOS use
the platform's machine-info commands (`uname`, `uptime`, `date`, and `sysctl` on
macOS); Windows uses PowerShell for the same environment record. Run from the repository root.
Close other build jobs and applications that consume CPU before collecting
numbers for publication. Keep the checkout unchanged throughout the run.

```bash
zig build --build-file tools/benchmark/build.zig -Doptimize=ReleaseFast
./tools/benchmark/zig-out/bin/boris-benchmark --out .zig-cache/benchmark-run
```

The output directory must be new, relative to the repository, and have an
existing parent. The tool refuses an existing directory. It builds the measured
Boris executable itself with `zig build -Doptimize=ReleaseFast`; this replaces
`zig-out/bin/boris`, then snapshots that executable into the report directory.
All samples use the snapshot. Do not run another compiler build during startup.

To select another configuration or include the full-nav profile:

```bash
./tools/benchmark/zig-out/bin/boris-benchmark --out .zig-cache/benchmark-jobs4 \
    --jobs 4 --optimize ReleaseSafe --runs 10 --warmup 2 --profile full-nav
```

Defaults are 50, 500, and 2,000 pages, ten measured runs per scenario, two warmup
runs, one worker, and the `parent` layout profile. `--pages N` selects a single
size (`>= 2`) for tool validation. `--profile` selects `parent` (default), `full-nav`, or
`both`. `--corpus PROFILE:PAGES,...` selects an explicit list of `(profile, pages)`
targets in one report (mutually exclusive with `--pages`/`--profile`, e.g.
`parent:50,parent:500,full-nav:100`). `--skip-watch` omits the `watch-edit`
loop when only compiler CLI scenarios are needed. `--check-baseline PATH`
validates `PATH` before compiling Boris, writes `gate-result.json` next to
`report.json`, and exits `1` on a regression while keeping all report and log
artifacts intact. `--runs` requires at least ten; `--warmup` requires at least
one.

Read `report.json` (schema version 2) for the environment, binary hash, corpus
hashes per profile, raw samples (including all 15 `--timings` phase durations,
`timings_total_ms`, all 10 `--timings` counters, and deterministic
`rendered_html_bytes`), and median/minimum/maximum summaries. Warmup
samples remain in the report but are excluded from summaries. RSS and byte
counters are in bytes; all times are in milliseconds. `environment.json` records
the environment before compilation. Watch logs live under each corpus's ignored
`.boris-cache/` directory, and rebuild events naming other inputs abort the run.
Logs, `--timings` JSON captures, `gate-result.json` (when gated), and generated
content remain in the output directory. An `INCOMPLETE` marker means the run
failed or was interrupted: do not use that directory as a completed benchmark
(`check` and `update-baseline` refuse directories containing `INCOMPLETE`).

## Measurement boundaries

Corpus version 2 is synthetic and deterministic. Every page carries prose,
headings, a table, a Zig code fence, and `{{include includes/shared.md}}`. The
dependency topology intentionally separates true-leaf edits from worst-case
ring cascades:

- `page-0` (Trunk) and `page-1 .. page-(N-2)` (Satellites with `parent: page-0`)
  form an `(N-1)`-page wiki-link ring (`page-i` links to `[[page-(i+1)%(N-1)]]`
  and `[[page-0]]`). Because reverse dependency expansion is transitive, editing
  `page-(N-2)` cascades through every ring node to `page-0` and then to all
  children of `page-0` — a **worst-case whole-site cascade**, not a
  representative one-leaf rebuild.
- `page-(N-1)` is a dedicated **unreferenced leaf** (`parent: page-0`, outbound
  link to `[[page-0]]` only, zero incoming wiki-links or child pages). Editing
  its body dirties only `page-(N-1)`.
- `content/includes/shared.md` is included by every page so editing it exercises
  broad shared-include invalidation.

Two layout profiles are supported via `--profile`:

- `parent` (default): renders `<main>{{content}}</main><footer>{{parent}}</footer>`
  (direct parent only, no site-wide `{{nav}}`).
- `full-nav`: renders `<nav>{{nav}}</nav><main>{{content}}</main><footer>{{parent}}</footer>`
  (whole-site navigation tree on every page). Separated because repeating an
  `N`-entry navigation tree on every page scales rendered HTML size and link
  audit volume quadratically with `N`.
- `both`: runs both profiles in one report, tagged by `profile` on every corpus
  digest, sample, and summary.

**Why `parent` remains the default (#1210):** the benchmark parent hierarchy is
a flat star (one root Trunk `page-0` with `N − 1` direct Satellites). Putting
whole-site `{{nav}}` into that corpus causes quadratic `O(N²)` HTML output
amplification that dominates build time, search indexing, link auditing, and
publication checks instead of measuring per-page compiler throughput. The
optional `full-nav` profile intentionally isolates that worst-case
amplification; it is not the default compiler-throughput baseline. Neither
`{{nav depth=2}}` nor `{{nav scope=section}}` bounds this single-Trunk star
(all `N − 1` Satellites sit at level 2 inside the single section).
Navigation-density comparisons across realistic multi-Trunk shapes belong in
[`tools/testdata-generator`](../testdata-generator/README.md), whose guide
forest (≤ 24 pages per guide Trunk) separates whole-site `readme-realistic-v1`
(`{{nav}}`), section-scoped `section-nav-v1` (`{{nav scope=section}}`), and
direct-children `bounded-nav-v1` (`{{breadcrumb}} {{children}}`) on the same
deterministic corpus shape.

Corpus version 2 hashes initial page bytes in numeric order, then the shared
include and layout bytes. The retained content contains the final watch
revision; regenerate to recover the initial digest.

Each iteration resets any modified files to baseline, measures a cold build,
seeds incremental state outside the timed region, then measures the three
incremental scenarios in fixed order. Warmups precede measured iterations. This
fixed order is a baseline protocol, not an interleaved comparison between tools
or configurations.

- `cold.wall_ms` covers process spawn through successful child exit, with no
  prior output tree or compiler cache. OS filesystem caches are **not** flushed.
  The runner verifies `dirty_pages == N`, `cached_page_skips == 0`, and no
  `dependency_expand` phase.
- `incremental-leaf.wall_ms` covers a new CLI process rebuilding after editing
  the unreferenced leaf `page-(N-1)` with a populated output cache. The runner
  verifies via `--timings` that `dirty_pages == 1`, `cached_page_skips == N - 1`,
  and `dependency_expand` ran — proving only the edited leaf reached render.
- `incremental-cascade.wall_ms` covers a new CLI process rebuilding after
  editing `page-(N-2)` (the final node of the wiki-link ring). This is
  explicitly a **worst-case transitive cascade**, not a representative one-leaf
  rebuild; the runner verifies `dirty_pages == N`, `cached_page_skips == 0`, and
  `dependency_expand` ran.
- `incremental-include.wall_ms` covers a new CLI process rebuilding after
  editing `content/includes/shared.md` for broad include invalidation; the
  runner verifies `dirty_pages == N`, `cached_page_skips == 0`, and
  `dependency_expand` ran.
- All CLI scenarios pass `--timings --quiet`, capture stdout (`*.timings.json`)
  separately from stderr (`*.stderr.log`), and record per-child peak RSS through
  Zig's resource-usage API. Output checks, timings parsing, cache seeding,
  source edits, and clean-reference builds occur outside the timed region.
  Missing RSS, unexpected dirty/cached counts, missing `dependency_expand`
  attribution, or a failed child aborts the run.
- `watch-edit.wall_ms` covers the atomic source edit of the unreferenced leaf
  `page-(N-1)` through receipt of an HTTP response containing that edit's unique
  revision. It includes watcher polling, debounce, compilation, publication, and
  probe overhead. This is an upper bound with a 20 ms polling interval, not the
  compiler's internal build timer.
- `watch-edit.request_ttfb_ms` is curl's `time_starttransfer` for the first request
  whose response contains the fresh revision. It measures that request's TTFB,
  separately from the edit-to-response latency. Curl uses loopback directly,
  bypasses proxies, fails on HTTP errors, and has a two-second request timeout.
- Watch startup and each fresh-response wait have a 30-second deadline. The
  runner checks the versioned NDJSON handshake and refuses watch failures.
  It reaps its watch child on exit. CLI builds use the normal blocking wait.

The runner checks the exact emitted page count and rendered tables, code,
includes, links, navigation (in `full-nav`), and revision markers after CLI
builds. Every incremental edit must appear in output, and every emitted
`page-*.html` file must match a separate clean build of that revision byte for
byte (comparing rendered page HTML rather than the full `dist/` tree with cache
or proof metadata). Watch samples require fresh served bytes. A failed check
aborts rather than becoming a fast sample.

## CI regression gate and baselines

Run the same one-shot ReleaseFast regression gate that CI runs:

```bash
bash scripts/gate-benchmark.sh
```

The CI workflow ([`.github/workflows/ci.yml`](../../.github/workflows/ci.yml))
runs this script in a single bounded Linux lane (`benchmark-gate`,
`ubuntu-latest`, 15-minute timeout) wired into the required `ci` aggregate,
avoiding scarce hosted macOS runners.

### What is gated (and why there are no absolute wall-time limits)

Machine-absolute wall-clock thresholds flake on shared CI runners because VM CPU
models, noisy neighbors, and filesystem latency vary across runs and hosts. The
checked-in baseline ([`baselines/ci-gate-v1.json`](baselines/ci-gate-v1.json))
therefore avoids host-specific absolute wall-time assertions and gates four
orthogonal, host-speed-independent layers on a `ReleaseFast` build (`--jobs 1`,
`--runs 10`, `--warmup 2`):

1. **Report preconditions & corpus identity:** verifies `schema_version == 2`,
   `corpus_version == 2`, `optimization == "ReleaseFast"`, matching `jobs`,
   minimum `runs`/`warmup`, and exact SHA-256 digests for every pinned corpus
   (`parent:50`, `parent:500`, `full-nav:100`).
2. **Required `--timings` phase presence:** verifies all 14 cold phases and all
   15 incremental phases (including `dependency_expand`) are present across all
   measured samples in every scenario (`cold`, `incremental-leaf`,
   `incremental-cascade`, `incremental-include`), catching dropped or renamed
   phase timers. (`heading_harvest` is checked for presence only because corpus
   v2 has no heading-fragment wiki-links and completes in ~5 µs.)
3. **Deterministic counters and output bytes (zero host noise):** enforces exact
   invariants for `dirty_pages` and `cached_page_skips`, zero-slack upper bounds
   (`comparator: "max"`, `tolerance: 0`) for `page_reads`, `include_reads`,
   `link_resolutions`, `output_reads`, `output_hashes`, `committed_files`, and
   `rendered_html_bytes` (so optimizations stay green and can tighten the
   baseline, while any +1 regression fails immediately), and a 5% margin on
   `hash_bytes` to accommodate `--out` directory path-length differences.
4. **Within-run dimensionless phase ratios and 10× scaling ratios:** uses
   repeated-run minima (`statistic: "min"`, `n >= 10` after `>= 2` warmups) to
   filter one-sided positive OS scheduling spikes while tracking each phase's
   physical lower bound:
   - `phase_ratio_checks`: compares each substantive phase against
     `cold.render_ms` within the same run (plus `cold.render_ms / cold.parse_ms`
     to catch `render` regressing, and `incremental-leaf.timings_total_ms /
     cold.timings_total_ms`) using `limit = baseline * max_multiplier +
     additive_floor`. The additive floor absorbs sub-millisecond noise and
     Linux-vs-macOS filesystem ratio shifts while decisively failing phase-level
     or algorithmic regressions.
   - `scaling_checks`: compares `parent:500` against `parent:50` (10× page
     count) on phases with `>= 0.5 ms` at 50 pages so an $O(N^2)$ regression
     (~100×) fails loudly even if every phase slows down together.

### Scenario coverage and `watch-edit` exclusion

The CI gate covers all four compiler CLI scenarios from #1203 (`cold`,
`incremental-leaf`, `incremental-cascade`, `incremental-include`) across both
layout profiles (`parent:50`, `parent:500`, and `full-nav:100`). `watch-edit` is
explicitly excluded from the first CI gate (`--skip-watch`) because `boris
watch` uses a 500 ms idle poll interval and 100 ms debounce (producing ~5×
wall-time phase-alignment jitter across runs) and does not emit `--timings`
phase reports. Watch correctness, NDJSON schema, and live-preview lifecycle stay
gated inside `zig build test` (`scripts/test-watch-json-contract.sh` and
`scripts/test-watch-serve-lifecycle.sh`), and `boris-benchmark` still runs
`watch-edit` by default when `--skip-watch` is not passed.

### Failure artifacts and proving the gate fires

On both pass and failure, `scripts/gate-benchmark.sh` retains
`.zig-cache/benchmark-gate/` (never deleting it on exit), and CI uploads
`benchmark-gate-artifacts` with `if: always()`: `report.json` (with raw
samples and summaries), `environment.json`, `source.diff`, `gate-result.json`,
`INCOMPLETE` (if aborted early), raw `corpus-*/*.timings.json` and
`corpus-*/*.stderr.log`, plus the gate log and NDJSON summary.

To prove the gate fails loudly on a regression without waiting on a fresh
compile, run offline against a retained report or pass an override factor:

```bash
./tools/benchmark/zig-out/bin/boris-benchmark check \
  --report .zig-cache/benchmark-gate/report.json \
  --baseline tools/benchmark/baselines/ci-gate-v1.json \
  --ratio-factor 0.0001

BORIS_BENCHMARK_SCALING_FACTOR=0.0001 bash scripts/gate-benchmark.sh
```

### Baseline schema and update procedure

Checked-in baselines live under `tools/benchmark/baselines/` (format
`boris-benchmark-baseline`, `schema_version: 1`) and carry mandatory
`provenance`, `host_assumptions`, `corpora`, `required_phases`, `counter_checks`,
`phase_ratio_checks`, and `scaling_checks`. Unknown keys, malformed timestamps
or digests, non-`ReleaseFast` metadata, unit-to-metric mismatches, nonzero
tolerances on `exact` checks, or invalid ratio multipliers fail closed before
the benchmark runs.

To refresh [`baselines/ci-gate-v1.json`](baselines/ci-gate-v1.json) after a
verified optimization or intentional corpus/host change (maintainer action):

1. Run the gate on a **clean** `ReleaseFast` checkout so `report.json` carries
   clean git provenance:
   ```bash
   bash scripts/gate-benchmark.sh
   ```
2. Apply an auditable refresh using `update-baseline` (refuses dirty checkouts
   unless `--allow-dirty` is passed, refuses `INCOMPLETE` directories, requires
   a non-empty `--reason`, and prints every `old -> new` metric delta):
   ```bash
   # Tighten improved metrics after an optimization PR (never loosens unchanged ones):
   ./tools/benchmark/zig-out/bin/boris-benchmark update-baseline \
     --report .zig-cache/benchmark-gate/report.json \
     --baseline tools/benchmark/baselines/ci-gate-v1.json \
     --only-tighten \
     --reason "Tighten dependency_expand after #1207"

   # Merge a verified measurement from another host class (retains slower host value):
   ./tools/benchmark/zig-out/bin/boris-benchmark update-baseline \
     --report .zig-cache/benchmark-gate/report.json \
     --baseline tools/benchmark/baselines/ci-gate-v1.json \
     --keep-slower \
     --reason "Merge ubuntu-latest runner observations into cross-host baseline"
   ```
3. Re-run `zig build --build-file tools/benchmark/build.zig test` and
   `bash scripts/gate-benchmark.sh`, review the `git diff` of
   `tools/benchmark/baselines/ci-gate-v1.json`, and commit the updated baseline.
   Never loosen a baseline to mask an unexplained regression.

## Validate the tool

```bash
zig test tools/benchmark/main.zig
zig build --build-file tools/benchmark/build.zig test
bash scripts/gate-benchmark.sh
./tools/benchmark/zig-out/bin/boris-benchmark --out .zig-cache/benchmark-check --pages 50 --profile both
```

The focused tests check corpus reproduction, profile separation, unreferenced
leaf topology, `--timings` scenario count/attribution enforcement, watch failure
detection, baseline parsing/validation (malformed provenance, host assumptions,
units, and tolerances), gate pass/fail comparison logic, `INCOMPLETE` marker
refusal, and `update-baseline` policies (`--keep-slower`, `--only-tighten`,
clean-tree guard). The gate script exercises the full ReleaseFast CI check
end-to-end; the final command exercises real compiler processes and the loopback
watch server.

## Earn a publishable comparison

Keep the shootout in a separate repository with its own tool pins and retained
raw data. Before publishing a comparison:

1. Adapt one canonical corpus to Hugo, Zola, and Astro or Eleventy. State how
   wiki-links, includes, and graph navigation map to each tool. Verify equivalent
   rendered content and page counts before measuring.
2. Pin tool versions and production configurations. Interleave runs on the same
   idle machine, and name the operating-system cache policy and worker counts.
3. Profile a separate, untimed run to identify the limiting stage. Check that
   instrumentation and the HTTP probe are not the limiting work.
4. Publish commands, source revisions, raw data, failures, run counts, medians,
   and spread. Repeat the experiment before drawing a performance conclusion.

The Boris-only report does not establish a speedup, a regression, cross-platform
identity, or a winner. Windows uses a platform adaptation only for its
environment record: PowerShell records the clock, OS, CPU, RAM, uptime, total
processor time, and processor queue length because Windows has no Unix-style
load average. Performance counter names are resolved through locale-invariant
IDs; if counter capture still fails, the report records the counters as
unavailable with an explicit load error instead of aborting. The measured
compiler operations and output validation are the same across supported platforms.
