#!/usr/bin/env bash
# One-shot performance regression gate mirroring the CI `benchmark-gate` lane,
# so local and CI checks cannot drift. Runs the benchmark harness + gate unit
# tests, builds boris-benchmark in ReleaseFast, runs a ReleaseFast measurement
# over the pinned deterministic corpus (parent:50, parent:500, full-nav:100;
# --skip-watch), and checks deterministic counters, required phases, within-run
# phase ratios, and 10x scaling ratios against the checked-in baseline.
#
# Artifacts (report.json, environment.json, source.diff, gate-result.json, raw
# *.timings.json and *.stderr.log) are ALWAYS retained under BENCH_OUT on both
# pass and failure so regressions can be inspected without re-running.
#
# Ends with the standard gate NDJSON summary line (scripts/gate-lib.sh /
# scripts/gate-summary.mjs). Run from the repository root:
#
#   bash scripts/gate-benchmark.sh
#
# Environment overrides:
#   BORIS_BENCHMARK_OUT            relative output dir (default .zig-cache/benchmark-gate)
#   BORIS_BENCHMARK_BASELINE       baseline JSON (default tools/benchmark/baselines/ci-gate-v1.json)
#   BORIS_BENCHMARK_CORPUS         corpus spec (default parent:50,parent:500,full-nav:100)
#   BORIS_BENCHMARK_RUNS           measured runs >= 10 (default 10)
#   BORIS_BENCHMARK_WARMUP         warmup runs >= 1 (default 2)
#   BORIS_BENCHMARK_JOBS           boris --jobs (default 1)
#   BORIS_BENCHMARK_RATIO_FACTOR   optional positive float override (e.g. 0.0001 to prove failure)
#   BORIS_BENCHMARK_SCALING_FACTOR optional positive float override (e.g. 0.0001 to prove failure)
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$root"
# shellcheck source=scripts/gate-lib.sh
source "$root/scripts/gate-lib.sh"
GATE_EVENT="benchmark-gate"

DEFAULT_OUT=".zig-cache/benchmark-gate"
BENCH_OUT="${BORIS_BENCHMARK_OUT:-$DEFAULT_OUT}"
BASELINE="${BORIS_BENCHMARK_BASELINE:-tools/benchmark/baselines/ci-gate-v1.json}"
CORPUS="${BORIS_BENCHMARK_CORPUS:-parent:50,parent:500,full-nav:100}"
RUNS="${BORIS_BENCHMARK_RUNS:-10}"
WARMUP="${BORIS_BENCHMARK_WARMUP:-2}"
JOBS="${BORIS_BENCHMARK_JOBS:-1}"

case "$BENCH_OUT" in
  ""|/*|*..*|.|./)
    fail "BORIS_BENCHMARK_OUT must be a safe relative path inside the repo (got '$BENCH_OUT')"
    emit_summary false 0 "unsafe BORIS_BENCHMARK_OUT"
    exit 2
    ;;
esac

if [[ ! -f "$BASELINE" ]]; then
  fail "baseline file not found: $BASELINE"
  emit_summary false 0 "missing baseline"
  exit 2
fi

mkdir -p .zig-cache
# Clear only the script-owned default directory before starting; custom
# BORIS_BENCHMARK_OUT paths must be new (enforced by boris-benchmark).
if [[ "$BENCH_OUT" == "$DEFAULT_OUT" && -e "$BENCH_OUT" ]]; then
  rm -rf "$BENCH_OUT"
fi

run_benchmark_and_gate() {
  local args=(
    ./tools/benchmark/zig-out/bin/boris-benchmark
    --out "$BENCH_OUT"
    --corpus "$CORPUS"
    --runs "$RUNS"
    --warmup "$WARMUP"
    --jobs "$JOBS"
    --optimize ReleaseFast
    --skip-watch
    --check-baseline "$BASELINE"
  )
  if [[ -n "${BORIS_BENCHMARK_RATIO_FACTOR:-}" ]]; then
    args+=(--ratio-factor "$BORIS_BENCHMARK_RATIO_FACTOR")
  fi
  if [[ -n "${BORIS_BENCHMARK_SCALING_FACTOR:-}" ]]; then
    args+=(--scaling-factor "$BORIS_BENCHMARK_SCALING_FACTOR")
  fi
  "${args[@]}"
}

run_stage "benchmark harness and gate tests" \
  zig build --build-file tools/benchmark/build.zig test
run_stage "build boris-benchmark ReleaseFast" \
  zig build --build-file tools/benchmark/build.zig -Doptimize=ReleaseFast
run_stage "ReleaseFast benchmark + regression gate" \
  run_benchmark_and_gate

printf '\nbenchmark gate: PASSED (artifacts retained at %s)\n' "$BENCH_OUT"
emit_summary true "$total_ms"
