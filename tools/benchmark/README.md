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
hashes per profile, raw samples (including all 16 `--timings` phase durations
(including `stage_commit_ms`), `timings_total_ms`, all 13 `--timings` counters
(including `staged_page_writes` / `unchanged_page_reuses` / `stage_renames`),
and deterministic `rendered_html_bytes`), and median/minimum/maximum summaries.
Warmup samples remain in the report but are excluded from summaries. RSS and
byte counters are in bytes; all times are in milliseconds. `environment.json`
records the environment before compilation. Watch logs live under each corpus's
ignored `.boris-cache/` directory, and rebuild events naming other inputs abort
the run. Logs, `--timings` JSON captures, `gate-result.json` (when gated), and
generated content remain in the output directory. An `INCOMPLETE` marker means
the run failed or was interrupted: do not use that directory as a completed
benchmark (`check` and `update-baseline` refuse directories containing
`INCOMPLETE`).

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
checked-in baseline ([`baselines/ci-gate-v2.json`](baselines/ci-gate-v2.json),
schema version 2) therefore avoids host-specific absolute wall-time assertions
and gates four orthogonal, host-speed-independent layers on a `ReleaseFast`
build (`--jobs 1`, `--runs 10`, `--warmup 2`):

1. **Report preconditions, toolchain series, & corpus identity:** verifies
   `schema_version == 2`, `corpus_version == 2`, `optimization == "ReleaseFast"`,
   matching `jobs`, minimum `runs`/`warmup`, matching Zig `major.minor` series
   (`0.17.x`, allowing patch drift between CI `0.17.0` and local developer hosts
   `0.17.1` while recording both versions in `gate-result.json` and failing
   closed on minor/major upgrades), and exact SHA-256 digests for every pinned
   corpus (`parent:50`, `parent:500`, `full-nav:100`).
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
4. **Paired within-run phase ratios and cross-corpus 10× scaling ratios:** both
   are computed directly from raw non-warmup `report.samples` (excluding warmup
   samples and failing closed on duplicate, missing, or unmatched extra
   iterations on either side), with the pairing strategy declared explicitly on
   every check:
   - `phase_ratio_checks` (`pairing: "per_iteration"`, `statistic: "median"`):
     computes `numerator_k / denominator_k` **first** for each matching
     non-warmup iteration `k` within the same `(profile, pages)` corpus (requiring
     an exact one-to-one match of non-warmup iteration sets), then takes the
     median across `n >= 10` paired ratios. Same-scenario checks compare two
     phases from the exact same `boris` process invocation; cross-scenario checks
     (e.g., `incremental-leaf` vs `cold`) pair back-to-back builds from the same
     loop iteration `k`. Per-iteration pairing is the right matched estimand and
     the median resists isolated spikes; however, cross-scenario numerator and
     denominator correlations on CI runners are often weak or slightly negative
     (e.g., Pearson $r \approx 0.16$ for `leaf-total / cold-total` and
     $r \approx -0.37$ for `cascade dependency_expand / cold render` in Azure
     run `48202780360`), so thresholds rely on measured per-runner and
     cross-runner dispersion rather than assuming jitter cancels.
   - `scaling_checks` (`pairing: "unpaired_summary"`, `statistic: "median"`):
     computes `median(500p) / median(50p)` across `n >= 10` non-warmup samples
     for substantive phases (~0.2–23 ms at 50 pages on Linux), excluding
     sub-microsecond phases whose 50-page denominator is dominated by clock
     overhead. Because `parent:50` and `parent:500` run sequentially rather than
     interleaved, pairing arbitrary iteration ordinals across corpora does not
     align transient spikes (and distorts min/max when unrelated spikes
     collide); an explicit `unpaired_summary` median ratio normalizes host speed
     while staying resistant to isolated spikes in either corpus.

#### Margin calibration and regression sensitivity

Multipliers and additive floors in [`baselines/ci-gate-v2.json`](baselines/ci-gate-v2.json)
are calibrated to measured `ubuntu-latest` dispersion across two hosted runner
classes — Azure (`48202780360`, `7.0.0-1020-azure`, pre-#1236/#1237) and AWS
(`48213289188`, `7.0.0-1018-aws`, `Intel Xeon 6975P-C`, post-#1236, pre-#1237) —
combined with clean local integrated-tree runs (`Apple M4`, post-#1236+#1237).
Using inclusive quartiles over `n = 10` non-warmup iterations, paired relative
IQR is `0.54%–2.32%` (Azure) and `0.17%–3.03%` (AWS) on substantive phases
(`baseline >= 0.05`), and larger on smaller / sub-millisecond phases:
`2.63%–4.96%` on Azure (`scan`, `claims`, `leaf-render`) and `10.78%` (~10.8%)
on 80 µs `leaf dependency_expand`; `4.67%–8.17%` on AWS (`leaf-render`,
`graph_validate`, `scan`, 92 µs `cascade dependency_expand`) and `53.66%` on
200 ns `include dependency_expand` (where the additive floor governs).

- **Deterministic post-#1237 (`#1206`) output I/O counters:** all 10
  `output_reads` and `output_hashes` upper bounds (`tolerance: 0`, zero host
  variance) are tightened to the unified read-pass counts (`parent:500` cold
  `output_reads` `2015 -> 1013`, `leaf` `output_reads` `3026 -> 1024` and
  `output_hashes` `2019 -> 1020`, `cascade` `output_reads` `3026 -> 1523` and
  `output_hashes` `2019 -> 1519`, `include` `output_reads` `2527 -> 1024` and
  `output_hashes` `1520 -> 1020`; `full-nav:100` cold `output_reads`
  `415 -> 213`, `leaf` `output_reads` `626 -> 224` and `output_hashes`
  `419 -> 220`). Any extra output read or hash pass fails immediately on every
  host. Tightening `#1206`-improved phase-ratio timings (`search`, `link_audit`,
  `inventory`, `leaf-total`) waits for a post-#1237 `ubuntu-latest` CI artifact
  so Linux ratio bounds are never guessed from macOS APFS ratios.
- **Substantive phase ratios (`baseline >= 0.05`):** mostly `1.45×–1.55×`
  multiplier plus `0.015–0.05` floor (`0.25` on `render / parse`), catching
  ~1.5×–1.8× phase regressions on `ubuntu-latest`. Because `ubuntu-latest`
  schedules across both Azure and AWS VMs where pure-CPU `cold.render_ms` was
  1.60× faster on AWS (`24.06 ms` vs `38.53 ms` Azure) while filesystem-bound
  `cold.fingerprint_ms` (`6.54 ms` vs `7.49 ms`) and `cold.touches_ms`
  (`2.94 ms` vs `3.07 ms`) moved much less, `parent-500-cold-fingerprint-vs-render`
  (`+40.5%`, `0.1938 -> 0.2722`) and `parent-500-cold-touches-vs-render`
  (`+54.1%`, `0.0794 -> 0.1223`) had only 8.0%–8.8% headroom under Azure-only
  limits. Those two checks are re-anchored to the AWS observation with tighter
  multipliers (`1.30×` / `1.35×` + `0.015` floor, limits `0.3689` / `0.1801`),
  preserving 1.36×–1.47× sensitivity on AWS (1.9×–2.3× on Azure) while
  eliminating the runner-composition flake cliff. `cold-proof-pack-vs-render`
  (16.7% headroom on AWS) and `cold-dependency-resolve-vs-render` (19.9% on AWS)
  remain untouched and watched.
- **Leaf total vs cold total (`parent-500-leaf-total-vs-cold-total`):** `1.35×`
  plus `0.05` (`limit = 1.0294`, vs `0.7255` Azure / `0.7479` AWS / `0.4170`
  post-#1237 macOS). Catches a 2× leaf-total regression on both platforms and
  fails if a single-leaf incremental rebuild becomes slower than a cold build.
- **Post-optimization `graph_validate` (`parent-500-cold-graph-validate-vs-render`):**
  tightened to integrated `main` after #1225/#1226/#1229 (`limit = 0.0150`, vs
  `0.0102` AWS / `0.0025` macOS), decisively failing restoration of
  pre-optimization `a9096ecd` behavior (`0.0173` on macOS, `0.0298` on Azure).
- **Post-#1236 (`#1207`) `dependency_expand` and sub-millisecond noise floors:**
  - `parent-500-cascade-dependency-expand-vs-cold-render` (~92 µs on AWS, median
    ratio `0.0038`; ~83 µs on macOS, `0.0014`): tightened from `baseline = 0.1449`
    (`limit = 0.2324`) to `baseline = 0.0038`, `2.0×` + `0.010` floor
    (`limit = 0.0176`). Restoring pre-#1236 `0.1449` fails by 8.2× while the
    `0.010` floor absorbs ~240 µs of OS scheduler jitter.
  - `parent-500-include-dependency-expand-vs-cold-render` (~200 ns on AWS,
    ~542 ns on macOS because `src/compile_cache.zig:expandDirtySet`
    short-circuits when `seed_count == pages.len`): tightened from
    `baseline = 1.2512` (`limit = 1.7717`) to `baseline = 0.0001`, `2.0×` +
    `0.005` floor (`limit = 0.0052`, ~125 µs on AWS / ~310 µs on macOS).
    Anchored to the stable 24–60 ms `cold.render_ms` denominator, this absorbs
    >250× timer jitter while failing pre-#1236 `1.2512` by 240×.
  - `parent-500-leaf-dependency-expand-vs-cold-render` (~38 µs on AWS, median
    ratio `0.0016`): tightened from `0.0021` (`limit = 0.0092`) to `0.0016`,
    `2.0×` + `0.005` floor (`limit = 0.0082`).
  - `parent-500-leaf-render-vs-cold-render` (~0.24–0.37 ms on Ubuntu, median
    ratio `0.0097–0.0100`): `limit = 0.0250` (catches >2.5× slowdowns or
    accidental multi-page leaf re-renders; tighter floors risk flaking on
    ~0.5 ms FS jitter).
- **10× scaling checks (`parent:50 -> parent:500`):** all 15 linear checks use
  `1.6×` plus `2.0` (`limits = 12.5×–22.3×`), catching 30× / superlinear
  regressions across all 15 checks (with `parent-include-total-50-to-500`
  tightened from `10.80×` to `9.29×`, `limit = 16.86×`, after #1236 removed the
  $O(N^2)$ `dependency_expand` term from `incremental-include` total time).
  `parent-include-dependency-expand-50-to-500` was removed after #1236 (#1207)
  because `incremental-include` `dependency_expand_ms` at 50 pages dropped from
  `0.498 ms` to `108 ns` (AWS) / `125 ns` (macOS, 3 ticks of the 24 MHz clock)
  — ~4,000× below a valid scaling denominator, where dividing by clock overhead
  produces noisy, meaningless ratios. Shared-include expansion remains covered
  by `parent-500-include-dependency-expand-vs-cold-render` (anchored to stable
  `cold.render_ms`, `limit = 0.0052`), `parent-include-total-50-to-500`,
  `parent-500-cascade-dependency-expand-vs-cold-render` (which exercises the
  full reverse-dependency graph walk), and `required_phases`.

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
  --baseline tools/benchmark/baselines/ci-gate-v2.json \
  --ratio-factor 0.0001

BORIS_BENCHMARK_SCALING_FACTOR=0.0001 bash scripts/gate-benchmark.sh
```

### Baseline schema and update procedure

Checked-in baselines live under `tools/benchmark/baselines/` (format
`boris-benchmark-baseline`, `schema_version: 2`) and carry mandatory
`provenance`, `host_assumptions` (including `zig_version_policy`), `corpora`,
`required_phases`, `counter_checks`, `phase_ratio_checks` (`pairing:
"per_iteration"`), and `scaling_checks` (`pairing: "unpaired_summary"` or
`"per_iteration"`). Unknown keys, retired `schema_version: 1` baselines,
malformed timestamps, Zig versions, or digests, non-`ReleaseFast` metadata,
invalid pairing modes, unit-to-metric mismatches, nonzero tolerances on `exact`
checks, or invalid ratio multipliers fail closed before the benchmark runs.

To refresh [`baselines/ci-gate-v2.json`](baselines/ci-gate-v2.json) after a
verified optimization or intentional corpus/host change (maintainer action):

1. Run the gate on a **clean** `ReleaseFast` checkout so `report.json` carries
   clean git provenance:
   ```bash
   bash scripts/gate-benchmark.sh
   ```
2. Apply an auditable refresh using `update-baseline` (refuses dirty checkouts
   unless `--allow-dirty` is passed, refuses `INCOMPLETE` directories, requires
   a non-empty `--reason`, **refuses to loosen any check by default**, and
   prints every `old -> new` metric delta):
   ```bash
   # Tighten improved metrics after an optimization PR (never loosens unchanged ones):
   ./tools/benchmark/zig-out/bin/boris-benchmark update-baseline \
     --report .zig-cache/benchmark-gate/report.json \
     --baseline tools/benchmark/baselines/ci-gate-v2.json \
     --only-tighten \
     --reason "Tighten dependency_expand after #1207"

   # Consciously merge a verified measurement from another host class (retains slower host value):
   ./tools/benchmark/zig-out/bin/boris-benchmark update-baseline \
     --report .zig-cache/benchmark-gate/report.json \
     --baseline tools/benchmark/baselines/ci-gate-v2.json \
     --keep-slower \
     --reason "Merge ubuntu-latest runner observations into cross-host baseline"

   # Deliberately re-anchor after an intentional corpus/feature change (explicit loosening opt-in):
   ./tools/benchmark/zig-out/bin/boris-benchmark update-baseline \
     --report .zig-cache/benchmark-gate/report.json \
     --baseline tools/benchmark/baselines/ci-gate-v2.json \
     --allow-loosen \
     --reason "Re-anchor baseline after intentional corpus v2 update"
   ```
3. Re-run `zig build --build-file tools/benchmark/build.zig test` and
   `bash scripts/gate-benchmark.sh`, review the `git diff` of
   `tools/benchmark/baselines/ci-gate-v2.json`, and commit the updated baseline.
   Never loosen a baseline to mask an unexplained regression.

**Bootstrap note:** because a baseline change must be committed before CI runs
against it, tightening passes after optimization PRs (such as
#1225/#1226/#1229, #1236/#1207, #1237/#1206, and follow-up tightening for
post-#1237 Linux phase ratios or future #1211 work) seed from clean local
integrated-tree measurements plus retained `ubuntu-latest` CI artifacts; the
subsequent `benchmark-gate` CI run validates those bounds on `ubuntu-latest`
and produces fresh runner artifacts if a further `--only-tighten` or
`--keep-slower` calibration is warranted.

## Validate the tool

```bash
zig test tools/benchmark/main.zig
zig build --build-file tools/benchmark/build.zig test
bash scripts/gate-benchmark.sh
./tools/benchmark/zig-out/bin/boris-benchmark --out .zig-cache/benchmark-check --pages 50 --profile both
```

The focused tests check corpus reproduction, profile separation, unreferenced
leaf topology, `--timings` scenario count/attribution enforcement, watch failure
detection, baseline parsing/validation (malformed provenance, retired schema v1,
Zig version series, host assumptions, pairing modes, units, and tolerances),
per-iteration paired ratio calculation when numerator and denominator minima
occur on different iterations (including fail-closed rejection of unmatched
extra iterations on either numerator or denominator), gate pass/fail comparison
logic, realistic regression detection against the checked-in baseline
(`graph_validate`, pre-#1236 `dependency_expand`, pre-#1206 `output_reads`/
`output_hashes`, 2× leaf-total, and 30× scaling), `INCOMPLETE` marker refusal,
and `update-baseline` policies (tighten-only default requiring explicit
`--allow-loosen` / `--keep-slower` opt-in, `--only-tighten`, clean-tree guard).
The gate script exercises the full ReleaseFast CI check end-to-end; the final
command exercises real compiler processes and the loopback watch server.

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
