#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: $0 BORIS_BIN EDITOR_BIN UI_DIR" >&2
  exit 2
fi

boris_bin="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
editor_bin="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
ui_dir="$(cd "$3" && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/boris-editor-preview.XXXXXX")"
editor_pid=""
cleanup() {
  local rc=$?
  if [[ $rc -ne 0 && -d "${work:-}" ]]; then
    local log
    for log in "$work"/*.log; do
      if [[ -s "$log" ]]; then
        echo "=== $(basename "$log") (exit $rc) ===" >&2
        cat "$log" >&2
        echo "=== end $(basename "$log") ===" >&2
      fi
    done
  fi
  if [[ -n "$editor_pid" ]]; then
    kill "$editor_pid" 2>/dev/null || true
    wait "$editor_pid" 2>/dev/null || true
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT

"$boris_bin" init "$work/project" >/dev/null
(cd "$work/project" && "$boris_bin" build --input content --html-dir dist >/dev/null)
"$editor_bin" "$work/project" --boris "$boris_bin" --ui-dir "$ui_dir" --port 0 >"$work/host.log" 2>&1 &
editor_pid=$!
for _ in $(seq 1 100); do
  grep -q 'BORIS_EDITOR_URL=' "$work/host.log" && break
  kill -0 "$editor_pid" 2>/dev/null || { sed -n '1,120p' "$work/host.log" >&2; exit 1; }
  sleep 0.05
done
launch_url="$(sed -n 's/^BORIS_EDITOR_URL=//p' "$work/host.log" | head -1)"
base_url="${launch_url%%/#*}"
token="${launch_url##*#token=}"
port="$(printf '%s' "$base_url" | sed -E 's#.*:([0-9]+)$#\1#')"

api_get() {
  curl --fail --silent --show-error -H "Host: 127.0.0.1:$port" -H "X-Boris-Editor-Token: $token" "$base_url$1"
}
api_post() {
  curl --fail --silent --show-error -H "Host: 127.0.0.1:$port" -H "X-Boris-Editor-Token: $token" -H 'Content-Type: application/json' --data "$2" "$base_url$1"
}

initial="$(api_get /api/preview/state)"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="stale"||r.stale_reason!=="earlier_build"||r.generation!==0||r.exit_code!==null||r.message!=="Showing existing preview output from an earlier build; rebuild to refresh.") throw Error("preview did not identify existing output as stale from an earlier build")' "$initial"
initial_preview_url="$(node -e 'process.stdout.write(JSON.parse(process.argv[1]).preview_url)' "$initial")"
node -e 'if(process.argv[1].includes(process.argv[2])) throw Error("preview URL contains the editor API token")' "$initial_preview_url" "$token"
curl --fail --silent --show-error --dump-header "$work/initial-headers" --cookie-jar "$work/initial-cookies" "$initial_preview_url" >"$work/initial.html"
grep -qi '^referrer-policy: no-referrer' "$work/initial-headers"
cmp "$work/initial.html" "$work/project/dist/index.html"

mkdir -p "$work/project/content/notes"
printf '%s\n' '---' 'title: Kyoto' 'id: travel/京都' '---' '' '# Kyoto' '[[index|Home]]' >"$work/project/content/notes/trip.md"
current="$(api_post /api/preview/rebuild '{}')"
node -e '
  const route=JSON.parse(process.argv[1]).routes?.find(r=>r.source_path==="content/notes/trip.md");
  if (route?.output_path!=="travel/京都.html" || route.entity_id!=="travel/京都") throw Error("explicit id lost in Preview routes");
' "$current"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="success"||r.stale_reason!==null||r.generation!==1||r.exit_code!==0) throw Error("first preview build failed or kept a stale reason")' "$current"
preview_url="$(node -e 'process.stdout.write(JSON.parse(process.argv[1]).preview_url)' "$current")"
preview_origin="$(node -e 'process.stdout.write(new URL(process.argv[1]).origin)' "$preview_url")"
preview_token="$(node -e 'process.stdout.write(new URL(process.argv[1]).searchParams.get("token"))' "$preview_url")"
scoped_token_api="$(curl --silent --output /dev/null --write-out '%{http_code}' -H "X-Boris-Editor-Token: $preview_token" "$base_url/api/preview/state")"
[[ "$scoped_token_api" == "403" ]]
master_token_preview="$(curl --silent --output /dev/null --write-out '%{http_code}' "$preview_origin/?token=$token")"
[[ "$master_token_preview" == "403" ]]

unauthorized="$(curl --silent --dump-header "$work/unauthorized-headers" --output /dev/null --write-out '%{http_code}' "$preview_origin/")"
[[ "$unauthorized" == "403" ]]
grep -qi '^referrer-policy: no-referrer' "$work/unauthorized-headers"
bad_host="$(curl --silent --output /dev/null --write-out '%{http_code}' -H 'Host: attacker.test' "$preview_url")"
[[ "$bad_host" == "403" ]]
bad_origin="$(curl --silent --output /dev/null --write-out '%{http_code}' -H 'Origin: https://attacker.test' "$preview_url")"
[[ "$bad_origin" == "403" ]]
curl --fail --silent --show-error --cookie-jar "$work/cookies" "$preview_url" >"$work/served.html"
cmp "$work/served.html" "$work/project/dist/index.html"
curl --fail --silent --show-error --cookie "$work/cookies" "$preview_origin/travel/%E4%BA%AC%E9%83%BD.html" | grep -q 'Kyoto'

(cd "$work/project" && "$boris_bin" build --input content --html-dir expected >/dev/null)
cmp "$work/project/dist/index.html" "$work/project/expected/index.html"
traversal="$(curl --path-as-is --silent --output /dev/null --write-out '%{http_code}' --cookie "$work/cookies" "$preview_origin/%2e%2e/boris.json")"
[[ "$traversal" == "400" ]]

opened="$(api_post /api/files/open '{"path":"content/index.md"}')"
fingerprint="$(node -e 'process.stdout.write(JSON.parse(process.argv[1]).fingerprint)' "$opened")"
saved="$(api_post /api/files/save "{\"path\":\"content/index.md\",\"content\":\"# Preview changed\\n\",\"fingerprint\":\"$fingerprint\"}")"
node -e 'if (JSON.parse(process.argv[1]).routes !== null) throw Error("stale routes")' "$(api_get /api/preview/state)"
node -e 'const r=JSON.parse(process.argv[1]); if(r.status!=="saved") throw Error("source save failed")' "$saved"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="stale"||r.stale_reason!=="earlier_build"||r.generation!==1||r.exit_code!==null) throw Error("old output reported as current after save")' "$(api_get /api/preview/state)"
current="$(api_post /api/preview/rebuild '{}')"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="success"||r.stale_reason!==null||r.generation!==2) throw Error("save rebuild did not advance")' "$current"
curl --fail --silent --show-error --cookie "$work/cookies" "$preview_origin/" >"$work/last-good.html"
grep -q 'Preview changed' "$work/last-good.html"

NODE_PATH="$(dirname "$3")/node_modules" node "$(dirname "$0")/preview-frame-check.cjs" "$base_url/#token=$token" "Preview changed"

stale_state="$(api_get /api/preview/state)"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="success"||r.stale_reason!==null) throw Error("successful preview state kept a stale reason")' "$stale_state"
stale_generation="$(node -e 'process.stdout.write(String(JSON.parse(process.argv[1]).generation))' "$stale_state")"

opened="$(api_post /api/files/open '{"path":"content/index.md"}')"
fingerprint="$(node -e 'process.stdout.write(JSON.parse(process.argv[1]).fingerprint)' "$opened")"
api_post /api/files/save "{\"path\":\"content/index.md\",\"content\":\"---\\nid: broken\\n\",\"fingerprint\":\"$fingerprint\"}" >/dev/null
failed="$(api_post /api/preview/rebuild '{}')"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="stale"||r.stale_reason!=="failed_rebuild"||r.generation!==Number(process.argv[2])||r.exit_code!==1||!r.used_stderr_fallback||!r.message.includes("error:")) throw Error("failure state was not honest")' "$failed" "$stale_generation"
failed_state="$(api_get /api/preview/state)"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="stale"||r.stale_reason!=="failed_rebuild") throw Error("preview state did not keep the failed-rebuild reason")' "$failed_state"
curl --fail --silent --show-error --cookie "$work/cookies" "$preview_origin/" >"$work/after-failure.html"
cmp "$work/last-good.html" "$work/after-failure.html"

# An old dist/index.html is not evidence that this profile builds the served tree.
profile="$work/project/boris.json"
node -e '
  const fs = require("node:fs"), path = process.argv[1], profile = require(path);
  profile.targets[0].output = "public";
  fs.writeFileSync(path, JSON.stringify(profile));
' "$profile"
printf '# Changed after switching outputs\n' >"$work/project/content/index.md"
redirected="$(api_post /api/preview/rebuild '{}')"
curl --fail --silent --show-error --cookie "$work/cookies" "$preview_origin/" >"$work/redirected.html"
cmp "$work/last-good.html" "$work/redirected.html"
node -e '
  for (const state of process.argv.slice(2)) {
    const r = JSON.parse(state);
    if (r.phase !== "stale" || r.stale_reason !== "failed_rebuild" || r.generation !== Number(process.argv[1]) ||
        r.used_stderr_fallback || !r.message.includes("dist") || !r.message.includes("boris.json"))
      throw Error(`non-dist profile: ${r.phase}, generation ${r.generation}: ${r.message}`);
  }
' "$stale_generation" "$redirected" "$(api_get /api/preview/state)"
[[ ! -e "$work/project/public" ]] || { echo "Preview wrote an unsupported output tree" >&2; exit 1; }

# All HTML targets build, even when dist is second in a schema-3 plan.
node -e '
  const fs = require("node:fs"), path = process.argv[1], profile = require(path);
  profile.targets.push({name: "secondary", output: "dist", theme: "themes/boris", html_profile: "html"});
  fs.writeFileSync(path, JSON.stringify(profile));
' "$profile"
recovered="$(api_post /api/preview/rebuild '{}')"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="success"||r.stale_reason!==null||r.generation!==Number(process.argv[2])+1||r.exit_code!==0) throw Error("multi-target preview did not recover: "+r.message)' "$recovered" "$stale_generation"
curl --fail --silent --show-error --cookie "$work/cookies" "$preview_origin/" >"$work/recovered.html"
cmp "$work/project/dist/index.html" "$work/recovered.html"
api_post /api/commands/run '{"mode":"html_build"}' >/dev/null
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="stale"||r.routes!==null) throw Error("Build HTML retained preview routes")' "$(api_get /api/preview/state)"
grep -q 'Changed after switching outputs' "$work/recovered.html"
grep -q 'Changed after switching outputs' "$work/project/public/index.html"

kill "$editor_pid"
wait "$editor_pid" 2>/dev/null || true
editor_pid=""
stopped="$(curl --silent --output /dev/null --write-out '%{http_code}' --max-time 1 "$preview_origin/" || true)"
[[ "$stopped" == "000" ]]

# A compiler that exits 0 without committing dist/index.html must land the
# preview on a terminal phase — never leave state reads stuck on "running".
stub_boris="$work/boris-no-output"
printf '#!/bin/sh\nexit 0\n' >"$stub_boris"
chmod +x "$stub_boris"
"$boris_bin" init "$work/stub-project" >/dev/null
# Exercise the direct build, not a stubbed plan with empty stdout.
mv "$work/stub-project/boris.json" "$work/stub-profile.json"
"$editor_bin" "$work/stub-project" --boris "$stub_boris" --ui-dir "$ui_dir" --port 0 >"$work/stub-host.log" 2>&1 &
editor_pid=$!
for _ in $(seq 1 100); do
  grep -q 'BORIS_EDITOR_URL=' "$work/stub-host.log" && break
  kill -0 "$editor_pid" 2>/dev/null || { sed -n '1,120p' "$work/stub-host.log" >&2; exit 1; }
  sleep 0.05
done
launch_url="$(sed -n 's/^BORIS_EDITOR_URL=//p' "$work/stub-host.log" | head -1)"
base_url="${launch_url%%/#*}"
token="${launch_url##*#token=}"
port="$(printf '%s' "$base_url" | sed -E 's#.*:([0-9]+)$#\1#')"

empty="$(api_get /api/preview/state)"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="idle") throw Error("unbuilt project did not start idle")' "$empty"
missing="$(api_post /api/preview/rebuild '{}')"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="failed"||r.stale_reason!==null||r.exit_code!==0||r.generation!==0||!r.message.includes("dist/index.html")) throw Error("exit-0 build without dist/index.html was not reported as a failed rebuild")' "$missing"
missing_state="$(api_get /api/preview/state)"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="failed") throw Error("preview state did not stay on the terminal failed phase")' "$missing_state"
again="$(api_post /api/preview/rebuild '{}')"
node -e 'const r=JSON.parse(process.argv[1]); if(r.phase!=="failed"||r.exit_code!==0) throw Error("a rebuild after missing output was not accepted")' "$again"

kill "$editor_pid"
wait "$editor_pid" 2>/dev/null || true
editor_pid=""

echo "editor live preview integration: ok"
