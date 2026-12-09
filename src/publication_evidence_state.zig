//! Incremental publication-evidence reuse state (#728).
//!
//! When an incremental build commits a target whose committed artifact set is
//! byte-identical to the set the evidence chain last derived from, the four
//! deterministic evidence reports already on disk are exactly what a fresh
//! derivation would produce. This module records and re-verifies that fact:
//!
//! - `compiler_id` pins the derivation identity so an upgraded binary rejects
//!   stale evidence produced by a different compiler version;
//! - `artifacts_sha256` pins the exact committed inventory the reports describe;
//! - each report's recorded digest must still match the file on disk.
//!
//! Any mismatch, missing file, unknown format, or unusable target name falls
//! back to full derivation — reuse is an optimization, never an authority.

const std = @import("std");
const artifact_inventory = @import("artifact_inventory.zig");
const cache = @import("cache.zig");

const Io = std.Io;

pub const state_format = "boris-evidence-state-v1";
pub const state_dir_sub_path = ".boris-cache/evidence-state";
/// Evidence files are metadata-scale reports, not page payloads; refuse to
/// buffer anything larger so a hostile tree cannot balloon memory here.
const max_state_bytes: usize = 64 * 1024 * 1024;

/// The five derived evidence reports, in derivation order.
pub const report_paths = [_][]const u8{
    artifact_inventory.checks_output_path,
    artifact_inventory.claims_output_path,
    artifact_inventory.touches_output_path,
    artifact_inventory.proof_pack_output_path,
    artifact_inventory.proof_index_output_path,
};

pub const artifacts_path = artifact_inventory.output_path;

fn stateSubPath(gpa: std.mem.Allocator, target_name: []const u8) ?[]u8 {
    // Per-target state files; refuse names that could escape the directory.
    if (target_name.len == 0) return null;
    for (target_name) |c| {
        if (c == '/' or c == '\\' or c == 0) return null;
    }
    if (std.mem.eql(u8, target_name, ".") or std.mem.eql(u8, target_name, "..")) return null;
    return std.fmt.allocPrint(gpa, state_dir_sub_path ++ "/{s}.json", .{target_name}) catch null;
}

pub const CounterHooks = struct {
    output_reads: ?*u64 = null,
    output_hashes: ?*u64 = null,
};

fn sha256HexOfFile(io: Io, root: Io.Dir, sub_path: []const u8, hooks: CounterHooks) ?[64]u8 {
    var file = root.openFile(io, sub_path, .{}) catch return null;
    defer file.close(io);
    var reader_buffer: [64 * 1024]u8 = undefined;
    var chunk_buffer: [64 * 1024]u8 = undefined;
    var reader = file.reader(io, &reader_buffer);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var total: usize = 0;
    while (true) {
        const remaining_allowed = max_state_bytes - total;
        const want = chunk_buffer[0..@min(chunk_buffer.len, remaining_allowed + 1)];
        const n = reader.interface.readSliceShort(want) catch return null;
        if (n == 0) break;
        if (n > remaining_allowed) return null;
        hasher.update(want[0..n]);
        total += n;
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    if (hooks.output_reads) |c| c.* += 1;
    if (hooks.output_hashes) |c| c.* += 1;
    return cache.hexDigest(digest);
}

fn readFileBounded(io: Io, root: Io.Dir, sub_path: []const u8, gpa: std.mem.Allocator) ?[]u8 {
    const file = root.openFile(io, sub_path, .{}) catch return null;
    defer file.close(io);
    var reader = file.reader(io, &.{});
    return reader.interface.allocRemaining(gpa, .limited(max_state_bytes)) catch return null;
}

const ParsedState = struct {
    artifacts_hex: [64]u8,
    report_hex: [report_paths.len][64]u8,
};

fn jsonStr(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    return switch (obj.get(key) orelse return null) {
        .string => |s| s,
        else => null,
    };
}

/// Parse the recorded state for `target_name`; null when anything is off
/// (missing, corrupt, wrong format/target/report list, missing compiler_id,
/// or compiler_id mismatch).
fn loadState(
    io: Io,
    dist_dir: Io.Dir,
    gpa: std.mem.Allocator,
    target_name: []const u8,
    expected_compiler_id: []const u8,
    output_reads_counter: ?*u64,
) ?ParsedState {
    const sub = stateSubPath(gpa, target_name) orelse return null;
    defer gpa.free(sub);
    const bytes = readFileBounded(io, dist_dir, sub, gpa) orelse return null;
    if (output_reads_counter) |c| c.* += 1;
    defer gpa.free(bytes);

    const parsed = std.json.parseFromSlice(std.json.Value, gpa, bytes, .{
        .duplicate_field_behavior = .@"error",
        .max_value_len = 4096,
    }) catch return null;
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const format = jsonStr(obj, "format") orelse return null;
    if (!std.mem.eql(u8, format, state_format)) return null;
    const target = jsonStr(obj, "target") orelse return null;
    if (!std.mem.eql(u8, target, target_name)) return null;

    // compiler_id is required: absent state (e.g. pre-#735) falls back to
    // full derivation, which is the correct fail-closed behavior.
    const recorded_id = jsonStr(obj, "compiler_id") orelse return null;
    if (!std.mem.eql(u8, expected_compiler_id, recorded_id)) return null;

    var out: ParsedState = undefined;
    const artifacts = jsonStr(obj, "artifacts_sha256") orelse return null;
    if (artifacts.len != 64) return null;
    out.artifacts_hex = artifacts[0..64].*;

    const reports = switch (obj.get("reports") orelse return null) {
        .array => |a| a.items,
        else => return null,
    };
    if (reports.len != report_paths.len) return null;
    for (reports, 0..) |item, i| {
        const ro = switch (item) {
            .object => |o| o,
            else => return null,
        };
        const path = jsonStr(ro, "path") orelse return null;
        if (!std.mem.eql(u8, path, report_paths[i])) return null;
        const hex = jsonStr(ro, "sha256") orelse return null;
        if (hex.len != 64) return null;
        out.report_hex[i] = hex[0..64].*;
    }
    return out;
}

/// Decide whether the committed evidence on disk may be reused unchanged:
/// recorded state parses, the compiler identity matches (an upgraded binary
/// must not reuse stale evidence), the current artifacts.json digest matches
/// the one the reports were derived from, and every report file still hashes
/// to its recorded digest. Transient allocations come from `gpa`.
pub fn reuseValid(
    io: Io,
    dist_dir: Io.Dir,
    gpa: std.mem.Allocator,
    target_name: []const u8,
    current_compiler_id: []const u8,
) bool {
    return reuseValidCounted(io, dist_dir, gpa, target_name, current_compiler_id, .{});
}

pub fn reuseValidCounted(
    io: Io,
    dist_dir: Io.Dir,
    gpa: std.mem.Allocator,
    target_name: []const u8,
    current_compiler_id: []const u8,
    hooks: CounterHooks,
) bool {
    // loadState validates compiler_id match; absent or stale identity falls
    // back to full derivation (fail-closed).
    const state = loadState(io, dist_dir, gpa, target_name, current_compiler_id, hooks.output_reads) orelse return false;

    const current_artifacts = sha256HexOfFile(io, dist_dir, artifacts_path, hooks) orelse return false;
    if (!std.mem.eql(u8, &current_artifacts, &state.artifacts_hex)) return false;

    for (report_paths, 0..) |path, i| {
        const hex = sha256HexOfFile(io, dist_dir, path, hooks) orelse return false;
        if (!std.mem.eql(u8, &hex, &state.report_hex[i])) return false;
    }
    return true;
}

/// Record fresh state after a successful full derivation under an incremental
/// build. Best-effort: any failure leaves no usable state file, so the next
/// build simply re-derives.
pub fn record(
    io: Io,
    dist_dir: Io.Dir,
    gpa: std.mem.Allocator,
    target_name: []const u8,
    current_compiler_id: []const u8,
) void {
    recordCounted(io, dist_dir, gpa, target_name, current_compiler_id, .{});
}

pub fn recordCounted(
    io: Io,
    dist_dir: Io.Dir,
    gpa: std.mem.Allocator,
    target_name: []const u8,
    current_compiler_id: []const u8,
    hooks: CounterHooks,
) void {
    const sub = stateSubPath(gpa, target_name) orelse return;
    defer gpa.free(sub);

    const artifacts_hex = sha256HexOfFile(io, dist_dir, artifacts_path, hooks) orelse return;
    var report_hex: [report_paths.len][64]u8 = undefined;
    for (report_paths, 0..) |path, i| {
        report_hex[i] = sha256HexOfFile(io, dist_dir, path, hooks) orelse return;
    }

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    buf.appendSlice(gpa, "{\"format\":") catch return;
    appendJsonString(gpa, &buf, state_format) catch return;
    buf.appendSlice(gpa, ",\"compiler_id\":") catch return;
    appendJsonString(gpa, &buf, current_compiler_id) catch return;
    buf.appendSlice(gpa, ",\"target\":") catch return;
    appendJsonString(gpa, &buf, target_name) catch return;
    buf.appendSlice(gpa, ",\"artifacts_sha256\":") catch return;
    appendJsonString(gpa, &buf, &artifacts_hex) catch return;
    buf.appendSlice(gpa, ",\"reports\":[") catch return;
    for (report_paths, 0..) |path, i| {
        if (i > 0) buf.appendSlice(gpa, ",") catch return;
        buf.appendSlice(gpa, "{\"path\":") catch return;
        appendJsonString(gpa, &buf, path) catch return;
        buf.appendSlice(gpa, ",\"sha256\":") catch return;
        appendJsonString(gpa, &buf, &report_hex[i]) catch return;
        buf.appendSlice(gpa, "}") catch return;
    }
    buf.appendSlice(gpa, "]}\n") catch return;

    var atomic = dist_dir.createFileAtomic(io, sub, .{
        .replace = true,
        .make_path = true,
    }) catch return;
    defer atomic.deinit(io);
    var w_buf: [2048]u8 = undefined;
    var file_writer = atomic.file.writer(io, &w_buf);
    file_writer.interface.writeAll(buf.items) catch return;
    file_writer.flush() catch return;
    atomic.replace(io) catch {};
}

fn appendJsonString(gpa: std.mem.Allocator, buf: *std.ArrayList(u8), s: []const u8) !void {
    try buf.append(gpa, '"');
    for (s) |c| {
        switch (c) {
            '"' => try buf.appendSlice(gpa, "\\\""),
            '\\' => try buf.appendSlice(gpa, "\\\\"),
            '\n' => try buf.appendSlice(gpa, "\\n"),
            '\r' => try buf.appendSlice(gpa, "\\r"),
            '\t' => try buf.appendSlice(gpa, "\\t"),
            else => {
                if (c < 0x20) {
                    var esc: [6]u8 = undefined;
                    const text = std.fmt.bufPrint(&esc, "\\u{x:0>4}", .{c}) catch unreachable;
                    try buf.appendSlice(gpa, text);
                } else {
                    try buf.append(gpa, c);
                }
            },
        }
    }
    try buf.append(gpa, '"');
}

test "state sub-path rejects traversal and unusable targets" {
    const gpa = std.testing.allocator;
    const ok = stateSubPath(gpa, "default");
    try std.testing.expect(ok != null);
    if (ok) |p| gpa.free(p);
    try std.testing.expect(stateSubPath(gpa, "") == null);
    try std.testing.expect(stateSubPath(gpa, ".") == null);
    try std.testing.expect(stateSubPath(gpa, "..") == null);
    try std.testing.expect(stateSubPath(gpa, "a/b") == null);
    try std.testing.expect(stateSubPath(gpa, "a\\b") == null);
}

test "streaming reuse verification accepts matching reports and rejects same-size tampering" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "_boris/proof");
    try tmp.dir.writeFile(io, .{ .sub_path = artifacts_path, .data = "{\"artifacts\":[]}\n" });
    for (report_paths) |p| {
        try tmp.dir.writeFile(io, .{ .sub_path = p, .data = "report-payload-v1\n" });
    }

    var record_reads: u64 = 0;
    var record_hashes: u64 = 0;
    recordCounted(io, tmp.dir, gpa, "default", "boris/test", .{
        .output_reads = &record_reads,
        .output_hashes = &record_hashes,
    });
    try std.testing.expectEqual(@as(u64, 1 + report_paths.len), record_reads);
    try std.testing.expectEqual(@as(u64, 1 + report_paths.len), record_hashes);

    var reuse_reads: u64 = 0;
    var reuse_hashes: u64 = 0;
    try std.testing.expect(reuseValidCounted(io, tmp.dir, gpa, "default", "boris/test", .{
        .output_reads = &reuse_reads,
        .output_hashes = &reuse_hashes,
    }));
    try std.testing.expectEqual(@as(u64, 1 + 1 + report_paths.len), reuse_reads);
    try std.testing.expectEqual(@as(u64, 1 + report_paths.len), reuse_hashes);

    // Same-size tamper of the final report must still be caught and fail closed.
    try tmp.dir.writeFile(io, .{ .sub_path = report_paths[report_paths.len - 1], .data = "report-payload-v2\n" });
    try std.testing.expect(!reuseValidCounted(io, tmp.dir, gpa, "default", "boris/test", .{}));
}
