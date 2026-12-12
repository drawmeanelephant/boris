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
const unicode_caseless_tables = @import("unicode_caseless_tables.zig");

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

fn blankLineAt(body: []const u8, index: usize) bool {
    if (!atLineStart(body, index)) return false;
    var i = index;
    while (i < body.len and (body[i] == ' ' or body[i] == '\t')) : (i += 1) {}
    return i >= body.len or body[i] == '\n' or body[i] == '\r';
}

const ReferenceDefinitionRange = struct {
    start: usize,
    end: usize,
};

const ReferenceDefinitions = struct {
    map: std.StringHashMapUnmanaged(void) = .{},
    ranges: std.ArrayList(ReferenceDefinitionRange) = .empty,
    max_key_len: usize = 0,
};

const ParsedReferenceDefinition = struct {
    label: []const u8,
    start: usize,
    end: usize,
};

const ScannedReferenceLabel = struct {
    content: []const u8,
    after: usize,
};

const ContainerPrefix = struct {
    content_start: usize,
    depth: usize,
    key: u64,
    starts_list_item: bool,
    blank_content: bool,
};

fn fnvMixByte(hash: *u64, b: u8) void {
    hash.* = (hash.* ^ b) *% 1099511628211;
}

fn listMarkerEnd(body: []const u8, start: usize) ?usize {
    if (start >= body.len) return null;
    if (body[start] == '-' or body[start] == '+' or body[start] == '*') {
        const after = start + 1;
        if (after < body.len and (body[after] == ' ' or body[after] == '\t')) return after;
        return null;
    }
    var digits = start;
    while (digits < body.len and digits - start < 9 and std.ascii.isDigit(body[digits])) : (digits += 1) {}
    if (digits == start or digits >= body.len) return null;
    if (body[digits] != '.' and body[digits] != ')') return null;
    const after = digits + 1;
    if (after < body.len and (body[after] == ' ' or body[after] == '\t')) return after;
    return null;
}

/// Strip simple blockquote/list container markers for one physical line.
/// This is deliberately limited to markers present on that line; multiline
/// container membership remains Oliver's block-parser responsibility.
fn containerPrefixAt(body: []const u8, line_start: usize) ContainerPrefix {
    var i = line_start;
    var depth: usize = 0;
    var starts_list_item = false;
    var key: u64 = 14695981039346656037;

    while (depth < 16) {
        var p = i;
        var spaces: usize = 0;
        while (p < body.len and spaces < 4 and body[p] == ' ') : (p += 1) spaces += 1;
        if (spaces > 3 or p >= body.len) break;

        if (body[p] == '>') {
            p += 1;
            if (p < body.len and (body[p] == ' ' or body[p] == '\t')) p += 1;
            i = p;
            depth += 1;
            fnvMixByte(&key, '>');
            continue;
        }

        if (listMarkerEnd(body, p)) |after_marker| {
            var q = after_marker;
            while (q < body.len and (body[q] == ' ' or body[q] == '\t')) : (q += 1) {}
            i = q;
            depth += 1;
            starts_list_item = true;
            fnvMixByte(&key, 'L');
            fnvMixByte(&key, body[after_marker - 1]);
            continue;
        }
        break;
    }
    fnvMixByte(&key, @intCast(depth));

    var blank_scan = i;
    const content_end = lineContentEnd(body, i);
    while (blank_scan < content_end and (body[blank_scan] == ' ' or body[blank_scan] == '\t')) : (blank_scan += 1) {}
    return .{
        .content_start = i,
        .depth = depth,
        .key = key,
        .starts_list_item = starts_list_item,
        .blank_content = blank_scan == content_end,
    };
}

fn indentedStart(body: []const u8, index: usize) ?usize {
    var i = index;
    var spaces: usize = 0;
    while (i < body.len and spaces < 4 and body[i] == ' ') : (i += 1) spaces += 1;
    return if (spaces <= 3) i else null;
}

fn atxHeadingAt(body: []const u8, index: usize) bool {
    var i = indentedStart(body, index) orelse return false;
    var hashes: usize = 0;
    while (i < body.len and body[i] == '#' and hashes < 7) : (i += 1) hashes += 1;
    if (hashes == 0 or hashes > 6) return false;
    if (i >= body.len) return true;
    return body[i] == ' ' or body[i] == '\t' or body[i] == '\n' or body[i] == '\r';
}

fn thematicBreakAt(body: []const u8, index: usize) bool {
    const start = indentedStart(body, index) orelse return false;
    if (start >= body.len) return false;
    const marker = body[start];
    if (marker != '-' and marker != '_' and marker != '*') return false;
    var count: usize = 0;
    var i = start;
    const end = lineContentEnd(body, index);
    while (i < end) : (i += 1) {
        if (body[i] == marker) {
            count += 1;
        } else if (body[i] != ' ' and body[i] != '\t') {
            return false;
        }
    }
    return count >= 3;
}

fn obviousLeafBoundaryAt(body: []const u8, index: usize) bool {
    return atxHeadingAt(body, index) or thematicBreakAt(body, index);
}

fn isReferenceLabelWhitespace(b: u8) bool {
    return b == ' ' or b == '\t' or b == '\n' or b == '\r';
}

fn decodeUtf8At(bytes: []const u8, index: usize) struct { cp: u21, len: usize } {
    const first = bytes[index];
    if (first < 0x80) return .{ .cp = first, .len = 1 };
    const len = std.unicode.utf8ByteSequenceLength(first) catch return .{ .cp = first, .len = 1 };
    if (index + len > bytes.len) return .{ .cp = first, .len = 1 };
    const cp = std.unicode.utf8Decode(bytes[index .. index + len]) catch return .{ .cp = first, .len = 1 };
    return .{ .cp = cp, .len = len };
}

fn lookupUnicodeCaseFold(cp: u21) ?[]const u21 {
    // Boris's filesystem table adds U+0131 -> U+0069 as an NTFS portability
    // supplement. CommonMark uses only the Unicode full case fold, so that
    // one filesystem-specific entry is not part of reference-label matching.
    if (cp == 0x0131) return null;
    var lo: usize = 0;
    var hi: usize = unicode_caseless_tables.case_fold_index.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const entry = unicode_caseless_tables.case_fold_index[mid];
        if (entry.cp < cp) {
            lo = mid + 1;
        } else if (entry.cp > cp) {
            hi = mid;
        } else {
            return unicode_caseless_tables.case_fold_data[entry.offset..][0..entry.len];
        }
    }
    return null;
}

fn appendNormalizedLabelByte(
    buf: []u8,
    len: *usize,
    solid: *usize,
    previous_whitespace: *bool,
    limit: usize,
    b: u8,
) error{LabelTooLong}!void {
    if (isReferenceLabelWhitespace(b)) {
        if (!previous_whitespace.*) {
            if (len.* < buf.len) {
                buf[len.*] = ' ';
                len.* += 1;
            }
            previous_whitespace.* = true;
        }
        return;
    }
    if (len.* >= buf.len) return error.LabelTooLong;
    buf[len.*] = b;
    len.* += 1;
    previous_whitespace.* = false;
    solid.* = len.*;
    if (solid.* > limit) return error.LabelTooLong;
}

fn appendNormalizedLabelCodepoint(
    buf: []u8,
    len: *usize,
    solid: *usize,
    previous_whitespace: *bool,
    limit: usize,
    cp: u21,
) error{LabelTooLong}!void {
    var encoded: [4]u8 = undefined;
    if (lookupUnicodeCaseFold(cp)) |folded| {
        for (folded) |folded_cp| {
            const n = std.unicode.utf8Encode(folded_cp, &encoded) catch unreachable;
            for (encoded[0..n]) |b| try appendNormalizedLabelByte(buf, len, solid, previous_whitespace, limit, b);
        }
        return;
    }
    const n = std.unicode.utf8Encode(cp, &encoded) catch unreachable;
    for (encoded[0..n]) |b| try appendNormalizedLabelByte(buf, len, solid, previous_whitespace, limit, b);
}

/// Normalize a reference label as Oliver/CommonMark does: Unicode full case
/// folding, then strip and collapse spaces, tabs, and line endings. Returns
/// null when the normalized form provably exceeds `limit` bytes.
fn normalizeReferenceLabel(allocator: std.mem.Allocator, label: []const u8, limit: usize) !?[]const u8 {
    const allocation_len = @min(limit +| 8, label.len *| 12 +| 8);
    const buf = try allocator.alloc(u8, allocation_len);
    var len: usize = 0;
    var solid: usize = 0;
    var previous_whitespace = true;
    var i: usize = 0;
    while (i < label.len) {
        const decoded = decodeUtf8At(label, i);
        appendNormalizedLabelCodepoint(buf, &len, &solid, &previous_whitespace, limit, decoded.cp) catch return null;
        i += decoded.len;
    }
    return buf[0..solid];
}

fn lineContentEnd(body: []const u8, start: usize) usize {
    const end = lineEnd(body, start);
    if (end > start and body[end - 1] == '\r') return end - 1;
    return end;
}

fn nextLineAfter(body: []const u8, position: usize) usize {
    const end = lineEnd(body, position);
    return if (end < body.len) end + 1 else body.len;
}

fn skipDefinitionWhitespace(body: []const u8, index: usize) ?usize {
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

fn scanReferenceDefinitionLabel(body: []const u8, start: usize) ?ScannedReferenceLabel {
    if (start >= body.len or body[start] != '[') return null;
    var p = start + 1;
    var has_nonspace = false;
    var count: usize = 0;
    while (p < body.len) : (p += 1) {
        const b = body[p];
        if (b == ']' and !isEscaped(body, p)) {
            if (!has_nonspace) return null;
            return .{ .content = body[start + 1 .. p], .after = p + 1 };
        }
        if (b == '[' and !isEscaped(body, p)) return null;
        if (b == '\n' and p + 1 < body.len and blankLineAt(body, p + 1)) return null;
        if (!isReferenceLabelWhitespace(b)) has_nonspace = true;
        count += 1;
        if (count > 999) return null;
    }
    return null;
}

fn scanInlineReferenceLabel(body: []const u8, start: usize) ?ScannedReferenceLabel {
    return scanReferenceDefinitionLabel(body, start);
}

fn scanReferenceBareDestination(body: []const u8, start: usize) ?usize {
    var p = start;
    var depth: usize = 0;
    while (p < body.len) : (p += 1) {
        if (p - start > max_link_scan_bytes) return null;
        const b = body[p];
        if (b == ' ' or b < 0x20 or b == 0x7f) break;
        if (b == '\\' and p + 1 < body.len and std.ascii.isPunctuation(body[p + 1])) {
            p += 1;
            continue;
        }
        if (b == '(') {
            depth += 1;
            if (depth > max_destination_depth) return null;
        } else if (b == ')') {
            if (depth == 0) return null;
            depth -= 1;
        }
    }
    if (p == start or depth != 0) return null;
    return p;
}

fn scanReferenceAngleDestination(body: []const u8, start: usize) ?usize {
    var p = start + 1;
    while (p < body.len) : (p += 1) {
        if (p - start - 1 > max_link_scan_bytes) return null;
        const b = body[p];
        if (b == '\n' or b == '\r') return null;
        if (b == '<' and !isEscaped(body, p)) return null;
        if (b == '>' and !isEscaped(body, p)) return p + 1;
    }
    return null;
}

fn validReferenceTitleTail(body: []const u8, title_start: usize) ?usize {
    const opener = body[title_start];
    const closing = if (opener == '(') ')' else opener;
    const title_end = findTitleEnd(body, title_start, closing) orelse return null;
    const title_line_end = lineContentEnd(body, title_end);
    var p = title_end;
    while (p < title_line_end and (body[p] == ' ' or body[p] == '\t')) : (p += 1) {}
    return if (p == title_line_end) title_line_end else null;
}

/// Validate the bytes after a reference destination and return the content
/// end of the definition's last line. Junk on the destination line makes the
/// definition malformed. A malformed title on the following line is ordinary
/// paragraph text and does not invalidate the destination-only definition.
fn scanReferenceDefinitionTail(body: []const u8, dest_end: usize) ?usize {
    const dest_line_end = lineContentEnd(body, dest_end);
    var p = dest_end;
    var separated = false;
    while (p < dest_line_end and (body[p] == ' ' or body[p] == '\t')) : (p += 1) separated = true;
    if (p < dest_line_end) {
        if (separated and (body[p] == '"' or body[p] == '\'' or body[p] == '(')) {
            return validReferenceTitleTail(body, p);
        }
        return null;
    }

    const newline = lineEnd(body, dest_end);
    if (newline < body.len) {
        var next = newline + 1;
        var spaces: usize = 0;
        while (next < body.len and spaces < 4 and body[next] == ' ') : (next += 1) spaces += 1;
        if (spaces <= 3 and next < body.len and
            (body[next] == '"' or body[next] == '\'' or body[next] == '('))
        {
            if (validReferenceTitleTail(body, next)) |title_end| return title_end;
        }
    }
    return dest_line_end;
}

fn parseReferenceDefinition(body: []const u8, line_start: usize, content_start: usize) ?ParsedReferenceDefinition {
    var i = content_start;
    var spaces: usize = 0;
    while (i < body.len and spaces < 4 and body[i] == ' ') : (i += 1) spaces += 1;
    if (spaces > 3 or i >= body.len or body[i] != '[') return null;

    const label = scanReferenceDefinitionLabel(body, i) orelse return null;
    if (label.after >= body.len or body[label.after] != ':') return null;
    const dest_start = skipDefinitionWhitespace(body, label.after + 1) orelse return null;
    if (dest_start >= body.len) return null;
    const dest_end = if (body[dest_start] == '<')
        scanReferenceAngleDestination(body, dest_start) orelse return null
    else
        scanReferenceBareDestination(body, dest_start) orelse return null;
    const end = scanReferenceDefinitionTail(body, dest_end) orelse return null;
    return .{ .label = label.content, .start = line_start, .end = end };
}

fn collectReferenceDefinitions(allocator: std.mem.Allocator, body: []const u8) !ReferenceDefinitions {
    var definitions: ReferenceDefinitions = .{};
    var container_states: std.AutoHashMapUnmanaged(u64, bool) = .empty;
    var line: usize = 0;
    var fence_ch: u8 = 0;
    var fence_run: usize = 0;
    var html_block = false;
    var root_at_paragraph_start = true;

    while (line < body.len) {
        const prefix = containerPrefixAt(body, line);
        if (html_block and blankLineAt(body, line)) html_block = false;
        if (prefix.blank_content) {
            root_at_paragraph_start = true;
            container_states.clearRetainingCapacity();
            line = nextLineAfter(body, line);
            continue;
        }
        if (fenceAt(body, line)) |f| {
            root_at_paragraph_start = true;
            container_states.clearRetainingCapacity();
            if (fence_ch == 0) {
                fence_ch = f.ch;
                fence_run = f.run;
            } else if (f.ch == fence_ch and f.run >= fence_run) {
                fence_ch = 0;
                fence_run = 0;
            }
            line = nextLineAfter(body, line);
            continue;
        }
        if (fence_ch != 0) {
            line = nextLineAfter(body, line);
            continue;
        }
        if (html_block) {
            line = nextLineAfter(body, line);
            continue;
        }
        if (blockHtmlAt(body, line) and !componentTagAt(body, line)) {
            root_at_paragraph_start = true;
            container_states.clearRetainingCapacity();
            html_block = true;
            line = nextLineAfter(body, line);
            continue;
        }

        var container_state: ?*bool = null;
        if (prefix.depth > 0) {
            const gop = try container_states.getOrPut(allocator, prefix.key);
            if (!gop.found_existing) gop.value_ptr.* = false;
            if (prefix.starts_list_item) gop.value_ptr.* = false;
            container_state = gop.value_ptr;
        }

        var accepted = false;
        var definition_shaped = false;
        var advance = nextLineAfter(body, line);
        if (parseReferenceDefinition(body, line, prefix.content_start)) |definition| {
            definition_shaped = true;
            const valid_container_shape = prefix.depth == 0 or definition.end == lineContentEnd(body, line);
            const at_paragraph_start = if (prefix.depth == 0)
                root_at_paragraph_start
            else
                !(container_state.?.*);
            if (valid_container_shape and at_paragraph_start) {
                if (try normalizeReferenceLabel(allocator, definition.label, 999 * 12)) |key| {
                    const gop = try definitions.map.getOrPut(allocator, key);
                    if (!gop.found_existing) definitions.max_key_len = @max(definitions.max_key_len, key.len);
                }
                try definitions.ranges.append(allocator, .{ .start = definition.start, .end = definition.end });
                accepted = true;
            }
            advance = nextLineAfter(body, definition.end);
        }

        const leaf_boundary = obviousLeafBoundaryAt(body, prefix.content_start);
        if (prefix.depth == 0) {
            root_at_paragraph_start = accepted or leaf_boundary;
        } else {
            container_state.?.* = !accepted and !leaf_boundary;
            root_at_paragraph_start = true;
        }
        line = advance;
    }
    return definitions;
}

fn resolveReferenceLabel(
    allocator: std.mem.Allocator,
    definitions: *const ReferenceDefinitions,
    label: []const u8,
) !bool {
    if (definitions.map.count() == 0) return false;
    const key = (try normalizeReferenceLabel(allocator, label, definitions.max_key_len)) orelse return false;
    return definitions.map.contains(key);
}

/// Return the byte position after a reference link/image formed by this
/// closer, or null when no definition makes it one. This implements the
/// activation half of CommonMark's full, collapsed, and shortcut reference
/// forms; Boris still rewrites only inline `.md` destinations.
fn referenceFormEnd(
    allocator: std.mem.Allocator,
    body: []const u8,
    opener: usize,
    closer: usize,
    definitions: *const ReferenceDefinitions,
) !?usize {
    if (definitions.map.count() == 0) return null;
    const text = body[opener + 1 .. closer];
    const close_end = closer + 1;
    if (close_end < body.len and body[close_end] == '[') {
        if (close_end + 1 < body.len and body[close_end + 1] == ']') {
            if (try resolveReferenceLabel(allocator, definitions, text)) return close_end + 2;
            return null;
        }
        if (scanInlineReferenceLabel(body, close_end)) |label| {
            if (try resolveReferenceLabel(allocator, definitions, label.content)) return label.after;
        }
        return null;
    }
    if (try resolveReferenceLabel(allocator, definitions, text)) return close_end;
    return null;
}

/// Inline-link recognition is used for activation even when Boris declines
/// the rewrite. Rewriting itself remains conservative for multiline labels
/// and labels containing Boris wiki-link tokens (which become links before
/// Oliver runs); reference-form nesting is handled by activation tracking
/// rather than by rejecting every bracket-shaped label.
fn rewriteCandidateEligible(body: []const u8, opener: usize, closer: usize) bool {
    const label_span = body[opener..closer];
    if (std.mem.indexOfAny(u8, label_span, "\r\n") != null) return false;
    const label = body[opener + 1 .. closer];
    if (std.mem.indexOf(u8, label, "[[") != null) return false;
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

fn scanDestinations(allocator: std.mem.Allocator, body: []const u8, visitor: anytype) !void {
    var i: usize = 0;
    var fence_ch: u8 = 0;
    var fence_run: usize = 0;
    var code_run: usize = 0;
    var html_block = false;
    var openers: [max_bracket_depth]BracketOpener = undefined;
    var opener_count: usize = 0;
    var newest_link_opener: ?usize = null;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const definitions = try collectReferenceDefinitions(arena.allocator(), body);
    var definition_index: usize = 0;

    while (i < body.len) {
        while (definition_index < definitions.ranges.items.len and i >= definitions.ranges.items[definition_index].end) definition_index += 1;
        if (definition_index < definitions.ranges.items.len and
            i >= definitions.ranges.items[definition_index].start and
            i < definitions.ranges.items[definition_index].end)
        {
            i = definitions.ranges.items[definition_index].end;
            continue;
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
        if (body[i] == '`') {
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
            if (opener_count == openers.len) return; // fail closed: no further rewrites
            openers[opener_count] = .{ .position = i, .image = true };
            opener_count += 1;
            i += 2;
            continue;
        }
        if (body[i] == '[' and !isEscaped(body, i)) {
            if (opener_count == openers.len) return; // fail closed: no further rewrites
            openers[opener_count] = .{ .position = i, .image = false };
            opener_count += 1;
            i += 1;
            continue;
        }
        if (body[i] == ']' and !isEscaped(body, i) and opener_count > 0) {
            const opener = openers[opener_count - 1];
            opener_count -= 1;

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
                    if (!opener.image) {
                        newest_link_opener = if (newest_link_opener) |prior| @max(prior, opener.position) else opener.position;
                        if (rewriteCandidateEligible(body, opener.position, i)) {
                            try visitor.onDestination(dest);
                        }
                    }
                    i = dest.link_end;
                    continue;
                }
            }
            if (try referenceFormEnd(arena.allocator(), body, opener.position, i, &definitions)) |reference_end| {
                if (!opener.image) {
                    newest_link_opener = if (newest_link_opener) |prior| @max(prior, opener.position) else opener.position;
                }
                i = reference_end;
                continue;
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
    if (source_map.count() == 0 and material_out == null) return;
    if (material_out) |material| try material.appendSlice(allocator, "boris-doclink-resolution-v1");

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
        .body = body,
        .source_path = source_path,
        .source_map = source_map,
        .references = references,
        .material_out = material_out,
    };
    try scanDestinations(allocator, body, &visitor);
}

pub fn rewrite(allocator: std.mem.Allocator, body: []const u8, options: Options) ![]u8 {
    var nodes = try buildSourceNodeMap(allocator, options.nodes);
    defer nodes.deinit(allocator);
    return rewriteWithSourceMap(allocator, body, options, &nodes);
}

/// Rewrite documentation links using a caller-shared map instead of rebuilding
/// one per page. Behaviorally identical to `rewrite` over the same nodes.
pub fn rewriteWithSourceMap(
    allocator: std.mem.Allocator,
    body: []const u8,
    options: Options,
    source_map: *const SourceNodeMap,
) ![]u8 {
    if (options.nodes.len == 0) return try allocator.dupe(u8, body);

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
        .source_map = source_map,
        .out = &out,
    };
    try scanDestinations(allocator, body, &visitor);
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
    const render = @import("render.zig");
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
            .body = "# [outer [inner]](target.md)\n\n[inner]: https://example.test\n",
            .html = "<h1 id=\"outer-innertargetmd\">[outer <a href=\"https://example.test\">inner</a>](target.md)</h1>\n",
        },
        .{
            .body = "[outer [inner]](target.md)\n\n[inner\n]: https://example.test\n",
            .html = "<p>[outer <a href=\"https://example.test\">inner</a>](target.md)</p>\n",
        },
        .{
            .body = "[outer [inner] label](target.md)\n\n[x]: https://x.test\n",
            .html = "<p><a href=\"safe.html\">outer [inner] label</a></p>\n",
        },
        .{
            .body = "[outer [inner] label](target.md)\n\n[INNER]: https://inner.test\n",
            .html = "<p>[outer <a href=\"https://inner.test\">inner</a> label](target.md)</p>\n",
        },
        .{
            .body = "[outer [ẞ] label](target.md)\n\n[ss]: https://inner.test\n",
            .html = "<p>[outer <a href=\"https://inner.test\">ẞ</a> label](target.md)</p>\n",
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

fn expectReferenceActivationRewrite(body: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    const nodes = [_]graph_mod.Node{.{ .id = "safe", .source_path = "target.md" }};
    const rewritten = try rewrite(gpa, body, .{ .nodes = &nodes, .source_path = "t.md", .output_path = "t.html" });
    defer gpa.free(rewritten);
    try std.testing.expectEqualStrings(expected, rewritten);
}

test "documentation links use reference-form activation without over-trusting definition-shaped text" {
    try expectReferenceActivationRewrite(
        "[outer [inner][inner]](target.md)\n\n[inner]: https://inner.test\n",
        "[outer [inner][inner]](target.md)\n\n[inner]: https://inner.test\n",
    );
    try expectReferenceActivationRewrite(
        "[outer [inner][]](target.md)\n\n[inner]: https://inner.test\n",
        "[outer [inner][]](target.md)\n\n[inner]: https://inner.test\n",
    );
    try expectReferenceActivationRewrite(
        "[outer [inner](not a link)](target.md)\n\n[inner]: https://inner.test\n",
        "[outer [inner](not a link)](target.md)\n\n[inner]: https://inner.test\n",
    );
    try expectReferenceActivationRewrite(
        "[outer [inner] label](target.md)\n\nordinary text\n[inner]: https://inner.test\n",
        "[outer [inner] label](safe.html)\n\nordinary text\n[inner]: https://inner.test\n",
    );
    try expectReferenceActivationRewrite(
        "[outer [inner] label](target.md)\n\n> [inner]: https://inner.test\n",
        "[outer [inner] label](target.md)\n\n> [inner]: https://inner.test\n",
    );
    try expectReferenceActivationRewrite(
        "[outer [inner] label](target.md)\n\n- [inner]: https://inner.test\n",
        "[outer [inner] label](target.md)\n\n- [inner]: https://inner.test\n",
    );
    try expectReferenceActivationRewrite(
        "[outer [inner] label](target.md)\n\n> ordinary text\n> [inner]: https://inner.test\n",
        "[outer [inner] label](safe.html)\n\n> ordinary text\n> [inner]: https://inner.test\n",
    );
    try expectReferenceActivationRewrite(
        "[outer [inner] label](target.md)\n\n[inner]:\nhttps://inner.test\n",
        "[outer [inner] label](target.md)\n\n[inner]:\nhttps://inner.test\n",
    );
    try expectReferenceActivationRewrite(
        "[outer [inner] label](target.md)\n\n[inner]: <https://inner.test>(title)\n",
        "[outer [inner] label](safe.html)\n\n[inner]: <https://inner.test>(title)\n",
    );
    try expectReferenceActivationRewrite(
        "[outer [inner] label](target.md)\n\n```\n[inner]: https://inner.test\n```\n",
        "[outer [inner] label](safe.html)\n\n```\n[inner]: https://inner.test\n```\n",
    );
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
