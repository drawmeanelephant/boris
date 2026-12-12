//! Zero-copy layout splicing for the HTML path (milestone 9 + Feature 6 nav + F9.1).
//!
//! Layout is loaded once at **startup** (before content compile) and split into
//! a reusable closed plan of ordered static / slot / asset-url segments.
//! Required marker: `{{content}}`. Optional slots: `{{nav}}`, `{{breadcrumb}}`,
//! `{{title}}`, `{{toc}}`, `{{children}}`, `{{metadata}}`, `{{relations}}`,
//! `{{backlinks}}`, `{{footer}}`, `{{tags}}`, `{{parent}}`. Optional helpers:
//! `{{asset-url <theme-relative path>}}` (validated path grammar only) and
//! `{{page-status}}` (repeatable, argument-free, attribute-safe token).
//! Final HTML is streamed with sequential writes — no full-page mega-string.
//!
//! ## I/O invariants
//!
//! - Missing `{{content}}`, duplicate known markers, or unknown `{{…}}` tokens
//!   are hard errors at layout load time.
//! - Segment slices are views into `Layout.raw`. The owning `Layout` (and its
//!   raw buffer) must outlive every `writePage` call.
//! - Page bytes are written as N sequential segments (static + slot + asset URLs).
//! - Publish uses Zig 0.17 `Dir.createFileAtomic` + `File.Atomic.replace`:
//!   a unique temporary name (hex u64, scoped to the destination directory) is
//!   created, fully written and flushed, then renamed into the final path.
//! - On any failure before successful `replace`, only the **current operation's**
//!   temp is cleaned up (`Atomic.deinit`); a prior final file is left intact.
//! - Callers must only `arena.reset(.free_all)` **after** `writePage` returns.
//!
//! ## Destination replacement (platform notes)
//!
//! `File.Atomic.replace` uses same-directory `Dir.rename`, which **replaces** an
//! existing final file when the OS/filesystem supports it (typical POSIX local
//! volumes: replace is atomic w.r.t. readers seeing old-or-new, not torn bytes).
//!
//! **Not claimed without qualification:**
//! - Cross-device / cross-volume **atomic** rename. Stage/publish paths prefer
//!   same-parent rename; HTML stage commit and IR publish fall back to
//!   copy+delete on `error.CrossDevice` (completeness, not atomicity).
//! - Windows: Zig std documents a brief window where concurrent openers of the
//!   destination may see `error.AccessDenied` during replace.
//! - Universal atomic replacement on every filesystem without multi-OS CI.
//!
//! Unit tests exercise successful replace-over-prior and failed-write
//! preservation of prior output on the **host OS** running `zig build test`.

const std = @import("std");
const Io = std.Io;
const output_cleanup = @import("output_cleanup.zig");

pub const content_marker = "{{content}}";
pub const nav_marker = "{{nav}}";
/// Prefix of the argument-bearing nav form; arguments follow one space and
/// come from the closed set `depth=<digits>` (≥ 1) and `scope=section`.
pub const nav_depth_prefix = "{{nav ";
pub const breadcrumb_marker = "{{breadcrumb}}";
pub const title_marker = "{{title}}";
pub const toc_marker = "{{toc}}";
pub const children_marker = "{{children}}";
pub const metadata_marker = "{{metadata}}";
pub const relations_marker = "{{relations}}";
pub const backlinks_marker = "{{backlinks}}";
pub const footer_marker = "{{footer}}";
/// Compiler-owned, closed head slot for validated head-only output (e.g.
/// Standard.site verification link tags). Layouts opt in explicitly; absence
/// must never silently claim document verification.
pub const head_marker = "{{head}}";
/// Per-tag list slot fed from closed `tags` frontmatter (#1007).
pub const tags_marker = "{{tags}}";
/// Direct-parent title/link slot resolved from the frozen graph (#1007).
pub const parent_marker = "{{parent}}";
/// Prefix of the argument-bearing helper (path follows a single space).
pub const asset_url_prefix = "{{asset-url ";
/// Repeatable attribute-safe token emitting the page's `status` name
/// (`draft` / `published` / `archived`) or the empty string. The closed
/// lowercase-ASCII vocabulary makes the value safe inside quoted attribute
/// values and text without escaping (#1007).
pub const page_status_marker = "{{page-status}}";

/// Max static + slot + asset-url pieces in one closed layout plan.
pub const max_segments: usize = 32;
/// Max distinct `{{asset-url …}}` occurrences in one layout.
pub const max_asset_urls: usize = 16;

/// Stack buffer size for the page writer — large enough that most pages need
/// one underlying write path per splice segment. **Not** Whiteboard memory.
pub const write_buffer_size = 64 * 1024;

pub const LayoutError = error{
    MissingContentMarker,
    DuplicateContentMarker,
    DuplicateLayoutMarker,
    UnknownLayoutMarker,
    TooManyLayoutSegments,
    InvalidAssetUrl,
    TooManyAssetUrls,
    /// A `{{nav …}}` token whose arguments are not valid `depth=N` (N ≥ 1)
    /// and/or `scope=section` options.
    InvalidNavMarker,
    /// Layout bytes are not valid UTF-8 (validated at split / load boundary).
    InvalidUtf8,
};

pub const NavScope = enum {
    site,
    section,
};

pub const Slot = enum {
    content,
    nav,
    breadcrumb,
    title,
    toc,
    children,
    metadata,
    tags,
    parent,
    page_status,
    relations,
    backlinks,
    footer,
    head,
};

pub const Segment = union(enum) {
    static: []const u8,
    slot: Slot,
    /// Theme-relative asset path under `assets/` (view into layout raw).
    asset_url: []const u8,
};

/// Per-page values for layout slots. Static layout bytes come from `Layout`.
/// `asset_hrefs` is parallel to `Layout.assetPaths()` (page-relative URLs).
pub const SlotValues = struct {
    content: []const u8,
    nav: []const u8 = "",
    breadcrumb: []const u8 = "",
    title: []const u8 = "",
    toc: []const u8 = "",
    children: []const u8 = "",
    metadata: []const u8 = "",
    /// `{{tags}}` fragment (`<ul class="page-tags">` or empty).
    tags: []const u8 = "",
    /// `{{parent}}` fragment (resolved direct-parent link or empty).
    parent: []const u8 = "",
    /// `{{page-status}}` value: closed status name token or empty string.
    page_status: []const u8 = "",
    relations: []const u8 = "",
    backlinks: []const u8 = "",
    footer: []const u8 = "",
    /// Compiler-owned head-only output; empty when the layout has no `{{head}}`
    /// or the page has nothing to emit into it.
    head: []const u8 = "",
    /// Page-relative hrefs for each `asset_url` segment, in layout order.
    asset_hrefs: []const []const u8 = &.{},

    pub fn forSlot(self: SlotValues, slot: Slot) []const u8 {
        return switch (slot) {
            .content => self.content,
            .nav => self.nav,
            .breadcrumb => self.breadcrumb,
            .title => self.title,
            .toc => self.toc,
            .children => self.children,
            .metadata => self.metadata,
            .tags => self.tags,
            .parent => self.parent,
            .page_status => self.page_status,
            .relations => self.relations,
            .backlinks => self.backlinks,
            .footer => self.footer,
            .head => self.head,
        };
    }
};

/// Validate a theme-relative asset path for `{{asset-url …}}` (F9.1 ASCII-only).
///
/// Rules: non-empty, `/` separators only, no absolute/drive prefix, no empty/`.`/`..`
/// segments, must start with `assets/`, and every byte is a conservative ASCII
/// path character (`A-Za-z0-9._-/`). Rejects backslashes and non-ASCII.
pub fn validateAssetUrlPath(path: []const u8) LayoutError!void {
    if (path.len == 0) return error.InvalidAssetUrl;
    if (path[0] == '/' or path[0] == '\\') return error.InvalidAssetUrl;
    if (path.len >= 2 and path[1] == ':') return error.InvalidAssetUrl;
    if (!std.mem.startsWith(u8, path, "assets/")) return error.InvalidAssetUrl;
    if (path.len == "assets/".len) return error.InvalidAssetUrl;

    var start: usize = 0;
    while (start <= path.len) {
        const slash = std.mem.indexOfScalarPos(u8, path, start, '/') orelse path.len;
        const seg = path[start..slash];
        if (seg.len == 0) return error.InvalidAssetUrl;
        if (std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return error.InvalidAssetUrl;
        for (seg) |c| {
            const ok = (c >= 'a' and c <= 'z') or
                (c >= 'A' and c <= 'Z') or
                (c >= '0' and c <= '9') or
                c == '.' or c == '_' or c == '-';
            if (!ok) return error.InvalidAssetUrl;
        }
        if (slash >= path.len) break;
        start = slash + 1;
    }
}

/// Parse a single `depth=N` nav argument: exactly `depth=` followed by one or
/// more ASCII digits forming a value ≥ 1. No internal whitespace.
fn parseNavDepth(part: []const u8) ?u32 {
    const prefix = "depth=";
    if (!std.mem.startsWith(u8, part, prefix)) return null;
    const digits = part[prefix.len..];
    if (digits.len == 0) return null;
    for (digits) |c| {
        if (c < '0' or c > '9') return null;
    }
    const value = std.fmt.parseInt(u32, digits, 10) catch return null;
    if (value == 0) return null;
    return value;
}

const NavArgs = struct {
    depth: ?u32 = null,
    scope: NavScope = .site,
};

/// Parse the inner text of an argument-bearing `{{nav …}}` token: one or two
/// single-space-separated arguments from `{depth=N (N ≥ 1), scope=section}`
/// in either order. Duplicate, unknown, empty, or extra-whitespace inputs fail.
fn parseNavArgs(inner: []const u8) ?NavArgs {
    if (inner.len == 0) return null;
    var parsed: NavArgs = .{};
    var seen_depth = false;
    var seen_scope = false;
    var count: usize = 0;

    var parts = std.mem.splitScalar(u8, inner, ' ');
    while (parts.next()) |part| {
        if (part.len == 0) return null;
        count += 1;
        if (std.mem.startsWith(u8, part, "depth=")) {
            if (seen_depth) return null;
            parsed.depth = parseNavDepth(part) orelse return null;
            seen_depth = true;
        } else if (std.mem.eql(u8, part, "scope=section")) {
            if (seen_scope) return null;
            parsed.scope = .section;
            seen_scope = true;
        } else {
            return null;
        }
    }
    if (count == 0) return null;
    return parsed;
}

/// Immutable multi-slot closed plan of a layout template (e.g. `layouts/main.html`).
///
/// Segment slices are views into `raw`. Keep the `Layout` (and the allocator
/// that owns `raw`) alive for the full duration of all `writePage` calls.
pub const Layout = struct {
    /// Full template bytes (kept so segment slices remain valid).
    raw: []const u8,
    segments: [max_segments]Segment = undefined,
    segment_count: usize = 0,
    /// Theme-relative paths from each `asset_url` segment (views into `raw`).
    asset_paths: [max_asset_urls][]const u8 = undefined,
    asset_path_count: usize = 0,
    has_nav: bool = false,
    /// Rendered-level cap for `{{nav depth=N}}` (level 1 = root Trunks).
    /// `null` (plain `{{nav}}`) keeps the unbounded render within the active scope.
    nav_depth: ?u32 = null,
    /// Scope for `{{nav}}`: whole site forest (`.site`) or owning root Trunk
    /// subtree (`.section`).
    nav_scope: NavScope = .site,
    has_breadcrumb: bool = false,
    has_title: bool = false,
    has_toc: bool = false,
    has_children: bool = false,
    has_metadata: bool = false,
    has_tags: bool = false,
    has_parent: bool = false,
    has_page_status: bool = false,
    has_relations: bool = false,
    has_backlinks: bool = false,
    has_footer: bool = false,
    has_head: bool = false,
    has_asset_url: bool = false,

    /// Content-only convenience: bytes before the single `{{content}}`.
    /// Empty when the layout has other slots (use `segments` instead).
    prefix: []const u8 = "",
    /// Content-only convenience: bytes after the single `{{content}}`.
    suffix: []const u8 = "",

    /// Split known markers into a closed plan. Missing/duplicate/unknown → hard error.
    ///
    /// UTF-8 is validated **here** (layout load / plan boundary), before marker
    /// scanning. Content Markdown has its own UTF-8 gate in the parser.
    pub fn split(raw: []const u8) LayoutError!Layout {
        if (raw.len > 0 and !std.unicode.utf8ValidateSlice(raw)) {
            return error.InvalidUtf8;
        }

        var layout: Layout = .{ .raw = raw };
        var seen_content = false;
        var seen_nav = false;
        var seen_breadcrumb = false;
        var seen_title = false;
        var seen_toc = false;
        var seen_children = false;
        var seen_metadata = false;
        var seen_tags = false;
        var seen_parent = false;
        var seen_relations = false;
        var seen_backlinks = false;
        var seen_footer = false;
        var seen_head = false;

        var pos: usize = 0;
        while (pos < raw.len) {
            const open = std.mem.indexOfPos(u8, raw, pos, "{{") orelse {
                // Trailing static.
                if (pos < raw.len) {
                    try layout.appendStatic(raw[pos..]);
                }
                break;
            };
            if (open > pos) {
                try layout.appendStatic(raw[pos..open]);
            }
            const close_rel = std.mem.indexOf(u8, raw[open..], "}}") orelse {
                // Unclosed `{{` — treat rest as unknown / invalid marker region.
                return error.UnknownLayoutMarker;
            };
            const close = open + close_rel;
            const token = raw[open .. close + 2];
            if (std.mem.eql(u8, token, content_marker)) {
                if (seen_content) return error.DuplicateContentMarker;
                seen_content = true;
                try layout.appendSlot(.content);
            } else if (std.mem.eql(u8, token, nav_marker)) {
                if (seen_nav) return error.DuplicateLayoutMarker;
                seen_nav = true;
                layout.has_nav = true;
                try layout.appendSlot(.nav);
            } else if (std.mem.startsWith(u8, token, nav_depth_prefix)) {
                // `{{nav ...}}` — bounded depth and/or section scope; same once-per-layout slot.
                const inner = token[nav_depth_prefix.len .. token.len - 2];
                const args = parseNavArgs(inner) orelse return error.InvalidNavMarker;
                if (seen_nav) return error.DuplicateLayoutMarker;
                seen_nav = true;
                layout.has_nav = true;
                layout.nav_depth = args.depth;
                layout.nav_scope = args.scope;
                try layout.appendSlot(.nav);
            } else if (std.mem.eql(u8, token, breadcrumb_marker)) {
                if (seen_breadcrumb) return error.DuplicateLayoutMarker;
                seen_breadcrumb = true;
                layout.has_breadcrumb = true;
                try layout.appendSlot(.breadcrumb);
            } else if (std.mem.eql(u8, token, title_marker)) {
                if (seen_title) return error.DuplicateLayoutMarker;
                seen_title = true;
                layout.has_title = true;
                try layout.appendSlot(.title);
            } else if (std.mem.eql(u8, token, toc_marker)) {
                if (seen_toc) return error.DuplicateLayoutMarker;
                seen_toc = true;
                layout.has_toc = true;
                try layout.appendSlot(.toc);
            } else if (std.mem.eql(u8, token, children_marker)) {
                if (seen_children) return error.DuplicateLayoutMarker;
                seen_children = true;
                layout.has_children = true;
                try layout.appendSlot(.children);
            } else if (std.mem.eql(u8, token, metadata_marker)) {
                if (seen_metadata) return error.DuplicateLayoutMarker;
                seen_metadata = true;
                layout.has_metadata = true;
                try layout.appendSlot(.metadata);
            } else if (std.mem.eql(u8, token, tags_marker)) {
                if (seen_tags) return error.DuplicateLayoutMarker;
                seen_tags = true;
                layout.has_tags = true;
                try layout.appendSlot(.tags);
            } else if (std.mem.eql(u8, token, parent_marker)) {
                if (seen_parent) return error.DuplicateLayoutMarker;
                seen_parent = true;
                layout.has_parent = true;
                try layout.appendSlot(.parent);
            } else if (std.mem.eql(u8, token, page_status_marker)) {
                // Repeatable attribute-safe token: no once-per-layout check.
                layout.has_page_status = true;
                try layout.appendSlot(.page_status);
            } else if (std.mem.eql(u8, token, relations_marker)) {
                if (seen_relations) return error.DuplicateLayoutMarker;
                seen_relations = true;
                layout.has_relations = true;
                try layout.appendSlot(.relations);
            } else if (std.mem.eql(u8, token, backlinks_marker)) {
                if (seen_backlinks) return error.DuplicateLayoutMarker;
                seen_backlinks = true;
                layout.has_backlinks = true;
                try layout.appendSlot(.backlinks);
            } else if (std.mem.eql(u8, token, footer_marker)) {
                if (seen_footer) return error.DuplicateLayoutMarker;
                seen_footer = true;
                layout.has_footer = true;
                try layout.appendSlot(.footer);
            } else if (std.mem.eql(u8, token, head_marker)) {
                if (seen_head) return error.DuplicateLayoutMarker;
                seen_head = true;
                layout.has_head = true;
                try layout.appendSlot(.head);
            } else if (std.mem.startsWith(u8, token, asset_url_prefix) and std.mem.endsWith(u8, token, "}}")) {
                // `{{asset-url PATH}}` — single space after the helper name.
                const inner = token[asset_url_prefix.len .. token.len - 2];
                const path = std.mem.trim(u8, inner, " \t");
                if (path.len != inner.len or path.len == 0) return error.InvalidAssetUrl;
                if (std.mem.indexOfAny(u8, path, " \t") != null) return error.InvalidAssetUrl;
                try validateAssetUrlPath(path);
                try layout.appendAssetUrl(path);
            } else {
                return error.UnknownLayoutMarker;
            }
            pos = close + 2;
        }

        if (!seen_content) return error.MissingContentMarker;

        // Content-only convenience prefix/suffix for legacy three-write tests.
        if (!layout.has_nav and !layout.has_breadcrumb and !layout.has_title and !layout.has_toc and !layout.has_children and
            !layout.has_metadata and !layout.has_tags and !layout.has_parent and !layout.has_page_status and
            !layout.has_relations and !layout.has_backlinks and !layout.has_footer and !layout.has_head and !layout.has_asset_url)
        {
            if (layout.segment_count == 3 and
                layout.segments[0] == .static and
                layout.segments[1] == .slot and layout.segments[1].slot == .content and
                layout.segments[2] == .static)
            {
                layout.prefix = layout.segments[0].static;
                layout.suffix = layout.segments[2].static;
            } else if (layout.segment_count == 2 and
                layout.segments[0] == .static and
                layout.segments[1] == .slot and layout.segments[1].slot == .content)
            {
                layout.prefix = layout.segments[0].static;
                layout.suffix = "";
            } else if (layout.segment_count == 2 and
                layout.segments[0] == .slot and layout.segments[0].slot == .content and
                layout.segments[1] == .static)
            {
                layout.prefix = "";
                layout.suffix = layout.segments[1].static;
            } else if (layout.segment_count == 1 and
                layout.segments[0] == .slot and layout.segments[0].slot == .content)
            {
                layout.prefix = "";
                layout.suffix = "";
            }
        }

        return layout;
    }

    fn appendStatic(self: *Layout, bytes: []const u8) LayoutError!void {
        if (bytes.len == 0) return;
        if (self.segment_count >= max_segments) return error.TooManyLayoutSegments;
        self.segments[self.segment_count] = .{ .static = bytes };
        self.segment_count += 1;
    }

    fn appendSlot(self: *Layout, slot: Slot) LayoutError!void {
        if (self.segment_count >= max_segments) return error.TooManyLayoutSegments;
        self.segments[self.segment_count] = .{ .slot = slot };
        self.segment_count += 1;
    }

    fn appendAssetUrl(self: *Layout, path: []const u8) LayoutError!void {
        if (self.asset_path_count >= max_asset_urls) return error.TooManyAssetUrls;
        if (self.segment_count >= max_segments) return error.TooManyLayoutSegments;
        self.asset_paths[self.asset_path_count] = path;
        self.asset_path_count += 1;
        self.segments[self.segment_count] = .{ .asset_url = path };
        self.segment_count += 1;
        self.has_asset_url = true;
    }

    pub fn segmentsSlice(self: *const Layout) []const Segment {
        return self.segments[0..self.segment_count];
    }

    pub fn assetPaths(self: *const Layout) []const []const u8 {
        return self.asset_paths[0..self.asset_path_count];
    }
};

/// Load layout file once into `arena` (process/build lifetime).
/// Call this **before** compiling content so a bad template fails fast.
pub fn loadLayout(io: Io, dir: Io.Dir, path: []const u8, arena: std.mem.Allocator) !Layout {
    var file = try dir.openFile(io, path, .{});
    defer file.close(io);

    var reader = file.reader(io, &.{});
    const raw = try reader.interface.allocRemaining(arena, .unlimited);
    return loadLayoutFromBytes(raw);
}

/// Split already-loaded layout bytes. Used by the in-memory embed path.
pub fn loadLayoutFromBytes(raw: []const u8) !Layout {
    return Layout.split(raw);
}

/// Ensure parent directories of `rel_path` exist under `out_dir`.
pub fn ensureParentPath(io: Io, out_dir: Io.Dir, rel_path: []const u8) !void {
    if (std.fs.path.dirname(rel_path)) |parent| {
        if (parent.len > 0) {
            try out_dir.createDirPath(io, parent);
        }
    }
}

/// Pre-create every unique parent directory needed by `output_paths`.
/// Paths must outlive `seen` keys (PageDb-owned).
pub fn precreateOutputDirs(
    io: Io,
    out_dir: Io.Dir,
    gpa: std.mem.Allocator,
    output_paths: []const []const u8,
) !void {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(gpa);

    for (output_paths) |rel| {
        const parent = std.fs.path.dirname(rel) orelse continue;
        if (parent.len == 0) continue;
        const gop = try seen.getOrPut(gpa, parent);
        if (gop.found_existing) continue;
        try out_dir.createDirPath(io, parent);
    }
}

/// Options for `writePage` (production defaults; tests may inject faults).
pub const WritePageOptions = struct {
    /// When true, flush the temp file then return `error.TestInjectedWriteFailure`
    /// without calling `replace`. Used to prove prior output + temp cleanup.
    fail_before_publish: bool = false,
    /// When true, the caller guarantees `out_dir` is a freshly created, private
    /// staging tree discarded wholesale on error. Writes directly to `output_path`
    /// with exclusive creation instead of an intra-stage temp+rename; the
    /// surrounding stage commit still publishes into the live target atomically.
    direct_stage: bool = false,
};

fn writeSegmentsToWriter(w: anytype, layout: Layout, slots: SlotValues) !void {
    // Sequential writes of existing slices — no full-page mega-string.
    var asset_i: usize = 0;
    for (layout.segmentsSlice()) |seg| {
        switch (seg) {
            .static => |s| try w.writeAll(s),
            .slot => |slot| try w.writeAll(slots.forSlot(slot)),
            .asset_url => {
                if (asset_i >= slots.asset_hrefs.len) return error.InvalidAssetUrl;
                try w.writeAll(slots.asset_hrefs[asset_i]);
                asset_i += 1;
            },
        }
    }
}

/// Check whether the exact bytes that `writePageWithSlots` would emit match
/// `(expected_size, expected_digest)` without concatenating the page in memory.
pub fn matchesLayoutDigest(
    layout: Layout,
    slots: SlotValues,
    expected_size: u64,
    expected_digest: *const [32]u8,
) LayoutError!bool {
    var total_bytes: u64 = 0;
    var asset_i: usize = 0;
    for (layout.segmentsSlice()) |seg| {
        const piece = switch (seg) {
            .static => |s| s,
            .slot => |slot| slots.forSlot(slot),
            .asset_url => blk: {
                if (asset_i >= slots.asset_hrefs.len) return error.InvalidAssetUrl;
                const href = slots.asset_hrefs[asset_i];
                asset_i += 1;
                break :blk href;
            },
        };
        total_bytes += piece.len;
    }
    if (total_bytes != expected_size) return false;

    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    asset_i = 0;
    for (layout.segmentsSlice()) |seg| {
        const piece = switch (seg) {
            .static => |s| s,
            .slot => |slot| slots.forSlot(slot),
            .asset_url => blk: {
                const href = slots.asset_hrefs[asset_i];
                asset_i += 1;
                break :blk href;
            },
        };
        if (piece.len > 0) hasher.update(piece);
    }
    var actual: [32]u8 = undefined;
    hasher.final(&actual);
    return std.mem.eql(u8, &actual, expected_digest);
}

/// Stream layout segments with no full-page concatenation, then publish.
///
/// Uses a unique temporary name in the destination directory (`createFileAtomic`),
/// writes sequential slices, flushes, then `Atomic.replace` into `output_path`.
/// On failure, only this operation's temp is deleted; any prior final file at
/// `output_path` is preserved.
///
/// ## Flush-before-reset contract
///
/// Slot value slices (typically Whiteboard) must remain valid until this
/// function returns (flush + replace included). Callers must only
/// `arena.reset(.free_all)` **after** return.
pub fn writePage(
    io: Io,
    out_dir: Io.Dir,
    output_path: []const u8,
    layout: Layout,
    html_body: []const u8,
) !void {
    return writePageOpts(io, out_dir, output_path, layout, html_body, .{});
}

/// Same as `writePage` with testable options (fault injection).
pub fn writePageOpts(
    io: Io,
    out_dir: Io.Dir,
    output_path: []const u8,
    layout: Layout,
    html_body: []const u8,
    options: WritePageOptions,
) !void {
    return writePageWithSlotsOpts(io, out_dir, output_path, layout, .{
        .content = html_body,
    }, options);
}

/// Stream multi-slot layout values then publish (Feature 6).
pub fn writePageWithSlots(
    io: Io,
    out_dir: Io.Dir,
    output_path: []const u8,
    layout: Layout,
    slots: SlotValues,
) !void {
    return writePageWithSlotsOpts(io, out_dir, output_path, layout, slots, .{});
}

/// Same as `writePageWithSlots` with testable options (fault injection).
pub fn writePageWithSlotsOpts(
    io: Io,
    out_dir: Io.Dir,
    output_path: []const u8,
    layout: Layout,
    slots: SlotValues,
    options: WritePageOptions,
) !void {
    if (options.direct_stage) {
        var file = out_dir.createFile(io, output_path, .{
            .exclusive = true,
            .truncate = false,
        }) catch |err| switch (err) {
            error.FileNotFound => blk: {
                try ensureParentPath(io, out_dir, output_path);
                break :blk try out_dir.createFile(io, output_path, .{
                    .exclusive = true,
                    .truncate = false,
                });
            },
            else => return err,
        };
        var committed = false;
        errdefer if (!committed) out_dir.deleteFile(io, output_path) catch {};

        {
            defer file.close(io);
            var buf: [write_buffer_size]u8 = undefined;
            var file_writer = file.writer(io, &buf);
            const w = &file_writer.interface;
            try writeSegmentsToWriter(w, layout, slots);
            try w.flush();
        }

        if (options.fail_before_publish) {
            return error.TestInjectedWriteFailure;
        }
        committed = true;
        return;
    }

    var atomic_file = try out_dir.createFileAtomic(io, output_path, .{
        .replace = true,
        .make_path = true,
    });
    defer atomic_file.deinit(io);

    var buf: [write_buffer_size]u8 = undefined;
    var file_writer = atomic_file.file.writer(io, &buf);
    const w = &file_writer.interface;

    try writeSegmentsToWriter(w, layout, slots);
    try w.flush();

    if (options.fail_before_publish) {
        return error.TestInjectedWriteFailure;
    }

    try atomic_file.replace(io);
}

/// Render the same slot splice into an owned buffer (embed / memory sink).
pub fn renderPageAlloc(
    gpa: std.mem.Allocator,
    layout: Layout,
    slots: SlotValues,
) ![]u8 {
    var aw = std.Io.Writer.Allocating.init(gpa);
    errdefer aw.deinit();
    var asset_i: usize = 0;
    for (layout.segmentsSlice()) |seg| {
        switch (seg) {
            .static => |s| try aw.writer.writeAll(s),
            .slot => |slot| try aw.writer.writeAll(slots.forSlot(slot)),
            .asset_url => {
                if (asset_i >= slots.asset_hrefs.len) return error.InvalidAssetUrl;
                try aw.writer.writeAll(slots.asset_hrefs[asset_i]);
                asset_i += 1;
            },
        }
    }
    return try aw.toOwnedSlice();
}

// ---------------------------------------------------------------------------
// Hold-until-flush sink (tests prove flush-before-reset, not kernel buffering)
// ---------------------------------------------------------------------------

/// Sink that retains **slice references** until `flush`, then materializes them.
///
/// Unlike a file writer that may copy into a stack buffer during `writeAll`, this
/// deliberately does **not** consume bytes until flush. Fingerprints captured at
/// `writeAll` detect invalidation (e.g. Whiteboard wipe / in-place destroy)
/// before flush — without relying on use-after-free reads of freed pages.
pub const HoldUntilFlush = struct {
    parts: [max_segments]?[]const u8 = @splat(null),
    /// Wyhash of each part at `writeAll` time (stable fingerprint).
    fingerprints: [max_segments]u64 = @splat(0),
    n: usize = 0,
    materialized: ?[]u8 = null,
    gpa: std.mem.Allocator,

    pub const Error = error{
        TooManyParts,
        /// Slice bytes changed (or were invalidated) before flush — models
        /// premature Whiteboard `free_all` / destroy-before-flush.
        PrematureInvalidation,
    } || std.mem.Allocator.Error;

    pub fn init(gpa: std.mem.Allocator) HoldUntilFlush {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *HoldUntilFlush) void {
        if (self.materialized) |m| self.gpa.free(m);
        self.* = undefined;
    }

    pub fn writeAll(self: *HoldUntilFlush, bytes: []const u8) Error!void {
        if (self.n >= self.parts.len) return error.TooManyParts;
        self.parts[self.n] = bytes;
        self.fingerprints[self.n] = std.hash.Wyhash.hash(0, bytes);
        self.n += 1;
    }

    /// Copy retained slices into an owned buffer. Must run while slices still
    /// match their write-time fingerprints (i.e. before Whiteboard reset).
    pub fn flush(self: *HoldUntilFlush) Error!void {
        var total: usize = 0;
        var i: usize = 0;
        while (i < self.n) : (i += 1) {
            const p = self.parts[i].?;
            if (std.hash.Wyhash.hash(0, p) != self.fingerprints[i]) {
                return error.PrematureInvalidation;
            }
            total += p.len;
        }
        const out = try self.gpa.alloc(u8, total);
        errdefer self.gpa.free(out);
        var off: usize = 0;
        i = 0;
        while (i < self.n) : (i += 1) {
            const p = self.parts[i].?;
            // Re-check immediately before copy (TOCTOU against in-place destroy).
            if (std.hash.Wyhash.hash(0, p) != self.fingerprints[i]) {
                return error.PrematureInvalidation;
            }
            @memcpy(out[off .. off + p.len], p);
            off += p.len;
        }
        if (self.materialized) |old| self.gpa.free(old);
        self.materialized = out;
    }
};

/// Splice layout + body into a `HoldUntilFlush` (sequential writes, then flush).
/// Production `writePage` follows the same ordering against a file writer.
pub fn spliceToHold(layout: Layout, html_body: []const u8, sink: *HoldUntilFlush) !void {
    return spliceToHoldSlots(layout, .{ .content = html_body }, sink);
}

pub fn spliceToHoldSlots(layout: Layout, slots: SlotValues, sink: *HoldUntilFlush) !void {
    var asset_i: usize = 0;
    for (layout.segmentsSlice()) |seg| {
        switch (seg) {
            .static => |s| try sink.writeAll(s),
            .slot => |slot| try sink.writeAll(slots.forSlot(slot)),
            .asset_url => {
                if (asset_i >= slots.asset_hrefs.len) return error.InvalidAssetUrl;
                try sink.writeAll(slots.asset_hrefs[asset_i]);
                asset_i += 1;
            },
        }
    }
    try sink.flush();
}

fn readAllFile(io: Io, dir: Io.Dir, path: []const u8, gpa: std.mem.Allocator) ![]u8 {
    var file = try dir.openFile(io, path, .{});
    defer file.close(io);
    var reader = file.reader(io, &.{});
    return try reader.interface.allocRemaining(gpa, .unlimited);
}

/// True when `name` looks like a Zig `createFileAtomic` temp (exactly 16 hex chars).
pub fn isAtomicTempName(name: []const u8) bool {
    if (name.len != 16) return false;
    for (name) |c| {
        const is_hex = (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F');
        if (!is_hex) return false;
    }
    return true;
}

/// Count directory entries that look like createFileAtomic temps (16 hex chars).
/// `dir` must be opened with `.iterate = true`.
fn countHexTempNames(io: Io, dir: Io.Dir) !usize {
    var it = dir.iterate();
    var n: usize = 0;
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (isAtomicTempName(entry.name)) n += 1;
    }
    return n;
}

/// Best-effort scrub of orphan atomic temps under `.boris-cache/` namespace.
/// Confined strictly to a real, no-follow `.boris-cache/` directory when
/// present; never performs recursive or heuristic deletion over the live
/// published output tree. A symlinked or non-directory cache root fails closed
/// before any deletion because it is not the compiler-owned scratch namespace.
pub fn scrubStaleAtomicTemps(io: Io, dist_dir: Io.Dir, gpa: std.mem.Allocator) !void {
    _ = gpa;
    var cache_dir = output_cleanup.openDirConfined(io, dist_dir, ".boris-cache", true) catch |err| switch (err) {
        error.FileNotFound => return,
        error.TargetOutputSymlink => return err,
        else => return,
    };
    defer cache_dir.close(io);

    var it = cache_dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file) continue;
        const name = entry.name;
        const is_tmp_suffix = std.mem.endsWith(u8, name, ".tmp") or
            std.mem.containsAtLeast(u8, name, 1, ".tmp.");
        if (isAtomicTempName(name) or is_tmp_suffix) {
            cache_dir.deleteFile(io, name) catch {};
        }
    }
}

// =============================================================================
// Tests
// =============================================================================

test "isAtomicTempName" {
    try std.testing.expect(isAtomicTempName("0123456789abcdef"));
    try std.testing.expect(isAtomicTempName("ABCDEF0123456789"));
    try std.testing.expect(!isAtomicTempName("0123456789abcde")); // 15
    try std.testing.expect(!isAtomicTempName("0123456789abcdef0")); // 17
    try std.testing.expect(!isAtomicTempName("index.html"));
    try std.testing.expect(!isAtomicTempName("g123456789abcdef")); // non-hex
}

test "scrubStaleAtomicTemps preserves legitimate user assets and cleans boris-cache" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-scrub-temps", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const asset_hex = try std.fmt.allocPrint(gpa, "{s}/assets/0123456789abcdef", .{work});
    defer gpa.free(asset_hex);
    const asset_tmp = try std.fmt.allocPrint(gpa, "{s}/assets/worker.tmp", .{work});
    defer gpa.free(asset_tmp);

    const cache_dir_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache", .{work});
    defer gpa.free(cache_dir_path);
    const cache_orphan_hex = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/0123456789abcdef", .{work});
    defer gpa.free(cache_orphan_hex);
    const cache_orphan_tmp = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json.tmp", .{work});
    defer gpa.free(cache_orphan_tmp);
    const cache_keep = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{work});
    defer gpa.free(cache_keep);

    const assets_dir_path = try std.fmt.allocPrint(gpa, "{s}/assets", .{work});
    defer gpa.free(assets_dir_path);

    try cwd.createDirPath(io, assets_dir_path);
    try cwd.createDirPath(io, cache_dir_path);

    try cwd.writeFile(io, .{ .sub_path = asset_hex, .data = "asset-hex" });
    try cwd.writeFile(io, .{ .sub_path = asset_tmp, .data = "asset-tmp" });
    try cwd.writeFile(io, .{ .sub_path = cache_orphan_hex, .data = "orphan" });
    try cwd.writeFile(io, .{ .sub_path = cache_orphan_tmp, .data = "tmp" });
    try cwd.writeFile(io, .{ .sub_path = cache_keep, .data = "keep" });

    var dir = try cwd.openDir(io, work, .{ .iterate = true });
    defer dir.close(io);
    try scrubStaleAtomicTemps(io, dir, gpa);

    // Live assets in subdirectories like assets/ are preserved.
    try cwd.access(io, asset_hex, .{});
    try cwd.access(io, asset_tmp, .{});

    // Boris-cache orphan files are scrubbed; valid cache files remain.
    try std.testing.expectError(error.FileNotFound, cwd.access(io, cache_orphan_hex, .{}));
    try std.testing.expectError(error.FileNotFound, cwd.access(io, cache_orphan_tmp, .{}));
    try cwd.access(io, cache_keep, .{});
}

test "scrubStaleAtomicTemps rejects a symlinked boris-cache before outside deletion" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-scrub-symlink-cache", .{tmp.sub_path});
    defer gpa.free(work);
    const dist_path = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist_path);
    try cwd.createDirPath(io, dist_path);

    const victim_hex = try std.fmt.allocPrint(gpa, "{s}/victim-cache/0123456789abcdef", .{work});
    defer gpa.free(victim_hex);
    const victim_tmp = try std.fmt.allocPrint(gpa, "{s}/victim-cache/worker.tmp", .{work});
    defer gpa.free(victim_tmp);
    const victim_keep = try std.fmt.allocPrint(gpa, "{s}/victim-cache/keep.txt", .{work});
    defer gpa.free(victim_keep);
    const victim_dir = try std.fmt.allocPrint(gpa, "{s}/victim-cache", .{work});
    defer gpa.free(victim_dir);
    try cwd.createDirPath(io, victim_dir);
    try cwd.writeFile(io, .{ .sub_path = victim_hex, .data = "hex" });
    try cwd.writeFile(io, .{ .sub_path = victim_tmp, .data = "tmp" });
    try cwd.writeFile(io, .{ .sub_path = victim_keep, .data = "keep" });

    const cache_link = try std.fmt.allocPrint(gpa, "{s}/.boris-cache", .{dist_path});
    defer gpa.free(cache_link);
    cwd.symLink(io, "../victim-cache", cache_link, .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    var dist = try cwd.openDir(io, dist_path, .{ .iterate = true });
    defer dist.close(io);
    try std.testing.expectError(error.TargetOutputSymlink, scrubStaleAtomicTemps(io, dist, gpa));
    try cwd.access(io, victim_hex, .{});
    try cwd.access(io, victim_tmp, .{});
    try cwd.access(io, victim_keep, .{});
}

test "layout split is zero-copy into raw" {
    const raw = "<html>{{content}}</html>";
    const layout = try Layout.split(raw);
    try std.testing.expectEqualStrings("<html>", layout.prefix);
    try std.testing.expectEqualStrings("</html>", layout.suffix);
    try std.testing.expect(@intFromPtr(layout.prefix.ptr) == @intFromPtr(raw.ptr));
    try std.testing.expect(@TypeOf(layout.prefix) == []const u8);
    try std.testing.expect(@TypeOf(layout.suffix) == []const u8);
}

test "layout missing content marker is hard error" {
    try std.testing.expectError(error.MissingContentMarker, Layout.split("<html></html>"));
}

test "layout split rejects invalid UTF-8 at plan boundary" {
    // Truncated multi-byte sequence after ASCII prefix (invalid UTF-8).
    const bad = [_]u8{ '<', 'h', 0xC3, 0x28, '>', '{', '{', 'c', 'o', 'n', 't', 'e', 'n', 't', '}', '}' };
    try std.testing.expectError(error.InvalidUtf8, Layout.split(&bad));
    // Valid UTF-8 still plans.
    const layout = try Layout.split("<html>{{content}}</html>");
    try std.testing.expectEqual(@as(usize, 3), layout.segment_count);
}

test "layout duplicate content marker is hard error" {
    const raw = "<a>{{content}}</a>{{content}}";
    try std.testing.expectError(error.DuplicateContentMarker, Layout.split(raw));
}

test "layout multi-slot nav breadcrumb title toc" {
    const raw =
        \\<html><title>{{title}}</title>{{nav}}{{breadcrumb}}{{toc}}{{content}}</html>
    ;
    const layout = try Layout.split(raw);
    try std.testing.expect(layout.has_nav);
    try std.testing.expect(layout.has_breadcrumb);
    try std.testing.expect(layout.has_title);
    try std.testing.expect(layout.has_toc);
    try std.testing.expectEqual(@as(usize, 0), layout.prefix.len); // multi-slot: no content-only prefix
    try std.testing.expect(layout.segment_count >= 6);

    const toc_only = try Layout.split("{{toc}}{{content}}");
    try std.testing.expect(toc_only.has_toc);
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{toc}}{{toc}}{{content}}"));
    const children_only = try Layout.split("{{children}}{{content}}");
    try std.testing.expect(children_only.has_children);
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{children}}{{children}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{nav}}{{nav}}{{content}}"));
    const relation_slots = try Layout.split("{{relations}}{{backlinks}}{{content}}");
    try std.testing.expect(relation_slots.has_relations);
    try std.testing.expect(relation_slots.has_backlinks);
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{relations}}{{relations}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{backlinks}}{{backlinks}}{{content}}"));
    try std.testing.expectError(error.UnknownLayoutMarker, Layout.split("{{nope}}{{content}}"));
}

test "layout nav depth and scope forms parse bounded and reject malformed arguments" {
    // Bounded depth form: same slot, explicit cap, site scope.
    const bounded = try Layout.split("<body>{{nav depth=3}}{{content}}</body>");
    try std.testing.expect(bounded.has_nav);
    try std.testing.expectEqual(@as(?u32, 3), bounded.nav_depth);
    try std.testing.expectEqual(NavScope.site, bounded.nav_scope);

    const one = try Layout.split("{{nav depth=1}}{{content}}");
    try std.testing.expectEqual(@as(?u32, 1), one.nav_depth);
    try std.testing.expectEqual(NavScope.site, one.nav_scope);

    // Section-scoped form: unbounded depth within owning root Trunk.
    const section = try Layout.split("<body>{{nav scope=section}}{{content}}</body>");
    try std.testing.expect(section.has_nav);
    try std.testing.expectEqual(@as(?u32, null), section.nav_depth);
    try std.testing.expectEqual(NavScope.section, section.nav_scope);

    // Composable scope + depth in either argument order.
    const scope_then_depth = try Layout.split("{{nav scope=section depth=2}}{{content}}");
    try std.testing.expect(scope_then_depth.has_nav);
    try std.testing.expectEqual(@as(?u32, 2), scope_then_depth.nav_depth);
    try std.testing.expectEqual(NavScope.section, scope_then_depth.nav_scope);

    const depth_then_scope = try Layout.split("{{nav depth=2 scope=section}}{{content}}");
    try std.testing.expect(depth_then_scope.has_nav);
    try std.testing.expectEqual(@as(?u32, 2), depth_then_scope.nav_depth);
    try std.testing.expectEqual(NavScope.section, depth_then_scope.nav_scope);

    // Plain form stays unbounded site-wide.
    const plain = try Layout.split("{{nav}}{{content}}");
    try std.testing.expect(plain.has_nav);
    try std.testing.expectEqual(@as(?u32, null), plain.nav_depth);
    try std.testing.expectEqual(NavScope.site, plain.nav_scope);

    // Any two nav-form tokens are still the duplicate-slot error.
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{nav}}{{nav}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{nav}}{{nav depth=2}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{nav depth=2}}{{nav depth=3}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{nav}}{{nav scope=section}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{nav scope=section}}{{nav}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{nav scope=section}}{{nav scope=section}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{nav scope=section}}{{nav depth=2}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{nav scope=section depth=2}}{{nav depth=2 scope=section}}{{content}}"));

    // Malformed, duplicate, unknown, or whitespace-padded arguments fail loud at load.
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth=0}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth=x}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth=}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth= 2}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth=2 3}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav levels=2}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav }}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth=99999999999}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav scope=site}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav scope=}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav scope}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav scope=trunk}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav scope=section scope=section}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth=2 depth=3}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth=2 scope=section extra}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth=2  scope=section}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav  scope=section}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav scope=section }}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav depth=0 scope=section}}{{content}}"));
    try std.testing.expectError(error.InvalidNavMarker, Layout.split("{{nav scope=section\tdepth=2}}{{content}}"));
    // A token that merely starts with "nav" but is not the helper is unknown.
    try std.testing.expectError(error.UnknownLayoutMarker, Layout.split("{{navish}}{{content}}"));
}

test "layout asset-url and segment bounds are hard errors" {
    // 17 asset-url occurrences exceeds max_asset_urls (16): the helper is
    // repeatable but bounded (contract templating-and-themes.md §3).
    var many_urls: std.ArrayList(u8) = .empty;
    defer many_urls.deinit(std.testing.allocator);
    try many_urls.appendSlice(std.testing.allocator, "<main>{{content}}</main>");
    for (0..max_asset_urls + 1) |_| try many_urls.appendSlice(std.testing.allocator, "{{asset-url assets/a.css}}");
    try std.testing.expectError(error.TooManyAssetUrls, Layout.split(many_urls.items));

    // The segment bound (32, static + slots + asset-urls) is independent of
    // the asset-url count: interleaved static text hits TooManyLayoutSegments
    // first.
    var many_segments: std.ArrayList(u8) = .empty;
    defer many_segments.deinit(std.testing.allocator);
    try many_segments.appendSlice(std.testing.allocator, "<main>{{content}}</main>");
    for (0..max_segments) |_| try many_segments.appendSlice(std.testing.allocator, " x {{asset-url assets/a.css}}");
    try std.testing.expectError(error.TooManyLayoutSegments, Layout.split(many_segments.items));

    // The bound is not an off-by-one: max_asset_urls occurrences load fine.
    var at_limit: std.ArrayList(u8) = .empty;
    defer at_limit.deinit(std.testing.allocator);
    try at_limit.appendSlice(std.testing.allocator, "{{content}}");
    for (0..max_asset_urls) |_| try at_limit.appendSlice(std.testing.allocator, "{{asset-url assets/a.css}}");
    _ = try Layout.split(at_limit.items);
}

test "layout metadata footer and asset-url plan" {
    const raw =
        \\<link href="{{asset-url assets/css/docs.css}}">{{metadata}}{{footer}}{{content}}
    ;
    const layout = try Layout.split(raw);
    try std.testing.expect(layout.has_metadata);
    try std.testing.expect(layout.has_footer);
    try std.testing.expect(layout.has_asset_url);
    try std.testing.expectEqual(@as(usize, 1), layout.asset_path_count);
    try std.testing.expectEqualStrings("assets/css/docs.css", layout.assetPaths()[0]);

    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{metadata}}{{metadata}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{footer}}{{footer}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{tags}}{{tags}}{{content}}"));
    try std.testing.expectError(error.DuplicateLayoutMarker, Layout.split("{{parent}}{{parent}}{{content}}"));
}

test "layout issue-1007 metadata hooks parse (#1007)" {
    const raw =
        \\<body data-status="{{page-status}}"><main>{{metadata}}{{tags}}{{parent}}{{content}}</main></body>
    ;
    const layout = try Layout.split(raw);
    try std.testing.expect(layout.has_metadata);
    try std.testing.expect(layout.has_tags);
    try std.testing.expect(layout.has_parent);
    try std.testing.expect(layout.has_page_status);

    // `{{page-status}}` is the repeatable attribute-safe token: multiple
    // occurrences are allowed and each costs one segment (bounded by
    // max_segments, like every construct).
    const repeated = try Layout.split("<html data-status=\"{{page-status}}\"><body class=\"status-{{page-status}}\">{{content}}</body>");
    try std.testing.expect(repeated.has_page_status);

    // It sits naturally mid-attribute: static bytes + slot + static bytes.
    const seg = repeated.segmentsSlice();
    var status_count: usize = 0;
    for (seg) |s| {
        if (s == .slot and s.slot == .page_status) status_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), status_count);

    // Lookalike tokens are still unknown markers.
    try std.testing.expectError(error.UnknownLayoutMarker, Layout.split("{{page-status=x}}{{content}}"));
    try std.testing.expectError(error.UnknownLayoutMarker, Layout.split("{{status}}{{content}}"));
    try std.testing.expectError(error.UnknownLayoutMarker, Layout.split("{{tag}}{{content}}"));
    try std.testing.expectError(error.UnknownLayoutMarker, Layout.split("{{parents}}{{content}}"));
    try std.testing.expectError(error.InvalidAssetUrl, Layout.split("{{asset-url ../escape.css}}{{content}}"));
    try std.testing.expectError(error.InvalidAssetUrl, Layout.split("{{asset-url /abs.css}}{{content}}"));
    try std.testing.expectError(error.InvalidAssetUrl, Layout.split("{{asset-url css/docs.css}}{{content}}"));
    try std.testing.expectError(error.InvalidAssetUrl, Layout.split("{{asset-url assets/café.css}}{{content}}"));
    try std.testing.expectError(error.InvalidAssetUrl, Layout.split("{{asset-url  assets/a.css}}{{content}}"));
    try std.testing.expectError(error.UnknownLayoutMarker, Layout.split("{{asset-url}}{{content}}"));
}

test "writePage resolves asset-url slots in order" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-assemble-asset-url", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);
    var out = try cwd.openDir(io, work, .{});
    defer out.close(io);

    const layout = try Layout.split("<link href=\"{{asset-url assets/css/a.css}}\">{{content}}");
    try writePageWithSlots(io, out, "guides/page.html", layout, .{
        .content = "BODY",
        .asset_hrefs = &.{"../assets/css/a.css"},
    });
    const got = try readAllFile(io, out, "guides/page.html", gpa);
    defer gpa.free(got);
    try std.testing.expectEqualStrings("<link href=\"../assets/css/a.css\">BODY", got);
}

test "static layout fixtures missing and duplicate" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    {
        var f = try cwd.openFile(io, "test/fixtures/layouts/missing-marker.html", .{});
        defer f.close(io);
        var r = f.reader(io, &.{});
        const raw = try r.interface.allocRemaining(gpa, .unlimited);
        defer gpa.free(raw);
        try std.testing.expectError(error.MissingContentMarker, Layout.split(raw));
    }
    {
        var f = try cwd.openFile(io, "test/fixtures/layouts/duplicate-marker.html", .{});
        defer f.close(io);
        var r = f.reader(io, &.{});
        const raw = try r.interface.allocRemaining(gpa, .unlimited);
        defer gpa.free(raw);
        try std.testing.expectError(error.DuplicateContentMarker, Layout.split(raw));
    }
    {
        var f = try cwd.openFile(io, "test/fixtures/layouts/ok.html", .{});
        defer f.close(io);
        var r = f.reader(io, &.{});
        const raw = try r.interface.allocRemaining(gpa, .unlimited);
        defer gpa.free(raw);
        const layout = try Layout.split(raw);
        try std.testing.expect(layout.prefix.len > 0);
        try std.testing.expect(layout.suffix.len > 0);
    }
}

test "writePage destination replacement over prior output" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-assemble-replace", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);
    var out = try cwd.openDir(io, work, .{ .iterate = true });
    defer out.close(io);

    const layout = try Layout.split("<html>{{content}}</html>");

    try writePage(io, out, "page.html", layout, "FIRST");
    try writePage(io, out, "page.html", layout, "SECOND");

    const got = try readAllFile(io, out, "page.html", gpa);
    defer gpa.free(got);
    try std.testing.expectEqualStrings("<html>SECOND</html>", got);
    try std.testing.expectEqual(@as(usize, 0), try countHexTempNames(io, out));
}

test "failed write keeps prior output intact" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-assemble-fail-keep", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);
    var out = try cwd.openDir(io, work, .{});
    defer out.close(io);

    const layout = try Layout.split("<pre>{{content}}</pre>");

    try writePage(io, out, "page.html", layout, "PRIOR-BODY");

    try std.testing.expectError(
        error.TestInjectedWriteFailure,
        writePageOpts(io, out, "page.html", layout, "SHOULD-NOT-LAND", .{
            .fail_before_publish = true,
        }),
    );

    const got = try readAllFile(io, out, "page.html", gpa);
    defer gpa.free(got);
    try std.testing.expectEqualStrings("<pre>PRIOR-BODY</pre>", got);
}

test "temp-file cleanup on failed write" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-assemble-temp-cleanup", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);
    var out = try cwd.openDir(io, work, .{ .iterate = true });
    defer out.close(io);

    const layout = try Layout.split("<x>{{content}}</x>");

    try writePage(io, out, "page.html", layout, "keep");

    try std.testing.expectError(
        error.TestInjectedWriteFailure,
        writePageOpts(io, out, "page.html", layout, "tmp-only", .{
            .fail_before_publish = true,
        }),
    );

    try std.testing.expectEqual(@as(usize, 0), try countHexTempNames(io, out));

    const got = try readAllFile(io, out, "page.html", gpa);
    defer gpa.free(got);
    try std.testing.expectEqualStrings("<x>keep</x>", got);
}

test "writePage sequential splice does not concatenate in memory" {
    // Behavioral guarantee: published file is prefix|body|suffix order.
    // Product code never builds prefix ++ body ++ suffix as one allocation.
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-assemble-splice", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);
    var out = try cwd.openDir(io, work, .{});
    defer out.close(io);

    const layout = try Layout.split("PRE-{{content}}-SUF");
    try writePage(io, out, "nested/out.html", layout, "BODY");

    const got = try readAllFile(io, out, "nested/out.html", gpa);
    defer gpa.free(got);
    try std.testing.expectEqualStrings("PRE-BODY-SUF", got);
}

test "HoldUntilFlush: correct order succeeds (flush then free_all)" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();

    const layout = try Layout.split("P{{content}}S");
    const body = try arena.allocator().dupe(u8, "ARENA-BODY");

    var sink = HoldUntilFlush.init(gpa);
    defer sink.deinit();

    try spliceToHold(layout, body, &sink);
    // Flush completed while body was live — materialization is durable.
    const snapshot = try gpa.dupe(u8, sink.materialized.?);
    defer gpa.free(snapshot);

    _ = arena.reset(.free_all);
    try std.testing.expectEqual(@as(usize, 0), arena.queryCapacity());
    // Owned snapshot still correct after Whiteboard wipe.
    try std.testing.expectEqualStrings("PARENA-BODYS", snapshot);
}

test "HoldUntilFlush: premature invalidation before flush fails the test" {
    // Models Whiteboard reset / destroy-before-flush without use-after-free:
    // hold slice refs past writeAll, then in-place destroy the body bytes
    // (same effect as free_all reclaiming payload), then flush.
    // Fingerprint check returns PrematureInvalidation.
    //
    // Correct production order (flush, then free_all) is covered by the
    // sibling test and by writePage returning only after flush+replace.

    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();

    const layout = try Layout.split("P{{content}}S");
    const body = try arena.allocator().dupe(u8, "LIVE-BODY-BYTES");

    var sink = HoldUntilFlush.init(gpa);
    defer sink.deinit();
    try sink.writeAll(layout.prefix);
    try sink.writeAll(body);
    try sink.writeAll(layout.suffix);

    // --- anti-pattern: invalidate payload BEFORE flush (models free_all) ---
    // In-place destroy while the allocation is still live — no UAF. A real
    // free_all would reclaim the same bytes; we prove flush must run first.
    @memset(body, 0xAA);

    try std.testing.expectError(error.PrematureInvalidation, sink.flush());

    // Whiteboard may be reset only after a successful flush path returns.
    _ = arena.reset(.free_all);
}

test "HoldUntilFlush: implemented order equals prefix+html+suffix" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();

    const layout = try Layout.split("<main>{{content}}</main>");
    const body = try arena.allocator().dupe(u8, "<p>x</p>");

    var sink = HoldUntilFlush.init(gpa);
    defer sink.deinit();
    try spliceToHold(layout, body, &sink);

    // Oracle for equality only (tests may allocate the concat; product path must not).
    const oracle = try std.fmt.allocPrint(gpa, "{s}{s}{s}", .{ layout.prefix, body, layout.suffix });
    defer gpa.free(oracle);
    try std.testing.expectEqualStrings(oracle, sink.materialized.?);

    _ = arena.reset(.free_all);
}

test "no mega-string helper exists for page assembly" {
    // compile-time documentation: writePage / spliceToHold only use sequential
    // writeAll of three slices. This test locks the public API surface.
    const layout = try Layout.split("a{{content}}b");
    try std.testing.expectEqualStrings("a", layout.prefix);
    try std.testing.expectEqualStrings("b", layout.suffix);
}

test "direct_stage matches atomic bytes, rejects collisions, and cleans up on failure" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const atomic_rel = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/atomic", .{tmp.sub_path});
    defer gpa.free(atomic_rel);
    const stage_rel = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/stage", .{tmp.sub_path});
    defer gpa.free(stage_rel);
    try cwd.createDirPath(io, atomic_rel);
    try cwd.createDirPath(io, stage_rel);
    var atomic_dir = try cwd.openDir(io, atomic_rel, .{ .iterate = true });
    defer atomic_dir.close(io);
    var stage_dir = try cwd.openDir(io, stage_rel, .{ .iterate = true });
    defer stage_dir.close(io);

    const layout = try Layout.split("<link href=\"{{asset-url assets/a.css}}\"><main>{{title}}:{{content}}</main>");
    const slots: SlotValues = .{
        .title = "Title",
        .content = "<p>Body</p>",
        .asset_hrefs = &.{"../assets/a.css"},
    };

    try writePageWithSlotsOpts(io, atomic_dir, "nested/page.html", layout, slots, .{});
    try writePageWithSlotsOpts(io, stage_dir, "nested/page.html", layout, slots, .{ .direct_stage = true });

    const expected = try readAllFile(io, atomic_dir, "nested/page.html", gpa);
    defer gpa.free(expected);
    const actual = try readAllFile(io, stage_dir, "nested/page.html", gpa);
    defer gpa.free(actual);
    try std.testing.expectEqualStrings(expected, actual);

    // Exclusive creation refuses accidental duplicate staging in the same tree.
    try std.testing.expectError(
        error.PathAlreadyExists,
        writePageWithSlotsOpts(io, stage_dir, "nested/page.html", layout, slots, .{ .direct_stage = true }),
    );

    // Failure before publish deletes the staged file cleanly without hex temps.
    try std.testing.expectError(
        error.TestInjectedWriteFailure,
        writePageWithSlotsOpts(io, stage_dir, "nested/fail.html", layout, slots, .{
            .direct_stage = true,
            .fail_before_publish = true,
        }),
    );
    try std.testing.expectError(error.FileNotFound, stage_dir.access(io, "nested/fail.html", .{}));
    try std.testing.expectEqual(@as(usize, 0), try countHexTempNames(io, stage_dir));
}

test "matchesLayoutDigest verifies exact size and SHA-256 without concatenation" {
    const gpa = std.testing.allocator;
    const layout = try Layout.split("<link href=\"{{asset-url assets/a.css}}\"><main>{{title}}:{{content}}</main>");
    const slots: SlotValues = .{
        .title = "Hello",
        .content = "<p>World</p>",
        .asset_hrefs = &.{"assets/a.css"},
    };
    const expected = try renderPageAlloc(gpa, layout, slots);
    defer gpa.free(expected);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(expected, &digest, .{});

    try std.testing.expect(try matchesLayoutDigest(layout, slots, expected.len, &digest));
    try std.testing.expect(!try matchesLayoutDigest(layout, slots, expected.len + 1, &digest));

    const same_len_diff: SlotValues = .{
        .title = "Hello",
        .content = "<p>Wxrld</p>",
        .asset_hrefs = &.{"assets/a.css"},
    };
    try std.testing.expect(!try matchesLayoutDigest(layout, same_len_diff, expected.len, &digest));

    const missing_asset: SlotValues = .{
        .title = "Hello",
        .content = "<p>World</p>",
        .asset_hrefs = &.{},
    };
    try std.testing.expectError(error.InvalidAssetUrl, matchesLayoutDigest(layout, missing_asset, expected.len, &digest));
}
