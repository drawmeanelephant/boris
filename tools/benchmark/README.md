# Measure Boris builds

This opt-in Zig tool implements the Boris-only measurement stage of
[issue #1183](https://github.com/drawmeanelephant/boris/issues/1183). It is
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

To select another configuration:

```bash
./tools/benchmark/zig-out/bin/boris-benchmark --out .zig-cache/benchmark-jobs4 \
    --jobs 4 --optimize ReleaseSafe --runs 10 --warmup 2
```

Defaults are 50, 500, and 2,000 pages, ten measured runs per scenario, two warmup
runs, and one worker. `--pages N` selects a single size for tool validation.
`--runs` requires at least ten; `--warmup` requires at least one.

Read `report.json` for the environment, binary hash, corpus hashes, raw samples,
and median/minimum/maximum summaries. Warmup samples remain in the report but
are excluded from summaries. RSS is in bytes; all times are in milliseconds.
`environment.json` records the environment before compilation. Watch logs live under each corpus's ignored `.boris-cache/` directory, and
rebuild events naming other inputs abort the run. Logs and generated
content remain in the output directory. An `INCOMPLETE` marker means the run
failed or was interrupted: do not use that directory as a completed benchmark.

## Measurement boundaries

The corpus contains a Trunk, Satellites, a ring of wiki-links, prose, headings,
a table, a Zig code fence, and an included shared fragment on every page. It is
synthetic and deterministic. The layout renders the direct parent (`{{parent}}`)
rather than repeating a whole-site navigation tree on every page. Corpus
version 1 hashes initial page bytes in numeric order, then the shared include
and layout bytes. The retained content contains the final watch revision;
regenerate to recover the initial digest.

**Why the default benchmark stays `{{parent}}`-only (#1210):** the benchmark
corpus is a flat star topology (one root Trunk `page-0` with `N − 1` direct
Satellites). Putting whole-site `{{nav}}` into that corpus causes quadratic
`O(N²)` HTML output amplification that dominates build time, search indexing,
link auditing, and publication checks instead of measuring per-page compiler
throughput. Neither `{{nav depth=2}}` nor `{{nav scope=section}}` bounds a
single-Trunk star (all `N − 1` Satellites sit at level 2 inside the single
section), and replacing the layout would invalidate Corpus version 1 hashes.
Navigation-density comparisons belong in
[`tools/testdata-generator`](../testdata-generator/README.md), whose
multi-Trunk guide forest (≤ 24 pages per guide Trunk) separates whole-site
`readme-realistic-v1` (`{{nav}}`), section-scoped `section-nav-v1`
(`{{nav scope=section}}`), and direct-children `bounded-nav-v1`
(`{{breadcrumb}} {{children}}`) on the same deterministic corpus shape.

Each iteration measures a cold build, seeds incremental state outside the timed
region, edits one leaf, then measures an incremental build. Warmups precede
measured iterations. This fixed order is a baseline protocol, not an interleaved
comparison between tools or configurations.

- `cold.wall_ms` covers process spawn through successful child exit, with no
  prior output tree or compiler cache. OS filesystem caches are **not** flushed.
- `incremental-edit.wall_ms` covers a new CLI process rebuilding after a one-leaf
  edit with a populated output cache. This is not an unchanged-input no-op run.
- Both CLI scenarios record per-child peak RSS through Zig's resource-usage API.
  Output checks, cache seeding, source edits, and clean-reference builds occur
  outside the timed region. Missing RSS or a failed child aborts the run.
- `watch-edit.wall_ms` covers the atomic source edit through receipt of an HTTP
  response containing that edit's unique revision. It includes watcher polling,
  debounce, compilation, publication, and probe overhead. This is an upper bound
  with a 20 ms polling interval, not the compiler's internal build timer.
- `watch-edit.request_ttfb_ms` is curl's `time_starttransfer` for the first request
  whose response contains the fresh revision. It measures that request's TTFB,
  separately from the edit-to-response latency. Curl uses loopback directly,
  bypasses proxies, fails on HTTP errors, and has a two-second request timeout.
- Watch startup and each fresh-response wait have a 30-second deadline. The
  runner checks the versioned NDJSON handshake and refuses watch failures.
  It reaps its watch child on exit. CLI builds use the normal blocking wait.

The runner checks the exact emitted page count and rendered tables, code,
includes, links, and revision markers after CLI builds. Every incremental edit
must appear in output, and all page HTML must match a separate clean build of
that revision byte for byte. Watch samples require fresh served bytes. A failed
check aborts rather than becoming a fast sample.

## Validate the tool

```bash
zig test tools/benchmark/main.zig
./tools/benchmark/zig-out/bin/boris-benchmark --out .zig-cache/benchmark-check --pages 50
```

The focused tests check corpus reproduction and watch failure detection. They
reject configurations that omit
warmup, under-sample, exceed worker limits, or escape the output location.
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
