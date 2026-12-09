//! Parent resolution, role classification, cycle detection, freeze.
//!
//! Graph is flat and serializable. Stable integer indices are assigned only
//! after validation when freezing (sorted by id).

const std = @import("std");
const diag = @import("diag.zig");
const identity = @import("identity.zig");
const unicode_caseless = @import("unicode_caseless.zig");
const page_mod = @import("page.zig");
const cooklang_seam = @import("cooklang_seam.zig");

pub const Role = enum {
    trunk,
    satellite,

    pub fn name(self: Role) []const u8 {
        return @tagName(self);
    }
};

pub const Node = struct {
    /// Stable index after freeze (0..n-1), sorted by id.
    index: u32 = 0,
    id: []const u8,
    source_path: []const u8,
    /// Whether `id` came from an explicit frontmatter `id:` override rather
    /// than being derived from `source_path`. Path-derived ids are `false`.
    ///
    /// Consumers that mint rename-stable external identity — the Nostr
    /// long-form projection, whose article address must survive a source-path
    /// rename — require `true` and must refuse to publish otherwise.
    id_explicit: bool = false,
    /// Canonical HTML output path. Empty in graph-only unit fixtures, where
    /// consumers may derive the legacy `{id}.html` path.
    output_path: []const u8 = "",
    title: ?[]const u8 = null,
    parent: ?[]const u8 = null,
    /// 1-based source line of the authored `parent:` field, when known
    /// (EPARENT* diagnostics point at the field line, else `1:1`).
    parent_line: ?u32 = null,
    /// 1-based source line of the authored `relations:` field, when known
    /// (ERELATION* diagnostics).
    relations_line: ?u32 = null,
    parent_index: ?u32 = null,
    status: ?[]const u8 = null,
    /// RSS-only author metadata; deliberately not serialized in the base IR.
    published_at: ?[]const u8 = null,
    summary: ?[]const u8 = null,
    /// Cooklang convention count; deliberately not serialized in graph.json.
    servings: ?page_mod.Servings = null,
    tags: []const []const u8 = &.{},
    role: Role = .trunk,
    body_offset: usize = 0,
    /// Author semantic relations; never used for build dependency walks.
    semantic_relations: []const page_mod.SemanticRelation = &.{},
    /// Structured recipe for a Cooklang page; empty for every other format.
    recipe: cooklang_seam.Recipe = .{},
};

pub const Edge = struct {
    from: u32,
    to: u32,
    kind: []const u8 = "parent",
    /// Optional external target (e.g. layout path). Layout edges use `to == from`
    /// because layouts are not graph nodes.
    target: ?[]const u8 = null,
};

/// Per-page navigation derived from a frozen Trunk/Satellite graph.
///
/// All index arrays use stable node indices (post-freeze, id-sorted). Arrays
/// are ordered by entity id ascending — never by hash-map iteration.
pub const NavEntry = struct {
    index: u32,
    id: []const u8,
    /// Parent chain from root Trunk to self (inclusive), node indices.
    breadcrumb: []const u32,
    /// Direct children (satellites naming this page as parent), id order.
    children: []const u32,
    /// Other direct children of this page's immediate parent, excluding self;
    /// empty for Trunk pages.
    siblings: []const u32,
};

pub const Graph = struct {
    nodes: []Node = &.{},
    edges: []Edge = &.{},
    frozen: bool = false,
};

fn findIndexById(nodes: []const Node, id: []const u8) ?usize {
    for (nodes, 0..) |n, i| {
        if (std.mem.eql(u8, n.id, id)) return i;
    }
    return null;
}

/// Build id → provisional index map (O(n)). Used by resolve for O(1) parent lookups.
fn buildIdIndex(list_gpa: std.mem.Allocator, nodes: []const Node) !std.StringHashMapUnmanaged(usize) {
    var map: std.StringHashMapUnmanaged(usize) = .empty;
    errdefer map.deinit(list_gpa);
    try map.ensureTotalCapacity(list_gpa, @intCast(nodes.len));
    for (nodes, 0..) |n, i| {
        // First wins for lookup; duplicates are diagnosed separately.
        const gop = try map.getOrPut(list_gpa, n.id);
        if (!gop.found_existing) gop.value_ptr.* = i;
    }
    return map;
}

/// Detect duplicate ids among provisional nodes (by id string).
///
/// - Byte-exact duplicates → `EDUPLICATEID` (later occurrence, source_path order).
/// - Portable filesystem case-fold / canonical-equivalence collisions
///   (`guides/intro` vs `GUIDES/INTRO`, `å` vs `Å`, NFC vs NFD `å`/`a`+U+030A,
///   `ß` vs `ss`, etc.) → `EINVALIDPATH`, because case-insensitive or
///   normalizing filesystems silently collide on output paths.
///   See fixtures `docs/contracts/fixtures/case-id-collision/` and
///   `docs/contracts/fixtures/unicode-id-collision/`.
///
/// Does not remove nodes.
pub fn diagnoseDuplicateIds(
    list_gpa: std.mem.Allocator,
    retain: std.mem.Allocator,
    nodes: []Node,
    diags: *std.ArrayList(diag.Diagnostic),
) !void {
    // Work in source_path order for stable "first wins" reporting.
    var order: std.ArrayList(usize) = .empty;
    defer order.deinit(list_gpa);
    try order.ensureTotalCapacity(list_gpa, nodes.len);
    for (nodes, 0..) |_, i| try order.append(list_gpa, i);
    std.mem.sort(usize, order.items, nodes, struct {
        fn less(ns: []const Node, a: usize, b: usize) bool {
            return std.mem.order(u8, ns[a].source_path, ns[b].source_path) == .lt;
        }
    }.less);

    // O(n) exact-id and portable-fold first-wins indexes. Byte-equal pairs hit
    // `first_by_id` first, so any `first_by_fold` hit reached when
    // `earlier_exact == null` matches `identity.entityIdsCollideOnPortableFilesystem`.
    var first_by_id: std.StringHashMapUnmanaged(usize) = .empty;
    defer first_by_id.deinit(list_gpa);
    try first_by_id.ensureTotalCapacity(list_gpa, @intCast(nodes.len));

    var first_by_fold: std.HashMapUnmanaged(
        []const u8,
        usize,
        unicode_caseless.PortableFoldContext,
        std.hash_map.default_max_load_percentage,
    ) = .empty;
    defer first_by_fold.deinit(list_gpa);
    try first_by_fold.ensureTotalCapacity(list_gpa, @intCast(nodes.len));

    for (order.items) |ni| {
        const n = nodes[ni];
        var earlier_exact: ?usize = null;
        var earlier_fold: ?usize = null;

        const gop = first_by_id.getOrPutAssumeCapacity(n.id);
        if (gop.found_existing) {
            earlier_exact = gop.value_ptr.*;
        } else {
            gop.value_ptr.* = ni;
            const fgop = first_by_fold.getOrPutAssumeCapacity(n.id);
            if (fgop.found_existing) {
                earlier_fold = fgop.value_ptr.*;
                std.debug.assert(identity.entityIdsCollideOnPortableFilesystem(nodes[fgop.value_ptr.*].id, n.id));
            } else {
                fgop.value_ptr.* = ni;
            }
        }
        if (earlier_exact) |ei| {
            const msg = try std.fmt.allocPrint(
                retain,
                "duplicate id \"{s}\" (also {s})",
                .{ n.id, nodes[ei].source_path },
            );
            try diags.append(list_gpa, .{
                .severity = .error_,
                .code = .EDUPLICATEID,
                .message = msg,
                .remediation = try retain.dupe(u8, "Give each document a unique id (path-derived or id: override)"),
                .source_path = n.source_path,
                .line = 1,
                .column = 1,
                .id = n.id,
            });
        } else if (earlier_fold) |ei| {
            const msg = try std.fmt.allocPrint(
                retain,
                "entity ids collide when Unicode portable filesystem case folding is applied: \"{s}\" ({s}) and \"{s}\" ({s})",
                .{ n.id, n.source_path, nodes[ei].id, nodes[ei].source_path },
            );
            try diags.append(list_gpa, .{
                .severity = .error_,
                .code = .EINVALIDPATH,
                .message = msg,
                .remediation = try retain.dupe(u8, "Rename one id so entity ids remain distinct under Unicode portable filesystem case folding"),
                .source_path = n.source_path,
                .line = 1,
                .column = 1,
                .id = n.id,
            });
        }
    }
}

/// **Single shared graph-validation entry point** for the IR compiler and RAG.
///
/// Both `pipeline.zig` and `rag.zig` must call this before any graph-dependent
/// emit (`graph.json`, RAG `graph/*`, catalog edges). Do not reimplement parent
/// resolution, duplicate-id checks, or cycle detection in those modules.
///
/// Order is normative (contract `ir-schema.md`):
///   1. `EDUPLICATEID` — detect duplicate entity ids first
///   2. Topology — self / missing / cycles (`validateTopology`)
///
/// Aggregates all diagnostics (does not abort early — callers check
/// `diag.countErrors`). Mutates nodes' `role` / `parent_index`.
pub fn validate(
    list_gpa: std.mem.Allocator,
    retain: std.mem.Allocator,
    nodes: []Node,
    diags: *std.ArrayList(diag.Diagnostic),
) !void {
    try diagnoseDuplicateIds(list_gpa, retain, nodes, diags);
    try validateTopology(list_gpa, retain, nodes, diags);
}

/// Validate bounded authored semantic relations against the same provisional
/// page set used by graph validation. This is a source-validity phase: every
/// compiler projection that accepts semantic relations must call this after
/// identity/topology validation and before graph freeze.
pub fn validateSemanticRelations(
    list_gpa: std.mem.Allocator,
    retain: std.mem.Allocator,
    nodes: []const Node,
    diagnostics: *std.ArrayList(diag.Diagnostic),
) !void {
    var by_id = try buildIdIndex(list_gpa, nodes);
    defer by_id.deinit(list_gpa);

    for (nodes) |node| {
        for (node.semantic_relations, 0..) |relation, relation_index| {
            if (std.mem.eql(u8, node.id, relation.target)) {
                try diagnostics.append(list_gpa, .{
                    .severity = .error_,
                    .code = .ERELATIONSELF,
                    .message = try std.fmt.allocPrint(retain, "semantic relation {s} targets its source page", .{relation.kind.name()}),
                    .remediation = try retain.dupe(u8, "Choose a different target page"),
                    .source_path = node.source_path,
                    .line = node.relations_line orelse 1,
                    .column = 1,
                    .id = node.id,
                });
                continue;
            }
            if (by_id.get(relation.target) == null) {
                try diagnostics.append(list_gpa, .{
                    .severity = .error_,
                    .code = .ERELATIONMISSING,
                    .message = try std.fmt.allocPrint(retain, "semantic relation {s} targets missing page \"{s}\"", .{ relation.kind.name(), relation.target }),
                    .remediation = try retain.dupe(u8, "Create the target page or remove the relation"),
                    .source_path = node.source_path,
                    .line = node.relations_line orelse 1,
                    .column = 1,
                    .id = node.id,
                });
            }
            var prior: usize = 0;
            while (prior < relation_index) : (prior += 1) {
                const earlier = node.semantic_relations[prior];
                if (earlier.kind.eql(relation.kind) and std.mem.eql(u8, earlier.target, relation.target)) {
                    try diagnostics.append(list_gpa, .{
                        .severity = .error_,
                        .code = .ERELATIONDUPLICATE,
                        .message = try std.fmt.allocPrint(retain, "duplicate semantic relation {s} -> \"{s}\"", .{ relation.kind.name(), relation.target }),
                        .remediation = try retain.dupe(u8, "Keep each semantic relation tuple only once"),
                        .source_path = node.source_path,
                        .line = node.relations_line orelse 1,
                        .column = 1,
                        .id = node.id,
                    });
                    break;
                }
            }
        }
    }
}

/// Parent resolution, role classification, and cycle detection.
///
/// Prefer `validate` at product call sites so duplicate ids are never skipped.
/// This function remains public for focused unit tests of topology alone.
///
/// Mutates nodes' `role` / `parent_index`. Aggregates all diagnostics (does not
/// abort early — callers check `diag.countErrors`).
///
/// Checks (in order):
///   1. `EPARENTSELF` — parent equals own id
///   2. `EPARENTMISSING` — parent id not in the page set
///   3. `EPARENTCYCLE` — DFS with visiting (gray) set
///
/// Algorithm (single-threaded):
///   1. Hash map entity id → index (O(n))
///   2. Validate + classify each node (O(n) expected)
///   3. DFS gray-set cycle detection
pub fn validateTopology(
    list_gpa: std.mem.Allocator,
    retain: std.mem.Allocator,
    nodes: []Node,
    diags: *std.ArrayList(diag.Diagnostic),
) !void {
    var by_id = try buildIdIndex(list_gpa, nodes);
    defer by_id.deinit(list_gpa);

    // Pass 2: classify + self + missing (parent_index = provisional array index).
    for (nodes) |*n| {
        if (n.parent) |p| {
            if (std.mem.eql(u8, p, n.id)) {
                try diags.append(list_gpa, .{
                    .severity = .error_,
                    .code = .EPARENTSELF,
                    .message = try std.fmt.allocPrint(retain, "parent \"{s}\" refers to this document", .{p}),
                    .remediation = try retain.dupe(u8, "Remove parent or point it at a different document id"),
                    .source_path = n.source_path,
                    .line = n.parent_line orelse 1,
                    .column = 1,
                    .id = n.id,
                });
                n.role = .satellite;
                n.parent_index = null;
                continue;
            }
            if (by_id.get(p)) |pi| {
                n.parent_index = @intCast(pi);
                n.role = .satellite;
            } else {
                try diags.append(list_gpa, .{
                    .severity = .error_,
                    .code = .EPARENTMISSING,
                    .message = try std.fmt.allocPrint(retain, "parent \"{s}\" does not exist", .{p}),
                    .remediation = try retain.dupe(u8, "Create the parent document or fix the parent id"),
                    .source_path = n.source_path,
                    .line = n.parent_line orelse 1,
                    .column = 1,
                    .id = n.id,
                });
                n.role = .satellite;
                n.parent_index = null;
            }
        } else {
            n.role = .trunk;
            n.parent_index = null;
        }
    }

    // Cycle detection via parent links (iterative DFS; gray = visiting set).
    // Each node has at most one parent, so the walk is a single chain — still
    // iterative so a pathological long parent chain cannot blow the C stack.
    // Nested parent chains are valid; this iterative walk keeps cycle
    // detection independent of hierarchy depth and avoids C-stack growth.
    const Color = enum { white, gray, black };
    const colors = try list_gpa.alloc(Color, nodes.len);
    defer list_gpa.free(colors);
    @memset(colors, .white);

    var stack: std.ArrayList(usize) = .empty;
    defer stack.deinit(list_gpa);

    // One diagnostic set per distinct cycle (do not merge independent cycles).
    var emitted_cycles: std.ArrayList([]const u8) = .empty;
    defer {
        for (emitted_cycles.items) |p| list_gpa.free(p);
        emitted_cycles.deinit(list_gpa);
    }

    for (nodes, 0..) |_, start| {
        if (colors[start] != .white) continue;
        stack.clearRetainingCapacity();
        var cur: usize = start;
        while (colors[cur] == .white) {
            colors[cur] = .gray;
            try stack.append(list_gpa, cur);
            if (nodes[cur].parent_index) |pi| {
                const p: usize = pi;
                if (colors[p] == .gray) {
                    // Cycle path: stack from p back to top, then close on p.
                    var cycle_ids: std.ArrayList([]const u8) = .empty;
                    defer cycle_ids.deinit(list_gpa);
                    var started = false;
                    for (stack.items) |s| {
                        if (s == p) started = true;
                        if (started) try cycle_ids.append(list_gpa, nodes[s].id);
                    }
                    // Stable message: sort participant ids then rebuild path in walk order.
                    var path_buf: std.ArrayList(u8) = .empty;
                    defer path_buf.deinit(list_gpa);
                    for (cycle_ids.items, 0..) |id, idx| {
                        if (idx > 0) try path_buf.appendSlice(list_gpa, " -> ");
                        try path_buf.appendSlice(list_gpa, id);
                    }
                    if (cycle_ids.items.len > 0) {
                        try path_buf.appendSlice(list_gpa, " -> ");
                        try path_buf.appendSlice(list_gpa, cycle_ids.items[0]);
                    }
                    const path_owned = try retain.dupe(u8, path_buf.items);
                    // Dedup identical cycle messages (same walk may re-hit).
                    var already = false;
                    for (emitted_cycles.items) |prev| {
                        if (std.mem.eql(u8, prev, path_owned)) {
                            already = true;
                            break;
                        }
                    }
                    if (!already) {
                        try emitted_cycles.append(list_gpa, try list_gpa.dupe(u8, path_owned));
                        for (cycle_ids.items) |id| {
                            const ni = findIndexById(nodes, id).?;
                            try diags.append(list_gpa, .{
                                .severity = .error_,
                                .code = .EPARENTCYCLE,
                                .message = try std.fmt.allocPrint(retain, "parent cycle involving {s}", .{path_owned}),
                                .remediation = try retain.dupe(u8, "Break the cycle by changing or removing a parent link"),
                                .source_path = nodes[ni].source_path,
                                .line = nodes[ni].parent_line orelse 1,
                                .column = 1,
                                .id = nodes[ni].id,
                            });
                        }
                    }
                    break;
                } else if (colors[p] == .white) {
                    cur = p;
                    continue;
                }
            }
            break;
        }
        while (stack.pop()) |s| {
            colors[s] = .black;
        }
    }
}

/// Alias kept for call sites that historically used `resolve`.
/// Prefer `validate` (full entry) or `validateTopology` (topology only).
pub const resolve = validateTopology;

/// Sort nodes by id, assign stable indices, rebuild parent_index and edges.
/// Marks graph frozen. Nodes slice is reordered in place.
///
/// When `layout_path` is non-null, appends one `kind = "layout"` edge per node
/// with `to == from` and `target = layout_path` (layouts are not graph nodes).
///
/// Call only after `validate` reports zero errors. Do not claim the structure
/// is a frozen DAG (or forest) until this returns successfully.
pub fn freeze(
    list_gpa: std.mem.Allocator,
    nodes: []Node,
    layout_path: ?[]const u8,
) !Graph {
    std.mem.sort(Node, nodes, {}, struct {
        fn less(_: void, a: Node, b: Node) bool {
            return std.mem.order(u8, a.id, b.id) == .lt;
        }
    }.less);

    for (nodes, 0..) |*n, i| {
        n.index = @intCast(i);
    }

    // Remap parent_index by id via O(n) hashmap (not linear findIndexById per node).
    var id_index = try buildIdIndex(list_gpa, nodes);
    defer id_index.deinit(list_gpa);
    for (nodes) |*n| {
        if (n.parent) |p| {
            if (id_index.get(p)) |pi| {
                n.parent_index = @intCast(pi);
            } else {
                n.parent_index = null;
            }
        } else {
            n.parent_index = null;
        }
    }

    var edges: std.ArrayList(Edge) = .empty;
    for (nodes) |n| {
        if (n.parent_index) |pi| {
            try edges.append(list_gpa, .{
                .from = n.index,
                .to = pi,
                .kind = "parent",
            });
        }
    }
    if (layout_path) |lp| {
        for (nodes) |n| {
            try edges.append(list_gpa, .{
                .from = n.index,
                .to = n.index,
                .kind = "layout",
                .target = lp,
            });
        }
    }
    // Deterministic edge order: by from, then kind, then to.
    std.mem.sort(Edge, edges.items, {}, struct {
        fn less(_: void, a: Edge, b: Edge) bool {
            if (a.from != b.from) return a.from < b.from;
            const kind_ord = std.mem.order(u8, a.kind, b.kind);
            if (kind_ord != .eq) return kind_ord == .lt;
            return a.to < b.to;
        }
    }.less);

    return .{
        .nodes = nodes,
        .edges = try edges.toOwnedSlice(list_gpa),
        .frozen = true,
    };
}

/// Free a `buildNav` result (spine + per-entry index arrays).
pub fn freeNav(list_gpa: std.mem.Allocator, nav: []NavEntry) void {
    for (nav) |e| {
        list_gpa.free(e.breadcrumb);
        list_gpa.free(e.children);
        if (e.siblings.len > 0) list_gpa.free(e.siblings);
    }
    list_gpa.free(nav);
}

pub const BuildNavOptions = struct {
    /// Populate per-node `siblings` arrays (required for IR `graph.json`).
    /// HTML compilation never reads `siblings`, so setting this to `false`
    /// avoids O(k^2) sibling allocations under wide parent fanout.
    include_siblings: bool = true,
};

/// Build per-page navigation from an already-frozen node list.
///
/// Preconditions (same as post-`freeze`):
/// - `nodes` sorted by entity id ascending
/// - each `nodes[i].index == i`
/// - `parent_index` remapped to sorted indices
///
/// Does **not** re-scan the filesystem or re-parse frontmatter. Uses only
/// `parent_index` / `role` on the frozen nodes. Child and sibling lists are
/// produced by a single ordered pass over the id-sorted node array (no map
/// iteration in output order).
///
/// Caller owns the returned slice; free with `freeNav`.
pub fn buildNav(list_gpa: std.mem.Allocator, nodes: []const Node) ![]NavEntry {
    return buildNavWithOptions(list_gpa, nodes, .{});
}

pub fn buildNavWithOptions(
    list_gpa: std.mem.Allocator,
    nodes: []const Node,
    options: BuildNavOptions,
) ![]NavEntry {
    // Reverse adjacency: children_of[parent_index] in id order.
    // Nodes are already id-sorted, so appending while scanning 0..n-1 yields
    // id-sorted child lists without a separate sort.
    var child_lists = try list_gpa.alloc(std.ArrayList(u32), nodes.len);
    defer {
        for (child_lists) |*cl| cl.deinit(list_gpa);
        list_gpa.free(child_lists);
    }
    for (child_lists) |*cl| cl.* = .empty;

    for (nodes) |n| {
        if (n.parent_index) |pi| {
            try child_lists[pi].append(list_gpa, n.index);
        }
    }

    var nav = try list_gpa.alloc(NavEntry, nodes.len);
    var built: usize = 0;
    errdefer {
        var j: usize = 0;
        while (j < built) : (j += 1) {
            list_gpa.free(nav[j].breadcrumb);
            list_gpa.free(nav[j].children);
            if (nav[j].siblings.len > 0) list_gpa.free(nav[j].siblings);
        }
        list_gpa.free(nav);
    }

    for (nodes, 0..) |n, i| {
        // Explicit catch cleanup only — do not errdefer inside the loop after
        // ownership transfers to nav[i] (would double-free with the outer path).
        const breadcrumb = try buildBreadcrumb(list_gpa, nodes, i);
        const children = list_gpa.dupe(u32, child_lists[i].items) catch |err| {
            list_gpa.free(breadcrumb);
            return err;
        };
        const siblings: []const u32 = if (options.include_siblings)
            buildSiblings(list_gpa, child_lists, n) catch |err| {
                list_gpa.free(breadcrumb);
                list_gpa.free(children);
                return err;
            }
        else
            &.{};

        nav[i] = .{
            .index = n.index,
            .id = n.id,
            .breadcrumb = breadcrumb,
            .children = children,
            .siblings = siblings,
        };
        built += 1;
    }

    return nav;
}

/// Root → self node-index chain for the validated hierarchy.
fn buildBreadcrumb(list_gpa: std.mem.Allocator, nodes: []const Node, start: usize) ![]u32 {
    var chain: std.ArrayList(u32) = .empty;
    errdefer chain.deinit(list_gpa);

    var cur: usize = start;
    // Guard against residual cycles (should not exist after validate+freeze).
    var guard: usize = 0;
    const max_hops = nodes.len + 1;
    while (true) {
        try chain.append(list_gpa, @intCast(cur));
        if (nodes[cur].parent_index) |pi| {
            cur = pi;
            guard += 1;
            if (guard > max_hops) break; // defensive: stop pathological walks
        } else {
            break;
        }
    }

    // chain is self → … → root; reverse to root → self.
    std.mem.reverse(u32, chain.items);
    return try chain.toOwnedSlice(list_gpa);
}

/// Siblings: other direct children of the same parent, excluding self.
/// Empty for root Trunks and nodes with an unresolved parent.
fn buildSiblings(
    list_gpa: std.mem.Allocator,
    child_lists: []const std.ArrayList(u32),
    n: Node,
) ![]u32 {
    const pi = n.parent_index orelse {
        return try list_gpa.alloc(u32, 0);
    };
    const peers = child_lists[pi].items;
    var out: std.ArrayList(u32) = .empty;
    errdefer out.deinit(list_gpa);
    try out.ensureTotalCapacity(list_gpa, peers.len);
    for (peers) |ci| {
        if (ci != n.index) try out.append(list_gpa, ci);
    }
    return try out.toOwnedSlice(list_gpa);
}

fn expectCodeCount(diags: []const diag.Diagnostic, code: diag.Code, want: usize) !void {
    var n: usize = 0;
    for (diags) |d| {
        if (d.code == code) n += 1;
    }
    try std.testing.expectEqual(want, n);
}

test "validateTopology missing and self" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    var nodes = [_]Node{
        .{ .id = "a", .source_path = "a.md", .parent = "missing" },
        .{ .id = "b", .source_path = "b.md", .parent = "b" },
        .{ .id = "c", .source_path = "c.md" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validateTopology(gpa, retain, &nodes, &diags);
    try std.testing.expect(nodes[2].role == .trunk);
    try std.testing.expect(nodes[0].role == .satellite);
    try std.testing.expect(nodes[1].role == .satellite);
    try expectCodeCount(diags.items, .EPARENTMISSING, 1);
    try expectCodeCount(diags.items, .EPARENTSELF, 1);
}

test "validateTopology two-node cycle" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    var nodes = [_]Node{
        .{ .id = "a", .source_path = "a.md", .parent = "b" },
        .{ .id = "b", .source_path = "b.md", .parent = "a" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validateTopology(gpa, retain, &nodes, &diags);
    try std.testing.expect(diag.countErrors(diags.items) >= 1);
    try expectCodeCount(diags.items, .EPARENTCYCLE, 2); // one per cycle participant
}

test "validateTopology parent diagnostics point at the field line (#1021)" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    var nodes = [_]Node{
        .{ .id = "a", .source_path = "a.md", .parent = "missing", .parent_line = 7 },
        .{ .id = "b", .source_path = "b.md", .parent = "b", .parent_line = 3 },
        // No authored locus: diagnostics fall back to 1:1.
        .{ .id = "c", .source_path = "c.md", .parent = "also-missing" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validateTopology(gpa, retain, &nodes, &diags);

    for (diags.items) |d| {
        if (d.code == .EPARENTMISSING and std.mem.eql(u8, d.source_path, "a.md")) {
            try std.testing.expectEqual(@as(?u32, 7), d.line);
            try std.testing.expectEqual(@as(?u32, 1), d.column);
        } else if (d.code == .EPARENTSELF) {
            try std.testing.expectEqualStrings("b.md", d.source_path);
            try std.testing.expectEqual(@as(?u32, 3), d.line);
        } else if (d.code == .EPARENTMISSING and std.mem.eql(u8, d.source_path, "c.md")) {
            try std.testing.expectEqual(@as(?u32, 1), d.line);
        }
    }
}

test "validateTopology cycle diagnostics use each participant's parent line (#1021)" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    var nodes = [_]Node{
        .{ .id = "a", .source_path = "a.md", .parent = "b", .parent_line = 2 },
        .{ .id = "b", .source_path = "b.md", .parent = "a", .parent_line = 5 },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validateTopology(gpa, retain, &nodes, &diags);

    var saw_a = false;
    var saw_b = false;
    for (diags.items) |d| {
        if (d.code != .EPARENTCYCLE) continue;
        if (std.mem.eql(u8, d.source_path, "a.md")) {
            saw_a = true;
            try std.testing.expectEqual(@as(?u32, 2), d.line);
        } else if (std.mem.eql(u8, d.source_path, "b.md")) {
            saw_b = true;
            try std.testing.expectEqual(@as(?u32, 5), d.line);
        }
    }
    try std.testing.expect(saw_a and saw_b);
}

test "validateTopology longer cycle (3 nodes)" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    var nodes = [_]Node{
        .{ .id = "a", .source_path = "a.md", .parent = "b" },
        .{ .id = "b", .source_path = "b.md", .parent = "c" },
        .{ .id = "c", .source_path = "c.md", .parent = "a" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validateTopology(gpa, retain, &nodes, &diags);
    try expectCodeCount(diags.items, .EPARENTCYCLE, 3);
    // Message lists ids in stable sorted order.
    var saw_path = false;
    for (diags.items) |d| {
        if (d.code == .EPARENTCYCLE and std.mem.indexOf(u8, d.message, "a -> b -> c -> a") != null) {
            saw_path = true;
        }
    }
    try std.testing.expect(saw_path);
}

test "validate valid trunk and satellite" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    var nodes = [_]Node{
        .{ .id = "guides/intro", .source_path = "guides/intro.md" },
        .{ .id = "guides/intro-tips", .source_path = "guides/intro-tips.md", .parent = "guides/intro" },
        .{ .id = "index", .source_path = "index.md" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validate(gpa, retain, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    try std.testing.expect(nodes[0].role == .trunk);
    try std.testing.expect(nodes[1].role == .satellite);
    try std.testing.expect(nodes[1].parent_index.? == 0);
    try std.testing.expect(nodes[2].role == .trunk);
}

test "validate detects duplicate ids before parent resolution" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    // Later source_path loses; parent of shared is intentionally missing so a
    // topology error would also fire if validation continued without dups —
    // we still expect EDUPLICATEID from the first pass.
    var nodes = [_]Node{
        .{ .id = "shared", .source_path = "alpha.md" },
        .{ .id = "shared", .source_path = "beta.md", .parent = "missing-trunk" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validate(gpa, retain, &nodes, &diags);
    try expectCodeCount(diags.items, .EDUPLICATEID, 1);
    // First-wins map: beta's parent lookup may still report missing.
    try std.testing.expect(diag.countErrors(diags.items) >= 1);
}

test "validateSemanticRelations preserves diagnostic order and text" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    const source_relations = [_]page_mod.SemanticRelation{
        .{ .kind = .{ .value = "relates_to" }, .target = "source" },
        .{ .kind = .{ .value = "depends_on" }, .target = "missing" },
        .{ .kind = .{ .value = "supersedes" }, .target = "target" },
        .{ .kind = .{ .value = "supersedes" }, .target = "target" },
    };
    var nodes = [_]Node{
        .{ .id = "source", .source_path = "source.md", .semantic_relations = &source_relations },
        .{ .id = "target", .source_path = "target.md" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);

    try validateSemanticRelations(gpa, retain, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 3), diags.items.len);
    try std.testing.expectEqual(diag.Code.ERELATIONSELF, diags.items[0].code);
    try std.testing.expectEqualStrings("semantic relation relates_to targets its source page", diags.items[0].message);
    try std.testing.expectEqual(diag.Code.ERELATIONMISSING, diags.items[1].code);
    try std.testing.expectEqualStrings("semantic relation depends_on targets missing page \"missing\"", diags.items[1].message);
    try std.testing.expectEqual(diag.Code.ERELATIONDUPLICATE, diags.items[2].code);
    try std.testing.expectEqualStrings("duplicate semantic relation supersedes -> \"target\"", diags.items[2].message);
}

test "validateSemanticRelations points diagnostics at the relations field line (#1021)" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    const source_relations = [_]page_mod.SemanticRelation{
        .{ .kind = .{ .value = "relates_to" }, .target = "source" },
        .{ .kind = .{ .value = "depends_on" }, .target = "missing" },
    };
    var nodes = [_]Node{
        .{ .id = "source", .source_path = "source.md", .semantic_relations = &source_relations, .relations_line = 9 },
        .{ .id = "target", .source_path = "target.md" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);

    try validateSemanticRelations(gpa, retain, &nodes, &diags);
    try expectCodeCount(diags.items, .ERELATIONSELF, 1);
    try expectCodeCount(diags.items, .ERELATIONMISSING, 1);
    for (diags.items) |d| {
        try std.testing.expectEqualStrings("source.md", d.source_path);
        try std.testing.expectEqual(@as(?u32, 9), d.line);
        try std.testing.expectEqual(@as(?u32, 1), d.column);
    }
}

test "validateSemanticRelations handles a relation-dense page set" {
    const gpa = std.testing.allocator;
    const page_count: usize = 1024;
    const relations_per_page: usize = 16;

    const ids = try gpa.alloc([]u8, page_count);
    defer {
        for (ids) |id| if (id.len > 0) gpa.free(id);
        gpa.free(ids);
    }
    for (ids) |*id| id.* = &.{};

    var relation_pages = try gpa.alloc([]page_mod.SemanticRelation, page_count);
    defer {
        for (relation_pages) |relations| if (relations.len > 0) gpa.free(relations);
        gpa.free(relation_pages);
    }
    for (relation_pages) |*relations| relations.* = &.{};

    const nodes = try gpa.alloc(Node, page_count);
    defer gpa.free(nodes);

    for (ids, 0..) |*id, i| {
        id.* = try std.fmt.allocPrint(gpa, "page-{d:0>4}", .{i});
    }
    for (nodes, 0..) |*node, i| {
        const relations = try gpa.alloc(page_mod.SemanticRelation, relations_per_page);
        relation_pages[i] = relations;
        for (relations, 0..) |*relation, offset| {
            const target = (i + offset + 1) % page_count;
            relation.* = .{
                .kind = .{ .value = "relates_to" },
                .target = ids[target],
            };
        }
        node.* = .{
            .id = ids[i],
            .source_path = ids[i],
            .semantic_relations = relations,
        };
    }

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);

    try validateSemanticRelations(gpa, arena.allocator(), nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diags.items.len);
}

test "freeze assigns indices by id order" {
    const gpa = std.testing.allocator;
    var nodes = [_]Node{
        .{ .id = "z", .source_path = "z.md" },
        .{ .id = "a", .source_path = "a.md", .parent = "z" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    // parent_index before freeze uses array positions after validate
    try validate(gpa, gpa, &nodes, &diags);
    const g = try freeze(gpa, &nodes, null);
    defer gpa.free(g.edges);
    try std.testing.expect(g.frozen);
    try std.testing.expectEqualStrings("a", g.nodes[0].id);
    try std.testing.expectEqualStrings("z", g.nodes[1].id);
    try std.testing.expect(g.nodes[0].index == 0);
    try std.testing.expect(g.nodes[1].index == 1);
    try std.testing.expect(g.nodes[0].parent_index.? == 1);
    try std.testing.expectEqual(@as(usize, 1), g.edges.len);
    try std.testing.expect(g.edges[0].from == 0);
    try std.testing.expect(g.edges[0].to == 1);
}

test "freeze emits layout edges when layout_path set" {
    const gpa = std.testing.allocator;
    var nodes = [_]Node{
        .{ .id = "z", .source_path = "z.md" },
        .{ .id = "a", .source_path = "a.md", .parent = "z" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validate(gpa, gpa, &nodes, &diags);
    const g = try freeze(gpa, &nodes, "layouts/main.html");
    defer gpa.free(g.edges);

    // 1 parent + 2 layout edges
    try std.testing.expectEqual(@as(usize, 3), g.edges.len);
    var layout_count: usize = 0;
    for (g.edges) |e| {
        if (std.mem.eql(u8, e.kind, "layout")) {
            layout_count += 1;
            try std.testing.expect(e.from == e.to);
            try std.testing.expectEqualStrings("layouts/main.html", e.target.?);
        }
    }
    try std.testing.expectEqual(@as(usize, 2), layout_count);
    // Each node has a layout edge
    for (g.nodes) |n| {
        var found = false;
        for (g.edges) |e| {
            if (e.from == n.index and std.mem.eql(u8, e.kind, "layout")) {
                found = true;
                break;
            }
        }
        try std.testing.expect(found);
    }
}

test "validateTopology accepts four-level hierarchy with immediate parents" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    // trunk t ← sat s1 ← sat s2 ← sat s3 (three-hop hierarchy)
    var nodes = [_]Node{
        .{ .id = "t", .source_path = "t.md" },
        .{ .id = "s1", .source_path = "s1.md", .parent = "t" },
        .{ .id = "s2", .source_path = "s2.md", .parent = "s1" },
        .{ .id = "s3", .source_path = "s3.md", .parent = "s2" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validateTopology(gpa, retain, &nodes, &diags);

    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    try std.testing.expect(nodes[0].role == .trunk);
    try std.testing.expect(nodes[1].role == .satellite);
    try std.testing.expect(nodes[2].role == .satellite);
    try std.testing.expect(nodes[3].role == .satellite);
    try std.testing.expectEqual(@as(?u32, 0), nodes[1].parent_index);
    try std.testing.expectEqual(@as(?u32, 1), nodes[2].parent_index);
    try std.testing.expectEqual(@as(?u32, 2), nodes[3].parent_index);
}

test "validateTopology rejects a deep parent cycle" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    var nodes = [_]Node{
        .{ .id = "a", .source_path = "a.md", .parent = "b" },
        .{ .id = "b", .source_path = "b.md", .parent = "c" },
        .{ .id = "c", .source_path = "c.md", .parent = "d" },
        .{ .id = "d", .source_path = "d.md", .parent = "a" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);

    try validateTopology(gpa, retain, &nodes, &diags);
    try expectCodeCount(diags.items, .EPARENTCYCLE, 4);
    for (diags.items) |d| {
        if (d.code == .EPARENTCYCLE) {
            try std.testing.expect(std.mem.indexOf(u8, d.message, "a -> b -> c -> d -> a") != null);
        }
    }
}

test "resolve is alias of validateTopology" {
    // Topology helper remains; product paths use `validate` (dups + topology).
    try std.testing.expect(@TypeOf(resolve) == @TypeOf(validateTopology));
}

test "diagnoseDuplicateIds detects case-only id collisions" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();
    var nodes = [_]Node{
        .{ .id = "guides/intro", .source_path = "lower.md" },
        .{ .id = "GUIDES/INTRO", .source_path = "upper.md" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try diagnoseDuplicateIds(gpa, retain, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 1), diags.items.len);
    try std.testing.expect(diags.items[0].code == .EINVALIDPATH);
    try std.testing.expect(diag.countErrors(diags.items) == 1);
}

test "diagnoseDuplicateIds byte-exact still EDUPLICATEID" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();
    var nodes = [_]Node{
        .{ .id = "shared", .source_path = "alpha.md" },
        .{ .id = "shared", .source_path = "beta.md" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try diagnoseDuplicateIds(gpa, retain, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 1), diags.items.len);
    try std.testing.expect(diags.items[0].code == .EDUPLICATEID);
}

test "diagnoseDuplicateIds first-wins across mixed case and exact dups" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();
    var nodes = [_]Node{
        .{ .id = "GUIDES/INTRO", .source_path = "e.md" },
        .{ .id = "Guides/Intro", .source_path = "d.md" },
        .{ .id = "guides/intro", .source_path = "c.md" },
        .{ .id = "GUIDES/INTRO", .source_path = "b.md" },
        .{ .id = "Guides/Intro", .source_path = "a.md" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try diagnoseDuplicateIds(gpa, retain, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 4), diags.items.len);

    try std.testing.expectEqual(diag.Code.EINVALIDPATH, diags.items[0].code);
    try std.testing.expectEqualStrings("b.md", diags.items[0].source_path);
    try std.testing.expectEqualStrings(
        "entity ids collide when Unicode portable filesystem case folding is applied: \"GUIDES/INTRO\" (b.md) and \"Guides/Intro\" (a.md)",
        diags.items[0].message,
    );

    try std.testing.expectEqual(diag.Code.EINVALIDPATH, diags.items[1].code);
    try std.testing.expectEqualStrings("c.md", diags.items[1].source_path);
    try std.testing.expectEqualStrings(
        "entity ids collide when Unicode portable filesystem case folding is applied: \"guides/intro\" (c.md) and \"Guides/Intro\" (a.md)",
        diags.items[1].message,
    );

    try std.testing.expectEqual(diag.Code.EDUPLICATEID, diags.items[2].code);
    try std.testing.expectEqualStrings("d.md", diags.items[2].source_path);
    try std.testing.expectEqualStrings(
        "duplicate id \"Guides/Intro\" (also a.md)",
        diags.items[2].message,
    );

    try std.testing.expectEqual(diag.Code.EDUPLICATEID, diags.items[3].code);
    try std.testing.expectEqualStrings("e.md", diags.items[3].source_path);
    try std.testing.expectEqualStrings(
        "duplicate id \"GUIDES/INTRO\" (also b.md)",
        diags.items[3].message,
    );
}

test "diagnoseDuplicateIds Unicode portable filesystem case-fold behavior" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();
    var nodes = [_]Node{
        .{ .id = "naïve/ångström", .source_path = "h.md" },
        .{ .id = "naïve/Ångström", .source_path = "g.md" },
        .{ .id = "GUIDES/日本語", .source_path = "f.md" },
        .{ .id = "guides/日本語", .source_path = "e.md" },
        .{ .id = "café", .source_path = "d.md" },
        .{ .id = "cafÉ", .source_path = "c.md" },
        .{ .id = "CAFé", .source_path = "b.md" },
        .{ .id = "café", .source_path = "a.md" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try diagnoseDuplicateIds(gpa, retain, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 5), diags.items.len);

    try std.testing.expectEqual(diag.Code.EINVALIDPATH, diags.items[0].code);
    try std.testing.expectEqualStrings("b.md", diags.items[0].source_path);
    try std.testing.expectEqualStrings(
        "entity ids collide when Unicode portable filesystem case folding is applied: \"CAFé\" (b.md) and \"café\" (a.md)",
        diags.items[0].message,
    );

    try std.testing.expectEqual(diag.Code.EINVALIDPATH, diags.items[1].code);
    try std.testing.expectEqualStrings("c.md", diags.items[1].source_path);
    try std.testing.expectEqualStrings(
        "entity ids collide when Unicode portable filesystem case folding is applied: \"cafÉ\" (c.md) and \"café\" (a.md)",
        diags.items[1].message,
    );

    try std.testing.expectEqual(diag.Code.EDUPLICATEID, diags.items[2].code);
    try std.testing.expectEqualStrings("d.md", diags.items[2].source_path);
    try std.testing.expectEqualStrings(
        "duplicate id \"café\" (also a.md)",
        diags.items[2].message,
    );

    try std.testing.expectEqual(diag.Code.EINVALIDPATH, diags.items[3].code);
    try std.testing.expectEqualStrings("f.md", diags.items[3].source_path);
    try std.testing.expectEqualStrings(
        "entity ids collide when Unicode portable filesystem case folding is applied: \"GUIDES/日本語\" (f.md) and \"guides/日本語\" (e.md)",
        diags.items[3].message,
    );

    try std.testing.expectEqual(diag.Code.EINVALIDPATH, diags.items[4].code);
    try std.testing.expectEqualStrings("h.md", diags.items[4].source_path);
    try std.testing.expectEqualStrings(
        "entity ids collide when Unicode portable filesystem case folding is applied: \"naïve/ångström\" (h.md) and \"naïve/Ångström\" (g.md)",
        diags.items[4].message,
    );
}

test "diagnoseDuplicateIds table-driven Unicode portable collisions and negative controls" {
    const gpa = std.testing.allocator;
    const Pair = struct { a: []const u8, b: []const u8, collides: bool };
    const pairs = [_]Pair{
        .{ .a = "guides/intro", .b = "GUIDES/INTRO", .collides = true },
        .{ .a = "å", .b = "Å", .collides = true },
        .{ .a = "å", .b = "a\u{030A}", .collides = true },
        .{ .a = "Å", .b = "A\u{030A}", .collides = true },
        .{ .a = "ß", .b = "ss", .collides = true },
        .{ .a = "ẞ", .b = "ss", .collides = true },
        .{ .a = "ﬃ", .b = "ffi", .collides = true },
        .{ .a = "ς", .b = "σ", .collides = true },
        .{ .a = "Σ", .b = "σ", .collides = true },
        .{ .a = "\u{212A}", .b = "k", .collides = true },
        .{ .a = "İ", .b = "i\u{0307}", .collides = true },
        .{ .a = "ı", .b = "I", .collides = true },
        .{ .a = "ı", .b = "i", .collides = true },
        .{ .a = "\u{AC00}", .b = "\u{1100}\u{1161}", .collides = true },
        .{ .a = "a\u{0301}\u{0327}", .b = "a\u{0327}\u{0301}", .collides = true },
        // Negative controls: must remain distinct.
        .{ .a = "İ", .b = "i", .collides = false },
        .{ .a = "²", .b = "2", .collides = false },
        .{ .a = "Ⅻ", .b = "XII", .collides = false },
        .{ .a = "①", .b = "1", .collides = false },
        .{ .a = "㌀", .b = "カタカナ", .collides = false },
        .{ .a = "a", .b = "а", .collides = false },
    };

    for (pairs) |pair| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        var nodes = [_]Node{
            .{ .id = pair.b, .source_path = "second.md" },
            .{ .id = pair.a, .source_path = "first.md" },
        };
        var diags: std.ArrayList(diag.Diagnostic) = .empty;
        defer diags.deinit(gpa);
        try diagnoseDuplicateIds(gpa, arena.allocator(), &nodes, &diags);
        if (pair.collides) {
            try std.testing.expectEqual(@as(usize, 1), diags.items.len);
            try std.testing.expectEqual(diag.Code.EINVALIDPATH, diags.items[0].code);
            try std.testing.expectEqualStrings("second.md", diags.items[0].source_path);
        } else {
            try std.testing.expectEqual(@as(usize, 0), diags.items.len);
        }
    }

    // Byte-exact Unicode duplicate still emits EDUPLICATEID, not EINVALIDPATH.
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        var nodes = [_]Node{
            .{ .id = "å", .source_path = "b.md" },
            .{ .id = "å", .source_path = "a.md" },
        };
        var diags: std.ArrayList(diag.Diagnostic) = .empty;
        defer diags.deinit(gpa);
        try diagnoseDuplicateIds(gpa, arena.allocator(), &nodes, &diags);
        try std.testing.expectEqual(@as(usize, 1), diags.items.len);
        try std.testing.expectEqual(diag.Code.EDUPLICATEID, diags.items[0].code);
        try std.testing.expectEqualStrings("b.md", diags.items[0].source_path);
    }
}

test "diagnoseDuplicateIds folds ids longer than one hash chunk" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const retain = arena.allocator();

    var lower_id: [300]u8 = @splat('a');
    var upper_id: [300]u8 = @splat('a');
    upper_id[299] = 'A';

    var nodes = [_]Node{
        .{ .id = &lower_id, .source_path = "first.md" },
        .{ .id = &upper_id, .source_path = "second.md" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try diagnoseDuplicateIds(gpa, retain, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 1), diags.items.len);
    try std.testing.expectEqual(diag.Code.EINVALIDPATH, diags.items[0].code);
    try std.testing.expectEqualStrings("second.md", diags.items[0].source_path);
}

test "buildNav preserves four-level breadcrumbs and direct relationships" {
    const gpa = std.testing.allocator;
    // Two trunks; t has two direct children, and s-b owns a two-level
    // descendant chain. All non-root nodes remain Satellites.
    var nodes = [_]Node{
        .{ .id = "s-a", .source_path = "s-a.md", .parent = "t" },
        .{ .id = "s-b", .source_path = "s-b.md", .parent = "t" },
        .{ .id = "s-b-deep", .source_path = "s-b-deep.md", .parent = "s-b" },
        .{ .id = "s-b-great", .source_path = "s-b-great.md", .parent = "s-b-deep" },
        .{ .id = "t", .source_path = "t.md" },
        .{ .id = "u", .source_path = "u.md" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validate(gpa, gpa, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    const g = try freeze(gpa, &nodes, null);
    defer gpa.free(g.edges);

    // Freeze id order: s-a, s-b, s-b-deep, s-b-great, t, u
    try std.testing.expectEqualStrings("s-a", g.nodes[0].id);
    try std.testing.expectEqualStrings("s-b", g.nodes[1].id);
    try std.testing.expectEqualStrings("s-b-deep", g.nodes[2].id);
    try std.testing.expectEqualStrings("s-b-great", g.nodes[3].id);
    try std.testing.expectEqualStrings("t", g.nodes[4].id);
    try std.testing.expectEqualStrings("u", g.nodes[5].id);

    const nav = try buildNav(gpa, g.nodes);
    defer freeNav(gpa, nav);
    try std.testing.expectEqual(@as(usize, 6), nav.len);

    // Trunk t: breadcrumb [self], children [s-a, s-b], no siblings.
    try std.testing.expectEqual(@as(u32, 4), nav[4].index);
    try std.testing.expectEqual(@as(usize, 1), nav[4].breadcrumb.len);
    try std.testing.expectEqual(@as(u32, 4), nav[4].breadcrumb[0]);
    try std.testing.expectEqual(@as(usize, 2), nav[4].children.len);
    try std.testing.expectEqual(@as(u32, 0), nav[4].children[0]);
    try std.testing.expectEqual(@as(u32, 1), nav[4].children[1]);
    try std.testing.expectEqual(@as(usize, 0), nav[4].siblings.len);

    // Direct child s-a: sibling s-b only; descendants of s-b are not siblings.
    try std.testing.expectEqual(@as(usize, 2), nav[0].breadcrumb.len);
    try std.testing.expectEqual(@as(u32, 4), nav[0].breadcrumb[0]);
    try std.testing.expectEqual(@as(u32, 0), nav[0].breadcrumb[1]);
    try std.testing.expectEqual(@as(usize, 0), nav[0].children.len);
    try std.testing.expectEqual(@as(usize, 1), nav[0].siblings.len);
    try std.testing.expectEqual(@as(u32, 1), nav[0].siblings[0]);

    // Direct child s-b: sibling s-a and direct child s-b-deep.
    try std.testing.expectEqual(@as(usize, 2), nav[1].breadcrumb.len);
    try std.testing.expectEqual(@as(u32, 4), nav[1].breadcrumb[0]);
    try std.testing.expectEqual(@as(u32, 1), nav[1].breadcrumb[1]);
    try std.testing.expectEqual(@as(usize, 1), nav[1].children.len);
    try std.testing.expectEqual(@as(u32, 2), nav[1].children[0]);
    try std.testing.expectEqual(@as(usize, 1), nav[1].siblings.len);
    try std.testing.expectEqual(@as(u32, 0), nav[1].siblings[0]);

    // Grandchild and great-grandchild have complete breadcrumbs, direct-only
    // children, and no peers when they are the only child of their parent.
    try std.testing.expectEqual(@as(usize, 3), nav[2].breadcrumb.len);
    try std.testing.expectEqual(@as(u32, 4), nav[2].breadcrumb[0]);
    try std.testing.expectEqual(@as(u32, 1), nav[2].breadcrumb[1]);
    try std.testing.expectEqual(@as(u32, 2), nav[2].breadcrumb[2]);
    try std.testing.expectEqual(@as(usize, 1), nav[2].children.len);
    try std.testing.expectEqual(@as(u32, 3), nav[2].children[0]);
    try std.testing.expectEqual(@as(usize, 0), nav[2].siblings.len);

    try std.testing.expectEqual(@as(usize, 4), nav[3].breadcrumb.len);
    try std.testing.expectEqual(@as(u32, 4), nav[3].breadcrumb[0]);
    try std.testing.expectEqual(@as(u32, 1), nav[3].breadcrumb[1]);
    try std.testing.expectEqual(@as(u32, 2), nav[3].breadcrumb[2]);
    try std.testing.expectEqual(@as(u32, 3), nav[3].breadcrumb[3]);
    try std.testing.expectEqual(@as(usize, 0), nav[3].children.len);
    try std.testing.expectEqual(@as(usize, 0), nav[3].siblings.len);

    // Lonely trunk u.
    try std.testing.expectEqual(@as(usize, 1), nav[5].breadcrumb.len);
    try std.testing.expectEqual(@as(u32, 5), nav[5].breadcrumb[0]);
    try std.testing.expectEqual(@as(usize, 0), nav[5].children.len);
    try std.testing.expectEqual(@as(usize, 0), nav[5].siblings.len);
}

test "buildNav empty graph" {
    const gpa = std.testing.allocator;
    const nav = try buildNav(gpa, &.{});
    defer freeNav(gpa, nav);
    try std.testing.expectEqual(@as(usize, 0), nav.len);
}

test "buildNavWithOptions skips sibling allocations while preserving breadcrumbs and children" {
    const gpa = std.testing.allocator;

    const CountingAllocator = struct {
        backing: std.mem.Allocator,
        total_bytes: usize = 0,

        fn allocator(self: *@This()) std.mem.Allocator {
            return .{
                .ptr = self,
                .vtable = &.{
                    .alloc = alloc,
                    .resize = resize,
                    .remap = remap,
                    .free = free,
                },
            };
        }

        fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const res = self.backing.rawAlloc(len, alignment, ret_addr) orelse return null;
            self.total_bytes += len;
            return res;
        }

        fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (!self.backing.rawResize(memory, alignment, new_len, ret_addr)) return false;
            if (new_len > memory.len) self.total_bytes += new_len - memory.len;
            return true;
        }

        fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const res = self.backing.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
            if (new_len > memory.len) self.total_bytes += new_len - memory.len;
            return res;
        }

        fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.backing.rawFree(memory, alignment, ret_addr);
        }
    };

    // Wide star: 1 Trunk with 200 direct Satellites.
    const satellite_count = 200;
    const total = satellite_count + 1;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const strings = arena.allocator();

    const nodes = try gpa.alloc(Node, total);
    defer gpa.free(nodes);
    nodes[0] = .{ .id = "root", .source_path = "root.md" };
    for (0..satellite_count) |i| {
        const id = try std.fmt.allocPrint(strings, "sat-{d:0>3}", .{i});
        const src = try std.fmt.allocPrint(strings, "sat-{d:0>3}.md", .{i});
        nodes[i + 1] = .{ .id = id, .source_path = src, .parent = "root" };
    }

    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try validate(gpa, strings, nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    const g = try freeze(gpa, nodes, null);
    defer gpa.free(g.edges);

    var full_counter = CountingAllocator{ .backing = gpa };
    const full_nav = try buildNav(full_counter.allocator(), g.nodes);
    defer freeNav(full_counter.allocator(), full_nav);

    var html_counter = CountingAllocator{ .backing = gpa };
    const html_nav = try buildNavWithOptions(html_counter.allocator(), g.nodes, .{ .include_siblings = false });
    defer freeNav(html_counter.allocator(), html_nav);

    try std.testing.expectEqual(full_nav.len, html_nav.len);
    for (full_nav, html_nav) |f, h| {
        try std.testing.expectEqual(f.index, h.index);
        try std.testing.expectEqualStrings(f.id, h.id);
        try std.testing.expectEqualSlices(u32, f.breadcrumb, h.breadcrumb);
        try std.testing.expectEqualSlices(u32, f.children, h.children);
        try std.testing.expectEqual(@as(usize, 0), h.siblings.len);
        if (std.mem.eql(u8, f.id, "root")) {
            try std.testing.expectEqual(@as(usize, 0), f.siblings.len);
            try std.testing.expectEqual(@as(usize, satellite_count), f.children.len);
        } else {
            try std.testing.expectEqual(@as(usize, satellite_count - 1), f.siblings.len);
        }
    }

    // Skipping sibling arrays avoids the O(k^2) sibling allocations (~160 KiB
    // for 200 satellites vs ~10 KiB linear).
    const sibling_payload_bytes = satellite_count * (satellite_count - 1) * @sizeOf(u32);
    try std.testing.expect(full_counter.total_bytes >= html_counter.total_bytes + sibling_payload_bytes);
}
