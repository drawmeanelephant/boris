#!/usr/bin/env python3
"""Interleaved A/B benchmark runner for Boris HTML publication.

Generates the deterministic corpus v2 topology (matching tools/benchmark/main.zig)
in flat and optional nested-directory layouts, runs strictly alternating A/B
iterations (warmups + measured runs) on a single host, validates exit codes,
--timings scenario invariants, and byte-identical outputs across both binaries,
and optionally records untimed Linux `strace -c` syscall profiles to expose
limiter shifts directly from kernel counters.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import resource
import shutil
import statistics
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

PARENT_LAYOUT_HTML = (
    '<!doctype html><html lang="en"><head><meta charset="utf-8">'
    "<title>{{title}}</title></head><body><main>{{content}}</main>"
    "<footer>{{parent}}</footer></body></html>\n"
)
FULL_NAV_LAYOUT_HTML = (
    '<!doctype html><html lang="en"><head><meta charset="utf-8">'
    "<title>{{title}}</title></head><body><nav>{{nav}}</nav>"
    "<main>{{content}}</main><footer>{{parent}}</footer></body></html>\n"
)

SCENARIOS = (
    "cold",
    "incremental-leaf",
    "incremental-cascade",
    "incremental-include",
)

PHASE_KEYS = (
    "scan",
    "parse",
    "graph_validate",
    "dependency_resolve",
    "fingerprint",
    "dependency_expand",
    "render",
    "heading_harvest",
    "search",
    "link_audit",
    "inventory",
    "stage_commit",
    "evidence_state",
    "checks",
    "claims",
    "touches",
    "proof_pack",
)

COUNTER_KEYS = (
    "page_reads",
    "include_reads",
    "dirty_pages",
    "cached_page_skips",
    "output_reads",
    "output_hashes",
    "committed_files",
    "staged_page_writes",
    "unchanged_page_reuses",
    "stage_renames",
)


def run_capture(argv: list[str]) -> str:
    try:
        res = subprocess.run(argv, check=True, capture_output=True, text=True)
        return res.stdout.strip()
    except Exception as exc:
        return f"unavailable ({exc})"


def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def collect_environment(out_dir: Path, base_bin: Path, cand_bin: Path, base_ref: str, cand_ref: str) -> dict[str, Any]:
    env: dict[str, Any] = {
        "recorded_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "platform": platform.platform(),
        "system": platform.system(),
        "machine": platform.machine(),
        "uname": run_capture(["uname", "-a"]),
        "logical_cpus": os.cpu_count(),
        "load_before": run_capture(["uptime"]),
        "zig": run_capture(["zig", "version"]),
        "base_ref": base_ref,
        "cand_ref": cand_ref,
        "base_version": run_capture([str(base_bin), "--version"]),
        "cand_version": run_capture([str(cand_bin), "--version"]),
        "base_binary_sha256": file_sha256(base_bin),
        "cand_binary_sha256": file_sha256(cand_bin),
    }
    if platform.system() == "Linux":
        env["filesystem"] = run_capture(["df", "-T", str(out_dir)])
        try:
            cpuinfo = Path("/proc/cpuinfo").read_text(encoding="utf-8", errors="replace")
            for line in cpuinfo.splitlines():
                if line.startswith("model name"):
                    env["cpu_model"] = line.split(":", 1)[1].strip()
                    break
        except OSError:
            pass
        try:
            meminfo = Path("/proc/meminfo").read_text(encoding="utf-8", errors="replace")
            for line in meminfo.splitlines():
                if line.startswith("MemTotal:"):
                    env["ram"] = line.split(":", 1)[1].strip()
                    break
        except OSError:
            pass
    elif platform.system() == "Darwin":
        env["cpu_model"] = run_capture(["sysctl", "-n", "machdep.cpu.brand_string"])
        env["ram_bytes"] = run_capture(["sysctl", "-n", "hw.memsize"])
    return env


def page_rel_path(i: int, topology: str) -> str:
    if topology == "nested":
        return f"sec-{i % 100:02d}/page-{i}.md"
    return f"page-{i}.md"


def write_atomic(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, path)


def write_include(base: Path, marker: str) -> None:
    text = (
        "Shared field note: measure the complete publication, including validation and assembly.\n\n"
        f"Include revision: {marker}\n"
    )
    write_atomic(base / "content" / "includes" / "shared.md", text)


def write_page(base: Path, i: int, pages: int, topology: str, marker: str) -> None:
    parent = "" if i == 0 else "parent: page-0\n"
    ring_len = pages - 1
    next_idx = 0 if i == pages - 1 else (i + 1) % ring_len
    text = (
        "---\n"
        f"id: page-{i}\n"
        f"title: Field note {i}\n"
        f"{parent}"
        "status: published\n"
        "---\n"
        f"# Field note {i}\n\n"
        "A publication is more than rendered prose. Discovery finds the source files,\n"
        "validation resolves their relationships, and assembly publishes a navigable tree.\n"
        "This synthetic field guide exercises those stages with stable, linked documents.\n\n"
        "## Observations\n\n"
        f"Read [[page-{next_idx}]] next, or return to [[page-0]].\n\n"
        "| Stage | Responsibility |\n"
        "| --- | --- |\n"
        "| Discover | Find source documents |\n"
        "| Compile | Validate links and render |\n"
        "| Assemble | Publish the output tree |\n\n"
        "```zig\n"
        f"const publication = .{{ .pages = {pages}, .validated = true }};\n"
        "```\n\n"
        "{{include includes/shared.md}}\n\n"
        f"Benchmark revision: {marker}\n"
    )
    write_atomic(base / "content" / page_rel_path(i, topology), text)


def generate_corpus(base: Path, pages: int, topology: str, profile: str) -> None:
    if base.exists():
        shutil.rmtree(base)
    (base / "content" / "includes").mkdir(parents=True, exist_ok=True)
    (base / "layouts").mkdir(parents=True, exist_ok=True)
    layout = FULL_NAV_LAYOUT_HTML if profile == "full-nav" else PARENT_LAYOUT_HTML
    (base / "layouts" / "main.html").write_text(layout, encoding="utf-8")
    write_include(base, "baseline")
    for i in range(pages):
        write_page(base, i, pages, topology, "baseline")


def run_boris_timed(
    boris_bin: Path,
    work_dir: Path,
    jobs: int,
    incremental: bool,
    timings_path: Path,
    stderr_path: Path,
) -> tuple[float, int, dict[str, Any]]:
    argv = [
        str(boris_bin),
        "--input",
        "content",
        "--html-dir",
        "dist",
        "--html-layout",
        "layouts/main.html",
        "--jobs",
        str(jobs),
        "--timings",
        "--quiet",
    ]
    if incremental:
        argv.append("--incremental")

    with timings_path.open("wb") as out_f, stderr_path.open("wb") as err_f:
        start_ns = time.monotonic_ns()
        proc = subprocess.Popen(argv, cwd=work_dir, stdout=out_f, stderr=err_f)
        _, status, rusage = os.wait4(proc.pid, 0)
        elapsed_ms = (time.monotonic_ns() - start_ns) / 1_000_000.0

    if not os.WIFEXITED(status) or os.WEXITSTATUS(status) != 0:
        err_text = stderr_path.read_text(encoding="utf-8", errors="replace")
        raise RuntimeError(f"boris exited abnormally (status={status}): {' '.join(argv)}\n{err_text}")

    # On Linux ru_maxrss is in KiB; on macOS it is in bytes.
    rss_bytes = int(rusage.ru_maxrss * 1024) if platform.system() == "Linux" else int(rusage.ru_maxrss)
    timings_obj = json.loads(timings_path.read_text(encoding="utf-8"))
    if timings_obj.get("format") != "boris-timings" or timings_obj.get("schemaVersion") != "1":
        raise RuntimeError(f"unexpected timings schema: {timings_obj}")
    return elapsed_ms, rss_bytes, timings_obj


def run_boris_untimed(boris_bin: Path, work_dir: Path, jobs: int, incremental: bool, dist_rel: str = "dist") -> None:
    argv = [
        str(boris_bin),
        "--input",
        "content",
        "--html-dir",
        dist_rel,
        "--html-layout",
        "layouts/main.html",
        "--jobs",
        str(jobs),
        "--quiet",
    ]
    if incremental:
        argv.append("--incremental")
    res = subprocess.run(argv, cwd=work_dir, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"boris failed ({res.returncode}): {' '.join(argv)}\n{res.stderr}")


def verify_timings_invariants(scenario: str, pages: int, timings_obj: dict[str, Any]) -> None:
    phases = timings_obj.get("phases", {})
    counters = timings_obj.get("counters", {})
    dirty = counters.get("dirty_pages")
    cached = counters.get("cached_page_skips")
    if scenario == "cold":
        if "dependency_expand" in phases:
            raise RuntimeError("cold build unexpectedly reported dependency_expand")
        if dirty != pages or cached != 0:
            raise RuntimeError(f"cold dirty/cached mismatch: dirty={dirty} cached={cached} pages={pages}")
    elif scenario == "incremental-leaf":
        if "dependency_expand" not in phases:
            raise RuntimeError("incremental-leaf missing dependency_expand")
        if dirty != 1 or cached != pages - 1:
            raise RuntimeError(f"incremental-leaf dirty/cached mismatch: dirty={dirty} cached={cached} pages={pages}")
    elif scenario in ("incremental-cascade", "incremental-include"):
        if "dependency_expand" not in phases:
            raise RuntimeError(f"{scenario} missing dependency_expand")
        if dirty != pages or cached != 0:
            raise RuntimeError(f"{scenario} dirty/cached mismatch: dirty={dirty} cached={cached} pages={pages}")


def collect_tree_hashes(dist_dir: Path) -> dict[str, str]:
    """Hash all emitted HTML, search, and non-vcs-revision proof artifacts."""
    hashes: dict[str, str] = {}
    for root, dirs, files in os.walk(dist_dir):
        dirs[:] = sorted(d for d in dirs if d != ".boris-cache")
        for name in sorted(files):
            full = Path(root) / name
            rel = full.relative_to(dist_dir).as_posix()
            # Proof pack embeds build-time git vcs_revision (differs between base and candidate).
            if rel in ("_boris/proof/proof-pack.json", "_boris/proof/index.html"):
                continue
            hashes[rel] = file_sha256(full)
    return hashes


def verify_byte_identity(base_dist: Path, cand_dist: Path, expected_pages: int) -> int:
    base_hashes = collect_tree_hashes(base_dist)
    cand_hashes = collect_tree_hashes(cand_dist)
    if base_hashes.keys() != cand_hashes.keys():
        only_base = sorted(base_hashes.keys() - cand_hashes.keys())[:5]
        only_cand = sorted(cand_hashes.keys() - base_hashes.keys())[:5]
        raise RuntimeError(f"output file sets differ: only_base={only_base} only_cand={only_cand}")
    html_count = sum(1 for k in cand_hashes if k.endswith(".html"))
    if html_count != expected_pages:
        raise RuntimeError(f"unexpected emitted HTML page count: got {html_count}, expected {expected_pages}")
    for rel, b_sha in base_hashes.items():
        if cand_hashes[rel] != b_sha:
            raise RuntimeError(f"byte mismatch in {rel}: base={b_sha} cand={cand_hashes[rel]}")
    return len(cand_hashes)


def verify_html_against_clean(cand_bin: Path, work_dir: Path, jobs: int, expected_pages: int) -> None:
    ref_dist = work_dir / "reference-dist"
    if ref_dist.exists():
        shutil.rmtree(ref_dist)
    try:
        run_boris_untimed(cand_bin, work_dir, jobs, incremental=False, dist_rel="reference-dist")
        dist_dir = work_dir / "dist"
        checked = 0
        for root, dirs, files in os.walk(ref_dist):
            dirs[:] = sorted(d for d in dirs if d not in (".boris-cache", "_boris"))
            for name in sorted(files):
                if not name.endswith(".html"):
                    continue
                full = Path(root) / name
                rel = full.relative_to(ref_dist)
                actual = dist_dir / rel
                if not actual.exists() or file_sha256(full) != file_sha256(actual):
                    raise RuntimeError(f"incremental output differs from clean build for {rel.as_posix()}")
                checked += 1
        if checked != expected_pages:
            raise RuntimeError(f"clean-reference check saw {checked} html files, expected {expected_pages}")
    finally:
        if ref_dist.exists():
            shutil.rmtree(ref_dist)


def run_strace_profile(
    label: str,
    boris_bin: Path,
    work_dir: Path,
    jobs: int,
    incremental: bool,
    out_file: Path,
) -> str:
    argv = [
        "strace",
        "-f",
        "-c",
        "-o",
        str(out_file),
        str(boris_bin),
        "--input",
        "content",
        "--html-dir",
        "dist",
        "--html-layout",
        "layouts/main.html",
        "--jobs",
        str(jobs),
        "--quiet",
    ]
    if incremental:
        argv.append("--incremental")
    res = subprocess.run(argv, cwd=work_dir, capture_output=True, text=True)
    if res.returncode != 0:
        return f"strace failed for {label}: {res.stderr.strip()}"
    return out_file.read_text(encoding="utf-8", errors="replace")


def summarize_samples(samples: list[dict[str, Any]], topologies: list[str], jobs_list: list[int]) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for topo in topologies:
        for jobs in jobs_list:
            for scenario in SCENARIOS:
                by_side: dict[str, list[dict[str, Any]]] = {"base": [], "cand": []}
                for s in samples:
                    if s["warmup"]:
                        continue
                    if s["topology"] == topo and s["jobs"] == jobs and s["scenario"] == scenario:
                        by_side[s["side"]].append(s)
                if not by_side["base"] or not by_side["cand"]:
                    continue

                def agg(side_rows: list[dict[str, Any]]) -> dict[str, Any]:
                    walls = [r["wall_ms"] for r in side_rows]
                    rss = [r["peak_rss_bytes"] for r in side_rows]
                    phases_med: dict[str, float | None] = {}
                    for pk in PHASE_KEYS:
                        vals = [r["phases_ms"][pk] for r in side_rows if r["phases_ms"].get(pk) is not None]
                        phases_med[pk] = round(statistics.median(vals), 3) if vals else None
                    counters_med: dict[str, float | None] = {}
                    for ck in COUNTER_KEYS:
                        vals = [r["counters"][ck] for r in side_rows if r["counters"].get(ck) is not None]
                        counters_med[ck] = statistics.median(vals) if vals else None
                    return {
                        "n": len(side_rows),
                        "wall_ms_median": round(statistics.median(walls), 2),
                        "wall_ms_min": round(min(walls), 2),
                        "wall_ms_max": round(max(walls), 2),
                        "peak_rss_mib_median": round(statistics.median(rss) / (1024 * 1024), 2),
                        "phases_ms_median": phases_med,
                        "counters_median": counters_med,
                    }

                b = agg(by_side["base"])
                c = agg(by_side["cand"])
                delta_ms = round(c["wall_ms_median"] - b["wall_ms_median"], 2)
                delta_pct = round(((c["wall_ms_median"] - b["wall_ms_median"]) / b["wall_ms_median"]) * 100.0, 1) if b["wall_ms_median"] > 0 else 0.0
                ranges_overlap = not (c["wall_ms_max"] < b["wall_ms_min"] or b["wall_ms_max"] < c["wall_ms_min"])
                rows.append(
                    {
                        "topology": topo,
                        "jobs": jobs,
                        "scenario": scenario,
                        "base": b,
                        "cand": c,
                        "delta_ms": delta_ms,
                        "delta_pct": delta_pct,
                        "ranges_overlap": ranges_overlap,
                    }
                )
    return rows


def render_markdown(report: dict[str, Any]) -> str:
    env = report["environment"]
    lines: list[str] = []
    lines.append("# Boris Interleaved A/B Benchmark Report")
    lines.append("")
    lines.append(f"- **OS / Kernel**: `{env.get('uname')}`")
    if env.get("cpu_model"):
        lines.append(f"- **CPU**: `{env['cpu_model']}` (`{env.get('logical_cpus')}` logical CPUs)")
    if env.get("filesystem"):
        fs_lines = [ln for ln in env["filesystem"].splitlines() if ln.strip()]
        if len(fs_lines) >= 2:
            lines.append(f"- **Filesystem**: `{fs_lines[1]}`")
    lines.append(f"- **Zig**: `{env.get('zig')}`")
    lines.append(f"- **Base**: `{env.get('base_ref')}` (`{env.get('base_binary_sha256')[:12]}`)")
    lines.append(f"- **Candidate**: `{env.get('cand_ref')}` (`{env.get('cand_binary_sha256')[:12]}`)")
    lines.append(
        f"- **Config**: `pages={report['pages']}`, `profile={report['profile']}`, "
        f"`warmup={report['warmup']}`, `runs={report['runs']}` (alternating A/B), "
        f"`errors={report['errors']}`, `byte_identity_checks={report['byte_identity_checks']}`"
    )
    lines.append(f"- **Load before**: `{env.get('load_before')}`")
    lines.append(f"- **Load after**: `{report.get('load_after')}`")
    lines.append("")
    lines.append("| Topology | Jobs | Scenario | Base median [min..max] ms | Cand median [min..max] ms | Delta | Overlap | Cand render / commit ms | Cand staged / reused / renames / committed | RSS MiB (B -> C) |")
    lines.append("|---|---:|---|---:|---:|---:|---|---|---|---:|")
    for row in report["summary"]:
        b = row["base"]
        c = row["cand"]
        cp = c["phases_ms_median"]
        cc = c["counters_median"]
        sign = "+" if row["delta_pct"] > 0 else ""
        overlap = "yes" if row["ranges_overlap"] else "no"
        r_ms = cp.get("render")
        sc_ms = cp.get("stage_commit")
        phase_str = f"{r_ms if r_ms is not None else '-'} / {sc_ms if sc_ms is not None else '-'}"
        cnt_str = (
            f"{int(cc['staged_page_writes']) if cc.get('staged_page_writes') is not None else '-'} / "
            f"{int(cc['unchanged_page_reuses']) if cc.get('unchanged_page_reuses') is not None else '-'} / "
            f"{int(cc['stage_renames']) if cc.get('stage_renames') is not None else '-'} / "
            f"{int(cc['committed_files']) if cc.get('committed_files') is not None else '-'}"
        )
        lines.append(
            f"| {row['topology']} | {row['jobs']} | {row['scenario']} | "
            f"{b['wall_ms_median']:.1f} [{b['wall_ms_min']:.1f}..{b['wall_ms_max']:.1f}] | "
            f"{c['wall_ms_median']:.1f} [{c['wall_ms_min']:.1f}..{c['wall_ms_max']:.1f}] | "
            f"{sign}{row['delta_pct']:.1f}% ({row['delta_ms']:+.1f} ms) | {overlap} | "
            f"{phase_str} | {cnt_str} | "
            f"{b['peak_rss_mib_median']:.1f} -> {c['peak_rss_mib_median']:.1f} |"
        )
    lines.append("")
    lines.append("## Phase & Counter Detail (medians)")
    lines.append("")
    for row in report["summary"]:
        b = row["base"]
        c = row["cand"]
        lines.append(f"### `{row['topology']}` `--jobs {row['jobs']}` `{row['scenario']}`")
        lines.append(
            f"- Base phases (ms): `fingerprint={b['phases_ms_median'].get('fingerprint')}`, "
            f"`dep_expand={b['phases_ms_median'].get('dependency_expand')}`, "
            f"`render={b['phases_ms_median'].get('render')}`, "
            f"`search={b['phases_ms_median'].get('search')}`, "
            f"`link_audit={b['phases_ms_median'].get('link_audit')}`, "
            f"`inventory={b['phases_ms_median'].get('inventory')}`, "
            f"`stage_commit={b['phases_ms_median'].get('stage_commit')}`, "
            f"`checks={b['phases_ms_median'].get('checks')}`"
        )
        lines.append(
            f"- Cand phases (ms): `fingerprint={c['phases_ms_median'].get('fingerprint')}`, "
            f"`dep_expand={c['phases_ms_median'].get('dependency_expand')}`, "
            f"`render={c['phases_ms_median'].get('render')}`, "
            f"`search={c['phases_ms_median'].get('search')}`, "
            f"`link_audit={c['phases_ms_median'].get('link_audit')}`, "
            f"`inventory={c['phases_ms_median'].get('inventory')}`, "
            f"`stage_commit={c['phases_ms_median'].get('stage_commit')}`, "
            f"`checks={c['phases_ms_median'].get('checks')}`"
        )
        lines.append(
            f"- Base counters: `output_reads={b['counters_median'].get('output_reads')}`, "
            f"`output_hashes={b['counters_median'].get('output_hashes')}`, "
            f"`committed_files={b['counters_median'].get('committed_files')}`, "
            f"`staged_page_writes={b['counters_median'].get('staged_page_writes')}`, "
            f"`unchanged_page_reuses={b['counters_median'].get('unchanged_page_reuses')}`, "
            f"`stage_renames={b['counters_median'].get('stage_renames')}`"
        )
        lines.append(
            f"- Cand counters: `output_reads={c['counters_median'].get('output_reads')}`, "
            f"`output_hashes={c['counters_median'].get('output_hashes')}`, "
            f"`committed_files={c['counters_median'].get('committed_files')}`, "
            f"`staged_page_writes={c['counters_median'].get('staged_page_writes')}`, "
            f"`unchanged_page_reuses={c['counters_median'].get('unchanged_page_reuses')}`, "
            f"`stage_renames={c['counters_median'].get('stage_renames')}`"
        )
        lines.append("")

    if report.get("strace_profiles"):
        lines.append("## Linux `strace -f -c` Untimed Syscall Profiles")
        lines.append("")
        for name, text in report["strace_profiles"].items():
            lines.append(f"### `{name}`")
            lines.append("```text")
            lines.append(text.strip())
            lines.append("```")
            lines.append("")
    return "\n".join(lines) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description="Run interleaved Boris A/B benchmark comparison.")
    parser.add_argument("--base-bin", required=True, type=Path)
    parser.add_argument("--cand-bin", required=True, type=Path)
    parser.add_argument("--base-ref", default="base")
    parser.add_argument("--cand-ref", default="candidate")
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--pages", type=int, default=2000)
    parser.add_argument("--runs", type=int, default=7)
    parser.add_argument("--warmup", type=int, default=1)
    parser.add_argument("--jobs", default="1,4")
    parser.add_argument("--profile", choices=("parent", "full-nav"), default="parent")
    parser.add_argument("--topologies", default="flat,nested")
    parser.add_argument("--strace", action="store_true")
    args = parser.parse_args()

    if args.pages < 2:
        raise SystemExit("--pages must be >= 2")
    if args.runs < 1 or args.warmup < 0:
        raise SystemExit("--runs must be >= 1 and --warmup >= 0")

    jobs_list = [int(x.strip()) for x in args.jobs.split(",") if x.strip()]
    topologies = [x.strip() for x in args.topologies.split(",") if x.strip()]
    for t in topologies:
        if t not in ("flat", "nested"):
            raise SystemExit(f"unknown topology: {t}")

    base_bin = args.base_bin.resolve()
    cand_bin = args.cand_bin.resolve()
    out_dir = args.out.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    raw_dir = out_dir / "raw"
    raw_dir.mkdir(parents=True, exist_ok=True)

    environment = collect_environment(out_dir, base_bin, cand_bin, args.base_ref, args.cand_ref)
    samples: list[dict[str, Any]] = []
    byte_identity_checks: list[dict[str, Any]] = []
    errors = 0

    leaf_idx = args.pages - 1
    cascade_idx = args.pages - 2
    total_iters = args.warmup + args.runs

    work_root = out_dir / "work"
    work_root.mkdir(parents=True, exist_ok=True)

    try:
        for topo in topologies:
            base_work = work_root / f"base-{topo}"
            cand_work = work_root / f"cand-{topo}"
            generate_corpus(base_work, args.pages, topo, args.profile)
            generate_corpus(cand_work, args.pages, topo, args.profile)

            for jobs in jobs_list:
                print(
                    f"==> A/B topology={topo} profile={args.profile} pages={args.pages} jobs={jobs} "
                    f"warmup={args.warmup} runs={args.runs}",
                    flush=True,
                )
                for it in range(total_iters):
                    is_warmup = it < args.warmup
                    order = [("base", base_bin, base_work), ("cand", cand_bin, cand_work)]
                    if it % 2 == 1:
                        order.reverse()

                    # Reset both workspaces before each iteration.
                    for _, _, w in order:
                        dist = w / "dist"
                        if dist.exists():
                            shutil.rmtree(dist)
                        write_page(w, leaf_idx, args.pages, topo, "baseline")
                        write_page(w, cascade_idx, args.pages, topo, "baseline")
                        write_include(w, "baseline")

                    def record(side: str, scenario: str, wall_ms: float, rss_bytes: int, timings_obj: dict[str, Any]) -> None:
                        phases_ns = timings_obj.get("phases", {})
                        phases_ms = {
                            pk: round(phases_ns[pk] / 1_000_000.0, 3) if pk in phases_ns else None
                            for pk in PHASE_KEYS
                        }
                        counters = {
                            ck: timings_obj.get("counters", {}).get(ck)
                            for ck in COUNTER_KEYS
                        }
                        samples.append(
                            {
                                "topology": topo,
                                "profile": args.profile,
                                "pages": args.pages,
                                "jobs": jobs,
                                "iteration": it,
                                "warmup": is_warmup,
                                "side": side,
                                "scenario": scenario,
                                "wall_ms": round(wall_ms, 3),
                                "peak_rss_bytes": rss_bytes,
                                "phases_ms": phases_ms,
                                "counters": counters,
                            }
                        )

                    # 1. Cold build
                    for side, binary, w in order:
                        t_path = raw_dir / f"{topo}-j{jobs}-it{it}-{side}-cold.timings.json"
                        e_path = raw_dir / f"{topo}-j{jobs}-it{it}-{side}-cold.stderr.log"
                        wall_ms, rss, t_obj = run_boris_timed(binary, w, jobs, False, t_path, e_path)
                        verify_timings_invariants("cold", args.pages, t_obj)
                        record(side, "cold", wall_ms, rss, t_obj)
                    if it == args.warmup:
                        checked = verify_byte_identity(base_work / "dist", cand_work / "dist", args.pages)
                        byte_identity_checks.append({"topology": topo, "jobs": jobs, "scenario": "cold", "files": checked})

                    # Seed incremental state outside timed region
                    for _, binary, w in order:
                        run_boris_untimed(binary, w, jobs, incremental=True)

                    # 2. Incremental true-leaf
                    leaf_marker = f"leaf-revision-{it}"
                    for side, binary, w in order:
                        write_page(w, leaf_idx, args.pages, topo, leaf_marker)
                        t_path = raw_dir / f"{topo}-j{jobs}-it{it}-{side}-leaf.timings.json"
                        e_path = raw_dir / f"{topo}-j{jobs}-it{it}-{side}-leaf.stderr.log"
                        wall_ms, rss, t_obj = run_boris_timed(binary, w, jobs, True, t_path, e_path)
                        verify_timings_invariants("incremental-leaf", args.pages, t_obj)
                        record(side, "incremental-leaf", wall_ms, rss, t_obj)
                    if it == args.warmup:
                        checked = verify_byte_identity(base_work / "dist", cand_work / "dist", args.pages)
                        verify_html_against_clean(cand_bin, cand_work, jobs, args.pages)
                        byte_identity_checks.append({"topology": topo, "jobs": jobs, "scenario": "incremental-leaf", "files": checked})

                    # 3. Incremental ring-cascade
                    cascade_marker = f"cascade-revision-{it}"
                    for side, binary, w in order:
                        write_page(w, cascade_idx, args.pages, topo, cascade_marker)
                        t_path = raw_dir / f"{topo}-j{jobs}-it{it}-{side}-cascade.timings.json"
                        e_path = raw_dir / f"{topo}-j{jobs}-it{it}-{side}-cascade.stderr.log"
                        wall_ms, rss, t_obj = run_boris_timed(binary, w, jobs, True, t_path, e_path)
                        verify_timings_invariants("incremental-cascade", args.pages, t_obj)
                        record(side, "incremental-cascade", wall_ms, rss, t_obj)
                    if it == args.warmup:
                        checked = verify_byte_identity(base_work / "dist", cand_work / "dist", args.pages)
                        verify_html_against_clean(cand_bin, cand_work, jobs, args.pages)
                        byte_identity_checks.append({"topology": topo, "jobs": jobs, "scenario": "incremental-cascade", "files": checked})

                    # 4. Incremental shared-include
                    include_marker = f"include-revision-{it}"
                    for side, binary, w in order:
                        write_include(w, include_marker)
                        t_path = raw_dir / f"{topo}-j{jobs}-it{it}-{side}-include.timings.json"
                        e_path = raw_dir / f"{topo}-j{jobs}-it{it}-{side}-include.stderr.log"
                        wall_ms, rss, t_obj = run_boris_timed(binary, w, jobs, True, t_path, e_path)
                        verify_timings_invariants("incremental-include", args.pages, t_obj)
                        record(side, "incremental-include", wall_ms, rss, t_obj)
                    if it == args.warmup:
                        checked = verify_byte_identity(base_work / "dist", cand_work / "dist", args.pages)
                        verify_html_against_clean(cand_bin, cand_work, jobs, args.pages)
                        byte_identity_checks.append({"topology": topo, "jobs": jobs, "scenario": "incremental-include", "files": checked})

        strace_profiles: dict[str, str] = {}
        if args.strace and platform.system() == "Linux" and shutil.which("strace"):
            prof_topo = topologies[0]
            for side, binary in (("base", base_bin), ("cand", cand_bin)):
                pw = work_root / f"strace-{side}"
                generate_corpus(pw, args.pages, prof_topo, args.profile)
                strace_profiles[f"{prof_topo}-j1-{side}-cold"] = run_strace_profile(
                    f"{side}-cold", binary, pw, 1, False, raw_dir / f"strace-{prof_topo}-j1-{side}-cold.txt"
                )
                run_boris_untimed(binary, pw, 1, incremental=True)
                write_page(pw, cascade_idx, args.pages, prof_topo, "strace-cascade")
                strace_profiles[f"{prof_topo}-j1-{side}-cascade"] = run_strace_profile(
                    f"{side}-cascade", binary, pw, 1, True, raw_dir / f"strace-{prof_topo}-j1-{side}-cascade.txt"
                )
    except Exception:
        errors += 1
        raise
    finally:
        if work_root.exists():
            shutil.rmtree(work_root, ignore_errors=True)

    summary = summarize_samples(samples, topologies, jobs_list)
    report: dict[str, Any] = {
        "schema_version": 1,
        "environment": environment,
        "load_after": run_capture(["uptime"]),
        "pages": args.pages,
        "profile": args.profile,
        "warmup": args.warmup,
        "runs": args.runs,
        "jobs": jobs_list,
        "topologies": topologies,
        "errors": errors,
        "byte_identity_checks": len(byte_identity_checks),
        "byte_identity_details": byte_identity_checks,
        "summary": summary,
        "samples": samples,
        "strace_profiles": strace_profiles,
    }

    report_path = out_dir / "ab-report.json"
    summary_path = out_dir / "ab-summary.md"
    report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    md = render_markdown(report)
    summary_path.write_text(md, encoding="utf-8")
    print(md, flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
