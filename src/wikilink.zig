//! Boris-mediated wiki-links (`[[entity-id]]` / `[[entity-id|label]]` /
//! `[[entity-id#heading]]` / `[[entity-id#heading|label]]`).
//!
//! Resolved against the frozen page graph by entity id **before** rendering.
//! Optional heading fragments match Oliver-rendered `id` attributes on the
//! target page (see `docs/contracts/heading-ids.md`). Fence- and
//! inline-code-aware: links inside Markdown code stay literal.
//!
//! Normative: `docs/contracts/includes-and-wiki-links.md`,
//! `docs/contracts/heading-ids.md`.

const std = @import("std");
const graph_mod = @import("graph.zig");
const identity = @import("identity.zig");
const doclink = @import("doclink.zig");
const diag = @import("diag.zig");
const include_mod = @import("include.zig");

pub const WikiError = error{
    ReferenceSyntax,
    ReferenceMissing,
    OutOfMemory,
    PathError,
};

/// Same owned-buffer FailInfo as includes (detail + optional locus path).
pub const FailInfo = include_mod.FailInfo;

pub const WikiHit = struct {
    entity_id: []const u8,
    /// Exact rendered heading `id` when `[[entity#fragment]]`; null for page-only.
    fragment: ?[]const u8,
    label: ?[]const u8,
    offset: usize,
    end: usize,
    line: u32,
    column: u32,
};

/// Per-entity set of Oliver-rendered heading ids (views or owned — caller owns lifetime).
pub const HeadingIndex = struct {
    /// entity_id → list of unique heading id strings for that page.
    map: std.StringHashMapUnmanaged([]const []const u8) = .empty,

    pub fn deinit(self: *HeadingIndex, allocator: std.mem.Allocator) void {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            // Keys and id slices are owned when built by compile helpers.
            allocator.free(entry.key_ptr.*);
            for (entry.value_ptr.*) |id| allocator.free(id);
            allocator.free(entry.value_ptr.*);
        }
        self.map.deinit(allocator);
        self.* = .{};
    }

    pub fn putOwned(
        self: *HeadingIndex,
        allocator: std.mem.Allocator,
        entity_id: []const u8,
        ids: []const []const u8,
    ) !void {
        const key = try allocator.dupe(u8, entity_id);
        errdefer allocator.free(key);
        const owned_ids = try allocator.alloc([]const u8, ids.len);
        errdefer allocator.free(owned_ids);
        var filled: usize = 0;
        errdefer {
            for (owned_ids[0..filled]) |id| allocator.free(id);
        }
        for (ids, 0..) |id, i| {
            owned_ids[i] = try allocator.dupe(u8, id);
            filled = i + 1;
        }
        const gop = try self.map.getOrPut(allocator, key);
        if (gop.found_existing) {
            // Replace previous set.
            allocator.free(gop.key_ptr.*);
            for (gop.value_ptr.*) |old| allocator.free(old);
            allocator.free(gop.value_ptr.*);
            gop.key_ptr.* = key;
            gop.value_ptr.* = owned_ids;
        } else {
            gop.key_ptr.* = key;
            gop.value_ptr.* = owned_ids;
        }
    }

    /// Outcome of a fragment membership probe. Distinguishes "this page is not
    /// in the index at all" from "the page is indexed but has no such heading",
    /// so diagnostics can name the right thing (see `checkFragment`).
    pub const Lookup = enum { ok, unknown_entity, unknown_fragment };

    pub fn lookup(self: *const HeadingIndex, entity_id: []const u8, fragment: []const u8) Lookup {
        const ids = self.map.get(entity_id) orelse return .unknown_entity;
        for (ids) |id| {
            if (std.mem.eql(u8, id, fragment)) return .ok;
        }
        return .unknown_fragment;
    }

    pub fn has(self: *const HeadingIndex, entity_id: []const u8, fragment: []const u8) bool {
        return self.lookup(entity_id, fragment) == .ok;
    }
};

fn atLineStart(body: []const u8, i: usize) bool {
    if (i == 0) return true;
    return body[i - 1] == '\n';
}

fn fenceAtLineStart(body: []const u8, i: usize) ?struct { u8, usize } {
    if (!atLineStart(body, i)) return null;
    var j = i;
    // Optional indent up to 3 spaces (CommonMark).
    var spaces: usize = 0;
    while (j < body.len and body[j] == ' ' and spaces < 3) : ({
        j += 1;
        spaces += 1;
    }) {}
    if (j >= body.len) return null;
    const ch = body[j];
    if (ch != '`' and ch != '~') return null;
    var run: usize = 0;
    while (j + run < body.len and body[j + run] == ch) : (run += 1) {}
    if (run < 3) return null;
    // Info string may follow; we only need the marker.
    return .{ ch, run };
}

/// True when a line-start fence opener appears in body[from..to]. A
/// would-be inline-code span must not cross one: the closer search would
/// otherwise swallow the fence opener and let fenced content be scanned as
/// real wiki-links.
fn fenceOpenerInRange(body: []const u8, from: usize, to: usize) bool {
    var j = from;
    while (j < to) : (j += 1) {
        if (atLineStart(body, j) and fenceAtLineStart(body, j) != null) return true;
    }
    return false;
}

fn lineEndIndex(body: []const u8, i: usize) usize {
    var j = i;
    while (j < body.len and body[j] != '\n') : (j += 1) {}
    return j;
}

/// Only wiki delimiters stop the token. The shared identity validator
/// checks the complete path, including punctuation and UTF-8.
fn isEntityIdChar(c: u8) bool {
    return switch (c) {
        '[', ']', '#', '|', '\r', '\n' => false,
        else => true,
    };
}

fn setFail(fail_out: ?*FailInfo, body: []const u8, offset: usize, detail_s: []const u8, locus_s: []const u8) void {
    if (fail_out) |f| f.setAt(body, offset, detail_s, locus_s);
}

fn hexNibble(n: u4) u8 {
    return "0123456789ABCDEF"[n];
}

/// Percent-encode a fragment for a Markdown link destination (RFC 3986 unreserved stay plain).
fn appendEncodedFragment(out: *std.ArrayList(u8), allocator: std.mem.Allocator, fragment: []const u8) !void {
    for (fragment) |c| {
        const unreserved = (c >= 'A' and c <= 'Z') or
            (c >= 'a' and c <= 'z') or
            (c >= '0' and c <= '9') or
            c == '-' or c == '.' or c == '_' or c == '~';
        if (unreserved) {
            try out.append(allocator, c);
        } else {
            try out.append(allocator, '%');
            try out.append(allocator, hexNibble(@intCast(c >> 4)));
            try out.append(allocator, hexNibble(@intCast(c & 0xf)));
        }
    }
}

/// Scan body for wiki-links outside fences. Views into `body`.
/// On syntax errors, fills `fail_out` when provided.
/// `locus_path` is the content-root path of this body (page or include fragment).
pub fn scanWikiLinks(
    body: []const u8,
    allocator: std.mem.Allocator,
    out: *std.ArrayList(WikiHit),
    fail_out: ?*FailInfo,
    locus_path: []const u8,
) WikiError!void {
    var i: usize = 0;
    var fence_ch: u8 = 0;
    var fence_run: usize = 0;

    while (i < body.len) {
        if (atLineStart(body, i)) {
            if (fenceAtLineStart(body, i)) |f| {
                const ch = f[0];
                const run = f[1];
                if (fence_ch == 0) {
                    fence_ch = ch;
                    fence_run = run;
                    i = lineEndIndex(body, i);
                    if (i < body.len and body[i] == '\n') i += 1;
                    continue;
                } else if (ch == fence_ch and run >= fence_run) {
                    fence_ch = 0;
                    fence_run = 0;
                    i = lineEndIndex(body, i);
                    if (i < body.len and body[i] == '\n') i += 1;
                    continue;
                }
            }
        }

        if (fence_ch != 0) {
            i += 1;
            continue;
        }

        if (body[i] == '`') {
            if (include_mod.inlineCodeSpanEnd(body, i)) |end| {
                if (fenceOpenerInRange(body, i, end)) {
                    i += include_mod.backtickRunLength(body, i);
                } else {
                    i = end;
                }
            } else {
                i += include_mod.backtickRunLength(body, i);
            }
            continue;
        }

        if (i + 3 <= body.len and body[i] == '[' and body[i + 1] == '[') {
            const start = i;
            i += 2;
            const id_start = i;
            while (i < body.len and isEntityIdChar(body[i])) : (i += 1) {}
            if (i == id_start) {
                setFail(fail_out, body, start, "", locus_path);
                return error.ReferenceSyntax;
            }
            const entity_id = body[id_start..i];
            if (!identity.validateEntityId(entity_id)) {
                setFail(fail_out, body, start, entity_id, locus_path);
                return error.ReferenceSyntax;
            }

            var fragment: ?[]const u8 = null;
            if (i < body.len and body[i] == '#') {
                i += 1;
                const frag_start = i;
                while (i < body.len) : (i += 1) {
                    const c = body[i];
                    if (c == '|' or (c == ']' and i + 1 < body.len and body[i + 1] == ']')) break;
                    if (c == '\n' or c == '\r' or c == ']') {
                        setFail(fail_out, body, start, entity_id, locus_path);
                        return error.ReferenceSyntax;
                    }
                }
                if (i == frag_start) {
                    // Empty fragment: [[entity#]] or [[entity#|label]]
                    setFail(fail_out, body, start, entity_id, locus_path);
                    return error.ReferenceSyntax;
                }
                fragment = body[frag_start..i];
            }

            var label: ?[]const u8 = null;
            if (i < body.len and body[i] == '|') {
                i += 1;
                const lab_start = i;
                while (i < body.len and !(body[i] == ']' and i + 1 < body.len and body[i + 1] == ']')) : (i += 1) {
                    if (body[i] == '\n' or body[i] == '\r') {
                        setFail(fail_out, body, start, entity_id, locus_path);
                        return error.ReferenceSyntax;
                    }
                }
                if (i == lab_start) {
                    setFail(fail_out, body, start, entity_id, locus_path);
                    return error.ReferenceSyntax;
                }
                label = body[lab_start..i];
            }

            if (i + 1 >= body.len or body[i] != ']' or body[i + 1] != ']') {
                setFail(fail_out, body, start, entity_id, locus_path);
                return error.ReferenceSyntax;
            }
            i += 2;
            const lc = include_mod.lineColAt(body, start);
            try out.append(allocator, .{
                .entity_id = entity_id,
                .fragment = fragment,
                .label = label,
                .offset = start,
                .end = i,
                .line = lc.line,
                .column = lc.column,
            });
            continue;
        }
        i += 1;
    }
}

pub fn buildNodeMap(allocator: std.mem.Allocator, nodes: []const graph_mod.Node) !NodeMap {
    var map: NodeMap = .{};
    errdefer map.deinit(allocator);
    try map.ensureTotalCapacity(allocator, @intCast(nodes.len));
    for (nodes) |n| {
        const gop = try map.getOrPut(allocator, n.id);
        if (!gop.found_existing) gop.value_ptr.* = n;
    }
    return map;
}

fn findNodeMap(map: *const NodeMap, id: []const u8) ?graph_mod.Node {
    return map.get(id);
}

/// Bounded Levenshtein distance between `a` and `b`, or null when the distance
/// provably exceeds `allowed`. `scratch` needs `2 * (max(b.len, a.len) + 1)`
/// bytes of usize cells.
fn boundedEditDistance(scratch: []usize, a: []const u8, b: []const u8, allowed: usize) ?usize {
    if (a.len > b.len + allowed or b.len > a.len + allowed) return null;
    const width = b.len + 1;
    if (scratch.len < 2 * width) return null;
    var prev = scratch[0..width];
    var cur = scratch[width .. 2 * width];
    for (0..width) |j| prev[j] = j;
    for (a, 0..) |ca, i| {
        cur[0] = i + 1;
        var row_min = cur[0];
        for (b, 0..) |cb, j| {
            const sub = prev[j] + @as(usize, if (ca == cb) 0 else 1);
            const del = prev[j + 1] + 1;
            const ins = cur[j] + 1;
            const v = @min(sub, @min(del, ins));
            cur[j + 1] = v;
            if (v < row_min) row_min = v;
        }
        // Whole row already over budget → final distance cannot come back down.
        if (row_min > allowed) return null;
        const tmp = prev;
        prev = cur;
        cur = tmp;
    }
    const dist = prev[b.len];
    return if (dist <= allowed) dist else null;
}

/// Nearest existing entity id for did-you-mean diagnostics (#742).
///
/// Deterministic by construction: the lowest bounded edit distance wins and
/// ties break toward the lexicographically smaller id, so hash-map iteration
/// order cannot leak into output. The per-candidate allowance is relative to
/// the longer id (capped) so unrelated targets never produce noise hints.
/// Returns an id borrowed from `ids`; callers must copy before freeing them.
pub fn nearestId(allocator: std.mem.Allocator, ids: []const []const u8, target: []const u8) ?[]const u8 {
    if (ids.len == 0 or target.len == 0) return null;

    var max_len: usize = target.len;
    for (ids) |id| {
        if (id.len > max_len) max_len = id.len;
    }
    const scratch = allocator.alloc(usize, 2 * (max_len + 1)) catch return null;
    defer allocator.free(scratch);

    var best: ?[]const u8 = null;
    var best_dist: usize = 0;
    for (ids) |id| {
        const allowed = @max(@as(usize, 1), @min(@as(usize, 8), @max(target.len, id.len) / 3));
        const dist = boundedEditDistance(scratch, target, id, allowed) orelse continue;
        const better = best == null or dist < best_dist or
            (dist == best_dist and std.mem.order(u8, id, best.?) == .lt);
        if (better) {
            best = id;
            best_dist = dist;
        }
    }
    return best;
}

fn nearestNodeId(allocator: std.mem.Allocator, node_map: *const NodeMap, target: []const u8) ?[]const u8 {
    if (node_map.count() == 0) return null;
    var keys = std.ArrayList([]const u8).empty;
    defer keys.deinit(allocator);
    keys.ensureTotalCapacity(allocator, node_map.count()) catch return null;
    var it = node_map.keyIterator();
    while (it.next()) |key| keys.appendAssumeCapacity(key.*);
    return nearestId(allocator, keys.items, target);
}

/// Nearest existing entity id among frozen graph nodes, for producers that
/// hold the node list directly (pipeline dependency scans).
pub fn nearestNodeIdInNodes(
    allocator: std.mem.Allocator,
    nodes: []const graph_mod.Node,
    target: []const u8,
) ?[]const u8 {
    if (nodes.len == 0) return null;
    var ids = std.ArrayList([]const u8).empty;
    defer ids.deinit(allocator);
    ids.ensureTotalCapacity(allocator, nodes.len) catch return null;
    for (nodes) |n| ids.appendAssumeCapacity(n.id);
    return nearestId(allocator, ids.items, target);
}

fn appendUniqueIdLocHashed(
    locs: *std.ArrayList(IdLoc),
    seen: *std.StringHashMapUnmanaged(void),
    allocator: std.mem.Allocator,
    loc: IdLoc,
) !void {
    const gop = try seen.getOrPut(allocator, loc.id);
    if (gop.found_existing) return;
    try locs.append(allocator, loc);
}

fn appendEscapedMdLabel(out: *std.ArrayList(u8), allocator: std.mem.Allocator, label: []const u8) !void {
    // Minimal: escape `]` and `\` in link text.
    for (label) |c| {
        if (c == '\\' or c == ']') {
            try out.append(allocator, '\\');
        }
        try out.append(allocator, c);
    }
}

/// Options for wiki rewrite / reference validation.
pub const ResolveOptions = struct {
    /// When non-null, used to validate fragment membership.
    /// When null and `validate_fragments` is true, any fragment fails closed.
    heading_index: ?*const HeadingIndex = null,
    /// When true, fragments require a heading index + membership (fail closed).
    /// Set false only while bootstrapping the heading index (emit, do not check).
    validate_fragments: bool = true,
    /// When non-null, link destinations are absolute canonical web URLs
    /// (`base_url ++ "/" ++ html_output_path`) instead of hrefs relative to
    /// `current_output_path`. Consumers that publish the Markdown *outside*
    /// the site — the Nostr NIP-23 projection — need links that resolve from
    /// anywhere, since a relative href has no meaning in a reader client.
    /// `null` keeps the site's relative hrefs byte-for-byte. `base_url`
    /// carries no trailing slash.
    base_url: ?[]const u8 = null,
    /// When non-null, fragment-bearing hits are appended here during the same
    /// body scan so callers can build and validate against a heading index
    /// after fingerprinting (#1216). Views into the scanned bodies.
    fragment_hits: ?*std.ArrayList(IdLoc) = null,
    /// Optional per-body frontmatter line shifts matching `bodies.len` in
    /// `referenceMaterialMulti*`. When non-null, each body uses its own shift
    /// for scanning, captured `fragment_hits`, and error diagnostics.
    body_line_bases: ?[]const u32 = null,
};

fn failFragmentDetail(
    fail_out: ?*FailInfo,
    line: u32,
    column: u32,
    entity_id: []const u8,
    frag: []const u8,
    locus: []const u8,
) void {
    if (fail_out) |f| {
        var detail_buf: [include_mod.max_fail_str]u8 = undefined;
        const detail = std.fmt.bufPrint(&detail_buf, "{s}#{s}", .{ entity_id, frag }) catch entity_id;
        f.set(line, column, detail, locus);
    }
}

fn checkFragment(
    opts: ResolveOptions,
    entity_id: []const u8,
    frag: []const u8,
    line: u32,
    column: u32,
    locus: []const u8,
    fail_out: ?*FailInfo,
) WikiError!void {
    if (!opts.validate_fragments) return;
    const idx = opts.heading_index orelse {
        failFragmentDetail(fail_out, line, column, entity_id, frag, locus);
        return error.ReferenceMissing;
    };
    switch (idx.lookup(entity_id, frag)) {
        .ok => {},
        .unknown_fragment => {
            failFragmentDetail(fail_out, line, column, entity_id, frag, locus);
            return error.ReferenceMissing;
        },
        .unknown_entity => {
            // The page itself is absent from the index, which (every indexed
            // fragment target being a real PageDb page) means the entity does
            // not exist. Report the missing ENTITY, not a missing heading on a
            // page that was never there. Detail without '#' selects the
            // page-graph message in `messageFor`, matching the render path.
            if (fail_out) |f| f.set(line, column, entity_id, locus);
            return error.ReferenceMissing;
        },
    }
}

/// Validate previously captured fragment hits against a heading index. Used by
/// callers that build the index after fingerprinting (#1216). Mirrors
/// `checkFragment` diagnostics exactly: an unknown entity is reported without
/// the fragment so the message names the missing page, and an unknown fragment
/// names the `entity#fragment` pair.
pub fn validateFragmentHits(
    hits: []const IdLoc,
    heading_index: *const HeadingIndex,
    fail_out: ?*FailInfo,
) WikiError!void {
    for (hits) |loc| {
        const frag = loc.fragment orelse continue;
        switch (heading_index.lookup(loc.id, frag)) {
            .ok => {},
            .unknown_fragment => {
                if (fail_out) |f| {
                    var hit_fail: FailInfo = .{ .line_base = loc.line_base };
                    failFragmentDetail(&hit_fail, loc.line, loc.column, loc.id, frag, loc.locus);
                    f.* = hit_fail;
                }
                return error.ReferenceMissing;
            },
            .unknown_entity => {
                if (fail_out) |f| {
                    var hit_fail: FailInfo = .{ .line_base = loc.line_base };
                    hit_fail.set(loc.line, loc.column, loc.id, loc.locus);
                    f.* = hit_fail;
                }
                return error.ReferenceMissing;
            },
        }
    }
}

/// Rewrite wiki-links to Markdown links using frozen graph nodes.
/// `current_output_path` is the including page's HTML path (e.g. `guides/a.html`).
pub fn rewriteWikiLinks(
    allocator: std.mem.Allocator,
    body: []const u8,
    nodes: []const graph_mod.Node,
    current_output_path: []const u8,
    fail_out: ?*FailInfo,
) WikiError![]u8 {
    return rewriteWikiLinksOpts(allocator, body, nodes, current_output_path, fail_out, .{});
}

pub fn rewriteWikiLinksOpts(
    allocator: std.mem.Allocator,
    body: []const u8,
    nodes: []const graph_mod.Node,
    current_output_path: []const u8,
    fail_out: ?*FailInfo,
    opts: ResolveOptions,
) WikiError![]u8 {
    var hits: std.ArrayList(WikiHit) = .empty;
    defer hits.deinit(allocator);
    try scanWikiLinks(body, allocator, &hits, fail_out, "");

    if (hits.items.len == 0) {
        return try allocator.dupe(u8, body);
    }

    var node_map = try buildNodeMap(allocator, nodes);
    defer node_map.deinit(allocator);

    return rewriteWithNodeMap(allocator, body, hits.items, &node_map, current_output_path, fail_out, opts);
}

/// Id → node lookup over the frozen graph, reusable across pages of one build
/// (#726). Build once with `buildNodeMap` and pass to
/// `rewriteWikiLinksWithMapOpts`; contents must cover the same node list every
/// rendered page would otherwise receive.
pub const NodeMap = std.StringHashMapUnmanaged(graph_mod.Node);

/// Rewrite wiki links using a caller-shared map instead of rebuilding one per
/// page. Behaviorally identical to `rewriteWikiLinksOpts` over the same nodes.
pub fn rewriteWikiLinksWithMapOpts(
    allocator: std.mem.Allocator,
    body: []const u8,
    node_map: *const NodeMap,
    current_output_path: []const u8,
    fail_out: ?*FailInfo,
    opts: ResolveOptions,
) WikiError![]u8 {
    var hits: std.ArrayList(WikiHit) = .empty;
    defer hits.deinit(allocator);
    try scanWikiLinks(body, allocator, &hits, fail_out, "");

    if (hits.items.len == 0) {
        return try allocator.dupe(u8, body);
    }

    return rewriteWithNodeMap(allocator, body, hits.items, node_map, current_output_path, fail_out, opts);
}

fn rewriteWithNodeMap(
    allocator: std.mem.Allocator,
    body: []const u8,
    hits: []const WikiHit,
    node_map: *const NodeMap,
    current_output_path: []const u8,
    fail_out: ?*FailInfo,
    opts: ResolveOptions,
) WikiError![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var to_out: std.ArrayList(u8) = .empty;
    defer to_out.deinit(allocator);
    var copy_from: usize = 0;

    for (hits) |hit| {
        const node = findNodeMap(node_map, hit.entity_id) orelse {
            if (fail_out) |f| {
                f.set(hit.line, hit.column, hit.entity_id, "");
                if (nearestNodeId(allocator, node_map, hit.entity_id)) |s| f.setHint(s);
            }
            return error.ReferenceMissing;
        };

        if (hit.fragment) |frag| {
            try checkFragment(opts, hit.entity_id, frag, hit.line, hit.column, "", fail_out);
        }

        try out.appendSlice(allocator, body[copy_from..hit.offset]);

        to_out.clearRetainingCapacity();
        identity.appendHtmlOutputPath(&to_out, allocator, node.id) catch {
            if (fail_out) |f| f.set(hit.line, hit.column, hit.entity_id, "");
            return error.PathError;
        };

        try out.append(allocator, '[');
        try appendEscapedMdLabel(&out, allocator, hit.label orelse (node.title orelse node.id));
        try out.appendSlice(allocator, "](");
        const href_start = out.items.len;
        if (opts.base_url) |base| {
            try out.appendSlice(allocator, base);
            try out.append(allocator, '/');
            try out.appendSlice(allocator, to_out.items);
        } else {
            identity.appendRelativeHref(&out, allocator, current_output_path, to_out.items) catch {
                if (fail_out) |f| f.set(hit.line, hit.column, hit.entity_id, "");
                return error.PathError;
            };
        }
        if (hit.fragment) |frag| {
            try out.append(allocator, '#');
            try appendEncodedFragment(&out, allocator, frag);
        }
        const href = out.items[href_start..];
        if (!doclink.bareDestinationSafe(href)) {
            const quoted = try doclink.formatMarkdownDestination(allocator, href, false) orelse return error.PathError;
            defer allocator.free(quoted);
            out.shrinkRetainingCapacity(href_start);
            try out.appendSlice(allocator, quoted);
        }
        try out.append(allocator, ')');

        copy_from = hit.end;
    }
    try out.appendSlice(allocator, body[copy_from..]);
    return try out.toOwnedSlice(allocator);
}

/// First-seen location of a wiki entity id (for fingerprint diagnostics)
/// or a captured fragment-bearing hit for deferred fragment validation.
pub const IdLoc = struct {
    id: []const u8,
    line: u32,
    column: u32,
    /// Content-root path of the body that contained this hit (may be empty).
    locus: []const u8,
    /// Optional fragment for validation only (not part of fingerprint material).
    fragment: ?[]const u8 = null,
    /// Frontmatter line shift of the locus file that contained this hit.
    line_base: u32 = 0,
};

fn collectIdsFromBody(
    body: []const u8,
    body_path: []const u8,
    line_base: u32,
    allocator: std.mem.Allocator,
    locs: *std.ArrayList(IdLoc),
    seen: *std.StringHashMapUnmanaged(void),
    fail_out: ?*FailInfo,
    opts: ResolveOptions,
) WikiError!void {
    var hits: std.ArrayList(WikiHit) = .empty;
    defer hits.deinit(allocator);
    try scanWikiLinks(body, allocator, &hits, fail_out, body_path);
    for (hits.items) |h| {
        if (h.fragment) |frag| {
            try checkFragment(opts, h.entity_id, frag, h.line, h.column, body_path, fail_out);
            if (opts.fragment_hits) |fh| {
                try fh.append(allocator, .{
                    .id = h.entity_id,
                    .line = h.line,
                    .column = h.column,
                    .locus = body_path,
                    .fragment = h.fragment,
                    .line_base = line_base,
                });
            }
        }
        try appendUniqueIdLocHashed(locs, seen, allocator, .{
            .id = h.entity_id,
            .line = h.line,
            .column = h.column,
            .locus = body_path,
            .fragment = h.fragment,
            .line_base = line_base,
        });
    }
}

/// Collect unique entity ids that appear as wiki fragment targets in `body`.
/// Views into hits (entity_id slices view `body`); caller may need to dupe for long life.
pub fn collectFragmentTargetIds(
    body: []const u8,
    allocator: std.mem.Allocator,
    out: *std.ArrayList([]const u8),
    seen: *std.StringHashMapUnmanaged(void),
    fail_out: ?*FailInfo,
    locus_path: []const u8,
) WikiError!void {
    var hits: std.ArrayList(WikiHit) = .empty;
    defer hits.deinit(allocator);
    try scanWikiLinks(body, allocator, &hits, fail_out, locus_path);
    for (hits.items) |h| {
        if (h.fragment == null) continue;
        const gop = try seen.getOrPut(allocator, h.entity_id);
        if (gop.found_existing) continue;
        try out.append(allocator, h.entity_id);
    }
}

fn materialFromIdLocs(
    allocator: std.mem.Allocator,
    locs: []const IdLoc,
    nodes: []const graph_mod.Node,
    fail_out: ?*FailInfo,
) WikiError![]u8 {
    var node_map = try buildNodeMap(allocator, nodes);
    defer node_map.deinit(allocator);
    return materialFromIdLocsWithMap(allocator, locs, &node_map, fail_out);
}

fn materialFromIdLocsWithMap(
    allocator: std.mem.Allocator,
    locs: []const IdLoc,
    node_map: *const NodeMap,
    fail_out: ?*FailInfo,
) WikiError![]u8 {
    if (locs.len == 0) return try allocator.dupe(u8, "");

    const sorted = try allocator.alloc(IdLoc, locs.len);
    defer allocator.free(sorted);
    @memcpy(sorted, locs);
    std.mem.sort(IdLoc, sorted, {}, struct {
        fn less(_: void, a: IdLoc, b: IdLoc) bool {
            return std.mem.order(u8, a.id, b.id) == .lt;
        }
    }.less);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (sorted) |loc| {
        const node = findNodeMap(node_map, loc.id) orelse {
            if (fail_out) |f| {
                var hit_fail: FailInfo = .{ .line_base = loc.line_base };
                hit_fail.set(loc.line, loc.column, loc.id, loc.locus);
                if (nearestNodeId(allocator, node_map, loc.id)) |s| hit_fail.setHint(s);
                f.* = hit_fail;
            }
            return error.ReferenceMissing;
        };
        try out.appendSlice(allocator, loc.id);
        try out.append(allocator, 0);
        identity.appendHtmlOutputPath(&out, allocator, node.id) catch {
            if (fail_out) |f| {
                var hit_fail: FailInfo = .{ .line_base = loc.line_base };
                hit_fail.set(loc.line, loc.column, loc.id, loc.locus);
                f.* = hit_fail;
            }
            return error.PathError;
        };
        try out.append(allocator, 0);
        if (node.title) |t| try out.appendSlice(allocator, t);
        try out.append(allocator, 0);
    }
    return try out.toOwnedSlice(allocator);
}

/// Stable fingerprint material for referenced entities in one body (sorted by id).
pub fn referenceMaterial(
    allocator: std.mem.Allocator,
    body: []const u8,
    nodes: []const graph_mod.Node,
) WikiError![]u8 {
    return referenceMaterialMulti(allocator, &.{body}, null, nodes, null, .{});
}

/// Union wiki targets from multiple bodies (page + transitive include fragments).
/// Title/path renames of targets linked only via includes still dirty the parent.
///
/// `body_paths` is optional and, when non-null, must match `bodies.len`. Each path
/// is the content-root path of that body (page source or include fragment) so
/// missing-target diagnostics report the correct file + line/column.
pub fn referenceMaterialMulti(
    allocator: std.mem.Allocator,
    bodies: []const []const u8,
    body_paths: ?[]const []const u8,
    nodes: []const graph_mod.Node,
    fail_out: ?*FailInfo,
    opts: ResolveOptions,
) WikiError![]u8 {
    var node_map = try buildNodeMap(allocator, nodes);
    defer node_map.deinit(allocator);
    return referenceMaterialMultiWithMap(allocator, bodies, body_paths, &node_map, fail_out, opts);
}

/// Union wiki targets from multiple bodies using a caller-shared node map
/// (#727), so per-page fingerprint passes stop rebuilding it. Behaviorally
/// identical to `referenceMaterialMulti` over the same nodes.
pub fn referenceMaterialMultiWithMap(
    allocator: std.mem.Allocator,
    bodies: []const []const u8,
    body_paths: ?[]const []const u8,
    node_map: *const NodeMap,
    fail_out: ?*FailInfo,
    opts: ResolveOptions,
) WikiError![]u8 {
    if (body_paths) |paths| {
        if (paths.len != bodies.len) return error.PathError;
    }
    if (opts.body_line_bases) |bases| {
        if (bases.len != bodies.len) return error.PathError;
    }
    var locs: std.ArrayList(IdLoc) = .empty;
    defer locs.deinit(allocator);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(allocator);
    const default_line_base: u32 = if (fail_out) |f| f.line_base else 0;
    for (bodies, 0..) |body, i| {
        const path = if (body_paths) |paths| paths[i] else "";
        const line_base: u32 = if (opts.body_line_bases) |bases| bases[i] else default_line_base;
        var body_fail: FailInfo = .{ .line_base = line_base };
        const body_fail_ptr: ?*FailInfo = if (fail_out != null) &body_fail else null;
        collectIdsFromBody(body, path, line_base, allocator, &locs, &seen, body_fail_ptr, opts) catch |err| {
            if (fail_out) |f| f.* = body_fail;
            return err;
        };
    }
    return materialFromIdLocsWithMap(allocator, locs.items, node_map, fail_out);
}

pub fn errorCode(err: WikiError) diag.Code {
    return switch (err) {
        error.ReferenceSyntax => .EREFERENCESYNTAX,
        error.ReferenceMissing => .EREFERENCEMISSING,
        error.OutOfMemory => .EIO,
        error.PathError => .EINVALIDPATH,
    };
}

pub fn remediationFor(code: diag.Code) []const u8 {
    return switch (code) {
        .EREFERENCESYNTAX => "Use [[entity-id]], [[entity-id|label]], [[entity-id#heading-id]], or [[entity-id#heading-id|label]]; heading-id must be non-empty",
        .EREFERENCEMISSING => "Point the wiki-link at an existing page entity id, and if using #heading-id match a rendered heading id on that page",
        .EINVALIDPATH => "Fix the target entity id so its output path is valid",
        .EIO => "Check memory and path spelling",
        else => "Fix the wiki-link",
    };
}

fn messageFor(retain: std.mem.Allocator, err: WikiError, fail: *const FailInfo) ![]const u8 {
    const det = fail.detail();
    return switch (err) {
        error.ReferenceSyntax => if (det.len > 0)
            try std.fmt.allocPrint(retain, "malformed wiki-link near \"{s}\"", .{det})
        else
            try retain.dupe(u8, "malformed [[…]] wiki-link"),
        error.ReferenceMissing => blk: {
            const base = if (det.len > 0) base_msg: {
                if (std.mem.indexOfScalar(u8, det, '#')) |_| {
                    break :base_msg try std.fmt.allocPrint(retain, "wiki-link heading target \"{s}\" not found on the page", .{det});
                }
                break :base_msg try std.fmt.allocPrint(retain, "wiki-link target \"{s}\" not found in the page graph", .{det});
            } else try retain.dupe(u8, "wiki-link target not found in the page graph");
            const hint_s = fail.hint();
            if (hint_s.len == 0) break :blk base;
            break :blk try std.fmt.allocPrint(retain, "{s} (did you mean \"{s}\"?)", .{ base, hint_s });
        },
        error.OutOfMemory => try retain.dupe(u8, "out of memory while resolving wiki-links"),
        error.PathError => if (det.len > 0)
            try std.fmt.allocPrint(retain, "cannot build output path for wiki target \"{s}\"", .{det})
        else
            try retain.dupe(u8, "cannot build output path for wiki target"),
    };
}

/// Build a retain-owned diagnostic for a wiki-link failure.
/// When `fail.locus()` is non-empty (include fragment body), it is used as `source_path`.
pub fn makeDiagnostic(
    retain: std.mem.Allocator,
    err: WikiError,
    source_path: []const u8,
    fail: FailInfo,
) !diag.Diagnostic {
    const code = errorCode(err);
    const path = if (fail.locus().len > 0) fail.locus() else source_path;
    const det = fail.detail();
    return .{
        .severity = .error_,
        .code = code,
        .message = try messageFor(retain, err, &fail),
        .remediation = try retain.dupe(u8, remediationFor(code)),
        .source_path = try retain.dupe(u8, path),
        .line = fail.line,
        .column = fail.column,
        .id = if (det.len > 0) try retain.dupe(u8, det) else "",
    };
}

/// Print one structured wiki-link diagnostic to stderr via `diag.formatText`.
pub fn printDiagnostic(
    gpa: std.mem.Allocator,
    err: WikiError,
    source_path: []const u8,
    fail: FailInfo,
    sink: ?*diag.Collector,
) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const d = makeDiagnostic(arena.allocator(), err, source_path, fail) catch return;
    if (sink) |s| s.append(d);
    diag.printText(d, gpa);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "scanWikiLinks basic and fence skip" {
    const body =
        \\See [[guides/overview]] and [[guides/overview|Overview]].
        \\```
        \\[[fenced/skip]]
        \\```
        \\
    ;
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    try scanWikiLinks(body, std.testing.allocator, &list, null, "");
    try std.testing.expectEqual(@as(usize, 2), list.items.len);
    try std.testing.expectEqualStrings("guides/overview", list.items[0].entity_id);
    try std.testing.expect(list.items[0].label == null);
    try std.testing.expect(list.items[0].fragment == null);
    try std.testing.expectEqualStrings("Overview", list.items[1].label.?);
}

test "scanWikiLinks skips CommonMark-indented fences" {
    const body =
        \\[[guides/a]]
        \\   ```
        \\   [[fenced/skip]]
        \\   ```
        \\[[guides/b]]
        \\
    ;
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    try scanWikiLinks(body, std.testing.allocator, &list, null, "");
    try std.testing.expectEqual(@as(usize, 2), list.items.len);
    try std.testing.expectEqualStrings("guides/a", list.items[0].entity_id);
    try std.testing.expectEqualStrings("guides/b", list.items[1].entity_id);
}

test "scanWikiLinks unterminated indented fence extends to EOF" {
    const body =
        \\   ```
        \\   [[fenced/skip]]
        \\and this line is outside any span
        \\
    ;
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    try scanWikiLinks(body, std.testing.allocator, &list, null, "");
    try std.testing.expectEqual(@as(usize, 0), list.items.len);
}

test "scanWikiLinks backtick span does not cross an indented fence" {
    const body =
        \\` open
        \\   ```
        \\   [[fenced/skip]]
        \\   ```
        \\close `
        \\[[guides/after]]
        \\
    ;
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    try scanWikiLinks(body, std.testing.allocator, &list, null, "");
    try std.testing.expectEqual(@as(usize, 1), list.items.len);
    try std.testing.expectEqualStrings("guides/after", list.items[0].entity_id);
}

test "scanWikiLinks ignores matching inline code spans" {
    const body =
        \\[[guides/before]]`[[missing#]]`[[guides/after]]
        \\``[[missing/also]]``
        \\
    ;
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    try scanWikiLinks(body, std.testing.allocator, &list, null, "");
    try std.testing.expectEqual(@as(usize, 2), list.items.len);
    try std.testing.expectEqualStrings("guides/before", list.items[0].entity_id);
    try std.testing.expectEqualStrings("guides/after", list.items[1].entity_id);
}

test "scanWikiLinks fragment and label" {
    const body = "See [[guides/a#section-one]] and [[guides/a#code-x-y|Code]].";
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    try scanWikiLinks(body, std.testing.allocator, &list, null, "");
    try std.testing.expectEqual(@as(usize, 2), list.items.len);
    try std.testing.expectEqualStrings("guides/a", list.items[0].entity_id);
    try std.testing.expectEqualStrings("section-one", list.items[0].fragment.?);
    try std.testing.expectEqualStrings("code-x-y", list.items[1].fragment.?);
    try std.testing.expectEqualStrings("Code", list.items[1].label.?);
}

test "scanWikiLinks accepts UTF-8 entity ids (#883)" {
    const body = "See [[guides/café]] and [[notes/日本語#見出し|Notes]].";
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    try scanWikiLinks(body, std.testing.allocator, &list, null, "");
    try std.testing.expectEqual(@as(usize, 2), list.items.len);
    try std.testing.expectEqualStrings("guides/café", list.items[0].entity_id);
    try std.testing.expectEqualStrings("notes/日本語", list.items[1].entity_id);
    try std.testing.expectEqualStrings("見出し", list.items[1].fragment.?);
    try std.testing.expectEqualStrings("Notes", list.items[1].label.?);
}

test "scanWikiLinks rejects malformed UTF-8 and Unicode whitespace in targets (#883)" {
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    var fail: FailInfo = .{};
    // A bare 3-byte lead without its continuations is not valid UTF-8: the id
    // validator rejects it, so the scan stays fail-loud with the id named.
    try std.testing.expectError(
        error.ReferenceSyntax,
        scanWikiLinks("bad [[guides/caf\xe9]]", std.testing.allocator, &list, &fail, "page.md"),
    );
    // NBSP inside a target is Unicode whitespace (#830), not a name byte.
    list.clearRetainingCapacity();
    try std.testing.expectError(
        error.ReferenceSyntax,
        scanWikiLinks("bad [[guides/caf\u{C2}\u{A0}e]]", std.testing.allocator, &list, &fail, "page.md"),
    );
}

test "rewriteWikiLinks resolves UTF-8 entity ids (#883)" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "guides/café",
            .source_path = "guides/café.md",
            .title = "Café",
            .role = .trunk,
            .index = 0,
        },
    };
    const body = "Go to [[guides/café]] please.";
    const out = try rewriteWikiLinks(gpa, body, &nodes, "index.html", null);
    defer gpa.free(out);
    try std.testing.expect(std.mem.indexOf(u8, out, "[Café](guides/café.html)") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "[[") == null);
}

test "wiki punctuation does not consume delimiters or bypass identity validation" {
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    for ([_][]const u8{ "[[../x(y]]", "[[x(y?query]]", "[[x(y#|empty]]", "[[x(y|]]", "[[x(y]z]]" }) |body| {
        try std.testing.expectError(error.ReferenceSyntax, scanWikiLinks(body, std.testing.allocator, &list, null, ""));
    }
}

test "scanWikiLinks empty fragment is syntax" {
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    var fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceSyntax,
        scanWikiLinks("bad [[guides/a#]]", std.testing.allocator, &list, &fail, "page.md"),
    );
}

test "scanWikiLinks syntax FailInfo" {
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    var fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceSyntax,
        scanWikiLinks("bad [[#only-hash]]", std.testing.allocator, &list, &fail, "page.md"),
    );
    // Empty id before # → syntax at the [[
    try std.testing.expectEqual(@as(u32, 1), fail.line);
    try std.testing.expectEqualStrings("page.md", fail.locus());
}

test "rewriteWikiLinks relative href" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "guides/overview",
            .source_path = "guides/overview.md",
            .title = "Content Model",
            .role = .trunk,
            .index = 0,
        },
        .{
            .id = "getting-started",
            .source_path = "getting-started.md",
            .title = "Getting Started",
            .role = .trunk,
            .index = 1,
        },
    };
    const body = "Go to [[guides/overview]] please.";
    const out = try rewriteWikiLinks(gpa, body, &nodes, "getting-started.html", null);
    defer gpa.free(out);
    try std.testing.expect(std.mem.indexOf(u8, out, "[Content Model](guides/overview.html)") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "[[") == null);
}

test "shared node map rewrite matches per-page rewrite" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "guides/overview",
            .source_path = "guides/overview.md",
            .title = "Content Model",
            .role = .trunk,
            .index = 0,
        },
        .{
            .id = "getting-started",
            .source_path = "getting-started.md",
            .title = "Getting Started",
            .role = .trunk,
            .index = 1,
        },
    };
    var map = try buildNodeMap(gpa, &nodes);
    defer map.deinit(gpa);

    const bodies = [_][]const u8{
        "Go to [[guides/overview]] please.",
        "See [[getting-started]] and [[guides/overview|the guide]].",
        "No links here at all.",
    };
    for (bodies) |body| {
        const classic = try rewriteWikiLinksOpts(gpa, body, &nodes, "getting-started.html", null, .{});
        defer gpa.free(classic);
        const shared = try rewriteWikiLinksWithMapOpts(gpa, body, &map, "getting-started.html", null, .{});
        defer gpa.free(shared);
        try std.testing.expectEqualStrings(classic, shared);
    }

    // Missing targets fail identically through both entry points.
    const bad = "Go to [[no/such/page]] now.";
    var classic_fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceMissing,
        rewriteWikiLinksOpts(gpa, bad, &nodes, "index.html", &classic_fail, .{}),
    );
    var shared_fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceMissing,
        rewriteWikiLinksWithMapOpts(gpa, bad, &map, "index.html", &shared_fail, .{}),
    );
    try std.testing.expectEqualStrings(classic_fail.detail(), shared_fail.detail());
}

test "boundedEditDistance returns exact distances or null past allowance" {
    var scratch: [2 * (32 + 1)]usize = undefined;
    try std.testing.expectEqual(@as(usize, 0), boundedEditDistance(&scratch, "", "", 1).?);
    try std.testing.expectEqual(@as(usize, 3), boundedEditDistance(&scratch, "kitten", "sitting", 3).?);
    try std.testing.expectEqual(@as(usize, 5), boundedEditDistance(scratch[0..], "nested/child", "deep/nested/child", 6).?);
    try std.testing.expectEqual(@as(?usize, null), boundedEditDistance(&scratch, "kitten", "sitting", 2));
    // Length delta alone over budget.
    try std.testing.expectEqual(@as(?usize, null), boundedEditDistance(&scratch, "a", "abcdefghij", 3));
}

test "missing wiki target suggests nearest existing entity id" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{ .id = "index", .source_path = "index.md", .role = .trunk, .index = 0 },
        .{ .id = "deep/nested/child", .source_path = "deep/nested/child.md", .role = .satellite, .parent = "index", .index = 1 },
        .{ .id = "guides/overview", .source_path = "guides/overview.md", .role = .trunk, .index = 2 },
    };
    const bad = "Go to [[nested/child]] now.";
    var fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceMissing,
        rewriteWikiLinksOpts(gpa, bad, &nodes, "index.html", &fail, .{}),
    );
    try std.testing.expectEqualStrings("nested/child", fail.detail());
    try std.testing.expectEqualStrings("deep/nested/child", fail.hint());

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const d = try makeDiagnostic(arena.allocator(), error.ReferenceMissing, "guides/probe.md", fail);
    try std.testing.expect(std.mem.indexOf(u8, d.message, "(did you mean \"deep/nested/child\"?)") != null);
    try std.testing.expect(std.mem.indexOf(u8, d.message, "wiki-link target \"nested/child\" not found") != null);
    try std.testing.expectEqualStrings("nested/child", d.id);
}

test "missing wiki target without a near match carries no hint" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{ .id = "guides/overview", .source_path = "guides/overview.md", .role = .trunk, .index = 0 },
    };
    var fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceMissing,
        rewriteWikiLinksOpts(gpa, "See [[zzz/nothing/here/at/all]] now.", &nodes, "index.html", &fail, .{}),
    );
    try std.testing.expectEqual(@as(usize, 0), fail.hint().len);

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const d = try makeDiagnostic(arena.allocator(), error.ReferenceMissing, "p.md", fail);
    try std.testing.expect(std.mem.indexOf(u8, d.message, "did you mean") == null);
}

test "did-you-mean ties break toward the lexicographically smaller id" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{ .id = "aa/bd", .source_path = "aa/bd.md", .role = .trunk, .index = 0 },
        .{ .id = "aa/bb", .source_path = "aa/bb.md", .role = .trunk, .index = 1 },
    };
    var map = try buildNodeMap(gpa, &nodes);
    defer map.deinit(gpa);
    const s = nearestId(gpa, &[_][]const u8{ "aa/bd", "aa/bb" }, "aa/bx").?;
    try std.testing.expectEqualStrings("aa/bb", s);
    const via_map = nearestNodeId(gpa, &map, "aa/bx").?;
    try std.testing.expectEqualStrings("aa/bb", via_map);
    const via_nodes = nearestNodeIdInNodes(gpa, &nodes, "aa/bx").?;
    try std.testing.expectEqualStrings("aa/bb", via_nodes);
}

test "fingerprint material failure also reports did-you-mean" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{ .id = "deep/nested/child", .source_path = "deep/nested/child.md", .role = .satellite, .index = 0 },
    };
    const bodies = [_][]const u8{"See [[nested/child]]."};
    const paths = [_][]const u8{"guides/page.md"};
    var fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceMissing,
        referenceMaterialMulti(gpa, &bodies, &paths, &nodes, &fail, .{}),
    );
    try std.testing.expectEqualStrings("deep/nested/child", fail.hint());
}

test "heading-fragment mismatch keeps its message and gains no page hint" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{ .id = "guides/a", .source_path = "guides/a.md", .role = .satellite, .index = 0 },
    };
    // Fragment validation without a heading index fails with the '#' detail.
    var fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceMissing,
        rewriteWikiLinksOpts(gpa, "See [[guides/a#wrong-slug]].", &nodes, "index.html", &fail, .{
            .validate_fragments = true,
            .heading_index = null,
        }),
    );
    try std.testing.expectEqualStrings("guides/a#wrong-slug", fail.detail());
    try std.testing.expectEqual(@as(usize, 0), fail.hint().len);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const d = try makeDiagnostic(arena.allocator(), error.ReferenceMissing, "p.md", fail);
    try std.testing.expect(std.mem.indexOf(u8, d.message, "heading target") != null);
    try std.testing.expect(std.mem.indexOf(u8, d.message, "did you mean") == null);
}

test "shared node map reference material matches per-page material" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "guides/overview",
            .source_path = "guides/overview.md",
            .title = "Content Model",
            .role = .trunk,
            .index = 0,
        },
    };
    var map = try buildNodeMap(gpa, &nodes);
    defer map.deinit(gpa);

    const bodies = [_][]const u8{ "Link [[guides/overview]] here.", "Include [[guides/overview|guide]] too." };
    const paths = [_][]const u8{ "page.md", "include.md" };

    const classic = try referenceMaterialMulti(gpa, &bodies, &paths, &nodes, null, .{});
    defer gpa.free(classic);
    const shared = try referenceMaterialMultiWithMap(gpa, &bodies, &paths, &map, null, .{});
    defer gpa.free(shared);
    try std.testing.expectEqualStrings(classic, shared);

    // Missing targets fail identically through both entry points.
    const bad_bodies = [_][]const u8{"Link [[no/such/page]] here."};
    var classic_fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceMissing,
        referenceMaterialMulti(gpa, &bad_bodies, null, &nodes, &classic_fail, .{}),
    );
    var shared_fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceMissing,
        referenceMaterialMultiWithMap(gpa, &bad_bodies, null, &map, &shared_fail, .{}),
    );
    try std.testing.expectEqualStrings(classic_fail.detail(), shared_fail.detail());
}

test "wiki inline code spans stay out of rewrite and fingerprint material" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{
        .id = "guides/live",
        .source_path = "guides/live.md",
        .title = "Live",
        .role = .trunk,
        .index = 0,
    }};
    const body = "[[guides/live]] `[[missing/page#missing-heading]]`";
    const out = try rewriteWikiLinks(gpa, body, &nodes, "index.html", null);
    defer gpa.free(out);
    try std.testing.expect(std.mem.indexOf(u8, out, "[Live](guides/live.html)") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "`[[missing/page#missing-heading]]`") != null);

    const material = try referenceMaterial(gpa, "`[[missing/page]]`", &nodes);
    defer gpa.free(material);
    try std.testing.expectEqualStrings("", material);
}

test "rewriteWikiLinks with validated fragment" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "guides/overview",
            .source_path = "guides/overview.md",
            .title = "Content Model",
            .role = .trunk,
            .index = 0,
        },
        .{
            .id = "getting-started",
            .source_path = "getting-started.md",
            .title = "Getting Started",
            .role = .trunk,
            .index = 1,
        },
    };
    var idx: HeadingIndex = .{};
    defer idx.deinit(gpa);
    try idx.putOwned(gpa, "guides/overview", &.{"section-one"});

    const body = "Go to [[guides/overview#section-one]] please.";
    const out = try rewriteWikiLinksOpts(gpa, body, &nodes, "getting-started.html", null, .{
        .heading_index = &idx,
        .validate_fragments = true,
    });
    defer gpa.free(out);
    try std.testing.expect(std.mem.indexOf(u8, out, "[Content Model](guides/overview.html#section-one)") != null);
}

test "rewriteWikiLinks missing fragment fails loud" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "guides/overview",
            .source_path = "guides/overview.md",
            .title = "Content Model",
            .role = .trunk,
            .index = 0,
        },
    };
    var idx: HeadingIndex = .{};
    defer idx.deinit(gpa);
    try idx.putOwned(gpa, "guides/overview", &.{"section-one"});

    var fail: FailInfo = .{};
    try std.testing.expectError(error.ReferenceMissing, rewriteWikiLinksOpts(
        gpa,
        "See [[guides/overview#nope]]",
        &nodes,
        "index.html",
        &fail,
        .{ .heading_index = &idx, .validate_fragments = true },
    ));
    try std.testing.expect(std.mem.indexOf(u8, fail.detail(), "nope") != null);
}

test "rewriteWikiLinks fail-closed without heading index" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "guides/overview",
            .source_path = "guides/overview.md",
            .title = "Content Model",
            .role = .trunk,
            .index = 0,
        },
    };
    var fail: FailInfo = .{};
    // Default opts validate_fragments=true with null index → fail closed.
    try std.testing.expectError(
        error.ReferenceMissing,
        rewriteWikiLinks(gpa, "See [[guides/overview#section-one]]", &nodes, "index.html", &fail),
    );
    try std.testing.expect(std.mem.indexOf(u8, fail.detail(), "#") != null);
}

test "rewriteWikiLinks bootstrap mode emits fragment without validation" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "guides/overview",
            .source_path = "guides/overview.md",
            .title = "Content Model",
            .role = .trunk,
            .index = 0,
        },
    };
    const out = try rewriteWikiLinksOpts(
        gpa,
        "See [[guides/overview#anything]]",
        &nodes,
        "index.html",
        null,
        .{ .heading_index = null, .validate_fragments = false },
    );
    defer gpa.free(out);
    try std.testing.expect(std.mem.indexOf(u8, out, "guides/overview.html#anything") != null);
}

test "scanWikiLinks fragment inside fence is skipped" {
    const body =
        \\[[guides/a#live]]
        \\```
        \\[[guides/a#fenced]]
        \\```
        \\
    ;
    var list: std.ArrayList(WikiHit) = .empty;
    defer list.deinit(std.testing.allocator);
    try scanWikiLinks(body, std.testing.allocator, &list, null, "");
    try std.testing.expectEqual(@as(usize, 1), list.items.len);
    try std.testing.expectEqualStrings("live", list.items[0].fragment.?);
}

test "collectFragmentTargetIds ignores inline code spans" {
    const gpa = std.testing.allocator;
    var ids: std.ArrayList([]const u8) = .empty;
    defer ids.deinit(gpa);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(gpa);

    try collectFragmentTargetIds(
        "`[[guides/ignored#nope]]` [[guides/live#section]]",
        gpa,
        &ids,
        &seen,
        null,
        "page.md",
    );
    try std.testing.expectEqual(@as(usize, 1), ids.items.len);
    try std.testing.expectEqualStrings("guides/live", ids.items[0]);
}

test "HeadingIndex lookup distinguishes unknown entity from unknown fragment" {
    const gpa = std.testing.allocator;
    var idx: HeadingIndex = .{};
    defer idx.deinit(gpa);
    try idx.putOwned(gpa, "p", &.{"sec"});
    try std.testing.expectEqual(HeadingIndex.Lookup.ok, idx.lookup("p", "sec"));
    try std.testing.expectEqual(HeadingIndex.Lookup.unknown_fragment, idx.lookup("p", "nope"));
    try std.testing.expectEqual(HeadingIndex.Lookup.unknown_entity, idx.lookup("gone", "sec"));
}

test "validateFragmentHits mirrors checkFragment diagnostics and line_base" {
    const gpa = std.testing.allocator;
    var idx: HeadingIndex = .{};
    defer idx.deinit(gpa);
    try idx.putOwned(gpa, "guides/overview", &.{"section-one"});

    // Valid hits pass and fragment-less hits are ignored.
    var ok_hits = [_]IdLoc{
        .{ .id = "guides/overview", .line = 1, .column = 1, .locus = "a.md", .fragment = "section-one" },
        .{ .id = "guides/overview", .line = 2, .column = 1, .locus = "a.md", .fragment = null },
    };
    var ok_fail: FailInfo = .{};
    try validateFragmentHits(&ok_hits, &idx, &ok_fail);

    // Unknown fragment names entity#fragment and respects the hit's own line_base.
    var frag_fail: FailInfo = .{ .line_base = 99 };
    try std.testing.expectError(error.ReferenceMissing, validateFragmentHits(
        &.{.{
            .id = "guides/overview",
            .line = 3,
            .column = 4,
            .locus = "b.md",
            .fragment = "nope",
            .line_base = 4,
        }},
        &idx,
        &frag_fail,
    ));
    try std.testing.expectEqualStrings("guides/overview#nope", frag_fail.detail());
    try std.testing.expectEqualStrings("b.md", frag_fail.locus());
    try std.testing.expectEqual(@as(u32, 7), frag_fail.line);
    try std.testing.expectEqual(@as(u32, 4), frag_fail.column);

    // Multi-locus hits: a valid parent hit with non-zero line_base must not
    // shift a subsequent include hit with line_base 0.
    var include_fail: FailInfo = .{ .line_base = 5 };
    try std.testing.expectError(error.ReferenceMissing, validateFragmentHits(
        &.{
            .{ .id = "guides/overview", .line = 1, .column = 1, .locus = "index.md", .fragment = "section-one", .line_base = 5 },
            .{ .id = "guides/overview", .line = 2, .column = 5, .locus = "includes/frag.md", .fragment = "nope", .line_base = 0 },
        },
        &idx,
        &include_fail,
    ));
    try std.testing.expectEqualStrings("guides/overview#nope", include_fail.detail());
    try std.testing.expectEqualStrings("includes/frag.md", include_fail.locus());
    try std.testing.expectEqual(@as(u32, 2), include_fail.line);
    try std.testing.expectEqual(@as(u32, 5), include_fail.column);

    // Unknown entity names the page without '#'.
    var ent_fail: FailInfo = .{};
    try std.testing.expectError(error.ReferenceMissing, validateFragmentHits(
        &.{.{
            .id = "guides/typo",
            .line = 5,
            .column = 6,
            .locus = "c.md",
            .fragment = "section-one",
        }},
        &idx,
        &ent_fail,
    ));
    try std.testing.expectEqualStrings("guides/typo", ent_fail.detail());
    try std.testing.expect(std.mem.indexOfScalar(u8, ent_fail.detail(), '#') == null);

    // Failure stops at the first bad hit in order.
    var ordered_fail: FailInfo = .{};
    try std.testing.expectError(error.ReferenceMissing, validateFragmentHits(
        &.{
            .{ .id = "guides/overview", .line = 7, .column = 1, .locus = "d.md", .fragment = "first-bad" },
            .{ .id = "guides/overview", .line = 8, .column = 1, .locus = "d.md", .fragment = "second-bad" },
        },
        &idx,
        &ordered_fail,
    ));
    try std.testing.expectEqualStrings("guides/overview#first-bad", ordered_fail.detail());
}

test "referenceMaterialMulti captures repeated fragment hits across page and includes" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{
        .id = "guides/overview",
        .source_path = "guides/overview.md",
        .title = "Overview",
        .role = .trunk,
        .index = 0,
    }};
    const bodies = [_][]const u8{
        "First [[guides/overview#sec-a]] and [[guides/overview#sec-b]] and [[guides/overview]].",
        "Included [[guides/overview#sec-c]].",
    };
    const paths = [_][]const u8{ "index.md", "includes/part.md" };
    const line_bases = [_]u32{ 5, 0 };
    var captured: std.ArrayList(IdLoc) = .empty;
    defer captured.deinit(gpa);

    const material = try referenceMaterialMulti(gpa, &bodies, &paths, &nodes, null, .{
        .heading_index = null,
        .validate_fragments = false,
        .fragment_hits = &captured,
        .body_line_bases = &line_bases,
    });
    defer gpa.free(material);

    try std.testing.expectEqual(@as(usize, 3), captured.items.len);
    try std.testing.expectEqualStrings("sec-a", captured.items[0].fragment.?);
    try std.testing.expectEqualStrings("index.md", captured.items[0].locus);
    try std.testing.expectEqual(@as(u32, 5), captured.items[0].line_base);
    try std.testing.expectEqualStrings("sec-b", captured.items[1].fragment.?);
    try std.testing.expectEqual(@as(u32, 5), captured.items[1].line_base);
    try std.testing.expectEqualStrings("sec-c", captured.items[2].fragment.?);
    try std.testing.expectEqualStrings("includes/part.md", captured.items[2].locus);
    try std.testing.expectEqual(@as(u32, 0), captured.items[2].line_base);
}

test "plan path reports missing entity, not missing heading, for [[typo#frag]]" {
    const gpa = std.testing.allocator;
    var idx: HeadingIndex = .{};
    defer idx.deinit(gpa);
    // A real, indexed page. The linked entity below does not exist at all.
    try idx.putOwned(gpa, "guides/overview", &.{"section-one"});

    const nodes = [_]graph_mod.Node{.{
        .id = "guides/overview",
        .source_path = "guides/overview.md",
        .title = "Content Model",
        .role = .trunk,
        .index = 0,
    }};

    var fail: FailInfo = .{};
    const bodies = [_][]const u8{"See [[guides/typo#section-one]]"};
    try std.testing.expectError(error.ReferenceMissing, referenceMaterialMulti(
        gpa,
        &bodies,
        null,
        &nodes,
        &fail,
        .{ .heading_index = &idx, .validate_fragments = true },
    ));
    // Detail must name the ENTITY with no '#', so messageFor emits "not found in
    // the page graph" instead of blaming a heading on a page that never existed.
    try std.testing.expect(std.mem.indexOfScalar(u8, fail.detail(), '#') == null);
    try std.testing.expectEqualStrings("guides/typo", fail.detail());
}

test "plan path still reports missing heading on an existing page" {
    const gpa = std.testing.allocator;
    var idx: HeadingIndex = .{};
    defer idx.deinit(gpa);
    try idx.putOwned(gpa, "guides/overview", &.{"section-one"});

    const nodes = [_]graph_mod.Node{.{
        .id = "guides/overview",
        .source_path = "guides/overview.md",
        .title = "Content Model",
        .role = .trunk,
        .index = 0,
    }};

    var fail: FailInfo = .{};
    const bodies = [_][]const u8{"See [[guides/overview#nope]]"};
    try std.testing.expectError(error.ReferenceMissing, referenceMaterialMulti(
        gpa,
        &bodies,
        null,
        &nodes,
        &fail,
        .{ .heading_index = &idx, .validate_fragments = true },
    ));
    // Real page, bad heading → still the fragment form (entity#frag).
    try std.testing.expect(std.mem.indexOfScalar(u8, fail.detail(), '#') != null);
}

test "HeadingIndex duplicate ids are set membership" {
    const gpa = std.testing.allocator;
    var idx: HeadingIndex = .{};
    defer idx.deinit(gpa);
    // putOwned stores unique list as provided; has is membership.
    try idx.putOwned(gpa, "p", &.{ "dup", "other" });
    try std.testing.expect(idx.has("p", "dup"));
    try std.testing.expect(idx.has("p", "other"));
    try std.testing.expect(!idx.has("p", "missing"));
    try std.testing.expect(!idx.has("nope", "dup"));
}

test "rewriteWikiLinks missing target with FailInfo" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{};
    var fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceMissing,
        rewriteWikiLinks(gpa, "See [[missing/page]] here", &nodes, "index.html", &fail),
    );
    try std.testing.expectEqualStrings("missing/page", fail.detail());
    try std.testing.expectEqual(@as(u32, 1), fail.line);
}

test "fragment appends preserve prefixes and percent encode reserved bytes" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.appendSlice(gpa, "page.html#");
    try appendEncodedFragment(&out, gpa, "section-one.A_Z~09");
    try std.testing.expectEqualStrings("page.html#section-one.A_Z~09", out.items);
    out.clearRetainingCapacity();
    try appendEncodedFragment(&out, gpa, "has/slash é?&%#");
    try std.testing.expectEqualStrings("has%2Fslash%20%C3%A9%3F%26%25%23", out.items);
}

test "makeDiagnostic maps ReferenceMissing" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var fail: FailInfo = .{};
    fail.set(2, 4, "missing/id", "");
    const d = try makeDiagnostic(arena.allocator(), error.ReferenceMissing, "a.md", fail);
    try std.testing.expect(d.code == .EREFERENCEMISSING);
    const line = try diag.formatText(d, gpa);
    defer gpa.free(line);
    try std.testing.expect(std.mem.indexOf(u8, line, "EREFERENCEMISSING") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "a.md:2:4") != null);
}

test "makeDiagnostic maps missing heading fragment" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var fail: FailInfo = .{};
    fail.set(1, 1, "guides/a#missing", "");
    const d = try makeDiagnostic(arena.allocator(), error.ReferenceMissing, "a.md", fail);
    try std.testing.expect(std.mem.indexOf(u8, d.message, "heading target") != null);
}

test "referenceMaterialMulti unions page and include bodies" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "alpha",
            .source_path = "alpha.md",
            .title = "Alpha",
            .role = .trunk,
            .index = 0,
        },
        .{
            .id = "beta",
            .source_path = "beta.md",
            .title = "Beta",
            .role = .trunk,
            .index = 1,
        },
    };
    const page_body = "Page links [[alpha]] only.";
    const include_body = "Fragment links [[beta]] only.";
    const multi = try referenceMaterialMulti(gpa, &.{ page_body, include_body }, null, &nodes, null, .{});
    defer gpa.free(multi);
    try std.testing.expect(std.mem.indexOf(u8, multi, "alpha") != null);
    try std.testing.expect(std.mem.indexOf(u8, multi, "beta") != null);

    const page_only = try referenceMaterial(gpa, page_body, &nodes);
    defer gpa.free(page_only);
    try std.testing.expect(std.mem.indexOf(u8, page_only, "alpha") != null);
    try std.testing.expect(std.mem.indexOf(u8, page_only, "beta") == null);
}

test "referenceMaterialMulti missing target keeps include locus" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "alpha",
            .source_path = "alpha.md",
            .title = "Alpha",
            .role = .trunk,
            .index = 0,
        },
    };
    const page_body = "No wiki here.";
    const include_body = "Line1\nSee [[missing/id]] please.";
    const paths = [_][]const u8{ "alpha.md", "includes/blurb.md" };
    var fail: FailInfo = .{};
    try std.testing.expectError(
        error.ReferenceMissing,
        referenceMaterialMulti(gpa, &.{ page_body, include_body }, &paths, &nodes, &fail, .{}),
    );
    try std.testing.expectEqualStrings("missing/id", fail.detail());
    try std.testing.expectEqualStrings("includes/blurb.md", fail.locus());
    try std.testing.expectEqual(@as(u32, 2), fail.line);
}

test "referenceMaterialMulti respects per-body line_bases across parent and includes" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{
            .id = "alpha",
            .source_path = "alpha.md",
            .title = "Alpha",
            .role = .trunk,
            .index = 0,
        },
    };
    const paths = [_][]const u8{ "alpha.md", "includes/blurb.md" };
    const line_bases = [_]u32{ 5, 0 };

    // 1. Missing entity in frontmatter-less include uses include base (0), not parent base (5).
    {
        var fail: FailInfo = .{ .line_base = 5 };
        try std.testing.expectError(
            error.ReferenceMissing,
            referenceMaterialMulti(
                gpa,
                &.{ "See [[alpha]].", "Line 1\nSee [[missing/id]]." },
                &paths,
                &nodes,
                &fail,
                .{ .body_line_bases = &line_bases },
            ),
        );
        try std.testing.expectEqualStrings("includes/blurb.md", fail.locus());
        try std.testing.expectEqual(@as(u32, 2), fail.line);
        try std.testing.expectEqual(@as(u32, 5), fail.column);
    }

    // 2. Missing entity in parent retains parent base (5) even when an include with base 0 follows.
    {
        var fail: FailInfo = .{};
        try std.testing.expectError(
            error.ReferenceMissing,
            referenceMaterialMulti(
                gpa,
                &.{ "Line 1\nSee [[missing/parent]].", "See [[alpha]]." },
                &paths,
                &nodes,
                &fail,
                .{ .body_line_bases = &line_bases },
            ),
        );
        try std.testing.expectEqualStrings("alpha.md", fail.locus());
        try std.testing.expectEqual(@as(u32, 7), fail.line);
        try std.testing.expectEqual(@as(u32, 5), fail.column);
    }

    // 3. Syntax error in include uses include base (0), not parent base (5).
    {
        var fail: FailInfo = .{ .line_base = 5 };
        try std.testing.expectError(
            error.ReferenceSyntax,
            referenceMaterialMulti(
                gpa,
                &.{ "See [[alpha]].", "Line 1\nSee [[alpha#]]." },
                &paths,
                &nodes,
                &fail,
                .{ .body_line_bases = &line_bases },
            ),
        );
        try std.testing.expectEqualStrings("includes/blurb.md", fail.locus());
        try std.testing.expectEqual(@as(u32, 2), fail.line);
        try std.testing.expectEqual(@as(u32, 5), fail.column);
    }

    // 4. Mismatched body_line_bases length fails with PathError.
    {
        const bad_bases = [_]u32{5};
        try std.testing.expectError(
            error.PathError,
            referenceMaterialMulti(
                gpa,
                &.{ "See [[alpha]].", "See [[alpha]]." },
                &paths,
                &nodes,
                null,
                .{ .body_line_bases = &bad_bases },
            ),
        );
    }
}

fn absoluteUrlTestNodes() [2]graph_mod.Node {
    return .{
        .{
            .id = "guides/intro",
            .source_path = "guides/intro.md",
            .title = "Intro",
            .role = .trunk,
            .index = 0,
        },
        .{
            .id = "getting-started",
            .source_path = "getting-started.md",
            .title = "Getting Started",
            .role = .trunk,
            .index = 1,
        },
    };
}

test "rewriteWikiLinks stays relative when no base url is configured" {
    const gpa = std.testing.allocator;
    const nodes = absoluteUrlTestNodes();
    const out = try rewriteWikiLinksOpts(gpa, "Go to [[guides/intro]].", &nodes, "getting-started.html", null, .{
        .base_url = null,
    });
    defer gpa.free(out);
    try std.testing.expectEqualStrings("Go to [Intro](guides/intro.html).", out);
}

test "wiki buffer rendering preserves repeated links labels fragments and code bytes" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{ .id = "guides/café", .source_path = "guides/café.md", .title = "A ] title \\ & text" },
        .{ .id = "other/deep/page", .source_path = "other/deep/page.md" },
    };
    var map = try buildNodeMap(gpa, &nodes);
    defer map.deinit(gpa);
    var headings: HeadingIndex = .{};
    defer headings.deinit(gpa);
    try headings.putOwned(gpa, "guides/café", &.{"part/é?&%#"});
    const body = "[[guides/café#part/é?&%#]] / [[other/deep/page|custom \\ text]] / [[guides/café]]\n`[[literal]]`\n```\n[[fenced]]\n```\n";
    const relative = try rewriteWikiLinksWithMapOpts(gpa, body, &map, "guides/deep/current.html", null, .{ .heading_index = &headings });
    defer gpa.free(relative);
    try std.testing.expectEqualStrings(
        "[A \\] title \\\\ & text](../café.html#part%2F%C3%A9%3F%26%25%23) / [custom \\\\ text](../../other/deep/page.html) / [A \\] title \\\\ & text](../café.html)\n`[[literal]]`\n```\n[[fenced]]\n```\n",
        relative,
    );
    const absolute = try rewriteWikiLinksWithMapOpts(gpa, body, &map, "guides/deep/current.html", null, .{ .heading_index = &headings, .base_url = "https://example.com/docs" });
    defer gpa.free(absolute);
    try std.testing.expectEqualStrings(
        "[A \\] title \\\\ & text](https://example.com/docs/guides/café.html#part%2F%C3%A9%3F%26%25%23) / [custom \\\\ text](https://example.com/docs/other/deep/page.html) / [A \\] title \\\\ & text](https://example.com/docs/guides/café.html)\n`[[literal]]`\n```\n[[fenced]]\n```\n",
        absolute,
    );
}

test "wiki output path failure retains the link location" {
    const gpa = std.testing.allocator;
    // A mismatched caller-supplied map must still go through path validation.
    var map: NodeMap = .{};
    defer map.deinit(gpa);
    try map.put(gpa, "target", .{ .id = "../escape", .source_path = "target.md" });
    var fail: FailInfo = .{};
    try std.testing.expectError(error.PathError, rewriteWikiLinksWithMapOpts(gpa, "Before\n[[target]]", &map, "index.html", &fail, .{}));
    try std.testing.expectEqualStrings("target", fail.detail());
    try std.testing.expectEqual(@as(u32, 2), fail.line);
    try std.testing.expectEqual(@as(u32, 1), fail.column);
}

test "rewriteWikiLinks emits absolute canonical urls under a base url" {
    const gpa = std.testing.allocator;
    const nodes = absoluteUrlTestNodes();
    const out = try rewriteWikiLinksOpts(gpa, "Go to [[guides/intro]].", &nodes, "getting-started.html", null, .{
        .base_url = "https://example.com/docs",
    });
    defer gpa.free(out);
    try std.testing.expectEqualStrings("Go to [Intro](https://example.com/docs/guides/intro.html).", out);
    try std.testing.expect(std.mem.indexOf(u8, out, "docs//") == null);
}

test "absolute wiki links keep validated heading fragments" {
    const gpa = std.testing.allocator;
    const nodes = absoluteUrlTestNodes();
    var idx: HeadingIndex = .{};
    defer idx.deinit(gpa);
    try idx.putOwned(gpa, "guides/intro", &.{"usage"});

    const out = try rewriteWikiLinksOpts(gpa, "See [[guides/intro#usage]].", &nodes, "getting-started.html", null, .{
        .heading_index = &idx,
        .base_url = "https://example.com/docs",
    });
    defer gpa.free(out);
    try std.testing.expectEqualStrings("See [Intro](https://example.com/docs/guides/intro.html#usage).", out);
}
