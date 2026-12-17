//! Real-compiler preview origin: verify profile output with `boris plan`,
//! build incrementally, then serve the committed `dist/` bytes unchanged on
//! a second loopback origin.
//!
//! The compiler's own local preview (`boris watch --serve`) now overlaps this
//! path on serve-and-reload; the reconciliation — delegate, or record why this
//! origin's token/Host/traversal posture is worth a second server — is recorded
//! as open work in `docs/contracts/editor-host.md` §8.

const std = @import("std");
const Io = std.Io;
const http = std.http;
const net = std.Io.net;
const file_api = @import("file_api.zig");
const project = @import("project.zig");

pub const Phase = enum { idle, running, success, failed, stale };

pub const StaleReason = enum { earlier_build, failed_rebuild };

const RouteManifest = struct {
    format_version: []const u8,
    entries: []struct { source_path: []const u8, output_path: []const u8, entity_id: []const u8 },
};

pub const Manager = struct {
    project_root: []const u8,
    boris_path: []const u8,
    port: u16,
    phase: Phase,
    stale_reason: ?StaleReason = null,
    generation: u64 = 0,
    exit_code: ?u8 = null,
    used_stderr_fallback: bool = false,
    message: [1024]u8 = undefined,
    message_len: usize = 0,
    routes: ?std.json.Parsed(RouteManifest) = null,

    pub fn clearRoutes(self: *Manager) void {
        if (self.routes) |routes| routes.deinit();
        self.routes = null;
    }

    pub fn init(io: Io, project_root: []const u8, boris_path: []const u8, port: u16) Manager {
        const existing = hasIndex(io, project_root);
        var result: Manager = .{
            .project_root = project_root,
            .boris_path = boris_path,
            .port = port,
            .phase = if (existing) .stale else .idle,
            .stale_reason = if (existing) .earlier_build else null,
        };
        result.setMessage(if (result.phase == .stale) "Showing existing preview output from an earlier build; rebuild to refresh." else "Preview has not been built yet.");
        return result;
    }

    pub fn invalidate(self: *Manager, message: []const u8) void {
        if (self.phase != .success) return;
        self.clearRoutes();
        self.phase = .stale;
        self.stale_reason = .earlier_build;
        self.exit_code = null;
        self.setMessage(message);
    }

    pub fn rebuild(self: *Manager, allocator: std.mem.Allocator, io: Io) void {
        self.clearRoutes();
        self.phase = .running;
        self.stale_reason = null;
        self.exit_code = null;
        self.used_stderr_fallback = false;
        self.setMessage("Boris incremental preview build is running.");
        self.build(allocator, io) catch |err| {
            self.phase = if (hasIndex(io, self.project_root)) .stale else .failed;
            self.stale_reason = if (self.phase == .stale) .failed_rebuild else null;
            self.setMessage(switch (err) {
                error.CompilerFailed => return, // run already captured the compiler diagnostic.
                error.InvalidPreviewPlan => "Could not verify the Boris publication plan for boris.json. Check the compiler version and rebuild preview.",
                error.NoPreviewTarget => "Editor preview only serves dist/. Set an HTML target's output to dist in boris.json and rebuild preview.",
                error.ProfileChanged => "boris.json changed or could not be read. Check the file and rebuild preview.",
                error.Timeout => "Boris preview build timed out; last valid output is stale.",
                else => "Boris preview process could not complete; last valid output is stale.",
            });
            return;
        };
        if (!hasIndex(io, self.project_root)) {
            self.clearRoutes();
            self.phase = .failed;
            self.setMessage("Boris reported a successful build but did not produce dist/index.html.");
            return;
        }
        self.phase = .success;
        self.generation += 1;
        self.setMessage("Preview is current from a successful Boris incremental build.");
    }

    fn build(self: *Manager, allocator: std.mem.Allocator, io: Io) !void {
        const discovered = project.discover(io, self.project_root) catch project.Discovery{
            .content = false,
            .default_layout = false,
            .publication_profile = false,
            .input_mode = .empty,
        };
        // Plan and build read the profile separately. Don't certify the result
        // if a concurrent edit changed which tree the compiler selected.
        if (discovered.publication_profile) {
            const before = try self.profileFingerprint(allocator, io);
            const plan = try self.run(allocator, io, &.{ self.boris_path, "plan", "--profile", "boris.json" });
            defer allocator.free(plan);
            const input = try previewInput(allocator, plan);
            defer allocator.free(input);

            allocator.free(try self.run(allocator, io, &.{ self.boris_path, "build", "--profile", "boris.json", "--incremental" }));
            const after = try self.profileFingerprint(allocator, io);
            if (!std.mem.eql(u8, &before, &after)) return error.ProfileChanged;
            self.routes = readRoutes(allocator, io, self.project_root, input) catch null;
            return;
        }
        const argv: []const []const u8 = if (discovered.input_mode == .cooklang)
            &.{ self.boris_path, "build", "--input", "content", "--incremental", "--html-dir", "dist", "--cooklang" }
        else
            &.{ self.boris_path, "build", "--input", "content", "--incremental", "--html-dir", "dist" };
        allocator.free(try self.run(allocator, io, argv));
        self.routes = readRoutes(allocator, io, self.project_root, "content") catch null;
    }

    fn profileFingerprint(self: *const Manager, allocator: std.mem.Allocator, io: Io) !file_api.Fingerprint {
        var profile = file_api.open(allocator, io, self.project_root, "boris.json") catch return error.ProfileChanged;
        defer profile.deinit(allocator);
        return profile.fingerprint;
    }

    fn run(self: *Manager, allocator: std.mem.Allocator, io: Io, argv: []const []const u8) ![]u8 {
        self.exit_code = null;
        const execution = try std.process.run(allocator, io, .{
            .argv = argv,
            .cwd = .{ .path = self.project_root },
            .stdout_limit = .limited(16 * 1024 * 1024),
            .stderr_limit = .limited(16 * 1024 * 1024),
            .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(120) } },
        });
        errdefer allocator.free(execution.stdout);
        defer allocator.free(execution.stderr);
        self.exit_code = exitCode(execution.term);
        if (self.exit_code == 0) return execution.stdout;
        self.used_stderr_fallback = true;
        self.setStderrSummary(execution.stderr);
        return error.CompilerFailed;
    }

    pub fn renderState(self: *const Manager, allocator: std.mem.Allocator, token: *const [32]u8, watch_active: bool) ![]u8 {
        const url = try std.fmt.allocPrint(allocator, "http://127.0.0.1:{d}/?token={s}", .{ self.port, token });
        defer allocator.free(url);
        return std.json.Stringify.valueAlloc(allocator, .{
            .phase = self.phase,
            .generation = self.generation,
            .exit_code = self.exit_code,
            .used_stderr_fallback = self.used_stderr_fallback,
            .message = self.message[0..self.message_len],
            .preview_url = url,
            .routes = if (self.routes) |routes| routes.value.entries else null,
            // Honest coexistence signal: while a managed watch daemon owns
            // the dist/ writer seat, rebuild requests are refused with
            // `watch_daemon_active` and the tree refreshes come from the
            // daemon's own cycles.
            .watch_active = watch_active,
            .stale_reason = self.stale_reason,
        }, .{});
    }

    fn setMessage(self: *Manager, value: []const u8) void {
        self.message_len = @min(value.len, self.message.len);
        @memcpy(self.message[0..self.message_len], value[0..self.message_len]);
    }

    fn setStderrSummary(self: *Manager, stderr: []const u8) void {
        var chosen: []const u8 = "Boris preview build failed; last valid output is stale.";
        var lines = std.mem.splitScalar(u8, stderr, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len > 0 and (std.mem.startsWith(u8, line, "error:") or std.mem.startsWith(u8, line, "warning:"))) chosen = line;
        }
        if (std.mem.indexOf(u8, chosen, self.project_root) != null) chosen = "Boris preview build failed; private path removed. Last valid output is stale.";
        self.message_len = @min(chosen.len, self.message.len);
        for (chosen[0..self.message_len], 0..) |byte, index| self.message[index] = if (byte < 0x20 and byte != '\t') ' ' else byte;
    }
};

fn previewInput(allocator: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    // Plan schemas 1-3 share this projection. Boris builds every HTML target,
    // not just the public one or the first one in canonical order.
    const Plan = struct {
        format: []const u8,
        schema_version: u8,
        input: []const u8,
        targets: []const struct { output: []const u8, projections: struct { html: bool } },
    };
    const plan = std.json.parseFromSlice(Plan, allocator, bytes, .{ .ignore_unknown_fields = true }) catch return error.InvalidPreviewPlan;
    defer plan.deinit();
    if (!std.mem.eql(u8, plan.value.format, "boris-publication-plan") or
        plan.value.schema_version < 1 or plan.value.schema_version > 3) return error.InvalidPreviewPlan;
    for (plan.value.targets) |target| {
        if (target.projections.html and std.mem.eql(u8, target.output, "dist")) return allocator.dupe(u8, plan.value.input);
    }
    return error.NoPreviewTarget;
}

// Snapshot only the mapping from this incremental build. Never consult a
// prior graph or infer a route from a filename when the compiler lacks it.
fn readRoutes(allocator: std.mem.Allocator, io: Io, project_root: []const u8, input: []const u8) !std.json.Parsed(RouteManifest) {
    var root = try Io.Dir.cwd().openDir(io, project_root, .{ .follow_symlinks = false });
    defer root.close(io);
    var dist = try root.openDir(io, "dist", .{ .follow_symlinks = false });
    defer dist.close(io);
    var cache = try dist.openDir(io, ".boris-cache", .{ .follow_symlinks = false });
    defer cache.close(io);
    var file = try cache.openFile(io, "manifest.json", .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(io);
    var reader = file.reader(io, &.{});
    const bytes = try reader.interface.allocRemaining(allocator, .limited(32 * 1024 * 1024));
    defer allocator.free(bytes);
    const parsed = try std.json.parseFromSlice(RouteManifest, allocator, bytes, .{ .allocate = .alloc_always, .ignore_unknown_fields = true });
    errdefer parsed.deinit();
    if (!std.mem.eql(u8, parsed.value.format_version, "boris-cache-v7-doclink-resolution")) return error.UnsupportedArtifact;
    for (parsed.value.entries) |*entry| {
        if (!safePath(entry.output_path) or !std.mem.endsWith(u8, entry.output_path, ".html") or
            std.mem.indexOfAny(u8, entry.output_path, "?#\r\n\t") != null) return error.InvalidPath;
        entry.source_path = try std.fmt.allocPrint(parsed.arena.allocator(), "{s}/{s}", .{ input, entry.source_path });
        try file_api.validatePath(entry.source_path);
    }
    return parsed;
}

const StaticContext = struct {
    io: Io,
    listener: net.Server,
    project_root: []const u8,
    token: [32]u8,
    port: u16,
};

pub fn startStatic(io: Io, project_root: []const u8, token: [32]u8) !u16 {
    const address = try net.IpAddress.parseIp4("127.0.0.1", 0);
    const listener = try address.listen(io, .{ .reuse_address = true });
    const port = listener.socket.address.getPort();
    const context = try std.heap.page_allocator.create(StaticContext);
    context.* = .{ .io = io, .listener = listener, .project_root = project_root, .token = token, .port = port };
    const thread = try std.Thread.spawn(.{}, staticLoop, .{context});
    thread.detach();
    return port;
}

fn staticLoop(context: *StaticContext) void {
    defer std.heap.page_allocator.destroy(context);
    defer context.listener.deinit(context.io);
    while (true) {
        var stream = context.listener.accept(context.io) catch return;
        handleStatic(context, stream) catch {};
        stream.close(context.io);
    }
}

fn handleStatic(context: *StaticContext, stream: net.Stream) !void {
    var send_buffer: [16 * 1024]u8 = undefined;
    var receive_buffer: [16 * 1024]u8 = undefined;
    var connection_reader = stream.reader(context.io, &receive_buffer);
    var connection_writer = stream.writer(context.io, &send_buffer);
    var server: http.Server = .init(&connection_reader.interface, &connection_writer.interface);
    var request = try server.receiveHead();
    if (request.head.method != .GET and request.head.method != .HEAD) return staticResponse(&request, .method_not_allowed, "Method not allowed", "text/plain", null);
    var host: ?[]const u8 = null;
    var cookie: ?[]const u8 = null;
    var origin: ?[]const u8 = null;
    var iterator = request.iterateHeaders();
    while (iterator.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "host")) host = header.value;
        if (std.ascii.eqlIgnoreCase(header.name, "cookie")) cookie = header.value;
        if (std.ascii.eqlIgnoreCase(header.name, "origin")) origin = header.value;
    }
    if (!validHost(host, context.port)) return staticResponse(&request, .forbidden, "Forbidden", "text/plain", null);
    if (!validOrigin(origin, context.port)) return staticResponse(&request, .forbidden, "Forbidden", "text/plain", null);
    const query_authorized = queryHasToken(request.head.target, &context.token);
    if (!query_authorized and !cookieHasToken(cookie, context.port, &context.token)) return staticResponse(&request, .forbidden, "Forbidden", "text/plain", null);
    const target = stripQuery(request.head.target);
    var decoded: [4096]u8 = undefined;
    const relative = previewPath(target, &decoded) orelse return staticResponse(&request, .bad_request, "Invalid path", "text/plain", null);
    var root = Io.Dir.cwd().openDir(context.io, context.project_root, .{ .follow_symlinks = false }) catch return staticResponse(&request, .service_unavailable, "Preview unavailable", "text/plain", null);
    defer root.close(context.io);
    var dist = root.openDir(context.io, "dist", .{ .follow_symlinks = false }) catch return staticResponse(&request, .not_found, "Not found", "text/plain", null);
    defer dist.close(context.io);
    const bytes = dist.readFileAlloc(context.io, relative, std.heap.smp_allocator, .limited(32 * 1024 * 1024)) catch return staticResponse(&request, .not_found, "Not found", "text/plain", null);
    defer std.heap.smp_allocator.free(bytes);
    var cookie_buffer: [96]u8 = undefined;
    const set_cookie = if (query_authorized) std.fmt.bufPrint(&cookie_buffer, "BorisPreview_{d}={s}; Path=/; HttpOnly; SameSite=Strict", .{ context.port, context.token }) catch null else null;
    return staticResponse(&request, .ok, bytes, contentType(relative), set_cookie);
}

fn staticResponse(request: *http.Server.Request, status: http.Status, body: []const u8, content_type: []const u8, set_cookie: ?[]const u8) !void {
    const base = [_]http.Header{
        .{ .name = "content-type", .value = content_type },
        .{ .name = "cache-control", .value = "no-store" },
        .{ .name = "x-content-type-options", .value = "nosniff" },
        .{ .name = "referrer-policy", .value = "no-referrer" },
    };
    var with_cookie: [5]http.Header = undefined;
    @memcpy(with_cookie[0..base.len], &base);
    if (set_cookie) |value| {
        with_cookie[base.len] = .{ .name = "set-cookie", .value = value };
        return request.respond(body, .{ .status = status, .keep_alive = false, .extra_headers = &with_cookie });
    }
    return request.respond(body, .{ .status = status, .keep_alive = false, .extra_headers = &base });
}

fn hasIndex(io: Io, project_root: []const u8) bool {
    var root = Io.Dir.cwd().openDir(io, project_root, .{ .follow_symlinks = false }) catch return false;
    defer root.close(io);
    var dist = root.openDir(io, "dist", .{ .follow_symlinks = false }) catch return false;
    defer dist.close(io);
    var file = dist.openFile(io, "index.html", .{ .allow_directory = false, .follow_symlinks = false }) catch return false;
    file.close(io);
    return true;
}

fn exitCode(term: std.process.Child.Term) ?u8 {
    return switch (term) {
        .exited => |code| code,
        else => null,
    };
}

fn stripQuery(target: []const u8) []const u8 {
    return target[0 .. std.mem.indexOfScalar(u8, target, '?') orelse target.len];
}

fn queryHasToken(target: []const u8, token: *const [32]u8) bool {
    const marker = "?token=";
    const start = std.mem.indexOf(u8, target, marker) orelse return false;
    const value = target[start + marker.len ..];
    const end = std.mem.indexOfScalar(u8, value, '&') orelse value.len;
    if (end != token.len) return false;
    return constantTimeToken(value[0..end], token);
}

fn cookieHasToken(cookie: ?[]const u8, port: u16, token: *const [32]u8) bool {
    const value = cookie orelse return false;
    var name_buffer: [48]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buffer, "BorisPreview_{d}=", .{port}) catch return false;
    var parts = std.mem.splitScalar(u8, value, ';');
    while (parts.next()) |raw| {
        const part = std.mem.trim(u8, raw, " \t");
        if (std.mem.startsWith(u8, part, name)) {
            const candidate = part[name.len..];
            if (candidate.len != token.len) return false;
            return constantTimeToken(candidate, token);
        }
    }
    return false;
}

fn constantTimeToken(candidate: []const u8, token: *const [32]u8) bool {
    if (candidate.len != token.len) return false;
    var difference: u8 = 0;
    for (candidate, token) |left, right| difference |= left ^ right;
    return difference == 0;
}

fn validHost(host_optional: ?[]const u8, port: u16) bool {
    const host = host_optional orelse return false;
    var a: [64]u8 = undefined;
    var b: [64]u8 = undefined;
    return std.ascii.eqlIgnoreCase(host, std.fmt.bufPrint(&a, "127.0.0.1:{d}", .{port}) catch return false) or std.ascii.eqlIgnoreCase(host, std.fmt.bufPrint(&b, "localhost:{d}", .{port}) catch return false);
}

fn validOrigin(origin_optional: ?[]const u8, port: u16) bool {
    const origin = origin_optional orelse return true;
    var a: [72]u8 = undefined;
    var b: [72]u8 = undefined;
    return std.ascii.eqlIgnoreCase(origin, std.fmt.bufPrint(&a, "http://127.0.0.1:{d}", .{port}) catch return false) or std.ascii.eqlIgnoreCase(origin, std.fmt.bufPrint(&b, "http://localhost:{d}", .{port}) catch return false);
}

// Accept UTF-8 and the punctuation browsers escape in URL pathnames.
// Separators, dots and other structural characters must remain literal.
fn previewPath(target: []const u8, buffer: []u8) ?[]const u8 {
    if (std.mem.eql(u8, target, "/")) return "index.html";
    if (!std.mem.startsWith(u8, target, "/")) return null;
    const path = target[1..];
    if (path.len > buffer.len) return null;
    for (path, 0..) |byte, i| {
        if (byte != '%') continue;
        if (path.len - i < 3) return null;
        var escaped: [1]u8 = undefined;
        _ = std.fmt.hexToBytes(&escaped, path[i + 1 ..][0..2]) catch return null;
        if (escaped[0] < 0x80 and std.mem.indexOfScalar(u8, "\"<>^`{}", escaped[0]) == null) return null;
    }
    const decoded = std.Uri.percentDecodeBackwards(buffer[0..path.len], path);
    return if (safePath(decoded) and std.unicode.utf8ValidateSlice(decoded)) decoded else null;
}

fn safePath(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or std.mem.indexOfAny(u8, path, "\\%\x00") != null) return false;
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    return true;
}

fn contentType(path: []const u8) []const u8 {
    if (std.mem.endsWith(u8, path, ".html")) return "text/html; charset=utf-8";
    if (std.mem.endsWith(u8, path, ".css")) return "text/css; charset=utf-8";
    if (std.mem.endsWith(u8, path, ".js")) return "text/javascript; charset=utf-8";
    if (std.mem.endsWith(u8, path, ".svg")) return "image/svg+xml";
    if (std.mem.endsWith(u8, path, ".png")) return "image/png";
    return "application/octet-stream";
}

test "preview authorization and path guards are exact" {
    const token: [32]u8 = "0123456789abcdef0123456789abcdef".*;
    try std.testing.expect(queryHasToken("/?token=0123456789abcdef0123456789abcdef", &token));
    try std.testing.expect(!queryHasToken("/?token=0123456789abcdef0123456789abcdeg", &token));
    try std.testing.expect(cookieHasToken("x=1; BorisPreview_8123=0123456789abcdef0123456789abcdef", 8123, &token));
    try std.testing.expect(safePath("guides/start.html"));
    try std.testing.expect(!safePath("guides/../secret"));
    try std.testing.expect(!safePath("%2e%2e/secret"));
}

test "preview accepts browser-encoded page punctuation without decoding arbitrary ASCII" {
    var buffer: [128]u8 = undefined;
    const path = previewPath("/api/%7Bslug%7d/%22%3C%3E%5E%60.html", &buffer) orelse return error.InvalidPath;
    try std.testing.expectEqualStrings("api/{slug}/\"<>^`.html", path);
    for ([_][]const u8{ "/%2e", "/%2F", "/%5c", "/%25", "/%00", "/%41", "/%ff", "/%7", "/%ZZ" }) |invalid| {
        try std.testing.expect(previewPath(invalid, &buffer) == null);
    }
}

test "stale_reason names the earlier build at startup and the failed rebuild after one" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var temp = std.testing.tmpDir(.{});
    defer temp.cleanup();
    const root = try temp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(root);
    const missing_boris = try std.fs.path.join(allocator, &.{ root, "missing-boris" });
    defer allocator.free(missing_boris);

    const empty = Manager.init(io, root, missing_boris, 0);
    try std.testing.expectEqual(Phase.idle, empty.phase);
    try std.testing.expectEqual(@as(?StaleReason, null), empty.stale_reason);

    try temp.dir.createDirPath(io, "dist");
    try temp.dir.writeFile(io, .{ .sub_path = "dist/index.html", .data = "<!doctype html>" });
    var manager = Manager.init(io, root, missing_boris, 0);
    try std.testing.expectEqual(Phase.stale, manager.phase);
    try std.testing.expectEqual(@as(?StaleReason, .earlier_build), manager.stale_reason);
    try std.testing.expectEqual(@as(?u8, null), manager.exit_code);

    manager.rebuild(allocator, io);
    try std.testing.expectEqual(Phase.stale, manager.phase);
    try std.testing.expectEqual(@as(?StaleReason, .failed_rebuild), manager.stale_reason);

    try temp.dir.deleteTree(io, "dist");
    manager.rebuild(allocator, io);
    try std.testing.expectEqual(Phase.failed, manager.phase);
    try std.testing.expectEqual(@as(?StaleReason, null), manager.stale_reason);
}

test "preview state serializes stale_reason and null unless stale" {
    const allocator = std.testing.allocator;
    const token: [32]u8 = "0123456789abcdef0123456789abcdef".*;
    var manager: Manager = .{ .project_root = "", .boris_path = "boris", .port = 8123, .phase = .stale, .stale_reason = .earlier_build };
    inline for (.{
        .{ Phase.stale, @as(?StaleReason, .earlier_build), "\"stale_reason\":\"earlier_build\"" },
        .{ Phase.stale, @as(?StaleReason, .failed_rebuild), "\"stale_reason\":\"failed_rebuild\"" },
        .{ Phase.success, @as(?StaleReason, null), "\"stale_reason\":null" },
    }) |case| {
        manager.phase = case[0];
        manager.stale_reason = case[1];
        const bytes = try manager.renderState(allocator, &token, false);
        defer allocator.free(bytes);
        try std.testing.expect(std.mem.indexOf(u8, bytes, case[2]) != null);
    }
}
