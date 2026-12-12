//! Confined deletion and runtime path-identity decisions for committed-target
//! cleanup.
//!
//! Parent components are opened one at a time with no-follow semantics and the
//! final unlink/stat/rename uses the resulting parent directory handle. This
//! keeps the operations beneath the cleanup root and prevents a symlinked parent from
//! being followed. Like other filesystem validation, this is not a claim of
//! race-freedom against a concurrent writer that replaces components after
//! they have been opened; it does ensure that the operations themselves never
//! request symlink traversal.

const std = @import("std");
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

/// Open the directory at `path` beneath `root` without following a symlink at
/// any component, including the leaf. A symlink or non-directory component
/// surfaces as `error.TargetOutputSymlink`; missing components surface as
/// `error.FileNotFound`.
pub fn openDirConfined(io: Io, root: Io.Dir, path: []const u8, iterate: bool) !Io.Dir {
    try validateCleanupPath(path);

    var component_count: usize = 0;
    var count_it = std.mem.splitScalar(u8, path, '/');
    while (count_it.next()) |_| component_count += 1;

    var current = root;
    var owned = false;
    errdefer if (owned) current.close(io);

    var it = std.mem.splitScalar(u8, path, '/');
    var index: usize = 0;
    while (it.next()) |component| : (index += 1) {
        const child = try openExistingChildDirNoFollow(io, current, component, iterate and index + 1 == component_count);
        if (owned) current.close(io);
        current = child;
        owned = true;
    }
    if (!owned) return error.InvalidArtifactPath;
    return current;
}

/// Stat `path` beneath `root` without following a symlink at any existing
/// parent component or at the leaf.
pub fn statFileConfined(io: Io, root: Io.Dir, path: []const u8) !Io.File.Stat {
    var parent = try openParentNoFollow(io, root, path);
    defer parent.close(io);
    return parent.dir.statFile(io, std.fs.path.basenamePosix(path), .{ .follow_symlinks = false });
}

/// Open the regular file at `path` beneath `root` after opening every parent
/// component with no-follow semantics. The leaf itself is opened with
/// no-follow and, where supported, resolve-beneath semantics.
pub fn openFileConfined(io: Io, root: Io.Dir, path: []const u8) !Io.File {
    var parent = try openParentNoFollow(io, root, path);
    defer parent.close(io);
    return parent.dir.openFile(io, std.fs.path.basenamePosix(path), .{
        .follow_symlinks = false,
        .resolve_beneath = true,
    });
}

/// Read a confined file into memory. Callers choose this only for bounded
/// metadata paths whose format already enforces its own size limit.
pub fn readFileAllocConfined(io: Io, root: Io.Dir, path: []const u8, gpa: std.mem.Allocator) ![]u8 {
    var file = try openFileConfined(io, root, path);
    defer file.close(io);
    var reader = file.reader(io, &.{});
    return reader.interface.allocRemaining(gpa, .unlimited);
}

/// Return true only when the confined target file is a regular file whose
/// exact size and SHA-256 match the prior canonical artifact record. A missing
/// file, wrong type, wrong size, or wrong digest is not ownership evidence.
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

/// Find a committed record for `path` in a parsed canonical inventory. The
/// parser has already enforced kind/producer agreement; the explicit producer
/// check keeps hand-built test inventories honest as well.
pub fn committedArtifactRecordForPath(
    inventory: *const artifact_inventory.Inventory,
    path: []const u8,
) ?artifact_inventory.Record {
    for (inventory.records) |record| {
        if (record.status == .committed and
            std.mem.eql(u8, record.path, path) and
            std.mem.eql(u8, record.producer, record.kind.producerName())) return record;
    }
    return null;
}

/// Find a committed record for `path` of exactly `kind` in a parsed canonical
/// inventory. The parser has already enforced kind/producer agreement.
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

/// Verify that the live target bytes still match a committed inventory record.
/// This is the shared corroboration step for all prior-run deletion authority.
pub fn artifactRecordMatchesTargetFile(io: Io, root: Io.Dir, record: artifact_inventory.Record) !bool {
    if (record.status != .committed) return false;
    return fileMatchesDigestConfined(io, root, record.path, record.bytes, record.sha256);
}

/// Verify exact compiler-generated bytes at a confined target path. Used where
/// a fixed artifact has no independent inventory record but the current run can
/// still reproduce the only bytes Boris would have emitted for the same identity.
pub fn fileBytesMatchConfined(io: Io, root: Io.Dir, path: []const u8, expected: []const u8) !bool {
    return fileMatchesDigestConfined(io, root, path, expected.len, hash_util.hexDigest(hash_util.hashBytes(expected)));
}

/// Decide whether prior inventory evidence proves that `path` is still the
/// exact compiler-produced artifact it claims. Ownership evidence problems are
/// fail-closed non-authority; unsafe parent traversal remains loud because it
/// means cleanup cannot even inspect the committed target safely.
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

/// Delete the file at `path` beneath `root` through a parent directory handle
/// opened with no-follow semantics. Missing parents/files surface as
/// `error.FileNotFound`; symlinked or non-directory parents surface as
/// `error.TargetOutputSymlink`.
pub fn deleteFileConfined(io: Io, root: Io.Dir, path: []const u8) !void {
    var parent = try openParentNoFollow(io, root, path);
    defer parent.close(io);
    try parent.dir.deleteFile(io, std.fs.path.basenamePosix(path));
}

/// Delete the empty directory at `path` beneath `root` through a parent
/// directory handle opened with no-follow semantics.
pub fn deleteDirConfined(io: Io, root: Io.Dir, path: []const u8) !void {
    var parent = try openParentNoFollow(io, root, path);
    defer parent.close(io);
    try parent.dir.deleteDir(io, std.fs.path.basenamePosix(path));
}

/// Rename the leaf at `source_path` after opening its existing parent beneath
/// `source_root` with no-follow semantics. The destination is intentionally
/// not confined by this helper; callers use it for the compiler-owned sibling
/// backup path outside the committed target.
pub fn renameFileFromConfinedSource(
    io: Io,
    source_root: Io.Dir,
    source_path: []const u8,
    dest_root: Io.Dir,
    dest_path: []const u8,
) !void {
    var parent = try openParentNoFollow(io, source_root, source_path);
    defer parent.close(io);
    try parent.dir.rename(std.fs.path.basenamePosix(source_path), dest_root, dest_path, io);
}

/// Rename into the leaf at `dest_path` after opening its existing parent
/// beneath `dest_root` with no-follow semantics. The source is intentionally
/// not confined by this helper; callers use it for the compiler-owned sibling
/// backup path outside the committed target.
pub fn renameFileToConfinedDestination(
    io: Io,
    source_root: Io.Dir,
    source_path: []const u8,
    dest_root: Io.Dir,
    dest_path: []const u8,
) !void {
    var parent = try openParentNoFollow(io, dest_root, dest_path);
    defer parent.close(io);
    try source_root.rename(source_path, parent.dir, std.fs.path.basenamePosix(dest_path), io);
}

fn cleanupPathHasPrefix(path: []const u8, prefix: []const u8) bool {
    return std.mem.eql(u8, path, prefix) or
        (path.len > prefix.len and std.mem.startsWith(u8, path, prefix) and path[prefix.len] == '/');
}

fn cleanupPathsOverlap(left: []const u8, right: []const u8) bool {
    return cleanupPathHasPrefix(left, right) or cleanupPathHasPrefix(right, left);
}

/// Runtime ownership facts for the current committed output set.
///
/// The inode set is loaded lazily, once per cleanup batch, so callers do not
/// pay one target stat per current output when every candidate is already an
/// exact current-path overlap (or when there are no candidates). Correctness
/// does not depend on Unicode, case, normalization, or host operating-system
/// rules: every non-structural candidate is resolved on the target filesystem
/// and compared with the actual runtime identities of current outputs.
///
/// The portable stat interface does not expose a device or volume identifier.
/// A target tree that spans filesystems can therefore theoretically collide on
/// inode number alone. That collision only suppresses deletion of the prior
/// spelling; it cannot make deletion remove the current spelling. Manually
/// created hard links are indistinguishable from filesystem aliases under this
/// portable metadata, so they also conservatively suppress deletion.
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

    /// Decide whether deleting `prior` could affect any current producer on
    /// the filesystem that actually contains the committed target.
    ///
    /// Exact `/`-bounded overlaps are structural conflicts on every filesystem.
    /// Otherwise the prior spelling is stat'ed beneath the target root with
    /// no-follow semantics and its inode is compared with the current-output
    /// inode set. This deliberately has no portable-key or Unicode prefilter:
    /// filesystems whose runtime aliasing rules differ from Boris's portable
    /// collision key (for example Linux `nfdicf` casefolding, which strips
    /// Default_Ignorable_Code_Points) still receive the decisive runtime probe.
    /// Distinct on-disk files are distinct even when their byte spellings
    /// collide under filesystem folding; this is what lets a genuinely retired
    /// `a.html` be removed beside `A.html` on a case-sensitive volume.
    ///
    /// Missing prior output is not a conflict: there is no filesystem object
    /// for the delete to affect. Outside a structural overlap, a symlinked
    /// prior leaf is not a conflict either: unlinking that leaf removes the
    /// link itself, never its target. Other
    /// non-file prior output suppresses deletion because the post-commit
    /// producer state is not the state cleanup expects.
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

/// Shared victim selection for every cleanup pass in one target publication.
///
/// The two deletion families intentionally have different admission rules:
///
/// - first-pass producer cleanup knows which canonical artifact kind it is
///   retiring, so `mayDeletePriorArtifact` requires that exact kind plus the
///   inventory byte proof;
/// - scan cleanup knows only that a file lies in a namespace it scans, so
///   `mayDeleteScanCandidate` preserves any exact path—or runtime filesystem
///   alias—that has a prior committed artifact record unless the live bytes
///   still exactly match that record. Truly unrecorded scan candidates remain
///   subject to the scan's namespace semantics.
///
/// Both families share the same runtime current-output conflict decision. A
/// scan pass is therefore never independent authority that can override the
/// ownership proof a producer cleanup pass just refused.
pub const CleanupVictimSelection = struct {
    prior_inventory: ?*const artifact_inventory.Inventory,
    current_outputs: *CurrentOutputs,
    prior_inodes: std.AutoHashMapUnmanaged(Io.File.INode, usize) = .empty,
    prior_inodes_loaded: bool = false,
    legacy_v6_output_paths: std.StringHashMapUnmanaged(void) = .empty,
    legacy_v6_inodes: std.AutoHashMapUnmanaged(Io.File.INode, void) = .empty,
    legacy_v6_inodes_loaded: bool = false,

    pub fn init(
        prior_inventory: ?*const artifact_inventory.Inventory,
        current_outputs: *CurrentOutputs,
    ) CleanupVictimSelection {
        return .{
            .prior_inventory = prior_inventory,
            .current_outputs = current_outputs,
        };
    }

    pub fn deinit(self: *CleanupVictimSelection, gpa: std.mem.Allocator) void {
        var legacy_it = self.legacy_v6_output_paths.keyIterator();
        while (legacy_it.next()) |key| gpa.free(key.*);
        self.legacy_v6_output_paths.deinit(gpa);
        self.legacy_v6_inodes.deinit(gpa);
        self.prior_inodes.deinit(gpa);
    }

    /// Record a legacy v6 output spelling as same-run protection evidence.
    /// The evidence never authorizes deletion; it only prevents another cleanup
    /// family from overriding the migration pass's fail-closed decision during
    /// the upgrade run. Keys are owned by this selection so callers need not
    /// keep their parse tree alive.
    pub fn protectLegacyV6OutputPath(self: *CleanupVictimSelection, gpa: std.mem.Allocator, path: []const u8) !void {
        if (!artifact_inventory.validateRelativePath(path)) return;
        const copy = try gpa.dupe(u8, path);
        errdefer gpa.free(copy);
        const existing = try self.legacy_v6_output_paths.getOrPut(gpa, copy);
        if (existing.found_existing) gpa.free(copy);
    }

    fn hasLegacyV6OutputProtection(self: *const CleanupVictimSelection, path: []const u8) bool {
        return self.legacy_v6_output_paths.contains(path);
    }

    fn loadLegacyV6Inodes(self: *CleanupVictimSelection, io: Io, gpa: std.mem.Allocator, root: Io.Dir) !void {
        if (self.legacy_v6_inodes_loaded) return;
        try self.legacy_v6_inodes.ensureTotalCapacity(gpa, @intCast(self.legacy_v6_output_paths.count()));
        var it = self.legacy_v6_output_paths.keyIterator();
        while (it.next()) |path| {
            const st = statFileConfined(io, root, path.*) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            if (!self.legacy_v6_inodes.contains(st.inode)) self.legacy_v6_inodes.putAssumeCapacity(st.inode, {});
        }
        self.legacy_v6_inodes_loaded = true;
    }

    /// Legacy protection follows runtime file identity for the same reason scan
    /// ownership does: a case/normalization spelling that resolves to the same
    /// object must not become a second cleanup pass around the migration run's
    /// fail-closed decision. Missing evidence supplies no runtime identity;
    /// exact spellings remain protected lexically above. Because this evidence
    /// can only retain, never delete, even symlink leaves and non-regular
    /// entries are treated conservatively by identity.
    fn legacyV6ProtectionConflict(self: *CleanupVictimSelection, io: Io, gpa: std.mem.Allocator, root: Io.Dir, path: []const u8) !bool {
        if (self.hasLegacyV6OutputProtection(path)) return true;
        if (self.legacy_v6_output_paths.count() == 0) return false;
        const candidate_stat = statFileConfined(io, root, path) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        try self.loadLegacyV6Inodes(io, gpa, root);
        return self.legacy_v6_inodes.contains(candidate_stat.inode);
    }

    pub fn conflicts(self: *CleanupVictimSelection, io: Io, gpa: std.mem.Allocator, root: Io.Dir, path: []const u8) !bool {
        return self.current_outputs.conflicts(io, gpa, root, path);
    }

    fn loadPriorInodes(self: *CleanupVictimSelection, io: Io, gpa: std.mem.Allocator, root: Io.Dir, inventory: *const artifact_inventory.Inventory) !void {
        if (self.prior_inodes_loaded) return;
        try self.prior_inodes.ensureTotalCapacity(gpa, @intCast(inventory.records.len));
        for (inventory.records, 0..) |record, index| {
            if (record.status != .committed) continue;
            if (!std.mem.eql(u8, record.producer, record.kind.producerName())) continue;
            const st = statFileConfined(io, root, record.path) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            if (st.kind != .file) continue;
            if (!self.prior_inodes.contains(st.inode)) self.prior_inodes.putAssumeCapacity(st.inode, index);
        }
        self.prior_inodes_loaded = true;
    }

    /// Find exact-spelling prior evidence first, then use runtime file identity
    /// to recognize filesystem spellings that resolve to the same object. The
    /// runtime probe—not Unicode or host-case inference—is the aliasing test,
    /// so genuinely distinct case/normalization variants on a case-sensitive
    /// filesystem remain distinct. Symlink leaves are not treated as prior
    /// artifact identities here: unlinking a symlink leaf does not mutate its
    /// target, and its target bytes are not ownership evidence for the leaf.
    fn scanCandidateRecord(self: *CleanupVictimSelection, io: Io, gpa: std.mem.Allocator, root: Io.Dir, path: []const u8) !?artifact_inventory.Record {
        const inventory = self.prior_inventory orelse return null;
        if (committedArtifactRecordForPath(inventory, path)) |record| return record;

        const candidate_stat = statFileConfined(io, root, path) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        if (candidate_stat.kind != .file) return null;
        try self.loadPriorInodes(io, gpa, root, inventory);
        const index = self.prior_inodes.get(candidate_stat.inode) orelse return null;
        return inventory.records[index];
    }

    /// Decide whether a producer-owned prior artifact may be deleted. The
    /// caller supplies the canonical kind it is retiring; a record of another
    /// kind at the same path is not authority for this pass.
    pub fn mayDeletePriorArtifact(
        self: *CleanupVictimSelection,
        io: Io,
        gpa: std.mem.Allocator,
        root: Io.Dir,
        kind: artifact_inventory.Kind,
        path: []const u8,
    ) !bool {
        if (kind != .html_page and try self.legacyV6ProtectionConflict(io, gpa, root, path)) return false;
        if (try self.conflicts(io, gpa, root, path)) return false;
        return priorArtifactOwnershipProven(io, root, self.prior_inventory, kind, path);
    }

    /// Decide whether a scan-derived candidate may be deleted. A candidate
    /// with no prior committed artifact record remains subject to the scan's
    /// documented namespace cleanup. A candidate with such a record is a
    /// protected prior-inventory candidate: only exact live byte/digest proof
    /// of that same canonical artifact authorizes deletion. Replaced,
    /// symlinked, missing, unreadable, or otherwise unproven bytes preserve it.
    pub fn mayDeleteScanCandidate(
        self: *CleanupVictimSelection,
        io: Io,
        gpa: std.mem.Allocator,
        root: Io.Dir,
        path: []const u8,
    ) !bool {
        if (try self.legacyV6ProtectionConflict(io, gpa, root, path)) return false;
        if (try self.conflicts(io, gpa, root, path)) return false;
        const record = try self.scanCandidateRecord(io, gpa, root, path) orelse return true;
        if (self.hasLegacyV6OutputProtection(record.path)) return false;
        return artifactRecordMatchesTargetFile(io, root, record) catch |err| switch (err) {
            error.TargetOutputSymlink => return err,
            else => false,
        };
    }
};

/// Convenience wrapper for focused callers. Batch cleanup callers should use
/// one `CurrentOutputs` value so current files are stat'ed once per build.
pub fn cleanupPathsConflict(gpa: std.mem.Allocator, io: Io, root: Io.Dir, prior: []const u8, current: []const u8) !bool {
    var current_outputs = CurrentOutputs.init(&.{current});
    defer current_outputs.deinit(gpa);
    return current_outputs.conflicts(io, gpa, root, prior);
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

test "confined directory delete rejects a symlinked parent and preserves the outside directory" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "outside/empty");
    tmp.dir.symLink(io, "outside", "dir", .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    try testing.expectError(error.TargetOutputSymlink, deleteDirConfined(io, tmp.dir, "dir/empty"));
    const st = try tmp.dir.statFile(io, "outside/empty", .{ .follow_symlinks = false });
    try testing.expect(st.kind == .directory);
}

test "confined rename rejects a symlinked source parent and preserves the outside victim" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const victim_bytes = "Victim\n";
    try tmp.dir.createDirPath(io, "outside");
    try tmp.dir.writeFile(io, .{ .sub_path = "outside/sitemap.xml", .data = victim_bytes });
    tmp.dir.symLink(io, "outside", "sub", .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    try testing.expectError(
        error.TargetOutputSymlink,
        renameFileFromConfinedSource(io, tmp.dir, "sub/sitemap.xml", tmp.dir, "backup.xml"),
    );
    const victim_after = try tmp.dir.readFileAlloc(io, "outside/sitemap.xml", testing.allocator, .unlimited);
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

test "runtime cleanup conflict unlinks a symlink leaf without following it" {
    const io = testing.io;
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const victim_bytes = "Victim\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "victim.txt", .data = victim_bytes });
    try tmp.dir.writeFile(io, .{ .sub_path = "current.txt", .data = "current" });
    tmp.dir.symLink(io, "victim.txt", "stale.txt", .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    try testing.expect(!try cleanupPathsConflict(gpa, io, tmp.dir, "stale.txt", "current.txt"));
    try deleteFileConfined(io, tmp.dir, "stale.txt");
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "stale.txt", .{ .follow_symlinks = false }));
    const victim_after = try tmp.dir.readFileAlloc(io, "victim.txt", gpa, .unlimited);
    defer gpa.free(victim_after);
    try testing.expectEqualStrings(victim_bytes, victim_after);
}

test "runtime cleanup conflict has no portable-key correctness gate" {
    const io = testing.io;
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "page.txt", .data = "current" });
    const invisible_alias = "page\u{200b}.txt";
    tmp.dir.hardLink("page.txt", tmp.dir, invisible_alias, io, .{}) catch return;

    const unicode_caseless = @import("unicode_caseless.zig");
    try testing.expect(!try unicode_caseless.portablePathsOverlap(gpa, invisible_alias, "page.txt"));
    try testing.expect(try cleanupPathsConflict(gpa, io, tmp.dir, invisible_alias, "page.txt"));
}

test "runtime cleanup conflict conservatively preserves hard-linked identity" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "current" });
    tmp.dir.hardLink("a.txt", tmp.dir, "unrelated.txt", io, .{}) catch return;
    try testing.expect(try cleanupPathsConflict(testing.allocator, io, tmp.dir, "unrelated.txt", "a.txt"));

    const case_variants_alias = blk: {
        tmp.dir.access(io, "A.txt", .{}) catch break :blk false;
        break :blk true;
    };
    if (!case_variants_alias) {
        tmp.dir.hardLink("a.txt", tmp.dir, "A.txt", io, .{}) catch return;
    }
    try testing.expect(try cleanupPathsConflict(testing.allocator, io, tmp.dir, "A.txt", "a.txt"));
}

test "legacy v6 protection blocks cross-kind and scan deletion but not html proof" {
    const io = testing.io;
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const original = "original victim bytes\n";
    const records = try gpa.alloc(artifact_inventory.Record, 1);
    records[0] = .{
        .path = "victim.html",
        .kind = .static_file,
        .producer = "static-files",
        .required = true,
        .status = .committed,
        .bytes = original.len,
        .sha256 = hash_util.hexDigest(hash_util.hashBytes(original)),
        .format_version = null,
    };
    var inventory: artifact_inventory.Inventory = .{
        .gpa = gpa,
        .target = "public",
        .records = records,
        .owns_strings = false,
    };
    defer inventory.deinit();

    try tmp.dir.writeFile(io, .{ .sub_path = "victim.html", .data = original });
    var current_outputs = CurrentOutputs.init(&.{});
    defer current_outputs.deinit(gpa);
    var selection = CleanupVictimSelection.init(&inventory, &current_outputs);
    defer selection.deinit(gpa);

    try testing.expect(try selection.mayDeletePriorArtifact(io, gpa, tmp.dir, .static_file, "victim.html"));
    try testing.expect(try selection.mayDeleteScanCandidate(io, gpa, tmp.dir, "victim.html"));

    try selection.protectLegacyV6OutputPath(gpa, "victim.html");
    try testing.expect(!try selection.mayDeletePriorArtifact(io, gpa, tmp.dir, .static_file, "victim.html"));
    try testing.expect(!try selection.mayDeleteScanCandidate(io, gpa, tmp.dir, "victim.html"));

    records[0].kind = .html_page;
    records[0].producer = "html-render";
    try testing.expect(try selection.mayDeletePriorArtifact(io, gpa, tmp.dir, .html_page, "victim.html"));
}

test "legacy v6 protection follows runtime file identity without deletion authority" {
    const io = testing.io;
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "victim.html", .data = "foreign\n" });
    tmp.dir.hardLink("victim.html", tmp.dir, "alias.html", io, .{}) catch return;

    var current_outputs = CurrentOutputs.init(&.{});
    defer current_outputs.deinit(gpa);
    var selection = CleanupVictimSelection.init(null, &current_outputs);
    defer selection.deinit(gpa);

    try selection.protectLegacyV6OutputPath(gpa, "victim.html");
    try testing.expect(!try selection.mayDeleteScanCandidate(io, gpa, tmp.dir, "victim.html"));
    try testing.expect(!try selection.mayDeleteScanCandidate(io, gpa, tmp.dir, "alias.html"));
}

test "scan victim selection protects any committed prior artifact by exact bytes" {
    const io = testing.io;
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const original = "original victim bytes\n";
    const records = try gpa.alloc(artifact_inventory.Record, 1);
    records[0] = .{
        .path = "victim.txt",
        .kind = .static_file,
        .producer = "static-files",
        .required = true,
        .status = .committed,
        .bytes = original.len,
        .sha256 = hash_util.hexDigest(hash_util.hashBytes(original)),
        .format_version = null,
    };
    var inventory: artifact_inventory.Inventory = .{
        .gpa = gpa,
        .target = "public",
        .records = records,
        .owns_strings = false,
    };
    defer inventory.deinit();

    var current_outputs = CurrentOutputs.init(&.{});
    defer current_outputs.deinit(gpa);
    var selection = CleanupVictimSelection.init(&inventory, &current_outputs);
    defer selection.deinit(gpa);

    try tmp.dir.writeFile(io, .{ .sub_path = "victim.txt", .data = original });
    const linked = blk: {
        tmp.dir.hardLink("victim.txt", tmp.dir, "alias.txt", io, .{}) catch break :blk false;
        break :blk true;
    };
    try testing.expect(try selection.mayDeleteScanCandidate(io, gpa, tmp.dir, "victim.txt"));
    try testing.expect(try selection.mayDeletePriorArtifact(io, gpa, tmp.dir, .static_file, "victim.txt"));
    try testing.expect(!try selection.mayDeletePriorArtifact(io, gpa, tmp.dir, .html_page, "victim.txt"));
    try testing.expect(try selection.mayDeleteScanCandidate(io, gpa, tmp.dir, "unrecorded.txt"));
    if (linked) try testing.expect(try selection.mayDeleteScanCandidate(io, gpa, tmp.dir, "alias.txt"));

    try tmp.dir.writeFile(io, .{ .sub_path = "victim.txt", .data = "foreign replacement\n" });
    try testing.expect(!try selection.mayDeleteScanCandidate(io, gpa, tmp.dir, "victim.txt"));
    try testing.expect(!try selection.mayDeletePriorArtifact(io, gpa, tmp.dir, .static_file, "victim.txt"));
    if (linked) try testing.expect(!try selection.mayDeleteScanCandidate(io, gpa, tmp.dir, "alias.txt"));
}
