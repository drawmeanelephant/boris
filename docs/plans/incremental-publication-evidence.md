# Incremental publication against committed bytes

**Decision for [#1240](https://github.com/drawmeanelephant/boris/issues/1240) · design only · 2026-12-12**

**Keep the current publication algorithm.** Reuse the per-page search
documents and Doctor analysis Boris already computes. Check relationships against the
current site and rebuilding the evidence chain whenever the inventory changes.
Do not add a persistent cache, change the wire formats or parallelize the
[coordinator](../contracts/parallel-rendering.md).

At 2,000 pages, removing the existing analysis cache cost **35.6 ms** per leaf
edit in a paired experiment. Avoiding three further inventory parses while
retaining digest verification saved **4.9 ms in isolation**, about 2.3% of a
leaf build before integration costs. The latter would couple the lifetimes of
four independent evidence writers. Defer it. No production speedup is claimed.

This revisits [the milestone](https://github.com/drawmeanelephant/boris/issues/1202)
and [its assessment](https://github.com/drawmeanelephant/boris/issues/1205)
on [`2727bc95`](https://github.com/drawmeanelephant/boris/commit/2727bc95a5272113c6b16ea8f4dc243d6887485c).
This revision includes the [analysis cache](../../src/doctor_analysis_cache.zig)
and [timing repair](https://github.com/drawmeanelephant/boris/issues/1233).
The governing [contracts](../contracts/README.md) remain unchanged.

## What a leaf edit costs

Local macOS 27.3, Apple M4 arm64, 16 GiB, Zig 0.17.1, ReleaseFast, one worker.
Run the [official harness](../../tools/benchmark/README.md) twice from a
clean checkout, with a new output directory each time.

```sh
mkdir -p .zig-cache
zig build --build-file tools/benchmark/build.zig -Doptimize=ReleaseFast
for run in a b; do
  ./tools/benchmark/zig-out/bin/boris-benchmark --out .zig-cache/issue1240-$run \
    --corpus parent:500,parent:1000,parent:2000 --skip-watch --runs 10 --warmup 2 --jobs 1
done
```

Medians in milliseconds, excluding two warmups per run. Wall time includes
process overhead. Phase columns use the compiler clock. These are local
diagnostics on a shared machine with warm filesystem caches. They do not set
CI thresholds or measure a change since the original Linux results.

| Pages | Cold wall A | Leaf wall A | Leaf wall B | Cascade wall A | Include wall A |
|---:|---:|---:|---:|---:|---:|
| 500 | 91.20 | 53.77 | 52.92 | 66.62 | 138.90 |
| 1,000 | 180.93 | 105.13 | 103.25 | 130.40 | 277.75 |
| 2,000 | 371.43 | 214.17 | 212.97 | 262.62 | 555.28 |

Both runs produced identical binary and corpus hashes. Selected leaf phases
from run A show where the time went.

| Pages | Render | Search | Link audit | Inventory | Evidence state | Checks | Claims | Touches | Proof Pack |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 500 | 0.19 | 1.63 | 0.68 | 0.51 | 1.00 | 11.97 | 0.76 | 1.96 | 4.70 |
| 1,000 | 0.26 | 3.05 | 1.36 | 0.84 | 1.67 | 24.58 | 1.26 | 4.17 | 9.30 |
| 2,000 | 0.36 | 5.95 | 2.71 | 1.67 | 2.98 | 49.59 | 2.29 | 9.39 | 18.54 |

At 2,000 pages in run A, leaf wall time ranged from
211.60 to 228.04 ms. Checks through Proof Pack took 79.80 ms together
(median of per-sample sums), 37.3% of wall time (median of per-sample shares).
Parse, dependency resolution and fingerprinting also cost 39.39, 21.49 and
40.70 ms respectively. Skipping evidence alone cannot make builds scale with
the number of edits.

The leaf rendered and staged one page with 1,999 cached skips. The ring edit
rendered 2,000 and reused 1,999 unchanged outputs after rendering. Both
recorded 4,024 output reads and 4,020 output hashes. These counters include
multiple passes. They are neither unique page counts nor the dirty set.

## Focused experiments

Use run A's snapshotted compiler and a copy of the final 2,000-page corpus.
Keep the harness layout, target name and jobs setting. Use fresh CLI processes
with `--incremental --quiet --timings`. Seed once, then repeat the following
sequence 12 times, discard the first two and take medians of `totalNs` and
the named phases in ms. A dash means the phase was absent.

| Step in each cycle | Total | Evidence state | Checks | Output reads / hashes |
|---|---:|---:|---:|---:|
| Change only the revision line of page 1999 | 213.44 | 2.96 | 49.70 | 4,024 / 4,020 |
| Rebuild unchanged | 128.53 | 2.69 | — | 2,010 / 2,007 |
| Rebuild unchanged with `--refresh-evidence` | 238.95 | 2.67 | 69.67 | 4,022 / 4,019 |
| Overwrite byte zero of proof HTML with `X` and rebuild | 209.97 | 5.31 | 48.90 | 4,029 / 4,025 |

Only the unchanged hit omitted all four derivation phases. A damaged last
report pays for verification up to that file and then full derivation and
recording. Forced refresh also bypasses post-commit analysis reuse, so its
difference from a warm hit does not isolate report writing.

**Existing cache.** For each of 12 pairs, seed page 1999 with the same
`before-i` marker before each arm, then edit to `target-i`. Move the target's
Doctor analysis file aside before the edit in one arm. Alternate which arm
runs first. After two warmups, all ten pairs had one dirty page and identical
search and proof hashes. The median paired penalty for removal was 35.59 ms
(range 31.11–48.00), including 14.24 ms in search and 20.63 ms in checks.
This measures the combined effect of loading, recomputing and recording.

**Cost of verification and repeated parsing.** Two disposable ReleaseFast Zig
probes called the production routines on the harness's final trees. Times are
isolated warm medians in ms, independent of the CLI phase samples.

| Pages | Committed subjects | Stream and compare payloads | Three inventory parses with hashing | Three hash-only reads | Paired difference |
|---:|---:|---:|---:|---:|---:|
| 500 | 501 | 5.59 | 1.60 | 0.34 | 1.26 |
| 1,000 | 1,001 | 11.66 | 2.92 | 0.51 | 2.41 |
| 2,000 | 2,001 | 23.71 | 5.76 | 0.91 | 4.86 |

- Parse inventory once outside the timer. For each committed record call
  [`streamFileNoFollow`](../../src/publication_checks.zig), collecting HTML
  and search as checks do. Compare count and SHA-256 and free each payload.
  Time 10 passes after two warmups. At 2,000 pages this read 4,538,930 bytes
  per pass. This omits Doctor, scope validation, cache and report work.
- Record the binding from a strict parse. Model the three later consumers with three
  separate [`EvidenceInput`](../../src/publication_evidence.zig) opens per
  arm, each with a fresh arena. Either call `artifact_inventory.parseStream`
  or drain the reader to EOF in 64 KiB chunks. Call `finish` and compare
  length and SHA-256 to the initial binding in both arms. Alternate arm order
  for 20 pairs after two warmups. The 2,000-page inventory was 737,401 bytes.
  The difference estimates avoidable parsing work. It excludes sharing the
  parsed value, error handling and any increase in peak memory.

## Where reuse is sound

The coordinator has three different questions to answer.

1. **What should render?** Rebuild the graph and resolve dependencies. A
   source-path swap can change a Markdown link even after its old reverse
   edge disappears. Keep [v7 freshness](../contracts/html-output.md#incremental-cache-freshness-output-digest)
   and the resolution-aware [heading key and ordered ID digest](../contracts/heading-ids.md).
   A matching fingerprint still requires verifying live HTML. Size only
   rejects candidates early. A dirty page can also render identical bytes.
2. **What did we publish?** Collect the complete current producer set, use
   staged replacements ahead of verified live HTML, audit before commit and
   commit the [inventory](../contracts/publication-artifacts.md) last in the
   payload transaction. A cache hit cannot supply a missing producer.
3. **What did we verify?** After commit and cleanup,
   [evidence reuse](../contracts/publication-checks.md#incremental-evidence-reuse)
   checks the target, compiler and state format, then verifies the digests
   of the inventory and all five outputs. A hit preserves the earlier
   observations. It performs no new
   post-commit payload scan. On a miss, checks reopen **every** committed
   subject with no-follow semantics, count and SHA-256 the observed bytes,
   then perform the whole-scope checks. Never carry pre-commit verification
   across that boundary to avoid a read.

### Decisions by value

| Value | Safe reusable work | Work that stays global under the current contracts |
|---|---|---|
| [Search](../contracts/rendered-search.md) | Keep the existing digest-keyed per-page reduction. Require the digest of the exact selected HTML. Rebind path and fallback title even for identical bodies. | Select non-drafts anew, order by output path and serialize and hash the complete v1 file. A rename or draft flip can change membership without changing HTML. |
| [Output link audit](../../src/link_audit.zig) | In principle, reuse lexical facts such as ordered attributes, raw values, positions, base tags and IDs for identical HTML. Keep scanning today. | Reapply the current source path, effective base, publication location and Markdown policy. Resolve against intended routes and check fragments against all rendered IDs. An unchanged referrer can break on a removed asset or ID. Preserve diagnostic order, fatal route errors and fragment warnings on both build and [validate](../contracts/validation.md). |
| [Inventory](../../src/artifact_inventory.zig) | Keep the overlay's precomputed lengths and digests and in-memory asset inputs. | Rebuild paths, kinds, producers, metadata including advertised status, portable collision checks, canonical order and exact file binding. A prior inventory can contain retired outputs. |
| [Checks](../../src/publication_checks.zig) | Keep compact Doctor analysis keyed by observed post-commit HTML digest. Rescan malformed or unusable entries. | Integrity, route and ID membership, search parity, coverage, counts, ordered findings and scope digests. Draft HTML supports the declared search scope even though it is excluded from expected documents. |
| [Claims](../contracts/publication-claims.md) | Keep fixed registry derivation. | Bind inventory and checks, validate counts and finding ranges, emit the complete report. |
| [Touch Atlas](../contracts/publication-touches.md) | An unchanged relation may survive logically. Keep the current derivation. | Bind all three inputs, validate scopes and claims, derive and verify the ordered graph. Insertions can shift indices throughout the graph. |
| [Proof Pack](../contracts/publication-proof-pack.md) | Keep the in-run relation index. | Bind and validate all four inputs, include binary provenance and output profile in presentation decisions, install JSON and HTML as one pair. |

### Why per-report commitments do little for leaf edits

Each report embeds a binding to **every** committed file on its left.

```text
inventory                               → checks (also observes committed subjects)
inventory + checks                      → claims
inventory + checks + claims             → touches
inventory + checks + claims + touches   → Proof Pack pair
```

Changing one payload digest changes the inventory and thus every downstream
binding, even if every verdict and relationship survives. A scope digest
covers the selected paths, kinds, lengths and SHA-256 values. It cannot
certify route dependencies, findings or actual file presence.

For example, in a one-page build with only `{{content}}` in the layout body,
flipping `published` to `draft` left the HTML bytes and the rendered-search
`supporting_sha256` unchanged. The inventory's `advertised` flag flipped
and search dropped the document. The incremental tree matched a clean build.
Reusing search membership by HTML digest alone would have exposed the draft.

[State v1](../../src/publication_evidence_state.zig) already records separate
output digests. A more granular policy could retain a verified prefix when
only a later report is damaged. For example, a bad proof HTML file could
trigger rebuilding the pair from the four verified inputs. This changes today's
full fallback on corruption, including its fresh payload observations.
It would require a new contract and tests for a recovery path, with no hit
on a changed inventory. **Keep full fallback.** A Merkle tree could identify changed
records but still needs verified leaves and cannot substitute its root for
SHA-256 of canonical JSON. Avoid a second persistent index, delta format or
general dependency engine.

## Failure and migration boundaries

- Keep the existing caches disposable. A bad analysis checksum, incompatible
  compiler or unsupported format is a miss. The checksum guards accidental
  damage, with no authentication against coherent rewrites. A bad evidence
  state or report forces derivation. Only successful incremental chains record
  state, atomically and best effort. `--refresh-evidence` bypasses evidence
  and post-commit analysis reuse. It need not disable pre-commit search reuse.
- Preserve the [cleanup decision](../../src/output_cleanup.zig) independently
  of any computation reuse. The prior migration parser is for ownership only.
  A v6 manifest cannot authorize render reuse under v7. Retiring a recorded
  legacy page needs a consistent candidate,
  corroborating committed kind and producer, live length and SHA-256, no
  conflict with any current producer or runtime alias, and confined no-follow
  operations. Preflight unsafe legacy parents before losing the old proof.
  Protect valid legacy paths across cleanup passes for that run when
  retirement cannot be proven.
  Later unrecorded files in scan-owned namespaces follow ordinary scan rules.
- A pre-commit audit failure leaves the old publication. A mid-commit failure
  can leave mixed payloads beside the old inventory. Rerun publication.
  After commit, a failed verdict is evidence. A checker, binding or write error
  instead exits 3, preserves earlier commits and stops the chain. Keep atomic
  report replacement and Proof Pack pair recovery. Never advance state on
  failure or treat a surviving state file as proof of a successful transaction.

## What would justify another change?

The smallest plausible experiment is to share **one immutable parsed
inventory within one target's successful derivation**. This would address
repeated parsing, without introducing cross-build state.

- [Checks](../../src/publication_checks.zig) would own the initial strict
  parse and binding in a dedicated arena surviving through the pair install.
  Each downstream writer would still open its own committed inputs in the
  existing order, drain the bounded inventory stream to EOF and require the
  same target, schema, byte count and digest before borrowing records.
- Preserve strict standalone readers, same-handle hash and parse guarantees,
  stale-binding errors, validation order and file-replacement tests. On
  mismatch never use borrowed records or reopen a changed path to retry.
  If preserving error classification requires buffering or another pass,
  stop. Keep the existing code unless repeated end-to-end measurements at
  1,000 and 2,000 pages show a gain distinguishable from noise without
  regressing memory or other scenarios.
- A persisted audit cache would additionally need to reproduce the audit's
  exact tag, base and attribute semantics. Doctor facts alone do not establish
  that equivalence. Even eliminating the **entire** measured audit saves only
  2.71 ms at 2,000 pages on this layout. Revisit only with a representative
  link-heavy corpus where scanning dominates.

### Timing and compatibility

Keep [`boris-timings` v1](../contracts/cli.md#timing-report---timings).
Attribute actual work to its consumer. `evidence_state` aggregates validation
and recording, with no overlap with derivation. A refresh skips validation
but still records on incremental success. A future partial hit must omit only
the phases actually skipped. Keep reads and hashes counted when parsing is
avoided. Do not infer hit counts from `fast_path_hits`.

No change to public evidence v1, IR, private cache formats or the
[benchmark baseline v2](../../tools/benchmark/baselines/ci-gate-v2.json).
The four measured gate scenarios change output or start cold. Keep all 16
cold and 17 incremental phases required, exact dirty/skip counts, upper
bounds, paired ratios and scaling checks. Exercise unchanged, forced and
repair paths separately. A newly skippable gated phase would require updating
the CLI contract, harness parsing, scenario-specific presence tests and
affected ratio denominators together. Never synthesize zero durations, drop
samples or loosen the baseline to make them fit.

### Evidence for acceptance

- **Clean equivalence.** Compare all owned payloads, search, inventory and
  five downstream files with a fresh output directory using the same binary
  and options. Exclude private caches. The harness compares page HTML. The
  separate 2,000-page probe also compared the published trees with jobs 1,
  4 and 4 again. All matched. Changing only page 1999 changed exactly two
  inventory records (that page and search) and all six proof files.
- **Semantic changes.** With a cached `one.html` linking to
  `two.html#anchor`, renaming the target heading produced
  `EFRAGMENTMISSING` and a failed rendered-HTML verdict, matching clean
  output. Removing the target left zero dirty pages yet failed before commit
  with `EROUTEMISSING` and preserved the prior tree. Also retain the
  [incremental fixtures](../../src/compile_incremental_test.zig) for source
  swaps, includes, cap spill and mixed search ordering. Exercise
  [draft exclusion](../../src/compile_search_sitemap_test.zig) with a status flip.
- **Corruption.** Overwrite one byte at a time, rebuild and compare again.
  On the probe, corrupting ring page 500 dirtied 2,000 but staged one HTML
  repair. Search and inventory damage was replaced during staging. All three
  restored the original inventory binding and reused reports. Damaging any
  of the five downstream files or the state forced full derivation. Damaging
  the analysis file allowed correct search regeneration and evidence reuse.
  Keep [post-commit tests](../../src/publication_checks.zig) for missing,
  truncated and equal-length mismatches, malformed HTML and cache damage.
- **Transaction faults.** Retain [failure injection](../../src/compile_publication_evidence_test.zig)
  at report boundaries, bounded reads, input replacement after open, pair
  rollback, retry after interruption, target isolation and v6 migration
  cases including foreign bytes, symlinked parents and case aliases.
- **Provenance limitation.** Seed an incremental build with one binary, then
  repeat with the same compiler ID built using `-Dvcs-revision=probe-B`.
  The reused pack retained the original producer token (`2727bc95`).
  Refresh changed only the JSON and HTML pair. State v1 does not separately
  key the revision or HTML4 presentation flag. Keep comparisons at fixed
  provenance and profile. Any future promise of clean parity across those
  changes needs both inputs in the reuse decision, a private state version
  bump and a one-time miss on old state. Public schemas need no change.
