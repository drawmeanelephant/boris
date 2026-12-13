//! Graph-backed Markdown documentation-link rewriting before rendering.
//!
//! This is intentionally a small Markdown boundary, not an HTML replacement
//! pass. It recognizes inline Markdown links outside fences, code spans, and
//! raw HTML, resolves an existing page source through the frozen graph, and
//! emits Boris's canonical relative HTML href.

const std = @import("std");
const graph_mod = @import("graph.zig");
const identity = @import("identity.zig");
const include_mod = @import("include.zig");
const render = @import("render.zig");
const aside = @import("aside.zig");

pub const Options = struct {
    nodes: []const graph_mod.Node,
    source_path: []const u8,
    output_path: []const u8,
    /// Optional cache-only collection of resolved page references. These are
    /// deliberately not emitted as graph/RAG semantic edges.
    reference_ids: ?*std.ArrayList([]const u8) = null,
    /// When non-null, destinations are rewritten as absolute canonical web
    /// URLs (`base_url ++ "/" ++ html_output_path`) instead of site-relative
    /// hrefs. Consumers that publish the Markdown *outside* the site — the
    /// Nostr NIP-23 projection — need links that resolve from anywhere, since
    /// a relative href has no meaning in a reader client. `null` keeps the
    /// site's relative hrefs byte-for-byte. `base_url` carries no trailing
    /// slash.
    base_url: ?[]const u8 = null,
};

const Destination = struct {
    start: usize,
    end: usize,
    link_end: usize,
    angle: bool,
};

fn isEscaped(body: []const u8, index: usize) bool {
    var slashes: usize = 0;
    var i = index;
    while (i > 0 and body[i - 1] == '\\') : (i -= 1) slashes += 1;
    return (slashes & 1) == 1;
}

fn lineEnd(body: []const u8, start: usize) usize {
    var i = start;
    while (i < body.len and body[i] != '\n') : (i += 1) {}
    return i;
}

fn atLineStart(body: []const u8, index: usize) bool {
    return index == 0 or body[index - 1] == '\n';
}

fn fenceAt(body: []const u8, index: usize) ?struct { ch: u8, run: usize } {
    if (!atLineStart(body, index)) return null;
    var i = index;
    var spaces: usize = 0;
    while (i < body.len and spaces < 4 and body[i] == ' ') : (i += 1) spaces += 1;
    if (i >= body.len or (body[i] != '`' and body[i] != '~')) return null;
    const ch = body[i];
    const start = i;
    while (i < body.len and body[i] == ch) : (i += 1) {}
    const run = i - start;
    if (run < 3) return null;
    return .{ .ch = ch, .run = run };
}

fn isBlockHtmlTag(name: []const u8) bool {
    const tags = [_][]const u8{
        "address", "article",  "aside",      "base",    "blockquote", "body",   "caption", "center",
        "col",     "colgroup", "dd",         "details", "dialog",     "dir",    "div",     "dl",
        "dt",      "fieldset", "figcaption", "figure",  "footer",     "form",   "h1",      "h2",
        "h3",      "h4",       "h5",         "h6",      "head",       "header", "hr",      "html",
        "iframe",  "legend",   "li",         "link",    "main",       "menu",   "nav",     "ol",
        "p",       "pre",      "script",     "section", "summary",    "table",  "tbody",   "td",
        "tfoot",   "th",       "thead",      "title",   "tr",         "track",  "ul",
    };
    for (tags) |tag| if (std.ascii.eqlIgnoreCase(tag, name)) return true;
    return false;
}

/// True when a line-start `<` opens a registered Boris component tag
/// (`<Aside …>`, `</Aside>`, `<Details …>`, `</Details>`, exact case). Those
/// are component syntax, not raw HTML, so they must not open the
/// CommonMark HTML-block skip that would hide documentation links inside
/// compact (blank-line-free) components (#861).
fn componentTagAt(body: []const u8, index: usize) bool {
    if (!atLineStart(body, index)) return false;
    var i = index;
    var spaces: usize = 0;
    while (i < body.len and spaces < 4 and body[i] == ' ') : (i += 1) spaces += 1;
    if (i >= body.len or body[i] != '<') return false;
    i += 1;
    if (i < body.len and body[i] == '/') i += 1;
    var name: []const u8 = "";
    if (std.mem.startsWith(u8, body[i..], "Aside")) {
        name = "Aside";
    } else if (std.mem.startsWith(u8, body[i..], "Details")) {
        name = "Details";
    } else {
        return false;
    }
    const after = i + name.len;
    if (after >= body.len) return true;
    const c = body[after];
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == '/' or c == '>';
}

fn blockHtmlAt(body: []const u8, index: usize) bool {
    if (!atLineStart(body, index)) return false;
    var i = index;
    var spaces: usize = 0;
    while (i < body.len and spaces < 4 and body[i] == ' ') : (i += 1) spaces += 1;
    if (i >= body.len or body[i] != '<') return false;
    if (std.mem.startsWith(u8, body[i..], "<!--") or
        std.mem.startsWith(u8, body[i..], "<?") or
        std.mem.startsWith(u8, body[i..], "<![CDATA[")) return true;
    i += 1;
    if (i < body.len and body[i] == '/') i += 1;
    const start = i;
    while (i < body.len and std.ascii.isAlphabetic(body[i])) : (i += 1) {}
    return i > start and isBlockHtmlTag(body[start..i]);
}

const max_bracket_depth: usize = 1024;

const BracketOpener = struct {
    position: usize,
    image: bool,
};

fn pushBracketOpener(
    openers: *[max_bracket_depth]BracketOpener,
    start: *usize,
    count: *usize,
    opener: BracketOpener,
) void {
    if (count.* < max_bracket_depth) {
        openers[(start.* + count.*) % max_bracket_depth] = opener;
        count.* += 1;
    } else {
        openers[start.*] = opener;
        start.* = (start.* + 1) % max_bracket_depth;
    }
}

fn popBracketOpener(
    openers: *const [max_bracket_depth]BracketOpener,
    start: usize,
    count: *usize,
) BracketOpener {
    count.* -= 1;
    return openers[(start + count.*) % max_bracket_depth];
}

fn blankLineAt(body: []const u8, index: usize) bool {
    if (!atLineStart(body, index)) return false;
    var i = index;
    while (i < body.len and (body[i] == ' ' or body[i] == '\t')) : (i += 1) {}
    return i >= body.len or body[i] == '\n' or body[i] == '\r';
}

/// Inline-link recognition is used for activation even when Boris declines
/// the rewrite. Rewriting itself remains conservative for multiline labels
/// and labels containing Boris wiki-link tokens (which become links before
/// Oliver runs). Oliver confirms reference-form activation separately.
fn labelContainsWikiTokenOutsideInlineCode(label: []const u8) bool {
    var i: usize = 0;
    while (i < label.len) {
        if (label[i] == '`') {
            if (include_mod.inlineCodeSpanEnd(label, i)) |end| {
                i = end;
            } else {
                i += include_mod.backtickRunLength(label, i);
            }
            continue;
        }
        if (i + 1 < label.len and label[i] == '[' and label[i + 1] == '[') return true;
        i += 1;
    }
    return false;
}

fn rewriteCandidateEligible(body: []const u8, opener: usize, closer: usize) bool {
    const label_span = body[opener..closer];
    if (std.mem.indexOfAny(u8, label_span, "\r\n") != null) return false;
    const label = body[opener + 1 .. closer];
    if (labelContainsWikiTokenOutsideInlineCode(label)) return false;
    return true;
}

const max_destination_depth: usize = 32;
const max_link_scan_bytes: usize = 2048;

/// Oliver/CommonMark inline-link component separator: spaces and tabs plus at
/// most one physical line ending (`\r\n` counts as one).
fn skipLinkSeparator(body: []const u8, index: usize) ?usize {
    var i = index;
    var seen_eol = false;
    while (i < body.len) : (i += 1) {
        const b = body[i];
        if (b == ' ' or b == '\t') continue;
        if (b == '\n' or b == '\r') {
            if (seen_eol) return null;
            seen_eol = true;
            if (b == '\r' and i + 1 < body.len and body[i + 1] == '\n') i += 1;
            continue;
        }
        break;
    }
    return i;
}

fn findTitleEnd(body: []const u8, start: usize, closing: u8) ?usize {
    var i = start + 1;
    while (i < body.len) : (i += 1) {
        if (i - start > max_link_scan_bytes) return null;
        if (body[i] == closing and !isEscaped(body, i)) return i + 1;
    }
    return null;
}

fn parseDestination(body: []const u8, open_paren: usize) ?Destination {
    var i = skipLinkSeparator(body, open_paren + 1) orelse return null;
    if (i >= body.len) return null;

    const angle = body[i] == '<';
    const dest_start: usize = if (angle) i + 1 else i;
    if (angle) {
        i += 1;
        while (i < body.len) : (i += 1) {
            if (i - dest_start > max_link_scan_bytes) return null;
            if (body[i] == '\n' or body[i] == '\r') return null;
            if (body[i] == '<' and !isEscaped(body, i)) return null;
            if (body[i] == '>' and !isEscaped(body, i)) break;
        }
        if (i >= body.len or body[i] != '>') return null;
    } else {
        var parens: usize = 0;
        while (i < body.len) : (i += 1) {
            if (i - dest_start > max_link_scan_bytes) return null;
            const b = body[i];
            if (b == ' ' or b < 0x20 or b == 0x7f) break;
            if (b == '\\' and i + 1 < body.len and std.ascii.isPunctuation(body[i + 1])) {
                i += 1;
                continue;
            }
            switch (b) {
                '(' => {
                    parens += 1;
                    if (parens > max_destination_depth) return null;
                },
                ')' => {
                    if (parens == 0) break;
                    parens -= 1;
                },
                else => {},
            }
        }
        if (parens != 0) return null;
    }
    const dest_end = i;

    i = skipLinkSeparator(body, if (angle) i + 1 else i) orelse return null;
    if (i >= body.len) return null;
    if (body[i] == ')') return .{ .start = dest_start, .end = dest_end, .link_end = i + 1, .angle = angle };

    if (body[i] == '"' or body[i] == '\'' or body[i] == '(') {
        const closing = if (body[i] == '(') ')' else body[i];
        const title_end = findTitleEnd(body, i, closing) orelse return null;
        i = skipLinkSeparator(body, title_end) orelse return null;
        if (i < body.len and body[i] == ')') {
            return .{ .start = dest_start, .end = dest_end, .link_end = i + 1, .angle = angle };
        }
    }
    return null;
}

fn schemePrefix(path: []const u8) bool {
    if (path.len == 0 or !std.ascii.isAlphabetic(path[0])) return false;
    var i: usize = 1;
    while (i < path.len and (std.ascii.isAlphanumeric(path[i]) or path[i] == '+' or path[i] == '-' or path[i] == '.')) : (i += 1) {}
    return i < path.len and path[i] == ':';
}

fn hex(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

/// Fail closed on encoded dot/slash traversal instead of trying to interpret
/// URL escapes as filesystem names.
fn encodedTraversal(segment: []const u8) bool {
    if (std.mem.indexOfScalar(u8, segment, '%') == null) return false;
    var decoded: [256]u8 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < segment.len) : (i += 1) {
        var c = segment[i];
        if (c == '%') {
            if (i + 2 >= segment.len) return true;
            const hi = hex(segment[i + 1]) orelse return true;
            const lo = hex(segment[i + 2]) orelse return true;
            c = (hi << 4) | lo;
            i += 2;
        }
        if (n >= decoded.len) return true;
        decoded[n] = c;
        n += 1;
    }
    if (std.mem.indexOfScalar(u8, decoded[0..n], '/') != null or
        std.mem.indexOfScalar(u8, decoded[0..n], '\\') != null) return true;
    return std.mem.eql(u8, decoded[0..n], ".") or std.mem.eql(u8, decoded[0..n], "..");
}

fn splitPath(path: []const u8, out: *[128][]const u8) ?usize {
    if (path.len == 0) return 0;
    var n: usize = 0;
    var start: usize = 0;
    var i: usize = 0;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or path[i] == '/') {
            if (i == start) return null;
            if (n == out.len) return null;
            out[n] = path[start..i];
            n += 1;
            start = i + 1;
        }
    }
    return n;
}

/// Resolve an author-facing Markdown path against the content-root source
/// namespace into canonical segment views. This is source lookup, not public
/// URL construction.
fn resolveSourcePathParts(source_path: []const u8, raw_path: []const u8, parts: *[128][]const u8) ?usize {
    if (raw_path.len == 0 or std.mem.indexOfAny(u8, raw_path, "\\\t\r\n ") != null) return null;
    if (std.mem.startsWith(u8, raw_path, "//") or schemePrefix(raw_path)) return null;

    var count: usize = 0;
    const root_relative = raw_path[0] == '/';
    if (!root_relative) {
        const slash = std.mem.lastIndexOfScalar(u8, source_path, '/') orelse 0;
        const dir = source_path[0..slash];
        const dir_count = splitPath(dir, parts) orelse return null;
        count = dir_count;
    }

    const path = if (root_relative) raw_path[1..] else raw_path;
    var incoming: [128][]const u8 = undefined;
    const incoming_count = splitPath(path, &incoming) orelse return null;
    for (incoming[0..incoming_count]) |segment| {
        if (encodedTraversal(segment)) return null;
        if (std.mem.eql(u8, segment, ".")) continue;
        if (std.mem.eql(u8, segment, "..")) {
            if (count == 0) return null;
            count -= 1;
        } else {
            if (count == parts.len) return null;
            parts[count] = segment;
            count += 1;
        }
    }
    if (count == 0) return null;
    return count;
}

fn findNodeBySource(map: *const std.StringHashMapUnmanaged(graph_mod.Node), path: []const u8) ?graph_mod.Node {
    return map.get(path);
}

fn splitSuffix(destination: []const u8) struct { path: []const u8, suffix: []const u8 } {
    var i: usize = 0;
    while (i < destination.len and destination[i] != '?' and destination[i] != '#') : (i += 1) {}
    return .{ .path = destination[0..i], .suffix = destination[i..] };
}

const ResolvedSourcePath = struct {
    stack: [1024]u8 = undefined,
    heap: ?[]u8 = null,
    len: usize = 0,

    fn deinit(self: *ResolvedSourcePath, allocator: std.mem.Allocator) void {
        if (self.heap) |buf| allocator.free(buf);
        self.* = undefined;
    }

    fn bytes(self: *const ResolvedSourcePath) []const u8 {
        if (self.heap) |buf| return buf;
        return self.stack[0..self.len];
    }
};

fn writeCanonicalParts(parts: []const []const u8, out: []u8) void {
    var pos: usize = 0;
    for (parts, 0..) |segment, index| {
        if (index > 0) {
            out[pos] = '/';
            pos += 1;
        }
        @memcpy(out[pos .. pos + segment.len], segment);
        pos += segment.len;
    }
}

/// Resolve a candidate Markdown destination to its canonical content-root
/// source path, independent of whether that path names a discovered page.
/// False means the destination is outside the rewrite grammar and therefore
/// has no graph-dependent resolution state.
fn resolveDestinationSourcePath(
    allocator: std.mem.Allocator,
    destination: []const u8,
    source_path: []const u8,
    out: *ResolvedSourcePath,
) !bool {
    const split = splitSuffix(destination);
    if (!(std.mem.endsWith(u8, split.path, ".md") or std.mem.endsWith(u8, split.path, ".mdx"))) return false;
    var parts: [128][]const u8 = undefined;
    const count = resolveSourcePathParts(source_path, split.path, &parts) orelse return false;
    var total_len: usize = count - 1;
    for (parts[0..count]) |segment| total_len += segment.len;

    out.len = total_len;
    if (total_len <= out.stack.len) {
        writeCanonicalParts(parts[0..count], out.stack[0..total_len]);
    } else {
        out.heap = try allocator.alloc(u8, total_len);
        writeCanonicalParts(parts[0..count], out.heap.?);
    }
    return true;
}

fn destinationNode(
    allocator: std.mem.Allocator,
    destination: []const u8,
    source_path: []const u8,
    nodes: *const std.StringHashMapUnmanaged(graph_mod.Node),
) !?graph_mod.Node {
    var resolved: ResolvedSourcePath = .{};
    defer resolved.deinit(allocator);
    if (!try resolveDestinationSourcePath(allocator, destination, source_path, &resolved)) return null;
    return findNodeBySource(nodes, resolved.bytes());
}

fn formatNodeHref(
    allocator: std.mem.Allocator,
    destination: []const u8,
    node: graph_mod.Node,
    options: Options,
) !?[]u8 {
    const split = splitSuffix(destination);
    const target_output = identity.htmlOutputPath(allocator, node.id) catch return null;
    defer allocator.free(target_output);
    if (options.base_url) |base| {
        return try std.fmt.allocPrint(allocator, "{s}/{s}{s}", .{ base, target_output, split.suffix });
    }
    const href = identity.relativeHref(allocator, options.output_path, target_output) catch return null;
    defer allocator.free(href);
    return try std.fmt.allocPrint(allocator, "{s}{s}", .{ href, split.suffix });
}

/// True when inserting `bytes` before a bare inline link's closing `)` leaves
/// a valid bare Markdown destination. Mirrors the structural part of Oliver's
/// bare-destination scan: no ASCII whitespace/control bytes, no initial `<`,
/// and no unbalanced or zero-depth parentheses. Escaped ASCII punctuation is
/// not structural.
fn bareDestinationSafe(bytes: []const u8) bool {
    if (bytes.len == 0 or bytes.len > max_link_scan_bytes or bytes[0] == '<') return false;
    var depth: usize = 0;
    var i: usize = 0;
    while (i < bytes.len) {
        const b = bytes[i];
        if (b == ' ' or b < 0x20 or b == 0x7f) return false;
        if (b == '\\' and i + 1 < bytes.len and std.ascii.isPunctuation(bytes[i + 1])) {
            i += 2;
            continue;
        }
        if (b == '(') {
            depth += 1;
            if (depth > max_destination_depth) return false;
        } else if (b == ')') {
            if (depth == 0) return false;
            depth -= 1;
        }
        i += 1;
    }
    return depth == 0;
}

fn appendAngleDestinationEscaped(out: *std.ArrayList(u8), allocator: std.mem.Allocator, bytes: []const u8) !void {
    for (bytes, 0..) |b, i| {
        if ((b == '<' or b == '>') and !isEscaped(bytes, i)) try out.append(allocator, '\\');
        try out.append(allocator, b);
    }
}

/// Serialize a resolved href back into the same inline-link destination form
/// without letting generated path bytes become Markdown structure. Ordinary
/// bare destinations stay byte-for-byte bare; structurally unsafe replacements
/// use the angle form. Angle destinations already have their delimiters in the
/// authored source, so only their content is escaped here. When even the
/// angle content exceeds Oliver's scan bound, null leaves the authored link
/// unchanged rather than replacing one Markdown structure with literal text.
fn formatMarkdownDestination(allocator: std.mem.Allocator, href: []const u8, angle: bool) !?[]u8 {
    if (!angle and bareDestinationSafe(href)) return try allocator.dupe(u8, href);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    if (!angle) try out.append(allocator, '<');
    try appendAngleDestinationEscaped(&out, allocator, href);
    if (!angle) try out.append(allocator, '>');
    const content_len = if (angle) out.items.len else out.items.len - 2;
    if (content_len > max_link_scan_bytes) {
        out.deinit(allocator);
        return null;
    }
    return try out.toOwnedSlice(allocator);
}

/// source_path → node lookup over the frozen graph, reusable across pages of
/// one build (#726). Build once with `buildSourceNodeMap` and pass to
/// `rewriteWithSourceMap` or `collectReferencesWithSourceMap`; contents must
/// cover the same node list every rendered page would otherwise receive.
pub const SourceNodeMap = std.StringHashMapUnmanaged(graph_mod.Node);

pub fn buildSourceNodeMap(allocator: std.mem.Allocator, nodes: []const graph_mod.Node) !SourceNodeMap {
    var map: SourceNodeMap = .{};
    errdefer map.deinit(allocator);
    try map.ensureTotalCapacity(allocator, @intCast(nodes.len));
    for (nodes) |node| {
        const gop = try map.getOrPut(allocator, node.source_path);
        if (!gop.found_existing) gop.value_ptr.* = node;
    }
    return map;
}

fn appendLenPrefixed(out: *std.ArrayList(u8), allocator: std.mem.Allocator, bytes: []const u8) !void {
    var len_buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &len_buf, bytes.len, .little);
    try out.appendSlice(allocator, &len_buf);
    try out.appendSlice(allocator, bytes);
}

/// Reference definitions are local to an Oliver parse. A compact component
/// would look like raw HTML to a whole-body parse and could also let a
/// definition affect a link in a different segment.
fn linkSpans(allocator: std.mem.Allocator, body: []const u8) !render.LinkSpans {
    var spans: render.LinkSpans = .{};
    errdefer spans.deinit(allocator);
    if (std.mem.indexOf(u8, body, "<Aside") == null and std.mem.indexOf(u8, body, "<Details") == null) {
        try render.appendMarkdownLinkSpans(allocator, body, body, &.{}, &spans);
        return spans;
    }
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const tokens = try aside.tokenizeBody(body, arena.allocator());
    const reconciled = try aside.reconcileFootnotes(arena.allocator(), tokens.segments);
    for (reconciled.segments, 0..) |segment, i| {
        const md = switch (segment) {
            .markdown => |md| md,
            .aside => |component| component.body,
            .details => |component| component.body,
        };
        if (md.len == 0) continue;
        const origins = if (reconciled.origins.len == 0) &.{} else reconciled.origins[i];
        try render.appendMarkdownLinkSpans(allocator, md, body, origins, &spans);
    }
    return spans;
}

fn scanDestinations(expanded: include_mod.ExpandedBody, visitor: anytype) !void {
    const body = expanded.bytes;
    if (std.mem.indexOf(u8, body, "](") == null) return;
    var spans: ?render.LinkSpans = null;
    defer if (spans) |*index| index.deinit(visitor.allocator);
    // An include can complete a delimiter even inside a list or quote.
    // Use Oliver's code extents rather than parsing container prefixes here.
    const check_code = expanded.insertions.len != 0 and
        (std.mem.indexOfScalar(u8, body, '`') != null or std.mem.indexOf(u8, body, "~~~") != null);
    if (check_code) spans = try linkSpans(visitor.allocator, body);
    var i: usize = 0;
    var fence_ch: u8 = 0;
    var fence_run: usize = 0;
    var code_run: usize = 0;
    var html_block = false;
    var openers: [max_bracket_depth]BracketOpener = undefined;
    var opener_start: usize = 0;
    var opener_count: usize = 0;
    var newest_link_opener: ?usize = null;

    while (i < body.len) {
        if (check_code) {
            if (spans.?.code.get(i)) |end| {
                i = end;
                continue;
            }
        }
        if (atLineStart(body, i)) {
            if (blankLineAt(body, i)) opener_count = 0;
            if (html_block) {
                if (lineEnd(body, i) == i) {
                    html_block = false;
                } else {
                    i = lineEnd(body, i);
                    if (i < body.len) i += 1;
                    continue;
                }
            }
            if (fenceAt(body, i)) |f| {
                opener_count = 0;
                if (fence_ch == 0) {
                    fence_ch = f.ch;
                    fence_run = f.run;
                } else if (f.ch == fence_ch and f.run >= fence_run) {
                    fence_ch = 0;
                    fence_run = 0;
                }
                i = lineEnd(body, i);
                if (i < body.len) i += 1;
                continue;
            }
            if (fence_ch == 0 and blockHtmlAt(body, i) and !componentTagAt(body, i)) {
                opener_count = 0;
                html_block = true;
                i = lineEnd(body, i);
                if (i < body.len) i += 1;
                continue;
            }
        }
        if (fence_ch != 0) {
            i += 1;
            continue;
        }
        if (html_block) {
            i += 1;
            continue;
        }
        if (body[i] == '<') {
            if (std.mem.startsWith(u8, body[i..], "<!--")) {
                const end = std.mem.indexOf(u8, body[i + 4 ..], "-->");
                if (end != null) {
                    i = i + 4 + end.? + 3;
                } else {
                    i = body.len;
                }
            } else {
                while (i < body.len and body[i] != '>') : (i += 1) {}
                if (i < body.len) i += 1;
            }
            continue;
        }
        // With expanded code ranges, an unmatched tick is literal. Looking
        // ahead for another run could pair it across a paragraph boundary.
        if (!check_code and body[i] == '`') {
            var run: usize = 0;
            while (i + run < body.len and body[i + run] == '`') : (run += 1) {}
            if (code_run == 0) {
                // Only enter code when a matching closer exists ahead; an
                // unmatched run is literal text and must not suppress link
                // rewriting for the rest of the page (#862, mirrors the
                // include/aside scanners).
                if (include_mod.inlineCodeSpanEnd(body, i) != null) code_run = run;
            } else if (code_run == run) {
                code_run = 0;
            }
            i += run;
            continue;
        }
        if (code_run != 0) {
            i += 1;
            continue;
        }
        if (body[i] == '!' and !isEscaped(body, i) and
            i + 1 < body.len and body[i + 1] == '[' and !isEscaped(body, i + 1))
        {
            pushBracketOpener(&openers, &opener_start, &opener_count, .{ .position = i, .image = true });
            i += 2;
            continue;
        }
        if (body[i] == '[' and !isEscaped(body, i)) {
            pushBracketOpener(&openers, &opener_start, &opener_count, .{ .position = i, .image = false });
            i += 1;
            continue;
        }
        if (body[i] == ']' and !isEscaped(body, i) and opener_count > 0) {
            const opener = popBracketOpener(&openers, opener_start, &opener_count);

            // Oliver/CommonMark activation: once an inner link forms, every
            // earlier non-image `[` opener is inactive. An inactive opener's
            // closer is literal, so the outer shape can never be rewritten as
            // though it were the active link.
            if (!opener.image and newest_link_opener != null and newest_link_opener.? > opener.position) {
                i += 1;
                continue;
            }

            if (i + 1 < body.len and body[i + 1] == '(') {
                if (parseDestination(body, i + 1)) |dest| {
                    // A nested reference can deactivate this opener, or a
                    // preceding label can consume it as part of a reference.
                    // Check the outer span even when image alt text hides
                    // the inner link. A rejected suffix can contain real links.
                    const ambiguous_label = !opener.image and
                        ((opener.position > 0 and body[opener.position - 1] == ']') or
                            std.mem.indexOfScalar(u8, body[opener.position + 1 .. i], '[') != null);
                    if (ambiguous_label or std.mem.indexOfAny(u8, body[i..dest.link_end], "\r\n") != null) {
                        if (spans == null) spans = try linkSpans(visitor.allocator, body);
                        if (!spans.?.links.contains(.{ .start = opener.position, .end = dest.link_end })) {
                            i += 1;
                            continue;
                        }
                    }
                    if (!opener.image) {
                        newest_link_opener = if (newest_link_opener) |prior| @max(prior, opener.position) else opener.position;
                        // Labels and titles may contain includes, but a fragment
                        // cannot supply the link syntax or any destination bytes.
                        const dest_end = if (dest.angle) dest.end + 1 else dest.end;
                        if (expanded.fromRoot(opener.position, opener.position + 1) and
                            expanded.fromRoot(i, dest_end) and
                            expanded.fromRoot(dest.link_end - 1, dest.link_end) and
                            rewriteCandidateEligible(body, opener.position, i))
                        {
                            try visitor.onDestination(dest);
                        }
                    }
                    i = dest.link_end;
                    continue;
                }
            }
            i += 1;
            continue;
        }
        i += 1;
    }
}

pub fn collectReferences(
    allocator: std.mem.Allocator,
    body: []const u8,
    nodes: []const graph_mod.Node,
    source_path: []const u8,
    references: *std.ArrayList([]const u8),
) !void {
    if (nodes.len == 0) return;
    var map = try buildSourceNodeMap(allocator, nodes);
    defer map.deinit(allocator);
    try collectReferencesWithSourceMap(allocator, body, source_path, &map, references);
}

/// Collect resolved documentation-link target entity IDs using a caller-shared
/// map without allocating a rewritten body. Shares the exact scanner and
/// destination resolution logic with `rewriteWithSourceMap`.
pub fn collectReferencesWithSourceMap(
    allocator: std.mem.Allocator,
    body: []const u8,
    source_path: []const u8,
    source_map: *const SourceNodeMap,
    references: *std.ArrayList([]const u8),
) !void {
    return collectReferencesAndMaterialWithSourceMap(allocator, body, source_path, source_map, references, null);
}

/// `collectReferencesWithSourceMap`, plus optional deterministic resolution
/// material for the incremental HTML fingerprint. Material entries follow
/// scanner order (already fixed by the source bytes) and are keyed by the
/// canonical source path so a path/entity swap or a resolved path becoming
/// missing changes the hash input even when no reverse edge survives.
pub fn collectReferencesAndMaterialWithSourceMap(
    allocator: std.mem.Allocator,
    body: []const u8,
    source_path: []const u8,
    source_map: *const SourceNodeMap,
    references: *std.ArrayList([]const u8),
    material_out: ?*std.ArrayList(u8),
) !void {
    return collectExpandedReferences(allocator, .{ .bytes = body }, source_path, source_map, references, material_out);
}

pub fn collectExpandedReferences(
    allocator: std.mem.Allocator,
    expanded: include_mod.ExpandedBody,
    source_path: []const u8,
    source_map: *const SourceNodeMap,
    references: *std.ArrayList([]const u8),
    material_out: ?*std.ArrayList(u8),
) !void {
    if (source_map.count() == 0 and material_out == null) return;

    const Visitor = struct {
        allocator: std.mem.Allocator,
        body: []const u8,
        source_path: []const u8,
        source_map: *const SourceNodeMap,
        references: *std.ArrayList([]const u8),
        material_out: ?*std.ArrayList(u8),

        fn onDestination(self: *@This(), dest: Destination) !void {
            var resolved: ResolvedSourcePath = .{};
            defer resolved.deinit(self.allocator);
            if (!try resolveDestinationSourcePath(self.allocator, self.body[dest.start..dest.end], self.source_path, &resolved)) return;
            const node = self.source_map.get(resolved.bytes());
            if (self.material_out) |material| {
                if (material.items.len == 0) try material.appendSlice(self.allocator, "boris-doclink-resolution-v1");
                try appendLenPrefixed(material, self.allocator, resolved.bytes());
                if (node) |n| {
                    try material.append(self.allocator, 1);
                    var len_buf: [8]u8 = undefined;
                    std.mem.writeInt(u64, &len_buf, n.id.len + ".html".len, .little);
                    try material.appendSlice(self.allocator, &len_buf);
                    try identity.appendHtmlOutputPath(material, self.allocator, n.id);
                } else {
                    try material.append(self.allocator, 0);
                }
            }
            if (node) |n| try self.references.append(self.allocator, n.id);
        }
    };
    var visitor: Visitor = .{
        .allocator = allocator,
        .body = expanded.bytes,
        .source_path = source_path,
        .source_map = source_map,
        .references = references,
        .material_out = material_out,
    };
    try scanDestinations(expanded, &visitor);
}

pub fn rewrite(allocator: std.mem.Allocator, body: []const u8, options: Options) ![]u8 {
    return rewriteExpanded(allocator, .{ .bytes = body }, options, null);
}

/// Rewrite documentation links using a caller-shared map instead of rebuilding
/// one per page. Behaviorally identical to `rewrite` over the same nodes.
pub fn rewriteWithSourceMap(
    allocator: std.mem.Allocator,
    body: []const u8,
    options: Options,
    source_map: *const SourceNodeMap,
) ![]u8 {
    return rewriteExpanded(allocator, .{ .bytes = body }, options, source_map);
}

pub fn rewriteExpanded(
    allocator: std.mem.Allocator,
    expanded: include_mod.ExpandedBody,
    options: Options,
    shared_map: ?*const SourceNodeMap,
) ![]u8 {
    const body = expanded.bytes;
    if (options.nodes.len == 0) return try allocator.dupe(u8, body);
    var nodes = if (shared_map == null) try buildSourceNodeMap(allocator, options.nodes) else SourceNodeMap.empty;
    defer nodes.deinit(allocator);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    const Visitor = struct {
        allocator: std.mem.Allocator,
        body: []const u8,
        options: Options,
        source_map: *const SourceNodeMap,
        out: *std.ArrayList(u8),
        copy_from: usize = 0,

        fn onDestination(self: *@This(), dest: Destination) !void {
            const raw_dest = self.body[dest.start..dest.end];
            const node = try destinationNode(self.allocator, raw_dest, self.options.source_path, self.source_map) orelse return;
            if (self.options.reference_ids) |references| {
                try references.append(self.allocator, node.id);
            }
            const maybe = try formatNodeHref(self.allocator, raw_dest, node, self.options);
            if (maybe) |href| {
                defer self.allocator.free(href);
                const maybe_markdown_href = try formatMarkdownDestination(self.allocator, href, dest.angle);
                if (maybe_markdown_href) |markdown_href| {
                    defer self.allocator.free(markdown_href);
                    try self.out.appendSlice(self.allocator, self.body[self.copy_from..dest.start]);
                    try self.out.appendSlice(self.allocator, markdown_href);
                    self.copy_from = dest.end;
                }
            }
        }
    };
    var visitor: Visitor = .{
        .allocator = allocator,
        .body = body,
        .options = options,
        .source_map = shared_map orelse &nodes,
        .out = &out,
    };
    try scanDestinations(expanded, &visitor);
    try out.appendSlice(allocator, body[visitor.copy_from..]);
    return try out.toOwnedSlice(allocator);
}

fn testNodes() [4]graph_mod.Node {
    return .{
        .{ .id = "guide", .source_path = "guide.md" },
        .{ .id = "nested/install", .source_path = "nested/install.md" },
        .{ .id = "nested/index", .source_path = "nested/index.md" },
        .{ .id = "guide.mdx", .source_path = "guide.mdx" },
    };
}

test "documentation links rewrite inside compact asides (#861)" {
    const gpa = std.testing.allocator;
    const nodes = testNodes();
    // No blank line after the open tag and none before the close tag: the
    // component tags must not open the raw-HTML-block skip.
    const result = try rewrite(gpa, "<Aside kind=\"tip\">\nSee the [guide](../guide.md) for details.\n</Aside>\nNext: [nested](../nested/index.md).\n", .{ .nodes = &nodes, .source_path = "docs/page.md", .output_path = "docs/page.html" });
    defer gpa.free(result);
    try std.testing.expectEqualStrings(
        "<Aside kind=\"tip\">\nSee the [guide](../guide.html) for details.\n</Aside>\nNext: [nested](../nested/index.html).\n",
        result,
    );
}

test "documentation links rewrite after a stray backtick (#862)" {
    const gpa = std.testing.allocator;
    const nodes = testNodes();
    // The unmatched run is literal text and must not suppress rewriting
    // for the rest of the page.
    const result = try rewrite(gpa, "Stray ` tick here with no closer\n\nLater paragraph: [guide](../guide.md).\n", .{ .nodes = &nodes, .source_path = "docs/page.md", .output_path = "docs/page.html" });
    defer gpa.free(result);
    try std.testing.expectEqualStrings(
        "Stray ` tick here with no closer\n\nLater paragraph: [guide](../guide.html).\n",
        result,
    );
}

test "documentation links resolve relative and root paths with suffixes" {
    const gpa = std.testing.allocator;
    const nodes = testNodes();
    const result = try rewrite(gpa, "[relative](../guide.md) [root](/guide.md?view=all#setup) [nested](../nested/index.md)", .{ .nodes = &nodes, .source_path = "docs/page.md", .output_path = "docs/page.html" });
    defer gpa.free(result);
    try std.testing.expectEqualStrings(
        "[relative](../guide.html) [root](../guide.html?view=all#setup) [nested](../nested/index.html)",
        result,
    );
}

test "documentation links can be collected for incremental invalidation" {
    const gpa = std.testing.allocator;
    const nodes = testNodes();
    var references: std.ArrayList([]const u8) = .empty;
    defer references.deinit(gpa);
    const result = try rewrite(gpa, "[guide](../guide.md) [external](https://example.test/guide.md)", .{
        .nodes = &nodes,
        .source_path = "docs/page.md",
        .output_path = "docs/page.html",
        .reference_ids = &references,
    });
    defer gpa.free(result);
    try std.testing.expectEqual(@as(usize, 1), references.items.len);
    try std.testing.expectEqualStrings("guide", references.items[0]);
}

test "documentation links preserve titles, angle destinations, separators, and escaping" {
    const gpa = std.testing.allocator;
    const nodes = testNodes();
    const result = try rewrite(gpa, "[Guide](<../guide.md?x=1&y=2#part> \"Read it\")", .{ .nodes = &nodes, .source_path = "docs/page.md", .output_path = "docs/page.html" });
    defer gpa.free(result);
    try std.testing.expectEqualStrings(
        "[Guide](<../guide.html?x=1&y=2#part> \"Read it\")",
        result,
    );

    const separated = try rewrite(gpa, "[Guide]( ../guide.md \n\"Read it\" )", .{ .nodes = &nodes, .source_path = "docs/page.md", .output_path = "docs/page.html" });
    defer gpa.free(separated);
    try std.testing.expectEqualStrings(
        "[Guide]( ../guide.html \n\"Read it\" )",
        separated,
    );
}

test "documentation links wrap structurally unsafe generated destinations" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "foo(", .source_path = "target.md" }};

    const bare = try rewrite(gpa, "[l](target.md)", .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(bare);
    try std.testing.expectEqualStrings("[l](<foo(.html>)", bare);

    const titled = try rewrite(gpa, "[l](target.md \"title\")", .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(titled);
    try std.testing.expectEqualStrings("[l](<foo(.html> \"title\")", titled);

    const angled = try rewrite(gpa, "[l](<target.md> \"title\")", .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(angled);
    try std.testing.expectEqualStrings("[l](<foo(.html> \"title\")", angled);
}

test "documentation links escape generated angle brackets without changing safe forms" {
    const gpa = std.testing.allocator;

    const angle_nodes = [_]graph_mod.Node{.{ .id = "<x>", .source_path = "target.md" }};
    const angled_id = try rewrite(gpa, "[l](target.md)", .{ .nodes = &angle_nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(angled_id);
    try std.testing.expectEqualStrings("[l](<\\<x\\>.html>)", angled_id);

    const close_nodes = [_]graph_mod.Node{.{ .id = "foo)", .source_path = "target.md" }};
    const close_paren = try rewrite(gpa, "[l](target.md)", .{ .nodes = &close_nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(close_paren);
    try std.testing.expectEqualStrings("[l](<foo).html>)", close_paren);

    const balanced_nodes = [_]graph_mod.Node{.{ .id = "foo()", .source_path = "target.md" }};
    const balanced = try rewrite(gpa, "[l](target.md)", .{ .nodes = &balanced_nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(balanced);
    try std.testing.expectEqualStrings("[l](foo().html)", balanced);

    const suffix_nodes = [_]graph_mod.Node{.{ .id = "foo(", .source_path = "target.md" }};
    const suffix = try rewrite(gpa, "[l](target.md?x=<y>#frag)", .{ .nodes = &suffix_nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(suffix);
    try std.testing.expectEqualStrings("[l](<foo(.html?x=\\<y\\>#frag>)", suffix);

    const escaped_suffix = try rewrite(gpa, "[l](target.md?x=\\<y\\>#frag)", .{ .nodes = &suffix_nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(escaped_suffix);
    try std.testing.expectEqualStrings("[l](<foo(.html?x=\\<y\\>#frag>)", escaped_suffix);

    var deep_id_buf: [67]u8 = undefined;
    @memset(deep_id_buf[0..33], '(');
    deep_id_buf[33] = 'x';
    @memset(deep_id_buf[34..], ')');
    const deep_id = deep_id_buf[0..];
    const deep_nodes = [_]graph_mod.Node{.{ .id = deep_id, .source_path = "target.md" }};
    const deep = try rewrite(gpa, "[l](target.md)", .{ .nodes = &deep_nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(deep);
    const deep_expected = try std.fmt.allocPrint(gpa, "[l](<{s}.html>)", .{deep_id});
    defer gpa.free(deep_expected);
    try std.testing.expectEqualStrings(deep_expected, deep);
}

test "documentation links match Oliver recognition for escaped, nested, and ordinary inline links" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "safe", .source_path = "target.md" }};
    const options: Options = .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" };

    const cases = [_]struct { body: []const u8, html: []const u8 }{
        .{
            .body = "# \\[l](target.md)\n",
            .html = "<h1 id=\"ltargetmd\">[l](target.md)</h1>\n",
        },
        .{
            .body = "# [outer [inner](https://example.test)](target.md)\n",
            .html = "<h1 id=\"outer-innertargetmd\">[outer <a href=\"https://example.test\">inner</a>](target.md)</h1>\n",
        },
        .{
            .body = "[outer [inner] label](target.md)\n\n[x]: https://x.test\n",
            .html = "<p><a href=\"safe.html\">outer [inner] label</a></p>\n",
        },
        .{
            .body = "# [l](target.md)\n",
            .html = "<h1 id=\"l\"><a href=\"safe.html\">l</a></h1>\n",
        },
    };

    for (cases) |case| {
        const rewritten = try rewrite(gpa, case.body, options);
        defer gpa.free(rewritten);
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const html = try render.render(rewritten, &arena);
        try std.testing.expectEqualStrings(case.html, html.bytes);
    }
}

test "documentation links follow Oliver nested reference activation" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "safe", .source_path = "target.md" }};
    var map = try buildSourceNodeMap(gpa, &nodes);
    defer map.deinit(gpa);

    const definition = "[inner]: https://inner.test";
    const forms = [_]struct { syntax: []const u8, text: []const u8 }{
        .{ .syntax = "[text][INNER]", .text = "text" },
        .{ .syntax = "[inner][]", .text = "inner" },
        .{ .syntax = "[inner]", .text = "inner" },
    };
    for (forms) |form| {
        for ([_]bool{ true, false }) |defined| {
            const def = if (defined) definition else "[other]: https://other.test";
            for ([_]bool{ true, false }) |before| {
                var arena = std.heap.ArenaAllocator.init(gpa);
                defer arena.deinit();
                const alloc = arena.allocator();
                const link = try std.fmt.allocPrint(alloc, "[outer {s} label](target.md)", .{form.syntax});
                const body = try std.fmt.allocPrint(alloc, "{s}\n\n{s}\n", .{ if (before) def else link, if (before) link else def });
                const rewritten = try rewriteWithSourceMap(alloc, body, .{
                    .nodes = &nodes,
                    .source_path = "a.md",
                    .output_path = "a.html",
                }, &map);
                const expected = if (defined)
                    try std.fmt.allocPrint(alloc, "<p>[outer <a href=\"https://inner.test\">{s}</a> label](target.md)</p>\n", .{form.text})
                else
                    try std.fmt.allocPrint(alloc, "<p><a href=\"safe.html\">outer {s} label</a></p>\n", .{form.syntax});
                try std.testing.expectEqualStrings(expected, (try render.render(rewritten, &arena)).bytes);

                var references: std.ArrayList([]const u8) = .empty;
                var material: std.ArrayList(u8) = .empty;
                try collectReferencesAndMaterialWithSourceMap(alloc, body, "a.md", &map, &references, &material);
                try std.testing.expectEqual(@as(usize, @intFromBool(!defined)), references.items.len);
                try std.testing.expectEqual(defined, material.items.len == 0);
            }
        }
    }
}

test "documentation link resolution material stays empty without candidates" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "safe", .source_path = "target.md" }};
    var map = try buildSourceNodeMap(gpa, &nodes);
    defer map.deinit(gpa);
    var references: std.ArrayList([]const u8) = .empty;
    defer references.deinit(gpa);
    var material: std.ArrayList(u8) = .empty;
    defer material.deinit(gpa);

    try collectReferencesAndMaterialWithSourceMap(gpa, "No inline Markdown documentation links, only [[safe]].\n", "t.md", &map, &references, &material);
    try std.testing.expectEqual(@as(usize, 0), references.items.len);
    try std.testing.expectEqual(@as(usize, 0), material.items.len);

    try collectReferencesAndMaterialWithSourceMap(gpa, "[l](target.md \"title\r\n# interrupt\r\n\")", "t.md", &map, &references, &material);
    try std.testing.expectEqual(0, references.items.len);
    try std.testing.expectEqual(0, material.items.len);

    try collectReferencesAndMaterialWithSourceMap(gpa, "[l](target.md \"title\r\nmore\")", "t.md", &map, &references, &material);
    try std.testing.expectEqual(1, references.items.len);
    try std.testing.expectEqualStrings("safe", references.items[0]);
    try std.testing.expect(material.items.len > 0);

    references.clearRetainingCapacity();
    material.clearRetainingCapacity();
    try collectReferencesAndMaterialWithSourceMap(gpa, "[one](target.md) and [two](target.md)\n", "t.md", &map, &references, &material);
    const version = "boris-doclink-resolution-v1";
    try std.testing.expect(std.mem.startsWith(u8, material.items, version));
    try std.testing.expect(std.mem.indexOf(u8, material.items[version.len..], version) == null);
    try std.testing.expectEqual(@as(usize, 2), references.items.len);
}

test "documentation links do not treat include bytes as proof of unsafe structure" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "safe", .source_path = "target.md" }};
    const options: Options = .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" };
    const body = "[outer [inner]](target.md)\n\n{{include refs.md}}\n";
    const rewritten = try rewrite(gpa, body, options);
    defer gpa.free(rewritten);
    try std.testing.expectEqualStrings("[outer [inner]](safe.html)\n\n{{include refs.md}}\n", rewritten);

    const label_include = "[outer {{include label.md}}](target.md)\n";
    const label_rewritten = try rewrite(gpa, label_include, options);
    defer gpa.free(label_rewritten);
    try std.testing.expectEqualStrings("[outer {{include label.md}}](safe.html)\n", label_rewritten);

    const title_include = "[l](target.md \"{{include title.md}}\")\n";
    const title_rewritten = try rewrite(gpa, title_include, options);
    defer gpa.free(title_rewritten);
    try std.testing.expectEqualStrings("[l](safe.html \"{{include title.md}}\")\n", title_rewritten);

    const outside_include = "[l](target.md)\n\n{{include refs.md}}\n";
    const outside_rewritten = try rewrite(gpa, outside_include, options);
    defer gpa.free(outside_rewritten);
    try std.testing.expectEqualStrings("[l](safe.html)\n\n{{include refs.md}}\n", outside_rewritten);
}

test "documentation links use Oliver's footnote continuation boundary" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "safe", .source_path = "target.md" }};
    const body = "See[^a] and [^b].\n\n[^a]: [l](target.md \"title\n  more\")\n\n[^b]: [l](target.md \"title\n    more\")\n";
    const rewritten = try rewrite(gpa, body, .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(rewritten);
    try std.testing.expectEqualStrings("See[^a] and [^b].\n\n[^a]: [l](safe.html \"title\n  more\")\n\n[^b]: [l](target.md \"title\n    more\")\n", rewritten);
}

test "documentation links preserve Oliver image activation boundaries" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "safe", .source_path = "target.md" }};
    const options: Options = .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" };

    const image_outer = try rewrite(gpa, "# ![outer [inner](https://example.test)](target.md)\n", options);
    defer gpa.free(image_outer);
    try std.testing.expectEqualStrings("# ![outer [inner](https://example.test)](target.md)\n", image_outer);

    const link_outer = try rewrite(gpa, "# [outer ![alt](image.png)](target.md)\n", options);
    defer gpa.free(link_outer);
    try std.testing.expectEqualStrings("# [outer ![alt](image.png)](safe.html)\n", link_outer);
}

test "documentation links ignore wiki-shaped bytes inside inline code labels" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "safe", .source_path = "target.md" }};
    const options: Options = .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" };

    const rewritten = try rewrite(gpa, "[see `[[missing]]`](target.md)\n", options);
    defer gpa.free(rewritten);
    try std.testing.expectEqualStrings("[see `[[missing]]`](safe.html)\n", rewritten);

    const double_backtick = try rewrite(gpa, "[see ``[[missing]]``](target.md)\n", options);
    defer gpa.free(double_backtick);
    try std.testing.expectEqualStrings("[see ``[[missing]]``](safe.html)\n", double_backtick);

    const real_wiki = try rewrite(gpa, "[see [[safe]]](target.md)\n", options);
    defer gpa.free(real_wiki);
    try std.testing.expectEqualStrings("[see [[safe]]](target.md)\n", real_wiki);

    const mixed = try rewrite(gpa, "[see `[[missing]]` and [[safe]]](target.md)\n", options);
    defer gpa.free(mixed);
    try std.testing.expectEqualStrings("[see `[[missing]]` and [[safe]]](target.md)\n", mixed);
}

test "documentation links scan later links after bounded opener eviction" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "safe", .source_path = "target.md" }};
    const options: Options = .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" };

    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(gpa);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(gpa);
    for (0..max_bracket_depth) |_| {
        try body.appendSlice(gpa, "[a");
        try expected.appendSlice(gpa, "[a");
    }
    try body.appendSlice(gpa, "\n[outer [inner](https://example.test)](target.md)\n[x](target.md)\n");
    try expected.appendSlice(gpa, "\n[outer [inner](https://example.test)](target.md)\n[x](safe.html)\n");

    const rewritten = try rewrite(gpa, body.items, options);
    defer gpa.free(rewritten);
    try std.testing.expectEqualStrings(expected.items, rewritten);
}

test "documentation links preserve spaces in authored angle destinations" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "safe", .source_path = "target.md" }};
    const result = try rewrite(gpa, "[l](<target.md?x=a b#frag>)", .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(result);
    try std.testing.expectEqualStrings("[l](<safe.html?x=a b#frag>)", result);
}

test "documentation links leave scan-boundary destinations unchanged rather than breaking structure" {
    const gpa = std.testing.allocator;

    var long_id_buf: [200]u8 = undefined;
    @memset(&long_id_buf, 'x');
    const nodes = [_]graph_mod.Node{.{ .id = &long_id_buf, .source_path = "target.md" }};

    var filler: [1900]u8 = undefined;
    @memset(&filler, 'q');
    const body = try std.fmt.allocPrint(gpa, "[l](target.md?{s})", .{&filler});
    defer gpa.free(body);
    try std.testing.expect(body.len < 2048 + "[l]()".len);

    const result = try rewrite(gpa, body, .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(result);
    try std.testing.expectEqualStrings(body, result);

    var too_long_filler: [2048]u8 = undefined;
    @memset(&too_long_filler, 'q');
    const too_long_body = try std.fmt.allocPrint(gpa, "[l](target.md?{s})", .{&too_long_filler});
    defer gpa.free(too_long_body);
    const too_long_result = try rewrite(gpa, too_long_body, .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(too_long_result);
    try std.testing.expectEqualStrings(too_long_body, too_long_result);
}

test "documentation links do not treat backslash whitespace as escaped destination content" {
    const gpa = std.testing.allocator;
    const nodes = testNodes();
    const source = "[l](../guide.md#frag\\ x)";
    const result = try rewrite(gpa, source, .{ .nodes = &nodes, .source_path = "docs/page.md", .output_path = "docs/page.html" });
    defer gpa.free(result);
    try std.testing.expectEqualStrings(source, result);
}

test "documentation links work in ordinary Markdown inline contexts" {
    const gpa = std.testing.allocator;
    const nodes = testNodes();
    const result = try rewrite(gpa, "# [Heading](../guide.md)\n\n* [List](../guide.md)\n\n> [Quote](../guide.md)\n\n| [Table](../guide.md) |\n| --- |\n", .{ .nodes = &nodes, .source_path = "docs/page.md", .output_path = "docs/page.html" });
    defer gpa.free(result);
    var count: usize = 0;
    var offset: usize = 0;
    while (std.mem.indexOfPos(u8, result, offset, "../guide.html")) |found| {
        count += 1;
        offset = found + 1;
    }
    try std.testing.expectEqual(@as(usize, 4), count);
}

test "documentation links leave excluded and unsafe forms literal" {
    const gpa = std.testing.allocator;
    const nodes = testNodes();
    const body =
        "[external](https://example.test/guide.md) [proto](//cdn.test/guide.md) " ++
        "[mail](mailto:guide.md) [tel](tel:guide.md) ![image](guide.md) " ++
        "[nonmd](guide.txt) [upper](guide.MD) [missing](missing.md) " ++
        "[escape](../../guide.md) [encoded](%2e%2e/guide.md) ` [code](guide.md) `\n" ++
        "```\n[code](guide.md)\n```\n" ++
        "<a href=\"guide.md\">[raw](guide.md)</a>\n\n" ++
        "[ok](../guide.md)";
    const result = try rewrite(gpa, body, .{ .nodes = &nodes, .source_path = "docs/page.md", .output_path = "docs/page.html" });
    defer gpa.free(result);
    try std.testing.expect(std.mem.indexOf(u8, result, "[ok](../guide.html)") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "[external](https://example.test/guide.md)") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "![image](guide.md)") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "[code](guide.md)") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "[raw](guide.md)") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "[escape](../../guide.md)") != null);
}

fn absoluteTestNodes() [1]graph_mod.Node {
    return .{
        .{ .id = "guides/intro", .source_path = "guides/intro.md" },
    };
}

test "documentation links stay relative when no base url is configured" {
    const gpa = std.testing.allocator;
    const nodes = absoluteTestNodes();
    const result = try rewrite(gpa, "[intro](../guides/intro.md)", .{
        .nodes = &nodes,
        .source_path = "docs/page.md",
        .output_path = "docs/page.html",
        .base_url = null,
    });
    defer gpa.free(result);
    try std.testing.expectEqualStrings("[intro](../guides/intro.html)", result);
}

test "documentation links become absolute canonical urls under a base url" {
    const gpa = std.testing.allocator;
    const nodes = absoluteTestNodes();
    const result = try rewrite(gpa, "[intro](../guides/intro.md)", .{
        .nodes = &nodes,
        .source_path = "docs/page.md",
        .output_path = "docs/page.html",
        .base_url = "https://example.com/docs",
    });
    defer gpa.free(result);
    try std.testing.expectEqualStrings("[intro](https://example.com/docs/guides/intro.html)", result);
    try std.testing.expect(std.mem.indexOf(u8, result, "docs//") == null);
}

test "absolute documentation links keep query and fragment suffixes" {
    const gpa = std.testing.allocator;
    const nodes = absoluteTestNodes();
    const result = try rewrite(gpa, "[intro](../guides/intro.md#usage) [q](../guides/intro.md?view=all#usage)", .{
        .nodes = &nodes,
        .source_path = "docs/page.md",
        .output_path = "docs/page.html",
        .base_url = "https://example.com/docs",
    });
    defer gpa.free(result);
    try std.testing.expectEqualStrings(
        "[intro](https://example.com/docs/guides/intro.html#usage) [q](https://example.com/docs/guides/intro.html?view=all#usage)",
        result,
    );
}

test "collectReferencesWithSourceMap matches rewriteWithSourceMap across link forms and exclusions" {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{
        .{ .id = "guide", .source_path = "guide.md" },
        .{ .id = "nested/install", .source_path = "nested/install.md" },
        .{ .id = "nested/index", .source_path = "nested/index.md" },
        .{ .id = "guide.mdx", .source_path = "guide.mdx" },
        .{ .id = "custom/overridden-id", .source_path = "docs/alias-target.md" },
        .{ .id = "docs/sibling", .source_path = "docs/sibling.md" },
    };
    var map = try buildSourceNodeMap(gpa, &nodes);
    defer map.deinit(gpa);

    const body =
        \\Relative: [rel](../guide.md) and [sib](./sibling.md) and [mdx](../guide.mdx)
        \\Root: [root](/nested/install.md?view=all#setup) and [root2](/docs/alias-target.md#frag)
        \\Angle and titles: [ang](<../guide.md?x=1&y=2#part> "Double") [sq](../nested/index.md 'Single') [pr](alias-target.md (Paren))
        \\Nested label: [see [inner] link](../nested/install.md#end)
        \\<Aside kind="tip">
        \\Inside compact aside: [aside-link](../guide.md)
        \\</Aside>
        \\<Details summary="More">
        \\Inside compact details: [details-link](alias-target.md)
        \\</Details>
        \\
        \\Excluded inline: `inline [code](../guide.md)` and ``multi ` [code2](../guide.md)``
        \\Excluded image: ![img](../guide.md)
        \\Excluded schemes: [http](https://example.test/guide.md) [proto](//cdn.test/guide.md) [mail](mailto:guide.md) [tel](tel:guide.md)
        \\Excluded non-md/missing/fragment/query: [txt](../guide.txt) [upper](../guide.MD) [missing](../missing.md) [frag](#only) [qry](?only=1)
        \\Excluded traversal: [up](../../guide.md) [enc](%2e%2e/guide.md) [slash](%2fguide.md) [bs](..\guide.md)
        \\Excluded inline html: <a href="../guide.md">text</a> <!-- [comment](../guide.md) -->
        \\<div>
        \\[block-html](../guide.md)
        \\</div>
        \\
        \\```markdown
        \\[fenced-bt](../guide.md)
        \\```
        \\~~~
        \\[fenced-tilde](../guide.md)
        \\~~~
        \\Final: [final](../nested/index.md#done)
        \\Stray ` tick with no closer then [after-stray](../guide.md)
        \\
    ;

    var rewrite_refs: std.ArrayList([]const u8) = .empty;
    defer rewrite_refs.deinit(gpa);
    const rewritten = try rewriteWithSourceMap(gpa, body, .{
        .nodes = &nodes,
        .source_path = "docs/page.md",
        .output_path = "docs/page.html",
        .reference_ids = &rewrite_refs,
    }, &map);
    defer gpa.free(rewritten);

    var scan_refs: std.ArrayList([]const u8) = .empty;
    defer scan_refs.deinit(gpa);
    try collectReferencesWithSourceMap(gpa, body, "docs/page.md", &map, &scan_refs);

    var standalone_refs: std.ArrayList([]const u8) = .empty;
    defer standalone_refs.deinit(gpa);
    try collectReferences(gpa, body, &nodes, "docs/page.md", &standalone_refs);

    const expected = [_][]const u8{
        "guide",
        "docs/sibling",
        "guide.mdx",
        "nested/install",
        "custom/overridden-id",
        "guide",
        "nested/index",
        "custom/overridden-id",
        "nested/install",
        "guide",
        "custom/overridden-id",
        "nested/index",
        "guide",
    };
    try std.testing.expectEqual(expected.len, rewrite_refs.items.len);
    try std.testing.expectEqual(expected.len, scan_refs.items.len);
    try std.testing.expectEqual(expected.len, standalone_refs.items.len);
    for (expected, 0..) |want, idx| {
        try std.testing.expectEqualStrings(want, rewrite_refs.items[idx]);
        try std.testing.expectEqualStrings(want, scan_refs.items[idx]);
        try std.testing.expectEqualStrings(want, standalone_refs.items[idx]);
    }
}

test "collectReferencesWithSourceMap does not allocate a body-sized buffer" {
    const TrackingAllocator = struct {
        child: std.mem.Allocator,
        total_allocated: usize = 0,
        max_single_alloc: usize = 0,
        alloc_count: usize = 0,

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
            const result = self.child.rawAlloc(len, alignment, ret_addr);
            if (result != null) {
                self.total_allocated += len;
                if (len > self.max_single_alloc) self.max_single_alloc = len;
                self.alloc_count += 1;
            }
            return result;
        }

        fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const ok = self.child.rawResize(memory, alignment, new_len, ret_addr);
            if (ok and new_len > memory.len) {
                const delta = new_len - memory.len;
                self.total_allocated += delta;
                if (new_len > self.max_single_alloc) self.max_single_alloc = new_len;
            }
            return ok;
        }

        fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const result = self.child.rawRemap(memory, alignment, new_len, ret_addr);
            if (result != null) {
                self.total_allocated += new_len;
                if (new_len > self.max_single_alloc) self.max_single_alloc = new_len;
                self.alloc_count += 1;
            }
            return result;
        }

        fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.child.rawFree(memory, alignment, ret_addr);
        }
    };

    const gpa = std.testing.allocator;
    const nodes = testNodes();
    var map = try buildSourceNodeMap(gpa, &nodes);
    defer map.deinit(gpa);

    var large_body: std.ArrayList(u8) = .empty;
    defer large_body.deinit(gpa);
    try large_body.appendSlice(gpa, "Intro [guide](../guide.md) link.\n\n");
    const filler = "Plain documentation paragraph with no markdown links to copy or rewrite.\n";
    while (large_body.items.len < 64 * 1024) {
        try large_body.appendSlice(gpa, filler);
    }
    try large_body.appendSlice(gpa, "\nTail [nested](../nested/install.md#sec).\n");

    var tracker: TrackingAllocator = .{ .child = gpa };
    var refs: std.ArrayList([]const u8) = .empty;
    defer refs.deinit(tracker.allocator());
    try collectReferencesWithSourceMap(tracker.allocator(), large_body.items, "docs/page.md", &map, &refs);

    try std.testing.expectEqual(@as(usize, 2), refs.items.len);
    try std.testing.expectEqualStrings("guide", refs.items[0]);
    try std.testing.expectEqualStrings("nested/install", refs.items[1]);
    try std.testing.expect(tracker.max_single_alloc < 1024);
    try std.testing.expect(tracker.total_allocated < 1024);

    // A large body with no matching links performs zero allocations.
    var no_link_tracker: TrackingAllocator = .{ .child = gpa };
    var no_refs: std.ArrayList([]const u8) = .empty;
    defer no_refs.deinit(no_link_tracker.allocator());
    try collectReferencesWithSourceMap(no_link_tracker.allocator(), large_body.items[34 .. large_body.items.len - 45], "docs/page.md", &map, &no_refs);
    try std.testing.expectEqual(@as(usize, 0), no_refs.items.len);
    try std.testing.expectEqual(@as(usize, 0), no_link_tracker.alloc_count);
    try std.testing.expectEqual(@as(usize, 0), no_link_tracker.total_allocated);
}
