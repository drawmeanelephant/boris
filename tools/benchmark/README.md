# Measure Boris builds

This opt-in Zig tool implements the Boris-only measurement stage of
[issue #1183](https://github.com/drawmeanelephant/boris/issues/1183) and the
incremental scenario split and attribution from
[issue #1203](https://github.com/drawmeanelephant/boris/issues/1203). It is
independent of the root build and CI gates. No comparative results are published.
The cross-generator shootout remains separate work.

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
`both`. `--runs` requires at least ten; `--warmup` requires at least one.

Read `report.json` (schema version 2) for the environment, binary hash, corpus
hashes per profile, raw samples (including `--timings` phase durations such as
`stage_commit_ms` and `dirty_pages` / `cached_page_skips` / `output_reads` /
`output_hashes` / `committed_files` / `staged_page_writes` /
`unchanged_page_reuses` / `stage_renames` counters), and median/minimum/maximum summaries. Warmup
samples remain in the report but are excluded from summaries. RSS is in bytes;
all times are in milliseconds. `environment.json` records the environment before
compilation. Watch logs live under each corpus's ignored `.boris-cache/`
directory, and rebuild events naming other inputs abort the run. Logs,
`--timings` JSON captures, and generated content remain in the output directory.
An `INCOMPLETE` marker means the run failed or was interrupted: do not use that
directory as a completed benchmark.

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

## Validate the tool

```bash
zig test tools/benchmark/main.zig
./tools/benchmark/zig-out/bin/boris-benchmark --out .zig-cache/benchmark-check --pages 50 --profile both
```

The focused tests check corpus reproduction, profile separation, unreferenced
leaf topology, `--timings` scenario count/attribution enforcement, and watch
failure detection. They reject configurations that omit warmup, under-sample,
exceed worker limits, select unknown profiles, or escape the output location.
The second command exercises real compiler processes and the loopback server.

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
