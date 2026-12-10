#!/usr/bin/env python3
"""Offline fixture tests for ci-macos-acquisition-recovery.py."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCANNER = ROOT / "scripts" / "ci-macos-acquisition-recovery.py"
REPO = "drawmeanelephant/boris"
SHA = "a" * 40
NOW = "2026-01-01T12:00:00Z"
CREATED = "2026-01-01T10:00:00Z"
UPDATED = "2026-01-01T10:30:00Z"
ANNOTATION = "The job was not acquired by Runner of type hosted even after multiple attempts"


def run(
    run_id: int = 1001,
    *,
    attempt: int = 1,
    sha: str = SHA,
    created: str = CREATED,
    updated: str = UPDATED,
    conclusion: str = "failure",
) -> dict:
    return {
        "id": run_id,
        "status": "completed",
        "conclusion": conclusion,
        "run_attempt": attempt,
        "event": "pull_request",
        "head_branch": "topic/ci",
        "head_sha": sha,
        "head_repository": {"full_name": REPO},
        "created_at": created,
        "updated_at": updated,
    }


def job(
    job_id: int,
    name: str,
    conclusion: str,
    *,
    labels: list[str],
    steps: list | None = None,
    runner_id: int | None = 501,
    runner_name: str | None = "GitHub Actions 501",
) -> dict:
    return {
        "id": job_id,
        "name": name,
        "status": "completed",
        "conclusion": conclusion,
        "labels": labels,
        "steps": [{"name": "checkout"}] if steps is None else steps,
        "runner_id": runner_id,
        "runner_name": runner_name,
    }


def acquisition_job(job_id: int = 2003, name: str = "build-and-test (macos-latest)") -> dict:
    return job(
        job_id,
        name,
        "cancelled",
        labels=["macos-latest"],
        steps=[],
        runner_id=0,
        runner_name="",
    )


def base_bundle() -> dict:
    return {
        "now": NOW,
        "runs": [run()],
        "branches": {"topic/ci": SHA},
        "jobs": {
            "1001": [
                job(2001, "ci", "failure", labels=["ubuntu-latest"]),
                job(2002, "build-and-test (ubuntu-latest)", "success", labels=["ubuntu-latest"]),
                job(
                    2004,
                    "testdata-generator-test (Linux)",
                    "skipped",
                    labels=["ubuntu-latest"],
                    steps=[],
                    runner_id=None,
                    runner_name=None,
                ),
                acquisition_job(),
            ]
        },
        "annotations": {"2003": [{"message": ANNOTATION}]},
    }


class RecoveryFixtureTests(unittest.TestCase):
    def invoke(
        self,
        bundle: dict,
        *,
        apply: bool = False,
    ) -> tuple[subprocess.CompletedProcess, str]:
        with tempfile.TemporaryDirectory(prefix="boris-ci-recovery-test-") as temp:
            temp_path = Path(temp)
            fixture = temp_path / "fixture.json"
            post_log = temp_path / "posts.log"
            fixture.write_text(json.dumps(bundle), encoding="utf-8")
            command = [
                sys.executable,
                str(SCANNER),
                "--repository",
                REPO,
                "--fixture-file",
                str(fixture),
                "--post-log",
                str(post_log),
            ]
            if apply:
                command.append("--apply")
            proc = subprocess.run(command, cwd=ROOT, text=True, capture_output=True)
            posts = post_log.read_text(encoding="utf-8") if post_log.exists() else ""
            return proc, posts

    def assert_clean_decline(self, bundle: dict, reason: str) -> str:
        proc, posts = self.invoke(bundle, apply=True)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(posts, "", proc.stdout)
        self.assertIn(reason, proc.stdout)
        return proc.stdout

    def test_eligible_fixture_requests_partial_failed_jobs_rerun(self) -> None:
        proc, posts = self.invoke(base_bundle(), apply=True)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(
            posts,
            "repos/drawmeanelephant/boris/actions/runs/1001/rerun-failed-jobs\n",
        )
        self.assertIn("retried failed jobs", proc.stdout)
        self.assertIn("verified acquisition casualties: 2003", proc.stdout)

    def test_eligible_fixture_defaults_to_dry_run_without_post(self) -> None:
        proc, posts = self.invoke(base_bundle(), apply=False)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(posts, "")
        self.assertIn("dry-run: would retry failed jobs", proc.stdout)

    def test_product_failure_disqualifies_otherwise_eligible_run(self) -> None:
        bundle = base_bundle()
        bundle["jobs"]["1001"][1]["conclusion"] = "failure"
        self.assert_clean_decline(bundle, "product failure or non-acquisition cancellation present")

    def test_unverified_zero_step_candidate_does_not_retry(self) -> None:
        bundle = base_bundle()
        message = "Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."
        bundle["annotations"]["2003"] = [{"message": message}]
        self.assert_clean_decline(
            bundle,
            "zero-step macOS candidate lacks the exact acquisition annotation",
        )

    def test_stale_branch_does_not_retry(self) -> None:
        bundle = base_bundle()
        bundle["branches"]["topic/ci"] = "b" * 40
        self.assert_clean_decline(bundle, "stale branch: branch head moved after this run")

    def test_required_job_skip_is_not_legitimate(self) -> None:
        bundle = base_bundle()
        bundle["jobs"]["1001"][1]["conclusion"] = "skipped"
        self.assert_clean_decline(bundle, "product failure or non-acquisition cancellation present")

    def test_retry_cap_excludes_second_attempt(self) -> None:
        bundle = base_bundle()
        bundle["runs"][0]["run_attempt"] = 2
        self.assert_clean_decline(bundle, "retry cap exhausted: run attempt is 2, not 1")

    def test_newer_same_head_run_supersedes_failed_run(self) -> None:
        bundle = base_bundle()
        replacement = run(
            1002,
            created="2026-01-01T10:20:00Z",
            updated="2026-01-01T10:40:00Z",
            conclusion="success",
        )
        bundle["runs"].insert(0, replacement)
        self.assert_clean_decline(bundle, "superseded by a newer CI run for the same branch head")


if __name__ == "__main__":
    unittest.main()
