#!/usr/bin/env bash
# Narrow infrastructure retry for GitHub Actions CI runs where one or more
# hosted macOS lanes were cancelled before runner assignment due to hosted
# runner capacity exhaustion (issue #1232).
#
# Inputs via environment:
#   REPOSITORY   owner/repo (required)
#   RUN_ID       GitHub Actions workflow run id (required, integer)
#   RUN_ATTEMPT  Workflow run attempt number to inspect (required, integer)
#   GH_TOKEN     GitHub token with actions:write (if APPLY=true), checks:read,
#                contents:read (optional locally when gh is authenticated)
#   APPLY        "true" to request partial rerun; default "false" (dry-run)
#
# Optional offline test seam (unused in GitHub Actions):
#   CI_RETRY_FIXTURE_DIR       Directory with run.json, jobs.json, optional
#                              branch.json / branch.404 / branch.error, and
#                              annotations-<check_run_id>.json. Optional
#                              run.final.json / branch.final.json /
#                              branch.final.error simulate state at the
#                              pre-POST revalidation moment (falling back to
#                              the initial files), so tests can move the
#                              branch or advance the attempt between
#                              classification and POST.
#   CI_RETRY_FIXTURE_POST_LOG  File path to record POST endpoint in fixture mode
#
# Supersession defenses: before any POST the script revalidates the run
# attempt, run state, same-repo branch head, and the absence of any newer CI
# workflow run for the branch at the same head — the last of these catches
# same-head replacement runs (close/reopen) and active re-runs of older
# same-head runs — re-runs reuse the original run_number, so a numeric
# comparison alone cannot see them — which a branch-SHA comparison cannot
# see either. Because the runs list API has no documented stable ordering,
# a multi-page result can never be a consistent snapshot, so that check
# fetches one head_sha-narrowed page and declines whenever the result would
# require pagination, is internally inconsistent, contains any unevaluable
# entry, omits the original run, or drifts from the expected schema.
# Residual race, honestly documented: the revalidation narrows the window to
# the sub-second gap between the final checks and the rerun request being
# queued, but the check and the rerun cannot be atomic — a push or
# close/reopen landing inside that gap is undetectable. In that worst case a
# stale partial rerun shares the per-ref CI concurrency group with the
# replacement run and may cancel in-progress lanes. That outcome never
# converts non-execution into green: the fresh run's casualty surfaces as
# infrastructure evidence and is itself retriable, and no product failure is
# ever retried away.
#
# Compatible with both macOS /bin/bash (3.2) and Linux bash (5.x).
# Exit codes: 0 = evaluated (retried, dry-run eligible, or declined);
#             2 = usage, missing dependency, or API transport failure.

set -euo pipefail

PROG="ci-retry-never-assigned-macos"
REQUIRED_ANNOTATION="The job was not acquired by Runner of type hosted even after multiple attempts"
AGGREGATE_JOB_NAME="ci"
TARGET_LABEL="macos-latest"
MAX_RETRY_FROM_ATTEMPT=2
API_BASE="${GITHUB_API_URL:-https://api.github.com}"
API_BASE="${API_BASE%/}"

die() {
  printf '%s: %s\n' "$PROG" "$*" >&2
  exit 2
}

lowercase() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

sanitize_inline() {
  printf '%s' "$1" | tr '\r\n' '  '
}

require_inputs() {
  [[ -n "${REPOSITORY:-}" ]] || die "REPOSITORY is required (owner/repo)"
  [[ "$REPOSITORY" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] \
    || die "REPOSITORY must be in owner/repo form, got '${REPOSITORY}'"

  [[ -n "${RUN_ID:-}" ]] || die "RUN_ID is required"
  [[ "$RUN_ID" =~ ^[1-9][0-9]{0,17}$ ]] \
    || die "RUN_ID must be a positive integer of at most 18 digits, got '${RUN_ID}'"

  [[ -n "${RUN_ATTEMPT:-}" ]] || die "RUN_ATTEMPT is required"
  [[ "$RUN_ATTEMPT" =~ ^[1-9][0-9]{0,8}$ ]] \
    || die "RUN_ATTEMPT must be a positive integer of at most 9 digits, got '${RUN_ATTEMPT}'"

  case "${APPLY:-false}" in
    true) APPLY_MODE="true" ;;
    false|"") APPLY_MODE="false" ;;
    *) die "APPLY must be 'true' or 'false' (default false), got '${APPLY}'" ;;
  esac

  command -v jq >/dev/null 2>&1 || die "jq is required but not installed"
  if [[ -z "${CI_RETRY_FIXTURE_DIR:-}" ]]; then
    command -v gh >/dev/null 2>&1 || die "gh is required but not installed"
  else
    [[ -d "$CI_RETRY_FIXTURE_DIR" ]] || die "CI_RETRY_FIXTURE_DIR is not a directory: '${CI_RETRY_FIXTURE_DIR}'"
  fi
}

fetch_run_json() {
  local out_file="$1" err_file="$2"
  if [[ -n "${CI_RETRY_FIXTURE_DIR:-}" ]]; then
    local src="${CI_RETRY_FIXTURE_DIR}/run.json"
    [[ -f "$src" ]] || die "fixture missing ${src}"
    cp "$src" "$out_file"
    jq -s -e 'length == 1 and (.[0] | type == "object")' "$out_file" >/dev/null 2>&1 || die "fixture run.json malformed JSON"
    return 0
  fi
  if ! gh api "repos/${REPOSITORY}/actions/runs/${RUN_ID}" >"$out_file" 2>"$err_file"; then
    die "failed to fetch run metadata for ${REPOSITORY} run ${RUN_ID}: $(sanitize_inline "$(cat "$err_file")")"
  fi
  if ! jq -s -e 'length == 1 and (.[0] | type == "object")' "$out_file" >/dev/null 2>"$err_file"; then
    die "run metadata malformed JSON for ${REPOSITORY} run ${RUN_ID}: $(sanitize_inline "$(cat "$err_file")")"
  fi
}

# Returns 0 when SHA resolved into out_sha_file, 4 on HTTP 404, 1 on other error.
fetch_branch_sha() {
  local branch="$1" out_sha_file="$2" out_err_file="$3"
  local resp_file="${TMPDIR_WORK}/branch.json"
  : >"$out_sha_file"
  : >"$out_err_file"

  if [[ -n "${CI_RETRY_FIXTURE_DIR:-}" ]]; then
    local fx_prefix="branch"
    if [[ "${4:-initial}" == "final" ]] \
      && { [[ -f "${CI_RETRY_FIXTURE_DIR}/branch.final.json" ]] \
        || [[ -f "${CI_RETRY_FIXTURE_DIR}/branch.final.error" ]] \
        || [[ -f "${CI_RETRY_FIXTURE_DIR}/branch.final.404" ]]; }; then
      fx_prefix="branch.final"
    fi
    if [[ -f "${CI_RETRY_FIXTURE_DIR}/${fx_prefix}.json" ]]; then
      if ! jq -s -e 'length == 1 and (.[0] | type == "object")' "${CI_RETRY_FIXTURE_DIR}/${fx_prefix}.json" >/dev/null 2>"$out_err_file"; then
        printf 'fixture %s malformed JSON\n' "${fx_prefix}.json" >>"$out_err_file"
        return 1
      fi
      jq -r '.commit.sha // ""' "${CI_RETRY_FIXTURE_DIR}/${fx_prefix}.json" >"$out_sha_file"
      [[ -s "$out_sha_file" ]] && return 0
      printf 'fixture %s missing .commit.sha\n' "${fx_prefix}.json" >"$out_err_file"
      return 1
    elif [[ -f "${CI_RETRY_FIXTURE_DIR}/${fx_prefix}.error" ]]; then
      cp "${CI_RETRY_FIXTURE_DIR}/${fx_prefix}.error" "$out_err_file"
      return 1
    else
      printf 'Branch not found (HTTP 404)\n' >"$out_err_file"
      return 4
    fi
  fi

  local encoded rc
  encoded="$(jq -rn --arg b "$branch" '$b | @uri')"
  gh api "repos/${REPOSITORY}/branches/${encoded}" >"$resp_file" 2>"$out_err_file" && rc=0 || rc=$?
  if [[ $rc -eq 0 ]]; then
    if ! jq -s -e 'length == 1 and (.[0] | type == "object")' "$resp_file" >/dev/null 2>>"$out_err_file"; then
      printf 'branch response malformed JSON\n' >>"$out_err_file"
      return 1
    fi
    jq -r '.commit.sha // ""' "$resp_file" >"$out_sha_file"
    [[ -s "$out_sha_file" ]] && return 0
    printf 'branch response missing .commit.sha\n' >"$out_err_file"
    return 1
  fi
  if grep -q 'HTTP 404' "$out_err_file"; then
    return 4
  fi
  return 1
}

fetch_attempt_jobs_json() {
  local out_file="$1" err_file="$2"
  local raw_file="${TMPDIR_WORK}/jobs-raw.json"
  if [[ -n "${CI_RETRY_FIXTURE_DIR:-}" ]]; then
    local src="${CI_RETRY_FIXTURE_DIR}/jobs.json"
    [[ -f "$src" ]] || die "fixture missing ${src}"
    cp "$src" "$raw_file"
  else
    if ! gh api --paginate "repos/${REPOSITORY}/actions/runs/${RUN_ID}/attempts/${RUN_ATTEMPT}/jobs?per_page=100" \
      >"$raw_file" 2>"$err_file"; then
      die "failed to fetch jobs for ${REPOSITORY} run ${RUN_ID} attempt ${RUN_ATTEMPT}: $(sanitize_inline "$(cat "$err_file")")"
    fi
  fi
  if ! jq -s -e '
    # Integer contract: validation requires jq post-parse rendering to be
    # canonical decimal digits within +/-2^52, because jq numeric equality is
    # itself lossy (x == floor holds for fractional x even in decnum),
    # so no arithmetic integrality test can work. Documented limitations,
    # all confined to spellings real serializers never emit: parse-time
    # collapse on double-precision builds, exponent-spelling quirks in jq rendering
    # rendering heuristics, and underflow. Within every flavor each decision
    # remains numerically coherent, uniqueness checks operate post-collapse,
    # and no malformed spelling can manufacture evidence — acceptance is only
    # ever as the exact mathematical integer the value parses to.
    def isint: (type == "number") and ((tostring) | test("^[0-9]+$")) and (. < 4503599627370496);
    def jobok: type == "object"
      and (has("id")) and (.id | isint)
      and (has("name")) and ((.name | type) == "string")
      and (has("status")) and ((.status | type) == "string")
      and (has("conclusion")) and ((.conclusion == null) or ((.conclusion | type) == "string"))
      and (has("steps")) and ((.steps | type) == "array")
      and (has("labels")) and ((.labels | type) == "array")
      and (has("runner_id")) and ((.runner_id == null) or (.runner_id | isint))
      and (has("runner_name")) and ((.runner_name == null) or ((.runner_name | type) == "string"))
      and (has("check_run_url")) and ((.check_run_url | type) == "string");
    if (length == 0) or ([.[] | select(type != "object" or ((.total_count | isint) | not) or ((.jobs | type) != "array"))] | length) > 0 then null
    elif (([.[].total_count] | unique | length) != 1) then null
    elif ([.[].jobs[] | select(jobok | not)] | length) > 0 then null
    elif (([.[].jobs[].id] | unique | length) != ([.[].jobs[]] | length)) then null
    elif (([.[].jobs[].check_run_url] | unique | length) != ([.[].jobs[]] | length)) then null
    elif (([.[].jobs[]] | length) != .[0].total_count) then null
    else {total_count: (.[0].total_count | floor), jobs: ([.[].jobs[]])} end' \
    "$raw_file" >"$out_file" 2>"$err_file"; then
    die "jobs JSON malformed or schema-unexpected: $(sanitize_inline "$(cat "$err_file")")"
  fi
}

# Validate check_run_url stays within expected API_BASE and REPOSITORY, then
# fetch paginated check-run annotations into out_file.
# Returns 0 on success, 3 on invalid/unexpected check_run_url.
fetch_check_run_annotations_json() {
  local check_run_url="$1" out_file="$2" err_file="$3" expected_job_id="${4:-}"
  local prefix="${API_BASE}/repos/"
  case "$check_run_url" in
    "${prefix}"*) ;;
    *) return 3 ;;
  esac

  local rest="${check_run_url#"$prefix"}"
  if [[ ! "$rest" =~ ^([^/]+/[^/]+)/check-runs/([0-9]+)$ ]]; then
    return 3
  fi

  local url_repo="${BASH_REMATCH[1]}"
  local check_run_id="${BASH_REMATCH[2]}"
  if [[ "$(lowercase "$url_repo")" != "$(lowercase "$REPOSITORY")" ]]; then
    return 3
  fi
  # Canonical binding: in every observed production shape the check-run id in
  # the url equals the job id. Requiring equality rejects case/leading-zero
  # url aliases and unrelated donor check-runs whose annotations cannot be
  # evidence for this candidate. Divergence is treated as invalid evidence.
  if [[ -z "$expected_job_id" || "$check_run_id" != "$expected_job_id" ]]; then
    return 3
  fi

  local raw_file="${TMPDIR_WORK}/annotations-${check_run_id}-raw.json"
  if [[ -n "${CI_RETRY_FIXTURE_DIR:-}" ]]; then
    local src="${CI_RETRY_FIXTURE_DIR}/annotations-${check_run_id}.json"
    [[ -f "$src" ]] || die "fixture missing ${src}"
    cp "$src" "$raw_file"
  else
    if ! gh api --paginate "repos/${REPOSITORY}/check-runs/${check_run_id}/annotations?per_page=100" \
      >"$raw_file" 2>"$err_file"; then
      die "failed to fetch annotations for check-run ${check_run_id}: $(sanitize_inline "$(cat "$err_file")")"
    fi
  fi

  if ! jq -s -e '
    if (length == 0) or ([.[] | select(type != "array")] | length) > 0 then null
    elif ([.[][] | select(type != "object")] | length) > 0 then null
    else [.[].[]] end' \
    "$raw_file" >"$out_file" 2>"$err_file"; then
    die "annotations JSON malformed or schema-unexpected for check-run ${check_run_id}: $(sanitize_inline "$(cat "$err_file")")"
  fi
  return 0
}

request_partial_rerun() {
  local endpoint="repos/${REPOSITORY}/actions/runs/${RUN_ID}/rerun-failed-jobs"
  local err_file="${TMPDIR_WORK}/rerun.err"
  if [[ -n "${CI_RETRY_FIXTURE_DIR:-}" ]]; then
    if [[ -n "${CI_RETRY_FIXTURE_POST_LOG:-}" ]]; then
      printf 'POST %s\n' "$endpoint" >>"$CI_RETRY_FIXTURE_POST_LOG"
    fi
    return 0
  fi
  if ! gh api -X POST "$endpoint" >/dev/null 2>"$err_file"; then
    die "failed to request partial rerun via POST ${endpoint}: $(sanitize_inline "$(cat "$err_file")")"
  fi
}

# Revalidates run attempt/state and same-repo branch head immediately before
# the rerun POST, so a stale automatic retry cannot revive work superseded
# during classification. Prints the failure reason on stdout and returns 1
# when revalidation fails; returns 0 only when nothing moved.
revalidate_before_post() {
  local expected_branch="$1" expected_sha="$2" orig_run_number="$3" orig_workflow_id="$4"
  local final_run="${TMPDIR_WORK}/run-final.json"
  local final_err="${TMPDIR_WORK}/run-final.err"

  if [[ -n "${CI_RETRY_FIXTURE_DIR:-}" ]]; then
    if [[ -f "${CI_RETRY_FIXTURE_DIR}/run.final.json" ]]; then
      cp "${CI_RETRY_FIXTURE_DIR}/run.final.json" "$final_run"
    else
      cp "${CI_RETRY_FIXTURE_DIR}/run.json" "$final_run"
    fi
  else
    if ! gh api "repos/${REPOSITORY}/actions/runs/${RUN_ID}" >"$final_run" 2>"$final_err"; then
      printf 'could not re-fetch run metadata before POST (%s); declining conservatively' "$(sanitize_inline "$(cat "$final_err")")"
      return 1
    fi
  fi

  if ! jq -s -e 'length == 1 and (.[0] | type == "object")' "$final_run" >/dev/null 2>"$final_err"; then
    printf 'run metadata malformed before POST (%s); declining conservatively' "$(sanitize_inline "$(cat "$final_err")")"
    return 1
  fi
  local final_attempt final_status final_conclusion
  final_attempt="$(jq -r '(.run_attempt // "") | if type != "number" then "INVALID_TYPE" elif ((tostring) | test("^[0-9]+$")) then floor else "INVALID_NONINTEGRAL" end' "$final_run")"
  final_status="$(jq -r '.status // ""' "$final_run")"
  final_conclusion="$(jq -r '.conclusion // ""' "$final_run")"

  if [[ "$final_attempt" != "$RUN_ATTEMPT" ]]; then
    printf 'run attempt advanced from %s to %s before POST (another rerun already started); declining' "$RUN_ATTEMPT" "${final_attempt:-<empty>}"
    return 1
  fi
  if [[ "$final_status" != "completed" || "$final_conclusion" != "failure" ]]; then
    printf 'run state changed before POST (status=%s conclusion=%s); declining conservatively' "${final_status:-<empty>}" "${final_conclusion:-<empty>}"
    return 1
  fi

  local final_sha_file="${TMPDIR_WORK}/branch-final.sha"
  local final_berr="${TMPDIR_WORK}/branch-final.err"
  local branch_rc branch_sha
  fetch_branch_sha "$expected_branch" "$final_sha_file" "$final_berr" final && branch_rc=0 || branch_rc=$?
  if [[ $branch_rc -eq 0 ]]; then
    branch_sha="$(cat "$final_sha_file")"
    if [[ "$branch_sha" != "$expected_sha" ]]; then
      printf 'branch moved from %s to %s between classification and POST (superseded); declining' "$expected_sha" "$branch_sha"
      return 1
    fi
  elif [[ $branch_rc -eq 4 ]]; then
    printf 'branch no longer exists at revalidation time (merged or deleted); declining'
    return 1
  else
    printf 'could not re-resolve branch before POST (%s); declining conservatively' "$(sanitize_inline "$(cat "$final_berr")")"
    return 1
  fi

  # Same-head replacement guard: a close/reopen (or any newer CI run for the
  # branch at the same head) starts a replacement run at an unchanged head
  # SHA, which the branch comparison above cannot see. The list endpoint has
  # no documented stable ordering (cli/cli#6678), so a multi-page result set
  # can never be a consistent snapshot — a replacement created mid-pagination
  # can shift offsets and hide. Because the query is narrowed by branch AND
  # head_sha, a sound result is tiny; fetch a single page of 100 and decline
  # whenever the narrowed result would require pagination, is internally
  # inconsistent (count mismatch, duplicate ids/run numbers), contains any
  # entry the safety predicate cannot evaluate (missing/typed-wrong integer
  # run_number or id), or does not contain the original run exactly once.
  local runs_raw="${TMPDIR_WORK}/runs-final-raw.json"
  local runs_err="${TMPDIR_WORK}/runs-final.err"
  if [[ -n "${CI_RETRY_FIXTURE_DIR:-}" ]]; then
    if [[ -f "${CI_RETRY_FIXTURE_DIR}/runs-list.final.json" ]]; then
      cp "${CI_RETRY_FIXTURE_DIR}/runs-list.final.json" "$runs_raw"
    elif [[ -f "${CI_RETRY_FIXTURE_DIR}/runs-list.json" ]]; then
      cp "${CI_RETRY_FIXTURE_DIR}/runs-list.json" "$runs_raw"
    else
      jq -n --argjson rn "$orig_run_number" --argjson wid "$orig_workflow_id" --argjson rid "$RUN_ID" \
        '{total_count: 1, workflow_runs: [{id: $rid, run_number: $rn, workflow_id: $wid, status: "completed"}]}' >"$runs_raw"
    fi
  else
    local enc_branch
    enc_branch="$(jq -rn --arg b "$expected_branch" '$b | @uri')"
    if ! gh api "repos/${REPOSITORY}/actions/workflows/${orig_workflow_id}/runs?branch=${enc_branch}&head_sha=${expected_sha}&per_page=100" \
      >"$runs_raw" 2>"$runs_err"; then
      printf 'could not list workflow runs before POST (%s); declining conservatively' "$(sanitize_inline "$(cat "$runs_err")")"
      return 1
    fi
  fi

  # Strict single-response validation: jq failure (including trailing
  # garbage after an otherwise valid object), wrong envelope shape, any
  # unevaluable entry, duplicate or missing original run, or a count that
  # does not exactly match a complete unpaginated result all decline.
  local newer_count newer_desc
  if ! newer_count="$(jq -e -r --argjson rn "$orig_run_number" --argjson rid "$RUN_ID" '
    def isint: (type == "number") and ((tostring) | test("^[0-9]+$")) and (. < 4503599627370496);
    if (type != "object") or ((.total_count | isint) | not) or ((.workflow_runs | type) != "array") then null
    elif (.workflow_runs | length) != .total_count then null
    elif ([.workflow_runs[] | select(type != "object" or ((.id | isint) | not) or ((.run_number | isint) | not) or ((.status | type) != "string"))] | length) > 0 then null
    elif (([.workflow_runs[].id] | unique | length) != (.workflow_runs | length))
      or (([.workflow_runs[].run_number] | unique | length) != (.workflow_runs | length)) then null
    elif ([.workflow_runs[] | select(.id == $rid)] | length) != 1 then null
    else [.workflow_runs[] | select((.run_number > $rn) or (.status != "completed"))] | length end' \
    "$runs_raw" 2>"$runs_err")" || [[ ! "$newer_count" =~ ^[0-9]+$ ]]; then
    printf 'workflow run list malformed, schema-unexpected, or inconsistent before POST (%s); declining conservatively' "$(sanitize_inline "$(cat "$runs_err")")"
    return 1
  fi
  if [[ "$newer_count" -gt 0 ]]; then
    newer_desc="$(jq -r --argjson rn "$orig_run_number" --argjson rid "$RUN_ID" \
      '[.workflow_runs[] | select((.run_number > $rn) or (.status != "completed")) | "run \(.id) (number \(.run_number), status \(.status // "unknown"))"] | join("; ")' \
      "$runs_raw")"
    printf 'replacement CI work exists for this branch at the same head (%s); a newer or active run is already in progress or done, declining' "$(sanitize_inline "$newer_desc")"
    return 1
  fi
  return 0
}

emit_summary() {
  local summary_file="$1"
  cat "$summary_file"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    cat "$summary_file" >>"$GITHUB_STEP_SUMMARY"
  fi
}

main() {
  require_inputs

  TMPDIR_WORK="$(mktemp -d)"
  trap 'rm -rf "$TMPDIR_WORK"' EXIT

  local run_file="${TMPDIR_WORK}/run.json"
  local jobs_file="${TMPDIR_WORK}/jobs.json"
  local err_file="${TMPDIR_WORK}/api.err"
  local sha_file="${TMPDIR_WORK}/branch.sha"
  local summary_file="${TMPDIR_WORK}/summary.md"

  local -a guard_blocks=()
  local -a verified_candidates=()
  local -a unverified_candidates=()
  local -a disqualifying_leaves=()

  # Step 1: Fetch run metadata.
  fetch_run_json "$run_file" "$err_file"

  local run_name run_status run_conclusion current_attempt run_event head_branch head_sha head_repo base_repo run_number workflow_id
  run_name="$(jq -r '.name // ""' "$run_file")"
  run_status="$(jq -r '.status // ""' "$run_file")"
  run_conclusion="$(jq -r '.conclusion // ""' "$run_file")"
  current_attempt="$(jq -r '(.run_attempt // "") | if type != "number" then "INVALID_TYPE" elif ((tostring) | test("^[0-9]+$")) then floor else "INVALID_NONINTEGRAL" end' "$run_file")"
  run_event="$(jq -r '.event // ""' "$run_file")"
  run_number="$(jq -r '(.run_number // "") | if type != "number" then "INVALID_TYPE" elif ((tostring) | test("^[0-9]+$")) then floor else "INVALID_NONINTEGRAL" end' "$run_file")"
  workflow_id="$(jq -r '(.workflow_id // "") | if type != "number" then "INVALID_TYPE" elif ((tostring) | test("^[0-9]+$")) then floor else "INVALID_NONINTEGRAL" end' "$run_file")"
  head_branch="$(jq -r '.head_branch // ""' "$run_file")"
  head_sha="$(jq -r '.head_sha // ""' "$run_file")"
  head_repo="$(jq -r '.head_repository.full_name // ""' "$run_file")"
  base_repo="$(jq -r '.repository.full_name // ""' "$run_file")"

  [[ "$current_attempt" =~ ^[0-9]+$ ]] || die "run metadata missing numeric .run_attempt (got '${current_attempt}')"
  [[ "$run_number" =~ ^[0-9]+$ ]] || die "run metadata missing numeric .run_number (got '${run_number}')"
  [[ "$workflow_id" =~ ^[0-9]+$ ]] || die "run metadata missing numeric .workflow_id (got '${workflow_id}')"

  # Step 2: Confirm supplied attempt is the current attempt and run state qualifies.
  if [[ "$current_attempt" != "$RUN_ATTEMPT" ]]; then
    guard_blocks+=("stale attempt: supplied RUN_ATTEMPT=${RUN_ATTEMPT} does not match current run_attempt=${current_attempt}")
  fi
  if [[ "$RUN_ATTEMPT" -gt "$MAX_RETRY_FROM_ATTEMPT" ]]; then
    guard_blocks+=("attempt cap: RUN_ATTEMPT=${RUN_ATTEMPT} reached automatic retry limit (must be < $((MAX_RETRY_FROM_ATTEMPT + 1)))")
  fi
  if [[ "$run_status" != "completed" ]]; then
    guard_blocks+=("run status: expected 'completed', got '${run_status:-<empty>}'")
  fi
  if [[ "$run_conclusion" != "failure" ]]; then
    guard_blocks+=("run conclusion: expected 'failure', got '${run_conclusion:-<empty>}'")
  fi

  # Step 3: Freshness guard (same-repo branch head must still match head_sha).
  local freshness_note=""
  if [[ -z "$head_branch" || -z "$head_sha" ]]; then
    freshness_note="unresolvable (missing head_branch or head_sha)"
    guard_blocks+=("freshness: run metadata missing head_branch or head_sha; declining conservatively")
  elif [[ -z "$head_repo" ]] || [[ "$(lowercase "$head_repo")" != "$(lowercase "$REPOSITORY")" ]] \
    || ([[ -n "$base_repo" ]] && [[ "$(lowercase "$head_repo")" != "$(lowercase "$base_repo")" ]]); then
    freshness_note="non-same-repo head ('$(sanitize_inline "${head_repo:-<none>}")')"
    guard_blocks+=("freshness: head repository '$(sanitize_inline "${head_repo:-<none>}")' does not match '${REPOSITORY}' (fork or unresolvable); declining conservatively")
  else
    local branch_rc branch_sha
    fetch_branch_sha "$head_branch" "$sha_file" "$err_file" && branch_rc=0 || branch_rc=$?
    if [[ $branch_rc -eq 0 ]]; then
      branch_sha="$(cat "$sha_file")"
      if [[ "$branch_sha" == "$head_sha" ]]; then
        freshness_note="fresh (branch '$(sanitize_inline "$head_branch")' is still at ${head_sha})"
      else
        freshness_note="superseded (branch '$(sanitize_inline "$head_branch")' moved from ${head_sha} to ${branch_sha})"
        guard_blocks+=("freshness: branch '$(sanitize_inline "$head_branch")' moved from ${head_sha} to ${branch_sha} (superseded)")
      fi
    elif [[ $branch_rc -eq 4 ]]; then
      freshness_note="missing (branch '$(sanitize_inline "$head_branch")' no longer exists)"
      guard_blocks+=("freshness: branch '$(sanitize_inline "$head_branch")' no longer exists (merged or deleted)")
    else
      local b_err
      b_err="$(sanitize_inline "$(cat "$err_file")")"
      freshness_note="unresolvable (branch '$(sanitize_inline "$head_branch")' lookup failed)"
      guard_blocks+=("freshness: could not resolve branch '$(sanitize_inline "$head_branch")' (${b_err:-unknown error}); declining conservatively")
    fi
  fi

  # Step 4: Fetch jobs for the exact attempt.
  fetch_attempt_jobs_json "$jobs_file" "$err_file"

  local total_jobs fetched_jobs acceptable_count aggregate_summary
  total_jobs="$(jq -r '.total_count // 0' "$jobs_file")"
  fetched_jobs="$(jq -r '.jobs | length' "$jobs_file")"
  acceptable_count="$(jq -r --arg agg "$AGGREGATE_JOB_NAME" \
    '.jobs | map(select(.name != $agg and .status == "completed" and (.conclusion == "success" or .conclusion == "skipped"))) | length' \
    "$jobs_file")"
  aggregate_summary="$(jq -r --arg agg "$AGGREGATE_JOB_NAME" \
    '.jobs | map(select(.name == $agg) | "job \(.id) (\(.name)): status=\(.status // "unknown"), conclusion=\(.conclusion // "null")") | join("; ")' \
    "$jobs_file")"

  # Display names are not unique (cli/cli#7641): a second ci-named job
  # would be silently excluded from classification as "the aggregate",
  # laundering a product failure. Require exactly one.
  local aggregate_verdict
  aggregate_verdict="$(jq -r --arg agg "$AGGREGATE_JOB_NAME" '
    [.jobs[] | select(.name == $agg)] as $a
    | if ($a | length) != 1 then "count " + ($a | length | tostring)
      elif ([$a[0].steps[]? | (.name // "") | select(. != "Set up job" and . != "Complete job" and (startswith("Post ") | not))] | any(. != "Require matrix success")) then "shape"
      else "ok" end' "$jobs_file" 2>/dev/null)"
  case "$aggregate_verdict" in
    ok) ;;
    shape)
      disqualifying_leaves+=("the job named ${AGGREGATE_JOB_NAME} does not have the expected aggregate shape (user steps other than 'Require matrix success'); display-name identity cannot prove aggregate identity, declining conservatively") ;;
    *)
      disqualifying_leaves+=("expected exactly one aggregate job named ${AGGREGATE_JOB_NAME} (${aggregate_verdict:-unparseable}); display names are not unique, declining conservatively") ;;
  esac
  if [[ "$fetched_jobs" -eq 0 ]]; then
    disqualifying_leaves+=("no jobs returned for run ${RUN_ID} attempt ${RUN_ATTEMPT}")
  elif [[ "$total_jobs" -gt "$fetched_jobs" ]]; then
    disqualifying_leaves+=("truncated jobs response (${fetched_jobs} fetched of ${total_jobs} total); declining conservatively")
  fi

  # Step 5: Classify every job except the aggregate named `ci`.
  local line
  local dq_file="${TMPDIR_WORK}/disqualifying.raw"
  if ! jq -r --arg agg "$AGGREGATE_JOB_NAME" --arg label "$TARGET_LABEL" '
    .jobs[]
    | select(.name != $agg)
    | select(
        (
          (.status == "completed" and (.conclusion == "success" or .conclusion == "skipped"))
          or (
            .status == "completed"
            and .conclusion == "cancelled"
            and ((.steps // []) | length) == 0
            and (.runner_id == null or .runner_id == 0 or .runner_id == "")
            and ((.runner_name // "") == "")
            and ((.labels // []) | any(. == $label))
          )
        ) | not
      )
    | "job \(.id) (\(.name)): status=\(.status // "unknown"), conclusion=\(.conclusion // "null"), steps=\((.steps // []) | length), runner_id=\(.runner_id // "null"), runner_name=\((.runner_name // "") | @json), labels=\((.labels // []) | join(","))"
  ' "$jobs_file" >"$dq_file" 2>>"$err_file"; then
    disqualifying_leaves+=("jobs response could not be classified (jq error); declining conservatively")
    : >"$dq_file"
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    disqualifying_leaves+=("$(sanitize_inline "$line")")
  done < "$dq_file"

  # Step 6: Verify each shape-matched candidate via its check_run_url annotations.
  # The candidate classifier is materialized and its jq exit status checked;
  # an unparseable jobs response must fail closed, never decide from partial output.
  local cand_file="${TMPDIR_WORK}/candidates.raw"
  if ! jq -c --arg agg "$AGGREGATE_JOB_NAME" --arg label "$TARGET_LABEL" '
    .jobs[]
    | select(
        .name != $agg
        and .status == "completed"
        and .conclusion == "cancelled"
        and ((.steps // []) | length) == 0
        and (.runner_id == null or .runner_id == 0 or .runner_id == "")
        and ((.runner_name // "") == "")
        and ((.labels // []) | any(. == $label))
      )
    | {id: (.id | floor), name, check_run_url}
  ' "$jobs_file" >"$cand_file" 2>>"$err_file"; then
    disqualifying_leaves+=("jobs response candidates could not be classified (jq error); declining conservatively")
    : >"$cand_file"
  fi
  local cand_json job_id job_name check_run_url ann_file ann_rc matched_msg observed_msgs
  while IFS= read -r cand_json; do
    [[ -n "$cand_json" ]] || continue
    job_id="$(printf '%s\n' "$cand_json" | jq -r '.id')"
    job_name="$(sanitize_inline "$(printf '%s\n' "$cand_json" | jq -r '.name // ""')")"
    check_run_url="$(printf '%s\n' "$cand_json" | jq -r '.check_run_url // ""')"
    ann_file="${TMPDIR_WORK}/annotations-${job_id}.json"

    fetch_check_run_annotations_json "$check_run_url" "$ann_file" "$err_file" "$job_id" && ann_rc=0 || ann_rc=$?
    if [[ $ann_rc -eq 3 ]]; then
      unverified_candidates+=("job ${job_id} (${job_name}): invalid or unexpected check_run_url '$(sanitize_inline "$check_run_url")'")
      continue
    fi

    matched_msg="$(jq -r --arg needle "$REQUIRED_ANNOTATION" \
      '[.[] | (.message // "") | select(. == $needle)] | first // ""' \
      "$ann_file")"
    if [[ -n "$matched_msg" ]]; then
      verified_candidates+=("job ${job_id} (${job_name}): verified annotation \"$(sanitize_inline "$matched_msg")\"")
    else
      observed_msgs="$(jq -r '[.[] | (.message // "") | select(length > 0)] | if length == 0 then "<none>" else join("; ") end' "$ann_file")"
      unverified_candidates+=("job ${job_id} (${job_name}): missing required annotation \"${REQUIRED_ANNOTATION}\" (observed: $(sanitize_inline "$observed_msgs"))")
    fi
  done < "$cand_file"

  # Step 7: Decide and optionally apply partial rerun (NEVER full-run rerun).
  local rerun_endpoint="repos/${REPOSITORY}/actions/runs/${RUN_ID}/rerun-failed-jobs"
  local leaf_eligible="false"
  if [[ ${#verified_candidates[@]} -gt 0 ]] \
    && [[ ${#unverified_candidates[@]} -eq 0 ]] \
    && [[ ${#disqualifying_leaves[@]} -eq 0 ]]; then
    leaf_eligible="true"
  fi

  local decision=""
  if [[ "$leaf_eligible" == "true" ]] && [[ ${#guard_blocks[@]} -eq 0 ]]; then
    if [[ "$APPLY_MODE" == "true" ]]; then
      local revalidate_reason
      if revalidate_reason="$(revalidate_before_post "$head_branch" "$head_sha" "$run_number" "$workflow_id")"; then
        request_partial_rerun
        decision="APPLIED: requested partial rerun via POST ${rerun_endpoint} after pre-POST revalidation"
      else
        decision="DECLINED: pre-POST revalidation failed: ${revalidate_reason} (no rerun requested)"
      fi
    else
      decision="DRY-RUN ELIGIBLE: would request partial rerun via POST ${rerun_endpoint}"
    fi
  elif [[ "$leaf_eligible" == "true" ]]; then
    decision="DECLINED: verified acquisition-failure candidate(s) found with no disqualifying leaf, but run-level guard(s) prevented retry (would otherwise use POST ${rerun_endpoint})"
  else
    decision="DECLINED: run disqualified from narrow hosted-macOS acquisition retry (no rerun requested)"
  fi

  # Step 8: Write concise summary (stdout and GITHUB_STEP_SUMMARY when set).
  {
    printf '## CI infrastructure retry (never-assigned hosted macOS)\n\n'
    printf -- '- Repository: `%s`\n' "$REPOSITORY"
    printf -- '- Run: `%s` (workflow: `%s`, event: `%s`, status: `%s`, conclusion: `%s`)\n' \
      "$RUN_ID" "$(sanitize_inline "${run_name:-<unknown>}")" "$(sanitize_inline "${run_event:-<unknown>}")" \
      "$(sanitize_inline "${run_status:-<unknown>}")" "$(sanitize_inline "${run_conclusion:-<unknown>}")"
    printf -- '- Attempt: requested `%s`, current `%s`\n' "$RUN_ATTEMPT" "$current_attempt"
    printf -- '- Head: branch `%s`, sha `%s`, repo `%s`\n' \
      "$(sanitize_inline "${head_branch:-<none>}")" "$(sanitize_inline "${head_sha:-<none>}")" "$(sanitize_inline "${head_repo:-<none>}")"
    printf -- '- Freshness: %s\n' "$freshness_note"
    printf -- '- Mode: `%s`\n' "$( [[ "$APPLY_MODE" == "true" ]] && printf 'apply' || printf 'dry-run' )"
    printf -- '- Leaf jobs inspected: `%s` total (`%s` acceptable success/skipped; aggregate: %s)\n' \
      "$fetched_jobs" "$acceptable_count" "${aggregate_summary:-none}"
    printf '\n### Verified acquisition-failure candidates (%s)\n' "${#verified_candidates[@]}"
    if [[ ${#verified_candidates[@]} -gt 0 ]]; then
      local item
      for item in "${verified_candidates[@]}"; do
        printf -- '- %s\n' "$item"
      done
    else
      printf -- '- None\n'
    fi
    if [[ ${#unverified_candidates[@]} -gt 0 ]]; then
      printf '\n### Unverified zero-step macOS candidates (%s)\n' "${#unverified_candidates[@]}"
      local uitem
      for uitem in "${unverified_candidates[@]}"; do
        printf -- '- %s\n' "$uitem"
      done
    fi
    printf '\n### Disqualifying leaf jobs (%s)\n' "${#disqualifying_leaves[@]}"
    if [[ ${#disqualifying_leaves[@]} -gt 0 ]]; then
      local ditem
      for ditem in "${disqualifying_leaves[@]}"; do
        printf -- '- %s\n' "$ditem"
      done
    else
      printf -- '- None\n'
    fi
    printf '\n### Run-level guard blocks (%s)\n' "${#guard_blocks[@]}"
    if [[ ${#guard_blocks[@]} -gt 0 ]]; then
      local gitem
      for gitem in "${guard_blocks[@]}"; do
        printf -- '- %s\n' "$gitem"
      done
    else
      printf -- '- None\n'
    fi
    printf '\n### Decision\n- %s\n' "$decision"
  } >"$summary_file"

  emit_summary "$summary_file"
}

main "$@"
