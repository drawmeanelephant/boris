# CI macOS acquisition recovery

This is the operational decision record for [#1245](https://github.com/drawmeanelephant/boris/issues/1245).
It covers only hosted `macos-latest` jobs that never acquire a runner. It is not
a Boris product/compiler contract.

## Decision

Use a **scheduled scan** (`.github/workflows/ci-macos-recovery.yml`), not a
manual-only runbook and not immediate `workflow_run` automation.

- A manual-only runbook cannot enforce the classifier before GitHub's manual
  rerun control, so it leaves incorrect partial retries possible.
- Immediate `workflow_run` automation reacts during the same hosted-macOS
  capacity wave and can re-queue every failed PR at once.
- A twice-hourly scheduled scan supplies backoff by design, can examine a
  bounded batch of recent failures, and can choose only the oldest eligible
  run. The workflow-level concurrency group serializes scans globally.

The scanner is [`scripts/ci-macos-acquisition-recovery.py`](../scripts/ci-macos-acquisition-recovery.py).
Scheduled runs apply eligible partial reruns. Manual workflow dispatch defaults
to dry-run; the dispatcher must explicitly choose `apply` to write.

## Retry budget, backoff, and concurrency

- Retry budget per run: **one automatic partial rerun**, because only
  `run_attempt == 1` is eligible. Manual reruns move the run beyond that budget.
- Retry budget per scan: **one run**, even if several independent runs are
  eligible. Later scans can reconsider remaining failures after another quiet
  period.
- Backoff: a failed run must be completed for at least **30 minutes** before
  classification; the scan looks back at most **12 hours**.
- Global concurrency: one recovery workflow instance at a time for the
  repository (`cancel-in-progress: false`).
- Scan bound: at most the 10 oldest in-window failed runs per scan, so a large
  incident cannot turn recovery itself into an API or queue storm.
- Write shape: only `POST /actions/runs/{run_id}/rerun-failed-jobs`; never a
  full-workflow rerun.

## Eligibility classifier

A run is eligible only when every condition holds:

1. It is a completed failed `CI` workflow run in the scanned repository.
2. It is still the newest CI run for the same branch and head SHA.
3. Its branch is same-repository and the live branch head still equals the
   run's `head_sha`.
4. Exactly one aggregate `ci` job is present.
5. Every non-aggregate leaf job is `success` or a skip of a named conditional
   lane (`standalone-tools-test`, `testdata-generator-test`, `job-runner smoke`,
   or manual `job-runner image parity`), except one or more hosted
   `macos-latest` jobs that are `cancelled` with zero steps, no runner id, no
   runner name, and the exact check-run annotation:
   `The job was not acquired by Runner of type hosted even after multiple attempts`.
6. No product failure, timeout, human cancellation, concurrency cancellation,
   unexpected required-lane skip, or zero-step macOS candidate without that
   exact annotation is present.

Anything malformed, unavailable, stale, superseded, partially verified, or
outside that shape is declined. Per-run API or evidence-schema failures decline
that run without a write; top-level scan or fixture failures exit nonzero
rather than guessing.

## Fixture tests

[`scripts/test-ci-macos-acquisition-recovery.py`](../scripts/test-ci-macos-acquisition-recovery.py)
is offline and covers:

- eligible acquisition-only failure, including the exact partial-rerun endpoint;
- dry-run default;
- genuine product failure mixed with an acquisition casualty;
- unverified zero-step macOS candidate;
- stale branch head;
- an unexpected skip of a required lane;
- second-attempt retry-cap exhaustion;
- replacement by a newer same-head CI run.

The required Linux `ci-recovery-test` lane runs these fixtures on every CI
run, and the recovery workflow executes them again before every live scan. A
fixture failure therefore blocks both scanner changes and the write-capable
scanner itself.

Local review commands:

```sh
python3 scripts/test-ci-macos-acquisition-recovery.py
python3 scripts/ci-macos-acquisition-recovery.py --repository drawmeanelephant/boris
```

The second command is a dry-run unless `--apply` is passed. Normal operators
should use the workflow's manual dispatch input rather than a locally
credentialed apply run, so the write remains visible in Actions history.

## Operational limitation before merge

GitHub only runs scheduled workflows from the default branch. The automatic
end-to-end path cannot execute before this workflow reaches `main`; pre-merge
verification is the offline fixture suite plus live dry-run classification.
