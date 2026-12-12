//! Confined deletion and runtime path-identity decisions for committed-target
//! cleanup.
//!
//! Parent components are opened one at a time with no-follow semantics and the
//! final unlink/stat uses the resulting parent directory handle. This keeps the
//! operations beneath the cleanup root and prevents a symlinked parent from
//! being followed. Like other filesystem validation, this is not a claim of
//! race-freedom against a concurrent writer that replaces components after
//! they have been opened; it does ensure that the operations themselves never
//! request symlink traversal.

const std = @import("std");
const Io = std.Io;
const artifact_inventory = @import("artifact_inventory.zig");
const unicode_caseless = @import("unicode_caseless.zig");

fn validateCleanupPath(path: []const u8) !void {
    if (!artifact_inventory.validateRelativePath(path)) return error.InvalidArtifactPath;
}

fn openExistingChildDirNoFollow(io: Io, parent: Io.Dir, name: []const u8) !Io.Dir {
    const st = parent.statFile(io, name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.NotDir => return error.TargetOutputSymlink,
        else => return err,
    };
    if (st.kind != .directory) return error.TargetOutputSymlink;
    return parent.openDir(io, name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.NotDir, error.SymLinkLoop => return error.TargetOutputSymlink,
        else => return err,
    };
}

const OpenedParent = struct {
    dir: Io.Dir,
    owned: bool,

    fn close(self: OpenedParent, io: Io) void {
        if (self.owned) self.dir.close(io);
    }
};

fn openParentNoFollow(io: Io, root: Io.Dir, path: []const u8) !OpenedParent {
    try validateCleanupPath(path);
    const parent_rel = std.fs.path.dirname(path) orelse return .{ .dir = root, .owned = false };

    var current = root;
    var owned = false;
    errdefer if (owned) current.close(io);

    var it = std.mem.splitScalar(u8, parent_rel, '/');
    while (it.next()) |component| {
        const child = try openExistingChildDirNoFollow(io, current, component);
        if (owned) current.close(io);
        current = child;
        owned = true;
    }
    return .{ .dir = current, .owned = owned };
}

/// Stat `path` beneath `root` without following a symlink at any existing
/// parent component or at the leaf.
pub fn statFileConfined(io: Io, root: Io.Dir, path: []const u8) !Io.File.Stat {
    var parent = try openParentNoFollow(io, root, path);
    defer parent.close(io);
    return parent.dir.statFile(io, std.fs.path.basenamePosix(path), .{ .follow_symlinks = false });
}

/// Delete the file at `path` beneath `root` through a parent directory handle
/// opened with no-follow semantics. Missing parents/files surface as
/// `error.FileNotFound`; symlinked or non-directory parents surface as
/// `error.TargetOutputSymlink`.
pub fn deleteFileConfined(io: Io, root: Io.Dir, path: []const u8) !void {
    var parent = try openParentNoFollow(io, root, path);
    defer parent.close(io);
    try parent.dir.deleteFile(io, std.fs.path.basenamePosix(path));
}

fn cleanupPathHasPrefix(path: []const u8, prefix: []const u8) bool {
    return std.mem.eql(u8, path, prefix) or
        (path.len > prefix.len and std.mem.startsWith(u8, path, prefix) and path[prefix.len] == '/');
}

fn cleanupPathsOverlap(left: []const u8, right: []const u8) bool {
    return cleanupPathHasPrefix(left, right) or cleanupPathHasPrefix(right, left);
}

/// Decide whether deleting `prior` could affect the current producer at
/// `current` on the filesystem that actually contains the committed target.
/// `prior_key` and `current_key` must be the portable filesystem path keys for
/// their respective paths; batch callers precompute those keys once instead of
/// paying for filesystem probes or Unicode folding on every pair.
///
/// Exact `/`-bounded overlaps are structural conflicts on every filesystem.
/// Otherwise the portable key overlap is a conservative necessary condition
/// for filesystem spelling aliasing. If it is absent, the two names cannot be
/// case/normalization spellings of one another, so no filesystem probe is
/// needed. When they might alias, both spellings are resolved beneath the
/// target root with no-follow semantics. Distinct on-disk files are distinct
/// even when their byte spellings collide under the portable cross-filesystem
/// key; this is what lets a genuinely retired `a.html` be removed beside
/// `A.html` on a case-sensitive volume. If both spellings resolve to the same
/// inode, they are treated as aliases. That is necessarily true on a
/// case-insensitive or normalizing filesystem; it is also conservative for
/// manually created hard links whose names look like spelling aliases, because
/// portable metadata cannot distinguish those directory entries from
/// filesystem aliases. Hard links with names that cannot be spelling aliases
/// are independent directory entries, so unlinking the retired one does not
/// affect the current one.
///
/// The portable stat interface does not expose a device or volume identifier.
/// A target tree that spans filesystems can therefore theoretically collide on
/// inode number alone. That collision only suppresses deletion of the prior
/// spelling; it cannot make deletion remove the current spelling.
///
/// Missing prior or current output is not a conflict: there is no shared
/// filesystem object for the delete to affect. A non-file current output
/// suppresses deletion because the post-commit producer state is not the
/// state cleanup expects.
pub fn cleanupPathsConflictKeyed(io: Io, root: Io.Dir, prior: []const u8, prior_key: []const u8, current: []const u8, current_key: []const u8) !bool {
    if (cleanupPathsOverlap(prior, current)) return true;
    if (!unicode_caseless.pathKeysOverlap(prior_key, current_key)) return false;

    const prior_stat = statFileConfined(io, root, prior) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    if (prior_stat.kind != .file) return true;

    const current_stat = statFileConfined(io, root, current) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    if (current_stat.kind != .file) return true;

    return prior_stat.inode == current_stat.inode;
}

/// Convenience wrapper for focused callers. Batch cleanup callers should
/// precompute keys and use `cleanupPathsConflictKeyed`.
pub fn cleanupPathsConflict(gpa: std.mem.Allocator, io: Io, root: Io.Dir, prior: []const u8, current: []const u8) !bool {
    const prior_key = try unicode_caseless.allocPortablePathKey(gpa, prior);
    defer gpa.free(prior_key);
    const current_key = try unicode_caseless.allocPortablePathKey(gpa, current);
    defer gpa.free(current_key);
    return cleanupPathsConflictKeyed(io, root, prior, prior_key, current, current_key);
}

const testing = std.testing;

test "confined delete removes files in real parents without creating missing parents" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "nested/deep");
    try tmp.dir.writeFile(io, .{ .sub_path = "nested/deep/page.html", .data = "x" });
    try deleteFileConfined(io, tmp.dir, "nested/deep/page.html");
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "nested/deep/page.html", .{}));
    try testing.expectError(error.FileNotFound, deleteFileConfined(io, tmp.dir, "missing/page.html"));
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "missing", .{}));
}

test "confined delete rejects a symlinked parent and preserves the outside victim" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const victim_bytes = "Victim\n";
    try tmp.dir.createDirPath(io, "outside");
    try tmp.dir.writeFile(io, .{ .sub_path = "outside/page.html", .data = victim_bytes });
    tmp.dir.symLink(io, "outside", "dir", .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    try testing.expectError(error.TargetOutputSymlink, deleteFileConfined(io, tmp.dir, "dir/page.html"));
    const victim_after = try tmp.dir.readFileAlloc(io, "outside/page.html", testing.allocator, .unlimited);
    defer testing.allocator.free(victim_after);
    try testing.expectEqualStrings(victim_bytes, victim_after);
}

test "runtime cleanup conflict distinguishes target filesystem aliases from distinct files" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "current" });
    const case_variants_alias = blk: {
        tmp.dir.access(io, "A.txt", .{}) catch break :blk false;
        break :blk true;
    };

    if (case_variants_alias) {
        try testing.expect(try cleanupPathsConflict(testing.allocator, io, tmp.dir, "A.txt", "a.txt"));
    } else {
        try testing.expect(!try cleanupPathsConflict(testing.allocator, io, tmp.dir, "A.txt", "a.txt"));
        try tmp.dir.writeFile(io, .{ .sub_path = "A.txt", .data = "stale" });
        try testing.expect(!try cleanupPathsConflict(testing.allocator, io, tmp.dir, "A.txt", "a.txt"));
        try deleteFileConfined(io, tmp.dir, "A.txt");
        try testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "A.txt", .{}));
    }

    const current = try tmp.dir.readFileAlloc(io, "a.txt", testing.allocator, .unlimited);
    defer testing.allocator.free(current);
    try testing.expectEqualStrings("current", current);

    try tmp.dir.writeFile(io, .{ .sub_path = "stale.txt", .data = "stale" });
    try testing.expect(!try cleanupPathsConflict(testing.allocator, io, tmp.dir, "stale.txt", "a.txt"));
    try testing.expect(!try cleanupPathsConflict(testing.allocator, io, tmp.dir, "stale.txt", "missing-current.txt"));
    try testing.expect(!try cleanupPathsConflict(testing.allocator, io, tmp.dir, "missing-prior.txt", "a.txt"));
    try testing.expect(try cleanupPathsConflict(testing.allocator, io, tmp.dir, "stale.txt", "stale.txt"));
    try testing.expect(try cleanupPathsConflict(testing.allocator, io, tmp.dir, "foo", "foo/bar"));
}

test "runtime cleanup conflict follows target Unicode normalization behavior" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const nfd = "e\u{0301}.txt";
    const nfc = "\u{00e9}.txt";
    try tmp.dir.writeFile(io, .{ .sub_path = nfd, .data = "current" });
    const normalization_aliases = blk: {
        tmp.dir.access(io, nfc, .{}) catch break :blk false;
        break :blk true;
    };

    if (normalization_aliases) {
        try testing.expect(try cleanupPathsConflict(testing.allocator, io, tmp.dir, nfc, nfd));
    } else {
        try testing.expect(!try cleanupPathsConflict(testing.allocator, io, tmp.dir, nfc, nfd));
        try tmp.dir.writeFile(io, .{ .sub_path = nfc, .data = "stale" });
        try testing.expect(!try cleanupPathsConflict(testing.allocator, io, tmp.dir, nfc, nfd));
        try deleteFileConfined(io, tmp.dir, nfc);
        try testing.expectError(error.FileNotFound, tmp.dir.statFile(io, nfc, .{}));
    }

    const current = try tmp.dir.readFileAlloc(io, nfd, testing.allocator, .unlimited);
    defer testing.allocator.free(current);
    try testing.expectEqualStrings("current", current);
}

test "runtime cleanup conflict handles hard links by spelling-alias shape" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "current" });
    tmp.dir.hardLink("a.txt", tmp.dir, "unrelated.txt", io, .{}) catch return;
    try testing.expect(!try cleanupPathsConflict(testing.allocator, io, tmp.dir, "unrelated.txt", "a.txt"));

    const case_variants_alias = blk: {
        tmp.dir.access(io, "A.txt", .{}) catch break :blk false;
        break :blk true;
    };
    if (!case_variants_alias) {
        tmp.dir.hardLink("a.txt", tmp.dir, "A.txt", io, .{}) catch return;
    }
    try testing.expect(try cleanupPathsConflict(testing.allocator, io, tmp.dir, "A.txt", "a.txt"));
}
