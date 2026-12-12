const std = @import("std");
const Io = std.Io;
const page_mod = @import("page.zig");
const wikilink = @import("wikilink.zig");
const doclink = @import("doclink.zig");
const include_mod = @import("include.zig");
const json_out = @import("json_out.zig");
const cache_mod = @import("cache.zig");
const html_body = @import("html_body.zig");
const html_toc = @import("html_toc.zig");
const timings = @import("timings.zig");
const diag = @import("diag.zig");
const identity = @import("identity.zig");

const DurablePage = page_mod.DurablePage;

/// Side-cache format for heading harvest (separate from page manifest so
/// harvest-only format moves stay explicit). See #58, #1216.
/// v3 stores resolution-aware harvest keys composed once during fingerprinting
/// from the shared per-page content digest (entity_id + source + transitive
/// includes + wiki reference material + input adapter) and the fixed-size
/// documentation-link resolution digest. Each entry also carries a digest of
/// the cached id sequence, mixed with the entity id and that same harvest key,
/// so damage to cached ids cannot pass validation merely because the input key
/// matches. Pre-resolution v3 raw-content keys naturally miss once and are
/// rewritten; older v1/v2 files are ignored and cleanly reharvested once.
pub const HEADING_HARVEST_FORMAT = "boris-heading-harvest-v3";

pub const ParsedHeadingHarvestEntry = struct {
    entity_id: []const u8 = "",
    harvest_key: []const u8 = "",
    ids_digest: []const u8 = "",
    ids: []const []const u8 = &.{},
};

pub const ParsedHeadingHarvest = struct {
    format: []const u8 = "",
    entries: []ParsedHeadingHarvestEntry = &.{},
};

pub const HeadingHarvestWriteEntry = struct {
    entity_id: []u8,
    harvest_key: []u8,
    ids_digest: []u8,
    ids: [][]u8,
};

pub const HeadingHarvestSnapshot = struct {
    /// Owned entry records for the just-built index (needed pages only).
    entries: []HeadingHarvestWriteEntry,
    gpa: std.mem.Allocator,

    pub fn deinit(self: *HeadingHarvestSnapshot) void {
        for (self.entries) |*e| {
            self.gpa.free(e.entity_id);
            self.gpa.free(e.harvest_key);
            self.gpa.free(e.ids_digest);
            for (e.ids) |id| self.gpa.free(id);
            self.gpa.free(e.ids);
        }
        self.gpa.free(self.entries);
        self.* = undefined;
    }
};

/// Collect owned entity ids that are targets of any `[[entity#heading]]` in the site
/// (page bodies + transitive include bodies). Empty when no fragment links exist.
pub fn collectFragmentTargetSet(
    gpa: std.mem.Allocator,
    pages: []const DurablePage,
    source_bytes: []const []const u8,
    include_bytes: [][][]u8,
    include_paths: [][][]u8,
) !std.StringHashMapUnmanaged(void) {
    var targets: std.StringHashMapUnmanaged(void) = .empty;
    errdefer {
        var it = targets.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        targets.deinit(gpa);
    }

    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(gpa);
    var raw_ids: std.ArrayList([]const u8) = .empty;
    defer raw_ids.deinit(gpa);

    for (pages, 0..) |page, page_idx| {
        raw_ids.clearRetainingCapacity();
        seen.clearRetainingCapacity();

        const body = include_mod.bodyOfSource(source_bytes[page_idx]);
        var fail: wikilink.FailInfo = .{ .line_base = include_mod.lineBaseOfSource(source_bytes[page_idx]) };
        try wikilink.collectFragmentTargetIds(body, gpa, &raw_ids, &seen, &fail, page.source_path);

        const inc_owned = include_bytes[page_idx];
        const inc_paths = include_paths[page_idx];
        for (inc_owned, 0..) |inc_file, j| {
            const inc_body = include_mod.bodyOfSource(inc_file);
            try wikilink.collectFragmentTargetIds(inc_body, gpa, &raw_ids, &seen, &fail, inc_paths[j]);
        }

        for (raw_ids.items) |id| {
            // Dupe before insert: `id` is a view into source/include bytes, not
            // gpa-owned. Inserting it first and duping after would leave a
            // non-owned key in the map if the dupe fails, and the errdefer above
            // frees every key — an invalid free on the OOM path.
            if (targets.contains(id)) continue;
            const owned = try gpa.dupe(u8, id);
            errdefer gpa.free(owned);
            try targets.put(gpa, owned, {});
        }
    }
    return targets;
}

pub fn writeHeadingHarvestCache(allocator: std.mem.Allocator, writer: anytype, entries: []const HeadingHarvestWriteEntry) !void {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);
    try buf.appendSlice(allocator, "{\n  \"format\": ");
    try json_out.writeString(&buf, allocator, HEADING_HARVEST_FORMAT);
    try buf.appendSlice(allocator, ",\n  \"entries\": [\n");
    for (entries, 0..) |e, i| {
        try buf.appendSlice(allocator, "    {\n      \"entity_id\": ");
        try json_out.writeString(&buf, allocator, e.entity_id);
        try buf.appendSlice(allocator, ",\n      \"harvest_key\": ");
        try json_out.writeString(&buf, allocator, e.harvest_key);
        try buf.appendSlice(allocator, ",\n      \"ids_digest\": ");
        try json_out.writeString(&buf, allocator, e.ids_digest);
        try buf.appendSlice(allocator, ",\n      \"ids\": [");
        for (e.ids, 0..) |id, j| {
            try json_out.writeString(&buf, allocator, id);
            if (j + 1 < e.ids.len) try buf.appendSlice(allocator, ", ");
        }
        try buf.appendSlice(allocator, "]\n    }");
        if (i + 1 < entries.len) try buf.appendSlice(allocator, ",\n") else try buf.append(allocator, '\n');
    }
    try buf.appendSlice(allocator, "  ]\n}\n");
    try writer.writeAll(buf.items);
}

fn appendHarvestWriteEntry(
    gpa: std.mem.Allocator,
    write_list: *std.ArrayList(HeadingHarvestWriteEntry),
    entity_id: []const u8,
    harvest_key: []const u8,
    ids: []const []const u8,
) !void {
    const ent_id = try gpa.dupe(u8, entity_id);
    errdefer gpa.free(ent_id);
    const hk = try gpa.dupe(u8, harvest_key);
    errdefer gpa.free(hk);
    const digest_hex = cache_mod.hexDigest(cache_mod.computeHeadingHarvestIdsDigest(entity_id, harvest_key, ids));
    const ids_digest = try gpa.dupe(u8, &digest_hex);
    errdefer gpa.free(ids_digest);
    const ids_owned = try gpa.alloc([]u8, ids.len);
    var ids_filled: usize = 0;
    errdefer {
        for (ids_owned[0..ids_filled]) |id| gpa.free(id);
        gpa.free(ids_owned);
    }
    for (ids, 0..) |id, i| {
        ids_owned[i] = try gpa.dupe(u8, id);
        ids_filled = i + 1;
    }
    try write_list.append(gpa, .{
        .entity_id = ent_id,
        .harvest_key = hk,
        .ids_digest = ids_digest,
        .ids = ids_owned,
    });
}

/// Harvest Oliver-rendered heading ids for pages that are wiki-fragment targets.
/// Reuses the same pre-render + Oliver body pipeline as publish (no second slugger).
/// Wiki fragments are emitted but not validated here (index bootstrapping).
/// When no fragment links exist, returns an empty index (no render work).
///
/// When `harvest_keys` is non-null (incremental HTML builds), each page's
/// already-computed resolution-aware harvest key is reused without redundant
/// source/include/adapter hashing. When `prior_harvest` also
/// matches that key under `HEADING_HARVEST_FORMAT`, Oliver is skipped for that
/// page (#58). When `page_fragment_hits` is non-null, target ids are derived
/// directly from the hits captured during fingerprinting instead of rescanning
/// every page and include body. Source bytes always come from the shared
/// in-memory copy (`source_bytes`).
pub fn buildSiteHeadingIndex(
    io: Io,
    gpa: std.mem.Allocator,
    content_dir: Io.Dir,
    pages: []const DurablePage,
    nodes: []const @import("graph.zig").Node,
    source_bytes: []const []const u8,
    include_bytes: [][][]u8,
    include_paths: [][][]u8,
    input_format: identity.InputFormat,
    prior_harvest: ?*const ParsedHeadingHarvest,
    harvest_keys: ?[]const cache_mod.HeadingHarvestKey,
    page_fragment_hits: ?[]const std.ArrayList(wikilink.IdLoc),
    recorder: ?*timings.Recorder,
    sink: ?*diag.Collector,
    include_cache: ?*include_mod.IncludeCache,
) !struct { wikilink.HeadingIndex, HeadingHarvestSnapshot } {
    var index: wikilink.HeadingIndex = .{};
    errdefer index.deinit(gpa);

    var owned_needed: ?std.StringHashMapUnmanaged(void) = null;
    defer if (owned_needed) |*m| {
        var it = m.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        m.deinit(gpa);
    };
    var borrowed_needed: std.StringHashMapUnmanaged(void) = .empty;
    defer borrowed_needed.deinit(gpa);

    const needed: *const std.StringHashMapUnmanaged(void) = if (page_fragment_hits) |hits_per_page| blk: {
        for (hits_per_page) |hits| {
            for (hits.items) |loc| {
                if (loc.fragment == null) continue;
                // Keys view into shared source/include bytes (live for the build).
                try borrowed_needed.put(gpa, loc.id, {});
            }
        }
        break :blk &borrowed_needed;
    } else blk: {
        owned_needed = try collectFragmentTargetSet(gpa, pages, source_bytes, include_bytes, include_paths);
        break :blk &owned_needed.?;
    };

    var snapshot: HeadingHarvestSnapshot = .{ .entries = &.{}, .gpa = gpa };
    errdefer snapshot.deinit();

    if (needed.count() == 0) return .{ index, snapshot };

    // entity_id → prior entry (only meaningful when harvest keys are supplied).
    var prior_map: std.StringHashMapUnmanaged(*const ParsedHeadingHarvestEntry) = .empty;
    defer prior_map.deinit(gpa);
    if (harvest_keys != null) {
        if (prior_harvest) |ph| {
            if (std.mem.eql(u8, ph.format, HEADING_HARVEST_FORMAT)) {
                for (ph.entries) |*e| {
                    if (e.entity_id.len == 0 or e.harvest_key.len == 0 or e.ids_digest.len == 0) continue;
                    try prior_map.put(gpa, e.entity_id, e);
                }
            }
        }
    }

    var write_list: std.ArrayList(HeadingHarvestWriteEntry) = .empty;
    errdefer {
        for (write_list.items) |*e| {
            gpa.free(e.entity_id);
            gpa.free(e.harvest_key);
            gpa.free(e.ids_digest);
            for (e.ids) |id| gpa.free(id);
            gpa.free(e.ids);
        }
        write_list.deinit(gpa);
    }

    var doc_arena = std.heap.ArenaAllocator.init(gpa);
    defer doc_arena.deinit();

    // One shared wiki id→node map for every cache-miss re-render below (#726).
    var shared_wiki_map = if (nodes.len == 0) null else try wikilink.buildNodeMap(gpa, nodes);
    defer if (shared_wiki_map) |*m| m.deinit(gpa);
    var shared_doclink_map = if (nodes.len == 0) null else try doclink.buildSourceNodeMap(gpa, nodes);
    defer if (shared_doclink_map) |*m| m.deinit(gpa);

    if (harvest_keys) |keys| std.debug.assert(keys.len == pages.len);

    for (pages, 0..) |page, page_idx| {
        if (!needed.contains(page.entity_id)) continue;

        const key_hex_opt: ?[cache_mod.HEADING_HARVEST_KEY_HEX_BYTES]u8 = if (harvest_keys) |keys|
            cache_mod.hexHeadingHarvestKey(keys[page_idx])
        else
            null;

        // Cache hit: reuse prior ids only when both the input key and the
        // cached id-sequence integrity digest verify. A damaged ids array is
        // fail-safe cache miss: reharvest from the source instead of letting
        // cache metadata invert fragment validation.
        if (key_hex_opt) |key_hex| {
            if (prior_map.get(page.entity_id)) |prior| {
                if (std.mem.eql(u8, prior.harvest_key, &key_hex)) {
                    const prior_ids_digest = cache_mod.hexDigest(cache_mod.computeHeadingHarvestIdsDigest(page.entity_id, prior.harvest_key, prior.ids));
                    if (std.mem.eql(u8, prior.ids_digest, &prior_ids_digest)) {
                        if (recorder) |t| t.bump(.fast_path_hits, 1);
                        try index.putOwned(gpa, page.entity_id, prior.ids);
                        try appendHarvestWriteEntry(gpa, &write_list, page.entity_id, &key_hex, prior.ids);
                        continue;
                    }
                }
            }
        }

        _ = doc_arena.reset(.free_all);
        const source = source_bytes[page_idx];
        const html = try html_body.renderSource(io, gpa, content_dir, &doc_arena, source, page.source_path, page.output_path, .{
            .input_format = input_format,
            .nodes = nodes,
            .shared_node_map = if (shared_wiki_map) |*m| m else null,
            .shared_doclink_map = if (shared_doclink_map) |*m| m else null,
            // Do not validate fragments while building the index they depend on.
            .diagnostics = sink,
            .include_cache = include_cache,
        });

        var ids: std.ArrayList([]const u8) = .empty;
        defer {
            for (ids.items) |id| gpa.free(id);
            ids.deinit(gpa);
        }
        // collectHeadingIds allocates id copies on gpa (not the page arena).
        try html_toc.collectHeadingIds(gpa, html, &ids);
        try index.putOwned(gpa, page.entity_id, ids.items);

        if (key_hex_opt) |key_hex| {
            try appendHarvestWriteEntry(gpa, &write_list, page.entity_id, &key_hex, ids.items);
        }
    }

    if (write_list.items.len > 0) {
        // Deterministic entry order for the cache file.
        std.mem.sort(HeadingHarvestWriteEntry, write_list.items, {}, struct {
            fn less(_: void, a: HeadingHarvestWriteEntry, b: HeadingHarvestWriteEntry) bool {
                return std.mem.order(u8, a.entity_id, b.entity_id) == .lt;
            }
        }.less);

        snapshot.entries = try write_list.toOwnedSlice(gpa);
    } else {
        write_list.deinit(gpa);
    }
    return .{ index, snapshot };
}
