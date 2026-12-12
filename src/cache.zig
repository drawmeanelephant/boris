const std = @import("std");
const graph_mod = @import("graph.zig");
const dependency = @import("dependency.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

/// Fixed renderer/cache format version constant.
///
/// Bumped when rendered bytes, fingerprint inputs or manifest semantics
/// change. v7 folds canonical documentation-link resolution state into the
/// outer page fingerprint (`boris-cache-v7-doclink-resolution`). Older
/// manifests force a single cold rebuild.
pub const CACHE_FORMAT_VERSION = "boris-cache-v7-doclink-resolution";

pub const CONTENT_DIGEST_DOMAIN = "boris-page:content";
pub const LAYOUT_DIGEST_DOMAIN = "boris-const:layout";
pub const NAV_DIGEST_DOMAIN = "boris-const:nav";
pub const THEME_DIGEST_DOMAIN = "boris-const:theme";
pub const HEADING_IDS_DIGEST_DOMAIN = "boris-heading-harvest:ids";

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

pub const DOCLINK_DIGEST_DOMAIN = "boris-const:doclink-resolution";

/// Documentation-link resolution material is absent when the scanner found no
/// canonical candidate state. Absence is explicit in the cache key/fingerprint
/// composition so pages without Markdown documentation links do no resolution
/// hashing at all; once present, the variable-length material is hashed exactly
/// once into this fixed-size domain-separated digest.
pub fn computeDoclinkResolutionDigestCounted(
    doclink_material: []const u8,
    hashed_bytes: ?*u64,
) ?[32]u8 {
    if (doclink_material.len == 0) {
        if (hashed_bytes) |hb| hb.* = 0;
        return null;
    }
    return constantDigestCounted(DOCLINK_DIGEST_DOMAIN, doclink_material, hashed_bytes);
}

pub const HEADING_HARVEST_KEY_BYTES = 65;
pub const HEADING_HARVEST_KEY_HEX_BYTES = HEADING_HARVEST_KEY_BYTES * 2;
pub const HeadingHarvestKey = [HEADING_HARVEST_KEY_BYTES]u8;

/// Compose the side-cache key for rendered heading harvest from fixed-size
/// digests. Byte 0 is the explicit presence tag for documentation-link
/// resolution state, bytes 1..32 are the shared content digest, and bytes
/// 33..64 are the domain-separated documentation-link resolution digest or zero
/// bytes when absent. Fixed positions keep those roles unambiguous, so a second
/// SHA-256 pass would repeat work without adding separation or freshness. Keys
/// written before resolution state was part of the derivation
/// naturally miss once, while unchanged inputs keep ordinary harvest reuse.
pub fn composeHeadingHarvestKey(
    content_digest: [32]u8,
    doclink_digest: ?[32]u8,
) HeadingHarvestKey {
    var key: HeadingHarvestKey = undefined;
    key[0] = if (doclink_digest == null) 0 else 1;
    @memcpy(key[1..33], &content_digest);
    if (doclink_digest) |digest| {
        @memcpy(key[33..65], &digest);
    } else {
        @memset(key[33..65], 0);
    }
    return key;
}

/// Lowercase hex encoding of a composed heading-harvest key.
pub fn hexHeadingHarvestKey(key: HeadingHarvestKey) [HEADING_HARVEST_KEY_HEX_BYTES]u8 {
    const hex_chars = "0123456789abcdef";
    var out: [HEADING_HARVEST_KEY_HEX_BYTES]u8 = undefined;
    for (key, 0..) |b, i| {
        out[i * 2] = hex_chars[b >> 4];
        out[i * 2 + 1] = hex_chars[b & 0x0f];
    }
    return out;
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

/// SHA-256 integrity digest for one heading-harvest cache entry. The entity
/// and harvest key are mixed with the length-prefixed id sequence so a damaged
/// or spliced ids array cannot be reused merely because the input key matches.
pub fn computeHeadingHarvestIdsDigest(
    entity_id: []const u8,
    harvest_key: []const u8,
    ids: []const []const u8,
) [32]u8 {
    var hasher = Sha256.init(.{});
    hasher.update(HEADING_IDS_DIGEST_DOMAIN);
    updateLen(&hasher, entity_id.len);
    hasher.update(entity_id);
    updateLen(&hasher, harvest_key.len);
    hasher.update(harvest_key);
    updateLen(&hasher, ids.len);
    for (ids) |id| {
        updateLen(&hasher, id.len);
        hasher.update(id);
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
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

/// Per-page materials folded into full page fingerprints only (never into the
/// shared heading/content digest).
pub const PageExtraMaterials = struct {
    relation_material: []const u8 = "",
    output_profile: []const u8 = "",
    head_material: []const u8 = "",
    doclink_digest: ?[32]u8 = null,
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

    if (extra.doclink_digest) |digest| {
        updateConstantDigest(&hasher, DOCLINK_DIGEST_DOMAIN, digest, &total);
    }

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
    nodes: []const graph_mod.Node = &.{},
    map: std.StringHashMapUnmanaged(usize) = .empty,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, nodes: []const graph_mod.Node) !NodeLookup {
        var self: NodeLookup = .{
            .nodes = nodes,
            .allocator = allocator,
        };
        errdefer self.deinit();
        if (nodes.len > 0) {
            const doubled = std.math.mul(usize, nodes.len, 2) catch return error.OutOfMemory;
            const cap = std.math.cast(u32, doubled) orelse return error.OutOfMemory;
            try self.map.ensureTotalCapacity(allocator, cap);
            for (nodes, 0..) |node, idx| {
                // Keys are borrowed from `nodes`; the lookup must not outlive them.
                if (!self.map.contains(node.id)) {
                    self.map.putAssumeCapacity(node.id, idx);
                }
                if (!self.map.contains(node.source_path)) {
                    self.map.putAssumeCapacity(node.source_path, idx);
                }
            }
        }
        return self;
    }

    pub fn deinit(self: *NodeLookup) void {
        self.map.deinit(self.allocator);
    }

    /// Index into `nodes` when `key` names a page by entity id or source path.
    pub fn nodeIndex(self: *const NodeLookup, key: []const u8) ?usize {
        return self.map.get(key);
    }

    /// Owning node id when `key` names a page by entity id or source path.
    pub fn pageId(self: *const NodeLookup, key: []const u8) ?[]const u8 {
        const idx = self.map.get(key) orelse return null;
        return self.nodes[idx].id;
    }
};

fn markAffectedNodesImpl(
    allocator: std.mem.Allocator,
    seeds: []const []const u8,
    lookup: *const NodeLookup,
    dep_index: *const dependency.DependencyIndex,
    affected_nodes: []bool,
    node_visits: ?*usize,
) !void {
    std.debug.assert(affected_nodes.len == lookup.nodes.len);
    if (seeds.len == 0) return;

    const visited_nodes = try allocator.alloc(bool, lookup.nodes.len);
    defer allocator.free(visited_nodes);
    @memset(visited_nodes, false);

    var visited_non_pages: std.StringHashMapUnmanaged(void) = .empty;
    defer visited_non_pages.deinit(allocator);

    var stack: std.ArrayList([]const u8) = .empty;
    defer stack.deinit(allocator);
    try stack.ensureTotalCapacity(allocator, seeds.len);
    for (seeds) |seed| {
        stack.appendAssumeCapacity(seed);
    }

    while (stack.items.len > 0) {
        const curr = stack.pop().?;

        if (lookup.nodeIndex(curr)) |node_idx| {
            if (visited_nodes[node_idx]) continue;
            visited_nodes[node_idx] = true;
            affected_nodes[node_idx] = true;
            if (node_visits) |v| v.* += 1;

            const node = lookup.nodes[node_idx];
            // Continue reverse walk so page→page (parent/reference) edges propagate.
            if (dep_index.reverse.get(node.id)) |dep_list| {
                try stack.ensureUnusedCapacity(allocator, dep_list.items.len);
                for (dep_list.items) |dep| {
                    stack.appendAssumeCapacity(dep.path);
                }
            }
            // Also walk reverse keyed by source path when deps used path form.
            if (!std.mem.eql(u8, node.id, node.source_path)) {
                if (dep_index.reverse.get(node.source_path)) |dep_list| {
                    try stack.ensureUnusedCapacity(allocator, dep_list.items.len);
                    for (dep_list.items) |dep| {
                        stack.appendAssumeCapacity(dep.path);
                    }
                }
            }
        } else {
            const gop = try visited_non_pages.getOrPut(allocator, curr);
            if (gop.found_existing) continue;
            if (dep_index.reverse.get(curr)) |dep_list| {
                try stack.ensureUnusedCapacity(allocator, dep_list.items.len);
                for (dep_list.items) |dep| {
                    stack.appendAssumeCapacity(dep.path);
                }
            }
        }
    }
}

/// Mark every node in `lookup.nodes` reachable via reverse dependencies from
/// any seed in `seeds` (page entity id, page source path, include path, or
/// layout path), using one shared walk without allocating/copying/sorting ids.
///
/// `affected_nodes` must have length `lookup.nodes.len`. Existing `true`
/// entries are preserved; each reachable page node is visited at most once and
/// walks reverse edges keyed by both `node.id` and `node.source_path`.
pub fn markAffectedNodesIndexed(
    allocator: std.mem.Allocator,
    seeds: []const []const u8,
    lookup: *const NodeLookup,
    dep_index: *const dependency.DependencyIndex,
    affected_nodes: []bool,
) !void {
    return markAffectedNodesImpl(allocator, seeds, lookup, dep_index, affected_nodes, null);
}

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
    const affected = try allocator.alloc(bool, lookup.nodes.len);
    defer allocator.free(affected);
    @memset(affected, false);

    try markAffectedNodesIndexed(allocator, &.{changed_path}, lookup, dep_index, affected);

    var count: usize = 0;
    for (affected) |is_hit| {
        if (is_hit) count += 1;
    }

    var list: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (list.items) |item| allocator.free(item);
        list.deinit(allocator);
    }
    try list.ensureTotalCapacity(allocator, count);

    for (affected, 0..) |is_hit, idx| {
        if (!is_hit) continue;
        list.appendAssumeCapacity(try allocator.dupe(u8, lookup.nodes[idx].id));
    }

    std.mem.sort([]const u8, list.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);

    if (list.items.len > 1) {
        var write: usize = 1;
        for (list.items[1..]) |item| {
            if (std.mem.eql(u8, list.items[write - 1], item)) {
                allocator.free(item);
            } else {
                list.items[write] = item;
                write += 1;
            }
        }
        list.items.len = write;
    }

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

test "heading harvest ids digest is deterministic and tamper-sensitive" {
    const ids = [_][]const u8{ "alpha", "beta" };
    const key = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    const base = computeHeadingHarvestIdsDigest("guides/target", key, &ids);
    const same = computeHeadingHarvestIdsDigest("guides/target", key, &ids);
    try std.testing.expectEqualSlices(u8, &base, &same);
    const base_hex = hexDigest(base);
    // Contract vector: domain bytes, then fixed little-endian u64 lengths and
    // bytes for entity, key, id count, and each ordered id.
    try std.testing.expectEqualStrings("f671611196a8f66d5cfcecd03e0e23871cea66908f2cd328da808b46225549c1", &base_hex);

    const damaged = [_][]const u8{ "alpha", "gamma" };
    try std.testing.expect(!std.mem.eql(u8, &base, &computeHeadingHarvestIdsDigest("guides/target", key, &damaged)));
    try std.testing.expect(!std.mem.eql(u8, &base, &computeHeadingHarvestIdsDigest("guides/other", key, &ids)));
    try std.testing.expect(!std.mem.eql(u8, &base, &computeHeadingHarvestIdsDigest("guides/target", "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff", &ids)));

    const reordered = [_][]const u8{ "beta", "alpha" };
    try std.testing.expect(!std.mem.eql(u8, &base, &computeHeadingHarvestIdsDigest("guides/target", key, &reordered)));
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
    const fp_doclink = computePageFingerprintFromDigestsCounted("default", "layouts/main.html", base, .{ .doclink_digest = constantDigest(DOCLINK_DIGEST_DOMAIN, "resolved") }, layout_dig_1, "nav-1", theme_dig_1, null);
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_layout));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_nav));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_theme));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_rel));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_prof));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_head));
    try std.testing.expect(!std.mem.eql(u8, &fp_base, &fp_doclink));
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

test "markAffectedNodesIndexed handles mixed id/source-path chains and preserves pre-marked nodes" {
    const gpa = std.testing.allocator;

    const nodes = [_]graph_mod.Node{
        .{ .index = 0, .id = "alpha", .source_path = "content/alpha.md" },
        .{ .index = 1, .id = "beta", .source_path = "content/beta.md" },
        .{ .index = 2, .id = "gamma", .source_path = "content/gamma.md" },
        .{ .index = 3, .id = "delta", .source_path = "content/delta.md" },
        .{ .index = 4, .id = "isolated", .source_path = "content/isolated.md" },
    };

    var dep_index = dependency.DependencyIndex.init(gpa);
    defer dep_index.deinit();

    // beta references alpha by entity id; gamma depends on beta by source path;
    // delta includes a shared fragment that references gamma by entity id.
    try dep_index.addDependency("beta", "alpha", .reference);
    try dep_index.addDependency("gamma", "content/beta.md", .include);
    try dep_index.addDependency("includes/snip.md", "gamma", .reference);
    try dep_index.addDependency("delta", "includes/snip.md", .include);

    var lookup = try NodeLookup.init(gpa, &nodes);
    defer lookup.deinit();

    // Direct marking preserves pre-existing true entries (isolated) and expands
    // even when the seed node is already true in affected_nodes.
    var affected = [_]bool{ true, false, false, false, true };
    var visits: usize = 0;
    try markAffectedNodesImpl(gpa, &.{"content/alpha.md"}, &lookup, &dep_index, &affected, &visits);
    try std.testing.expectEqualSlices(bool, &[_]bool{ true, true, true, true, true }, &affected);
    try std.testing.expectEqual(@as(usize, 4), visits);

    // getAffectedPages matches the same transitive closure across mixed key forms.
    const ids = try getAffectedPagesIndexed(gpa, "content/alpha.md", &lookup, &dep_index);
    defer {
        for (ids) |id| gpa.free(id);
        gpa.free(ids);
    }
    try std.testing.expectEqual(@as(usize, 4), ids.len);
    try std.testing.expectEqualStrings("alpha", ids[0]);
    try std.testing.expectEqualStrings("beta", ids[1]);
    try std.testing.expectEqualStrings("delta", ids[2]);
    try std.testing.expectEqualStrings("gamma", ids[3]);

    // Seeding a node via both its entity id and source path visits it once.
    var dual_affected = [_]bool{ false, false, false, false, false };
    var dual_visits: usize = 0;
    try markAffectedNodesImpl(gpa, &.{ "delta", "content/delta.md" }, &lookup, &dep_index, &dual_affected, &dual_visits);
    try std.testing.expectEqualSlices(bool, &[_]bool{ false, false, false, true, false }, &dual_affected);
    try std.testing.expectEqual(@as(usize, 1), dual_visits);
}

test "markAffectedNodesIndexed visits every ring node at most once across single and multi-seed walks" {
    const gpa = std.testing.allocator;
    const n: usize = 64;

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const nodes = try a.alloc(graph_mod.Node, n);
    const all_seeds = try a.alloc([]const u8, n);
    for (0..n) |i| {
        const id = try std.fmt.allocPrint(a, "page-{d}", .{i});
        const src = try std.fmt.allocPrint(a, "page-{d}.md", .{i});
        nodes[i] = .{ .index = @intCast(i), .id = id, .source_path = src };
        all_seeds[i] = src;
    }

    var dep_index = dependency.DependencyIndex.init(gpa);
    defer dep_index.deinit();

    // Benchmark-style topology: 0..(n-2) ring plus parent/ref edges to page-0,
    // and page-(n-1) as an unreferenced leaf child of page-0.
    const ring_len = n - 1;
    for (0..n) |i| {
        if (i > 0) try dep_index.addDependency(nodes[i].id, nodes[0].id, .parent);
        const next_idx = if (i == n - 1) 0 else (i + 1) % ring_len;
        try dep_index.addDependency(nodes[i].id, nodes[next_idx].id, .reference);
        try dep_index.addDependency(nodes[i].id, nodes[0].id, .reference);
    }

    var lookup = try NodeLookup.init(gpa, nodes);
    defer lookup.deinit();

    // Single cascade seed walks every node exactly once.
    const single_affected = try gpa.alloc(bool, n);
    defer gpa.free(single_affected);
    @memset(single_affected, false);
    var single_visits: usize = 0;
    try markAffectedNodesImpl(gpa, &.{nodes[n - 2].source_path}, &lookup, &dep_index, single_affected, &single_visits);
    for (single_affected) |hit| try std.testing.expect(hit);
    try std.testing.expectEqual(n, single_visits);

    // Passing every node as a seed shares one visited set: still exactly n visits.
    const multi_affected = try gpa.alloc(bool, n);
    defer gpa.free(multi_affected);
    @memset(multi_affected, false);
    var multi_visits: usize = 0;
    try markAffectedNodesImpl(gpa, all_seeds, &lookup, &dep_index, multi_affected, &multi_visits);
    for (multi_affected) |hit| try std.testing.expect(hit);
    try std.testing.expectEqual(n, multi_visits);

    // Unreferenced leaf visits only itself.
    const leaf_affected = try gpa.alloc(bool, n);
    defer gpa.free(leaf_affected);
    @memset(leaf_affected, false);
    var leaf_visits: usize = 0;
    try markAffectedNodesImpl(gpa, &.{nodes[n - 1].source_path}, &lookup, &dep_index, leaf_affected, &leaf_visits);
    for (leaf_affected, 0..) |hit, i| try std.testing.expectEqual(i == n - 1, hit);
    try std.testing.expectEqual(@as(usize, 1), leaf_visits);
}

test "getAffectedPages deduplicates synthetic duplicate node ids" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{ .index = 0, .id = "dup", .source_path = "a.md" },
        .{ .index = 1, .id = "dup", .source_path = "b.md" },
    };
    var dep_index = dependency.DependencyIndex.init(gpa);
    defer dep_index.deinit();
    try dep_index.addDependency("a.md", "shared.md", .include);
    try dep_index.addDependency("b.md", "shared.md", .include);

    const affected = try getAffectedPages(gpa, "shared.md", &nodes, &dep_index);
    defer {
        for (affected) |item| gpa.free(item);
        gpa.free(affected);
    }
    try std.testing.expectEqual(@as(usize, 1), affected.len);
    try std.testing.expectEqualStrings("dup", affected[0]);
}

test "heading harvest keys compose fixed digests and track doclink resolution" {
    const content = computePageContentDigest("id", "source", &.{}, "", "");
    const empty_key = composeHeadingHarvestKey(content, null);
    const missing_digest = computeDoclinkResolutionDigestCounted("missing", null);
    const resolved_digest = computeDoclinkResolutionDigestCounted("resolved", null);
    const missing_key = composeHeadingHarvestKey(content, missing_digest);
    const resolved_key = composeHeadingHarvestKey(content, resolved_digest);
    const repeat_key = composeHeadingHarvestKey(content, resolved_digest);

    try std.testing.expectEqual(@as(u8, 0), empty_key[0]);
    try std.testing.expectEqualSlices(u8, &content, empty_key[1..33]);
    try std.testing.expectEqual(@as(u8, 1), missing_key[0]);
    try std.testing.expectEqualSlices(u8, &missing_digest.?, missing_key[33..65]);
    try std.testing.expect(!std.mem.eql(u8, &empty_key, &missing_key));
    try std.testing.expect(!std.mem.eql(u8, &missing_key, &resolved_key));
    try std.testing.expectEqualSlices(u8, &resolved_key, &repeat_key);

    var empty_hashed: u64 = 1;
    try std.testing.expect(computeDoclinkResolutionDigestCounted("", &empty_hashed) == null);
    try std.testing.expectEqual(@as(u64, 0), empty_hashed);
    var resolved_hashed: u64 = 0;
    _ = computeDoclinkResolutionDigestCounted("resolved", &resolved_hashed);
    try std.testing.expectEqual(@as(u64, DOCLINK_DIGEST_DOMAIN.len + 8 + "resolved".len), resolved_hashed);
}
