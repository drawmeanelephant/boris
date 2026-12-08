const std = @import("std");
const graph_mod = @import("graph.zig");
const dependency = @import("dependency.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

/// Fixed renderer/cache format version constant.
///
/// Bumped when rendered bytes, fingerprint inputs or manifest semantics
/// change. Page fingerprints fold a fixed-size shared content digest (reused by
/// heading harvest) instead of rehashing raw source/include/reference/adapter
/// inputs; older manifests force a one-time cold rebuild.
pub const CACHE_FORMAT_VERSION = "boris-cache-v5-content-digest";

/// Hash a u64 length prefix in fixed little-endian (host-independent).
fn updateLen(hasher: *Sha256, len: u64) void {
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, len, .little);
    hasher.update(&buf);
}

/// SHA-256 of published HTML (or any) bytes for content-addressed output freshness.
pub fn hashBytes(bytes: []const u8) [32]u8 {
    var hasher = Sha256.init(.{});
    hasher.update(bytes);
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}

/// Lowercase hex encoding of a 32-byte digest (stable, deterministic).
pub fn hexDigest(digest: [32]u8) [64]u8 {
    const hex_chars = "0123456789abcdef";
    var out: [64]u8 = undefined;
    for (digest, 0..) |b, i| {
        out[i * 2] = hex_chars[b >> 4];
        out[i * 2 + 1] = hex_chars[b & 0x0f];
    }
    return out;
}

/// Compute a deterministic fingerprint for an HTML page from:
/// - a fixed renderer/cache format version constant
/// - target configuration identity (name and layout path)
/// - normalized page identity (entity_id)
/// - source bytes
/// - resolved include dependency bytes, in stable dependency order
/// - resolved layout bytes
/// - optional site-nav material (when layout has graph chrome; empty otherwise)
/// - optional theme material (footer + referenced asset path/bytes; F9.1)
///
/// Ensures no timestamps, absolute paths, hostnames, pointer addresses,
/// random values, or unstable map iterations are factored in.
/// Length prefixes are little-endian u64 so digests match across endianness.
pub fn computePageFingerprint(
    target_name: []const u8,
    layout_path: []const u8,
    entity_id: []const u8,
    source_bytes: []const u8,
    include_deps: []const []const u8,
    layout_bytes: []const u8,
    site_nav_digest: []const u8,
) [32]u8 {
    return computePageFingerprintTheme(
        target_name,
        layout_path,
        entity_id,
        source_bytes,
        include_deps,
        layout_bytes,
        site_nav_digest,
        "",
    );
}

/// Same as `computePageFingerprint` plus optional theme material (footer and
/// referenced asset bytes). Empty `theme_material` preserves prior digests for
/// layouts without managed theme inputs.
pub fn computePageFingerprintTheme(
    target_name: []const u8,
    layout_path: []const u8,
    entity_id: []const u8,
    source_bytes: []const u8,
    include_deps: []const []const u8,
    layout_bytes: []const u8,
    site_nav_digest: []const u8,
    theme_material: []const u8,
) [32]u8 {
    return computePageFingerprintThemeInput(
        target_name,
        layout_path,
        entity_id,
        source_bytes,
        include_deps,
        layout_bytes,
        site_nav_digest,
        theme_material,
        "",
    );
}

/// Fingerprint with an optional input-adapter identity. Empty input material
/// preserves every Markdown-mode digest produced before Textile support.
pub fn computePageFingerprintThemeInput(
    target_name: []const u8,
    layout_path: []const u8,
    entity_id: []const u8,
    source_bytes: []const u8,
    include_deps: []const []const u8,
    layout_bytes: []const u8,
    site_nav_digest: []const u8,
    theme_material: []const u8,
    input_material: []const u8,
) [32]u8 {
    return computePageFingerprintThemeInputCounted(
        target_name,
        layout_path,
        entity_id,
        source_bytes,
        include_deps,
        layout_bytes,
        site_nav_digest,
        theme_material,
        input_material,
        null,
    );
}

/// Non-body per-page materials folded into full page fingerprints only (never
/// into the shared heading/content digest).
pub const PageExtraMaterials = struct {
    relation_material: []const u8 = "",
    output_profile: []const u8 = "",
    head_material: []const u8 = "",
};

/// Compute the deterministic shared digest over a page's heading- and
/// body-producing inputs:
/// - normalized page identity (`entity_id`)
/// - full source bytes (`source_bytes`)
/// - resolved transitive include dependency bytes, in stable sorted order
/// - sorted wiki reference target material (`ref_material`, so referenced page
///   title/path edits that alter rewritten heading text invalidate harvest)
/// - input-adapter identity (`input_material`; empty for Markdown, versioned
///   adapter id for Textile/Cooklang)
///
/// Shared by both the page fingerprint (which folds this fixed 32-byte digest
/// instead of rehashing full source/include bytes) and the heading-harvest
/// side-cache key (so layout/theme/nav/relation/head/profile changes never
/// over-invalidate heading harvest, while source/include/reference/adapter
/// changes always invalidate it).
///
/// When `hashed_bytes` is non-null, reports the exact byte count fed to SHA-256
/// (including 8-byte little-endian length prefixes) for truthful `hash_bytes`
/// accounting.
pub fn computePageContentDigestCounted(
    entity_id: []const u8,
    source_bytes: []const u8,
    include_deps: []const []const u8,
    ref_material: []const u8,
    input_material: []const u8,
    hashed_bytes: ?*u64,
) [32]u8 {
    var hasher = Sha256.init(.{});
    var total: u64 = 0;

    updateLen(&hasher, entity_id.len);
    hasher.update(entity_id);
    total += entity_id.len + 8;

    updateLen(&hasher, source_bytes.len);
    hasher.update(source_bytes);
    total += source_bytes.len + 8;

    updateLen(&hasher, include_deps.len);
    total += 8;
    for (include_deps) |inc_bytes| {
        updateLen(&hasher, inc_bytes.len);
        hasher.update(inc_bytes);
        total += inc_bytes.len + 8;
    }

    updateLen(&hasher, ref_material.len);
    hasher.update(ref_material);
    total += ref_material.len + 8;

    updateLen(&hasher, input_material.len);
    hasher.update(input_material);
    total += input_material.len + 8;

    if (hashed_bytes) |hb| hb.* = total;

    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}

/// Same as `computePageContentDigestCounted` without byte accounting.
pub fn computePageContentDigest(
    entity_id: []const u8,
    source_bytes: []const u8,
    include_deps: []const []const u8,
    ref_material: []const u8,
    input_material: []const u8,
) [32]u8 {
    return computePageContentDigestCounted(
        entity_id,
        source_bytes,
        include_deps,
        ref_material,
        input_material,
        null,
    );
}

/// Compute a deterministic page fingerprint by folding an already-computed
/// 32-byte `content_digest` (from `computePageContentDigestCounted`) with the
/// target-, layout-, chrome-, and profile-specific inputs.
///
/// When `hashed_bytes` is non-null, reports the exact byte count fed to this
/// hasher (callers add the `content_digest` byte count to account every hashed
/// payload byte truthfully).
pub fn computePageFingerprintFromContentDigestCounted(
    target_name: []const u8,
    layout_path: []const u8,
    content_digest: [32]u8,
    extra: PageExtraMaterials,
    layout_bytes: []const u8,
    site_nav_digest: []const u8,
    theme_material: []const u8,
    hashed_bytes: ?*u64,
) [32]u8 {
    var hasher = Sha256.init(.{});
    var total: u64 = 0;

    // 1. Format version (no length prefix)
    hasher.update(CACHE_FORMAT_VERSION);
    total += CACHE_FORMAT_VERSION.len;

    // 2. Target configuration identity
    updateLen(&hasher, target_name.len);
    hasher.update(target_name);
    total += target_name.len + 8;

    updateLen(&hasher, layout_path.len);
    hasher.update(layout_path);
    total += layout_path.len + 8;

    // 3. Shared page content digest (fixed 32 bytes: entity_id + source +
    //    transitive includes + wiki reference material + input adapter)
    hasher.update(&content_digest);
    total += content_digest.len;

    // 4. Optional per-page non-body materials (relations, output profile, head)
    updateLen(&hasher, extra.relation_material.len);
    hasher.update(extra.relation_material);
    total += extra.relation_material.len + 8;

    updateLen(&hasher, extra.output_profile.len);
    hasher.update(extra.output_profile);
    total += extra.output_profile.len + 8;

    updateLen(&hasher, extra.head_material.len);
    hasher.update(extra.head_material);
    total += extra.head_material.len + 8;

    // 5. Layout bytes
    updateLen(&hasher, layout_bytes.len);
    hasher.update(layout_bytes);
    total += layout_bytes.len + 8;

    // 6. Site nav digest — the fixed-size SHA-256 of the raw site nav
    // material, computed once per build (#727).
    updateLen(&hasher, site_nav_digest.len);
    hasher.update(site_nav_digest);
    total += site_nav_digest.len + 8;

    // 7. Theme material (F9.1) — footer + referenced assets.
    updateLen(&hasher, theme_material.len);
    hasher.update(theme_material);
    total += theme_material.len + 8;

    if (hashed_bytes) |hb| hb.* = total;

    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}

/// `computePageFingerprintThemeInput`, and when `hashed_bytes` is non-null it
/// also reports the exact byte count fed across both the shared content digest
/// and outer page fingerprint hashers so callers can account `hash_bytes`
/// truthfully. Kept in lockstep with the hashers so the counter can never drift
/// from the digest inputs.
pub fn computePageFingerprintThemeInputCounted(
    target_name: []const u8,
    layout_path: []const u8,
    entity_id: []const u8,
    source_bytes: []const u8,
    include_deps: []const []const u8,
    layout_bytes: []const u8,
    site_nav_digest: []const u8,
    theme_material: []const u8,
    input_material: []const u8,
    hashed_bytes: ?*u64,
) [32]u8 {
    var content_hashed: u64 = 0;
    const content_digest = computePageContentDigestCounted(
        entity_id,
        source_bytes,
        include_deps,
        "",
        input_material,
        &content_hashed,
    );
    var fp_hashed: u64 = 0;
    const digest = computePageFingerprintFromContentDigestCounted(
        target_name,
        layout_path,
        content_digest,
        .{},
        layout_bytes,
        site_nav_digest,
        theme_material,
        &fp_hashed,
    );
    if (hashed_bytes) |hb| hb.* = content_hashed + fp_hashed;
    return digest;
}

/// Calculate the page IDs affected by a changed source/layout/include path.
/// Build an affected-set query using the frozen reverse dependency index:
///   - changed page source -> that page and transitive reverse dependents
///   - changed include/layout path -> every transitive dependent page
///   - return sorted entity IDs with duplicates removed
///
/// The returned slice is owned by the caller and allocated using the provided allocator.
/// Entity-id / source-path → owning node id, built once and reused across many
/// `getAffectedPagesIndexed` calls.
///
/// The reverse walk needs to answer "is this key a page, and which one?" for
/// every endpoint it pops. Doing that with a linear scan over `nodes` makes an
/// incremental build quadratic in page count, because the walk runs once per
/// dirty page. Resolution order matches the original scan exactly: nodes are
/// visited in order, and within a node `id` is registered before `sourcePath`,
/// so the first node matching a key still wins.
pub const NodeLookup = struct {
    map: std.StringHashMapUnmanaged([]const u8) = .empty,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, nodes: []const graph_mod.Node) !NodeLookup {
        var self: NodeLookup = .{ .allocator = allocator };
        errdefer self.deinit();
        try self.map.ensureTotalCapacity(allocator, @intCast(nodes.len * 2));
        for (nodes) |node| {
            // Keys are borrowed from `nodes`; the lookup must not outlive them.
            if (!self.map.contains(node.id)) {
                self.map.putAssumeCapacity(node.id, node.id);
            }
            if (!self.map.contains(node.source_path)) {
                self.map.putAssumeCapacity(node.source_path, node.id);
            }
        }
        return self;
    }

    pub fn deinit(self: *NodeLookup) void {
        self.map.deinit(self.allocator);
    }

    /// Owning node id when `key` names a page by entity id or source path.
    pub fn pageId(self: *const NodeLookup, key: []const u8) ?[]const u8 {
        return self.map.get(key);
    }
};

pub fn getAffectedPages(
    allocator: std.mem.Allocator,
    changed_path: []const u8,
    nodes: []const graph_mod.Node,
    dep_index: *const dependency.DependencyIndex,
) ![]const []const u8 {
    var lookup = try NodeLookup.init(allocator, nodes);
    defer lookup.deinit();
    return getAffectedPagesIndexed(allocator, changed_path, &lookup, dep_index);
}

/// `getAffectedPages` with a caller-owned `NodeLookup`, so a caller running the
/// walk once per dirty page builds the index once instead of per call.
pub fn getAffectedPagesIndexed(
    allocator: std.mem.Allocator,
    changed_path: []const u8,
    lookup: *const NodeLookup,
    dep_index: *const dependency.DependencyIndex,
) ![]const []const u8 {
    var affected_ids: std.StringHashMapUnmanaged(void) = .empty;
    defer affected_ids.deinit(allocator);

    var visited: std.StringHashMapUnmanaged(void) = .empty;
    defer visited.deinit(allocator);

    var stack: std.ArrayList([]const u8) = .empty;
    defer stack.deinit(allocator);

    try stack.append(allocator, changed_path);

    while (stack.items.len > 0) {
        const curr = stack.pop().?;
        if (visited.contains(curr)) continue;
        try visited.put(allocator, curr, {});

        const resolved = lookup.pageId(curr);
        const is_page = resolved != null;
        const page_id: []const u8 = resolved orelse "";

        if (is_page) {
            try affected_ids.put(allocator, page_id, {});
            // Continue reverse walk so page→page (parent/reference) edges propagate.
            if (dep_index.reverse.get(page_id)) |dep_list| {
                for (dep_list.items) |dep| {
                    try stack.append(allocator, dep.path);
                }
            }
            // Also walk reverse keyed by source path when deps used path form.
            if (!std.mem.eql(u8, page_id, curr)) {
                if (dep_index.reverse.get(curr)) |dep_list| {
                    for (dep_list.items) |dep| {
                        try stack.append(allocator, dep.path);
                    }
                }
            }
        } else {
            if (dep_index.reverse.get(curr)) |dep_list| {
                for (dep_list.items) |dep| {
                    try stack.append(allocator, dep.path);
                }
            }
        }
    }

    var list: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (list.items) |item| allocator.free(item);
        list.deinit(allocator);
    }

    var it = affected_ids.iterator();
    while (it.next()) |entry| {
        try list.append(allocator, try allocator.dupe(u8, entry.key_ptr.*));
    }

    std.mem.sort([]const u8, list.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);

    return try list.toOwnedSlice(allocator);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "Same inputs produce the same key across runs" {
    const key1 = computePageFingerprint("default", "layouts/main.html", "guides/intro", "source data", &.{ "inc1", "inc2" }, "layout content", "");
    const key2 = computePageFingerprint("default", "layouts/main.html", "guides/intro", "source data", &.{ "inc1", "inc2" }, "layout content", "");
    try std.testing.expectEqualSlices(u8, &key1, &key2);
}

test "input adapter identity invalidates only explicit adapted fingerprints" {
    const legacy = computePageFingerprintTheme("default", "layout", "index", "source", &.{}, "layout bytes", "", "");
    const empty = computePageFingerprintThemeInput("default", "layout", "index", "source", &.{}, "layout bytes", "", "", "");
    const textile_v1 = computePageFingerprintThemeInput("default", "layout", "index", "source", &.{}, "layout bytes", "", "", "boris-textile-adapter-v1");
    try std.testing.expectEqualSlices(u8, &legacy, &empty);
    try std.testing.expect(!std.mem.eql(u8, &legacy, &textile_v1));
}

test "fingerprint length prefixes are little-endian fixed" {
    // Smoke: non-empty inputs still stable; endianness fixed via writeInt(.little).
    const key = computePageFingerprint("t", "l", "id", "s", &.{}, "L", "n");
    const key2 = computePageFingerprint("t", "l", "id", "s", &.{}, "L", "n");
    try std.testing.expectEqualSlices(u8, &key, &key2);
}

test "output digest helpers are deterministic and content-sensitive" {
    const a = hashBytes("hello");
    const b = hashBytes("hello");
    const c = hashBytes("hallo");
    try std.testing.expectEqualSlices(u8, &a, &b);
    try std.testing.expect(!std.mem.eql(u8, &a, &c));

    const ha = hexDigest(a);
    const hb = hexDigest(b);
    try std.testing.expectEqualSlices(u8, &ha, &hb);
    try std.testing.expectEqual(@as(usize, 64), ha.len);
    const hc = hexDigest(c);
    try std.testing.expect(!std.mem.eql(u8, &ha, &hc));
}

test "Source change changes only that page's key" {
    const key1 = computePageFingerprint("default", "layouts/main.html", "guides/intro", "source data", &.{ "inc1", "inc2" }, "layout content", "");
    const key2 = computePageFingerprint("default", "layouts/main.html", "guides/intro", "modified source", &.{ "inc1", "inc2" }, "layout content", "");

    try std.testing.expect(!std.mem.eql(u8, &key1, &key2));

    const key3 = computePageFingerprint("default", "layouts/main.html", "guides/outro", "source data", &.{ "inc1", "inc2" }, "layout content", "");
    try std.testing.expect(!std.mem.eql(u8, &key1, &key3));
}

test "Target configuration changes isolate page keys" {
    const key_prod = computePageFingerprint("prod", "layouts/main.html", "guides/intro", "source data", &.{ "inc1", "inc2" }, "layout content", "");
    const key_stage = computePageFingerprint("stage", "layouts/main.html", "guides/intro", "source data", &.{ "inc1", "inc2" }, "layout content", "");
    const key_ref = computePageFingerprint("prod", "layouts/ref.html", "guides/intro", "source data", &.{ "inc1", "inc2" }, "layout content", "");

    try std.testing.expect(!std.mem.eql(u8, &key_prod, &key_stage));
    try std.testing.expect(!std.mem.eql(u8, &key_prod, &key_ref));
}

test "theme material changes page fingerprint when present" {
    const base = computePageFingerprintTheme("default", "layouts/main.html", "index", "src", &.{}, "layout", "", "");
    const with_theme = computePageFingerprintTheme("default", "layouts/main.html", "index", "src", &.{}, "layout", "", "footer\x00assets");
    const same_empty = computePageFingerprint("default", "layouts/main.html", "index", "src", &.{}, "layout", "");
    try std.testing.expectEqualSlices(u8, &base, &same_empty);
    try std.testing.expect(!std.mem.eql(u8, &base, &with_theme));
}

test "shared content digest tracks heading inputs and stays invariant across layout chrome" {
    var content_bytes: u64 = 0;
    const base = computePageContentDigestCounted(
        "guides/target",
        "source body",
        &.{ "inc-a", "inc-b" },
        "ref\x00ref.html\x00Alpha\x00",
        "",
        &content_bytes,
    );
    const expected_bytes: u64 =
        (8 + "guides/target".len) +
        (8 + "source body".len) +
        (8 + (8 + "inc-a".len) + (8 + "inc-b".len)) +
        (8 + "ref\x00ref.html\x00Alpha\x00".len) +
        (8 + "".len);
    try std.testing.expectEqual(expected_bytes, content_bytes);

    // Every heading-producing input invalidates the shared digest.
    try std.testing.expect(!std.mem.eql(u8, &base, &computePageContentDigest("guides/other", "source body", &.{ "inc-a", "inc-b" }, "ref\x00ref.html\x00Alpha\x00", "")));
    try std.testing.expect(!std.mem.eql(u8, &base, &computePageContentDigest("guides/target", "edited body", &.{ "inc-a", "inc-b" }, "ref\x00ref.html\x00Alpha\x00", "")));
    try std.testing.expect(!std.mem.eql(u8, &base, &computePageContentDigest("guides/target", "source body", &.{ "inc-a", "inc-c" }, "ref\x00ref.html\x00Alpha\x00", "")));
    try std.testing.expect(!std.mem.eql(u8, &base, &computePageContentDigest("guides/target", "source body", &.{"inc-a"}, "ref\x00ref.html\x00Alpha\x00", "")));
    try std.testing.expect(!std.mem.eql(u8, &base, &computePageContentDigest("guides/target", "source body", &.{ "inc-a", "inc-b" }, "ref\x00ref.html\x00Beta\x00", "")));
    const textile_v1 = computePageContentDigest("guides/target", "source body", &.{ "inc-a", "inc-b" }, "ref\x00ref.html\x00Alpha\x00", "boris-textile-adapter-v1");
    const cook_v1 = computePageContentDigest("guides/target", "source body", &.{ "inc-a", "inc-b" }, "ref\x00ref.html\x00Alpha\x00", "boris-cooklang-seam-v1");
    const textile_v2 = computePageContentDigest("guides/target", "source body", &.{ "inc-a", "inc-b" }, "ref\x00ref.html\x00Alpha\x00", "boris-textile-adapter-v2");
    try std.testing.expect(!std.mem.eql(u8, &base, &textile_v1));
    try std.testing.expect(!std.mem.eql(u8, &base, &cook_v1));
    try std.testing.expect(!std.mem.eql(u8, &textile_v1, &cook_v1));
    try std.testing.expect(!std.mem.eql(u8, &textile_v1, &textile_v2));

    // Layout, nav, theme, relations, profile, and head changes alter only the
    // outer page fingerprint while reusing the identical content digest.
    const fp_base = computePageFingerprintFromContentDigestCounted("default", "layouts/main.html", base, .{}, "<html>{{content}}</html>", "nav-1", "theme-1", null);
    const fp_layout = computePageFingerprintFromContentDigestCounted("default", "layouts/main.html", base, .{}, "<html><main>{{content}}</main></html>", "nav-1", "theme-1", null);
    const fp_nav = computePageFingerprintFromContentDigestCounted("default", "layouts/main.html", base, .{}, "<html>{{content}}</html>", "nav-2", "theme-1", null);
    const fp_theme = computePageFingerprintFromContentDigestCounted("default", "layouts/main.html", base, .{}, "<html>{{content}}</html>", "nav-1", "theme-2", null);
    const fp_rel = computePageFingerprintFromContentDigestCounted("default", "layouts/main.html", base, .{ .relation_material = "rel" }, "<html>{{content}}</html>", "nav-1", "theme-1", null);
    const fp_prof = computePageFingerprintFromContentDigestCounted("default", "layouts/main.html", base, .{ .output_profile = "xhtml" }, "<html>{{content}}</html>", "nav-1", "theme-1", null);
    const fp_head = computePageFingerprintFromContentDigestCounted("default", "layouts/main.html", base, .{ .head_material = "<link>" }, "<html>{{content}}</html>", "nav-1", "theme-1", null);
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_layout));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_nav));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_theme));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_rel));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_prof));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_head));
}

test "Affected pages query scenarios" {
    const gpa = std.testing.allocator;

    var nodes = [_]graph_mod.Node{
        .{
            .index = 0,
            .id = "guides/intro",
            .source_path = "content/guides/intro.md",
        },
        .{
            .index = 1,
            .id = "guides/outro",
            .source_path = "content/guides/outro.md",
        },
        .{
            .index = 2,
            .id = "reference/index",
            .source_path = "content/reference/index.md",
        },
    };

    var dep_index = dependency.DependencyIndex.init(gpa);
    defer dep_index.deinit();

    try dep_index.addDependency("guides/intro", "layouts/main.html", .layout);
    try dep_index.addDependency("guides/intro", "includes/sidebar.html", .include);

    try dep_index.addDependency("guides/outro", "layouts/main.html", .layout);
    try dep_index.addDependency("guides/outro", "includes/sidebar.html", .include);

    try dep_index.addDependency("reference/index", "layouts/ref.html", .layout);

    try dep_index.addDependency("includes/sidebar.html", "includes/widget.html", .include);

    // page→page reference: intro references install-style id "guides/outro"
    try dep_index.addDependency("guides/intro", "guides/outro", .reference);

    {
        const affected = try getAffectedPages(gpa, "content/guides/intro.md", &nodes, &dep_index);
        defer {
            for (affected) |item| gpa.free(item);
            gpa.free(affected);
        }
        try std.testing.expectEqual(@as(usize, 1), affected.len);
        try std.testing.expectEqualStrings("guides/intro", affected[0]);
    }

    // Editing the reference *target* dirties the referrer (page→page reverse).
    {
        const affected = try getAffectedPages(gpa, "content/guides/outro.md", &nodes, &dep_index);
        defer {
            for (affected) |item| gpa.free(item);
            gpa.free(affected);
        }
        try std.testing.expectEqual(@as(usize, 2), affected.len);
        try std.testing.expectEqualStrings("guides/intro", affected[0]);
        try std.testing.expectEqualStrings("guides/outro", affected[1]);
    }

    {
        const affected = try getAffectedPages(gpa, "includes/widget.html", &nodes, &dep_index);
        defer {
            for (affected) |item| gpa.free(item);
            gpa.free(affected);
        }
        try std.testing.expectEqual(@as(usize, 2), affected.len);
        try std.testing.expectEqualStrings("guides/intro", affected[0]);
        try std.testing.expectEqualStrings("guides/outro", affected[1]);
    }

    {
        const affected = try getAffectedPages(gpa, "layouts/main.html", &nodes, &dep_index);
        defer {
            for (affected) |item| gpa.free(item);
            gpa.free(affected);
        }
        try std.testing.expectEqual(@as(usize, 2), affected.len);
        try std.testing.expectEqualStrings("guides/intro", affected[0]);
        try std.testing.expectEqualStrings("guides/outro", affected[1]);
    }

    {
        const affected = try getAffectedPages(gpa, "layouts/ref.html", &nodes, &dep_index);
        defer {
            for (affected) |item| gpa.free(item);
            gpa.free(affected);
        }
        try std.testing.expectEqual(@as(usize, 1), affected.len);
        try std.testing.expectEqualStrings("reference/index", affected[0]);
    }
}

test "Output ordering is stable" {
    const gpa = std.testing.allocator;

    var nodes = [_]graph_mod.Node{
        .{ .index = 0, .id = "z", .source_path = "content/z.md" },
        .{ .index = 1, .id = "a", .source_path = "content/a.md" },
        .{ .index = 2, .id = "m", .source_path = "content/m.md" },
    };

    var dep_index = dependency.DependencyIndex.init(gpa);
    defer dep_index.deinit();

    try dep_index.addDependency("z", "layouts/main.html", .layout);
    try dep_index.addDependency("a", "layouts/main.html", .layout);
    try dep_index.addDependency("m", "layouts/main.html", .layout);

    const affected = try getAffectedPages(gpa, "layouts/main.html", &nodes, &dep_index);
    defer {
        for (affected) |item| gpa.free(item);
        gpa.free(affected);
    }

    try std.testing.expectEqual(@as(usize, 3), affected.len);
    try std.testing.expectEqualStrings("a", affected[0]);
    try std.testing.expectEqualStrings("m", affected[1]);
    try std.testing.expectEqualStrings("z", affected[2]);
}
