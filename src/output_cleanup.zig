//! Confined deletion and runtime path-identity decisions for committed-target
//! cleanup.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const artifact_inventory = @import("artifact_inventory.zig");
const hash_util = @import("digest.zig");

fn validateCleanupPath(path: []const u8) !void {
    if (!artifact_inventory.validateRelativePath(path)) return error.InvalidArtifactPath;
}

fn openExistingChildDirNoFollow(io: Io, parent: Io.Dir, name: []const u8, iterate: bool) !Io.Dir {
    const st = parent.statFile(io, name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.NotDir => return error.TargetOutputSymlink,
        else => return err,
    };
    if (st.kind != .directory) return error.TargetOutputSymlink;
    return parent.openDir(io, name, .{ .follow_symlinks = false, .iterate = iterate }) catch |err| switch (err) {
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
        const child = try openExistingChildDirNoFollow(io, current, component, false);
        if (owned) current.close(io);
        current = child;
        owned = true;
    }
    return .{ .dir = current, .owned = owned };
}

pub fn statFileConfined(io: Io, root: Io.Dir, path: []const u8) !Io.File.Stat {
    var parent = try openParentNoFollow(io, root, path);
    defer parent.close(io);
    return parent.dir.statFile(io, std.fs.path.basenamePosix(path), .{ .follow_symlinks = false });
}

pub fn openFileConfined(io: Io, root: Io.Dir, path: []const u8) !Io.File {
    var parent = try openParentNoFollow(io, root, path);
    defer parent.close(io);
    return parent.dir.openFile(io, std.fs.path.basenamePosix(path), .{
        .follow_symlinks = false,
        .resolve_beneath = true,
    });
}

pub fn fileMatchesDigestConfined(
    io: Io,
    root: Io.Dir,
    path: []const u8,
    expected_bytes: usize,
    expected_sha256: [64]u8,
) !bool {
    const st = statFileConfined(io, root, path) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    if (st.kind != .file) return false;
    const actual_bytes = std.math.cast(usize, st.size) orelse return false;
    if (actual_bytes != expected_bytes) return false;

    var file = openFileConfined(io, root, path) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    defer file.close(io);

    var reader_buffer: [64 * 1024]u8 = undefined;
    var input_buffer: [64 * 1024]u8 = undefined;
    var reader = file.reader(io, &reader_buffer);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    while (true) {
        const count = try reader.interface.readSliceShort(&input_buffer);
        if (count == 0) break;
        hasher.update(input_buffer[0..count]);
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return std.mem.eql(u8, &hash_util.hexDigest(digest), &expected_sha256);
}

pub fn committedArtifactRecord(
    inventory: *const artifact_inventory.Inventory,
    kind: artifact_inventory.Kind,
    path: []const u8,
) ?artifact_inventory.Record {
    for (inventory.records) |record| {
        if (record.kind == kind and record.status == .committed and
            std.mem.eql(u8, record.path, path) and
            std.mem.eql(u8, record.producer, record.kind.producerName())) return record;
    }
    return null;
}

pub fn artifactRecordMatchesTargetFile(io: Io, root: Io.Dir, record: artifact_inventory.Record) !bool {
    if (record.status != .committed) return false;
    return fileMatchesDigestConfined(io, root, record.path, record.bytes, record.sha256);
}

pub fn priorArtifactOwnershipProven(
    io: Io,
    root: Io.Dir,
    inventory: ?*const artifact_inventory.Inventory,
    kind: artifact_inventory.Kind,
    path: []const u8,
) !bool {
    const inv = inventory orelse return false;
    const record = committedArtifactRecord(inv, kind, path) orelse return false;
    return artifactRecordMatchesTargetFile(io, root, record) catch |err| switch (err) {
        error.TargetOutputSymlink => return err,
        else => return false,
    };
}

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

pub const CurrentOutputs = struct {
    paths: []const []const u8,
    inodes: std.AutoHashMapUnmanaged(Io.File.INode, void) = .empty,
    loaded: bool = false,

    pub fn init(paths: []const []const u8) CurrentOutputs {
        return .{ .paths = paths };
    }

    pub fn deinit(self: *CurrentOutputs, gpa: std.mem.Allocator) void {
        self.inodes.deinit(gpa);
    }

    fn load(self: *CurrentOutputs, io: Io, gpa: std.mem.Allocator, root: Io.Dir) !void {
        if (self.loaded) return;
        try self.inodes.ensureTotalCapacity(gpa, @intCast(self.paths.len));
        for (self.paths) |path| {
            const current_stat = statFileConfined(io, root, path) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            if (current_stat.kind != .file) continue;
            _ = self.inodes.getOrPutAssumeCapacity(current_stat.inode);
        }
        self.loaded = true;
    }

    pub fn conflicts(self: *CurrentOutputs, io: Io, gpa: std.mem.Allocator, root: Io.Dir, prior: []const u8) !bool {
        for (self.paths) |current| {
            if (cleanupPathsOverlap(prior, current)) return true;
        }

        const prior_stat = statFileConfined(io, root, prior) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        if (prior_stat.kind == .sym_link) return false;
        if (prior_stat.kind != .file) return true;

        try self.load(io, gpa, root);
        return self.inodes.contains(prior_stat.inode);
    }
};

pub const CleanupVictimSelection = struct {
    prior_inventory: ?*const artifact_inventory.Inventory,
    current_outputs: *CurrentOutputs,

    pub fn init(
        prior_inventory: ?*const artifact_inventory.Inventory,
        current_outputs: *CurrentOutputs,
    ) CleanupVictimSelection {
        return .{
            .prior_inventory = prior_inventory,
            .current_outputs = current_outputs,
        };
    }

    pub fn conflicts(self: *CleanupVictimSelection, io: Io, gpa: std.mem.Allocator, root: Io.Dir, path: []const u8) !bool {
        return self.current_outputs.conflicts(io, gpa, root, path);
    }

    pub fn mayDeletePriorArtifact(
        self: *CleanupVictimSelection,
        io: Io,
        gpa: std.mem.Allocator,
        root: Io.Dir,
        kind: artifact_inventory.Kind,
        path: []const u8,
    ) !bool {
        if (try self.conflicts(io, gpa, root, path)) return false;
        return priorArtifactOwnershipProven(io, root, self.prior_inventory, kind, path);
    }
};

test "CurrentOutputs.conflicts detects hardlink runtime aliases and spares distinct files" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "victim.html", .data = "retired bytes" });
    try tmp.dir.hardLink("victim.html", tmp.dir, "current.html", io, .{});
    try tmp.dir.writeFile(io, .{ .sub_path = "distinct.html", .data = "retired bytes" });

    const current_paths = [_][]const u8{"current.html"};
    var current_outputs = CurrentOutputs.init(&current_paths);
    defer current_outputs.deinit(gpa);

    // Same bytes, same inode as a current output: runtime alias conflict.
    try std.testing.expect(try current_outputs.conflicts(io, gpa, tmp.dir, "victim.html"));
    // Same bytes but a distinct inode: no runtime conflict.
    try std.testing.expect(!(try current_outputs.conflicts(io, gpa, tmp.dir, "distinct.html")));
    // Structural overlap with the current output spelling itself.
    try std.testing.expect(try current_outputs.conflicts(io, gpa, tmp.dir, "current.html"));
}

test "confined digest proof matches genuine bytes and refuses symlinks" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const bytes = "genuine retired page bytes";
    try tmp.dir.createDirPath(io, "pages");
    try tmp.dir.writeFile(io, .{ .sub_path = "pages/gone.html", .data = bytes });
    const digest = hash_util.hexDigest(hash_util.hashBytes(bytes));

    try std.testing.expect(try fileMatchesDigestConfined(io, tmp.dir, "pages/gone.html", bytes.len, digest));
    try std.testing.expect(!(try fileMatchesDigestConfined(io, tmp.dir, "pages/gone.html", bytes.len + 1, digest)));
    var wrong_digest = digest;
    wrong_digest[0] = if (digest[0] == '0') '1' else '0';
    try std.testing.expect(!(try fileMatchesDigestConfined(io, tmp.dir, "pages/gone.html", bytes.len, wrong_digest)));
    try std.testing.expect(!(try fileMatchesDigestConfined(io, tmp.dir, "pages/missing.html", bytes.len, digest)));

    try tmp.dir.symLink(io, "gone.html", "pages/link.html", .{});
    try std.testing.expect(!(try fileMatchesDigestConfined(io, tmp.dir, "pages/link.html", bytes.len, digest)));
}

test "confined operations refuse symlinked parent directories" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "real");
    try tmp.dir.writeFile(io, .{ .sub_path = "real/gone.html", .data = "bytes" });
    try tmp.dir.symLink(io, "real", "linkdir", .{ .is_directory = true });

    try std.testing.expectError(error.TargetOutputSymlink, statFileConfined(io, tmp.dir, "linkdir/gone.html"));
    try std.testing.expectError(error.TargetOutputSymlink, openFileConfined(io, tmp.dir, "linkdir/gone.html"));
    try std.testing.expectError(error.TargetOutputSymlink, deleteFileConfined(io, tmp.dir, "linkdir/gone.html"));

    try deleteFileConfined(io, tmp.dir, "real/gone.html");
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "real/gone.html", .{ .follow_symlinks = false }));
}
