const std = @import("std");
const Io = std.Io;
const dependency = @import("dependency.zig");
const json_out = @import("json_out.zig");
const cache_mod = @import("cache.zig");
const graph_mod = @import("graph.zig");
const sitemap = @import("sitemap.zig");
const output_cleanup = @import("output_cleanup.zig");
const page_mod = @import("page.zig");

const DurablePage = page_mod.DurablePage;

pub const CacheEntry = struct {
    entity_id: []const u8,
    source_path: []const u8 = "",
    fingerprint: []const u8,
    output_path: []const u8,
    /// Effective selected layout path for this target/page (workspace-relative).
    selected_layout: []const u8 = "",
    /// On-disk output size at last successful publish (cheap prefilter).
    output_size: u64 = 0,
    /// Lowercase hex SHA-256 of published HTML bytes; empty forces re-render.
    output_digest: []const u8 = "",
};

pub const CacheManifest = struct {
    format_version: []const u8 = cache_mod.CACHE_FORMAT_VERSION,
    entries: []const CacheEntry,
};

pub const ParsedCacheEntry = struct {
    entity_id: []const u8,
    source_path: []const u8 = "",
    fingerprint: []const u8,
    output_path: []const u8,
    /// Effective selected layout; missing on older manifests forces re-render via format bump.
    selected_layout: []const u8 = "",
    /// Optional for older manifests; missing/zero is a cheap prefilter only.
    output_size: u64 = 0,
    /// Optional for older manifests; missing/empty forces re-render.
    output_digest: []const u8 = "",
};

pub const ParsedCacheManifest = struct {
    format_version: []const u8,
    entries: []ParsedCacheEntry,
};

/// Manifest-order freshness index over parsed cache entries, keyed by
/// `(fingerprint, entity_id, output_path)`.
///
/// Lifetime: borrows `entries` and every key string slice from the backing
/// `ParsedCacheManifest`; callers must keep that manifest alive until `deinit`.
pub const FreshnessIndex = struct {
    const Key = struct {
        fingerprint: []const u8,
        entity_id: []const u8,
        output_path: []const u8,
    };

    const KeyContext = struct {
        fn updateFramed(h: *std.hash.Wyhash, bytes: []const u8) void {
            var len_buf: [8]u8 = undefined;
            std.mem.writeInt(u64, &len_buf, bytes.len, .little);
            h.update(&len_buf);
            h.update(bytes);
        }

        pub fn hash(_: KeyContext, key: Key) u64 {
            var h = std.hash.Wyhash.init(0);
            updateFramed(&h, key.fingerprint);
            updateFramed(&h, key.entity_id);
            updateFramed(&h, key.output_path);
            return h.final();
        }

        pub fn eql(_: KeyContext, a: Key, b: Key) bool {
            return std.mem.eql(u8, a.fingerprint, b.fingerprint) and
                std.mem.eql(u8, a.entity_id, b.entity_id) and
                std.mem.eql(u8, a.output_path, b.output_path);
        }
    };

    const Chain = struct {
        head: usize,
        tail: usize,
    };

    entries: []const ParsedCacheEntry,
    chains: std.HashMapUnmanaged(Key, Chain, KeyContext, std.hash_map.default_max_load_percentage) = .empty,
    next: []?usize = &.{},

    pub fn init(gpa: std.mem.Allocator, entries: []const ParsedCacheEntry) !FreshnessIndex {
        var self: FreshnessIndex = .{ .entries = entries };
        if (entries.len == 0) return self;

        const cap = std.math.cast(u32, entries.len) orelse return error.OutOfMemory;
        const next = try gpa.alloc(?usize, entries.len);
        errdefer gpa.free(next);
        @memset(next, null);

        var chains: std.HashMapUnmanaged(Key, Chain, KeyContext, std.hash_map.default_max_load_percentage) = .empty;
        errdefer chains.deinit(gpa);
        try chains.ensureTotalCapacity(gpa, cap);

        for (entries, 0..) |entry, i| {
            const gop = chains.getOrPutAssumeCapacity(.{
                .fingerprint = entry.fingerprint,
                .entity_id = entry.entity_id,
                .output_path = entry.output_path,
            });
            if (gop.found_existing) {
                next[gop.value_ptr.tail] = i;
                gop.value_ptr.tail = i;
            } else {
                gop.value_ptr.* = .{ .head = i, .tail = i };
            }
        }

        self.chains = chains;
        self.next = next;
        return self;
    }

    pub fn deinit(self: *FreshnessIndex, gpa: std.mem.Allocator) void {
        self.chains.deinit(gpa);
        if (self.next.len > 0) gpa.free(self.next);
        self.* = undefined;
    }

    pub const ChainIterator = struct {
        index: *const FreshnessIndex,
        current: ?usize,

        pub fn nextEntry(self: *ChainIterator) ?ParsedCacheEntry {
            const i = self.current orelse return null;
            self.current = self.index.next[i];
            return self.index.entries[i];
        }
    };

    pub fn matchChain(
        self: *const FreshnessIndex,
        fingerprint: []const u8,
        entity_id: []const u8,
        output_path: []const u8,
    ) ChainIterator {
        const chain = self.chains.get(.{
            .fingerprint = fingerprint,
            .entity_id = entity_id,
            .output_path = output_path,
        }) orelse return .{ .index = self, .current = null };
        return .{ .index = self, .current = chain.head };
    }
};

fn compareStrings(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

pub fn collectTransitIncludes(
    gpa: std.mem.Allocator,
    source: []const u8,
    dep_index: *const dependency.DependencyIndex,
    list: *std.ArrayList([]const u8),
    visited: *std.StringHashMapUnmanaged(void),
) !void {
    if (visited.contains(source)) return;
    try visited.put(gpa, source, {});

    if (dep_index.forward.get(source)) |deps| {
        for (deps.items) |dep| {
            if (dep.kind == .include) {
                var exists = false;
                for (list.items) |item| {
                    if (std.mem.eql(u8, item, dep.path)) {
                        exists = true;
                        break;
                    }
                }
                if (!exists) {
                    try list.append(gpa, try gpa.dupe(u8, dep.path));
                }
                try collectTransitIncludes(gpa, dep.path, dep_index, list, visited);
            }
        }
    }
}

pub fn writeCacheManifest(allocator: std.mem.Allocator, writer: anytype, manifest: CacheManifest) !void {
    // Buffer via ArrayList so entity_id / paths / fingerprints go through json_out escaping.
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);

    try buf.appendSlice(allocator, "{\n  \"format_version\": ");
    try json_out.writeString(&buf, allocator, manifest.format_version);
    try buf.appendSlice(allocator, ",\n  \"entries\": [\n");
    for (manifest.entries, 0..) |entry, i| {
        try buf.appendSlice(allocator, "    {\n      \"entity_id\": ");
        try json_out.writeString(&buf, allocator, entry.entity_id);
        try buf.appendSlice(allocator, ",\n      \"source_path\": ");
        try json_out.writeString(&buf, allocator, entry.source_path);
        try buf.appendSlice(allocator, ",\n      \"fingerprint\": ");
        try json_out.writeString(&buf, allocator, entry.fingerprint);
        try buf.appendSlice(allocator, ",\n      \"output_path\": ");
        try json_out.writeString(&buf, allocator, entry.output_path);
        try buf.appendSlice(allocator, ",\n      \"selected_layout\": ");
        try json_out.writeString(&buf, allocator, entry.selected_layout);
        try buf.appendSlice(allocator, ",\n      \"output_size\": ");
        try json_out.writeUsize(&buf, allocator, @intCast(entry.output_size));
        try buf.appendSlice(allocator, ",\n      \"output_digest\": ");
        try json_out.writeString(&buf, allocator, entry.output_digest);
        try buf.appendSlice(allocator, "\n    }");
        if (i + 1 < manifest.entries.len) {
            try buf.appendSlice(allocator, ",\n");
        } else {
            try buf.append(allocator, '\n');
        }
    }
    try buf.appendSlice(allocator, "  ]\n}\n");
    try writer.writeAll(buf.items);
}

pub fn fingerprintHex(fp_bytes: [32]u8, gpa: std.mem.Allocator) ![]u8 {
    var fp_hex: [64]u8 = undefined;
    const hex_chars = "0123456789abcdef";
    for (fp_bytes, 0..) |b, i| {
        fp_hex[i * 2] = hex_chars[b >> 4];
        fp_hex[i * 2 + 1] = hex_chars[b & 0x0f];
    }
    return try gpa.dupe(u8, &fp_hex);
}

pub fn expandDirtySet(
    gpa: std.mem.Allocator,
    is_dirty: []bool,
    pages: []const DurablePage,
    nodes: []const graph_mod.Node,
    dep_index: *const dependency.DependencyIndex,
) !void {
    std.debug.assert(is_dirty.len == pages.len);

    var seed_count: usize = 0;
    for (is_dirty) |dirty| {
        if (dirty) seed_count += 1;
    }
    if (seed_count == 0 or seed_count == pages.len) return;

    // Snapshot the fingerprint seed set before mutating `is_dirty`, and run
    // one shared direct-marking reverse walk so expansion-marked pages are
    // never re-walked and affected ids are never copied or sorted.
    const seeds = try gpa.alloc([]const u8, seed_count);
    defer gpa.free(seeds);
    var seed_idx: usize = 0;
    for (pages, is_dirty) |page, dirty| {
        if (!dirty) continue;
        seeds[seed_idx] = page.source_path;
        seed_idx += 1;
    }

    var lookup = try cache_mod.NodeLookup.init(gpa, nodes);
    defer lookup.deinit();

    const affected_nodes = try gpa.alloc(bool, nodes.len);
    defer gpa.free(affected_nodes);
    @memset(affected_nodes, false);

    try cache_mod.markAffectedNodesIndexed(gpa, seeds, &lookup, dep_index, affected_nodes);

    var affected_count: usize = 0;
    var first_affected: usize = 0;
    for (affected_nodes, 0..) |is_affected, node_idx| {
        if (!is_affected) continue;
        if (affected_count == 0) first_affected = node_idx;
        affected_count += 1;
    }
    if (affected_count == 0) return;

    if (affected_count == 1) {
        const target_id = nodes[first_affected].id;
        for (pages, 0..) |page, idx| {
            if (std.mem.eql(u8, page.entity_id, target_id)) {
                is_dirty[idx] = true;
                break;
            }
        }
        return;
    }

    var by_entity_id: std.StringHashMapUnmanaged(usize) = .empty;
    defer by_entity_id.deinit(gpa);
    const page_cap = std.math.cast(u32, pages.len) orelse return error.OutOfMemory;
    try by_entity_id.ensureTotalCapacity(gpa, page_cap);
    for (pages, 0..) |page, idx| {
        // First writer wins, matching the previous scan's `break` on first match.
        if (!by_entity_id.contains(page.entity_id)) {
            by_entity_id.putAssumeCapacity(page.entity_id, idx);
        }
    }

    for (affected_nodes, 0..) |is_affected, node_idx| {
        if (!is_affected) continue;
        if (by_entity_id.get(nodes[node_idx].id)) |candidate_idx| {
            is_dirty[candidate_idx] = true;
        }
    }
}

/// Sibling staging directory for a target: `{dist_dir}.boris-stage`.
pub fn stageRelForDist(gpa: std.mem.Allocator, dist_dir: []const u8) ![]u8 {
    return try std.fmt.allocPrint(gpa, "{s}.boris-stage", .{dist_dir});
}

pub const sitemap_ownership_path = ".boris-cache/sitemap-output-path";

pub const PriorSitemapOwnership = struct {
    marker_present: bool = false,
    path: ?[]u8 = null,

    pub fn deinit(self: *PriorSitemapOwnership, gpa: std.mem.Allocator) void {
        if (self.path) |path| gpa.free(path);
        self.* = undefined;
    }
};

fn readFileAlloc(io: Io, dir: Io.Dir, path: []const u8, allocator: std.mem.Allocator) ![]u8 {
    var file = try output_cleanup.openFileConfined(io, dir, path);
    defer file.close(io);
    var reader = file.reader(io, &.{});
    return try reader.interface.allocRemaining(allocator, .unlimited);
}

pub fn readPriorSitemapOwnership(
    io: Io,
    gpa: std.mem.Allocator,
    dist_dir: Io.Dir,
) !PriorSitemapOwnership {
    return readPriorSitemapOwnershipCounted(io, gpa, dist_dir, null);
}

pub fn readPriorSitemapOwnershipCounted(
    io: Io,
    gpa: std.mem.Allocator,
    dist_dir: Io.Dir,
    output_reads_counter: ?*u64,
) !PriorSitemapOwnership {
    const bytes = readFileAlloc(io, dist_dir, sitemap_ownership_path, gpa) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return err,
    };
    if (output_reads_counter) |c| c.* += 1;
    defer gpa.free(bytes);
    if (bytes.len == 0 or bytes[bytes.len - 1] != '\n') return error.SitemapOwnershipCorrupt;
    const value = std.mem.trimEnd(u8, bytes, "\r\n");
    if (value.len == 0) return .{ .marker_present = true };
    sitemap.validateHistoricalOutputPath(value) catch return error.SitemapOwnershipCorrupt;
    return .{
        .marker_present = true,
        .path = try gpa.dupe(u8, value),
    };
}

pub fn stageSitemapOwnership(
    io: Io,
    stage_dir: Io.Dir,
    current_path: ?[]const u8,
) !void {
    var atomic = try stage_dir.createFileAtomic(io, sitemap_ownership_path, .{
        .replace = true,
        .make_path = true,
    });
    defer atomic.deinit(io);
    var buffer: [1024]u8 = undefined;
    var writer = atomic.file.writer(io, &buffer);
    if (current_path) |path| try writer.interface.writeAll(path);
    try writer.interface.writeAll("\n");
    try writer.interface.flush();
    try atomic.replace(io);
}

test "FreshnessIndex preserves manifest order across interleaved duplicate keys" {
    const gpa = std.testing.allocator;

    var empty_idx = try FreshnessIndex.init(gpa, &.{});
    defer empty_idx.deinit(gpa);
    var empty_it = empty_idx.matchChain("fp-a", "alpha", "alpha.html");
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), empty_it.nextEntry());

    const entries = [_]ParsedCacheEntry{
        .{ .entity_id = "alpha", .fingerprint = "fp-a", .output_path = "alpha.html", .output_digest = "a0" },
        .{ .entity_id = "beta", .fingerprint = "fp-b", .output_path = "beta.html", .output_digest = "b0" },
        .{ .entity_id = "alpha", .fingerprint = "fp-a", .output_path = "alpha.html", .output_digest = "a1" },
        .{ .entity_id = "alpha", .fingerprint = "fp-other", .output_path = "alpha.html", .output_digest = "fp-diff" },
        .{ .entity_id = "beta", .fingerprint = "fp-b", .output_path = "beta.html", .output_digest = "b1" },
        .{ .entity_id = "alpha", .fingerprint = "fp-a", .output_path = "other.html", .output_digest = "path-diff" },
        .{ .entity_id = "alpha", .fingerprint = "fp-a", .output_path = "alpha.html", .output_digest = "a2" },
        .{ .entity_id = "other", .fingerprint = "fp-a", .output_path = "alpha.html", .output_digest = "id-diff" },
    };

    var idx = try FreshnessIndex.init(gpa, &entries);
    defer idx.deinit(gpa);

    var it_a = idx.matchChain("fp-a", "alpha", "alpha.html");
    try std.testing.expectEqualStrings("a0", it_a.nextEntry().?.output_digest);
    try std.testing.expectEqualStrings("a1", it_a.nextEntry().?.output_digest);
    try std.testing.expectEqualStrings("a2", it_a.nextEntry().?.output_digest);
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), it_a.nextEntry());

    var it_b = idx.matchChain("fp-b", "beta", "beta.html");
    try std.testing.expectEqualStrings("b0", it_b.nextEntry().?.output_digest);
    try std.testing.expectEqualStrings("b1", it_b.nextEntry().?.output_digest);
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), it_b.nextEntry());

    var it_fp = idx.matchChain("fp-other", "alpha", "alpha.html");
    try std.testing.expectEqualStrings("fp-diff", it_fp.nextEntry().?.output_digest);
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), it_fp.nextEntry());

    var it_path = idx.matchChain("fp-a", "alpha", "other.html");
    try std.testing.expectEqualStrings("path-diff", it_path.nextEntry().?.output_digest);
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), it_path.nextEntry());

    var it_id = idx.matchChain("fp-a", "other", "alpha.html");
    try std.testing.expectEqualStrings("id-diff", it_id.nextEntry().?.output_digest);
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), it_id.nextEntry());

    var it_miss = idx.matchChain("missing", "alpha", "alpha.html");
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), it_miss.nextEntry());
}

test "FreshnessIndex.KeyContext.hash separates boundary-shifted NUL keys and preserves chains" {
    const gpa = std.testing.allocator;
    const ctx: FreshnessIndex.KeyContext = .{};

    // Boundary-shifted keys that share the exact same NUL-delimited byte stream
    // (`a\0b\0c\0d`, `fp\0\0id\0out`, `\0\0\0`) must hash to distinct values.
    const k1: FreshnessIndex.Key = .{ .fingerprint = "a", .entity_id = "b\x00c", .output_path = "d" };
    const k2: FreshnessIndex.Key = .{ .fingerprint = "a\x00b", .entity_id = "c", .output_path = "d" };
    const k3: FreshnessIndex.Key = .{ .fingerprint = "a", .entity_id = "b", .output_path = "c\x00d" };
    try std.testing.expect(ctx.hash(k1) != ctx.hash(k2));
    try std.testing.expect(ctx.hash(k1) != ctx.hash(k3));
    try std.testing.expect(ctx.hash(k2) != ctx.hash(k3));

    // Collision-cluster regression: all C(32, 2) = 496 distinct splits of a
    // 32-byte NUL buffer share the exact same NUL-delimited concatenation.
    // Fixed-width length framing must avoid collapsing them into one bucket.
    const nul_buf: [32]u8 = @splat(0);
    const split_count: usize = (nul_buf.len * (nul_buf.len - 1)) / 2;

    var entries: std.ArrayList(ParsedCacheEntry) = .empty;
    defer entries.deinit(gpa);
    var digests: std.ArrayList([]u8) = .empty;
    defer {
        for (digests.items) |d| gpa.free(d);
        digests.deinit(gpa);
    }
    var seen_hashes: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer seen_hashes.deinit(gpa);
    try seen_hashes.ensureTotalCapacity(gpa, split_count);

    for (0..nul_buf.len) |i| {
        for (i + 1..nul_buf.len) |j| {
            const fp = nul_buf[0..i];
            const id = nul_buf[i + 1 .. j];
            const out = nul_buf[j + 1 ..];
            try seen_hashes.put(gpa, ctx.hash(.{
                .fingerprint = fp,
                .entity_id = id,
                .output_path = out,
            }), {});
            const tag = try std.fmt.allocPrint(gpa, "first-{d}-{d}", .{ i, j });
            try digests.append(gpa, tag);
            try entries.append(gpa, .{
                .fingerprint = fp,
                .entity_id = id,
                .output_path = out,
                .output_digest = tag,
            });
        }
    }
    try std.testing.expectEqual(@as(usize, split_count), seen_hashes.count());

    // Append duplicate entries for boundary-shifted keys to verify chain order
    // stays isolated and in manifest order.
    const dup_i: usize = 3;
    const dup_j: usize = 17;
    try entries.append(gpa, .{
        .fingerprint = nul_buf[0..dup_i],
        .entity_id = nul_buf[dup_i + 1 .. dup_j],
        .output_path = nul_buf[dup_j + 1 ..],
        .output_digest = "second-3-17",
    });
    try entries.append(gpa, .{
        .fingerprint = k1.fingerprint,
        .entity_id = k1.entity_id,
        .output_path = k1.output_path,
        .output_digest = "k1-first",
    });
    try entries.append(gpa, .{
        .fingerprint = k2.fingerprint,
        .entity_id = k2.entity_id,
        .output_path = k2.output_path,
        .output_digest = "k2-only",
    });
    try entries.append(gpa, .{
        .fingerprint = k1.fingerprint,
        .entity_id = k1.entity_id,
        .output_path = k1.output_path,
        .output_digest = "k1-second",
    });

    var idx = try FreshnessIndex.init(gpa, entries.items);
    defer idx.deinit(gpa);

    var it_dup = idx.matchChain(nul_buf[0..dup_i], nul_buf[dup_i + 1 .. dup_j], nul_buf[dup_j + 1 ..]);
    try std.testing.expectEqualStrings("first-3-17", it_dup.nextEntry().?.output_digest);
    try std.testing.expectEqualStrings("second-3-17", it_dup.nextEntry().?.output_digest);
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), it_dup.nextEntry());

    // Neighboring boundary-shifted key must not observe dup's chain.
    var it_neighbor = idx.matchChain(nul_buf[0 .. dup_i + 1], nul_buf[dup_i + 2 .. dup_j], nul_buf[dup_j + 1 ..]);
    try std.testing.expectEqualStrings("first-4-17", it_neighbor.nextEntry().?.output_digest);
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), it_neighbor.nextEntry());

    var it_k1 = idx.matchChain(k1.fingerprint, k1.entity_id, k1.output_path);
    try std.testing.expectEqualStrings("k1-first", it_k1.nextEntry().?.output_digest);
    try std.testing.expectEqualStrings("k1-second", it_k1.nextEntry().?.output_digest);
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), it_k1.nextEntry());

    var it_k2 = idx.matchChain(k2.fingerprint, k2.entity_id, k2.output_path);
    try std.testing.expectEqualStrings("k2-only", it_k2.nextEntry().?.output_digest);
    try std.testing.expectEqual(@as(?ParsedCacheEntry, null), it_k2.nextEntry());
}

const TestCountingAllocator = struct {
    backing: std.mem.Allocator,
    alloc_calls: usize = 0,
    bytes_allocated: usize = 0,

    const vtable = std.mem.Allocator.VTable{
        .alloc = alloc,
        .resize = resize,
        .remap = remap,
        .free = free,
    };

    fn allocator(self: *TestCountingAllocator) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *TestCountingAllocator = @ptrCast(@alignCast(ctx));
        const res = self.backing.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.alloc_calls += 1;
        self.bytes_allocated += len;
        return res;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *TestCountingAllocator = @ptrCast(@alignCast(ctx));
        return self.backing.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *TestCountingAllocator = @ptrCast(@alignCast(ctx));
        const res = self.backing.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        if (new_len > memory.len) {
            self.alloc_calls += 1;
            self.bytes_allocated += new_len - memory.len;
        }
        return res;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *TestCountingAllocator = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(memory, alignment, ret_addr);
    }
};

test "expandDirtySet propagates parent, reference, html-link, and mixed source-path include edges independent of page order" {
    const gpa = std.testing.allocator;

    const nodes = [_]graph_mod.Node{
        .{ .index = 0, .id = "a", .source_path = "a.md" },
        .{ .index = 1, .id = "b", .source_path = "b.md" },
        .{ .index = 2, .id = "c", .source_path = "c.md" },
        .{ .index = 3, .id = "d", .source_path = "d.md" },
        .{ .index = 4, .id = "e", .source_path = "e.md" },
        .{ .index = 5, .id = "untouched", .source_path = "untouched.md" },
    };

    var dep_index = dependency.DependencyIndex.init(gpa);
    defer dep_index.deinit();

    // a <-(parent)- b <-(reference)- c <-(include by source_path)- d <-(html_link)- e
    try dep_index.addDependency("b", "a", .parent);
    try dep_index.addDependency("c", "b", .reference);
    try dep_index.addDependency("d", "c.md", .include);
    try dep_index.addDependency("e", "d", .html_link);

    // Forward page order
    {
        const pages = [_]DurablePage{
            .{ .entity_id = "a", .source_path = "a.md", .output_path = "a.html" },
            .{ .entity_id = "b", .source_path = "b.md", .output_path = "b.html" },
            .{ .entity_id = "c", .source_path = "c.md", .output_path = "c.html" },
            .{ .entity_id = "d", .source_path = "d.md", .output_path = "d.html" },
            .{ .entity_id = "e", .source_path = "e.md", .output_path = "e.html" },
            .{ .entity_id = "untouched", .source_path = "untouched.md", .output_path = "untouched.html" },
        };
        var is_dirty = [_]bool{ true, false, false, false, false, false };
        try expandDirtySet(gpa, &is_dirty, &pages, &nodes, &dep_index);
        try std.testing.expectEqualSlices(bool, &[_]bool{ true, true, true, true, true, false }, &is_dirty);
    }

    // Reversed page order (seed sits last; previously missed mixed source-path edges)
    {
        const pages = [_]DurablePage{
            .{ .entity_id = "untouched", .source_path = "untouched.md", .output_path = "untouched.html" },
            .{ .entity_id = "e", .source_path = "e.md", .output_path = "e.html" },
            .{ .entity_id = "d", .source_path = "d.md", .output_path = "d.html" },
            .{ .entity_id = "c", .source_path = "c.md", .output_path = "c.html" },
            .{ .entity_id = "b", .source_path = "b.md", .output_path = "b.html" },
            .{ .entity_id = "a", .source_path = "a.md", .output_path = "a.html" },
        };
        var is_dirty = [_]bool{ false, false, false, false, false, true };
        try expandDirtySet(gpa, &is_dirty, &pages, &nodes, &dep_index);
        try std.testing.expectEqualSlices(bool, &[_]bool{ false, true, true, true, true, true }, &is_dirty);
    }
}

test "expandDirtySet preserves duplicate entity_id first-writer-wins across single and multi-affected paths" {
    const gpa = std.testing.allocator;

    const nodes = [_]graph_mod.Node{
        .{ .index = 0, .id = "dup", .source_path = "dup-1.md" },
        .{ .index = 1, .id = "target", .source_path = "target.md" },
    };
    var dep_index = dependency.DependencyIndex.init(gpa);
    defer dep_index.deinit();
    try dep_index.addDependency("dup", "target", .reference);

    const pages = [_]DurablePage{
        .{ .entity_id = "dup", .source_path = "dup-1.md", .output_path = "dup.html" },
        .{ .entity_id = "dup", .source_path = "dup-2.md", .output_path = "dup.html" },
        .{ .entity_id = "target", .source_path = "target.md", .output_path = "target.html" },
    };

    // Multi-affected (target + dup): only the first "dup" page index is marked.
    {
        var is_dirty = [_]bool{ false, false, true };
        try expandDirtySet(gpa, &is_dirty, &pages, &nodes, &dep_index);
        try std.testing.expectEqualSlices(bool, &[_]bool{ true, false, true }, &is_dirty);
    }

    // Single-affected (dup-1 directly): still first-writer-wins.
    {
        var is_dirty = [_]bool{ false, true, false };
        var empty_deps = dependency.DependencyIndex.init(gpa);
        defer empty_deps.deinit();
        const dup_nodes = [_]graph_mod.Node{
            .{ .index = 0, .id = "dup", .source_path = "dup-2.md" },
        };
        try expandDirtySet(gpa, &is_dirty, &pages, &dup_nodes, &empty_deps);
        try std.testing.expectEqualSlices(bool, &[_]bool{ true, true, false }, &is_dirty);
    }
}

test "expandDirtySet ring cascade stays allocation-light and does not re-walk expansion-marked pages" {
    const gpa = std.testing.allocator;
    const sizes = [_]usize{ 128, 256 };

    for (sizes) |n| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();

        const pages = try a.alloc(DurablePage, n);
        const nodes = try a.alloc(graph_mod.Node, n);
        for (0..n) |i| {
            const id = try std.fmt.allocPrint(a, "page-{d}", .{i});
            const src = try std.fmt.allocPrint(a, "page-{d}.md", .{i});
            const out = try std.fmt.allocPrint(a, "page-{d}.html", .{i});
            pages[i] = .{ .entity_id = id, .source_path = src, .output_path = out };
            nodes[i] = .{ .index = @intCast(i), .id = id, .source_path = src };
        }

        var dep_index = dependency.DependencyIndex.init(gpa);
        defer dep_index.deinit();
        const ring_len = n - 1;
        for (0..n) |i| {
            if (i > 0) try dep_index.addDependency(nodes[i].id, nodes[0].id, .parent);
            const next_idx = if (i == n - 1) 0 else (i + 1) % ring_len;
            try dep_index.addDependency(nodes[i].id, nodes[next_idx].id, .reference);
            try dep_index.addDependency(nodes[i].id, nodes[0].id, .reference);
        }

        const is_dirty = try gpa.alloc(bool, n);
        defer gpa.free(is_dirty);

        // 1. Unchanged build (0 dirty seeds): zero allocations.
        @memset(is_dirty, false);
        var zero_counter: TestCountingAllocator = .{ .backing = gpa };
        try expandDirtySet(zero_counter.allocator(), is_dirty, pages, nodes, &dep_index);
        try std.testing.expectEqual(@as(usize, 0), zero_counter.alloc_calls);
        for (is_dirty) |d| try std.testing.expect(!d);

        // 2. All-dirty build (e.g. cold or shared include): zero allocations.
        @memset(is_dirty, true);
        var all_counter: TestCountingAllocator = .{ .backing = gpa };
        try expandDirtySet(all_counter.allocator(), is_dirty, pages, nodes, &dep_index);
        try std.testing.expectEqual(@as(usize, 0), all_counter.alloc_calls);
        for (is_dirty) |d| try std.testing.expect(d);

        // 3. True unreferenced leaf: marks only leaf and skips by_entity_id map.
        @memset(is_dirty, false);
        is_dirty[n - 1] = true;
        var leaf_counter: TestCountingAllocator = .{ .backing = gpa };
        try expandDirtySet(leaf_counter.allocator(), is_dirty, pages, nodes, &dep_index);
        for (is_dirty, 0..) |d, i| try std.testing.expectEqual(i == n - 1, d);
        try std.testing.expect(leaf_counter.alloc_calls <= 6);

        // 4. Worst-case ring cascade seeded at index 0 (every other page sits
        //    later in page order, which previously triggered O(N^2) re-walks
        //    and per-page string allocations).
        @memset(is_dirty, false);
        is_dirty[0] = true;
        var ring_counter: TestCountingAllocator = .{ .backing = gpa };
        try expandDirtySet(ring_counter.allocator(), is_dirty, pages, nodes, &dep_index);
        for (is_dirty) |d| try std.testing.expect(d);
        // Only O(1) container allocations (seeds, lookup, affected/visited,
        // stack growth, by_entity_id) — never O(N) or O(N^2) per-page copies.
        try std.testing.expect(ring_counter.alloc_calls <= 16);
    }
}

test "prior sitemap ownership reads pre-hardening migration paths" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, ".boris-cache");
    try tmp.dir.writeFile(io, .{
        .sub_path = sitemap_ownership_path,
        .data = ".BORIS-CACHE/sitemap.xml\n",
    });
    var prior = try readPriorSitemapOwnership(io, gpa, tmp.dir);
    defer prior.deinit(gpa);
    try std.testing.expect(prior.marker_present);
    try std.testing.expectEqualStrings(".BORIS-CACHE/sitemap.xml", prior.path.?);

    // The historical reader still rejects paths that were invalid or reserved
    // under the pre-hardening byte-exact rules.
    try tmp.dir.writeFile(io, .{
        .sub_path = sitemap_ownership_path,
        .data = ".boris-cache/sitemap.xml\n",
    });
    try std.testing.expectError(error.SitemapOwnershipCorrupt, readPriorSitemapOwnership(io, gpa, tmp.dir));

    try tmp.dir.writeFile(io, .{
        .sub_path = sitemap_ownership_path,
        .data = "../sitemap.xml\n",
    });
    try std.testing.expectError(error.SitemapOwnershipCorrupt, readPriorSitemapOwnership(io, gpa, tmp.dir));
}
