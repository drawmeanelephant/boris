//! Feature 6 — HTML chrome from a frozen Trunk/Satellite graph.
//!
//! Renders deterministic `{{nav}}` (full site forest) and `{{breadcrumb}}`
//! fragments plus escaped `{{title}}` text. All output is allocated on the
//! caller-provided allocator (typically the document Whiteboard).

const std = @import("std");
const assemble = @import("assemble.zig");
const graph_mod = @import("graph.zig");
const identity = @import("identity.zig");
const diag = @import("diag.zig");

pub const NavScope = assemble.NavScope;

pub const RenderNavOptions = struct {
    max_depth: ?u32 = null,
    scope: NavScope = .site,
    strict: bool = false,
};

/// Append HTML-escaped text (`& < > "`).
pub fn appendEscaped(buf: *std.ArrayList(u8), allocator: std.mem.Allocator, text: []const u8) !void {
    for (text) |c| {
        switch (c) {
            '&' => try buf.appendSlice(allocator, "&amp;"),
            '<' => try buf.appendSlice(allocator, "&lt;"),
            '>' => try buf.appendSlice(allocator, "&gt;"),
            '"' => try buf.appendSlice(allocator, "&quot;"),
            else => try buf.append(allocator, c),
        }
    }
}

fn displayTitle(node: graph_mod.Node) []const u8 {
    return node.title orelse node.id;
}

/// A `status: draft` page is emitted but not advertised (#738): it and its
/// whole subtree are pruned from `{{nav}}`, and it is omitted from
/// `{{children}}`. Archived and unset statuses stay advertised.
fn isDraft(node: graph_mod.Node) bool {
    return node.status != null and std.mem.eql(u8, node.status.?, "draft");
}

const HrefBuffers = struct {
    output_path: std.ArrayList(u8) = .empty,
    href: std.ArrayList(u8) = .empty,

    fn deinit(self: *HrefBuffers, allocator: std.mem.Allocator) void {
        self.output_path.deinit(allocator);
        self.href.deinit(allocator);
    }

    fn appendEscapedHref(self: *HrefBuffers, buf: *std.ArrayList(u8), allocator: std.mem.Allocator, current_output_path: []const u8, node: graph_mod.Node) !void {
        self.output_path.clearRetainingCapacity();
        try identity.appendHtmlOutputPath(&self.output_path, allocator, node.id);
        self.href.clearRetainingCapacity();
        try identity.appendRelativeHref(&self.href, allocator, current_output_path, self.output_path.items);
        try appendEscaped(buf, allocator, self.href.items);
    }
};

/// Stable site-nav fingerprint material: ordered `(id, title, parent, role, status)` lines.
pub fn siteNavMaterial(allocator: std.mem.Allocator, nodes: []const graph_mod.Node) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    for (nodes) |n| {
        try buf.appendSlice(allocator, n.id);
        try buf.append(allocator, 0);
        try buf.appendSlice(allocator, n.title orelse "");
        try buf.append(allocator, 0);
        try buf.appendSlice(allocator, n.parent orelse "");
        try buf.append(allocator, 0);
        try buf.appendSlice(allocator, n.role.name());
        try buf.append(allocator, 0);
        // Status is load-bearing for nav bytes (#738): a draft flip changes
        // what `{{nav}}` / `{{children}}` render, so it must dirty chrome.
        try buf.appendSlice(allocator, n.status orelse "");
        try buf.append(allocator, '\n');
    }
    return try buf.toOwnedSlice(allocator);
}

fn breadcrumbContains(nav: []const graph_mod.NavEntry, current_index: u32, index: u32) bool {
    for (nav[current_index].breadcrumb) |crumb| {
        if (crumb == index) return true;
    }
    return false;
}

fn appendNavNode(
    allocator: std.mem.Allocator,
    buf: *std.ArrayList(u8),
    hrefs: *HrefBuffers,
    nodes: []const graph_mod.Node,
    nav: []const graph_mod.NavEntry,
    index: u32,
    current_index: u32,
    current_output_path: []const u8,
    is_root: bool,
    /// 1-based level of `index` in the rendered forest (trunks = 1).
    level: u32,
    max_depth: ?u32,
    strict: bool,
) !void {
    const node = nodes[index];
    const is_current = index == current_index;
    const is_ancestor = !is_current and breadcrumbContains(nav, current_index, index);

    try buf.appendSlice(allocator, "<li class=\"");
    try buf.appendSlice(allocator, if (is_root) "site-nav__trunk" else "site-nav__satellite");
    if (is_current) try buf.appendSlice(allocator, " is-current");
    if (is_ancestor) try buf.appendSlice(allocator, " is-ancestor");
    try buf.appendSlice(allocator, "\"><a href=\"");
    try hrefs.appendEscapedHref(buf, allocator, current_output_path, node);
    try buf.appendSlice(allocator, "\"");
    if (is_current and !strict) try buf.appendSlice(allocator, " aria-current=\"page\"");
    try buf.appendSlice(allocator, ">");
    try appendEscaped(buf, allocator, displayTitle(node));
    try buf.appendSlice(allocator, "</a>");

    const children = nav[index].children;
    // Open a nested list only while the next level stays within the requested
    // depth cap AND at least one child survives draft pruning — an all-draft
    // child set never leaves an empty (invalid) <ul> behind (#738, #744).
    const within_depth = max_depth == null or level < max_depth.?;
    var any_advertised = false;
    if (within_depth) {
        for (children) |ci| {
            if (!isDraft(nodes[ci])) {
                any_advertised = true;
                break;
            }
        }
    }
    if (within_depth and any_advertised) {
        try buf.appendSlice(allocator, "\n<ul>\n");
        for (children) |child_index| {
            // Prune draft-rooted subtrees: skipping the child skips everything
            // below it, so a published satellite under a draft section stays
            // emitted but unadvertised until its parent publishes (#738).
            if (isDraft(nodes[child_index])) continue;
            try appendNavNode(allocator, buf, hrefs, nodes, nav, child_index, current_index, current_output_path, false, level + 1, max_depth, strict);
        }
        try buf.appendSlice(allocator, "</ul>\n");
    }
    try buf.appendSlice(allocator, "</li>\n");
}

/// Site or section navigation for `{{nav}}`, recursively rendering the frozen
/// hierarchy.
///
/// Draft-rooted subtrees are pruned; the empty wrapper still emits when no
/// advertised trunk survives in the active scope.
///
/// `max_depth` bounds the rendered levels (level 1 = root Trunks): `null`
/// renders all levels within the active scope; `N ≥ 1` stops once `N` levels
/// are emitted. `scope = .section` renders only the owning root Trunk
/// (`nav[current_index].breadcrumb[0]`) and its non-draft subtree.
pub fn renderNav(
    allocator: std.mem.Allocator,
    nodes: []const graph_mod.Node,
    nav: []const graph_mod.NavEntry,
    current_index: u32,
    current_output_path: []const u8,
    max_depth: ?u32,
) ![]u8 {
    return renderNavWithOptions(allocator, nodes, nav, current_index, current_output_path, .{
        .max_depth = max_depth,
    });
}

pub fn renderNavProfile(
    allocator: std.mem.Allocator,
    nodes: []const graph_mod.Node,
    nav: []const graph_mod.NavEntry,
    current_index: u32,
    current_output_path: []const u8,
    max_depth: ?u32,
    strict: bool,
) ![]u8 {
    return renderNavWithOptions(allocator, nodes, nav, current_index, current_output_path, .{
        .max_depth = max_depth,
        .strict = strict,
    });
}

pub fn renderNavWithOptions(
    allocator: std.mem.Allocator,
    nodes: []const graph_mod.Node,
    nav: []const graph_mod.NavEntry,
    current_index: u32,
    current_output_path: []const u8,
    options: RenderNavOptions,
) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    var hrefs: HrefBuffers = .{};
    defer hrefs.deinit(allocator);

    try buf.appendSlice(allocator, if (options.strict) "<div class=\"site-nav\">\n" else "<nav class=\"site-nav\" aria-label=\"Site\">\n<ul>\n");
    var any_trunk = false;

    switch (options.scope) {
        .site => {
            for (nodes, 0..) |node, i| {
                if (node.parent != null) continue; // trunks only (id order among frozen nodes)
                if (isDraft(node)) continue; // draft trunks are not advertised (#738)
                if (options.strict and !any_trunk) try buf.appendSlice(allocator, "<ul>\n");
                any_trunk = true;
                try appendNavNode(allocator, &buf, &hrefs, nodes, nav, @intCast(i), current_index, current_output_path, true, 1, options.max_depth, options.strict);
            }
        },
        .section => {
            if (nav[current_index].breadcrumb.len > 0) {
                const root_index = nav[current_index].breadcrumb[0];
                const root = nodes[root_index];
                if (!isDraft(root)) {
                    if (options.strict) try buf.appendSlice(allocator, "<ul>\n");
                    any_trunk = true;
                    try appendNavNode(allocator, &buf, &hrefs, nodes, nav, root_index, current_index, current_output_path, true, 1, options.max_depth, options.strict);
                }
            }
        },
    }

    if (!options.strict or any_trunk) try buf.appendSlice(allocator, "</ul>\n");
    try buf.appendSlice(allocator, if (options.strict) "</div>" else "</nav>");
    return try buf.toOwnedSlice(allocator);
}

/// Direct frozen children for `{{children}}`. Draft children are omitted;
/// an all-draft or empty child list emits the empty fragment.
pub fn renderChildren(
    allocator: std.mem.Allocator,
    nodes: []const graph_mod.Node,
    nav: []const graph_mod.NavEntry,
    current_index: u32,
    current_output_path: []const u8,
) ![]u8 {
    return renderChildrenProfile(allocator, nodes, nav, current_index, current_output_path, false);
}

pub fn renderChildrenProfile(
    allocator: std.mem.Allocator,
    nodes: []const graph_mod.Node,
    nav: []const graph_mod.NavEntry,
    current_index: u32,
    current_output_path: []const u8,
    strict: bool,
) ![]u8 {
    const children = nav[current_index].children;
    var any_advertised = false;
    for (children) |ci| {
        if (!isDraft(nodes[ci])) {
            any_advertised = true;
            break;
        }
    }
    if (!any_advertised) return "";

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    var hrefs: HrefBuffers = .{};
    defer hrefs.deinit(allocator);
    try buf.appendSlice(allocator, if (strict) "<div class=\"page-children\">\n<ul>\n" else "<nav class=\"page-children\" aria-label=\"Children\">\n<ul>\n");
    for (children) |ci| {
        if (isDraft(nodes[ci])) continue;
        const child = nodes[ci];
        try buf.appendSlice(allocator, "<li><a href=\"");
        try hrefs.appendEscapedHref(&buf, allocator, current_output_path, child);
        try buf.appendSlice(allocator, "\">");
        try appendEscaped(&buf, allocator, displayTitle(child));
        try buf.appendSlice(allocator, "</a></li>\n");
    }
    try buf.appendSlice(allocator, if (strict) "</ul>\n</div>" else "</ul>\n</nav>");
    return try buf.toOwnedSlice(allocator);
}

/// Direct parent link for `{{parent}}` (#1007): resolved title-or-id label
/// and page-relative href from the frozen graph. Trunks emit the empty
/// fragment. A draft parent still emits — `{{breadcrumb}}` already links it,
/// and #738's no-advertise rule covers `{{nav}}` / `{{children}}` only.
pub fn renderParent(
    allocator: std.mem.Allocator,
    nodes: []const graph_mod.Node,
    current_index: u32,
    current_output_path: []const u8,
) ![]u8 {
    return renderParentProfile(allocator, nodes, current_index, current_output_path, false);
}

pub fn renderParentProfile(
    allocator: std.mem.Allocator,
    nodes: []const graph_mod.Node,
    current_index: u32,
    current_output_path: []const u8,
    strict: bool,
) ![]u8 {
    const parent_index = nodes[current_index].parent_index orelse return "";
    const parent = nodes[parent_index];
    var hrefs: HrefBuffers = .{};
    defer hrefs.deinit(allocator);
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    try buf.appendSlice(allocator, if (strict) "<div class=\"page-parent\"><a href=\"" else "<nav class=\"page-parent\" aria-label=\"Parent\"><a href=\"");
    try hrefs.appendEscapedHref(&buf, allocator, current_output_path, parent);
    try buf.appendSlice(allocator, "\">");
    try appendEscaped(&buf, allocator, displayTitle(parent));
    try buf.appendSlice(allocator, if (strict) "</a></div>" else "</a></nav>");
    return try buf.toOwnedSlice(allocator);
}

/// Breadcrumb root → self for `{{breadcrumb}}`.
pub fn renderBreadcrumb(
    allocator: std.mem.Allocator,
    nodes: []const graph_mod.Node,
    nav: []const graph_mod.NavEntry,
    current_index: u32,
    current_output_path: []const u8,
) ![]u8 {
    return renderBreadcrumbProfile(allocator, nodes, nav, current_index, current_output_path, false);
}

pub fn renderBreadcrumbProfile(
    allocator: std.mem.Allocator,
    nodes: []const graph_mod.Node,
    nav: []const graph_mod.NavEntry,
    current_index: u32,
    current_output_path: []const u8,
    strict: bool,
) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    var hrefs: HrefBuffers = .{};
    defer hrefs.deinit(allocator);

    try buf.appendSlice(allocator, if (strict) "<div class=\"breadcrumb\">\n<ol>\n" else "<nav class=\"breadcrumb\" aria-label=\"Breadcrumb\">\n<ol>\n");

    const crumb = nav[current_index].breadcrumb;
    for (crumb, 0..) |ni, i| {
        const node = nodes[ni];
        const is_last = i + 1 == crumb.len;
        if (is_last) {
            try buf.appendSlice(allocator, if (strict) "<li class=\"is-current\">" else "<li aria-current=\"page\">");
            try appendEscaped(&buf, allocator, displayTitle(node));
            try buf.appendSlice(allocator, "</li>\n");
        } else {
            try buf.appendSlice(allocator, "<li><a href=\"");
            try hrefs.appendEscapedHref(&buf, allocator, current_output_path, node);
            try buf.appendSlice(allocator, "\">");
            try appendEscaped(&buf, allocator, displayTitle(node));
            try buf.appendSlice(allocator, "</a></li>\n");
        }
    }

    try buf.appendSlice(allocator, if (strict) "</ol>\n</div>" else "</ol>\n</nav>");
    return try buf.toOwnedSlice(allocator);
}

/// Escaped page title text for `{{title}}`.
pub fn renderTitle(allocator: std.mem.Allocator, node: graph_mod.Node) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    try appendEscaped(&buf, allocator, displayTitle(node));
    return try buf.toOwnedSlice(allocator);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "appendEscaped escapes markup" {
    const gpa = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    try appendEscaped(&buf, gpa, "a<b>&\"c");
    try std.testing.expectEqualStrings("a&lt;b&gt;&amp;&quot;c", buf.items);
}

test "renderNav forest and breadcrumb" {
    const gpa = std.testing.allocator;
    var nodes = [_]graph_mod.Node{
        .{ .id = "guides/intro", .source_path = "guides/intro.md", .title = "Intro", .parent = null },
        .{ .id = "guides/tips", .source_path = "guides/tips.md", .title = "Tips", .parent = "guides/intro" },
        .{ .id = "guides/tips/deep", .source_path = "guides/tips/deep.md", .title = "Deep Tips", .parent = "guides/tips" },
        .{ .id = "guides/tips/deep/deepest", .source_path = "guides/tips/deep/deepest.md", .title = "Deepest Tips", .parent = "guides/tips/deep" },
        .{ .id = "index", .source_path = "index.md", .title = "Home", .parent = null },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try graph_mod.validate(gpa, gpa, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    const g = try graph_mod.freeze(gpa, &nodes, null);
    defer gpa.free(g.edges);
    const nav = try graph_mod.buildNav(gpa, g.nodes);
    defer graph_mod.freeNav(gpa, nav);

    var deepest_i: u32 = 0;
    for (g.nodes, 0..) |n, i| {
        if (std.mem.eql(u8, n.id, "guides/tips/deep/deepest")) deepest_i = @intCast(i);
    }
    const html = try renderNav(gpa, g.nodes, nav, deepest_i, "guides/tips/deep/deepest.html", null);
    defer gpa.free(html);
    try std.testing.expect(std.mem.indexOf(u8, html, "site-nav") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "is-current") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "../../index.html") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "href=\"../../intro.html\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "href=\"../deep.html\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "href=\"deepest.html\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "site-nav__satellite is-ancestor") != null);

    const crumb = try renderBreadcrumb(gpa, g.nodes, nav, deepest_i, "guides/tips/deep/deepest.html");
    defer gpa.free(crumb);
    try std.testing.expect(std.mem.indexOf(u8, crumb, "breadcrumb") != null);
    try std.testing.expect(std.mem.indexOf(u8, crumb, "aria-current=\"page\"") != null);
    try std.testing.expectEqual(@as(usize, 4), std.mem.count(u8, crumb, "<li"));
    try std.testing.expect(std.mem.indexOf(u8, crumb, "Intro") != null);
    try std.testing.expect(std.mem.indexOf(u8, crumb, "Tips") != null);
    try std.testing.expect(std.mem.indexOf(u8, crumb, "Deep Tips") != null);
    try std.testing.expect(std.mem.indexOf(u8, crumb, "Deepest Tips") != null);
}

test "renderChildren is id-sorted, escaped, relative, and empty for satellite" {
    const gpa = std.testing.allocator;
    var nodes = [_]graph_mod.Node{
        .{ .id = "zeta", .source_path = "zeta.md", .parent = "index" },
        .{ .id = "index", .source_path = "index.md" },
        .{ .id = "alpha", .source_path = "alpha.md", .title = "A & <Alpha> \"quoted\"", .parent = "index" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try graph_mod.validate(gpa, gpa, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    const g = try graph_mod.freeze(gpa, &nodes, null);
    defer gpa.free(g.edges);
    const nav = try graph_mod.buildNav(gpa, g.nodes);
    defer graph_mod.freeNav(gpa, nav);

    const parent = try renderChildren(gpa, g.nodes, nav, 1, "index.html");
    defer gpa.free(parent);
    try std.testing.expect(std.mem.indexOf(u8, parent, "page-children") != null);
    try std.testing.expect(std.mem.indexOf(u8, parent, "href=\"alpha.html\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, parent, "A &amp; &lt;Alpha&gt; &quot;quoted&quot;") != null);
    try std.testing.expect(std.mem.indexOf(u8, parent, "href=\"zeta.html\">zeta") != null);
    try std.testing.expect(std.mem.indexOf(u8, parent, "alpha.html").? < std.mem.indexOf(u8, parent, "zeta.html").?);

    const satellite = try renderChildren(gpa, g.nodes, nav, 0, "alpha.html");
    try std.testing.expectEqualStrings("", satellite);
}

test "renderParent emits direct-parent link only (#1007)" {
    const gpa = std.testing.allocator;
    var nodes = [_]graph_mod.Node{
        .{ .id = "index", .source_path = "index.md", .title = "Home", .parent = null },
        .{ .id = "log/2026-09", .source_path = "log/2026-09.md", .title = "September & <Notes>", .parent = "index" },
        .{ .id = "log/2026-09/entry", .source_path = "log/2026-09/entry.md", .title = "Entry", .parent = "log/2026-09" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try graph_mod.validate(gpa, gpa, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    const g = try graph_mod.freeze(gpa, &nodes, null);
    defer gpa.free(g.edges);

    var entry_i: u32 = 0;
    var trunk_i: u32 = 0;
    for (g.nodes, 0..) |n, i| {
        if (std.mem.eql(u8, n.id, "log/2026-09/entry")) entry_i = @intCast(i);
        if (std.mem.eql(u8, n.id, "index")) trunk_i = @intCast(i);
    }

    // Satellite links its direct parent (title label, escaped, page-relative
    // href) — not the whole breadcrumb chain.
    const html = try renderParent(gpa, g.nodes, entry_i, "log/2026-09/entry.html");
    defer gpa.free(html);
    try std.testing.expectEqualStrings(
        "<nav class=\"page-parent\" aria-label=\"Parent\"><a href=\"../2026-09.html\">September &amp; &lt;Notes&gt;</a></nav>",
        html,
    );
    try std.testing.expect(std.mem.indexOf(u8, html, "Home") == null);

    // Trunk (no parent) emits the empty fragment.
    const none = try renderParent(gpa, g.nodes, trunk_i, "index.html");
    try std.testing.expectEqualStrings("", none);

    // Strict profile: div shape, no nav/aria.
    const strict = try renderParentProfile(gpa, g.nodes, entry_i, "log/2026-09/entry.html", true);
    defer gpa.free(strict);
    try std.testing.expectEqualStrings(
        "<div class=\"page-parent\"><a href=\"../2026-09.html\">September &amp; &lt;Notes&gt;</a></div>",
        strict,
    );
}

test "draft-rooted subtrees are pruned from nav and omitted from children" {
    const gpa = std.testing.allocator;
    var nodes = [_]graph_mod.Node{
        .{ .id = "alpha", .source_path = "alpha.md", .title = "Alpha", .parent = null },
        // Draft trunk: pruned together with its published satellite.
        .{ .id = "beta", .source_path = "beta.md", .title = "Beta", .parent = null, .status = "draft" },
        .{ .id = "beta/child", .source_path = "beta/child.md", .title = "Beta Child", .parent = "beta" },
        // Archived trunk stays advertised.
        .{ .id = "gamma", .source_path = "gamma.md", .title = "Gamma", .parent = null, .status = "archived" },
        // Published trunk with a drafted satellite between two live ones.
        .{ .id = "index", .source_path = "index.md", .title = "Home", .parent = null },
        .{ .id = "index/draft-kid", .source_path = "index/draft-kid.md", .title = "Hidden", .parent = "index", .status = "draft" },
        .{ .id = "index/live-kid", .source_path = "index/live-kid.md", .title = "Shown", .parent = "index" },
        // Archived trunk whose only child is drafted: all-draft child list.
        .{ .id = "gamma/hush", .source_path = "gamma/hush.md", .title = "Hush", .parent = "gamma", .status = "draft" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try graph_mod.validate(gpa, gpa, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    const g = try graph_mod.freeze(gpa, &nodes, null);
    defer gpa.free(g.edges);
    const nav = try graph_mod.buildNav(gpa, g.nodes);
    defer graph_mod.freeNav(gpa, nav);

    var index_i: u32 = 0;
    for (g.nodes, 0..) |n, i| {
        if (std.mem.eql(u8, n.id, "index")) index_i = @intCast(i);
    }

    const site = try renderNav(gpa, g.nodes, nav, index_i, "index.html", null);
    defer gpa.free(site);
    try std.testing.expect(std.mem.indexOf(u8, site, ">Alpha</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, site, ">Gamma</a>") != null);
    // An advertised page whose children are all drafts emits no empty <ul>.
    try std.testing.expect(std.mem.indexOf(u8, site, ">Gamma</a>\n<ul>") == null);
    try std.testing.expect(std.mem.indexOf(u8, site, "<ul>\n</ul>") == null);
    try std.testing.expect(std.mem.indexOf(u8, site, "beta.html") == null);
    try std.testing.expect(std.mem.indexOf(u8, site, "Beta Child") == null);
    try std.testing.expect(std.mem.indexOf(u8, site, ">Shown</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, site, "Hidden") == null);

    const kids = try renderChildren(gpa, g.nodes, nav, index_i, "index.html");
    defer gpa.free(kids);
    try std.testing.expect(std.mem.indexOf(u8, kids, ">Shown</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, kids, "draft-kid") == null);

    // An all-draft child list emits the empty fragment, not an empty wrapper.
    var gamma_i: u32 = 0;
    for (g.nodes, 0..) |n, i| {
        if (std.mem.eql(u8, n.id, "gamma")) gamma_i = @intCast(i);
    }
    const none = try renderChildren(gpa, g.nodes, nav, gamma_i, "gamma.html");
    try std.testing.expectEqualStrings("", none);

    // Fingerprint material carries status so a draft flip dirties chrome.
    const material_a = try siteNavMaterial(gpa, g.nodes);
    defer gpa.free(material_a);
    var draft_kid_i: u32 = 0;
    for (g.nodes, 0..) |n, i| {
        if (std.mem.eql(u8, n.id, "index/draft-kid")) draft_kid_i = @intCast(i);
    }
    g.nodes[draft_kid_i].status = "published";
    const material_b = try siteNavMaterial(gpa, g.nodes);
    defer gpa.free(material_b);
    try std.testing.expect(!std.mem.eql(u8, material_a, material_b));
}

test "renderNav depth cap bounds rendered levels deterministically" {
    const gpa = std.testing.allocator;
    var nodes = [_]graph_mod.Node{
        .{ .id = "l1", .source_path = "l1.md", .title = "Level One", .parent = null },
        .{ .id = "l1/l2", .source_path = "l1/l2.md", .title = "Level Two", .parent = "l1" },
        .{ .id = "l1/l2/l3", .source_path = "l1/l2/l3.md", .title = "Level Three", .parent = "l1/l2" },
        .{ .id = "l1/l2/l3/l4", .source_path = "l1/l2/l3/l4.md", .title = "Level Four", .parent = "l1/l2/l3" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try graph_mod.validate(gpa, gpa, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    const g = try graph_mod.freeze(gpa, &nodes, null);
    defer gpa.free(g.edges);
    const nav = try graph_mod.buildNav(gpa, g.nodes);
    defer graph_mod.freeNav(gpa, nav);

    // depth=1: trunks only — no nested child list is emitted at all.
    const one = try renderNav(gpa, g.nodes, nav, 0, "l1.html", 1);
    defer gpa.free(one);
    try std.testing.expect(std.mem.indexOf(u8, one, ">Level One</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, one, "Level Two") == null);

    // depth=2: trunk + direct children; grandchildren pruned.
    const two = try renderNav(gpa, g.nodes, nav, 0, "l1.html", 2);
    defer gpa.free(two);
    try std.testing.expect(std.mem.indexOf(u8, two, ">Level Two</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, two, "Level Three") == null);
    try std.testing.expect(std.mem.indexOf(u8, two, "Level Four") == null);

    // null equals unbounded: every level present.
    const full = try renderNav(gpa, g.nodes, nav, 0, "l1.html", null);
    defer gpa.free(full);
    try std.testing.expect(std.mem.indexOf(u8, full, ">Level Four</a>") != null);

    // A depth beyond the tree height renders exactly the whole forest.
    const deep = try renderNav(gpa, g.nodes, nav, 0, "l1.html", 99);
    defer gpa.free(deep);
    try std.testing.expectEqualStrings(full, deep);

    // Deterministic bytes across calls with identical inputs.
    const again = try renderNav(gpa, g.nodes, nav, 0, "l1.html", 2);
    defer gpa.free(again);
    try std.testing.expectEqualStrings(two, again);
}

test "navigation chrome has deterministic landmarks, lists, current state, and escaped sinks" {
    const gpa = std.testing.allocator;
    var nodes = [_]graph_mod.Node{
        .{ .id = "index", .source_path = "index.md", .title = "Home & <Start> \"quoted\"", .parent = null },
        .{ .id = "guides/intro", .source_path = "guides/intro.md", .title = "Intro", .parent = "index" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try graph_mod.validate(gpa, gpa, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    const g = try graph_mod.freeze(gpa, &nodes, null);
    defer gpa.free(g.edges);
    const nav = try graph_mod.buildNav(gpa, g.nodes);
    defer graph_mod.freeNav(gpa, nav);

    var current: u32 = 0;
    for (g.nodes, 0..) |node, i| {
        if (std.mem.eql(u8, node.id, "index")) current = @intCast(i);
    }
    const site = try renderNav(gpa, g.nodes, nav, current, "index.html", null);
    defer gpa.free(site);
    try std.testing.expectEqualStrings(
        "<nav class=\"site-nav\" aria-label=\"Site\">\n" ++
            "<ul>\n" ++
            "<li class=\"site-nav__trunk is-current\"><a href=\"index.html\" aria-current=\"page\">Home &amp; &lt;Start&gt; &quot;quoted&quot;</a>\n" ++
            "<ul>\n" ++
            "<li class=\"site-nav__satellite\"><a href=\"guides/intro.html\">Intro</a></li>\n" ++
            "</ul>\n" ++
            "</li>\n" ++
            "</ul>\n" ++
            "</nav>",
        site,
    );

    const children = try renderChildren(gpa, g.nodes, nav, current, "index.html");
    defer gpa.free(children);
    try std.testing.expectEqualStrings(
        "<nav class=\"page-children\" aria-label=\"Children\">\n" ++
            "<ul>\n" ++
            "<li><a href=\"guides/intro.html\">Intro</a></li>\n" ++
            "</ul>\n" ++
            "</nav>",
        children,
    );

    const crumb = try renderBreadcrumb(gpa, g.nodes, nav, current, "index.html");
    defer gpa.free(crumb);
    try std.testing.expectEqualStrings(
        "<nav class=\"breadcrumb\" aria-label=\"Breadcrumb\">\n" ++
            "<ol>\n" ++
            "<li aria-current=\"page\">Home &amp; &lt;Start&gt; &quot;quoted&quot;</li>\n" ++
            "</ol>\n" ++
            "</nav>",
        crumb,
    );

    const title = try renderTitle(gpa, g.nodes[current]);
    defer gpa.free(title);
    try std.testing.expectEqualStrings("Home &amp; &lt;Start&gt; &quot;quoted&quot;", title);
}

test "navigation buffers preserve full escaped nested href bytes across recursion" {
    const gpa = std.testing.allocator;
    var nodes = [_]graph_mod.Node{
        .{ .id = "guide&\"/root", .source_path = "guide&\"/root.md", .title = "Root & <start>" },
        .{ .id = "guide&\"/root/child", .source_path = "guide&\"/root/child.md", .title = "Child", .parent = "guide&\"/root" },
        .{ .id = "z/é", .source_path = "z/é.md", .title = "Last", .parent = "guide&\"/root" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try graph_mod.validate(gpa, gpa, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    const graph = try graph_mod.freeze(gpa, &nodes, null);
    defer gpa.free(graph.edges);
    const nav = try graph_mod.buildNav(gpa, graph.nodes);
    defer graph_mod.freeNav(gpa, nav);
    const inner =
        "<li class=\"site-nav__trunk is-ancestor\"><a href=\"../../../guide&amp;&quot;/root.html\">Root &amp; &lt;start&gt;</a>\n<ul>\n" ++
        "<li class=\"site-nav__satellite is-current\"><a href=\"../../../guide&amp;&quot;/root/child.html\"";
    const tail =
        ">Child</a></li>\n" ++
        "<li class=\"site-nav__satellite\"><a href=\"../../../z/é.html\">Last</a></li>\n</ul>\n</li>\n</ul>\n";
    const site = try renderNav(gpa, graph.nodes, nav, 1, "outside/a/b/page.html", null);
    defer gpa.free(site);
    try std.testing.expectEqualStrings("<nav class=\"site-nav\" aria-label=\"Site\">\n<ul>\n" ++ inner ++ " aria-current=\"page\"" ++ tail ++ "</nav>", site);
    const strict = try renderNavProfile(gpa, graph.nodes, nav, 1, "outside/a/b/page.html", null, true);
    defer gpa.free(strict);
    try std.testing.expectEqualStrings("<div class=\"site-nav\">\n<ul>\n" ++ inner ++ tail ++ "</div>", strict);
    const children = try renderChildren(gpa, graph.nodes, nav, 0, "guide&\"/root.html");
    defer gpa.free(children);
    try std.testing.expectEqualStrings(
        "<nav class=\"page-children\" aria-label=\"Children\">\n<ul>\n<li><a href=\"root/child.html\">Child</a></li>\n<li><a href=\"../z/é.html\">Last</a></li>\n</ul>\n</nav>",
        children,
    );
    const crumb = try renderBreadcrumb(gpa, graph.nodes, nav, 1, "guide&\"/root/child.html");
    defer gpa.free(crumb);
    try std.testing.expectEqualStrings(
        "<nav class=\"breadcrumb\" aria-label=\"Breadcrumb\">\n<ol>\n<li><a href=\"../root.html\">Root &amp; &lt;start&gt;</a></li>\n<li aria-current=\"page\">Child</li>\n</ol>\n</nav>",
        crumb,
    );
}

test "renderNavWithOptions section scope bounds output to owning root trunk and composes with depth and strict" {
    const gpa = std.testing.allocator;
    var nodes = [_]graph_mod.Node{
        .{ .id = "sec-a", .source_path = "sec-a.md", .title = "Section A" },
        .{ .id = "sec-a/child", .source_path = "sec-a/child.md", .title = "A Child", .parent = "sec-a" },
        .{ .id = "sec-a/child/grand", .source_path = "sec-a/child/grand.md", .title = "A Grand", .parent = "sec-a/child" },
        .{ .id = "sec-a/draft-sub", .source_path = "sec-a/draft-sub.md", .title = "A Draft", .parent = "sec-a", .status = "draft" },
        .{ .id = "sec-a/draft-sub/hidden", .source_path = "sec-a/draft-sub/hidden.md", .title = "A Hidden Grand", .parent = "sec-a/draft-sub" },
        .{ .id = "sec-b", .source_path = "sec-b.md", .title = "Section B" },
        .{ .id = "sec-b/only", .source_path = "sec-b/only.md", .title = "B Only", .parent = "sec-b" },
        .{ .id = "sec-draft", .source_path = "sec-draft.md", .title = "Draft Root", .status = "draft" },
        .{ .id = "sec-draft/pub-kid", .source_path = "sec-draft/pub-kid.md", .title = "Published Under Draft", .parent = "sec-draft" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try graph_mod.validate(gpa, gpa, &nodes, &diags);
    try std.testing.expectEqual(@as(usize, 0), diag.countErrors(diags.items));
    const g = try graph_mod.freeze(gpa, &nodes, null);
    defer gpa.free(g.edges);
    const nav = try graph_mod.buildNavWithOptions(gpa, g.nodes, .{ .include_siblings = false });
    defer graph_mod.freeNav(gpa, nav);

    const find = struct {
        fn idx(ns: []const graph_mod.Node, id: []const u8) u32 {
            for (ns, 0..) |n, i| {
                if (std.mem.eql(u8, n.id, id)) return @intCast(i);
            }
            unreachable;
        }
    }.idx;

    const a_grand = find(g.nodes, "sec-a/child/grand");
    const a_hidden = find(g.nodes, "sec-a/draft-sub/hidden");
    const b_only = find(g.nodes, "sec-b/only");
    const draft_root = find(g.nodes, "sec-draft");
    const draft_pub_kid = find(g.nodes, "sec-draft/pub-kid");

    // Section A grandchild sees only Section A's non-draft subtree with exact classes,
    // aria-current, is-ancestor, and page-relative hrefs.
    const sec_a = try renderNavWithOptions(gpa, g.nodes, nav, a_grand, "sec-a/child/grand.html", .{ .scope = .section });
    defer gpa.free(sec_a);
    try std.testing.expectEqualStrings(
        "<nav class=\"site-nav\" aria-label=\"Site\">\n" ++
            "<ul>\n" ++
            "<li class=\"site-nav__trunk is-ancestor\"><a href=\"../../sec-a.html\">Section A</a>\n" ++
            "<ul>\n" ++
            "<li class=\"site-nav__satellite is-ancestor\"><a href=\"../child.html\">A Child</a>\n" ++
            "<ul>\n" ++
            "<li class=\"site-nav__satellite is-current\"><a href=\"grand.html\" aria-current=\"page\">A Grand</a></li>\n" ++
            "</ul>\n" ++
            "</li>\n" ++
            "</ul>\n" ++
            "</li>\n" ++
            "</ul>\n" ++
            "</nav>",
        sec_a,
    );

    // Composed scope=section + depth=2 caps Section A at trunk + direct children.
    const sec_a_d2 = try renderNavWithOptions(gpa, g.nodes, nav, a_grand, "sec-a/child/grand.html", .{
        .scope = .section,
        .max_depth = 2,
    });
    defer gpa.free(sec_a_d2);
    try std.testing.expectEqualStrings(
        "<nav class=\"site-nav\" aria-label=\"Site\">\n" ++
            "<ul>\n" ++
            "<li class=\"site-nav__trunk is-ancestor\"><a href=\"../../sec-a.html\">Section A</a>\n" ++
            "<ul>\n" ++
            "<li class=\"site-nav__satellite is-ancestor\"><a href=\"../child.html\">A Child</a></li>\n" ++
            "</ul>\n" ++
            "</li>\n" ++
            "</ul>\n" ++
            "</nav>",
        sec_a_d2,
    );

    // depth=1 with scope=section renders only the owning root Trunk.
    const sec_a_d1 = try renderNavWithOptions(gpa, g.nodes, nav, a_grand, "sec-a/child/grand.html", .{
        .scope = .section,
        .max_depth = 1,
    });
    defer gpa.free(sec_a_d1);
    try std.testing.expectEqualStrings(
        "<nav class=\"site-nav\" aria-label=\"Site\">\n" ++
            "<ul>\n" ++
            "<li class=\"site-nav__trunk is-ancestor\"><a href=\"../../sec-a.html\">Section A</a></li>\n" ++
            "</ul>\n" ++
            "</nav>",
        sec_a_d1,
    );

    // Published grandchild under a drafted intermediate node still renders the
    // owning published Trunk (marked is-ancestor) and live siblings while pruning
    // the drafted intermediate subtree.
    const from_hidden = try renderNavWithOptions(gpa, g.nodes, nav, a_hidden, "sec-a/draft-sub/hidden.html", .{ .scope = .section });
    defer gpa.free(from_hidden);
    try std.testing.expect(std.mem.indexOf(u8, from_hidden, "site-nav__trunk is-ancestor") != null);
    try std.testing.expect(std.mem.indexOf(u8, from_hidden, ">A Child</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, from_hidden, "A Draft") == null);
    try std.testing.expect(std.mem.indexOf(u8, from_hidden, "A Hidden Grand") == null);
    try std.testing.expect(std.mem.indexOf(u8, from_hidden, "Section B") == null);

    // Section B strict HTML 4.01 omits nav/aria and keeps div.site-nav + ul.
    const sec_b_strict = try renderNavWithOptions(gpa, g.nodes, nav, b_only, "sec-b/only.html", .{
        .scope = .section,
        .strict = true,
    });
    defer gpa.free(sec_b_strict);
    try std.testing.expectEqualStrings(
        "<div class=\"site-nav\">\n" ++
            "<ul>\n" ++
            "<li class=\"site-nav__trunk is-ancestor\"><a href=\"../sec-b.html\">Section B</a>\n" ++
            "<ul>\n" ++
            "<li class=\"site-nav__satellite is-current\"><a href=\"only.html\">B Only</a></li>\n" ++
            "</ul>\n" ++
            "</li>\n" ++
            "</ul>\n" ++
            "</div>",
        sec_b_strict,
    );

    // Draft root Trunk (and published Satellite under it): pruned without
    // re-rooting; HTML5 emits empty wrapper, HTML4 Strict omits empty <ul>.
    for ([_]struct { idx: u32, path: []const u8 }{
        .{ .idx = draft_root, .path = "sec-draft.html" },
        .{ .idx = draft_pub_kid, .path = "sec-draft/pub-kid.html" },
    }) |case| {
        const html5 = try renderNavWithOptions(gpa, g.nodes, nav, case.idx, case.path, .{ .scope = .section });
        defer gpa.free(html5);
        try std.testing.expectEqualStrings("<nav class=\"site-nav\" aria-label=\"Site\">\n<ul>\n</ul>\n</nav>", html5);

        const strict = try renderNavWithOptions(gpa, g.nodes, nav, case.idx, case.path, .{ .scope = .section, .strict = true });
        defer gpa.free(strict);
        try std.testing.expectEqualStrings("<div class=\"site-nav\">\n</div>", strict);
    }
}

test "single-trunk site renders byte-identical nav under site and section scopes" {
    const gpa = std.testing.allocator;
    var nodes = [_]graph_mod.Node{
        .{ .id = "index", .source_path = "index.md", .title = "Home" },
        .{ .id = "a", .source_path = "a.md", .title = "A", .parent = "index" },
        .{ .id = "a/b", .source_path = "a/b.md", .title = "B", .parent = "a" },
    };
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    try graph_mod.validate(gpa, gpa, &nodes, &diags);
    const g = try graph_mod.freeze(gpa, &nodes, null);
    defer gpa.free(g.edges);
    const nav = try graph_mod.buildNavWithOptions(gpa, g.nodes, .{ .include_siblings = false });
    defer graph_mod.freeNav(gpa, nav);

    for ([_]?u32{ null, 1, 2 }) |depth| {
        for ([_]bool{ false, true }) |strict| {
            const site_html = try renderNavWithOptions(gpa, g.nodes, nav, 0, "a.html", .{ .max_depth = depth, .scope = .site, .strict = strict });
            defer gpa.free(site_html);
            const sec_html = try renderNavWithOptions(gpa, g.nodes, nav, 0, "a.html", .{ .max_depth = depth, .scope = .section, .strict = strict });
            defer gpa.free(sec_html);
            try std.testing.expectEqualStrings(site_html, sec_html);
        }
    }
}
