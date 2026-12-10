#!/usr/bin/env python3
"""Bounded recovery for hosted-macOS runner acquisition failures.

The scanner deliberately defaults to dry-run. Live API access uses the GitHub
CLI's existing authentication; fixture mode is fully offline.
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import urllib.parse
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

ACQUISITION_ANNOTATION = (
    "The job was not acquired by Runner of type hosted even after multiple attempts"
)
MACOS_LABEL = "macos-latest"
LEGITIMATELY_SKIPPED_NAMES = {
    "standalone-tools-test (ubuntu-latest)",
    "standalone-tools-test (macos-latest)",
    "testdata-generator-test (Linux)",
    "job-runner smoke (Linux)",
    "job-runner image parity (manual)",
}
MAX_PAGES = 2


class SourceError(Exception):
    pass


class ShapeError(Exception):
    pass


def parse_time(value: Any) -> datetime:
    if not isinstance(value, str) or not value:
        raise ShapeError("timestamp is missing or not a string")
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as exc:
        raise ShapeError(f"invalid timestamp {value!r}") from exc
    if parsed.tzinfo is None:
        raise ShapeError(f"timestamp lacks a zone: {value!r}")
    return parsed.astimezone(timezone.utc)


def require_int(value: Any, name: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise ShapeError(f"{name} is missing or not an integer")
    return value


def require_str(value: Any, name: str) -> str:
    if not isinstance(value, str) or not value:
        raise ShapeError(f"{name} is missing or not a non-empty string")
    return value


class GhApiSource:
    def __init__(self, repository: str):
        self.repository = repository

    def now(self) -> datetime:
        return datetime.now(timezone.utc)

    def _gh(self, path: str, method: str = "GET") -> bytes:
        command = ["gh", "api"]
        if method != "GET":
            command.extend(["-X", method])
        command.append(path)
        proc = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if proc.returncode != 0:
            detail = proc.stderr.decode("utf-8", "replace").strip()
            raise SourceError(f"gh api {method} {path} failed: {detail}")
        return proc.stdout

    def get_json(self, path: str) -> Any:
        raw = self._gh(path)
        try:
            return json.loads(raw)
        except json.JSONDecodeError as exc:
            raise SourceError(f"gh api GET {path} returned malformed JSON") from exc

    def post(self, path: str) -> None:
        self._gh(path, method="POST")

    def _paginated(self, path: str, key: str | None) -> list[Any]:
        items: list[Any] = []
        for page in range(1, MAX_PAGES + 1):
            separator = "&" if "?" in path else "?"
            page_path = f"{path}{separator}per_page=100&page={page}"
            payload = self.get_json(page_path)
            page_items = payload.get(key) if key else payload
            if not isinstance(page_items, list):
                raise SourceError(f"paginated response for {path} has no list payload")
            items.extend(page_items)
            if len(page_items) < 100:
                return items
        raise SourceError(f"paginated response for {path} exceeds {MAX_PAGES} pages")

    def workflow_runs(self, workflow_file: str) -> list[Any]:
        encoded = urllib.parse.quote(workflow_file, safe="")
        payload = self.get_json(
            f"repos/{self.repository}/actions/workflows/{encoded}/runs?per_page=100"
        )
        runs = payload.get("workflow_runs") if isinstance(payload, dict) else None
        if not isinstance(runs, list):
            raise SourceError("workflow run list is malformed")
        return runs

    def branch_sha(self, branch: str) -> str:
        encoded = urllib.parse.quote(branch, safe="")
        payload = self.get_json(f"repos/{self.repository}/branches/{encoded}")
        try:
            sha = payload["commit"]["sha"]
        except (TypeError, KeyError) as exc:
            raise SourceError(f"branch {branch!r} response is malformed") from exc
        if not isinstance(sha, str) or not sha:
            raise SourceError(f"branch {branch!r} response has no commit sha")
        return sha

    def jobs(self, run_id: int, attempt: int) -> list[Any]:
        return self._paginated(
            f"repos/{self.repository}/actions/runs/{run_id}/attempts/{attempt}/jobs",
            "jobs",
        )

    def annotations(self, job_id: int) -> list[Any]:
        return self._paginated(
            f"repos/{self.repository}/check-runs/{job_id}/annotations",
            None,
        )


class FixtureSource:
    def __init__(self, repository: str, path: Path):
        self.repository = repository
        try:
            self.bundle = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            raise SourceError(f"cannot load fixture {path}: {exc}") from exc
        if not isinstance(self.bundle, dict):
            raise SourceError("fixture root must be an object")
        self.posts: list[str] = []

    def now(self) -> datetime:
        try:
            return parse_time(self.bundle.get("now"))
        except ShapeError as exc:
            raise SourceError(f"fixture now is invalid: {exc}") from exc

    def workflow_runs(self, workflow_file: str) -> list[Any]:
        del workflow_file
        runs = self.bundle.get("runs")
        if not isinstance(runs, list):
            raise SourceError("fixture runs must be a list")
        return runs

    def branch_sha(self, branch: str) -> str:
        branches = self.bundle.get("branches")
        if not isinstance(branches, dict) or branch not in branches:
            raise SourceError(f"fixture has no branch {branch!r}")
        sha = branches[branch]
        if not isinstance(sha, str) or not sha:
            raise SourceError(f"fixture branch {branch!r} sha is invalid")
        return sha

    def jobs(self, run_id: int, attempt: int) -> list[Any]:
        del attempt
        jobs_by_run = self.bundle.get("jobs")
        if not isinstance(jobs_by_run, dict) or str(run_id) not in jobs_by_run:
            raise SourceError(f"fixture has no jobs for run {run_id}")
        jobs = jobs_by_run[str(run_id)]
        if not isinstance(jobs, list):
            raise SourceError(f"fixture jobs for run {run_id} must be a list")
        return jobs

    def annotations(self, job_id: int) -> list[Any]:
        annotations_by_job = self.bundle.get("annotations")
        if not isinstance(annotations_by_job, dict):
            raise SourceError("fixture annotations must be an object")
        annotations = annotations_by_job.get(str(job_id), [])
        if not isinstance(annotations, list):
            raise SourceError(f"fixture annotations for job {job_id} must be a list")
        return annotations

    def post(self, path: str) -> None:
        self.posts.append(path)


@dataclass
class Decision:
    run_id: int
    eligible: bool
    reason: str
    verified_jobs: list[int]
    unverified_jobs: list[int]
    disqualifying_jobs: list[int]


def run_identity(run: dict[str, Any]) -> tuple[int, int, str, str, str]:
    run_id = require_int(run.get("id"), "run id")
    attempt = require_int(run.get("run_attempt"), "run attempt")
    branch = require_str(run.get("head_branch"), "head branch")
    sha = require_str(run.get("head_sha"), "head sha")
    head_repository_value = run.get("head_repository")
    if not isinstance(head_repository_value, dict):
        raise ShapeError("head repository is missing or not an object")
    head_repository = require_str(
        head_repository_value.get("full_name"),
        "head repository full_name",
    )
    return run_id, attempt, branch, sha, head_repository


def zero_step_macos_shape(job: dict[str, Any]) -> bool:
    try:
        conclusion = job.get("conclusion")
        labels = job.get("labels")
        steps = job.get("steps")
        runner_name = job.get("runner_name")
        runner_id = job.get("runner_id")
    except AttributeError:
        return False
    return (
        conclusion == "cancelled"
        and labels == [MACOS_LABEL]
        and isinstance(steps, list)
        and len(steps) == 0
        and runner_name in (None, "")
        and runner_id in (None, 0)
    )


def has_acquisition_annotation(annotations: list[Any]) -> bool:
    for annotation in annotations:
        if isinstance(annotation, dict) and annotation.get("message") == ACQUISITION_ANNOTATION:
            return True
    return False


def classify_run(
    source: Any,
    repository: str,
    run: dict[str, Any],
    latest_by_head: dict[tuple[str, str], int],
) -> Decision:
    try:
        run_id, attempt, branch, sha, head_repository = run_identity(run)
    except ShapeError as exc:
        return Decision(0, False, f"malformed run identity: {exc}", [], [], [])

    empty = Decision(run_id, False, "", [], [], [])
    if head_repository != repository:
        empty.reason = "head repository is not the scanned repository"
        return empty
    if attempt != 1:
        empty.reason = f"retry cap exhausted: run attempt is {attempt}, not 1"
        return empty
    if latest_by_head.get((branch, sha)) != run_id:
        empty.reason = "superseded by a newer CI run for the same branch head"
        return empty

    try:
        branch_head = source.branch_sha(branch)
    except SourceError as exc:
        empty.reason = f"branch freshness unavailable: {exc}"
        return empty
    if branch_head != sha:
        empty.reason = "stale branch: branch head moved after this run"
        return empty

    try:
        jobs = source.jobs(run_id, attempt)
    except (SourceError, ShapeError) as exc:
        empty.reason = f"jobs unavailable or malformed: {exc}"
        return empty

    aggregate_count = 0
    verified: list[int] = []
    unverified: list[int] = []
    disqualifying: list[int] = []
    try:
        for raw_job in jobs:
            if not isinstance(raw_job, dict):
                raise ShapeError("job entry is not an object")
            job_id = require_int(raw_job.get("id"), "job id")
            name = require_str(raw_job.get("name"), "job name")
            conclusion = raw_job.get("conclusion")
            if name == "ci":
                aggregate_count += 1
                continue
            if conclusion == "success":
                continue
            if conclusion == "skipped" and name in LEGITIMATELY_SKIPPED_NAMES:
                continue
            if zero_step_macos_shape(raw_job):
                annotations = source.annotations(job_id)
                if has_acquisition_annotation(annotations):
                    verified.append(job_id)
                else:
                    unverified.append(job_id)
            else:
                disqualifying.append(job_id)
    except (SourceError, ShapeError) as exc:
        return Decision(
            run_id,
            False,
            f"job evidence unavailable or malformed: {exc}",
            verified,
            unverified,
            disqualifying,
        )

    decision = Decision(run_id, False, "", verified, unverified, disqualifying)
    if aggregate_count != 1:
        decision.reason = f"expected exactly one ci aggregate job, saw {aggregate_count}"
    elif disqualifying:
        decision.reason = "product failure or non-acquisition cancellation present"
    elif unverified:
        decision.reason = "zero-step macOS candidate lacks the exact acquisition annotation"
    elif not verified:
        decision.reason = "no verified hosted-macOS acquisition casualty"
    else:
        decision.eligible = True
        decision.reason = "eligible: only verified hosted-macOS acquisition casualties failed"
    return decision


def basic_scan_candidate(
    run: Any,
    now: datetime,
    lookback: timedelta,
    quiet_period: timedelta,
) -> bool:
    if not isinstance(run, dict):
        return False
    if run.get("status") != "completed" or run.get("conclusion") != "failure":
        return False
    try:
        created = parse_time(run.get("created_at"))
        updated = parse_time(run.get("updated_at"))
    except ShapeError:
        return False
    return created >= now - lookback and updated <= now - quiet_period


def latest_run_by_head(runs: list[Any]) -> dict[tuple[str, str], int]:
    latest: dict[tuple[str, str], tuple[datetime, int]] = {}
    for run in runs:
        if not isinstance(run, dict):
            continue
        try:
            run_id, _attempt, branch, sha, _repo = run_identity(run)
            created = parse_time(run.get("created_at"))
        except ShapeError:
            continue
        key = (branch, sha)
        previous = latest.get(key)
        if (
            previous is None
            or created > previous[0]
            or (created == previous[0] and run_id > previous[1])
        ):
            latest[key] = (created, run_id)
    return {key: run_id for key, (_created, run_id) in latest.items()}


def append_post_log(path: str | None, endpoint: str) -> None:
    if path:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(endpoint + "\n")


def scan(args: argparse.Namespace) -> tuple[str, int]:
    if args.fixture_file:
        source: Any = FixtureSource(args.repository, Path(args.fixture_file))
    else:
        source = GhApiSource(args.repository)

    now = source.now()
    lookback = timedelta(hours=args.lookback_hours)
    quiet_period = timedelta(minutes=args.min_age_minutes)
    runs = source.workflow_runs(args.workflow_file)
    latest_by_head = latest_run_by_head(runs)
    candidates = [
        run
        for run in runs
        if basic_scan_candidate(run, now, lookback, quiet_period)
    ]
    candidates.sort(key=lambda run: parse_time(run.get("created_at")))
    candidates = candidates[: args.max_candidates]

    lines = [
        "## CI macOS acquisition recovery",
        "",
        f"- Repository: `{args.repository}`",
        f"- Mode: `{'apply' if args.apply else 'dry-run'}`",
        f"- Scan window: last {args.lookback_hours:g}h; quiet period {args.min_age_minutes:g}m",
        "- Retry budget: at most "
        f"{args.max_retries} partial failed-jobs rerun(s), first attempt only",
        f"- Failed completed runs in window: {len(candidates)}",
        "",
    ]

    retries = 0
    retried_runs: list[int] = []
    for run in candidates:
        decision = classify_run(source, args.repository, run, latest_by_head)
        action = "declined"
        if decision.eligible and retries < args.max_retries:
            endpoint = f"repos/{args.repository}/actions/runs/{decision.run_id}/rerun-failed-jobs"
            if args.apply:
                source.post(endpoint)
                append_post_log(args.post_log, endpoint)
                action = "retried failed jobs"
                retried_runs.append(decision.run_id)
            else:
                action = "dry-run: would retry failed jobs"
            retries += 1
        lines.append(f"- Run `{decision.run_id}`: {action}; {decision.reason}")
        if decision.verified_jobs:
            jobs = ", ".join(map(str, decision.verified_jobs))
            lines.append(f"  - verified acquisition casualties: {jobs}")
        if decision.unverified_jobs:
            jobs = ", ".join(map(str, decision.unverified_jobs))
            lines.append(f"  - unverified candidates: {jobs}")
        if decision.disqualifying_jobs:
            jobs = ", ".join(map(str, decision.disqualifying_jobs))
            lines.append(f"  - disqualifying leaf jobs: {jobs}")

    if not candidates:
        lines.append("- No completed failed CI runs old enough to classify.")
    lines.extend(["", f"Retries requested: {len(retried_runs)}"])
    return "\n".join(lines) + "\n", len(retried_runs)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", default=os.environ.get("GITHUB_REPOSITORY", ""))
    parser.add_argument("--workflow-file", default="ci.yml")
    parser.add_argument("--lookback-hours", type=float, default=12.0)
    parser.add_argument("--min-age-minutes", type=float, default=30.0)
    parser.add_argument("--max-candidates", type=int, default=10)
    parser.add_argument("--max-retries", type=int, default=1)
    parser.add_argument("--apply", action="store_true", help="request partial failed-jobs reruns")
    parser.add_argument("--fixture-file", help="offline fixture bundle JSON")
    parser.add_argument("--post-log", help="append rerun endpoints here (fixture verification)")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if not args.repository or "/" not in args.repository:
        parser.error("--repository or GITHUB_REPOSITORY must be owner/name")
    if args.max_retries < 0 or args.max_candidates < 1:
        parser.error("invalid scan bounds")
    try:
        summary, _retries = scan(args)
    except (SourceError, ShapeError) as exc:
        print(f"ci-macos-acquisition-recovery: fail closed: {exc}", file=sys.stderr)
        return 2
    print(summary, end="")
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with open(summary_path, "a", encoding="utf-8") as handle:
            handle.write(summary)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
