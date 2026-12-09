//! Standalone benchmark runner. Not imported by Boris or its build gates.
const std = @import("std");
const builtin = @import("builtin");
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
    staged_page_writes: ?u64 = null,
    unchanged_page_reuses: ?u64 = null,
    stage_renames: ?u64 = null,
    fingerprint_ms: ?f64 = null,
    dependency_expand_ms: ?f64 = null,
    render_ms: ?f64 = null,
    stage_commit_ms: ?f64 = null,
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
    fingerprint: ?u64 = null,
    dependency_expand: ?u64 = null,
    render: ?u64 = null,
    stage_commit: ?u64 = null,
};
const TimingsCounters = struct {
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
};
const Options = struct {
    out: []const u8,
    runs: usize = 10,
    warmup: usize = 2,
    jobs: usize = 1,
    optimize: []const u8 = "ReleaseFast",
    pages: ?usize = null,
    profile: []const u8 = "parent",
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
    "fingerprint_ms",
    "dependency_expand_ms",
    "render_ms",
    "stage_commit_ms",
    "dirty_pages",
    "cached_page_skips",
    "output_reads",
    "output_hashes",
    "committed_files",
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
        if (!success(term)) return error.BuildFailed;
        const rss = child.resource_usage_statistics.getMaxRss() orelse return error.RssUnavailable;
        if (rss == 0) return error.RssUnavailable;
        const timings_bytes = try r.read(timings_path);
        defer r.a.free(timings_bytes);
        const parsed = try parseTimings(r.a, timings_bytes);
        defer parsed.deinit();
        try verifyScenarioTimings(scenario, pages, parsed.value);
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
            .staged_page_writes = counters.staged_page_writes,
            .unchanged_page_reuses = counters.unchanged_page_reuses,
            .stage_renames = counters.stage_renames,
            .fingerprint_ms = if (phases.fingerprint) |ns| msU64(ns) else null,
            .dependency_expand_ms = if (phases.dependency_expand) |ns| msU64(ns) else null,
            .render_ms = if (phases.render) |ns| msU64(ns) else null,
            .stage_commit_ms = if (phases.stage_commit) |ns| msU64(ns) else null,
        });
        try r.checkOutput(base, pages, profile_name);
    }
    fn checkOutput(r: *Runner, base: []const u8, pages: usize, profile_name: []const u8) !void {
        var dir = try cwd().openDir(r.io, try r.path(base, "dist"), .{ .iterate = true });
        defer dir.close(r.io);
        var it = dir.iterate();
        var count: usize = 0;
        while (try it.next(r.io)) |entry| {
            if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".html")) count += 1;
        }
        if (count != pages) return error.WrongPageCount;
        const expect_nav = std.mem.eql(u8, profile_name, "full-nav");
        for (0..pages) |i| {
            const html = try r.read(try r.fmt("{s}/dist/page-{d}.html", .{ base, i }));
            defer r.a.free(html);
            for ([_][]const u8{ "<table", "<pre", "Shared field note", "href=", "Benchmark revision:" }) |needle| {
                if (std.mem.indexOf(u8, html, needle) == null) return error.IncompleteOutput;
            }
            if (expect_nav and std.mem.indexOf(u8, html, "<nav>") == null) return error.IncompleteOutput;
        }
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
        try r.checkOutput(base, pages, profile_name);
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
    fn cpuDescription(r: *Runner) ![]const u8 {
        if (builtin.os.tag == .macos) return r.command(&.{ "sysctl", "-n", "machdep.cpu.brand_string" });
        if (builtin.os.tag == .windows) return r.powerShell("(Get-CimInstance Win32_Processor | Select-Object -First 1 -ExpandProperty Name)");
        return r.read("/proc/cpuinfo");
    }
    fn ramDescription(r: *Runner) ![]const u8 {
        if (builtin.os.tag == .macos) return r.command(&.{ "sysctl", "-n", "hw.memsize" });
        if (builtin.os.tag == .windows) return r.powerShell("(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory");
        return r.read("/proc/meminfo");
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
    fn run(r: *Runner) !void {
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
            .profile = r.options.profile,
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

        for (profiles) |profile_name| {
            for (sizes) |pages| {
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
                try r.watch(base, profile_name, pages);
            }
        }

        var summaries: std.ArrayList(Summary) = .empty;
        for (profiles) |profile_name| for (sizes) |pages| for (all_scenarios) |scenario| {
            for (all_metrics) |metric| {
                var values: std.ArrayList(f64) = .empty;
                for (r.samples.items) |s| {
                    if (s.warmup or s.pages != pages or !std.mem.eql(u8, s.profile, profile_name) or !std.mem.eql(u8, s.scenario, scenario)) continue;
                    if (sampleMetric(s, metric)) |v| try values.append(r.a, v);
                }
                if (values.items.len == 0) continue;
                std.mem.sort(f64, values.items, {}, std.sort.asc(f64));
                const n = values.items.len;
                const median = if (n % 2 == 0) (values.items[n / 2 - 1] + values.items[n / 2]) / 2 else values.items[n / 2];
                try summaries.append(r.a, .{ .profile = profile_name, .pages = pages, .scenario = scenario, .metric = metric, .n = n, .median = median, .min = values.items[0], .max = values.items[n - 1] });
            }
        };
        try r.json(try r.path(r.options.out, "report.json"), .{
            .schema_version = 2,
            .purpose = "Harness validation; no comparative performance claim",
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
        std.debug.print("benchmark: report at {s}/report.json\n", .{r.options.out});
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
    if (std.mem.eql(u8, metric, "fingerprint_ms")) return s.fingerprint_ms;
    if (std.mem.eql(u8, metric, "dependency_expand_ms")) return s.dependency_expand_ms;
    if (std.mem.eql(u8, metric, "render_ms")) return s.render_ms;
    if (std.mem.eql(u8, metric, "stage_commit_ms")) return s.stage_commit_ms;
    if (std.mem.eql(u8, metric, "dirty_pages")) return if (s.dirty_pages) |v| @floatFromInt(v) else null;
    if (std.mem.eql(u8, metric, "cached_page_skips")) return if (s.cached_page_skips) |v| @floatFromInt(v) else null;
    if (std.mem.eql(u8, metric, "output_reads")) return if (s.output_reads) |v| @floatFromInt(v) else null;
    if (std.mem.eql(u8, metric, "output_hashes")) return if (s.output_hashes) |v| @floatFromInt(v) else null;
    if (std.mem.eql(u8, metric, "committed_files")) return if (s.committed_files) |v| @floatFromInt(v) else null;
    if (std.mem.eql(u8, metric, "staged_page_writes")) return if (s.staged_page_writes) |v| @floatFromInt(v) else null;
    if (std.mem.eql(u8, metric, "unchanged_page_reuses")) return if (s.unchanged_page_reuses) |v| @floatFromInt(v) else null;
    if (std.mem.eql(u8, metric, "stage_renames")) return if (s.stage_renames) |v| @floatFromInt(v) else null;
    return null;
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
fn options(args: []const [:0]const u8) !Options {
    var result: Options = .{ .out = "" };
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        if (i + 1 >= args.len) return error.MissingValue;
        const key = args[i];
        const value = args[i + 1];
        if (std.mem.eql(u8, key, "--out"))
            result.out = value
        else if (std.mem.eql(u8, key, "--optimize"))
            result.optimize = value
        else if (std.mem.eql(u8, key, "--profile"))
            result.profile = value
        else {
            const n = try std.fmt.parseInt(usize, value, 10);
            if (std.mem.eql(u8, key, "--runs")) result.runs = n else if (std.mem.eql(u8, key, "--warmup")) result.warmup = n else if (std.mem.eql(u8, key, "--jobs")) result.jobs = n else if (std.mem.eql(u8, key, "--pages")) result.pages = n else return error.UnknownOption;
        }
    }
    if (result.out.len == 0 or std.fs.path.isAbsolute(result.out) or std.mem.indexOf(u8, result.out, "..") != null) return error.RelativeOutputRequired;
    if (result.runs < 10 or result.runs > 1000 or result.warmup < 1 or result.warmup > 100 or result.jobs < 1 or result.jobs > 64 or (result.pages != null and (result.pages.? < 2 or result.pages.? > 100_000))) return error.InvalidCount;
    if (!std.mem.eql(u8, result.optimize, "ReleaseFast") and !std.mem.eql(u8, result.optimize, "ReleaseSafe") and !std.mem.eql(u8, result.optimize, "Debug")) return error.InvalidOptimization;
    if (!std.mem.eql(u8, result.profile, "parent") and !std.mem.eql(u8, result.profile, "full-nav") and !std.mem.eql(u8, result.profile, "both")) return error.InvalidProfile;
    return result;
}
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len == 1 or (args.len == 2 and std.mem.eql(u8, args[1], "--help"))) {
        std.debug.print("Usage (from repo root): boris-benchmark --out NEW-RELATIVE-DIRECTORY [--runs 10] [--warmup 2] [--jobs 1] [--optimize ReleaseFast] [--pages N] [--profile parent|full-nav|both]\nRequires Zig, git, curl; Linux/macOS/Windows. Default sizes: 50, 500, 2000. Default profile: parent.\n", .{});
        return;
    }
    if (builtin.os.tag != .linux and builtin.os.tag != .macos and builtin.os.tag != .windows) return error.UnsupportedPlatform;
    var runner: Runner = .{ .a = a, .io = init.io, .options = try options(args) };
    try runner.run();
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
        \\{"format":"boris-timings","schemaVersion":"1","mode":"html","phases":{"fingerprint":100,"dependency_expand":80,"render":500,"stage_commit":42},"counters":{"page_reads":150,"include_reads":1,"hash_bytes":1000,"link_resolutions":50,"fast_path_hits":49,"dirty_pages":50,"cached_page_skips":0,"output_reads":200,"output_hashes":100,"committed_files":5,"staged_page_writes":1,"unchanged_page_reuses":49,"stage_renames":9},"totalNs":1000}
    ;
    const cascade_parsed = try parseTimings(gpa, cascade_json);
    defer cascade_parsed.deinit();
    try verifyScenarioTimings("incremental-cascade", 50, cascade_parsed.value);
    try verifyScenarioTimings("incremental-include", 50, cascade_parsed.value);
    try std.testing.expectEqual(@as(?u64, 42), cascade_parsed.value.phases.stage_commit);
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
