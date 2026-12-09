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
2. **Required `--timings` phase presence:** verifies all 15 cold phases and all
   16 incremental phases (including `dependency_expand` and `stage_commit`) are
   present across all measured samples in every scenario (`cold`,
   `incremental-leaf`, `incremental-cascade`, `incremental-include`), catching
   dropped or renamed phase timers. (`heading_harvest` is checked for presence
   only because corpus v2 has no heading-fragment wiki-links and completes in
   ~5 µs.)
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
are calibrated to post-#1238 (`#1211`) multi-host measurements — primary
`ubuntu-latest` CI artifacts (`48224265487` and `48227140582`, `7.0.0-1020-azure`,
`AMD EPYC 7763`, Zig `0.17.0`) merged via `--keep-slower` with clean local
`Apple M4` ReleaseFast runs at `08c4525f` — while retaining cross-runner
headroom informed by prior hosted AWS Xeon observations (`48213289188`,
`7.0.0-1018-aws`, `Intel Xeon 6975P-C`). Using inclusive quartiles over `n = 10`
non-warmup iterations on `48224265487` / `48227140582`, paired relative IQR is
`0.6%–2.2%` on substantive non-commit phase ratios (`baseline >= 0.05`),
`5.3%–10.2%` on filesystem-rename-bound `incremental-include` `stage_commit`,
`1.4%–6.2%` on smaller / sub-millisecond phases (`scan`, `claims`, `inventory`,
`graph_validate`, `leaf dependency_expand`, `leaf render`), and `10.3%–13.1%`
on sub-millisecond `cascade dependency_expand` (`132 µs`), `cascade
stage_commit` (`1.07 ms`), and `cold stage_commit` (`37 µs`).

- **Deterministic post-#1237 (`#1206`) & post-#1238 (`#1211`) counters:** all
  `output_reads`, `output_hashes`, and `committed_files` upper bounds
  (`tolerance: 0`, zero host variance) reflect both the unified read passes
  (`#1237`) and `#1238`'s unchanged-page reuse on `incremental-cascade`
  (`parent:500` cold `output_reads = 1013` / `output_hashes = 1013` /
  `committed_files = 502`; `leaf` `1024` / `1020` / `5`; `cascade` tightened
  from `1523 -> 1024`, `1519 -> 1020`, and `504 -> 5`; `include` `1024` /
  `1020` / `504`; `full-nav:100` cold `213` / `213` / `102`, `leaf` `224` /
  `220` / `5`). Any extra output read, hash pass, or unnecessary page commit
  fails immediately on every host.
- **Post-#1237 (`#1206`) & post-#1238 (`#1211`) phase-ratio tightening and
  render-vs-parse sensitivity:** anchored to post-#1238 `ubuntu-latest` CI
  evidence (`48224265487`), `parent-500-cold-link-audit-vs-render` tightens
  `0.0976 -> 0.0382` (`limit = 0.0723`), `parent-500-cold-inventory-vs-render`
  tightens `0.1006 -> 0.0204` (`limit = 0.0456`), all five existing
  `full-nav:100` phase ratios tighten (`13%–25%` lower limits), and
  `parent-cold-inventory-50-to-500` tightens `8.73x -> 4.27x` (`limit = 8.84x`).
  Because `parent-500-cold-render-vs-parse` is the primary render-numerator
  guard (all `X / cold.render_ms` ratios move *down* when `render_ms`
  regresses) and exhibits only `0.6%–1.5%` paired IQR (`2.8%–3.1%` max
  single-iteration deviation, `0.39%` inter-run median drift between
  `48224265487` and `48227140582`; Apple M4 sits ~25% lower at `3.31–3.47`;
  pre-#1238 AWS Xeon was `4.6446` and drops further post-#1238), it is
  calibrated to `baseline = 4.5888`, `1.25×` + `0.10` (`limit = 5.8360`,
  `+27.2%` over Azure / `+25.7%` over pre-#1238 AWS / `+68%` over M4). Restoring
  pre-#1238 render cost (`×1.3436`, `render / parse = 6.1655`, or actual
  pre-#1238 Azure `6.3261`) fails decisively.
- **Substantive `X / cold.render_ms` ratios (`baseline >= 0.05`) and
  cross-runner headroom:** mostly `1.45×–1.50×` multiplier plus `0.015–0.05`
  floor, catching `~1.4×–1.9×` regressions on `ubuntu-latest` while retaining
  measured AWS Xeon runner-class headroom (`48213289188`: e.g.
  `full-nav-100-cold-search-vs-render` `0.5787` vs `0.6005`,
  `parent-500-cold-search-vs-render` `0.3235` vs `0.3698`,
  `parent-500-cold-checks-vs-render` `0.6055` vs `0.7815`). Because
  filesystem-bound `cold.fingerprint_ms` and `cold.touches_ms` shifted
  `+40.5%` / `+54.1%` relative to `cold.render_ms` on AWS (`48213289188`),
  `parent-500-cold-fingerprint-vs-render` (`0.2497`, `1.60×` + `0.015`,
  `limit = 0.4145`) and `parent-500-cold-touches-vs-render` (`0.1010`,
  `1.70×` + `0.015`, `limit = 0.1867`) retain that headroom without listing
  pre-#1238 AWS as a post-#1238 measured host. Tightening `X / cold.render_ms`
  further without post-#1238 AWS data would risk CI flakes on Xeon runners.
  `parent-500-cold-parse-vs-render` is anchored to Apple M4 (`0.3007`, vs
  `0.2179` Azure) with a tighter `1.35×` + `0.015` limit (`0.4209`), catching
  `~1.93×` parse regressions on Azure CI and `~1.45×` on M4.
- **Post-#1238 (`#1211`) `stage_commit_ms` duration coverage and exclusions:**
  - `incremental-include` (substantive, `O(N)` per-file publish of `N + 4`
    files; dominant phase at `53.9–55.3 ms` = `30.4%` of total on Azure and
    `44.0–45.4 ms` = `32.6%` on Apple M4 at 500 pages, `10.5–11.6 ms` Azure /
    `9.0–9.2 ms` M4 at `full-nav:100`):
    - `parent-500-include-stage-commit-vs-cold-render`: tight cross-host
      agreement (`1.37–1.39` Azure, `1.33–1.36` M4; IQR `3.2%–9.9%`),
      `baseline = 1.3915`, `1.50×` + `0.05` (`limit = 2.1373`). Decisively
      fails a 2× `stage_commit_ms` regression on both Azure (`2.74–2.78`) and
      M4 (`2.65–2.72`).
    - `full-nav-100-include-stage-commit-vs-cold-render`: `baseline = 1.1393`
      (`1.05–1.14` Azure, `0.79–0.81` M4), `1.50×` + `0.05` (`limit = 1.7590`),
      failing a 2× regression on Azure (`2.10–2.28`).
    - `parent-include-stage-commit-50-to-500`: linear 10× scaling (`5.8–6.0 ->
      53.9–55.3 ms` Azure `9.27–9.31×`, `4.5–4.6 -> 44.0–45.4 ms` M4
      `9.63–9.91×`), `baseline = 9.9135`, `1.50×` + `1.50` (`limit = 16.37×`),
      failing a 2× 500-page slowdown (`18.55×` Azure) and superlinear commit
      regressions.
  - `cold` (`34–37 µs` Azure / `128–131 µs` M4, `O(1)` atomic directory rename)
    and `incremental-cascade` (`1.02–1.07 ms` Azure / `0.54–0.56 ms` M4,
    `O(1)` 5-file commit after `#1238` unchanged-page reuse): guarded with
    noise-floor-protected phase ratios:
    - `parent-500-cold-stage-commit-vs-render`: `baseline = 0.0039` (M4 APFS,
      vs `0.0009` Azure), `2.0×` + `0.015` (`limit = 0.0228`, `~0.9 ms`
      equivalent), protecting the fresh-stage directory-rename fast path (a
      per-file commit fallback at `~1.38` fails by `60×`).
    - `parent-500-cascade-stage-commit-vs-cold-render`: `baseline = 0.0266`
      (`0.0258–0.0266` Azure, `0.0162–0.0167` M4), `2.0×` + `0.020`
      (`limit = 0.0732`, `~2.9 ms` equivalent). The `0.020` (`~0.8 ms`) floor
      absorbs FS jitter on a 5-file commit, so a pure 2× slowdown (`~2.1 ms`)
      stays inside the noise floor while `>2.8×` slowdowns or loss of
      unchanged-page reuse (`~1.38`, `19×` over limit; also enforced at
      `tolerance: 0` by `committed_files = 5`) fail decisively.
  - **Excluded `stage_commit_ms` checks (documented):** `incremental-leaf`
    `stage_commit_ms` (`0.51–0.82 ms`, `<1%` of total, `O(1)` 5-file commit
    with single-iteration Azure spikes up to `+77%`) exercises the identical
    5-file `commitStagedTree` path already covered by `cascade`/`include`
    ratios, `required_phases`, `committed_files = 5` (`tolerance: 0`), and
    `parent-500-leaf-total-vs-cold-total`. `50 -> 500` scaling checks for
    `cold`, `incremental-leaf`, and `incremental-cascade` `stage_commit_ms` are
    excluded because all three are `O(1)` in page count (`30–131 µs` or
    `0.44–1.07 ms` at both sizes), so a 50→500 ratio divides sub-millisecond
    constant-cost FS noise rather than measuring `O(N)` scaling.
- **Leaf total vs cold total (`parent-500-leaf-total-vs-cold-total`):**
  `baseline = 0.7220` (`1.35×` + `0.05`, `limit = 1.0247`, vs `0.7220` Azure /
  `0.6599–0.6656` macOS). Catches a 2× leaf-total regression on both platforms
  and fails if a single-leaf incremental rebuild becomes slower than a cold
  build.
- **Post-optimization `graph_validate` (`parent-500-cold-graph-validate-vs-render`):**
  anchored to post-#1238 Azure (`0.0085`, vs `0.0043–0.0045` macOS) with
  `1.50×` + `0.004` floor (`limit = 0.0168`), preserving ~49% Azure headroom
  (~28% projected AWS headroom) while decisively failing restoration of
  pre-#1225 `a9096ecd` behavior (`0.0173` pre-#1238 macOS / `0.0298` Azure /
  `~0.028` post-#1238).
- **Post-#1236 (`#1207`) `dependency_expand` and sub-millisecond noise floors:**
  - `parent-500-cascade-dependency-expand-vs-cold-render` (~132 µs on Azure,
    median ratio `0.0033`; ~77–91 µs on macOS, `0.0022–0.0024`):
    `baseline = 0.0033`, `2.0×` + `0.010` floor (`limit = 0.0166`). Restoring
    pre-#1236 `0.1449` fails by 8.7× while the `0.010` floor absorbs ~400 µs of
    OS scheduler jitter.
  - `parent-500-include-dependency-expand-vs-cold-render` (<1 µs because
    `src/compile_cache.zig:expandDirtySet` short-circuits when
    `seed_count == pages.len`): `baseline = 0.0001`, `2.0×` + `0.005` floor
    (`limit = 0.0052`). Anchored to the stable 33–40 ms `cold.render_ms`
    denominator, this absorbs >200× timer jitter while failing pre-#1236
    `1.2512` by 240×.
  - `parent-500-leaf-dependency-expand-vs-cold-render` (~50 µs on Azure,
    median ratio `0.0013`): `baseline = 0.0013`, `2.0×` + `0.005` floor
    (`limit = 0.0076`).
  - `parent-500-leaf-render-vs-cold-render` (~0.35 ms on Azure, median ratio
    `0.0088`): `limit = 0.0234` (catches >2.6× slowdowns or accidental
    multi-page leaf re-renders; tighter floors risk flaking on ~0.5 ms FS
    jitter).
- **10× scaling checks (`parent:50 -> parent:500`, 16 linear checks):**
  - The three render scaling checks (`parent-cold-render-50-to-500`,
    `parent-cascade-render-50-to-500`, `parent-include-render-50-to-500`) have
    low cross-host dispersion (`0.3%–1.9%` Azure IQR; `9.0×–11.1×` post-#1238
    across Azure/M4, `11.6×–11.7×` even pre-#1238 AWS) and tighten from
    `1.60× + 2.0` (`17.23×–19.72×`) to `1.25×` + `0.50` (`limits = 14.34×`,
    `12.40×`, and `14.16×`), preserving `+29%–30%` Azure headroom (`+21%–23%`
    over pre-#1238 AWS cold/include) while failing 500-page pre-#1238 render
    restoration (`14.88×` cold / `12.79×` cascade / `14.69×` include) and
    pre-#1238 cascade scaling (`12.53×`).
  - `parent-include-stage-commit-50-to-500` uses `1.50×` + `1.50`
    (`limit = 16.37×`, catching 2× 500-page commit regressions at `18.55×`).
  - The remaining 12 linear scaling checks use `1.6×` plus `2.0`
    (`limits = 8.84×–19.24×`), absorbing noisy small-phase 50p denominators
    (e.g. M4 `50p parse_ms` IQR `18%–22%`) and AWS runner variance while
    catching 30× / superlinear regressions across all 16 checks.
  - `parent-include-dependency-expand-50-to-500` was removed after #1236
    (#1207) because `incremental-include` `dependency_expand_ms` at 50 pages
    dropped from `0.498 ms` to `108–125 ns` — ~4,000× below a valid scaling
    denominator, where dividing by clock overhead produces noisy, meaningless
    ratios. Shared-include expansion remains covered by
    `parent-500-include-dependency-expand-vs-cold-render` (anchored to stable
    `cold.render_ms`, `limit = 0.0052`), `parent-include-total-50-to-500`,
    `parent-500-cascade-dependency-expand-vs-cold-render` (which exercises the
    full reverse-dependency graph walk), and `required_phases`.

#### Denominator-shift recalibration after optimization PRs

Most `phase_ratio_checks` divide by `cold.render_ms` (and `leaf-total` divides
by `cold.timings_total_ms`) so the gate stays host-speed-independent without
absolute wall-time limits. A consequence of normalizing against `cold.render_ms`
is that any legitimate optimization speeding up the denominator shifts **every**
`X / cold.render_ms` ratio upward even when phase `X` did not regress: for
example, `#1238` (`#1211`, direct-stage writes) cut `cold.render_ms` by `25.6%`
on Azure ext4 (`53.81 -> 40.05 ms`) and `~37%` on macOS APFS (`~55 -> 33–35 ms`),
pushing `parse / render` up `1.38×` on Linux and `~1.6×` on macOS with flat
`parse_ms`.

Distinguish a legitimate denominator composition shift from a regression before
updating a baseline:

1. Inspect `report.json` / `gate-result.json` raw phase medians alongside
   `cold.render_ms / cold.parse_ms`: in a denominator-driven shift, the
   numerator phase duration (`parse_ms`, etc.) stays flat while `cold.render_ms`
   drops, `cold.render_ms / cold.parse_ms` drops proportionally, and all other
   `X / cold.render_ms` ratios rise by roughly the same factor. In a real
   regression of phase `X`, `X`'s duration increases relative to unaffected
   phases while `cold.render_ms` stays flat.
2. Never hand-loosen a single failing ratio check from one run. Recalibrate the
   full baseline with multi-host evidence (`boris-benchmark update-baseline
   --allow-loosen` on the primary `ubuntu-latest` CI report followed by
   `--keep-slower` with clean local host runs), locking in the optimization's
   tightened counters and reciprocal ratios (`cold-render-vs-parse`,
   `committed_files`, etc.) in the same change, and confirm regression probes
   (including inflated `parse_ms`) still fail.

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
against it, recalibration passes after optimization PRs (such as
#1225/#1226/#1229, #1236/#1207, #1237/#1206, and #1238/#1211) seed from
retained `ubuntu-latest` CI artifacts merged with clean local integrated-tree
measurements; the subsequent `benchmark-gate` CI run validates those bounds on
`ubuntu-latest` and produces fresh runner artifacts if a further
`--only-tighten` or `--keep-slower` calibration is warranted.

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
`output_hashes`, pre-#1211 `incremental-cascade` counters, synthetic 2× `parse`
inflation, pre-#1238 render restoration `×1.3436`, 2× `incremental-include` and
cold/cascade fallback `stage_commit` regressions, 2× leaf-total, and 30×
scaling), `INCOMPLETE` marker refusal,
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
