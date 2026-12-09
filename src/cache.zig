const std = @import("std");
const graph_mod = @import("graph.zig");
const dependency = @import("dependency.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

/// Fixed renderer/cache format version constant.
///
/// Bumped when rendered bytes, fingerprint inputs or manifest semantics
/// change. v6 folds a fixed-size shared per-page content digest (reused by
/// heading harvest) alongside the once-per-build constant layout/theme
/// digests (`boris-cache-v6-content-digest`). Older manifests force a single
/// cold rebuild.
pub const CACHE_FORMAT_VERSION = "boris-cache-v6-content-digest";

pub const CONTENT_DIGEST_DOMAIN = "boris-page:content";
pub const LAYOUT_DIGEST_DOMAIN = "boris-const:layout";
pub const NAV_DIGEST_DOMAIN = "boris-const:nav";
pub const THEME_DIGEST_DOMAIN = "boris-const:theme";

/// Hash a u64 length prefix in fixed little-endian (host-independent).
fn updateLen(hasher: *Sha256, len: u64) void {
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, len, .little);
    hasher.update(&buf);
}

/// SHA-256 of a build-constant fingerprint input (layout bytes, theme material).
/// The domain marker plus a u64 little-endian length prefix keep equal bytes
/// in different roles (or at different lengths) unambiguous across the
/// fingerprint scheme.
pub fn constantDigest(comptime domain: []const u8, bytes: []const u8) [32]u8 {
    return constantDigestCounted(domain, bytes, null);
}

/// `constantDigest`, and when `hashed_bytes` is non-null it also reports the
/// exact byte count fed to the hasher (domain marker + 8-byte length prefix +
/// payload bytes) so callers can account `hash_bytes` truthfully.
pub fn constantDigestCounted(
    comptime domain: []const u8,
    bytes: []const u8,
    hashed_bytes: ?*u64,
) [32]u8 {
    var hasher = Sha256.init(.{});
    hasher.update(domain);
    updateLen(&hasher, bytes.len);
    hasher.update(bytes);
    if (hashed_bytes) |hb| hb.* = domain.len + 8 + bytes.len;
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}

/// Mix a precomputed build-constant digest into a page fingerprint hasher.
/// The domain marker plus a fixed u64 length prefix keep the composition
/// explicit: a 32-byte digest is never confused with raw input bytes or with
/// another constant role.
fn updateConstantDigest(
    hasher: *Sha256,
    comptime domain: []const u8,
    digest: [32]u8,
    total: *u64,
) void {
    hasher.update(domain);
    updateLen(hasher, 32);
    hasher.update(&digest);
    total.* += domain.len + 8 + 32;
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
/// target-, layout-, chrome-, and profile-specific inputs, including
/// once-per-build constant digests for layout bytes and theme material.
///
/// When `hashed_bytes` is non-null, reports the exact byte count fed to this
/// hasher (callers add the `content_digest` byte count to account every hashed
/// payload byte truthfully).
pub fn computePageFingerprintFromDigestsCounted(
    target_name: []const u8,
    layout_path: []const u8,
    content_digest: [32]u8,
    extra: PageExtraMaterials,
    layout_digest: [32]u8,
    site_nav_digest: []const u8,
    theme_digest: ?[32]u8,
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
    updateConstantDigest(&hasher, CONTENT_DIGEST_DOMAIN, content_digest, &total);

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

    // 5. Layout bytes digest (build-constant; hashed once per build)
    updateConstantDigest(&hasher, LAYOUT_DIGEST_DOMAIN, layout_digest, &total);

    // 6. Site nav digest — the fixed-size SHA-256 of the raw site nav
    // material, computed once per build (#727). Only when non-empty so
    // content-only layouts keep prior optional gating.
    if (site_nav_digest.len > 0) {
        hasher.update(NAV_DIGEST_DOMAIN);
        updateLen(&hasher, site_nav_digest.len);
        hasher.update(site_nav_digest);
        total += NAV_DIGEST_DOMAIN.len + site_nav_digest.len + 8;
    }

    // 7. Theme material digest (F9.1) — footer + referenced assets; null keeps legacy gating.
    if (theme_digest) |d| {
        updateConstantDigest(&hasher, THEME_DIGEST_DOMAIN, d, &total);
    }

    if (hashed_bytes) |hb| hb.* = total;

    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}

/// Same as `computePageFingerprintThemeInput`, but accepts precomputed digests
/// for the build-constant layout and theme inputs so a multi-page build hashes
/// each distinct layout and theme payload once per build instead of once per
/// page. `layout_digest` is always mixed; `site_nav_digest` and `theme_digest`
/// are mixed only when present, preserving optional-input gating parity.
pub fn computePageFingerprintDigests(
    target_name: []const u8,
    layout_path: []const u8,
    entity_id: []const u8,
    source_bytes: []const u8,
    include_deps: []const []const u8,
    layout_digest: [32]u8,
    site_nav_digest: []const u8,
    theme_digest: ?[32]u8,
    input_material: []const u8,
) [32]u8 {
    return computePageFingerprintDigestsCounted(
        target_name,
        layout_path,
        entity_id,
        source_bytes,
        include_deps,
        layout_digest,
        site_nav_digest,
        theme_digest,
        input_material,
        null,
    );
}

/// `computePageFingerprintDigests`, and when `hashed_bytes` is non-null it
/// also reports the exact byte count fed across the shared content digest and
/// outer page fingerprint hashers so callers can account `hash_bytes`
/// truthfully. Kept in lockstep with the hashers so the counter can never drift
/// from the digest inputs.
pub fn computePageFingerprintDigestsCounted(
    target_name: []const u8,
    layout_path: []const u8,
    entity_id: []const u8,
    source_bytes: []const u8,
    include_deps: []const []const u8,
    layout_digest: [32]u8,
    site_nav_digest: []const u8,
    theme_digest: ?[32]u8,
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
    const digest = computePageFingerprintFromDigestsCounted(
        target_name,
        layout_path,
        content_digest,
        .{},
        layout_digest,
        site_nav_digest,
        theme_digest,
        &fp_hashed,
    );
    if (hashed_bytes) |hb| hb.* = content_hashed + fp_hashed;
    return digest;
}

/// `computePageFingerprintThemeInput`, and when `hashed_bytes` is non-null it
/// also reports the exact byte count fed to the hasher — including the
/// constant-digest hashes of `layout_bytes` and `theme_material` plus every
/// framed field in the page fingerprint — so callers can account `hash_bytes`
/// truthfully.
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
    var layout_hashed: u64 = 0;
    const layout_digest = constantDigestCounted(LAYOUT_DIGEST_DOMAIN, layout_bytes, &layout_hashed);
    var theme_hashed: u64 = 0;
    const theme_digest: ?[32]u8 = if (theme_material.len > 0)
        constantDigestCounted(THEME_DIGEST_DOMAIN, theme_material, &theme_hashed)
    else
        null;
    var page_hashed: u64 = 0;
    const digest = computePageFingerprintDigestsCounted(
        target_name,
        layout_path,
        entity_id,
        source_bytes,
        include_deps,
        layout_digest,
        site_nav_digest,
        theme_digest,
        input_material,
        &page_hashed,
    );
    if (hashed_bytes) |hb| hb.* = layout_hashed + theme_hashed + page_hashed;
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
    const layout_dig_1 = constantDigest(LAYOUT_DIGEST_DOMAIN, "<html>{{content}}</html>");
    const layout_dig_2 = constantDigest(LAYOUT_DIGEST_DOMAIN, "<html><main>{{content}}</main></html>");
    const theme_dig_1 = constantDigest(THEME_DIGEST_DOMAIN, "theme-1");
    const theme_dig_2 = constantDigest(THEME_DIGEST_DOMAIN, "theme-2");
    const fp_base = computePageFingerprintFromDigestsCounted("default", "layouts/main.html", base, .{}, layout_dig_1, "nav-1", theme_dig_1, null);
    const fp_layout = computePageFingerprintFromDigestsCounted("default", "layouts/main.html", base, .{}, layout_dig_2, "nav-1", theme_dig_1, null);
    const fp_nav = computePageFingerprintFromDigestsCounted("default", "layouts/main.html", base, .{}, layout_dig_1, "nav-2", theme_dig_1, null);
    const fp_theme = computePageFingerprintFromDigestsCounted("default", "layouts/main.html", base, .{}, layout_dig_1, "nav-1", theme_dig_2, null);
    const fp_rel = computePageFingerprintFromDigestsCounted("default", "layouts/main.html", base, .{ .relation_material = "rel" }, layout_dig_1, "nav-1", theme_dig_1, null);
    const fp_prof = computePageFingerprintFromDigestsCounted("default", "layouts/main.html", base, .{ .output_profile = "xhtml" }, layout_dig_1, "nav-1", theme_dig_1, null);
    const fp_head = computePageFingerprintFromDigestsCounted("default", "layouts/main.html", base, .{ .head_material = "<link>" }, layout_dig_1, "nav-1", theme_dig_1, null);
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_layout));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_nav));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_theme));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_rel));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_prof));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_head));
}

test "layout, nav, and theme changes invalidate constant-digest fingerprints" {
    const base = computePageFingerprintTheme("t", "l", "id", "s", &.{}, "layout bytes", "nav-digest", "theme bytes");
    const other_layout = computePageFingerprintTheme("t", "l", "id", "s", &.{}, "layout bytes v2", "nav-digest", "theme bytes");
    const other_nav = computePageFingerprintTheme("t", "l", "id", "s", &.{}, "layout bytes", "nav-digest-v2", "theme bytes");
    const other_theme = computePageFingerprintTheme("t", "l", "id", "s", &.{}, "layout bytes", "nav-digest", "theme bytes v2");
    try std.testing.expect(!std.mem.eql(u8, &base, &other_layout));
    try std.testing.expect(!std.mem.eql(u8, &base, &other_nav));
    try std.testing.expect(!std.mem.eql(u8, &base, &other_theme));
}

test "fingerprint composition mixes precomputed constant digests with domain separation" {
    var layout_hashed: u64 = 0;
    const layout_dig = constantDigestCounted(LAYOUT_DIGEST_DOMAIN, "layout bytes", &layout_hashed);
    var theme_hashed: u64 = 0;
    const theme_dig = constantDigestCounted(THEME_DIGEST_DOMAIN, "theme material", &theme_hashed);
    try std.testing.expectEqual(@as(u64, LAYOUT_DIGEST_DOMAIN.len + 8 + "layout bytes".len), layout_hashed);
    try std.testing.expectEqual(@as(u64, THEME_DIGEST_DOMAIN.len + 8 + "theme material".len), theme_hashed);

    // Raw-bytes wrapper and precomputed-digest path must agree bit-for-bit.
    var raw_hashed: u64 = 0;
    const raw = computePageFingerprintThemeInputCounted("t", "l", "id", "s", &.{}, "layout bytes", "nav-digest", "theme material", "", &raw_hashed);
    var page_hashed: u64 = 0;
    const dig = computePageFingerprintDigestsCounted("t", "l", "id", "s", &.{}, layout_dig, "nav-digest", theme_dig, "", &page_hashed);
    try std.testing.expectEqualSlices(u8, &raw, &dig);
    try std.testing.expectEqual(layout_hashed + theme_hashed + page_hashed, raw_hashed);

    // Identical raw bytes in different constant roles hash to distinct digests.
    const shared = "shared constant payload";
    const as_layout_dig = constantDigest(LAYOUT_DIGEST_DOMAIN, shared);
    const as_theme_dig = constantDigest(THEME_DIGEST_DOMAIN, shared);
    try std.testing.expect(!std.mem.eql(u8, &as_layout_dig, &as_theme_dig));

    // Presence vs absence of optional nav and theme digests remains distinct.
    const only_nav = computePageFingerprintDigests("t", "l", "id", "s", &.{}, layout_dig, &as_theme_dig, null, "");
    const only_theme = computePageFingerprintDigests("t", "l", "id", "s", &.{}, layout_dig, "", as_theme_dig, "");
    const neither = computePageFingerprintDigests("t", "l", "id", "s", &.{}, layout_dig, "", null, "");
    try std.testing.expect(!std.mem.eql(u8, &only_nav, &only_theme));
    try std.testing.expect(!std.mem.eql(u8, &only_nav, &neither));
    try std.testing.expect(!std.mem.eql(u8, &only_theme, &neither));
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
