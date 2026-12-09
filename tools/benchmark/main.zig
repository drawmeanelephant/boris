//! Standalone benchmark runner and regression gate. Not imported by Boris or its root build gates.
const std = @import("std");
const builtin = @import("builtin");
const gate = @import("gate.zig");
const Io = std.Io;
const exe_suffix = if (builtin.os.tag == .windows) ".exe" else "";
fn cwd() Io.Dir {
    return Io.Dir.cwd();
}
const Sample = struct {
    profile: []const u8,
    pages: usize,
    iteration: usize,
    warmup: bool,
    scenario: []const u8,
    wall_ms: f64,
    peak_rss_bytes: ?usize = null,
    request_ttfb_ms: ?f64 = null,
    dirty_pages: ?u64 = null,
    cached_page_skips: ?u64 = null,
    output_reads: ?u64 = null,
    output_hashes: ?u64 = null,
    committed_files: ?u64 = null,
    page_reads: ?u64 = null,
    include_reads: ?u64 = null,
    hash_bytes: ?u64 = null,
    link_resolutions: ?u64 = null,
    fast_path_hits: ?u64 = null,
    rendered_html_bytes: ?u64 = null,
    staged_page_writes: ?u64 = null,
    unchanged_page_reuses: ?u64 = null,
    stage_renames: ?u64 = null,
    timings_total_ms: ?f64 = null,
    scan_ms: ?f64 = null,
    parse_ms: ?f64 = null,
    graph_validate_ms: ?f64 = null,
    dependency_resolve_ms: ?f64 = null,
    fingerprint_ms: ?f64 = null,
    dependency_expand_ms: ?f64 = null,
    render_ms: ?f64 = null,
    heading_harvest_ms: ?f64 = null,
    search_ms: ?f64 = null,
    link_audit_ms: ?f64 = null,
    inventory_ms: ?f64 = null,
    stage_commit_ms: ?f64 = null,
    evidence_state_ms: ?f64 = null,
    checks_ms: ?f64 = null,
    claims_ms: ?f64 = null,
    touches_ms: ?f64 = null,
    proof_pack_ms: ?f64 = null,
};
const Summary = struct {
    profile: []const u8,
    pages: usize,
    scenario: []const u8,
    metric: []const u8,
    n: usize,
    median: f64,
    min: f64,
    max: f64,
};
const WatchEvent = struct { event: []const u8, watch_events_schema: ?u64 = null, url: ?[]const u8 = null, changed: ?[]const []const u8 = null };
const TimingsPhases = struct {
    scan: ?u64 = null,
    parse: ?u64 = null,
    graph_validate: ?u64 = null,
    dependency_resolve: ?u64 = null,
    fingerprint: ?u64 = null,
    dependency_expand: ?u64 = null,
    render: ?u64 = null,
    heading_harvest: ?u64 = null,
    search: ?u64 = null,
    link_audit: ?u64 = null,
    inventory: ?u64 = null,
    stage_commit: ?u64 = null,
    evidence_state: ?u64 = null,
    checks: ?u64 = null,
    claims: ?u64 = null,
    touches: ?u64 = null,
    proof_pack: ?u64 = null,
};
const TimingsCounters = struct {
    page_reads: u64 = 0,
    include_reads: u64 = 0,
    hash_bytes: u64 = 0,
    link_resolutions: u64 = 0,
    fast_path_hits: u64 = 0,
    dirty_pages: u64,
    cached_page_skips: u64,
    output_reads: u64,
    output_hashes: u64,
    committed_files: u64,
    staged_page_writes: u64 = 0,
    unchanged_page_reuses: u64 = 0,
    stage_renames: u64 = 0,
};
const TimingsReport = struct {
    format: []const u8,
    schemaVersion: []const u8,
    mode: []const u8,
    phases: TimingsPhases,
    counters: TimingsCounters,
    totalNs: u64 = 0,
};
const CorpusTarget = struct {
    profile: []const u8,
    pages: usize,
};
const Options = struct {
    out: []const u8,
    runs: usize = 10,
    warmup: usize = 2,
    jobs: usize = 1,
    optimize: []const u8 = "ReleaseFast",
    pages: ?usize = null,
    profile: []const u8 = "parent",
    profile_explicit: bool = false,
    corpus_spec: ?[]const u8 = null,
    skip_watch: bool = false,
    check_baseline: ?[]const u8 = null,
    ratio_factor: ?f64 = null,
    scaling_factor: ?f64 = null,
};
const CheckCliOptions = struct {
    report: []const u8,
    baseline: []const u8,
    out: ?[]const u8 = null,
    ratio_factor: ?f64 = null,
    scaling_factor: ?f64 = null,
};
const UpdateCliOptions = struct {
    report: []const u8,
    baseline: []const u8,
    reason: []const u8,
    host_assumptions: ?[]const u8 = null,
    keep_slower: bool = false,
    only_tighten: bool = false,
    allow_loosen: bool = false,
    allow_dirty: bool = false,
};
const parent_layout_html = "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>{{title}}</title></head><body><main>{{content}}</main><footer>{{parent}}</footer></body></html>\n";
const full_nav_layout_html = "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>{{title}}</title></head><body><nav>{{nav}}</nav><main>{{content}}</main><footer>{{parent}}</footer></body></html>\n";
const all_scenarios = [_][]const u8{
    "cold",
    "incremental-leaf",
    "incremental-cascade",
    "incremental-include",
    "watch-edit",
};
const all_metrics = [_][]const u8{
    "wall_ms",
    "peak_rss_bytes",
    "request_ttfb_ms",
    "timings_total_ms",
    "scan_ms",
    "parse_ms",
    "graph_validate_ms",
    "dependency_resolve_ms",
    "fingerprint_ms",
    "dependency_expand_ms",
    "render_ms",
    "heading_harvest_ms",
    "search_ms",
    "link_audit_ms",
    "inventory_ms",
    "stage_commit_ms",
    "evidence_state_ms",
    "checks_ms",
    "claims_ms",
    "touches_ms",
    "proof_pack_ms",
    "page_reads",
    "include_reads",
    "hash_bytes",
    "link_resolutions",
    "fast_path_hits",
    "dirty_pages",
    "cached_page_skips",
    "output_reads",
    "output_hashes",
    "committed_files",
    "rendered_html_bytes",
    "staged_page_writes",
    "unchanged_page_reuses",
    "stage_renames",
};
const Runner = struct {
    a: std.mem.Allocator,
    io: Io,
    options: Options,
    boris_path: []const u8 = "./zig-out/bin/boris" ++ exe_suffix,
    samples: std.ArrayList(Sample) = .empty,

    fn fmt(r: *Runner, comptime f: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(r.a, f, args);
    }
    fn path(r: *Runner, base: []const u8, name: []const u8) ![]const u8 {
        return r.fmt("{s}/{s}", .{ base, name });
    }
    fn read(r: *Runner, p: []const u8) ![]const u8 {
        return cwd().readFileAlloc(r.io, p, r.a, .limited(64 * 1024 * 1024));
    }
    fn write(r: *Runner, p: []const u8, data: []const u8) !void {
        try cwd().writeFile(r.io, .{ .sub_path = p, .data = data });
    }
    fn json(r: *Runner, p: []const u8, value: anytype) !void {
        const text = try std.json.Stringify.valueAlloc(r.a, value, .{ .whitespace = .indent_2 });
        defer r.a.free(text);
        try r.write(p, text);
    }
    fn command(r: *Runner, command_args: []const []const u8) ![]const u8 {
        const result = try std.process.run(r.a, r.io, .{ .argv = command_args });
        defer r.a.free(result.stdout);
        defer r.a.free(result.stderr);
        if (!success(result.term)) {
            std.debug.print("command failed: {s}\n{s}\n", .{ command_args[0], result.stderr });
            return error.CommandFailed;
        }
        return r.a.dupe(u8, std.mem.trim(u8, result.stdout, " \r\n\t"));
    }
    fn writeInclude(r: *Runner, base: []const u8, marker: []const u8) !void {
        const text = try r.fmt(
            "Shared field note: measure the complete publication, including validation and assembly.\n\nInclude revision: {s}\n",
            .{marker},
        );
        try r.write(try r.path(base, "content/includes/shared.md.tmp"), text);
        try cwd().rename(
            try r.path(base, "content/includes/shared.md.tmp"),
            cwd(),
            try r.path(base, "content/includes/shared.md"),
            r.io,
        );
    }
    fn generate(r: *Runner, base: []const u8, pages: usize, profile_name: []const u8) !void {
        if (pages < 2) return error.InvalidCount;
        try cwd().createDirPath(r.io, try r.path(base, "content/includes"));
        try cwd().createDirPath(r.io, try r.path(base, "layouts"));
        const layout = if (std.mem.eql(u8, profile_name, "full-nav")) full_nav_layout_html else parent_layout_html;
        try r.write(try r.path(base, "layouts/main.html"), layout);
        try r.writeInclude(base, "baseline");
        for (0..pages) |i| try r.page(base, i, pages, "baseline");
    }
    /// Corpus topology (v2):
    /// - `page-0` (Trunk) and `page-1 .. page-(pages-2)` form an `(pages-1)`-page
    ///   wiki-link ring, so editing `page-(pages-2)` exercises a worst-case
    ///   transitive cascade across the full site.
    /// - `page-(pages-1)` is a true unreferenced leaf (`parent: page-0`, outbound
    ///   link to `[[page-0]]` only, zero incoming wiki-links or child pages), so
    ///   editing it exercises a real single-leaf incremental rebuild.
    fn page(r: *Runner, base: []const u8, i: usize, pages: usize, marker: []const u8) !void {
        const parent = if (i == 0) "" else "parent: page-0\n";
        const ring_len = pages - 1;
        const next_idx = if (i == pages - 1) 0 else (i + 1) % ring_len;
        const text = try r.fmt(
            \\---
            \\id: page-{d}
            \\title: Field note {d}
            \\{s}status: published
            \\---
            \\# Field note {d}
            \\
            \\A publication is more than rendered prose. Discovery finds the source files,
            \\validation resolves their relationships, and assembly publishes a navigable tree.
            \\This synthetic field guide exercises those stages with stable, linked documents.
            \\
            \\## Observations
            \\
            \\Read [[page-{d}]] next, or return to [[page-0]].
            \\
            \\| Stage | Responsibility |
            \\| --- | --- |
            \\| Discover | Find source documents |
            \\| Compile | Validate links and render |
            \\| Assemble | Publish the output tree |
            \\
            \\```zig
            \\const publication = .{{ .pages = {d}, .validated = true }};
            \\```
            \\
            \\{{{{include includes/shared.md}}}}
            \\
            \\Benchmark revision: {s}
            \\
        , .{ i, i, parent, i, next_idx, pages, marker });
        try r.write(try r.fmt("{s}/content/page-{d}.md.tmp", .{ base, i }), text);
        try cwd().rename(try r.fmt("{s}/content/page-{d}.md.tmp", .{ base, i }), cwd(), try r.fmt("{s}/content/page-{d}.md", .{ base, i }), r.io);
    }
    fn argv(r: *Runner, base: []const u8, incremental: bool, is_watch: bool, with_timings: bool) ![][]const u8 {
        var args: std.ArrayList([]const u8) = .empty;
        try args.appendSlice(r.a, &.{ r.boris_path, "--input", try r.path(base, "content"), "--html-dir", try r.path(base, "dist"), "--html-layout", try r.path(base, "layouts/main.html"), "--jobs", try r.fmt("{d}", .{r.options.jobs}) });
        if (incremental) try args.append(r.a, "--incremental");
        if (with_timings) try args.append(r.a, "--timings");
        if (is_watch) try args.appendSlice(r.a, &.{ "--watch", "--watch-json", "--serve", "--port", "0" }) else try args.append(r.a, "--quiet");
        return args.toOwnedSlice(r.a);
    }
    fn build(r: *Runner, base: []const u8, profile_name: []const u8, pages: usize, iteration: usize, scenario: []const u8, incremental: bool) !void {
        const timings_path = try r.fmt("{s}/{s}-{d}.timings.json", .{ base, scenario, iteration });
        const stderr_path = try r.fmt("{s}/{s}-{d}.stderr.log", .{ base, scenario, iteration });
        const timings_file = try cwd().createFile(r.io, timings_path, .{});
        defer timings_file.close(r.io);
        const stderr_file = try cwd().createFile(r.io, stderr_path, .{});
        defer stderr_file.close(r.io);
        const args = try r.argv(base, incremental, false, true);
        const start = Io.Clock.awake.now(r.io);
        var child = try std.process.spawn(r.io, .{ .argv = args, .stdin = .ignore, .stdout = .{ .file = timings_file }, .stderr = .{ .file = stderr_file }, .request_resource_usage_statistics = true });
        const term = try child.wait(r.io);
        const elapsed = ms(start.untilNow(r.io, .awake).nanoseconds);
        if (!success(term)) {
            std.debug.print("benchmark: build failed ({s}:{d} {s} iter={d}); see {s}\n", .{ profile_name, pages, scenario, iteration, stderr_path });
            return error.BuildFailed;
        }
        const rss = child.resource_usage_statistics.getMaxRss() orelse return error.RssUnavailable;
        if (rss == 0) return error.RssUnavailable;
        const timings_bytes = try r.read(timings_path);
        defer r.a.free(timings_bytes);
        const parsed = parseTimings(r.a, timings_bytes) catch |err| {
            std.debug.print("benchmark: timings parse failed ({s}:{d} {s} iter={d}, {s}); see {s}\n", .{ profile_name, pages, scenario, iteration, @errorName(err), timings_path });
            return err;
        };
        defer parsed.deinit();
        verifyScenarioTimings(scenario, pages, parsed.value) catch |err| {
            std.debug.print("benchmark: timings invariant failed ({s}:{d} {s} iter={d}, {s}); see {s}\n", .{ profile_name, pages, scenario, iteration, @errorName(err), timings_path });
            return err;
        };
        const rendered_bytes = try r.checkOutput(base, pages, profile_name);
        const phases = parsed.value.phases;
        const counters = parsed.value.counters;
        try r.samples.append(r.a, .{
            .profile = profile_name,
            .pages = pages,
            .iteration = iteration,
            .warmup = iteration < r.options.warmup,
            .scenario = scenario,
            .wall_ms = elapsed,
            .peak_rss_bytes = rss,
            .dirty_pages = counters.dirty_pages,
            .cached_page_skips = counters.cached_page_skips,
            .output_reads = counters.output_reads,
            .output_hashes = counters.output_hashes,
            .committed_files = counters.committed_files,
            .page_reads = counters.page_reads,
            .include_reads = counters.include_reads,
            .hash_bytes = counters.hash_bytes,
            .link_resolutions = counters.link_resolutions,
            .fast_path_hits = counters.fast_path_hits,
            .rendered_html_bytes = rendered_bytes,
            .staged_page_writes = counters.staged_page_writes,
            .unchanged_page_reuses = counters.unchanged_page_reuses,
            .stage_renames = counters.stage_renames,
            .timings_total_ms = msU64(parsed.value.totalNs),
            .scan_ms = optMsU64(phases.scan),
            .parse_ms = optMsU64(phases.parse),
            .graph_validate_ms = optMsU64(phases.graph_validate),
            .dependency_resolve_ms = optMsU64(phases.dependency_resolve),
            .fingerprint_ms = optMsU64(phases.fingerprint),
            .dependency_expand_ms = optMsU64(phases.dependency_expand),
            .render_ms = optMsU64(phases.render),
            .heading_harvest_ms = optMsU64(phases.heading_harvest),
            .search_ms = optMsU64(phases.search),
            .link_audit_ms = optMsU64(phases.link_audit),
            .inventory_ms = optMsU64(phases.inventory),
            .stage_commit_ms = optMsU64(phases.stage_commit),
            .evidence_state_ms = optMsU64(phases.evidence_state),
            .checks_ms = optMsU64(phases.checks),
            .claims_ms = optMsU64(phases.claims),
            .touches_ms = optMsU64(phases.touches),
            .proof_pack_ms = optMsU64(phases.proof_pack),
        });
    }
    fn checkOutput(r: *Runner, base: []const u8, pages: usize, profile_name: []const u8) !u64 {
        var dir = try cwd().openDir(r.io, try r.path(base, "dist"), .{ .iterate = true });
        defer dir.close(r.io);
        var it = dir.iterate();
        var count: usize = 0;
        while (try it.next(r.io)) |entry| {
            if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".html")) count += 1;
        }
        if (count != pages) return error.WrongPageCount;
        const expect_nav = std.mem.eql(u8, profile_name, "full-nav");
        var total_bytes: u64 = 0;
        for (0..pages) |i| {
            const html = try r.read(try r.fmt("{s}/dist/page-{d}.html", .{ base, i }));
            defer r.a.free(html);
            total_bytes += html.len;
            for ([_][]const u8{ "<table", "<pre", "Shared field note", "href=", "Benchmark revision:" }) |needle| {
                if (std.mem.indexOf(u8, html, needle) == null) return error.IncompleteOutput;
            }
            if (expect_nav and std.mem.indexOf(u8, html, "<nav>") == null) return error.IncompleteOutput;
        }
        return total_bytes;
    }
    fn verifyIncrementalAgainstClean(r: *Runner, base: []const u8, pages: usize, checked_pages: []const usize, marker: []const u8) !void {
        for (checked_pages) |page_idx| {
            const html = try r.read(try r.fmt("{s}/dist/page-{d}.html", .{ base, page_idx }));
            defer r.a.free(html);
            if (std.mem.indexOf(u8, html, marker) == null) return error.StaleIncrementalOutput;
        }
        const reference = try r.path(base, "reference-dist");
        const ref_args = try r.argv(base, false, false, false);
        // --html-dir is at argv[3]; replace only its value.
        ref_args[4] = reference;
        _ = try r.command(ref_args);
        for (0..pages) |i| {
            const expected = try r.read(try r.fmt("{s}/page-{d}.html", .{ reference, i }));
            defer r.a.free(expected);
            const actual = try r.read(try r.fmt("{s}/dist/page-{d}.html", .{ base, i }));
            defer r.a.free(actual);
            if (!std.mem.eql(u8, expected, actual)) return error.IncrementalDiffersFromClean;
        }
        try cwd().deleteTree(r.io, reference);
    }
    fn event(r: *Runner, log: []const u8, name: []const u8) !?WatchEvent {
        const text = try r.read(log);
        defer r.a.free(text);
        var lines = std.mem.splitScalar(u8, text, '\n');
        var first = true;
        var found: ?WatchEvent = null;
        while (lines.next()) |line| {
            // A concurrently appended final record may be incomplete.
            if (line.len == 0 or line[line.len - 1] != '}') continue;
            const parsed = try std.json.parseFromSlice(WatchEvent, r.a, line, .{ .allocate = .alloc_always, .ignore_unknown_fields = true });
            defer parsed.deinit();
            const value = parsed.value;
            if (first) {
                if (!std.mem.eql(u8, value.event, "hello") or value.watch_events_schema != 1) return error.UnsupportedWatchSchema;
                first = false;
            }
            if (value.changed) |paths| for (paths) |path_value| {
                if (!std.mem.startsWith(u8, path_value, "page-") or !std.mem.endsWith(u8, path_value, ".md") or std.mem.indexOfScalar(u8, path_value, '/') != null) return error.UnexpectedWatchInput;
            };
            if (std.mem.eql(u8, value.event, "build-failed") or std.mem.eql(u8, value.event, "watch-error")) return error.WatchFailed;
            if (std.mem.eql(u8, value.event, name)) found = .{ .event = name, .watch_events_schema = value.watch_events_schema, .url = if (value.url) |url| try r.a.dupe(u8, url) else null };
        }
        return found;
    }
    fn awaitEvent(r: *Runner, log: []const u8, name: []const u8) !WatchEvent {
        const start = Io.Clock.awake.now(r.io);
        while (start.untilNow(r.io, .awake).nanoseconds < 30 * std.time.ns_per_s) {
            if (try r.event(log, name)) |value| return value;
            try Io.sleep(r.io, .fromMilliseconds(20), .awake);
        }
        return error.WatchTimeout;
    }
    fn watch(r: *Runner, base: []const u8, profile_name: []const u8, pages: usize) !void {
        try cwd().createDirPath(r.io, try r.path(base, ".boris-cache"));
        const log_path = try r.path(base, ".boris-cache/watch.ndjson");
        const log = try cwd().createFile(r.io, log_path, .{});
        defer log.close(r.io);
        var child = try std.process.spawn(r.io, .{ .argv = try r.argv(base, false, true, false), .stdin = .ignore, .stdout = .ignore, .stderr = .{ .file = log } });
        defer child.kill(r.io);
        _ = try r.awaitEvent(log_path, "hello");
        _ = try r.awaitEvent(log_path, "watcher-started");
        const served = try r.awaitEvent(log_path, "serve-started");
        const leaf_idx = pages - 1;
        const url = try r.fmt("{s}page-{d}.html", .{ (served.url orelse return error.MissingServeUrl), leaf_idx });
        for (0..r.options.runs + r.options.warmup) |iteration| {
            const marker = try r.fmt("watch-revision-{d}", .{iteration});
            const start = Io.Clock.awake.now(r.io);
            try r.page(base, leaf_idx, pages, marker);
            var ttfb: ?f64 = null;
            while (start.untilNow(r.io, .awake).nanoseconds < 30 * std.time.ns_per_s) {
                _ = try r.event(log_path, "hello");
                const response = try r.command(&.{ "curl", "--noproxy", "*", "--silent", "--show-error", "--fail", "--max-time", "2", "--write-out", "\n%{time_starttransfer}", url });
                defer r.a.free(response);
                const split = std.mem.lastIndexOfScalar(u8, response, '\n') orelse return error.InvalidHttpProbe;
                if (std.mem.indexOf(u8, response[0..split], marker) != null) {
                    ttfb = (try std.fmt.parseFloat(f64, response[split + 1 ..])) * 1000;
                    break;
                }
                try Io.sleep(r.io, .fromMilliseconds(20), .awake);
            }
            if (ttfb == null) return error.FreshResponseTimeout;
            try r.samples.append(r.a, .{ .profile = profile_name, .pages = pages, .iteration = iteration, .warmup = iteration < r.options.warmup, .scenario = "watch-edit", .wall_ms = ms(start.untilNow(r.io, .awake).nanoseconds), .request_ttfb_ms = ttfb });
        }
        _ = try r.checkOutput(base, pages, profile_name);
    }
    fn corpusDigest(r: *Runner, base: []const u8, pages: usize) ![]const u8 {
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        for (0..pages) |i| {
            const text = try r.read(try r.fmt("{s}/content/page-{d}.md", .{ base, i }));
            hash.update(text);
            r.a.free(text);
        }
        const inc = try r.read(try r.path(base, "content/includes/shared.md"));
        hash.update(inc);
        r.a.free(inc);
        const layout = try r.read(try r.path(base, "layouts/main.html"));
        hash.update(layout);
        r.a.free(layout);
        return r.fmt("{x}", .{hash.finalResult()});
    }
    fn powerShell(r: *Runner, script: []const u8) ![]const u8 {
        return r.command(&.{ "powershell.exe", "-NoProfile", "-Command", script });
    }
    fn recordedAtUtc(r: *Runner) ![]const u8 {
        if (builtin.os.tag == .windows) return r.powerShell("[DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')");
        return r.command(&.{ "date", "-u", "+%Y-%m-%dT%H:%M:%SZ" });
    }
    fn osDescription(r: *Runner) ![]const u8 {
        if (builtin.os.tag == .windows) return r.powerShell("[System.Environment]::OSVersion.VersionString + '; arch=' + $env:PROCESSOR_ARCHITECTURE");
        return r.command(&.{ "uname", "-a" });
    }
    fn readProcFile(r: *Runner, p: []const u8) ![]const u8 {
        var file = try cwd().openFile(r.io, p, .{});
        defer file.close(r.io);
        var reader_buf: [8192]u8 = undefined;
        var reader = file.readerStreaming(r.io, &reader_buf);
        var out: std.ArrayList(u8) = .empty;
        var chunk: [4096]u8 = undefined;
        while (out.items.len < 1024 * 1024) {
            const n = reader.interface.readSliceShort(&chunk) catch break;
            if (n == 0) break;
            try out.appendSlice(r.a, chunk[0..n]);
        }
        return out.toOwnedSlice(r.a);
    }
    fn cpuDescription(r: *Runner) ![]const u8 {
        if (builtin.os.tag == .macos) return r.command(&.{ "sysctl", "-n", "machdep.cpu.brand_string" });
        if (builtin.os.tag == .windows) return r.powerShell("(Get-CimInstance Win32_Processor | Select-Object -First 1 -ExpandProperty Name)");
        const raw = r.readProcFile("/proc/cpuinfo") catch return "unknown (linux)";
        defer r.a.free(raw);
        if (extractProcField(raw, &.{ "model name", "Model Name", "Hardware", "Processor" })) |val| {
            return r.a.dupe(u8, val);
        }
        return "unknown (linux)";
    }
    fn ramDescription(r: *Runner) ![]const u8 {
        if (builtin.os.tag == .macos) return r.command(&.{ "sysctl", "-n", "hw.memsize" });
        if (builtin.os.tag == .windows) return r.powerShell("(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory");
        const raw = r.readProcFile("/proc/meminfo") catch return "unknown (linux)";
        defer r.a.free(raw);
        if (extractProcField(raw, &.{"MemTotal"})) |val| {
            return r.a.dupe(u8, val);
        }
        return "unknown (linux)";
    }
    fn windowsLoadDescription(r: *Runner) ![]const u8 {
        const uptime = try r.powerShell("$u=(Get-Date)-(Get-CimInstance Win32_OperatingSystem).LastBootUpTime; 'uptime_seconds=' + [math]::Round($u.TotalSeconds,0)");
        const counters_script =
            \\$ErrorActionPreference = 'Stop'
            \\# Resolve stable counter IDs through the active locale instead of embedding English names.
            \\$entries = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Perflib\CurrentLanguage').Counter
            \\function Get-LocalizedCounterName($id) {
            \\  for ($i = 0; ($i + 1) -lt $entries.Count; $i += 2) {
            \\    if ([int]$entries[$i] -eq $id) { return $entries[$i + 1] }
            \\  }
            \\  throw "performance counter id $id not found"
            \\}
            \\$processor = Get-LocalizedCounterName 238
            \\$cpu_name = Get-LocalizedCounterName 6
            \\$system = Get-LocalizedCounterName 2
            \\$queue_name = Get-LocalizedCounterName 44
            \\$cpu_path = '\{0}(_Total)\{1}' -f $processor, $cpu_name
            \\$queue_path = '\{0}\{1}' -f $system, $queue_name
            \\$cpu = (Get-Counter $cpu_path).CounterSamples[0].CookedValue
            \\$queue = (Get-Counter $queue_path).CounterSamples[0].CookedValue
            \\'cpu_percent=' + $cpu.ToString('0.00', [cultureinfo]::InvariantCulture) + '; processor_queue_length=' + $queue.ToString('0.00', [cultureinfo]::InvariantCulture)
        ;
        const unavailable = try r.fmt("{s}; cpu_percent=unavailable; processor_queue_length=unavailable; load_error=performance_counter_capture_failed", .{uptime});
        const counters = r.powerShell(counters_script) catch |err| switch (err) {
            error.CommandFailed => return unavailable,
            else => return err,
        };
        if (counters.len == 0) return unavailable;
        return r.fmt("{s}; {s}", .{ uptime, counters });
    }
    fn loadDescription(r: *Runner) ![]const u8 {
        if (builtin.os.tag == .windows) return r.windowsLoadDescription();
        return r.command(&.{"uptime"});
    }
    fn resolveTargets(r: *Runner) ![]const CorpusTarget {
        if (r.options.corpus_spec) |spec| return parseCorpusSpec(r.a, spec);
        const defaults = [_]usize{ 50, 500, 2000 };
        const sizes: []const usize = if (r.options.pages) |*p| p[0..1] else &defaults;
        const parent_only = [_][]const u8{"parent"};
        const full_nav_only = [_][]const u8{"full-nav"};
        const both_profiles = [_][]const u8{ "parent", "full-nav" };
        const profiles: []const []const u8 = if (std.mem.eql(u8, r.options.profile, "both"))
            &both_profiles
        else if (std.mem.eql(u8, r.options.profile, "full-nav"))
            &full_nav_only
        else
            &parent_only;
        var targets: std.ArrayList(CorpusTarget) = .empty;
        for (profiles) |profile_name| {
            for (sizes) |pages| {
                try targets.append(r.a, .{ .profile = profile_name, .pages = pages });
            }
        }
        return targets.toOwnedSlice(r.a);
    }
    fn run(r: *Runner) !bool {
        // Validate any requested baseline before creating output or compiling Boris.
        var preloaded_baseline: ?std.json.Parsed(gate.Baseline) = null;
        defer if (preloaded_baseline) |b| b.deinit();
        if (r.options.check_baseline) |baseline_path| {
            const baseline_bytes = try r.read(baseline_path);
            preloaded_baseline = try gate.parseBaseline(r.a, baseline_bytes);
        }
        const targets = try r.resolveTargets();

        // Exclusive creation: never overwrite an earlier report or another run.
        try cwd().createDir(r.io, r.options.out, .default_dir);
        try r.write(try r.path(r.options.out, "INCOMPLETE"), "Run has not completed. Logs are retained on failure.\n");
        const environment = .{
            .recorded_at_utc = try r.recordedAtUtc(),
            .os = try r.osDescription(),
            .cpu = try r.cpuDescription(),
            .ram = try r.ramDescription(),
            .logical_cpus = try std.Thread.getCpuCount(),
            .load_before = try r.loadDescription(),
            .zig = try r.command(&.{ "zig", "version" }),
            .commit = try r.command(&.{ "git", "rev-parse", "HEAD" }),
            .git_status = try r.command(&.{ "git", "status", "--porcelain" }),
            .optimization = r.options.optimize,
            .jobs = r.options.jobs,
            .profile = if (r.options.corpus_spec) |spec| spec else r.options.profile,
        };
        try r.json(try r.path(r.options.out, "environment.json"), environment);
        try r.write(try r.path(r.options.out, "source.diff"), try r.command(&.{ "git", "diff", "HEAD", "--", ".", ":(exclude)tools/benchmark" }));
        // Build the measured executable ourselves so optimization is evidence, not a label.
        _ = try r.command(&.{ "zig", "build", try r.fmt("-Doptimize={s}", .{r.options.optimize}) });
        r.boris_path = try r.fmt("./{s}/boris{s}", .{ r.options.out, exe_suffix });
        try cwd().copyFile(try r.fmt("zig-out/bin/boris{s}", .{exe_suffix}), cwd(), r.boris_path, r.io, .{ .replace = false });
        const version = try r.command(&.{ r.boris_path, "--version" });
        var binary_hash: [32]u8 = undefined;
        const binary = try r.read(r.boris_path);
        std.crypto.hash.sha2.Sha256.hash(binary, &binary_hash, .{});
        r.a.free(binary);
        var corpora: std.ArrayList(struct { profile: []const u8, pages: usize, sha256: []const u8 }) = .empty;

        for (targets) |target| {
            const profile_name = target.profile;
            const pages = target.pages;
            std.debug.print("benchmark: profile={s} pages={d}\n", .{ profile_name, pages });
            const base = try r.fmt("{s}/corpus-{s}-{d}", .{ r.options.out, profile_name, pages });
            try r.generate(base, pages, profile_name);
            try corpora.append(r.a, .{ .profile = profile_name, .pages = pages, .sha256 = try r.corpusDigest(base, pages) });
            const leaf_idx = pages - 1;
            const cascade_idx = pages - 2;
            for (0..r.options.runs + r.options.warmup) |iteration| {
                const dist = try r.path(base, "dist");
                if (iteration != 0) {
                    try cwd().deleteTree(r.io, dist);
                    try r.page(base, leaf_idx, pages, "baseline");
                    try r.page(base, cascade_idx, pages, "baseline");
                    try r.writeInclude(base, "baseline");
                }
                try r.build(base, profile_name, pages, iteration, "cold", false);
                // Seed the incremental manifest outside the timed samples.
                _ = try r.command(try r.argv(base, true, false, false));

                // True unreferenced leaf edit: no incoming links or children.
                const leaf_marker = try r.fmt("leaf-revision-{d}", .{iteration});
                try r.page(base, leaf_idx, pages, leaf_marker);
                try r.build(base, profile_name, pages, iteration, "incremental-leaf", true);
                try r.verifyIncrementalAgainstClean(base, pages, &.{leaf_idx}, leaf_marker);

                // Worst-case wiki-link ring cascade: final node of the 0..(N-2) ring.
                const cascade_marker = try r.fmt("cascade-revision-{d}", .{iteration});
                try r.page(base, cascade_idx, pages, cascade_marker);
                try r.build(base, profile_name, pages, iteration, "incremental-cascade", true);
                try r.verifyIncrementalAgainstClean(base, pages, &.{cascade_idx}, cascade_marker);

                // Shared include broad invalidation: all pages include includes/shared.md.
                const include_marker = try r.fmt("include-revision-{d}", .{iteration});
                try r.writeInclude(base, include_marker);
                try r.build(base, profile_name, pages, iteration, "incremental-include", true);
                try r.verifyIncrementalAgainstClean(base, pages, &.{ 0, leaf_idx }, include_marker);
            }
            if (!r.options.skip_watch) try r.watch(base, profile_name, pages);
        }

        var summaries: std.ArrayList(Summary) = .empty;
        for (targets) |target| for (all_scenarios) |scenario| {
            for (all_metrics) |metric| {
                var values: std.ArrayList(f64) = .empty;
                for (r.samples.items) |s| {
                    if (s.warmup or s.pages != target.pages or !std.mem.eql(u8, s.profile, target.profile) or !std.mem.eql(u8, s.scenario, scenario)) continue;
                    if (sampleMetric(s, metric)) |v| try values.append(r.a, v);
                }
                if (values.items.len == 0) continue;
                std.mem.sort(f64, values.items, {}, std.sort.asc(f64));
                const n = values.items.len;
                const median = if (n % 2 == 0) (values.items[n / 2 - 1] + values.items[n / 2]) / 2 else values.items[n / 2];
                try summaries.append(r.a, .{ .profile = target.profile, .pages = target.pages, .scenario = scenario, .metric = metric, .n = n, .median = median, .min = values.items[0], .max = values.items[n - 1] });
            }
        };
        const report_path = try r.path(r.options.out, "report.json");
        try r.json(report_path, .{
            .schema_version = 2,
            .purpose = if (r.options.check_baseline != null) "ReleaseFast regression gate run" else "Harness validation; no comparative performance claim",
            .environment = environment,
            .boris_version = version,
            .binary_sha256 = try r.fmt("{x}", .{binary_hash}),
            .corpus_version = 2,
            .corpora = corpora.items,
            .runs = r.options.runs,
            .warmup = r.options.warmup,
            .load_after = try r.loadDescription(),
            .samples = r.samples.items,
            .summaries = summaries.items,
        });
        try cwd().deleteFile(r.io, try r.path(r.options.out, "INCOMPLETE"));
        std.debug.print("benchmark: report at {s}\n", .{report_path});

        if (preloaded_baseline) |b| {
            const report_bytes = try r.read(report_path);
            const parsed_report = try gate.parseReport(r.a, report_bytes);
            defer parsed_report.deinit();
            const verdict = try gate.evaluateGate(r.a, b.value, parsed_report.value, .{
                .ratio_factor_override = r.options.ratio_factor,
                .scaling_factor_override = r.options.scaling_factor,
            });
            const verdict_path = try r.path(r.options.out, "gate-result.json");
            try r.json(verdict_path, verdict);
            const formatted = try gate.formatVerdict(r.a, verdict);
            std.debug.print("{s}", .{formatted});
            std.debug.print("benchmark-gate: verdict written to {s}\n", .{verdict_path});
            return verdict.ok;
        }
        return true;
    }
};
fn parseTimings(a: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(TimingsReport) {
    const parsed = std.json.parseFromSlice(TimingsReport, a, bytes, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
    }) catch return error.InvalidTimingsReport;
    errdefer parsed.deinit();
    if (!std.mem.eql(u8, parsed.value.format, "boris-timings") or
        !std.mem.eql(u8, parsed.value.schemaVersion, "1"))
    {
        return error.UnsupportedTimingsSchema;
    }
    return parsed;
}
fn verifyScenarioTimings(scenario: []const u8, pages: usize, report: TimingsReport) !void {
    const total: u64 = @intCast(pages);
    if (std.mem.eql(u8, scenario, "cold")) {
        if (report.phases.dependency_expand != null) return error.UnexpectedDependencyExpandPhase;
        if (report.counters.dirty_pages != total or report.counters.cached_page_skips != 0) return error.UnexpectedDirtyPageCount;
        return;
    }
    if (report.phases.dependency_expand == null) return error.MissingDependencyExpandPhase;
    if (std.mem.eql(u8, scenario, "incremental-leaf")) {
        if (report.counters.dirty_pages != 1 or report.counters.cached_page_skips != total - 1) return error.UnexpectedDirtyPageCount;
        return;
    }
    if (std.mem.eql(u8, scenario, "incremental-cascade") or std.mem.eql(u8, scenario, "incremental-include")) {
        if (report.counters.dirty_pages != total or report.counters.cached_page_skips != 0) return error.UnexpectedDirtyPageCount;
        return;
    }
}
fn sampleMetric(s: Sample, metric: []const u8) ?f64 {
    if (std.mem.eql(u8, metric, "wall_ms")) return s.wall_ms;
    if (std.mem.eql(u8, metric, "peak_rss_bytes")) return if (s.peak_rss_bytes) |v| @floatFromInt(v) else null;
    if (std.mem.eql(u8, metric, "request_ttfb_ms")) return s.request_ttfb_ms;
    if (std.mem.eql(u8, metric, "timings_total_ms")) return s.timings_total_ms;
    if (std.mem.eql(u8, metric, "scan_ms")) return s.scan_ms;
    if (std.mem.eql(u8, metric, "parse_ms")) return s.parse_ms;
    if (std.mem.eql(u8, metric, "graph_validate_ms")) return s.graph_validate_ms;
    if (std.mem.eql(u8, metric, "dependency_resolve_ms")) return s.dependency_resolve_ms;
    if (std.mem.eql(u8, metric, "fingerprint_ms")) return s.fingerprint_ms;
    if (std.mem.eql(u8, metric, "dependency_expand_ms")) return s.dependency_expand_ms;
    if (std.mem.eql(u8, metric, "render_ms")) return s.render_ms;
    if (std.mem.eql(u8, metric, "heading_harvest_ms")) return s.heading_harvest_ms;
    if (std.mem.eql(u8, metric, "search_ms")) return s.search_ms;
    if (std.mem.eql(u8, metric, "link_audit_ms")) return s.link_audit_ms;
    if (std.mem.eql(u8, metric, "inventory_ms")) return s.inventory_ms;
    if (std.mem.eql(u8, metric, "stage_commit_ms")) return s.stage_commit_ms;
    if (std.mem.eql(u8, metric, "evidence_state_ms")) return s.evidence_state_ms;
    if (std.mem.eql(u8, metric, "checks_ms")) return s.checks_ms;
    if (std.mem.eql(u8, metric, "claims_ms")) return s.claims_ms;
    if (std.mem.eql(u8, metric, "touches_ms")) return s.touches_ms;
    if (std.mem.eql(u8, metric, "proof_pack_ms")) return s.proof_pack_ms;
    if (std.mem.eql(u8, metric, "page_reads")) return optU64(s.page_reads);
    if (std.mem.eql(u8, metric, "include_reads")) return optU64(s.include_reads);
    if (std.mem.eql(u8, metric, "hash_bytes")) return optU64(s.hash_bytes);
    if (std.mem.eql(u8, metric, "link_resolutions")) return optU64(s.link_resolutions);
    if (std.mem.eql(u8, metric, "fast_path_hits")) return optU64(s.fast_path_hits);
    if (std.mem.eql(u8, metric, "dirty_pages")) return optU64(s.dirty_pages);
    if (std.mem.eql(u8, metric, "cached_page_skips")) return optU64(s.cached_page_skips);
    if (std.mem.eql(u8, metric, "output_reads")) return optU64(s.output_reads);
    if (std.mem.eql(u8, metric, "output_hashes")) return optU64(s.output_hashes);
    if (std.mem.eql(u8, metric, "committed_files")) return optU64(s.committed_files);
    if (std.mem.eql(u8, metric, "rendered_html_bytes")) return optU64(s.rendered_html_bytes);
    if (std.mem.eql(u8, metric, "staged_page_writes")) return optU64(s.staged_page_writes);
    if (std.mem.eql(u8, metric, "unchanged_page_reuses")) return optU64(s.unchanged_page_reuses);
    if (std.mem.eql(u8, metric, "stage_renames")) return optU64(s.stage_renames);
    return null;
}
fn optU64(v: ?u64) ?f64 {
    return if (v) |x| @floatFromInt(x) else null;
}
fn optMsU64(v: ?u64) ?f64 {
    return if (v) |ns| msU64(ns) else null;
}
fn success(term: std.process.Child.Term) bool {
    return switch (term) {
        .exited => |code| code == 0,
        else => false,
    };
}
fn ms(ns: i96) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}
fn msU64(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}
fn parsePositiveFloat(text: []const u8) !f64 {
    const v = std.fmt.parseFloat(f64, text) catch return error.InvalidFactor;
    if (!std.math.isFinite(v) or v <= 0.0) return error.InvalidFactor;
    return v;
}
fn parseCorpusSpec(a: std.mem.Allocator, spec: []const u8) ![]const CorpusTarget {
    if (spec.len == 0) return error.InvalidCorpusSpec;
    var targets: std.ArrayList(CorpusTarget) = .empty;
    errdefer targets.deinit(a);
    var entries = std.mem.splitScalar(u8, spec, ',');
    while (entries.next()) |entry| {
        if (entry.len == 0) return error.InvalidCorpusSpec;
        const colon = std.mem.indexOfScalar(u8, entry, ':') orelse return error.InvalidCorpusSpec;
        const profile_name = entry[0..colon];
        const pages_str = entry[colon + 1 ..];
        if (!std.mem.eql(u8, profile_name, "parent") and !std.mem.eql(u8, profile_name, "full-nav")) {
            return error.InvalidProfile;
        }
        const pages = std.fmt.parseInt(usize, pages_str, 10) catch return error.InvalidCount;
        if (pages < 2 or pages > 100_000) return error.InvalidCount;
        for (targets.items) |prev| {
            if (prev.pages == pages and std.mem.eql(u8, prev.profile, profile_name)) return error.DuplicateCorpusTarget;
        }
        try targets.append(a, .{ .profile = profile_name, .pages = pages });
    }
    if (targets.items.len == 0) return error.InvalidCorpusSpec;
    return targets.toOwnedSlice(a);
}
fn options(args: []const [:0]const u8) !Options {
    var result: Options = .{ .out = "" };
    var i: usize = 1;
    while (i < args.len) {
        const key = args[i];
        if (std.mem.eql(u8, key, "--skip-watch")) {
            result.skip_watch = true;
            i += 1;
            continue;
        }
        if (i + 1 >= args.len) return error.MissingValue;
        const value = args[i + 1];
        i += 2;
        if (std.mem.eql(u8, key, "--out"))
            result.out = value
        else if (std.mem.eql(u8, key, "--optimize"))
            result.optimize = value
        else if (std.mem.eql(u8, key, "--profile")) {
            result.profile = value;
            result.profile_explicit = true;
        } else if (std.mem.eql(u8, key, "--corpus"))
            result.corpus_spec = value
        else if (std.mem.eql(u8, key, "--check-baseline"))
            result.check_baseline = value
        else if (std.mem.eql(u8, key, "--ratio-factor"))
            result.ratio_factor = try parsePositiveFloat(value)
        else if (std.mem.eql(u8, key, "--scaling-factor"))
            result.scaling_factor = try parsePositiveFloat(value)
        else {
            const n = try std.fmt.parseInt(usize, value, 10);
            if (std.mem.eql(u8, key, "--runs")) result.runs = n else if (std.mem.eql(u8, key, "--warmup")) result.warmup = n else if (std.mem.eql(u8, key, "--jobs")) result.jobs = n else if (std.mem.eql(u8, key, "--pages")) result.pages = n else return error.UnknownOption;
        }
    }
    if (result.out.len == 0 or std.fs.path.isAbsolute(result.out) or std.mem.indexOf(u8, result.out, "..") != null) return error.RelativeOutputRequired;
    if (result.runs < 10 or result.runs > 1000 or result.warmup < 1 or result.warmup > 100 or result.jobs < 1 or result.jobs > 64 or (result.pages != null and (result.pages.? < 2 or result.pages.? > 100_000))) return error.InvalidCount;
    if (!std.mem.eql(u8, result.optimize, "ReleaseFast") and !std.mem.eql(u8, result.optimize, "ReleaseSafe") and !std.mem.eql(u8, result.optimize, "Debug")) return error.InvalidOptimization;
    if (!std.mem.eql(u8, result.profile, "parent") and !std.mem.eql(u8, result.profile, "full-nav") and !std.mem.eql(u8, result.profile, "both")) return error.InvalidProfile;
    if (result.corpus_spec != null and (result.pages != null or result.profile_explicit)) return error.ConflictingCorpusSelection;
    if (result.check_baseline == null and (result.ratio_factor != null or result.scaling_factor != null)) return error.FactorRequiresBaseline;
    if (result.check_baseline) |p| {
        if (p.len == 0) return error.InvalidBaselinePath;
    }
    return result;
}
fn parseCheckOptions(args: []const [:0]const u8) !CheckCliOptions {
    var report: []const u8 = "";
    var baseline: []const u8 = "";
    var out: ?[]const u8 = null;
    var ratio_factor: ?f64 = null;
    var scaling_factor: ?f64 = null;
    var i: usize = 2;
    while (i < args.len) : (i += 2) {
        if (i + 1 >= args.len) return error.MissingValue;
        const key = args[i];
        const value = args[i + 1];
        if (std.mem.eql(u8, key, "--report"))
            report = value
        else if (std.mem.eql(u8, key, "--baseline"))
            baseline = value
        else if (std.mem.eql(u8, key, "--out"))
            out = value
        else if (std.mem.eql(u8, key, "--ratio-factor"))
            ratio_factor = try parsePositiveFloat(value)
        else if (std.mem.eql(u8, key, "--scaling-factor"))
            scaling_factor = try parsePositiveFloat(value)
        else
            return error.UnknownOption;
    }
    if (report.len == 0 or baseline.len == 0) return error.MissingRequiredOption;
    if (out) |o| {
        if (o.len == 0) return error.MissingValue;
    }
    return .{
        .report = report,
        .baseline = baseline,
        .out = out,
        .ratio_factor = ratio_factor,
        .scaling_factor = scaling_factor,
    };
}
fn extractProcField(text: []const u8, keys: []const []const u8) ?[]const u8 {
    for (keys) |wanted| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            const key = std.mem.trim(u8, line[0..colon], " \t\r");
            if (!std.mem.eql(u8, key, wanted)) continue;
            const value = std.mem.trim(u8, line[colon + 1 ..], " \t\r");
            if (value.len > 0) return value;
        }
    }
    return null;
}
fn parseUpdateOptions(args: []const [:0]const u8) !UpdateCliOptions {
    var report: []const u8 = "";
    var baseline: []const u8 = "";
    var reason: []const u8 = "";
    var host_assumptions: ?[]const u8 = null;
    var keep_slower = false;
    var only_tighten = false;
    var allow_loosen = false;
    var allow_dirty = false;
    var i: usize = 2;
    while (i < args.len) {
        const key = args[i];
        if (std.mem.eql(u8, key, "--keep-slower")) {
            keep_slower = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, key, "--only-tighten")) {
            only_tighten = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, key, "--allow-loosen")) {
            allow_loosen = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, key, "--allow-dirty")) {
            allow_dirty = true;
            i += 1;
            continue;
        }
        if (i + 1 >= args.len) return error.MissingValue;
        const value = args[i + 1];
        i += 2;
        if (std.mem.eql(u8, key, "--report"))
            report = value
        else if (std.mem.eql(u8, key, "--baseline"))
            baseline = value
        else if (std.mem.eql(u8, key, "--reason"))
            reason = value
        else if (std.mem.eql(u8, key, "--host-assumptions"))
            host_assumptions = value
        else
            return error.UnknownOption;
    }
    if (report.len == 0 or baseline.len == 0 or std.mem.trim(u8, reason, " \t\r\n").len == 0) return error.MissingRequiredOption;
    const mode_count: u8 = @as(u8, @intFromBool(keep_slower)) +
        @as(u8, @intFromBool(only_tighten)) +
        @as(u8, @intFromBool(allow_loosen));
    if (mode_count > 1) return error.ConflictingUpdateModes;
    return .{
        .report = report,
        .baseline = baseline,
        .reason = reason,
        .host_assumptions = host_assumptions,
        .keep_slower = keep_slower,
        .only_tighten = only_tighten,
        .allow_loosen = allow_loosen,
        .allow_dirty = allow_dirty,
    };
}
fn ensureReportComplete(a: std.mem.Allocator, io: Io, report_path: []const u8) !void {
    const marker_path = if (std.fs.path.dirname(report_path)) |dir|
        try std.fmt.allocPrint(a, "{s}/INCOMPLETE", .{dir})
    else
        "INCOMPLETE";
    if (cwd().statFile(io, marker_path, .{})) |_| {
        return error.IncompleteBenchmarkReport;
    } else |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    }
}
fn runCheckCommand(a: std.mem.Allocator, io: Io, opts: CheckCliOptions) !bool {
    try ensureReportComplete(a, io, opts.report);
    const baseline_bytes = try cwd().readFileAlloc(io, opts.baseline, a, .limited(16 * 1024 * 1024));
    const parsed_baseline = try gate.parseBaseline(a, baseline_bytes);
    defer parsed_baseline.deinit();
    const report_bytes = try cwd().readFileAlloc(io, opts.report, a, .limited(64 * 1024 * 1024));
    const parsed_report = try gate.parseReport(a, report_bytes);
    defer parsed_report.deinit();

    const verdict = try gate.evaluateGate(a, parsed_baseline.value, parsed_report.value, .{
        .ratio_factor_override = opts.ratio_factor,
        .scaling_factor_override = opts.scaling_factor,
    });
    if (opts.out) |out_path| {
        const text = try std.json.Stringify.valueAlloc(a, verdict, .{ .whitespace = .indent_2 });
        try cwd().writeFile(io, .{ .sub_path = out_path, .data = text });
    }
    const formatted = try gate.formatVerdict(a, verdict);
    std.debug.print("{s}", .{formatted});
    return verdict.ok;
}
fn runUpdateBaselineCommand(a: std.mem.Allocator, io: Io, opts: UpdateCliOptions) !void {
    try ensureReportComplete(a, io, opts.report);
    const baseline_bytes = try cwd().readFileAlloc(io, opts.baseline, a, .limited(16 * 1024 * 1024));
    const parsed_baseline = try gate.parseBaseline(a, baseline_bytes);
    defer parsed_baseline.deinit();
    const report_bytes = try cwd().readFileAlloc(io, opts.report, a, .limited(64 * 1024 * 1024));
    const parsed_report = try gate.parseReport(a, report_bytes);
    defer parsed_report.deinit();

    const updated = try gate.updateBaselineFromReport(a, parsed_baseline.value, parsed_report.value, .{
        .reason = opts.reason,
        .host_assumptions_runner = opts.host_assumptions,
        .keep_slower = opts.keep_slower,
        .only_tighten = opts.only_tighten,
        .allow_loosen = opts.allow_loosen,
        .allow_dirty = opts.allow_dirty,
    });
    const tmp_path = try std.fmt.allocPrint(a, "{s}.tmp", .{opts.baseline});
    try cwd().writeFile(io, .{ .sub_path = tmp_path, .data = updated.json_bytes });
    try cwd().rename(tmp_path, cwd(), opts.baseline, io);
    std.debug.print("{s}baseline updated at {s}\n", .{ updated.diff_text, opts.baseline });
}
fn printUsage() void {
    std.debug.print(
        \\Usage (from repo root):
        \\  boris-benchmark --out NEW-RELATIVE-DIRECTORY [--runs 10] [--warmup 2] [--jobs 1]
        \\                  [--optimize ReleaseFast] [--pages N] [--profile parent|full-nav|both]
        \\                  [--corpus PROFILE:PAGES,...] [--skip-watch]
        \\                  [--check-baseline PATH] [--ratio-factor FLOAT] [--scaling-factor FLOAT]
        \\  boris-benchmark check --report REPORT.json --baseline BASELINE.json [--out VERDICT.json]
        \\                  [--ratio-factor FLOAT] [--scaling-factor FLOAT]
        \\  boris-benchmark update-baseline --report REPORT.json --baseline BASELINE.json --reason TEXT
        \\                  [--host-assumptions TEXT] [--only-tighten | --allow-loosen | --keep-slower] [--allow-dirty]
        \\Requires Zig, git, curl (for watch); Linux/macOS/Windows. Default sizes: 50, 500, 2000. Default profile: parent.
        \\
    , .{});
}
pub fn main(init: std.process.Init) u8 {
    const a = init.arena.allocator();
    const args = init.minimal.args.toSlice(a) catch |err| {
        std.debug.print("boris-benchmark: {s}\n", .{@errorName(err)});
        return 2;
    };
    if (args.len == 1 or (args.len == 2 and std.mem.eql(u8, args[1], "--help"))) {
        printUsage();
        return 0;
    }
    if (std.mem.eql(u8, args[1], "check")) {
        const check_opts = parseCheckOptions(args) catch |err| {
            std.debug.print("boris-benchmark check: {s}\n", .{@errorName(err)});
            printUsage();
            return 2;
        };
        const ok = runCheckCommand(a, init.io, check_opts) catch |err| {
            std.debug.print("boris-benchmark check: {s}\n", .{@errorName(err)});
            return 2;
        };
        return if (ok) 0 else 1;
    }
    if (std.mem.eql(u8, args[1], "update-baseline")) {
        const update_opts = parseUpdateOptions(args) catch |err| {
            std.debug.print("boris-benchmark update-baseline: {s}\n", .{@errorName(err)});
            printUsage();
            return 2;
        };
        runUpdateBaselineCommand(a, init.io, update_opts) catch |err| {
            if (err == error.BaselineLooseningRequiresOptIn) {
                std.debug.print("boris-benchmark update-baseline: {s} (pass --allow-loosen to accept slower values, --keep-slower to merge host classes, or --only-tighten to keep stricter limits)\n", .{@errorName(err)});
            } else {
                std.debug.print("boris-benchmark update-baseline: {s}\n", .{@errorName(err)});
            }
            return 2;
        };
        return 0;
    }
    if (builtin.os.tag != .linux and builtin.os.tag != .macos and builtin.os.tag != .windows) {
        std.debug.print("boris-benchmark: UnsupportedPlatform\n", .{});
        return 2;
    }
    const opts = options(args) catch |err| {
        std.debug.print("boris-benchmark: {s}\n", .{@errorName(err)});
        printUsage();
        return 2;
    };
    var runner: Runner = .{ .a = a, .io = init.io, .options = opts };
    const ok = runner.run() catch |err| {
        std.debug.print("boris-benchmark: {s}\n", .{@errorName(err)});
        return 1;
    };
    return if (ok) 0 else 1;
}

test {
    _ = gate;
}

test "benchmark rejects under-sampled runs, invalid profiles, and unsafe output paths" {
    try std.testing.expectError(error.InvalidCount, options(&.{ "bench", "--out", "report", "--runs", "9" }));
    try std.testing.expectError(error.InvalidCount, options(&.{ "bench", "--out", "report", "--warmup", "0" }));
    try std.testing.expectError(error.InvalidCount, options(&.{ "bench", "--out", "report", "--jobs", "65" }));
    try std.testing.expectError(error.InvalidCount, options(&.{ "bench", "--out", "report", "--pages", "0" }));
    try std.testing.expectError(error.InvalidCount, options(&.{ "bench", "--out", "report", "--pages", "1" }));
    const two_pages = try options(&.{ "bench", "--out", "report", "--pages", "2" });
    try std.testing.expectEqual(@as(?usize, 2), two_pages.pages);
    try std.testing.expectError(error.RelativeOutputRequired, options(&.{ "bench", "--out", "../report" }));
    try std.testing.expectError(error.InvalidOptimization, options(&.{ "bench", "--out", "report", "--optimize", "fast" }));
    try std.testing.expectError(error.InvalidProfile, options(&.{ "bench", "--out", "report", "--profile", "sidebar" }));
    const nav_opts = try options(&.{ "bench", "--out", "report", "--profile", "full-nav" });
    try std.testing.expectEqualStrings("full-nav", nav_opts.profile);
    const both_opts = try options(&.{ "bench", "--out", "report", "--profile", "both" });
    try std.testing.expectEqualStrings("both", both_opts.profile);
}

test "corpus spec, skip-watch, and gate subcommand options validate cleanly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const targets = try parseCorpusSpec(a, "parent:50,parent:500,full-nav:100");
    try std.testing.expectEqual(@as(usize, 3), targets.len);
    try std.testing.expectEqualStrings("parent", targets[0].profile);
    try std.testing.expectEqual(@as(usize, 50), targets[0].pages);
    try std.testing.expectEqualStrings("full-nav", targets[2].profile);
    try std.testing.expectEqual(@as(usize, 100), targets[2].pages);

    try std.testing.expectError(error.InvalidCorpusSpec, parseCorpusSpec(a, ""));
    try std.testing.expectError(error.InvalidCorpusSpec, parseCorpusSpec(a, "parent"));
    try std.testing.expectError(error.InvalidProfile, parseCorpusSpec(a, "sidebar:50"));
    try std.testing.expectError(error.InvalidCount, parseCorpusSpec(a, "parent:1"));
    try std.testing.expectError(error.DuplicateCorpusTarget, parseCorpusSpec(a, "parent:50,parent:50"));

    try std.testing.expectError(error.ConflictingCorpusSelection, options(&.{ "bench", "--out", "report", "--corpus", "parent:50", "--pages", "50" }));
    try std.testing.expectError(error.ConflictingCorpusSelection, options(&.{ "bench", "--out", "report", "--corpus", "parent:50", "--profile", "parent" }));
    try std.testing.expectError(error.FactorRequiresBaseline, options(&.{ "bench", "--out", "report", "--ratio-factor", "2.0" }));
    try std.testing.expectError(error.InvalidFactor, options(&.{ "bench", "--out", "report", "--check-baseline", "base.json", "--ratio-factor", "0" }));

    const gated = try options(&.{ "bench", "--out", "report", "--corpus", "parent:50,parent:500", "--skip-watch", "--check-baseline", "base.json", "--ratio-factor", "1.5" });
    try std.testing.expect(gated.skip_watch);
    try std.testing.expectEqualStrings("base.json", gated.check_baseline.?);
    try std.testing.expectEqual(@as(?f64, 1.5), gated.ratio_factor);

    try std.testing.expectError(error.MissingRequiredOption, parseCheckOptions(&.{ "bench", "check", "--report", "r.json" }));
    const chk = try parseCheckOptions(&.{ "bench", "check", "--report", "r.json", "--baseline", "b.json", "--out", "v.json", "--scaling-factor", "0.5" });
    try std.testing.expectEqualStrings("r.json", chk.report);
    try std.testing.expectEqualStrings("b.json", chk.baseline);
    try std.testing.expectEqualStrings("v.json", chk.out.?);
    try std.testing.expectEqual(@as(?f64, 0.5), chk.scaling_factor);

    try std.testing.expectError(error.MissingRequiredOption, parseUpdateOptions(&.{ "bench", "update-baseline", "--report", "r.json", "--baseline", "b.json" }));
    try std.testing.expectError(error.ConflictingUpdateModes, parseUpdateOptions(&.{ "bench", "update-baseline", "--report", "r.json", "--baseline", "b.json", "--reason", "refresh", "--keep-slower", "--only-tighten" }));
    try std.testing.expectError(error.ConflictingUpdateModes, parseUpdateOptions(&.{ "bench", "update-baseline", "--report", "r.json", "--baseline", "b.json", "--reason", "refresh", "--allow-loosen", "--only-tighten" }));
    try std.testing.expectError(error.ConflictingUpdateModes, parseUpdateOptions(&.{ "bench", "update-baseline", "--report", "r.json", "--baseline", "b.json", "--reason", "refresh", "--allow-loosen", "--keep-slower" }));
    const upd = try parseUpdateOptions(&.{ "bench", "update-baseline", "--report", "r.json", "--baseline", "b.json", "--reason", "refresh", "--keep-slower" });
    try std.testing.expect(upd.keep_slower);
    try std.testing.expect(!upd.only_tighten);
    try std.testing.expect(!upd.allow_loosen);
    const upd_loosen = try parseUpdateOptions(&.{ "bench", "update-baseline", "--report", "r.json", "--baseline", "b.json", "--reason", "re-anchor", "--allow-loosen" });
    try std.testing.expect(upd_loosen.allow_loosen);
    try std.testing.expect(!upd_loosen.keep_slower);

    const cpu_info = "processor\t: 0\nmodel name\t: AMD EPYC 7763 64-Core Processor\n";
    try std.testing.expectEqualStrings("AMD EPYC 7763 64-Core Processor", extractProcField(cpu_info, &.{ "model name", "Hardware" }).?);
    const mem_info = "MemTotal:       16384000 kB\nMemFree:        12000000 kB\n";
    try std.testing.expectEqualStrings("16384000 kB", extractProcField(mem_info, &.{"MemTotal"}).?);
}

test "check and update-baseline refuse directories containing an INCOMPLETE marker" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const report_path = try std.fmt.allocPrint(a, "{s}/report.json", .{dir});
    const incomplete_path = try std.fmt.allocPrint(a, "{s}/INCOMPLETE", .{dir});

    try cwd().writeFile(std.testing.io, .{ .sub_path = report_path, .data = "{}" });
    try ensureReportComplete(a, std.testing.io, report_path);
    try cwd().writeFile(std.testing.io, .{ .sub_path = incomplete_path, .data = "aborted\n" });
    try std.testing.expectError(error.IncompleteBenchmarkReport, ensureReportComplete(a, std.testing.io, report_path));
}

test "corpus bytes reproduce, profiles differ, and true leaf has no incoming wiki-links" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var r: Runner = .{ .a = arena.allocator(), .io = std.testing.io, .options = .{ .out = "unused" } };
    const left = try r.fmt(".zig-cache/tmp/{s}/left", .{tmp.sub_path});
    const right = try r.fmt(".zig-cache/tmp/{s}/right", .{tmp.sub_path});
    const nav = try r.fmt(".zig-cache/tmp/{s}/nav", .{tmp.sub_path});
    try r.generate(left, 50, "parent");
    try r.generate(right, 50, "parent");
    try r.generate(nav, 50, "full-nav");
    const original = try r.corpusDigest(left, 50);
    try std.testing.expectEqual(@as(usize, 64), original.len);
    try std.testing.expectEqualStrings(original, try r.corpusDigest(right, 50));
    try std.testing.expect(!std.mem.eql(u8, original, try r.corpusDigest(nav, 50)));

    // Verify true leaf (page-49) is never linked by any page, while cascade target (page-48) is linked by page-47.
    for (0..50) |i| {
        const text = try r.read(try r.fmt("{s}/content/page-{d}.md", .{ left, i }));
        try std.testing.expect(std.mem.indexOf(u8, text, "[[page-49]]") == null);
    }
    const pred = try r.read(try r.fmt("{s}/content/page-47.md", .{left}));
    try std.testing.expect(std.mem.indexOf(u8, pred, "[[page-48]]") != null);

    try r.page(right, 49, 50, "changed");
    try std.testing.expect(!std.mem.eql(u8, original, try r.corpusDigest(right, 50)));
}

test "timings verification enforces scenario dirty counts and dependency_expand attribution" {
    const gpa = std.testing.allocator;
    const leaf_json =
        \\{"format":"boris-timings","schemaVersion":"1","mode":"html","phases":{"fingerprint":100,"dependency_expand":25,"render":50},"counters":{"page_reads":101,"include_reads":1,"hash_bytes":1000,"link_resolutions":50,"fast_path_hits":49,"dirty_pages":1,"cached_page_skips":49,"output_reads":200,"output_hashes":100,"committed_files":5},"totalNs":1000}
    ;
    const leaf_parsed = try parseTimings(gpa, leaf_json);
    defer leaf_parsed.deinit();
    try verifyScenarioTimings("incremental-leaf", 50, leaf_parsed.value);
    try std.testing.expectError(error.UnexpectedDirtyPageCount, verifyScenarioTimings("incremental-cascade", 50, leaf_parsed.value));

    const cascade_json =
        \\{"format":"boris-timings","schemaVersion":"1","mode":"html","phases":{"fingerprint":100,"dependency_expand":80,"render":500,"stage_commit":42,"evidence_state":17},"counters":{"page_reads":150,"include_reads":1,"hash_bytes":1000,"link_resolutions":50,"fast_path_hits":49,"dirty_pages":50,"cached_page_skips":0,"output_reads":200,"output_hashes":100,"committed_files":5,"staged_page_writes":1,"unchanged_page_reuses":49,"stage_renames":9},"totalNs":1000}
    ;
    const cascade_parsed = try parseTimings(gpa, cascade_json);
    defer cascade_parsed.deinit();
    try verifyScenarioTimings("incremental-cascade", 50, cascade_parsed.value);
    try verifyScenarioTimings("incremental-include", 50, cascade_parsed.value);
    try std.testing.expectEqual(@as(?u64, 42), cascade_parsed.value.phases.stage_commit);
    try std.testing.expectEqual(@as(?u64, 17), cascade_parsed.value.phases.evidence_state);
    try std.testing.expectEqual(@as(u64, 1), cascade_parsed.value.counters.staged_page_writes);
    try std.testing.expectEqual(@as(u64, 49), cascade_parsed.value.counters.unchanged_page_reuses);
    try std.testing.expectEqual(@as(u64, 9), cascade_parsed.value.counters.stage_renames);
    try std.testing.expectError(error.UnexpectedDirtyPageCount, verifyScenarioTimings("incremental-leaf", 50, cascade_parsed.value));

    const missing_expand_json =
        \\{"format":"boris-timings","schemaVersion":"1","mode":"html","phases":{"fingerprint":100,"render":50},"counters":{"page_reads":101,"include_reads":1,"hash_bytes":1000,"link_resolutions":50,"fast_path_hits":49,"dirty_pages":1,"cached_page_skips":49,"output_reads":200,"output_hashes":100,"committed_files":5},"totalNs":1000}
    ;
    const missing_parsed = try parseTimings(gpa, missing_expand_json);
    defer missing_parsed.deinit();
    try std.testing.expectError(error.MissingDependencyExpandPhase, verifyScenarioTimings("incremental-leaf", 50, missing_parsed.value));
}

test "watch errors after a valid hello cannot become successful probes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var r: Runner = .{ .a = arena.allocator(), .io = std.testing.io, .options = .{ .out = "unused" } };
    const log = try r.fmt(".zig-cache/tmp/{s}/events.ndjson", .{tmp.sub_path});
    try r.write(log, "{\"event\":\"hello\",\"watch_events_schema\":1}\n{\"event\":\"build-failed\"}\n");
    try std.testing.expectError(error.WatchFailed, r.event(log, "hello"));
    try r.write(log, "{\"event\":\"hello\",\"watch_events_schema\":2}\n");
    try std.testing.expectError(error.UnsupportedWatchSchema, r.event(log, "hello"));
    try r.write(log, "{\"event\":\"hello\",\"watch_events_schema\":1}\n{\"event\":\"build-started\",\"changed\":[\"watch.ndjson\"]}\n");
    try std.testing.expectError(error.UnexpectedWatchInput, r.event(log, "hello"));
}
