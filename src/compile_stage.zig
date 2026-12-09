const std = @import("std");
const Io = std.Io;
const target_mod = @import("target.zig");

/// Exact filesystem operation counts recorded during a staged tree commit.
pub const PublishStats = struct {
    committed_files: u64 = 0,
    renames: u64 = 0,
    cross_device_copies: u64 = 0,
    parent_dir_checks: u64 = 0,
};

pub const PublishOptions = struct {
    deferred_path: ?[]const u8 = null,
    stats: ?*PublishStats = null,
    /// Test-only fault injection: return `error.TestInjectedCommitFailure`
    /// immediately before publishing the matching target-relative path.
    test_fail_before_publish_path: ?[]const u8 = null,
};

pub const FreshPublishResult = enum {
    published,
    fallback_needed,
};

/// Publish all files under `stage_dir` into `final_dir` via same-parent rename.
pub fn ensureValidParentDirs(io: Io, final_dir: Io.Dir, parent_rel: []const u8) !void {
    return ensureValidParentDirsCounted(io, final_dir, parent_rel, null);
}

fn ensureValidParentDirsCounted(
    io: Io,
    final_dir: Io.Dir,
    parent_rel: []const u8,
    stats: ?*PublishStats,
) !void {
    if (parent_rel.len == 0 or std.mem.eql(u8, parent_rel, ".")) return;

    var start: usize = 0;
    while (start < parent_rel.len) {
        if (parent_rel[start] == '/' or parent_rel[start] == '\\') {
            start += 1;
            continue;
        }
        const slash = std.mem.indexOfAnyPos(u8, parent_rel, start, "/\\") orelse parent_rel.len;
        const progressive = parent_rel[0..slash];
        if (progressive.len > 0 and !std.mem.eql(u8, progressive, ".") and !std.mem.eql(u8, progressive, "..")) {
            if (stats) |s| s.parent_dir_checks += 1;
            if (final_dir.statFile(io, progressive, .{ .follow_symlinks = false })) |st| {
                if (st.kind == .sym_link or st.kind != .directory) {
                    return error.TargetOutputSymlink;
                }
            } else |err| switch (err) {
                error.FileNotFound => {
                    final_dir.createDir(io, progressive, .default_dir) catch |mk_err| switch (mk_err) {
                        error.PathAlreadyExists => {
                            const re_st = final_dir.statFile(io, progressive, .{ .follow_symlinks = false }) catch return mk_err;
                            if (re_st.kind == .sym_link or re_st.kind != .directory) {
                                return error.TargetOutputSymlink;
                            }
                        },
                        else => return mk_err,
                    };
                },
                else => return err,
            }
        }
        if (slash >= parent_rel.len) break;
        start = slash + 1;
    }
}

/// Validate and open one direct child directory under `parent_final_dir` with
/// no-follow semantics (H-03), creating it if absent. Rejects symlinks and
/// non-directory entries with `error.TargetOutputSymlink`.
fn openOrCreateValidatedChildDir(
    io: Io,
    parent_final_dir: Io.Dir,
    name: []const u8,
    stats: ?*PublishStats,
) !Io.Dir {
    if (stats) |s| s.parent_dir_checks += 1;
    if (parent_final_dir.statFile(io, name, .{ .follow_symlinks = false })) |st| {
        if (st.kind == .sym_link or st.kind != .directory) {
            return error.TargetOutputSymlink;
        }
    } else |err| switch (err) {
        error.FileNotFound => {
            parent_final_dir.createDir(io, name, .default_dir) catch |mk_err| switch (mk_err) {
                error.PathAlreadyExists => {
                    const re_st = parent_final_dir.statFile(io, name, .{ .follow_symlinks = false }) catch return mk_err;
                    if (re_st.kind == .sym_link or re_st.kind != .directory) {
                        return error.TargetOutputSymlink;
                    }
                },
                else => return mk_err,
            };
        },
        else => return err,
    }

    return parent_final_dir.openDir(io, name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.SymLinkLoop, error.NotDir => return error.TargetOutputSymlink,
        else => return err,
    };
}

fn renameOrCopyStageFile(
    io: Io,
    source_dir: Io.Dir,
    source_path: []const u8,
    final_dir: Io.Dir,
    final_path: []const u8,
    stats: ?*PublishStats,
) !void {
    source_dir.rename(source_path, final_dir, final_path, io) catch |err| switch (err) {
        error.CrossDevice => {
            try source_dir.copyFile(source_path, final_dir, final_path, io, .{
                .make_path = false,
                .replace = true,
            });
            source_dir.deleteFile(io, source_path) catch {};
            if (stats) |s| {
                s.committed_files += 1;
                s.cross_device_copies += 1;
            }
            return;
        },
        else => return err,
    };
    if (stats) |s| {
        s.committed_files += 1;
        s.renames += 1;
    }
}

/// Creates intermediate directories under `final_dir` as needed, rejecting any
/// symlinks or non-directory components along destination parent paths (H-03).
///
/// Prefer rename (atomic-ish on same filesystem). On `error.CrossDevice` (and
/// only that), fall back to `copyFile` + delete source. Cross-volume **atomic**
/// replace is still not claimed — the fallback is best-effort completeness.
pub fn publishStageFile(
    io: Io,
    source_dir: Io.Dir,
    source_path: []const u8,
    final_dir: Io.Dir,
    final_path: []const u8,
) !void {
    return publishStageFileWithStats(io, source_dir, source_path, final_dir, final_path, null);
}

fn publishStageFileWithStats(
    io: Io,
    source_dir: Io.Dir,
    source_path: []const u8,
    final_dir: Io.Dir,
    final_path: []const u8,
    stats: ?*PublishStats,
) !void {
    if (std.fs.path.dirname(final_path)) |parent| {
        if (parent.len > 0) try ensureValidParentDirsCounted(io, final_dir, parent, stats);
    }
    try renameOrCopyStageFile(io, source_dir, source_path, final_dir, final_path, stats);
}

fn publishPathsEqual(left: []const u8, right: []const u8) bool {
    if (left.len != right.len) return false;
    for (left, right) |left_byte, right_byte| {
        if (left_byte == right_byte) continue;
        if ((left_byte == '/' and right_byte == '\\') or
            (left_byte == '\\' and right_byte == '/')) continue;
        return false;
    }
    return true;
}

const StageEntry = struct {
    name: []u8,
    kind: Io.File.Kind,
};

const DirFrame = struct {
    stage_dir: Io.Dir,
    owns_stage_dir: bool,
    final_dir: ?Io.Dir,
    owns_final_dir: bool,
    prefix_len: usize,
    name_start: usize,
    name_len: usize,
    entries: []StageEntry,
    next_idx: usize = 0,

    fn deinit(self: *DirFrame, io: Io, gpa: std.mem.Allocator) void {
        if (self.owns_final_dir) {
            if (self.final_dir) |d| d.close(io);
        }
        if (self.owns_stage_dir) {
            self.stage_dir.close(io);
        }
        for (self.entries) |entry| gpa.free(entry.name);
        if (self.entries.len > 0) gpa.free(self.entries);
        self.* = undefined;
    }
};

fn collectSortedDirEntries(
    io: Io,
    gpa: std.mem.Allocator,
    dir: Io.Dir,
) ![]StageEntry {
    var list: std.ArrayList(StageEntry) = .empty;
    errdefer {
        for (list.items) |entry| gpa.free(entry.name);
        list.deinit(gpa);
    }

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file and entry.kind != .directory) continue;
        const name = try gpa.dupe(u8, entry.name);
        errdefer gpa.free(name);
        try list.append(gpa, .{ .name = name, .kind = entry.kind });
    }

    std.mem.sort(StageEntry, list.items, {}, struct {
        fn less(_: void, a: StageEntry, b: StageEntry) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.less);

    return try list.toOwnedSlice(gpa);
}

fn ensureTopFinalDir(
    io: Io,
    frames: []DirFrame,
    rel_buf: []const u8,
    stats: ?*PublishStats,
) !Io.Dir {
    const top = frames.len - 1;
    if (frames[top].final_dir) |d| return d;

    var ancestor: usize = top;
    while (ancestor > 0 and frames[ancestor].final_dir == null) {
        ancestor -= 1;
    }
    var idx = ancestor + 1;
    while (idx <= top) : (idx += 1) {
        const parent_final = frames[idx - 1].final_dir.?;
        const frame = &frames[idx];
        const child_name = rel_buf[frame.name_start .. frame.name_start + frame.name_len];
        frame.final_dir = try openOrCreateValidatedChildDir(io, parent_final, child_name, stats);
        frame.owns_final_dir = true;
    }
    return frames[top].final_dir.?;
}

/// Publish all files under `stage_dir` into `final_dir` via same-parent rename.
/// When `deferred_path` is set, that file is committed only after every other
/// staged payload has replaced successfully. The HTML coordinator uses this
/// for the artifact inventory so a later payload replacement failure cannot
/// expose an inventory for a partially committed target.
pub fn publishStageTree(
    io: Io,
    gpa: std.mem.Allocator,
    stage_dir: Io.Dir,
    final_dir: Io.Dir,
    deferred_path: ?[]const u8,
) !void {
    return publishStageTreeWithOptions(io, gpa, stage_dir, final_dir, .{
        .deferred_path = deferred_path,
    });
}

pub fn publishStageTreeCounted(
    io: Io,
    gpa: std.mem.Allocator,
    stage_dir: Io.Dir,
    final_dir: Io.Dir,
    deferred_path: ?[]const u8,
    committed_counter: ?*u64,
) !void {
    var stats: PublishStats = .{};
    errdefer if (committed_counter) |c| {
        c.* += stats.committed_files;
    };
    try publishStageTreeWithOptions(io, gpa, stage_dir, final_dir, .{
        .deferred_path = deferred_path,
        .stats = &stats,
    });
    if (committed_counter) |c| c.* += stats.committed_files;
}

/// Directory-handle cached staged publisher. Validates and opens each target
/// subdirectory at most once with no-follow semantics, performs single-component
/// `rename` between matching stage and final directory handles, and defers
/// `options.deferred_path` until after every other staged file has succeeded.
pub fn publishStageTreeWithOptions(
    io: Io,
    gpa: std.mem.Allocator,
    stage_dir: Io.Dir,
    final_dir: Io.Dir,
    options: PublishOptions,
) !void {
    var stack: std.ArrayList(DirFrame) = .empty;
    defer {
        while (stack.pop()) |*frame_val| {
            var f = frame_val.*;
            f.deinit(io, gpa);
        }
        stack.deinit(gpa);
    }

    var rel_buf: std.ArrayList(u8) = .empty;
    defer rel_buf.deinit(gpa);

    const root_entries = try collectSortedDirEntries(io, gpa, stage_dir);
    try stack.append(gpa, .{
        .stage_dir = stage_dir,
        .owns_stage_dir = false,
        .final_dir = final_dir,
        .owns_final_dir = false,
        .prefix_len = 0,
        .name_start = 0,
        .name_len = 0,
        .entries = root_entries,
    });

    while (stack.items.len > 0) {
        const top_idx = stack.items.len - 1;
        if (stack.items[top_idx].next_idx >= stack.items[top_idx].entries.len) {
            var done = stack.pop().?;
            rel_buf.shrinkRetainingCapacity(done.prefix_len);
            done.deinit(io, gpa);
            continue;
        }

        const entry = stack.items[top_idx].entries[stack.items[top_idx].next_idx];
        stack.items[top_idx].next_idx += 1;

        const saved_len = rel_buf.items.len;
        if (saved_len > 0) try rel_buf.append(gpa, '/');
        const name_start = rel_buf.items.len;
        try rel_buf.appendSlice(gpa, entry.name);

        if (entry.kind == .directory) {
            const child_stage = try stack.items[top_idx].stage_dir.openDir(io, entry.name, .{
                .iterate = true,
                .follow_symlinks = false,
            });
            errdefer child_stage.close(io);
            const child_entries = try collectSortedDirEntries(io, gpa, child_stage);
            errdefer {
                for (child_entries) |e| gpa.free(e.name);
                if (child_entries.len > 0) gpa.free(child_entries);
            }
            try stack.append(gpa, .{
                .stage_dir = child_stage,
                .owns_stage_dir = true,
                .final_dir = null,
                .owns_final_dir = false,
                .prefix_len = saved_len,
                .name_start = name_start,
                .name_len = entry.name.len,
                .entries = child_entries,
            });
            continue;
        }

        defer rel_buf.shrinkRetainingCapacity(saved_len);
        const rel_path = rel_buf.items;

        if (options.deferred_path) |path| {
            if (publishPathsEqual(rel_path, path)) continue;
        }
        if (options.test_fail_before_publish_path) |fail_path| {
            if (publishPathsEqual(rel_path, fail_path)) return error.TestInjectedCommitFailure;
        }

        const dest_dir = try ensureTopFinalDir(io, stack.items, rel_buf.items, options.stats);
        try renameOrCopyStageFile(
            io,
            stack.items[top_idx].stage_dir,
            entry.name,
            dest_dir,
            entry.name,
            options.stats,
        );
    }

    if (options.deferred_path) |path| {
        if (options.test_fail_before_publish_path) |fail_path| {
            if (publishPathsEqual(path, fail_path)) return error.TestInjectedCommitFailure;
        }
        try publishStageFileWithStats(io, stage_dir, path, final_dir, path, options.stats);
    }
}

pub const FreshPublishOptions = struct {
    stats: ?*PublishStats = null,
    /// Test-only seam forcing `renamePreserve` to report `error.OperationUnsupported`
    /// so tests can verify the safe fallback to per-file commit without clobbering.
    test_force_rename_preserve_unsupported: bool = false,
};

/// Atomically publish a freshly staged tree when `dist_rel` does not exist yet
/// by renaming `stage_rel` directly into `dist_rel` in one non-replacing
/// directory operation (`renamePreserve`). Rejects symlinks along `dist_rel`
/// and falls back to per-file commit without modifying any existing target if
/// `dist_rel` appeared concurrently or if the host OS/filesystem does not
/// support genuine non-replacing directory rename.
pub fn tryPublishFreshStageDir(
    io: Io,
    gpa: std.mem.Allocator,
    cwd: Io.Dir,
    stage_rel: []const u8,
    dist_rel: []const u8,
    stage_dir: *?Io.Dir,
    stats: ?*PublishStats,
) !FreshPublishResult {
    return tryPublishFreshStageDirWithOptions(io, gpa, cwd, stage_rel, dist_rel, stage_dir, .{
        .stats = stats,
    });
}

pub fn tryPublishFreshStageDirWithOptions(
    io: Io,
    gpa: std.mem.Allocator,
    cwd: Io.Dir,
    stage_rel: []const u8,
    dist_rel: []const u8,
    stage_dir: *?Io.Dir,
    options: FreshPublishOptions,
) !FreshPublishResult {
    try target_mod.rejectSymlinkAlongPath(io, cwd, gpa, dist_rel);
    if (cwd.statFile(io, dist_rel, .{ .follow_symlinks = false })) |st| {
        if (st.kind == .sym_link) return error.TargetOutputSymlink;
        return .fallback_needed;
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }

    if (stage_dir.*) |d| {
        d.close(io);
        stage_dir.* = null;
    }

    const rename_result: Io.Dir.RenamePreserveError!void = if (options.test_force_rename_preserve_unsupported)
        error.OperationUnsupported
    else
        cwd.renamePreserve(stage_rel, cwd, dist_rel, io);

    if (rename_result) |_| {
        if (options.stats) |s| s.renames += 1;
        return .published;
    } else |err| switch (err) {
        error.PathAlreadyExists,
        error.OperationUnsupported,
        error.AccessDenied,
        error.PermissionDenied,
        error.IsDir,
        error.CrossDevice,
        error.FileBusy,
        error.DirNotEmpty,
        error.NotDir,
        => {
            try target_mod.rejectSymlinkAlongPath(io, cwd, gpa, dist_rel);
            return .fallback_needed;
        },
        else => return err,
    }
}

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

test "publishStageTreeWithOptions caches validated parent dirs once per subdir" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "stage/guides/deep");
    try tmp.dir.createDirPath(io, "stage/_boris/proof");
    try tmp.dir.createDirPath(io, "final");

    for (0..25) |i| {
        var name_buf: [64]u8 = undefined;
        const p = try std.fmt.bufPrint(&name_buf, "stage/guides/deep/page-{d}.html", .{i});
        try tmp.dir.writeFile(io, .{ .sub_path = p, .data = "<html>ok</html>" });
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "stage/_boris/proof/artifacts.json", .data = "{\"ok\":true}" });

    var stage = try tmp.dir.openDir(io, "stage", .{ .iterate = true });
    defer stage.close(io);
    var final = try tmp.dir.openDir(io, "final", .{ .iterate = true });
    defer final.close(io);

    var stats: PublishStats = .{};
    try publishStageTreeWithOptions(io, gpa, stage, final, .{
        .deferred_path = "_boris/proof/artifacts.json",
        .stats = &stats,
    });

    try testing.expectEqual(@as(u64, 26), stats.committed_files);
    try testing.expectEqual(@as(u64, 26), stats.renames);
    try testing.expectEqual(@as(u64, 0), stats.cross_device_copies);
    // 2 parent checks for `guides` + `guides/deep` (shared across all 25 files),
    // plus 2 parent checks for deferred `_boris` + `_boris/proof`.
    try testing.expectEqual(@as(u64, 4), stats.parent_dir_checks);

    const sample = try final.readFileAlloc(io, "guides/deep/page-24.html", gpa, .unlimited);
    defer gpa.free(sample);
    try testing.expectEqualStrings("<html>ok</html>", sample);
    const inv = try final.readFileAlloc(io, "_boris/proof/artifacts.json", gpa, .unlimited);
    defer gpa.free(inv);
    try testing.expectEqualStrings("{\"ok\":true}", inv);
}

test "publishStageTreeWithOptions rejects symlinks and non-dir parent components (H-03)" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    // Non-directory file blocking a subdirectory path must fail with TargetOutputSymlink.
    try tmp.dir.createDirPath(io, "stage-file/guides");
    try tmp.dir.writeFile(io, .{ .sub_path = "stage-file/guides/page.html", .data = "new" });
    try tmp.dir.createDirPath(io, "final-file");
    try tmp.dir.writeFile(io, .{ .sub_path = "final-file/guides", .data = "blocking-file" });
    {
        var stage = try tmp.dir.openDir(io, "stage-file", .{ .iterate = true });
        defer stage.close(io);
        var final = try tmp.dir.openDir(io, "final-file", .{ .iterate = true });
        defer final.close(io);
        try testing.expectError(
            error.TargetOutputSymlink,
            publishStageTreeWithOptions(io, gpa, stage, final, .{}),
        );
    }

    // Nested symlink below output root must fail with TargetOutputSymlink and leave outside untouched.
    try tmp.dir.createDirPath(io, "outside");
    try tmp.dir.writeFile(io, .{ .sub_path = "outside/sentinel.txt", .data = "KEEP" });
    try tmp.dir.createDirPath(io, "stage-sym/a/b");
    try tmp.dir.writeFile(io, .{ .sub_path = "stage-sym/a/b/p.html", .data = "escape" });
    try tmp.dir.createDirPath(io, "final-sym/a");
    tmp.dir.symLink(io, "../../outside", "final-sym/a/b", .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };
    {
        var stage = try tmp.dir.openDir(io, "stage-sym", .{ .iterate = true });
        defer stage.close(io);
        var final = try tmp.dir.openDir(io, "final-sym", .{ .iterate = true });
        defer final.close(io);
        try testing.expectError(
            error.TargetOutputSymlink,
            publishStageTreeWithOptions(io, gpa, stage, final, .{}),
        );
    }
    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "outside/p.html", .{}));
    const sentinel = try tmp.dir.readFileAlloc(io, "outside/sentinel.txt", gpa, .unlimited);
    defer gpa.free(sentinel);
    try testing.expectEqualStrings("KEEP", sentinel);
}

test "publishStageTreeWithOptions keeps deferred inventory untouched and uncreated on mid-tree failure" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "stage/_boris/proof");
    try tmp.dir.createDirPath(io, "final");
    try tmp.dir.writeFile(io, .{ .sub_path = "stage/a.html", .data = "A" });
    try tmp.dir.writeFile(io, .{ .sub_path = "stage/b.html", .data = "B" });
    try tmp.dir.writeFile(io, .{ .sub_path = "stage/_boris/proof/artifacts.json", .data = "INV" });

    var stage = try tmp.dir.openDir(io, "stage", .{ .iterate = true });
    defer stage.close(io);
    var final = try tmp.dir.openDir(io, "final", .{ .iterate = true });
    defer final.close(io);

    var stats: PublishStats = .{};
    try testing.expectError(
        error.TestInjectedCommitFailure,
        publishStageTreeWithOptions(io, gpa, stage, final, .{
            .deferred_path = "_boris/proof/artifacts.json",
            .stats = &stats,
            .test_fail_before_publish_path = "b.html",
        }),
    );

    // `a.html` published before `b.html` failed; `_boris/proof/` was never created yet.
    try testing.expectEqual(@as(u64, 1), stats.committed_files);
    try testing.expectError(error.FileNotFound, final.access(io, "_boris/proof/artifacts.json", .{}));
    try testing.expectError(error.FileNotFound, final.access(io, "_boris/proof", .{}));
    // Staged deferred inventory remains intact for inspection/cleanup.
    const staged_inv = try stage.readFileAlloc(io, "_boris/proof/artifacts.json", gpa, .unlimited);
    defer gpa.free(staged_inv);
    try testing.expectEqualStrings("INV", staged_inv);
}

test "tryPublishFreshStageDir atomically publishes fresh target, falls back on existing, rejects symlink" {
    const gpa = testing.allocator;
    const io = testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/fresh-stage-test", .{tmp.sub_path});
    defer gpa.free(base);
    try cwd.createDirPath(io, base);

    // 1. Fresh non-existent target publishes in one rename.
    const stage1 = try std.fmt.allocPrint(gpa, "{s}/dist1.boris-stage", .{base});
    defer gpa.free(stage1);
    const dist1 = try std.fmt.allocPrint(gpa, "{s}/dist1", .{base});
    defer gpa.free(dist1);
    try cwd.createDirPath(io, stage1);
    var stage1_dir: ?Io.Dir = try cwd.openDir(io, stage1, .{ .iterate = true });
    defer if (stage1_dir) |d| d.close(io);
    try stage1_dir.?.writeFile(io, .{ .sub_path = "index.html", .data = "<h1>Fresh</h1>" });

    var stats1: PublishStats = .{};
    const res1 = try tryPublishFreshStageDir(io, gpa, cwd, stage1, dist1, &stage1_dir, &stats1);
    try testing.expectEqual(FreshPublishResult.published, res1);
    try testing.expect(stage1_dir == null);
    try testing.expectEqual(@as(u64, 1), stats1.renames);
    try testing.expectError(error.FileNotFound, cwd.access(io, stage1, .{}));
    const idx1_path = try std.fmt.allocPrint(gpa, "{s}/index.html", .{dist1});
    defer gpa.free(idx1_path);
    const idx1 = try cwd.readFileAlloc(io, idx1_path, gpa, .unlimited);
    defer gpa.free(idx1);
    try testing.expectEqualStrings("<h1>Fresh</h1>", idx1);

    // 2. Existing non-empty target falls back without clobbering deployment-owned files.
    const stage2 = try std.fmt.allocPrint(gpa, "{s}/dist2.boris-stage", .{base});
    defer gpa.free(stage2);
    const dist2 = try std.fmt.allocPrint(gpa, "{s}/dist2", .{base});
    defer gpa.free(dist2);
    try cwd.createDirPath(io, stage2);
    try cwd.createDirPath(io, dist2);
    const dep_path = try std.fmt.allocPrint(gpa, "{s}/deployment.txt", .{dist2});
    defer gpa.free(dep_path);
    try cwd.writeFile(io, .{ .sub_path = dep_path, .data = "KEEP" });
    var stage2_dir: ?Io.Dir = try cwd.openDir(io, stage2, .{ .iterate = true });
    defer if (stage2_dir) |d| d.close(io);
    try stage2_dir.?.writeFile(io, .{ .sub_path = "index.html", .data = "<h1>New</h1>" });

    var stats2: PublishStats = .{};
    const res2 = try tryPublishFreshStageDir(io, gpa, cwd, stage2, dist2, &stage2_dir, &stats2);
    try testing.expectEqual(FreshPublishResult.fallback_needed, res2);
    try testing.expectEqual(@as(u64, 0), stats2.renames);
    const dep_after = try cwd.readFileAlloc(io, dep_path, gpa, .unlimited);
    defer gpa.free(dep_after);
    try testing.expectEqualStrings("KEEP", dep_after);

    // 3. Symlink at dist target fails with TargetOutputSymlink.
    const outside = try std.fmt.allocPrint(gpa, "{s}/outside", .{base});
    defer gpa.free(outside);
    try cwd.createDirPath(io, outside);
    const dist3 = try std.fmt.allocPrint(gpa, "{s}/dist3", .{base});
    defer gpa.free(dist3);
    const stage3 = try std.fmt.allocPrint(gpa, "{s}/dist3.boris-stage", .{base});
    defer gpa.free(stage3);
    try cwd.createDirPath(io, stage3);
    var stage3_dir: ?Io.Dir = try cwd.openDir(io, stage3, .{ .iterate = true });
    defer if (stage3_dir) |d| d.close(io);
    cwd.symLink(io, "outside", dist3, .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };
    try testing.expectError(
        error.TargetOutputSymlink,
        tryPublishFreshStageDir(io, gpa, cwd, stage3, dist3, &stage3_dir, null),
    );

    // 4. Existing EMPTY target directory must NOT be clobbered (inode preserved).
    const stage4 = try std.fmt.allocPrint(gpa, "{s}/dist4.boris-stage", .{base});
    defer gpa.free(stage4);
    const dist4 = try std.fmt.allocPrint(gpa, "{s}/dist4", .{base});
    defer gpa.free(dist4);
    try cwd.createDirPath(io, stage4);
    try cwd.createDirPath(io, dist4);
    const dist4_stat_before = try cwd.statFile(io, dist4, .{ .follow_symlinks = false });
    var stage4_dir: ?Io.Dir = try cwd.openDir(io, stage4, .{ .iterate = true });
    defer if (stage4_dir) |d| d.close(io);
    try stage4_dir.?.writeFile(io, .{ .sub_path = "index.html", .data = "<h1>EmptyTarget</h1>" });

    var stats4: PublishStats = .{};
    const res4 = try tryPublishFreshStageDir(io, gpa, cwd, stage4, dist4, &stage4_dir, &stats4);
    try testing.expectEqual(FreshPublishResult.fallback_needed, res4);
    try testing.expectEqual(@as(u64, 0), stats4.renames);
    const dist4_stat_after = try cwd.statFile(io, dist4, .{ .follow_symlinks = false });
    if (comptime @import("builtin").os.tag != .windows) {
        try testing.expectEqual(dist4_stat_before.inode, dist4_stat_after.inode);
    }
    // Verify the underlying renamePreserve primitive itself refuses to replace an empty dir.
    if (stage4_dir) |d| {
        d.close(io);
        stage4_dir = null;
    }
    if (cwd.renamePreserve(stage4, cwd, dist4, io)) |_| {
        return error.TestUnexpectedResult;
    } else |err| switch (err) {
        error.PathAlreadyExists, error.AccessDenied, error.OperationUnsupported => {},
        else => return err,
    }
    const dist4_stat_after_direct = try cwd.statFile(io, dist4, .{ .follow_symlinks = false });
    if (comptime @import("builtin").os.tag != .windows) {
        try testing.expectEqual(dist4_stat_before.inode, dist4_stat_after_direct.inode);
    }
    const stage4_idx_path = try std.fmt.allocPrint(gpa, "{s}/index.html", .{stage4});
    defer gpa.free(stage4_idx_path);
    const stage4_idx = try cwd.readFileAlloc(io, stage4_idx_path, gpa, .unlimited);
    defer gpa.free(stage4_idx);
    try testing.expectEqualStrings("<h1>EmptyTarget</h1>", stage4_idx);

    // 5. When genuine no-replace rename is unsupported (`OperationUnsupported`),
    //    we MUST fall back to per-file commit instead of calling plain POSIX
    //    `rename` (which would atomically clobber an empty target directory).
    const stage5 = try std.fmt.allocPrint(gpa, "{s}/dist5.boris-stage", .{base});
    defer gpa.free(stage5);
    const dist5 = try std.fmt.allocPrint(gpa, "{s}/dist5", .{base});
    defer gpa.free(dist5);
    try cwd.createDirPath(io, stage5);
    var stage5_dir: ?Io.Dir = try cwd.openDir(io, stage5, .{ .iterate = true });
    defer if (stage5_dir) |d| d.close(io);
    try stage5_dir.?.writeFile(io, .{ .sub_path = "index.html", .data = "<h1>UnsupportedFallback</h1>" });

    var stats5: PublishStats = .{};
    const res5 = try tryPublishFreshStageDirWithOptions(io, gpa, cwd, stage5, dist5, &stage5_dir, .{
        .stats = &stats5,
        .test_force_rename_preserve_unsupported = true,
    });
    try testing.expectEqual(FreshPublishResult.fallback_needed, res5);
    try testing.expect(stage5_dir == null);
    try testing.expectEqual(@as(u64, 0), stats5.renames);
    // `dist5` was NOT created via plain `rename`; `stage5` stays intact for per-file publish.
    try testing.expectError(error.FileNotFound, cwd.access(io, dist5, .{}));
    const stage5_idx_path = try std.fmt.allocPrint(gpa, "{s}/index.html", .{stage5});
    defer gpa.free(stage5_idx_path);
    const stage5_idx = try cwd.readFileAlloc(io, stage5_idx_path, gpa, .unlimited);
    defer gpa.free(stage5_idx);
    try testing.expectEqualStrings("<h1>UnsupportedFallback</h1>", stage5_idx);
}
