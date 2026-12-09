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
hashes per profile, raw samples (including all 17 `--timings` phase durations
(including `stage_commit_ms` and `evidence_state_ms`), `timings_total_ms`, all 13 `--timings` counters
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
2. **Required `--timings` phase presence:** verifies all 16 cold phases and all
   17 incremental phases (including `dependency_expand`, `stage_commit`, and
   `evidence_state`) are present across all measured samples in every scenario
   (`cold`, `incremental-leaf`, `incremental-cascade`, `incremental-include`),
   catching dropped or renamed phase timers. (`evidence_state` is conditional
   in Boris — omitted in validation-only, non-HTML, pre-commit-failed, and
   non-incremental `--refresh-evidence` runs — and is present in all four normal
   non-refresh CLI benchmark scenarios; on unchanged incremental builds where
   evidence reuse succeeds, `evidence_state` attributes the reuse validation
   while `checks`, `claims`, `touches`, and `proof_pack` are omitted.
   `heading_harvest` is checked for presence only because corpus v2 has no
   heading-fragment wiki-links and completes in ~5 µs.)
3. **Deterministic counters and output bytes (zero host noise):** enforces exact
   invariants for `dirty_pages`, `cached_page_skips`, and `unchanged_page_reuses`,
   zero-slack upper bounds (`comparator: "max"`, `tolerance: 0`) for
   `page_reads`, `include_reads`, `link_resolutions`, `output_reads`,
   `output_hashes`, `committed_files`, `staged_page_writes`, `stage_renames`,
   and `rendered_html_bytes` (so optimizations stay green and can tighten the
   baseline, while any +1 regression fails immediately on every host), and a 5%
   margin on `hash_bytes` to accommodate `--out` directory path-length
   differences.
4. **Paired within-run phase ratios, cross-corpus 10× scaling ratios, and
   explicit runner-class profiles:** ratio checks are computed directly from raw
   non-warmup `report.samples` (excluding warmup samples and failing closed on
   duplicate, missing, or unmatched extra iterations on either side), with
   pairing and aggregation statistics declared explicitly on every check:
   - `phase_ratio_checks` (`pairing: "per_iteration"`, `statistic: "median"` for
     CPU/mixed phases and `statistic: "min"` for `incremental-include`
     `stage_commit_ms`): computes `numerator_k / denominator_k` **first** for
     each matching non-warmup iteration `k` within the same `(profile, pages)`
     corpus (requiring an exact one-to-one match of non-warmup iteration sets),
     then summarizes across `n >= 10` paired ratios. Same-scenario checks
     compare two phases from the exact same `boris` process invocation;
     cross-scenario checks (e.g., `incremental-leaf` vs `cold`) pair
     back-to-back builds from the same loop iteration `k`. Using `min` on
     `incremental-include` `stage_commit_ms` filters one-sided cloud ext4
     writeback stalls (observed hitting 5 of 10 iterations at 224–405 ms on
     Azure EPYC 9V74 run `48235800710` while `min` stayed at `72.2 ms`),
     whereas genuine code slowdowns shift all `n >= 10` iterations together.
   - `scaling_checks` (`pairing: "unpaired_summary"`, `statistic: "median"` for
     CPU/mixed phases and `statistic: "min"` for `parent-include-stage-commit-50-to-500`):
     computes `stat(500p) / stat(50p)` across `n >= 10` non-warmup samples for
     substantive phases (~0.2–23 ms at 50 pages on Linux), excluding
     sub-microsecond phases whose 50-page denominator is dominated by clock
     overhead. Because `parent:50` and `parent:500` run sequentially rather than
     interleaved, pairing arbitrary iteration ordinals across corpora does not
     align transient spikes; `unpaired_summary` normalizes host speed while
     canceling CPU-vs-disk composition shifts (e.g., `parent-include-stage-commit-50-to-500`
     divides disk rename time by disk rename time and sits in `8.81×–10.33×`
     across AWS NVMe, Azure ext4 Zen 3/4/5, and Apple M4 APFS).
   - `runner_profiles`: GitHub Actions `ubuntu-latest` dispatches across at
     least five distinct hardware/storage combinations (`AWS Intel Xeon 6975P-C`
     on Nitro/NVMe, `Azure AMD EPYC 7763`, `Azure AMD EPYC 9V74`, `Azure AMD
     EPYC 9V45`, and `Azure Intel Xeon Platinum 8370C` on Azure ext4). Because
     CPU-vs-filesystem composition shifts across these SKUs exceed the `#1238`
     render speedup (`cold.render / cold.parse` is `4.64–4.66` *pre*-`#1238` on
     AWS Xeon vs `4.57–4.59` *post*-`#1238` on Azure EPYC 7763, and
     `include.stage_commit / cold.render` shifts `6×` from `0.45` on AWS NVMe
     to `2.72` on Azure EPYC 9V45), no single global ratio limit can both pass
     every healthy runner and reject subtle single-host regressions. Disjoint
     `runner_profiles` match `(environment.os, environment.cpu)` case-insensitively,
     apply hardware-calibrated ratio overrides, record `runner_profile` in
     `gate-result.json`, fail closed on ambiguous multi-profile matches, and
     fall back to the cross-host `default` envelope on unrecognized hosts.

#### Margin calibration, runner-class design, and regression sensitivity

[`baselines/ci-gate-v2.json`](baselines/ci-gate-v2.json) (142 total checks: 7
preconditions, 3 corpus digests, 12 required-phase sets, 74 deterministic
counters, 30 phase ratios, 16 scaling ratios, and 5 disjoint `runner_profiles`)
is calibrated to direct post-#1238 (`#1211`) measurements across five measured
hardware classes:

| Runner profile | Evidence runs (`ubuntu-latest` / local) | Pre-#1238 `cold.render/parse` | Post-#1238 `cold.render/parse` (limit) | Post-#1238 `cascade/cold render` (limit) | Post-#1238 `inc.stage_commit/render` `min` (limit) | Post-#1238 `inc.stage_commit 50→500` `min` |
|---|---|---:|---:|---:|---:|---:|
| `linux-aws-xeon-6975p` | Paired A/B `48237914575` (`7.0.0-1018-aws`, `Xeon 6975P-C`) + pre-#1238 gate `48213289188` | `4.6446–4.6590` | `3.8264` (`4.5004`) | `0.7639` (`0.9314`) | `0.4492` (`0.7238`) | `9.70×` (`16.05×`) |
| `linux-azure-epyc-7763` | Full gate `48224265487` / `48227140582` / `48233382160` + paired A/B `48237910799` | `6.2702–6.3261` | `4.5707–4.5888` (`5.8360`) | `0.5204–0.5288` (`0.7639`) | `1.2538–1.3521` (`2.0782`) | `8.81×–10.33×` (`17.00×`) |
| `linux-azure-epyc-9v74` | Paired A/B `48235800710` / `48235804035` / `48235807612` (`AMD EPYC 9V74`) | `5.4573–5.5149` | `4.0189–4.0281` (`5.1351`) | `0.5688–0.5726` (`0.8230`) | `2.4602–2.5511` (`3.8767`) | `9.27×–9.75×` (`17.00×`) |
| `linux-azure-epyc-9v45` | Paired A/B `48235810938` / `48237906860` (`AMD EPYC 9V45`) | `5.7536–5.8468` | `4.1144–4.1884` (`5.3355`) | `0.5127–0.5337` (`0.7705`) | `1.9101–2.7217` (`4.1326`) | `9.60×–9.85×` (`17.00×`) |
| `darwin-apple-m4` | Clean local full gate runs at `08c4525f` and `d63b0337` (`Apple M4`) | `~5.1` | `3.31–3.47` (`4.4375`) | `0.2726` (`0.4453`) | `1.2709` (`1.9564`) | `9.84×` (`16.26×`) |
| `default` (unmatched fallback) | Cross-host envelope across all five measured classes above | — | `4.5888` (`5.8360`) | `0.7639` (`0.9314`) | `2.7217` (`4.1326`) | `10.33×` (`17.00×`) |

Every override in every `runner_profile` is backed by direct post-#1238
measurements on that SKU (no fabricated or unmeasured tight overrides).

- **Deterministic post-#1237 (`#1206`) & post-#1238 (`#1211`) counters (primary
  guard for `#1238` file-op regressions, 0% host noise on every runner):**
  - `output_reads`, `output_hashes`, `committed_files`, `staged_page_writes`,
    `unchanged_page_reuses`, and `stage_renames` are enforced with `tolerance: 0`
    across `parent:500` and `full-nav:100` (`cold`, `incremental-leaf`,
    `incremental-cascade`, `incremental-include`).
  - On `parent:500`: `cold` pins `staged_page_writes <= 500`, `committed_files <= 502`,
    `stage_renames <= 3`; `incremental-leaf` pins `staged_page_writes <= 1`,
    `committed_files <= 5`, `stage_renames <= 9`; `incremental-cascade` pins
    `staged_page_writes <= 1`, `unchanged_page_reuses == 499` (`exact`),
    `committed_files <= 5`, `stage_renames <= 9`; `incremental-include` pins
    `staged_page_writes <= 500`, `committed_files <= 504`, `stage_renames <= 508`.
    `full-nav:100` pins the matching `100`-page counts (`stage_renames`: `3` / `9` / `9` / `108`,
    `cascade unchanged_page_reuses == 99`).
  - Because `src/compile.zig` counts intra-stage atomic replaces (`!direct_stage`)
    in `stage_renames`, reintroducing pre-#1238 temp+rename staging (`direct_stage = false`)
    jumps `stage_renames` by `+N` (`3 -> 503` on cold, `508 -> 1008` on include),
    breaking fresh-dir cold commit jumps `stage_renames` from `3 -> 504`, and
    losing cascade unchanged-page reuse trips `staged_page_writes` (`1 -> 500`),
    `unchanged_page_reuses` (`499 -> 0`), `committed_files` (`5 -> 504`), and
    `stage_renames` (`9 -> 508`) — all with **0% host variance** on Azure, AWS,
    macOS, Windows, and `default` alike.
- **Why single global wall-clock ratios fail for `cold.render_ms` (and how
  `runner_profiles` close pure CPU render regressions):**
  - On AWS Xeon 6975P-C, `render_ms` (Oliver CPU + fast Nitro NVMe writes) is
    much faster relative to every other phase than on Azure EPYC 7763: even
    *pre*-`#1238` AWS Xeon (`48213289188` / `48237914575` base) had
    `cold.render / cold.parse = 4.64–4.66` (matching post-#1238 Azure EPYC 7763
    `4.57–4.59`), and every `cold.render / X` candidate (`timings_total`,
    `checks`, `search`, `proof_pack`, `fingerprint`, `touches`) was *lower* on
    pre-#1238 AWS than on post-#1238 Azure EPYC 7763.
  - Meanwhile, **within each runner SKU**, `cold.render / cold.parse` is tight
    (`0.69%` IQR on AWS Xeon `48237914575`; `0.23%–0.40%` cross-VM median drift
    across three EPYC 9V74 VMs and three EPYC 7763 VMs). Per-runner overrides
    therefore catch pure CPU-only render regressions (with zero extra syscalls)
    on every calibrated runner class: `4.5004` on `linux-aws-xeon-6975p` (fails
    real pre-#1238 AWS `4.6446` / `4.6590` with `+17.6%` headroom over
    `3.8264`), `5.8360` on `linux-azure-epyc-7763` (fails `6.27–6.33`), `5.1351`
    on `linux-azure-epyc-9v74` (fails `5.46–5.51`), `5.3355` on
    `linux-azure-epyc-9v45` (fails `5.75–5.85`), and `4.4375` on
    `darwin-apple-m4` (fails `~5.1`).
  - `parent-500-cascade-render-vs-cold-render` provides an additional same-host
    timing guard: pre-#1238 sat at `0.987–1.005` on every host, while post-#1238
    drops to `0.27` (M4), `0.52–0.57` (Azure), and `0.7639` (AWS, limit
    `0.9314`), failing pre-#1238 across all five runner profiles and `default`.
- **`X / cold.render_ms` ratios across runner SKUs:**
  - Because post-#1238 AWS Xeon (`48237914575`) lowered `cold.render_ms` to
    `19.83 ms`, `proof_pack / render` reached `0.3174`, `search / render`
    reached `0.3587`, `checks / render` reached `0.7235`, `fingerprint / render`
    reached `0.3353`, and `touches / render` reached `0.1515` — which would have
    failed or flaked under Azure-only Wave 4 limits (`0.3172` / `0.3698` /
    `0.7815`). Each `runner_profile` anchors `X / cold.render_ms` to that SKU's
    measured values with `1.45×–1.50×` + `0.015` floors, while `default` uses
    the cross-host max envelope.
- **Post-#1238 (`#1211`) `stage_commit_ms` duration coverage, `min` statistic,
  and exclusions:**
  - `incremental-include` (`O(N)` per-file publish of `N + 4` files) exhibits
    two distinct sources of host variance on `ubuntu-latest`:
    1. *6× CPU-vs-disk decoupling across SKUs:* `parent:500` `stage_commit /
       cold.render` (`min`) spans `0.4492` on AWS Xeon Nitro NVMe (`9.07 ms`
       commit), `1.25–1.35` on Azure EPYC 7763 (`54 ms`), `2.46–2.55` on Azure
       EPYC 9V74 (`70–72 ms`), and `1.91–2.72` on Azure EPYC 9V45 (`60–70 ms`).
    2. *Bimodal Azure ext4 writeback stalls:* on healthy Azure EPYC 9V74 run
       `48235800710`, 5 of 10 iterations stalled at `224–405 ms` (pushing the
       median ratio to `5.72` and median `50→500` scaling to `20.22×`), while
       `min` stayed at `72.21 ms` (`ratio = 2.5511`, `50→500 = 9.27×`, within
       `3.7%` of quiet EPYC 9V74 VMs `48235804035` and `48235807612`).
  - Switching `parent-500-include-stage-commit-vs-cold-render`,
    `full-nav-100-include-stage-commit-vs-cold-render`, and
    `parent-include-stage-commit-50-to-500` to `statistic: "min"` plus
    per-runner overrides eliminates bimodal writeback flakes while failing 2×
    `stage_commit` slowdowns decisively on AWS (`0.90 > 0.7238`), Azure EPYC
    7763 (`2.70 > 2.0782`), Azure EPYC 9V74 (`5.10 > 3.8767`), Azure EPYC 9V45
    (`5.44 > 4.1326`), and Apple M4 (`2.54 > 1.9564`), and failing 2× 500p
    scaling regressions (`18.5×–20.7× > 16.05×–17.00×`) on every host.
  - `cold` (`10–37 µs` Linux / `132 µs` M4, `O(1)` atomic directory rename) and
    `incremental-cascade` (`0.34–1.08 ms` Linux / `0.52 ms` M4, `O(1)` 5-file
    commit) keep noise-floor-protected ratios (`limit = 0.0232` cold,
    `0.0542–0.1070` cascade), while `incremental-leaf` `stage_commit_ms` and
    `O(1)` `50→500` scaling checks stay excluded for the same reasons (covered
    at `tolerance: 0` by `committed_files = 5` and `stage_renames = 9`).
- **Post-#1236 (`#1207`) `dependency_expand`, `graph_validate`, `leaf-total`,
  and 10× scaling checks:**
  - `parent-500-cold-graph-validate-vs-render` is per-runner calibrated
    (`0.0171` EPYC 7763, `0.0193` EPYC 9V74, `0.0192` EPYC 9V45, `0.0217` AWS /
    `default`, `0.0108` M4), failing pre-#1225 `graph_validate` (`0.0173` M4 /
    `0.0298` Linux).
  - `parent-500-leaf-total-vs-cold-total` (`baseline = 0.7533`, `1.35×` + `0.05`,
    `limit = 1.0670`) covers all five measured classes (`0.66–0.75`) and fails
    2× leaf-total regressions.
  - Sub-millisecond `dependency_expand` ratios keep noise floors (`0.005–0.010`),
    failing pre-#1236 cascade (`0.1449`) and include (`1.2512`) decisively.
  - All 16 `parent:50 -> parent:500` linear scaling checks remain active:
    render scaling uses `1.25×` + `0.50` (per-runner on AWS/EPYC 7763/M4,
    `14.75×` / `12.54×` / `14.44×` on `default`), `parent-include-stage-commit-50-to-500`
    uses `statistic: "min"`, `1.50×` + `1.50` (`16.05×` AWS, `16.26×` M4,
    `17.00×` Azure/`default`), and the remaining 12 linear checks use `1.6×` +
    `2.0` (`8.84×–19.24×`). `parent-include-dependency-expand-50-to-500` stays
    removed because 50p `dependency_expand_ms` is ~110 ns (clock overhead).

#### Residual host-dependence and explicit scope limits

Even with deterministic `#1238` counters and five measured `runner_profiles`,
three explicit limitations remain and are accepted rather than overclaimed:

1. **`full-nav:100` post-#1238 direct coverage:** `full-nav:100` was directly
   measured post-#1238 on `linux-azure-epyc-7763` and `darwin-apple-m4` (full
   `benchmark-gate` runs). On `linux-aws-xeon-6975p`, `linux-azure-epyc-9v74`,
   and `linux-azure-epyc-9v45` (measured via paired `benchmark-ab` on
   `parent:500` + `parent:50`), `full-nav:100` phase ratios fall through to the
   conservative `default` envelope (projected from pre-#1238 AWS `48213289188`
   and Azure EPYC 7763) until a full `benchmark-gate` CI run lands on those
   SKUs and tightens them via `update-baseline`.
2. **Unrecognized / future runner SKUs (`default` fallback):** an unseen
   `ubuntu-latest` SKU (for example `Azure Intel Xeon Platinum 8370C`, measured
   only at 2,000 pages in `48212954166`, or a future GitHub runner CPU/storage
   generation) falls back to `default`. On `default`:
   - All `#1238` file-operation regressions (`direct_stage = false`, fresh-dir
     commit fallback, cascade unchanged-page reuse loss) and `#1237` read/hash
     regressions remain **100% caught deterministically** (`tolerance: 0`).
   - `parent-500-cascade-render-vs-cold-render` (`0.9314`) and
     `parent-include-stage-commit-50-to-500` (`17.00×`, `min`) remain
     cross-runner effective.
   - Pure CPU-only `cold.render_ms` regressions (`+20%–35%` with zero extra
     syscalls) and `parent-500-include-stage-commit-vs-cold-render` have wider
     cross-host headroom on `default` (and carry residual flake risk if a
     future cloud runner pairs an even faster CPU with slower virtual-disk
     ext4 renames than Azure EPYC 9V45) until that SKU is measured and added
     to `runner_profiles`.
3. **Bimodal cloud disk stalls across all 10 iterations:** `statistic: "min"`
   tolerates up to 9 of 10 stalled iterations on `incremental-include`
   `stage_commit_ms` (proven on 5/10-stalled `48235800710`), but a sustained
   host-wide disk outage spanning all 10 consecutive iterations could still
   trip `stage_commit` ratios on a shared CI runner.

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
"per_iteration"`), `scaling_checks` (`pairing: "unpaired_summary"` or
`"per_iteration"`), and optional disjoint `runner_profiles` (keyed on
case-insensitive `os_contains` / `cpu_contains` substrings with checked-ID
`phase_ratio_overrides` / `scaling_overrides`). Unknown keys, retired
`schema_version: 1` baselines, malformed timestamps, Zig versions, or digests,
non-`ReleaseFast` metadata, invalid pairing modes, unit-to-metric mismatches,
nonzero tolerances on `exact` checks, malformed/ambiguous `runner_profiles`,
orphan override IDs, or invalid ratio multipliers fail closed before the
benchmark runs.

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
Zig version series, host assumptions, pairing modes, units, tolerances, and
`runner_profiles` matchers/overrides/ambiguity), per-iteration paired ratio
calculation when numerator and denominator minima occur on different iterations
(including fail-closed rejection of unmatched extra iterations on either
numerator or denominator), gate pass/fail comparison logic, realistic regression
detection against the checked-in baseline across Azure EPYC 7763, disk-stalled
Azure EPYC 9V74, AWS Xeon 6975P-C, Apple M4, and `default` fallback profiles
(`graph_validate`, pre-#1236 `dependency_expand`, pre-#1206 `output_reads`/
`output_hashes`, pre-#1211 `staged_page_writes`/`unchanged_page_reuses`/
`stage_renames` including `direct_stage=false`, synthetic 2× `parse` inflation,
pre-#1238 render restoration on Azure EPYC 7763/9V74, AWS Xeon 6975P-C
`4.6446`/`4.6590`, and Apple M4, cascade-vs-cold render regression, 2×
`incremental-include` and cold/cascade fallback `stage_commit` regressions
across Azure, AWS, and M4, 2× leaf-total, and 30× scaling), `INCOMPLETE` marker
refusal, and `update-baseline` policies (tighten-only default requiring explicit
`--allow-loosen` / `--keep-slower` opt-in, `--only-tighten`, clean-tree guard,
and matched-profile override preservation).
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
