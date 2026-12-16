#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: $0 BORIS_BIN EDITOR_BIN UI_DIR" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
boris_bin="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
editor_bin="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
ui_dir="$(cd "$3" && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/boris-editor-diagnostics.XXXXXX")"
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

start_host() {
  local log="$work/$1.log" launch_url
  "$editor_bin" "$work/$1" --boris "$boris_bin" --ui-dir "$ui_dir" --port 0 >"$log" 2>&1 &
  editor_pid=$!
  for _ in $(seq 1 100); do
    grep -q 'BORIS_EDITOR_URL=' "$log" && break
    kill -0 "$editor_pid" 2>/dev/null || exit 1
    sleep 0.05
  done
  launch_url="$(sed -n 's/^BORIS_EDITOR_URL=//p' "$log" | head -1)"
  [[ -n "$launch_url" ]]
  base_url="${launch_url%%/#*}"
  token="${launch_url##*#token=}"
  port="${base_url##*:}"
}

run_command() {
  curl --fail --silent --show-error \
    -H "Host: 127.0.0.1:$port" \
    -H "X-Boris-Editor-Token: $token" \
    -H 'Content-Type: application/json' \
    --data "$2" "$base_url${3:-/api/commands/run}" >"$1"
}

get_api() {
  curl --fail --silent --show-error \
    -H "Host: 127.0.0.1:$port" \
    -H "X-Boris-Editor-Token: $token" \
    "$base_url$2" >"$1"
}

# Untouched starters must agree across all three editor actions (#1278).
for starter in garden cookbook textile blog photo-gallery docs; do
  "$boris_bin" init "$work/$starter" --type "$starter" >"$work/$starter-init.log" 2>&1
  start_host "$starter"
  run_command "$work/preview.json" '{}' /api/preview/rebuild
  run_command "$work/validate.json" '{"mode":"validate"}'
  run_command "$work/build.json" '{"mode":"html_build"}'
  node -e '
    const [dir, starter] = process.argv.slice(1);
    const preview = require(`${dir}/preview.json`);
    if (preview.phase !== "success" || preview.exit_code !== 0) throw Error(`${starter} preview: ${preview.message}`);
    for (const file of ["validate", "build"]) {
      const r = require(`${dir}/${file}.json`);
      if (r.exit_code !== 0 || r.failure_class !== "success" || r.used_stderr_fallback || r.report_version !== "html-build-report-0.2.0")
        throw Error(`${starter} ${file}: ${JSON.stringify(r)}`);
    }
  ' "$work" "$starter"
  if [[ "$starter" == garden ]]; then
    cp "$repo_root/fixtures/content/invalid/duplicate-id/"{a,b}.md "$work/garden/content/"
    run_command "$work/after-build.json" '{"mode":"validate"}'
    node -e '
      const r = require(process.argv[1]);
      if (r.exit_code !== 1 || r.failure_class !== "content" || r.used_stderr_fallback ||
          !r.problems.some(p => p.code === "EDUPLICATEID" && p.origin === "build_report" && p.source_path === "b.md"))
        throw Error("profile validation missed the new duplicate after a clean build: " + JSON.stringify(r));
    ' "$work/after-build.json"
  elif [[ "$starter" == docs ]]; then
    # A Cooklang-only content/ must not override the profile's Markdown input.
    mv "$work/docs/content" "$work/docs/pages"
    mkdir "$work/docs/content"
    cp "$repo_root/docs/contracts/fixtures/cooklang-compatibility/content/carbonara.cook" "$work/docs/content/"
    node -e '
      const path = process.argv[1], p = require(path);
      p.input = "pages";
      p.targets[0].output = "public";
      require("fs").writeFileSync(path, JSON.stringify(p));
    ' "$work/docs/boris.json"
    run_command "$work/custom-validate.json" '{"mode":"validate"}'
    run_command "$work/custom-build.json" '{"mode":"html_build"}'
    node -e 'for (const file of process.argv.slice(1)) if (require(file).exit_code !== 0) throw Error("profile selectors overridden: " + file)' "$work/custom-validate.json" "$work/custom-build.json"
    [[ -s "$work/docs/public/index.html" ]]
  fi
  kill "$editor_pid"
  wait "$editor_pid"
  editor_pid=""
done

# Exercise the conventional content/dist commands without a profile.
"$boris_bin" init "$work/project" >/dev/null
mv "$work/project/boris.json" "$work/profile.json"
cp "$repo_root/fixtures/content/invalid/duplicate-id/"{a,b}.md "$work/project/content/"
start_host project
run_command "$work/ir-invalid.json" '{"mode":"ir_build"}'
node -e '
  const fs = require("fs");
  const result = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const report = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
  if (result.exit_code !== 1 || result.failure_class !== "content" || result.used_stderr_fallback) throw Error("IR exit classification/fallback mismatch");
  const actual = result.problems.map(({severity,code,message,remediation,source_path,line,column,id}) => ({severity,code,message,remediation,sourcePath:source_path,line,column,id}));
  if (JSON.stringify(actual) !== JSON.stringify(report.diagnostics)) throw Error("host diagnostics differ from Boris build-report.json");
  if (result.problems.some(p => p.origin !== "build_report" || p.position_confidence !== "exact" || p.packet.length > 4096 || p.packet.includes(process.argv[3]))) throw Error("structured diagnostic provenance or packet safety mismatch");
' "$work/ir-invalid.json" "$work/project/.boris/build-report.json" "$work/project"

run_command "$work/validate-invalid.json" '{"mode":"validate"}'
node -e '
  const fs = require("fs");
  const r = require(process.argv[1]);
  const report = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
  const p = r.problems.find(p => p.code === "EDUPLICATEID");
  if (r.exit_code !== 1 || r.failure_class !== "content" || r.used_stderr_fallback || r.report_version !== "html-build-report-0.2.0") throw Error("validate HTML report mismatch");
  if (!p || p.source_path !== "b.md" || p.line !== 1 || p.column !== 1 || p.origin !== "build_report" || p.position_confidence !== "exact") throw Error("validate structured position mismatch");
  if (!report.diagnostics.some(d => d.code === "EDUPLICATEID")) throw Error("html-build-report.json missing EDUPLICATEID");
' "$work/validate-invalid.json" "$work/project/.boris/html-build-report.json"

rm "$work/project/content/a.md" "$work/project/content/b.md"
run_command "$work/ir-valid.json" '{"mode":"ir_build"}'
get_api "$work/authoring.json" '/api/authoring'
get_api "$work/graph.json" '/api/graph'
node -e '
  const fs = require("fs");
  const payload = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const completion = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
  const schema = JSON.parse(fs.readFileSync(process.argv[3], "utf8"));
  if (payload.completion_status !== "ready") throw Error("completion did not refresh after build");
  if (JSON.stringify(payload.completion) !== JSON.stringify(completion)) throw Error("completion payload differs from Boris artifact");
  if (JSON.stringify(payload.frontmatter_schema) !== JSON.stringify(schema)) throw Error("frontmatter payload differs from canonical Boris schema");
' "$work/authoring.json" "$work/project/.boris/completion.json" "$repo_root/docs/contracts/schemas/boris-frontmatter-1.schema.json"
node -e '
  const fs = require("fs");
  const payload = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const graph = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
  if (payload.graph_status !== "ready") throw Error("graph did not refresh after build");
  if (JSON.stringify(payload.graph) !== JSON.stringify(graph)) throw Error("graph payload differs from Boris graph.json");
' "$work/graph.json" "$work/project/.boris/graph.json"

run_command "$work/check-valid.json" '{"mode":"check"}'
node -e '
  const r = require(process.argv[1]);
  if (r.exit_code !== 0 || r.failure_class !== "success" || r.used_stderr_fallback || !r.report_version || !Array.isArray(r.findings)) throw Error("check artifact adaptation mismatch");
' "$work/check-valid.json"

run_command "$work/graph-export.json" '{"mode":"graph_export"}'
node -e '
  const r = require(process.argv[1]);
  if (r.mode !== "graph_export" || r.exit_code !== 0 || r.failure_class !== "success") throw Error("graph export failed: " + JSON.stringify({mode:r.mode,exit:r.exit_code,cls:r.failure_class}));
  if (typeof r.graph_document !== "string" || r.graph_document.indexOf("graph TD") < 0) throw Error("expected mermaid document, got " + JSON.stringify(r.graph_document && r.graph_document.slice(0, 80)));
  if (r.used_stderr_fallback) throw Error("graph export should not be a stderr fallback");
' "$work/graph-export.json"

run_command "$work/graph-export-dot.json" '{"mode":"graph_export","graph_format":"dot"}'
node -e '
  const r = require(process.argv[1]);
  if (r.exit_code !== 0 || typeof r.graph_document !== "string" || r.graph_document.indexOf("digraph") < 0) throw Error("expected DOT document");
' "$work/graph-export-dot.json"

run_command "$work/impact-missing.json" '{"mode":"impact","impact_id":"does-not-exist"}'
node -e '
  const r = require(process.argv[1]);
  if (r.exit_code !== 2 || r.failure_class !== "usage") throw Error("exit 2 was not preserved");
' "$work/impact-missing.json"

mv "$work/project/content" "$work/project/content-away"
# With the validation daemon, the missing content root kills the daemon on its
# next poll and the host reaps it (exit 3 / io); with the one-shot fallback the
# very first call reports it. Retry until the failure surfaces so both paths
# are deterministic.
io_seen=""
for _ in $(seq 1 60); do
  if run_command "$work/io-failure.json" '{"mode":"validate"}' &&
    node -e 'const r = require(process.argv[1]); process.exit(r.failure_class === "io" && (r.exit_code === 3 || r.exit_code === null) ? 0 : 1)' "$work/io-failure.json"; then
    io_seen=1
    break
  fi
  sleep 0.5
done
mv "$work/project/content-away" "$work/project/content"
[[ -n "$io_seen" ]] || { echo "missing content root was not reported as an I/O failure" >&2; exit 1; }

run_command "$work/html-valid.json" '{"mode":"html_build"}'
node -e '
  const fs = require("fs");
  const r = require(process.argv[1]);
  const report = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
  if (r.exit_code !== 0 || r.failure_class !== "success") throw Error("HTML build failed");
  if (r.used_stderr_fallback || r.report_version !== "html-build-report-0.2.0") throw Error("HTML report was not adapted");
  if (report.schemaVersion !== "html-build-report-0.2.0") throw Error("html-build-report.json missing");
' "$work/html-valid.json" "$work/project/.boris/html-build-report.json"
[[ -f "$work/project/dist/index.html" ]]

run_command "$work/proof-verify.json" '{"mode":"proof_verify"}'
node -e '
  const r = require(process.argv[1]);
  if (r.mode !== "proof_verify") throw Error("proof verify mode not echoed: " + JSON.stringify(r));
  if (r.used_stderr_fallback) throw Error("proof verify stderr is the contracted report, not a fallback");
  if (typeof r.proof_report !== "string" || r.proof_report.indexOf("proof verify") < 0) throw Error("expected proof verify report, got " + JSON.stringify(r.proof_report));
  if (![0, 1, 3].includes(r.exit_code)) throw Error("unexpected proof verify exit: " + r.exit_code);
' "$work/proof-verify.json"

echo "editor Boris diagnostics integration: ok"
