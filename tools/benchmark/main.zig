//! Standalone benchmark runner. Not imported by Boris or its build gates.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const exe_suffix = if (builtin.os.tag == .windows) ".exe" else "";
fn cwd() Io.Dir {
    return Io.Dir.cwd();
}
const Sample = struct {
    pages: usize,
    iteration: usize,
    warmup: bool,
    scenario: []const u8,
    wall_ms: f64,
    peak_rss_bytes: ?usize = null,
    request_ttfb_ms: ?f64 = null,
};
const Summary = struct { pages: usize, scenario: []const u8, metric: []const u8, n: usize, median: f64, min: f64, max: f64 };
const WatchEvent = struct { event: []const u8, watch_events_schema: ?u64 = null, url: ?[]const u8 = null, changed: ?[]const []const u8 = null };
const Options = struct { out: []const u8, runs: usize = 10, warmup: usize = 2, jobs: usize = 1, optimize: []const u8 = "ReleaseFast", pages: ?usize = null };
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
    fn generate(r: *Runner, base: []const u8, pages: usize) !void {
        try cwd().createDirPath(r.io, try r.path(base, "content/includes"));
        try cwd().createDirPath(r.io, try r.path(base, "layouts"));
        try r.write(try r.path(base, "layouts/main.html"), "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>{{title}}</title></head><body><main>{{content}}</main><footer>{{parent}}</footer></body></html>\n");
        try r.write(try r.path(base, "content/includes/shared.md"), "Shared field note: measure the complete publication, including validation and assembly.\n");
        for (0..pages) |i| try r.page(base, i, pages, "baseline");
    }
    fn page(r: *Runner, base: []const u8, i: usize, pages: usize, marker: []const u8) !void {
        const parent = if (i == 0) "" else "parent: page-0\n";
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
        , .{ i, i, parent, i, (i + 1) % pages, pages, marker });
        try r.write(try r.fmt("{s}/content/page-{d}.md.tmp", .{ base, i }), text);
        try cwd().rename(try r.fmt("{s}/content/page-{d}.md.tmp", .{ base, i }), cwd(), try r.fmt("{s}/content/page-{d}.md", .{ base, i }), r.io);
    }
    fn argv(r: *Runner, base: []const u8, incremental: bool, is_watch: bool) ![][]const u8 {
        var args: std.ArrayList([]const u8) = .empty;
        try args.appendSlice(r.a, &.{ r.boris_path, "--input", try r.path(base, "content"), "--html-dir", try r.path(base, "dist"), "--html-layout", try r.path(base, "layouts/main.html"), "--jobs", try r.fmt("{d}", .{r.options.jobs}) });
        if (incremental) try args.append(r.a, "--incremental");
        if (is_watch) try args.appendSlice(r.a, &.{ "--watch", "--watch-json", "--serve", "--port", "0" }) else try args.append(r.a, "--quiet");
        return args.toOwnedSlice(r.a);
    }
    fn build(r: *Runner, base: []const u8, pages: usize, iteration: usize, scenario: []const u8, incremental: bool) !void {
        const log = try cwd().createFile(r.io, try r.fmt("{s}/{s}-{d}.log", .{ base, scenario, iteration }), .{});
        defer log.close(r.io);
        const args = try r.argv(base, incremental, false);
        const start = Io.Clock.awake.now(r.io);
        var child = try std.process.spawn(r.io, .{ .argv = args, .stdin = .ignore, .stdout = .{ .file = log }, .stderr = .{ .file = log }, .request_resource_usage_statistics = true });
        const term = try child.wait(r.io);
        const elapsed = ms(start.untilNow(r.io, .awake).nanoseconds);
        if (!success(term)) return error.BuildFailed;
        const rss = child.resource_usage_statistics.getMaxRss() orelse return error.RssUnavailable;
        if (rss == 0) return error.RssUnavailable;
        try r.samples.append(r.a, .{ .pages = pages, .iteration = iteration, .warmup = iteration < r.options.warmup, .scenario = scenario, .wall_ms = elapsed, .peak_rss_bytes = rss });
        try r.checkOutput(base, pages);
    }
    fn checkOutput(r: *Runner, base: []const u8, pages: usize) !void {
        var dir = try cwd().openDir(r.io, try r.path(base, "dist"), .{ .iterate = true });
        defer dir.close(r.io);
        var it = dir.iterate();
        var count: usize = 0;
        while (try it.next(r.io)) |entry| {
            if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".html")) count += 1;
        }
        if (count != pages) return error.WrongPageCount;
        for (0..pages) |i| {
            const html = try r.read(try r.fmt("{s}/dist/page-{d}.html", .{ base, i }));
            defer r.a.free(html);
            for ([_][]const u8{ "<table", "<pre", "Shared field note", "href=", "Benchmark revision:" }) |needle| {
                if (std.mem.indexOf(u8, html, needle) == null) return error.IncompleteOutput;
            }
        }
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
    fn watch(r: *Runner, base: []const u8, pages: usize) !void {
        try cwd().createDirPath(r.io, try r.path(base, ".boris-cache"));
        const log_path = try r.path(base, ".boris-cache/watch.ndjson");
        const log = try cwd().createFile(r.io, log_path, .{});
        defer log.close(r.io);
        var child = try std.process.spawn(r.io, .{ .argv = try r.argv(base, false, true), .stdin = .ignore, .stdout = .ignore, .stderr = .{ .file = log } });
        defer child.kill(r.io);
        _ = try r.awaitEvent(log_path, "hello");
        _ = try r.awaitEvent(log_path, "watcher-started");
        const served = try r.awaitEvent(log_path, "serve-started");
        const url = try r.fmt("{s}page-{d}.html", .{ (served.url orelse return error.MissingServeUrl), pages - 1 });
        for (0..r.options.runs + r.options.warmup) |iteration| {
            const marker = try r.fmt("watch-revision-{d}", .{iteration});
            const start = Io.Clock.awake.now(r.io);
            try r.page(base, pages - 1, pages, marker);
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
            try r.samples.append(r.a, .{ .pages = pages, .iteration = iteration, .warmup = iteration < r.options.warmup, .scenario = "watch-edit", .wall_ms = ms(start.untilNow(r.io, .awake).nanoseconds), .request_ttfb_ms = ttfb });
        }
        try r.checkOutput(base, pages);
    }
    fn corpusDigest(r: *Runner, base: []const u8, pages: usize) ![]const u8 {
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        for (0..pages) |i| {
            const text = try r.read(try r.fmt("{s}/content/page-{d}.md", .{ base, i }));
            hash.update(text);
            r.a.free(text);
        }
        hash.update(try r.read(try r.path(base, "content/includes/shared.md")));
        hash.update(try r.read(try r.path(base, "layouts/main.html")));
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
        var corpora: std.ArrayList(struct { pages: usize, sha256: []const u8 }) = .empty;
        const defaults = [_]usize{ 50, 500, 2000 };
        const sizes: []const usize = if (r.options.pages) |*p| p[0..1] else &defaults;
        for (sizes) |pages| {
            std.debug.print("benchmark: {d} pages\n", .{pages});
            const base = try r.fmt("{s}/corpus-{d}", .{ r.options.out, pages });
            try r.generate(base, pages);
            try corpora.append(r.a, .{ .pages = pages, .sha256 = try r.corpusDigest(base, pages) });
            for (0..r.options.runs + r.options.warmup) |iteration| {
                const dist = try r.path(base, "dist");
                if (iteration != 0) try cwd().deleteTree(r.io, dist);
                try r.build(base, pages, iteration, "cold", false);
                // Seed the incremental manifest outside the timed sample.
                _ = try r.command(try r.argv(base, true, false));
                const marker = try r.fmt("incremental-revision-{d}", .{iteration});
                try r.page(base, pages - 1, pages, marker);
                try r.build(base, pages, iteration, "incremental-edit", true);
                const html = try r.read(try r.fmt("{s}/dist/page-{d}.html", .{ base, pages - 1 }));
                defer r.a.free(html);
                if (std.mem.indexOf(u8, html, marker) == null) return error.StaleIncrementalOutput;
                const reference = try r.path(base, "reference-dist");
                const ref_args = try r.argv(base, false, false);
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
            try r.watch(base, pages);
        }
        var summaries: std.ArrayList(Summary) = .empty;
        for (sizes) |pages| for ([_][]const u8{ "cold", "incremental-edit", "watch-edit" }) |scenario| {
            for ([_][]const u8{ "wall_ms", "peak_rss_bytes", "request_ttfb_ms" }) |metric| {
                var values: std.ArrayList(f64) = .empty;
                for (r.samples.items) |s| {
                    if (s.warmup or s.pages != pages or !std.mem.eql(u8, s.scenario, scenario)) continue;
                    const value: ?f64 = if (std.mem.eql(u8, metric, "wall_ms")) s.wall_ms else if (std.mem.eql(u8, metric, "peak_rss_bytes")) (if (s.peak_rss_bytes) |rss| @floatFromInt(rss) else null) else s.request_ttfb_ms;
                    if (value) |v| try values.append(r.a, v);
                }
                if (values.items.len == 0) continue;
                std.mem.sort(f64, values.items, {}, std.sort.asc(f64));
                const n = values.items.len;
                const median = if (n % 2 == 0) (values.items[n / 2 - 1] + values.items[n / 2]) / 2 else values.items[n / 2];
                try summaries.append(r.a, .{ .pages = pages, .scenario = scenario, .metric = metric, .n = n, .median = median, .min = values.items[0], .max = values.items[n - 1] });
            }
        };
        try r.json(try r.path(r.options.out, "report.json"), .{ .schema_version = 1, .purpose = "Harness validation; no comparative performance claim", .environment = environment, .boris_version = version, .binary_sha256 = try r.fmt("{x}", .{binary_hash}), .corpus_version = 1, .corpora = corpora.items, .runs = r.options.runs, .warmup = r.options.warmup, .load_after = try r.loadDescription(), .samples = r.samples.items, .summaries = summaries.items });
        try cwd().deleteFile(r.io, try r.path(r.options.out, "INCOMPLETE"));
        std.debug.print("benchmark: report at {s}/report.json\n", .{r.options.out});
    }
};
fn success(term: std.process.Child.Term) bool {
    return switch (term) {
        .exited => |code| code == 0,
        else => false,
    };
}
fn ms(ns: i96) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}
fn options(args: []const [:0]const u8) !Options {
    var result: Options = .{ .out = "" };
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        if (i + 1 >= args.len) return error.MissingValue;
        const key = args[i];
        const value = args[i + 1];
        if (std.mem.eql(u8, key, "--out")) result.out = value else if (std.mem.eql(u8, key, "--optimize")) result.optimize = value else {
            const n = try std.fmt.parseInt(usize, value, 10);
            if (std.mem.eql(u8, key, "--runs")) result.runs = n else if (std.mem.eql(u8, key, "--warmup")) result.warmup = n else if (std.mem.eql(u8, key, "--jobs")) result.jobs = n else if (std.mem.eql(u8, key, "--pages")) result.pages = n else return error.UnknownOption;
        }
    }
    if (result.out.len == 0 or std.fs.path.isAbsolute(result.out) or std.mem.indexOf(u8, result.out, "..") != null) return error.RelativeOutputRequired;
    if (result.runs < 10 or result.runs > 1000 or result.warmup < 1 or result.warmup > 100 or result.jobs < 1 or result.jobs > 64 or (result.pages != null and (result.pages.? < 2 or result.pages.? > 100_000))) return error.InvalidCount;
    if (!std.mem.eql(u8, result.optimize, "ReleaseFast") and !std.mem.eql(u8, result.optimize, "ReleaseSafe") and !std.mem.eql(u8, result.optimize, "Debug")) return error.InvalidOptimization;
    return result;
}
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len == 1 or (args.len == 2 and std.mem.eql(u8, args[1], "--help"))) {
        std.debug.print("Usage (from repo root): boris-benchmark --out NEW-RELATIVE-DIRECTORY [--runs 10] [--warmup 2] [--jobs 1] [--optimize ReleaseFast] [--pages N]\nRequires Zig, git, curl; Linux/macOS/Windows. Default sizes: 50, 500, 2000.\n", .{});
        return;
    }
    if (builtin.os.tag != .linux and builtin.os.tag != .macos and builtin.os.tag != .windows) return error.UnsupportedPlatform;
    var runner: Runner = .{ .a = a, .io = init.io, .options = try options(args) };
    try runner.run();
}

test "benchmark rejects under-sampled runs and unsafe output paths" {
    try std.testing.expectError(error.InvalidCount, options(&.{ "bench", "--out", "report", "--runs", "9" }));
    try std.testing.expectError(error.InvalidCount, options(&.{ "bench", "--out", "report", "--warmup", "0" }));
    try std.testing.expectError(error.InvalidCount, options(&.{ "bench", "--out", "report", "--jobs", "65" }));
    try std.testing.expectError(error.RelativeOutputRequired, options(&.{ "bench", "--out", "../report" }));
    try std.testing.expectError(error.InvalidOptimization, options(&.{ "bench", "--out", "report", "--optimize", "fast" }));
}

test "corpus bytes reproduce and revisions change the digest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var r: Runner = .{ .a = arena.allocator(), .io = std.testing.io, .options = .{ .out = "unused" } };
    const left = try r.fmt(".zig-cache/tmp/{s}/left", .{tmp.sub_path});
    const right = try r.fmt(".zig-cache/tmp/{s}/right", .{tmp.sub_path});
    try r.generate(left, 50);
    try r.generate(right, 50);
    const original = try r.corpusDigest(left, 50);
    try std.testing.expectEqual(@as(usize, 64), original.len);
    try std.testing.expectEqualStrings(original, try r.corpusDigest(right, 50));
    try r.page(right, 49, 50, "changed");
    try std.testing.expect(!std.mem.eql(u8, original, try r.corpusDigest(right, 50)));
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
