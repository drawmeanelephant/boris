//! Strict, bounded frontmatter parser and Markdown body splitter (milestone 5).
//!
//! ## What this is
//!
//! A **deliberately closed, line-oriented** metadata grammar plus a body slice.
//! It is **not** YAML, not a YAML subset, and not a general config language.
//! Aside / component body tokenization is **`aside.zig`** (milestone 10).
//!
//! ## Ownership
//!
//! On success, every string field on `ParsedDocument` / `FrontmatterView` is a
//! **view into the caller-supplied `source` buffer** (or a closed enum for
//! `status`). The parser does not allocate and does not copy field values.
//! Callers that need durable storage (PageDb, long-lived arenas) must **dupe**
//! before releasing `source`.
//!
//! ## Encoding / line endings
//!
//! - Full source must be valid UTF-8 → `EINVALIDUTF8`.
//! - A leading UTF-8 BOM (`EF BB BF`) is **rejected** (never stripped) →
//!   `EINVALIDUTF8`.
//! - **LF** and **CRLF** line endings are accepted for fence and field lines.
//! - Isolated CR is not a line break (it remains part of line content).
//! - Body bytes after the closing fence are returned **verbatim** (no BOM
//!   strip; no line-ending rewrite).
//!
//! ## Title when absent
//!
//! `title` is `null`. v0.1 does not derive a title from the filename or from
//! Markdown headings (path-derived id is a later pipeline concern).
//!
//! ## Implementation shape
//!
//! Single forward iterative scan. **No recursion.**

const std = @import("std");
const identity = @import("identity.zig");
const page_mod = @import("page.zig");
const unicode_policy = @import("unicode_policy.zig");
const rss_date = @import("rss_date.zig");

pub const max_title_bytes = page_mod.max_title_bytes;
pub const max_entity_id_bytes = page_mod.max_entity_id_bytes;
pub const max_tag_bytes = page_mod.max_tag_bytes;
pub const max_tag_count = page_mod.max_tag_count;
pub const max_source_bytes = page_mod.max_source_bytes;
pub const max_frontmatter_bytes = page_mod.max_frontmatter_bytes;
pub const max_frontmatter_fields = page_mod.max_frontmatter_fields;
pub const max_summary_bytes = page_mod.max_summary_bytes;

pub const Status = page_mod.Status;
pub const FrontmatterView = page_mod.FrontmatterView;
pub const FrontmatterKeyEvent = page_mod.FrontmatterKeyEvent;
pub const FrontmatterKeyStatus = page_mod.FrontmatterKeyStatus;

// ---------------------------------------------------------------------------
// Diagnostics (contract categories — docs/contracts/diagnostics.md)
// ---------------------------------------------------------------------------

/// Stable machine-readable categories used by this parser.
pub const Category = enum {
    /// Unclosed fence, bad line, unknown/duplicate key, unsupported form,
    /// empty/oversize values, invalid status/tags, source/frontmatter limits.
    EFRONTMATTER,
    /// Invalid UTF-8 or leading UTF-8 BOM.
    EINVALIDUTF8,
    /// Frontmatter `id` fails entity-id shape rules.
    EINVALIDPATH,
    /// Source contains a Unicode code point with no legitimate authoring use —
    /// controls, noncharacters, bidi overrides, or smuggled tag characters.
    EUNICODE,

    pub fn name(self: Category) []const u8 {
        return @tagName(self);
    }
};

pub const Diagnostic = struct {
    category: Category,
    /// Optional specific remediation. Empty means the caller's default applies.
    remediation: []const u8 = "",
    /// 1-based line in source; 1 when N/A.
    line: u32 = 1,
    /// 1-based byte column within the line; 1 when N/A.
    column: u32 = 1,
    /// Static human message (never allocator-owned).
    message: []const u8,
};

// ---------------------------------------------------------------------------
// Result model
// ---------------------------------------------------------------------------

/// Successful or partial parse product. String fields are source views.
pub const ParsedDocument = struct {
    /// True when an opening `---` fence was recognized at file start.
    has_frontmatter: bool = false,
    /// Body slice into `source` (after closing fence, or entire file if none).
    body: []const u8 = "",
    /// Byte offset of `body` within `source`.
    body_offset: usize = 0,
    /// Parsed fields (source views). Defaults apply when keys are absent.
    meta: FrontmatterView = .{},
    /// Advisory Unicode finding: invisible characters that are also legitimate
    /// in some scripts, so they are reported rather than refused. Callers that
    /// surface diagnostics should emit this at warning severity.
    unicode_warning: ?Diagnostic = null,
    /// Source-view audit of physical frontmatter key lines in author order.
    /// Only `key_events[0..key_event_count]` is defined. The parser is still
    /// fail-fast; lines after the first hard diagnostic are not represented.
    key_events: [page_mod.max_frontmatter_fields + 1]FrontmatterKeyEvent = undefined,
    key_event_count: usize = 0,

    pub fn keyEventsSlice(self: *const ParsedDocument) []const FrontmatterKeyEvent {
        return self.key_events[0..self.key_event_count];
    }
};

pub const ParseResult = struct {
    doc: ParsedDocument = .{},
    /// Set on failure. Tests must assert `diagnostic.?.category`.
    diagnostic: ?Diagnostic = null,

    pub fn isOk(self: ParseResult) bool {
        return self.diagnostic == null;
    }

    pub fn category(self: ParseResult) ?Category {
        if (self.diagnostic) |d| return d.category;
        return null;
    }
};

// ---------------------------------------------------------------------------
// Line helpers (iterative)
// ---------------------------------------------------------------------------

fn trimAscii(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t");
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// Read one physical line from `source` starting at `start`.
/// Returns `(content_without_trailing_CR, next_offset, saw_newline)`.
///
/// Trailing `\r` is stripped only for a real CRLF pair (line ended in `\n`).
/// An isolated CR at EOF is **not** a line break and is left on the line.
fn readPhysicalLine(source: []const u8, start: usize) struct { []const u8, usize, bool } {
    var end = start;
    while (end < source.len and source[end] != '\n') : (end += 1) {}
    var line = source[start..end];
    if (end < source.len and source[end] == '\n') {
        if (line.len > 0 and line[line.len - 1] == '\r') {
            line = line[0 .. line.len - 1];
        }
        return .{ line, end + 1, true };
    }
    return .{ line, end, false };
}

fn keyColumnInLine(line: []const u8, key: []const u8) u32 {
    if (std.mem.indexOf(u8, line, key)) |idx| {
        return @intCast(idx + 1);
    }
    return 1;
}

fn fail(category: Category, line: u32, column: u32, message: []const u8) ParseResult {
    return .{
        .diagnostic = .{
            .category = category,
            .line = line,
            .column = column,
            .message = message,
        },
    };
}

/// Hard-stop diagnostic carrying a concrete author-facing fix (issue #1021
/// remediation audit). Callers still fall back to a generic remediation when
/// `remediation` is empty.
fn failRem(category: Category, line: u32, column: u32, message: []const u8, remediation: []const u8) ParseResult {
    var r = fail(category, line, column, message);
    r.diagnostic.?.remediation = remediation;
    return r;
}

fn normalizedFrontmatterKey(key: []const u8) ?[]const u8 {
    if (page_mod.isServingsKey(key)) return "servings";
    const canonical = [_][]const u8{
        "id", "title", "parent", "status", "tags", "relations", "published_at", "summary",
    };
    for (canonical) |name| {
        if (std.mem.eql(u8, key, name)) return key;
    }
    return null;
}

fn recordKeyEvent(doc: *ParsedDocument, key: ?[]const u8, line: u32, column: u32, status: FrontmatterKeyStatus) void {
    if (doc.key_event_count >= doc.key_events.len) return;
    const normalized: ?[]const u8 = if (key) |k| normalizedFrontmatterKey(k) else null;
    doc.key_events[doc.key_event_count] = .{
        .key = key,
        .normalized_key = normalized,
        .recognized = normalized != null,
        .status = status,
        .line = line,
        .column = column,
    };
    doc.key_event_count += 1;
}

fn markMalformedAt(doc: *ParsedDocument, line: u32, column: u32) void {
    for (doc.key_events[0..doc.key_event_count]) |*event| {
        if (event.line == line and event.column == column and event.status == .accepted) {
            event.status = .malformed;
        }
    }
}

fn markUnknownAt(doc: *ParsedDocument, line: u32, column: u32) void {
    for (doc.key_events[0..doc.key_event_count]) |*event| {
        if (event.line == line and event.column == column) event.status = .unknown;
    }
}

fn markNormalizedKeyMalformed(doc: *ParsedDocument, normalized_key: []const u8) void {
    for (doc.key_events[0..doc.key_event_count]) |*event| {
        if (event.normalized_key) |name| {
            if (std.mem.eql(u8, name, normalized_key)) event.status = .malformed;
        }
    }
}

/// Failure result preserving the partial document and key audit collected
/// before the parser's fail-fast boundary. `line`/`column` locate the diagnostic;
/// an already-audited accepted key at exactly that locus caused the failure and
/// is reclassified malformed unless the caller first marked it unknown.
fn failDoc(doc: *const ParsedDocument, category: Category, line: u32, column: u32, message: []const u8, remediation: []const u8) ParseResult {
    var partial = doc.*;
    markMalformedAt(&partial, line, column);
    var r = failRem(category, line, column, message, remediation);
    r.doc = partial;
    return r;
}

fn utf8BomAtStart(source: []const u8) bool {
    return source.len >= 3 and source[0] == 0xEF and source[1] == 0xBB and source[2] == 0xBF;
}

// ---------------------------------------------------------------------------
// Scalar / tags value parsing (bounded — not YAML)
// ---------------------------------------------------------------------------

const ScalarError = error{
    EmptyValue,
    SingleQuote,
    BadQuote,
    BlockScalar,
    FlowCollection,
    AnchorAlias,
};

/// Parse a one-line scalar. Returned slice is into `raw` (hence into source).
fn parseScalarValue(raw: []const u8) ScalarError![]const u8 {
    const v = trimAscii(raw);
    if (v.len == 0) return error.EmptyValue;

    if (v[0] == '|' or v[0] == '>') return error.BlockScalar;
    if (v[0] == '[' or v[0] == '{') return error.FlowCollection;
    if (v[0] == '&' or v[0] == '*') return error.AnchorAlias;
    if (v[0] == '\'') return error.SingleQuote;

    if (v[0] == '"') {
        if (v.len < 2 or v[v.len - 1] != '"') return error.BadQuote;
        const inner = v[1 .. v.len - 1];
        // No escape sequences; embedded raw `"` is illegal.
        if (std.mem.indexOfScalar(u8, inner, '"') != null) return error.BadQuote;
        if (inner.len == 0) return error.EmptyValue;
        return inner;
    }

    return v;
}

const TagsError = error{
    BadTags,
    TooManyTags,
    TagTooLong,
};

const RelationsError = error{
    BadRelations,
    TooManyRelations,
    DuplicateRelation,
    UnknownKind,
    InvalidTarget,
};

fn parseRelationsList(raw: []const u8, out: *[page_mod.max_relation_count]page_mod.SemanticRelation) RelationsError!usize {
    const value = trimAscii(raw);
    if (value.len < 2 or value[0] != '[' or value[value.len - 1] != ']') return error.BadRelations;
    const inner = trimAscii(value[1 .. value.len - 1]);
    if (inner.len == 0) return 0;

    var count: usize = 0;
    var cursor: usize = 0;
    while (cursor < inner.len) {
        while (cursor < inner.len and isSpace(inner[cursor])) : (cursor += 1) {}
        const start = cursor;
        while (cursor < inner.len and inner[cursor] != ',') : (cursor += 1) {}
        const entry = trimAscii(inner[start..cursor]);
        const equals = std.mem.indexOfScalar(u8, entry, '=') orelse return error.BadRelations;
        if (equals == 0 or equals + 1 >= entry.len or std.mem.indexOfScalar(u8, entry[equals + 1 ..], '=') != null) return error.BadRelations;
        const kind_text = trimAscii(entry[0..equals]);
        const target = trimAscii(entry[equals + 1 ..]);
        const kind = page_mod.RelationKind.parse(kind_text) orelse return error.UnknownKind;
        if (!identity.validateEntityId(target)) return error.InvalidTarget;
        if (count >= page_mod.max_relation_count) return error.TooManyRelations;
        for (out[0..count]) |existing| {
            if (existing.kind.eql(kind) and std.mem.eql(u8, existing.target, target)) return error.DuplicateRelation;
        }
        out[count] = .{ .kind = kind, .target = target };
        count += 1;
        if (cursor == inner.len) break;
        cursor += 1;
        while (cursor < inner.len and isSpace(inner[cursor])) : (cursor += 1) {}
        // A comma separates two entries; it cannot terminate the list.
        if (cursor == inner.len) return error.BadRelations;
    }
    return count;
}

/// Parse `tags: [a, b, "c"]` only. Tag slices are into `raw` / source.
fn parseTagsList(raw: []const u8, out: *[max_tag_count][]const u8) TagsError!usize {
    const v = trimAscii(raw);
    if (v.len < 2 or v[0] != '[' or v[v.len - 1] != ']') return error.BadTags;
    const inner = trimAscii(v[1 .. v.len - 1]);
    if (inner.len == 0) return 0;

    var count: usize = 0;
    var i: usize = 0;
    while (i < inner.len) {
        while (i < inner.len and isSpace(inner[i])) : (i += 1) {}
        if (i >= inner.len) break;

        var token: []const u8 = undefined;
        if (inner[i] == '"') {
            const start = i;
            i += 1;
            while (i < inner.len and inner[i] != '"') : (i += 1) {}
            if (i >= inner.len) return error.BadTags;
            i += 1;
            token = inner[start..i];
        } else if (inner[i] == '\'') {
            return error.BadTags;
        } else {
            const start = i;
            while (i < inner.len and inner[i] != ',' and !isSpace(inner[i])) : (i += 1) {}
            token = inner[start..i];
        }

        const parsed = parseScalarValue(token) catch return error.BadTags;
        if (parsed.len > max_tag_bytes) return error.TagTooLong;
        if (count >= max_tag_count) return error.TooManyTags;
        out[count] = parsed;
        count += 1;

        while (i < inner.len and isSpace(inner[i])) : (i += 1) {}
        if (i >= inner.len) break;
        if (inner[i] != ',') return error.BadTags;
        i += 1;
        while (i < inner.len and isSpace(inner[i])) : (i += 1) {}
        // A comma separates two tag items; it cannot terminate the list.
        if (i >= inner.len) return error.BadTags;
    }
    return count;
}

// ---------------------------------------------------------------------------
// Public entry
// ---------------------------------------------------------------------------

/// Parse `source` as optional frontmatter + body.
///
/// All returned string slices are views into `source`. No allocator is used.
/// Fail-fast: the first diagnostic is returned; field storage is left partial.
pub fn parse(source: []const u8) ParseResult {
    var doc: ParsedDocument = .{
        .body = source,
        .body_offset = 0,
    };

    // --- bounds / encoding gate -------------------------------------------
    if (source.len > max_source_bytes) {
        return failDoc(&doc, .EFRONTMATTER, 1, 1, "source exceeds maximum accepted size", "Reduce the file below the maximum source size");
    }
    if (utf8BomAtStart(source)) {
        return failDoc(&doc, .EINVALIDUTF8, 1, 1, "UTF-8 BOM is not allowed", "Remove the byte-order mark and save the file as UTF-8");
    }
    if (source.len > 0 and !std.unicode.utf8ValidateSlice(source)) {
        return failDoc(&doc, .EINVALIDUTF8, 1, 1, "source is not valid UTF-8", "Re-encode the file as UTF-8");
    }

    // Well-formed UTF-8 is not the same as reviewable UTF-8. Invisible code
    // points reach every downstream consumer intact, so they are refused here
    // rather than in an escaper that cannot see them (see unicode_policy.zig).
    const unicode = unicode_policy.summarize(source);
    if (unicode.rejection) |finding| {
        const at = unicode_policy.locate(source, finding.offset);
        return .{ .doc = doc, .diagnostic = .{
            .category = .EUNICODE,
            .remediation = finding.reason.remediation(),
            .line = at.line,
            .column = at.column,
            .message = finding.reason.message(),
        } };
    }
    if (unicode.warning) |finding| {
        const at = unicode_policy.locate(source, finding.offset);
        doc.unicode_warning = .{
            .category = .EUNICODE,
            .remediation = finding.reason.remediation(),
            .line = at.line,
            .column = at.column,
            .message = finding.reason.message(),
        };
    }

    // --- optional frontmatter ---------------------------------------------
    if (source.len == 0) {
        return .{ .doc = doc };
    }

    const first = readPhysicalLine(source, 0);
    if (!std.mem.eql(u8, first[0], "---")) {
        // No opening fence at column zero → entire file is body.
        return .{ .doc = doc };
    }

    // Opening fence present. A file that is only `---` (no newline) is unclosed.
    if (!first[2]) {
        return failDoc(&doc, .EFRONTMATTER, 1, 1, "unclosed frontmatter: missing closing ---", "Add a closing --- line after the last field");
    }

    doc.has_frontmatter = true;
    const fm_content_start = first[1];

    // Find closing fence: a complete line that is exactly `---` at column zero.
    var close_line_start: ?usize = null;
    var close_after: usize = 0;
    var scan = fm_content_start;
    while (scan <= source.len) {
        if (scan >= source.len) break;
        const pl = readPhysicalLine(source, scan);
        if (std.mem.eql(u8, pl[0], "---")) {
            // A complete line is newline-terminated, matching the opening
            // fence and the "---\r"-at-EOF rule (#852): a final `---` with
            // no trailing newline is unclosed frontmatter, not a close.
            if (!pl[2]) break;
            close_line_start = scan;
            close_after = pl[1]; // byte after the closing fence's newline
            break;
        }
        if (!pl[2]) break; // last line without newline — cannot be a close fence line with body after
        scan = pl[1];
    }

    if (close_line_start == null) {
        return failDoc(&doc, .EFRONTMATTER, 1, 1, "unclosed frontmatter: missing closing ---", "Add a closing --- line after the last field");
    }

    const fm_block = source[fm_content_start..close_line_start.?];
    if (fm_block.len > max_frontmatter_bytes) {
        return failDoc(&doc, .EFRONTMATTER, 1, 1, "frontmatter exceeds maximum size", "Reduce the frontmatter block below the maximum size");
    }

    // Body is everything after the closing fence line (including its newline).
    doc.body_offset = close_after;
    doc.body = source[close_after..];

    // --- field lines ------------------------------------------------------
    var saw_id = false;
    var saw_title = false;
    var saw_parent = false;
    var saw_status = false;
    var saw_published_at = false;
    var saw_summary = false;
    var saw_servings = false;
    var saw_tags = false;
    var saw_relations = false;
    var field_count: usize = 0;

    var line_no: u32 = 2; // first field line is after opening ---
    var fline_start: usize = 0;
    while (fline_start <= fm_block.len) {
        if (fline_start >= fm_block.len) break;
        const pl = readPhysicalLine(fm_block, fline_start);
        const raw_line = pl[0];

        if (trimAscii(raw_line).len == 0) {
            line_no += 1;
            if (!pl[2]) break;
            fline_start = pl[1];
            continue;
        }

        // Nested mapping / indent form.
        if (raw_line[0] == ' ' or raw_line[0] == '\t') {
            recordKeyEvent(&doc, null, line_no, 1, .malformed);
            return failDoc(&doc, .EFRONTMATTER, line_no, 1, "indented frontmatter lines are not supported (no nested mappings)", "Write each field as a top-level key: value line with no leading indent");
        }

        // YAML sequence item form.
        if (raw_line.len >= 2 and raw_line[0] == '-' and (raw_line[1] == ' ' or raw_line[1] == '\t')) {
            recordKeyEvent(&doc, null, line_no, 1, .malformed);
            return failDoc(&doc, .EFRONTMATTER, line_no, 1, "YAML sequences are not supported in frontmatter", "Write list values inline, e.g. tags: [a, b]");
        }

        // Anchors / aliases as whole-line forms.
        if (raw_line[0] == '&' or raw_line[0] == '*') {
            recordKeyEvent(&doc, null, line_no, 1, .malformed);
            return failDoc(&doc, .EFRONTMATTER, line_no, 1, "YAML anchors and aliases are not supported", "Write a literal value; anchors and aliases are not supported");
        }

        const colon = std.mem.indexOfScalar(u8, raw_line, ':') orelse {
            recordKeyEvent(&doc, null, line_no, 1, .malformed);
            return failDoc(&doc, .EFRONTMATTER, line_no, 1, "malformed frontmatter line (expected key: value)", "Write the line as key: value");
        };

        const key = trimAscii(raw_line[0..colon]);
        const raw_val = raw_line[colon + 1 ..];
        const col = keyColumnInLine(raw_line, key);

        if (key.len == 0) {
            recordKeyEvent(&doc, null, line_no, 1, .malformed);
            return failDoc(&doc, .EFRONTMATTER, line_no, 1, "empty frontmatter key", "Name the field before the colon");
        }

        recordKeyEvent(&doc, key, line_no, col, .accepted);

        field_count += 1;
        if (field_count > max_frontmatter_fields) {
            return failDoc(&doc, .EFRONTMATTER, line_no, col, "frontmatter exceeds maximum field count", "Reduce the number of frontmatter fields");
        }

        // `tags` is the only deliberately supported non-scalar form.
        if (std.mem.eql(u8, key, "tags")) {
            if (saw_tags) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "duplicate frontmatter key \"tags\"", "Keep each frontmatter key at most once");
            }
            saw_tags = true;
            const n = parseTagsList(raw_val, &doc.meta.tags) catch |err| {
                return switch (err) {
                    error.TooManyTags => failDoc(&doc, .EFRONTMATTER, line_no, col, "tags exceeds maximum tag count", "Reduce the tag list"),
                    error.TagTooLong => failDoc(&doc, .EFRONTMATTER, line_no, col, "tag exceeds maximum length", "Shorten the tag"),
                    error.BadTags => failDoc(&doc, .EFRONTMATTER, line_no, col, "tags must be a simple list like [a, b] with plain or double-quoted items", "Use the form tags: [a, b]"),
                };
            };
            doc.meta.tag_count = n;
            line_no += 1;
            if (!pl[2]) break;
            fline_start = pl[1];
            continue;
        }

        if (std.mem.eql(u8, key, "relations")) {
            if (saw_relations) return failDoc(&doc, .EFRONTMATTER, line_no, col, "duplicate frontmatter key \"relations\"", "Keep each frontmatter key at most once");
            saw_relations = true;
            doc.meta.relations_line = line_no;
            doc.meta.relation_count = parseRelationsList(raw_val, &doc.meta.relations) catch |err| return switch (err) {
                error.TooManyRelations => failDoc(&doc, .EFRONTMATTER, line_no, col, "relations exceeds maximum relation count", "Reduce the relation list"),
                error.DuplicateRelation => failDoc(&doc, .EFRONTMATTER, line_no, col, "relations contains a duplicate tuple", "Keep each kind=target pair only once"),
                error.UnknownKind => failDoc(&doc, .EFRONTMATTER, line_no, col, "relations contains an unknown relation kind", "Use a declared relation kind such as supersedes or depends_on"),
                error.InvalidTarget => failDoc(&doc, .EINVALIDPATH, line_no, col, "relation target is not a valid entity id", "Use a canonical entity id as the relation target"),
                error.BadRelations => failDoc(&doc, .EFRONTMATTER, line_no, col, "relations must be a list like [supersedes=guides/old]", "Use the form relations: [kind=target, ...]"),
            };
            line_no += 1;
            if (!pl[2]) break;
            fline_start = pl[1];
            continue;
        }

        const value = parseScalarValue(raw_val) catch |err| {
            return switch (err) {
                error.EmptyValue => failDoc(&doc, .EFRONTMATTER, line_no, col, "frontmatter value must be a non-empty plain or double-quoted string", "Give the field a non-empty plain or double-quoted value"),
                error.SingleQuote => failDoc(&doc, .EFRONTMATTER, line_no, col, "single-quoted values are not supported; use plain text or double quotes", "Use a plain or double-quoted value"),
                error.BadQuote => failDoc(&doc, .EFRONTMATTER, line_no, col, "malformed double-quoted string (no escapes; no embedded raw quotes)", "Close the double quote and remove embedded raw quotes"),
                error.BlockScalar => failDoc(&doc, .EFRONTMATTER, line_no, col, "YAML block scalars (| and >) are not supported", "Use a single-line value"),
                error.FlowCollection => failDoc(&doc, .EFRONTMATTER, line_no, col, "YAML flow sequences/mappings ([ ] { }) are not supported on this key", "Use a single-line value; only tags and relations accept lists"),
                error.AnchorAlias => failDoc(&doc, .EFRONTMATTER, line_no, col, "YAML anchors and aliases are not supported", "Write a literal value; anchors and aliases are not supported"),
            };
        };

        if (std.mem.eql(u8, key, "title")) {
            if (saw_title) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "duplicate frontmatter key \"title\"", "Keep each frontmatter key at most once");
            }
            saw_title = true;
            if (value.len > max_title_bytes) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "title exceeds maximum length", "Shorten the title");
            }
            doc.meta.title = value;
        } else if (std.mem.eql(u8, key, "id")) {
            if (saw_id) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "duplicate frontmatter key \"id\"", "Keep each frontmatter key at most once");
            }
            saw_id = true;
            if (value.len > max_entity_id_bytes) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "id exceeds maximum length", "Shorten the id");
            }
            if (!identity.validateEntityId(value)) {
                return failDoc(&doc, .EINVALIDPATH, line_no, col, "id is not a valid canonical entity id", "Use a canonical entity id (relative /-separated segments, no '..' or spaces)");
            }
            doc.meta.id = value;
        } else if (std.mem.eql(u8, key, "parent")) {
            if (saw_parent) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "duplicate frontmatter key \"parent\"", "Keep each frontmatter key at most once");
            }
            saw_parent = true;
            if (value.len > max_entity_id_bytes) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "parent exceeds maximum length", "Shorten the parent id");
            }
            if (!identity.validateEntityId(value)) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "parent is not a valid canonical entity id", "Use a canonical entity id for parent");
            }
            doc.meta.parent = value;
            doc.meta.parent_line = line_no;
        } else if (std.mem.eql(u8, key, "status")) {
            if (saw_status) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "duplicate frontmatter key \"status\"", "Keep each frontmatter key at most once");
            }
            saw_status = true;
            if (Status.parse(value)) |st| {
                doc.meta.status = st;
            } else {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "status must be draft, published, or archived", "Use draft, published, or archived");
            }
        } else if (std.mem.eql(u8, key, "published_at")) {
            if (saw_published_at) return failDoc(&doc, .EFRONTMATTER, line_no, col, "duplicate frontmatter key \"published_at\"", "Keep each frontmatter key at most once");
            saw_published_at = true;
            _ = rss_date.parse(value) catch return failDoc(&doc, .EFRONTMATTER, line_no, col, "published_at must be exactly YYYY-MM-DDTHH:MM:SSZ with a valid UTC calendar date", "Use the exact form YYYY-MM-DDTHH:MM:SSZ");
            doc.meta.published_at = value;
        } else if (std.mem.eql(u8, key, "summary")) {
            if (saw_summary) return failDoc(&doc, .EFRONTMATTER, line_no, col, "duplicate frontmatter key \"summary\"", "Keep each frontmatter key at most once");
            saw_summary = true;
            if (value.len > max_summary_bytes) return failDoc(&doc, .EFRONTMATTER, line_no, col, "summary exceeds maximum length", "Shorten the summary");
            doc.meta.summary = value;
        } else if (page_mod.isServingsKey(key)) {
            if (saw_servings) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "duplicate servings field (servings, serves, and yield are the same key)", "Keep only one of servings, serves, or yield");
            }
            saw_servings = true;
            if (value.len > page_mod.max_servings_bytes) {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "servings exceeds maximum length", "Shorten the servings value");
            }
            const count = page_mod.parseServingsValue(value) catch {
                return failDoc(&doc, .EFRONTMATTER, line_no, col, "servings must be a positive integer, optionally followed by a space and units", "Use a positive integer, optionally followed by units, like servings: 4");
            };
            doc.meta.servings = .{ .count = count, .authored = value };
        } else {
            // Closed key set — including legacy parentEntry / parent_entry.
            markUnknownAt(&doc, line_no, col);
            return failDoc(&doc, .EFRONTMATTER, line_no, col, "unsupported frontmatter key", "Use only the supported keys: id, title, parent, status, tags, relations, published_at, summary, servings");
        }

        line_no += 1;
        if (!pl[2]) break;
        fline_start = pl[1];
    }

    if (doc.meta.published_at != null and doc.meta.summary == null) {
        markNormalizedKeyMalformed(&doc, "published_at");
        return failDoc(&doc, .EFRONTMATTER, line_no, 1, "published_at requires a non-empty summary", "Add a summary field or remove published_at");
    }

    return .{ .doc = doc };
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "parse: key audit preserves accepted prefix and unknown key at fail-fast boundary" {
    const src = "---\nid: custom/bad\nyield: 15 cups worth\nmystery: yes\nstatus: draft\n---\n# Bad\n";
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    const events = r.doc.keyEventsSlice();
    try std.testing.expectEqual(@as(usize, 3), events.len);
    try std.testing.expectEqualStrings("id", events[0].key.?);
    try std.testing.expectEqualStrings("id", events[0].normalized_key.?);
    try std.testing.expectEqual(FrontmatterKeyStatus.accepted, events[0].status);
    try std.testing.expectEqualStrings("yield", events[1].key.?);
    try std.testing.expectEqualStrings("servings", events[1].normalized_key.?);
    try std.testing.expectEqual(FrontmatterKeyStatus.accepted, events[1].status);
    try std.testing.expectEqualStrings("mystery", events[2].key.?);
    try std.testing.expect(events[2].normalized_key == null);
    try std.testing.expect(!events[2].recognized);
    try std.testing.expectEqual(FrontmatterKeyStatus.unknown, events[2].status);
    try std.testing.expectEqualStrings("custom/bad", r.doc.meta.id.?);
    try std.testing.expectEqual(@as(u32, 15), r.doc.meta.servings.?.count);
}

test "parse: key audit marks malformed recognized values" {
    const src = "---\ntitle: ok\nstatus: bogus\n---\n# Bad\n";
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    const events = r.doc.keyEventsSlice();
    try std.testing.expectEqual(@as(usize, 2), events.len);
    try std.testing.expectEqual(FrontmatterKeyStatus.accepted, events[0].status);
    try std.testing.expectEqual(FrontmatterKeyStatus.malformed, events[1].status);
    try std.testing.expectEqualStrings("status", events[1].normalized_key.?);
}

test "parse: valid no-frontmatter document" {
    const src = "# Just a page\n\nHello.\n";
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expect(!r.doc.has_frontmatter);
    try std.testing.expectEqual(@as(usize, 0), r.doc.body_offset);
    try std.testing.expectEqualStrings(src, r.doc.body);
    try std.testing.expect(r.doc.meta.title == null);
    try std.testing.expect(r.doc.meta.id == null);
    try std.testing.expect(r.doc.meta.parent == null);
    try std.testing.expect(r.doc.meta.status == null);
    try std.testing.expectEqual(@as(usize, 0), r.doc.meta.tag_count);
}

test "parse: empty file is valid no-frontmatter" {
    const r = parse("");
    try std.testing.expect(r.isOk());
    try std.testing.expect(!r.doc.has_frontmatter);
    try std.testing.expectEqualStrings("", r.doc.body);
    try std.testing.expect(r.doc.meta.title == null);
}

test "parse: valid frontmatter document" {
    const src =
        \\---
        \\id: guides/intro
        \\title: Introduction
        \\parent: home
        \\status: published
        \\tags: [guide, intro]
        \\---
        \\
        \\# Body starts here
        \\
    ;
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expect(r.doc.has_frontmatter);
    try std.testing.expectEqualStrings("guides/intro", r.doc.meta.id.?);
    try std.testing.expectEqualStrings("Introduction", r.doc.meta.title.?);
    try std.testing.expectEqualStrings("home", r.doc.meta.parent.?);
    try std.testing.expect(r.doc.meta.status.? == .published);
    try std.testing.expectEqual(@as(usize, 2), r.doc.meta.tag_count);
    try std.testing.expectEqualStrings("guide", r.doc.meta.tagsSlice()[0]);
    try std.testing.expectEqualStrings("intro", r.doc.meta.tagsSlice()[1]);
    try std.testing.expect(std.mem.startsWith(u8, r.doc.body, "\n# Body starts here"));
    // Views point into source.
    try std.testing.expect(@intFromPtr(r.doc.meta.title.?.ptr) >= @intFromPtr(src.ptr));
    try std.testing.expect(@intFromPtr(r.doc.body.ptr) >= @intFromPtr(src.ptr));
}

test "parse: RSS metadata is strict and requires summary" {
    const valid = parse(
        "---\npublished_at: 2026-07-28T14:30:00Z\nsummary: A concise update.\n---\n",
    );
    try std.testing.expect(valid.isOk());
    try std.testing.expectEqualStrings("2026-07-28T14:30:00Z", valid.doc.meta.published_at.?);
    try std.testing.expectEqualStrings("A concise update.", valid.doc.meta.summary.?);

    const missing_summary = parse("---\npublished_at: 2026-07-28T14:30:00Z\n---\n");
    try std.testing.expect(!missing_summary.isOk());
    try std.testing.expectEqual(Category.EFRONTMATTER, missing_summary.category().?);

    const summary_only = parse("---\nsummary: Retained for later.\n---\n");
    try std.testing.expect(summary_only.isOk());
    try std.testing.expectEqualStrings("Retained for later.", summary_only.doc.meta.summary.?);

    const invalid = [_][]const u8{
        "2026-02-29T14:30:00Z", "2026-07-28t14:30:00Z", "2026-07-28T14:30:00+00:00",
    };
    for (invalid) |timestamp| {
        const source = try std.fmt.allocPrint(std.testing.allocator, "---\npublished_at: {s}\nsummary: S\n---\n", .{timestamp});
        defer std.testing.allocator.free(source);
        const result = parse(source);
        try std.testing.expect(!result.isOk());
    }
}

test "parse: RSS summary is bounded and duplicate-safe" {
    var oversized: [max_summary_bytes + 1]u8 = undefined;
    @memset(&oversized, 'x');
    const source = try std.fmt.allocPrint(std.testing.allocator, "---\nsummary: {s}\n---\n", .{oversized});
    defer std.testing.allocator.free(source);
    try std.testing.expect(!parse(source).isOk());
    const duplicate = parse("---\nsummary: One\nsummary: Two\n---\n");
    try std.testing.expect(!duplicate.isOk());
}

test "parse: bounded semantic relations" {
    const src =
        \\---
        \\title: Cache v2
        \\relations: [supersedes=guides/cache-v1, depends_on=reference/cache-manifest]
        \\---
        \\body
        \\
    ;
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqual(@as(usize, 2), r.doc.meta.relation_count);
    try std.testing.expectEqualStrings("supersedes", r.doc.meta.relationsSlice()[0].kind.name());
    try std.testing.expectEqualStrings("guides/cache-v1", r.doc.meta.relationsSlice()[0].target);
    try std.testing.expectEqualStrings("depends_on", r.doc.meta.relationsSlice()[1].kind.name());
}

test "parse: parent and relations field loci are captured (#1021)" {
    const src =
        \\---
        \\title: Locus
        \\parent: home
        \\relations: [supersedes=guides/old]
        \\---
        \\body
        \\
    ;
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqual(@as(?u32, 3), r.doc.meta.parent_line);
    try std.testing.expectEqual(@as(?u32, 4), r.doc.meta.relations_line);

    const bare = parse("# no frontmatter\n");
    try std.testing.expect(bare.isOk());
    try std.testing.expect(bare.doc.meta.parent_line == null);
    try std.testing.expect(bare.doc.meta.relations_line == null);
}

test "parse: frontmatter diagnostics carry concrete remediation (#1021)" {
    const cases = [_]struct {
        src: []const u8,
        category: Category,
        remediation: []const u8,
    }{
        .{
            .src = "---\ncategory: unknown\n---\n# Bad\n",
            .category = .EFRONTMATTER,
            .remediation = "Use only the supported keys: id, title, parent, status, tags, relations, published_at, summary, servings",
        },
        .{
            .src = "---\nparent: !!bad id!!\n---\n",
            .category = .EFRONTMATTER,
            .remediation = "Use a canonical entity id for parent",
        },
        .{
            .src = "---\npublished_at: 2026-07-28T14:30:00Z\n---\n",
            .category = .EFRONTMATTER,
            .remediation = "Add a summary field or remove published_at",
        },
        .{
            .src = "---\ntitle: A\n",
            .category = .EFRONTMATTER,
            .remediation = "Add a closing --- line after the last field",
        },
    };
    for (cases) |c| {
        const r = parse(c.src);
        try std.testing.expect(!r.isOk());
        const d = r.diagnostic.?;
        try std.testing.expectEqual(c.category, d.category);
        try std.testing.expectEqualStrings(c.remediation, d.remediation);
    }

    const bom = parse("\xef\xbb\xbf# hi\n");
    try std.testing.expect(!bom.isOk());
    try std.testing.expectEqual(Category.EINVALIDUTF8, bom.diagnostic.?.category);
    try std.testing.expectEqualStrings("Remove the byte-order mark and save the file as UTF-8", bom.diagnostic.?.remediation);
}

test "parse: semantic relation malformed, unknown, duplicate, and invalid target" {
    const cases = [_][]const u8{
        "---\nrelations: [supersedes]\n---\n",
        "---\nrelations: [Unknown=guides/old]\n---\n",
        "---\nrelations: [unknown-kind=guides/old]\n---\n",
        "---\nrelations: [supersedes=guides/old, supersedes=guides/old]\n---\n",
        "---\nrelations: [supersedes=../old]\n---\n",
        "---\nrelations: [supersedes=guides/old,]\n---\n",
        "---\nrelations: [supersedes=guides/old, \t]\n---\n",
    };
    for (cases, 0..) |source, i| {
        const r = parse(source);
        try std.testing.expect(!r.isOk());
        try std.testing.expectEqual(if (i == 4) Category.EINVALIDPATH else Category.EFRONTMATTER, r.category().?);
    }
}

test "parse: constrained open relation kinds round-trip" {
    const r = parse("---\nrelations: [verified_by=guides/old, references_v2=guides/new]\n---\n");
    try std.testing.expect(r.isOk());
    try std.testing.expectEqualStrings("verified_by", r.doc.meta.relationsSlice()[0].kind.name());
    try std.testing.expectEqualStrings("references_v2", r.doc.meta.relationsSlice()[1].kind.name());
}

// Canonical author-facing parent key on the product IR/RAG parse path.
test "parse: canonical parent is accepted" {
    const src =
        \\---
        \\title: Child
        \\parent: guides/intro
        \\---
        \\body
        \\
    ;
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqualStrings("guides/intro", r.doc.meta.parent.?);
}

test "parse: CRLF input" {
    const src = "---\r\ntitle: CRLF Title\r\nstatus: draft\r\n---\r\n# Body\r\n";
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqualStrings("CRLF Title", r.doc.meta.title.?);
    try std.testing.expect(r.doc.meta.status.? == .draft);
    try std.testing.expectEqualStrings("# Body\r\n", r.doc.body);
}

fn expectDiagnosticWithMessage(result: ParseResult, expected: Category) !void {
    try std.testing.expect(!result.isOk());
    try std.testing.expectEqual(expected, result.category().?);
    try std.testing.expect(std.mem.trim(u8, result.diagnostic.?.message, " \t").len > 0);
}

test "parse: EFRONTMATTER diagnostics retain category and non-empty detail" {
    const static_sources = [_][]const u8{
        "---\ntitle: X\n",
        "---\ntitle: First\ntitle: Second\n---\n",
        "---\ntitle: X\ncategory: docs\n---\n",
        "---\ntags: not-a-list\n---\n",
    };
    for (static_sources) |source| {
        try expectDiagnosticWithMessage(parse(source), .EFRONTMATTER);
    }

    const gpa = std.testing.allocator;
    const overlong_cases = [_]struct {
        prefix: []const u8,
        fill: u8,
        count: usize,
        suffix: []const u8,
    }{
        .{ .prefix = "---\ntitle: ", .fill = 'X', .count = max_title_bytes + 1, .suffix = "\n---\n" },
        .{ .prefix = "---\n", .fill = 'x', .count = max_frontmatter_bytes + 1, .suffix = "\n---\n" },
        .{ .prefix = "---\ntags: [", .fill = 't', .count = max_tag_bytes + 1, .suffix = "]\n---\n" },
    };
    for (overlong_cases) |case| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(gpa);
        try source.appendSlice(gpa, case.prefix);
        try source.appendNTimes(gpa, case.fill, case.count);
        try source.appendSlice(gpa, case.suffix);
        try expectDiagnosticWithMessage(parse(source.items), .EFRONTMATTER);
    }

    const oversized_source = try gpa.alloc(u8, max_source_bytes + 1);
    defer gpa.free(oversized_source);
    @memset(oversized_source, 'a');
    try expectDiagnosticWithMessage(parse(oversized_source), .EFRONTMATTER);
}

test "parse: bare --- at EOF does not close frontmatter (#852)" {
    // The closing fence must be a complete (newline-terminated) line, like
    // the opening fence and the isolated-CR rule: "---" as the last line
    // with no trailing newline is unclosed frontmatter.
    const src = "---\ntitle: EOF bare close\n---";
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: bare CR at EOF does not close frontmatter" {
    // Isolated CR is not a line break; "---\r" at EOF is not a closing fence.
    const src = "---\ntitle: X\n---\r";
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: BOM rejected as EINVALIDUTF8" {
    const src = "\xEF\xBB\xBF---\ntitle: X\n---\n";
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EINVALIDUTF8);
}

test "parse: unclosed fence is EFRONTMATTER" {
    const src =
        \\---
        \\title: Unclosed
        \\status: draft
        \\
        \\# Body without closing fence
        \\
    ;
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: duplicate key is EFRONTMATTER" {
    const src =
        \\---
        \\title: First Title
        \\title: Second Title
        \\---
        \\
    ;
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: servings aliases collapse to one count" {
    const servings = parse("---\nservings: 2\n---\n");
    try std.testing.expect(servings.isOk());
    try std.testing.expectEqual(@as(u32, 2), servings.doc.meta.servings.?.count);
    try std.testing.expectEqualStrings("2", servings.doc.meta.servings.?.authored);

    const units = parse("---\nyield: 15 cups worth\n---\n");
    try std.testing.expect(units.isOk());
    try std.testing.expectEqual(@as(u32, 15), units.doc.meta.servings.?.count);
    try std.testing.expectEqualStrings("15 cups worth", units.doc.meta.servings.?.authored);

    const serves = parse("---\nserves: 6\n---\n");
    try std.testing.expect(serves.isOk());
    try std.testing.expectEqual(@as(u32, 6), serves.doc.meta.servings.?.count);

    const both = parse("---\nservings: 2\nserves: 4\n---\n");
    try std.testing.expect(!both.isOk());
    try std.testing.expect(both.category().? == .EFRONTMATTER);

    const zero = parse("---\nservings: 0\n---\n");
    try std.testing.expect(!zero.isOk());
    const many = parse("---\nservings: many\n---\n");
    try std.testing.expect(!many.isOk());
    const source = parse("---\nsource: https://example.org/recipe\n---\n");
    try std.testing.expect(!source.isOk());
    try std.testing.expect(source.category().? == .EFRONTMATTER);
}

test "parse: unknown key is EFRONTMATTER" {
    const src =
        \\---
        \\title: X
        \\category: docs
        \\---
        \\
    ;
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

// Product path does not accept legacy author aliases (not mapped to `parent`).
test "parse: legacy parentEntry is unknown key" {
    const src =
        \\---
        \\parentEntry: guides/intro
        \\---
        \\
    ;
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
    try std.testing.expect(r.doc.meta.parent == null);
}

test "parse: legacy parent_entry is unknown key" {
    const src =
        \\---
        \\parent_entry: guides/intro
        \\---
        \\
    ;
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
    try std.testing.expect(r.doc.meta.parent == null);
}

test "parse: nested mapping is EFRONTMATTER" {
    const src =
        \\---
        \\title:
        \\  en: Hello
        \\---
        \\
    ;
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: invalid tags syntax is EFRONTMATTER" {
    const src =
        \\---
        \\tags: not-a-list
        \\---
        \\
    ;
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: tags reject trailing commas" {
    const cases = [_][]const u8{
        "---\ntags: [alpha,]\n---\n",
        "---\ntags: [alpha, \t]\n---\n",
    };
    for (cases) |source| {
        const r = parse(source);
        try std.testing.expect(!r.isOk());
        try std.testing.expectEqual(Category.EFRONTMATTER, r.category().?);
    }
}

test "parse: overlong title is EFRONTMATTER" {
    const gpa = std.testing.allocator;
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(gpa);
    try src.appendSlice(gpa, "---\ntitle: ");
    try src.appendNTimes(gpa, 'X', max_title_bytes + 1);
    try src.appendSlice(gpa, "\n---\n");
    const r = parse(src.items);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: overlong frontmatter block is EFRONTMATTER" {
    // Build: ---\n + (max+1) bytes of padding field content + \n---\n
    // Use a heap buffer; max_frontmatter_bytes is 64 KiB.
    const gpa = std.testing.allocator;
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(gpa);
    try src.appendSlice(gpa, "---\n");
    // One long line of 'x' as a bogus value would fail as unknown key first;
    // pad with a title value that itself is under title limit but bloated
    // via many blank-separated... actually simplest: many short valid lines
    // would hit field count. For block size, use one oversize plain line
    // without a colon so we hit size check before field parse.
    // Size check is on the whole block before field iteration.
    try src.appendNTimes(gpa, 'x', max_frontmatter_bytes + 1);
    try src.appendSlice(gpa, "\n---\n");
    const r = parse(src.items);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: overlong source is EFRONTMATTER" {
    const gpa = std.testing.allocator;
    const n = max_source_bytes + 1;
    const buf = try gpa.alloc(u8, n);
    defer gpa.free(buf);
    @memset(buf, 'a');
    const r = parse(buf);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: invalid UTF-8 is EINVALIDUTF8" {
    const src = "---\ntitle: Bad\n---\n\nbad: \xff more\n";
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EINVALIDUTF8);
}

test "parse: body-start boundary after closing fence" {
    const src = "---\ntitle: T\n---\nBODY";
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqualStrings("BODY", r.doc.body);
    try std.testing.expectEqual(@as(usize, src.len - 4), r.doc.body_offset);
}

test "parse: empty frontmatter yields empty body offset after fences" {
    const src = "---\n---\n# hi\n";
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expect(r.doc.has_frontmatter);
    try std.testing.expectEqualStrings("# hi\n", r.doc.body);
    try std.testing.expect(r.doc.meta.title == null);
}

test "parse: leading space means no frontmatter" {
    const src = " ---\ntitle: X\n---\n";
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expect(!r.doc.has_frontmatter);
    try std.testing.expectEqual(@as(usize, 0), r.doc.body_offset);
    try std.testing.expectEqualStrings(src, r.doc.body);
}

test "parse: invalid path id is EINVALIDPATH" {
    const src =
        \\---
        \\id: ../escape
        \\title: Bad Path Id
        \\---
        \\
    ;
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EINVALIDPATH);
}

test "parse: double-quoted title strips quotes; no escapes" {
    const src = "---\ntitle: \"Hello World\"\n---\n";
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqualStrings("Hello World", r.doc.meta.title.?);
}

test "parse: single-quoted value rejected" {
    const src = "---\ntitle: 'nope'\n---\n";
    const r = parse(src);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: title may contain colons" {
    const src = "---\ntitle: Foo: Bar\n---\n";
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqualStrings("Foo: Bar", r.doc.meta.title.?);
}

test "parse: empty tags list" {
    const src = "---\ntags: []\n---\n";
    const r = parse(src);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqual(@as(usize, 0), r.doc.meta.tag_count);
}

test "parse: tag too long is EFRONTMATTER" {
    const gpa = std.testing.allocator;
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(gpa);
    try src.appendSlice(gpa, "---\ntags: [");
    try src.appendNTimes(gpa, 't', max_tag_bytes + 1);
    try src.appendSlice(gpa, "]\n---\n");
    const r = parse(src.items);
    try std.testing.expect(!r.isOk());
    try std.testing.expect(r.category().? == .EFRONTMATTER);
}

test "parse: accepts title and id at exact length limits" {
    const gpa = std.testing.allocator;
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(gpa);
    try src.appendSlice(gpa, "---\ntitle: ");
    try src.appendNTimes(gpa, 'T', max_title_bytes);
    try src.appendSlice(gpa, "\nid: ");
    try src.appendNTimes(gpa, 'i', max_entity_id_bytes);
    try src.appendSlice(gpa, "\n---\n");
    const r = parse(src.items);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqual(@as(usize, max_title_bytes), r.doc.meta.title.?.len);
    try std.testing.expectEqual(@as(usize, max_entity_id_bytes), r.doc.meta.id.?.len);
}

test "parse: publication scalar and collection boundaries" {
    const gpa = std.testing.allocator;

    const scalar_cases = [_]struct { key: []const u8, limit: usize }{
        .{ .key = "title", .limit = max_title_bytes },
        .{ .key = "summary", .limit = max_summary_bytes },
        .{ .key = "id", .limit = max_entity_id_bytes },
        .{ .key = "parent", .limit = max_entity_id_bytes },
    };
    for (scalar_cases) |case| {
        for ([_]usize{ case.limit - 1, case.limit, case.limit + 1 }) |value_len| {
            const value = try gpa.alloc(u8, value_len);
            defer gpa.free(value);
            @memset(value, 'x');

            const source = try std.fmt.allocPrint(gpa, "---\n{s}: {s}\n---\n", .{ case.key, value });
            defer gpa.free(source);
            const result = parse(source);
            if (value_len <= case.limit) {
                try std.testing.expect(result.isOk());
                const accepted_len = if (std.mem.eql(u8, case.key, "title"))
                    result.doc.meta.title.?.len
                else if (std.mem.eql(u8, case.key, "summary"))
                    result.doc.meta.summary.?.len
                else if (std.mem.eql(u8, case.key, "id"))
                    result.doc.meta.id.?.len
                else
                    result.doc.meta.parent.?.len;
                try std.testing.expectEqual(value_len, accepted_len);
            } else {
                try std.testing.expect(!result.isOk());
                try std.testing.expectEqual(Category.EFRONTMATTER, result.category().?);
            }
        }
    }

    for ([_]usize{ max_tag_bytes - 1, max_tag_bytes, max_tag_bytes + 1 }) |token_len| {
        const token = try gpa.alloc(u8, token_len);
        defer gpa.free(token);
        @memset(token, 't');
        const source = try std.fmt.allocPrint(gpa, "---\ntags: [{s}]\n---\n", .{token});
        defer gpa.free(source);
        const result = parse(source);
        if (token_len <= max_tag_bytes) {
            try std.testing.expect(result.isOk());
            try std.testing.expectEqual(token_len, result.doc.meta.tagsSlice()[0].len);
        } else {
            try std.testing.expect(!result.isOk());
            try std.testing.expectEqual(Category.EFRONTMATTER, result.category().?);
        }
    }

    for ([_]usize{ max_tag_count - 1, max_tag_count, max_tag_count + 1 }) |count| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(gpa);
        try source.appendSlice(gpa, "---\ntags: [");
        for (0..count) |i| {
            if (i != 0) try source.appendSlice(gpa, ", ");
            try source.appendSlice(gpa, "tag");
        }
        try source.appendSlice(gpa, "]\n---\n");
        const result = parse(source.items);
        if (count <= max_tag_count) {
            try std.testing.expect(result.isOk());
            try std.testing.expectEqual(count, result.doc.meta.tag_count);
        } else {
            try std.testing.expect(!result.isOk());
            try std.testing.expectEqual(Category.EFRONTMATTER, result.category().?);
        }
    }

    for ([_]usize{ page_mod.max_relation_count - 1, page_mod.max_relation_count, page_mod.max_relation_count + 1 }) |count| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(gpa);
        try source.appendSlice(gpa, "---\nrelations: [");
        for (0..count) |i| {
            if (i != 0) try source.appendSlice(gpa, ", ");
            const target = try std.fmt.allocPrint(gpa, "rel-target-{d}", .{i});
            defer gpa.free(target);
            try source.appendSlice(gpa, "relates_to=");
            try source.appendSlice(gpa, target);
        }
        try source.appendSlice(gpa, "]\n---\n");
        const result = parse(source.items);
        if (count <= page_mod.max_relation_count) {
            try std.testing.expect(result.isOk());
            try std.testing.expectEqual(count, result.doc.meta.relation_count);
        } else {
            try std.testing.expect(!result.isOk());
            try std.testing.expectEqual(Category.EFRONTMATTER, result.category().?);
        }
    }
}

test "parse: publication source and frontmatter byte boundaries" {
    const gpa = std.testing.allocator;

    for ([_]usize{ max_source_bytes - 1, max_source_bytes, max_source_bytes + 1 }) |source_len| {
        const source = try gpa.alloc(u8, source_len);
        defer gpa.free(source);
        @memset(source, 'a');
        const result = parse(source);
        if (source_len <= max_source_bytes) {
            try std.testing.expect(result.isOk());
            try std.testing.expectEqual(source_len, result.doc.body.len);
        } else {
            try std.testing.expect(!result.isOk());
            try std.testing.expectEqual(Category.EFRONTMATTER, result.category().?);
        }
    }

    const title_line = "title: X\n";
    for ([_]usize{ max_frontmatter_bytes - 1, max_frontmatter_bytes, max_frontmatter_bytes + 1 }) |frontmatter_len| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(gpa);
        try source.appendSlice(gpa, "---\n");
        try source.appendSlice(gpa, title_line);
        try source.appendNTimes(gpa, '\n', frontmatter_len - title_line.len);
        try source.appendSlice(gpa, "---\n");
        const result = parse(source.items);
        if (frontmatter_len <= max_frontmatter_bytes) {
            try std.testing.expect(result.isOk());
            try std.testing.expectEqualStrings("X", result.doc.meta.title.?);
        } else {
            try std.testing.expect(!result.isOk());
            try std.testing.expectEqual(Category.EFRONTMATTER, result.category().?);
        }
    }
}

test "parse: publication Unicode bytes and malformed UTF-8 remain classified" {
    const valid = parse(
        "---\nid: docs/東京\ntitle: Café 東京 🧪\nparent: docs\nsummary: Cafe\u{301}\n---\nNFC café, CJK 東京, and emoji 🧪 remain verbatim.\n",
    );
    try std.testing.expect(valid.isOk());
    try std.testing.expectEqualStrings("docs/東京", valid.doc.meta.id.?);
    try std.testing.expectEqualStrings("Café 東京 🧪", valid.doc.meta.title.?);
    try std.testing.expectEqualStrings("Cafe\u{301}", valid.doc.meta.summary.?);
    try std.testing.expectEqualStrings("NFC café, CJK 東京, and emoji 🧪 remain verbatim.\n", valid.doc.body);

    const unsupported_key = parse("---\ncafé: значение\n---\n");
    try std.testing.expect(!unsupported_key.isOk());
    try std.testing.expectEqual(Category.EFRONTMATTER, unsupported_key.category().?);

    const truncated = parse("---\ntitle: X\n---\ntruncated: \xE2\x82");
    try std.testing.expect(!truncated.isOk());
    try std.testing.expectEqual(Category.EINVALIDUTF8, truncated.category().?);
}

// ---------------------------------------------------------------------------
// Fixture-driven tests (fixtures/ corpus)
// ---------------------------------------------------------------------------

fn readFixture(allocator: std.mem.Allocator, rel: []const u8) ![]u8 {
    const io = std.testing.io;
    var cwd = std.Io.Dir.cwd();
    var file = cwd.openFile(io, rel, .{}) catch |err| {
        std.log.err("open {s}: {s} (run tests with cwd at package root)", .{ rel, @errorName(err) });
        return err;
    };
    defer file.close(io);
    var reader = file.reader(io, &.{});
    return try reader.interface.allocRemaining(allocator, .unlimited);
}

fn expectFixtureCategory(rel: []const u8, expected: Category) !void {
    const gpa = std.testing.allocator;
    const path = try std.fmt.allocPrint(gpa, "fixtures/{s}", .{rel});
    defer gpa.free(path);
    const raw = try readFixture(gpa, path);
    defer gpa.free(raw);
    const r = parse(raw);
    try std.testing.expect(!r.isOk());
    try std.testing.expectEqual(expected, r.category().?);
}

test "fixture: valid empty-no-fm" {
    const gpa = std.testing.allocator;
    const raw = try readFixture(gpa, "fixtures/content/valid/empty-no-fm.md");
    defer gpa.free(raw);
    try std.testing.expectEqual(@as(usize, 0), raw.len);
    const r = parse(raw);
    try std.testing.expect(r.isOk());
    try std.testing.expect(!r.doc.has_frontmatter);
    try std.testing.expectEqual(@as(usize, 0), r.doc.body_offset);
    try std.testing.expect(r.doc.meta.title == null);
    try std.testing.expectEqualStrings(raw, r.doc.body);
}

test "fixture: valid trunk-root" {
    const gpa = std.testing.allocator;
    const raw = try readFixture(gpa, "fixtures/content/valid/trunk-root.md");
    defer gpa.free(raw);
    const r = parse(raw);
    try std.testing.expect(r.isOk());
    try std.testing.expect(r.doc.has_frontmatter);
    try std.testing.expectEqualStrings("home", r.doc.meta.id.?);
    try std.testing.expectEqualStrings("Home Trunk", r.doc.meta.title.?);
    try std.testing.expect(r.doc.meta.parent == null);
    try std.testing.expect(r.doc.meta.status.? == .published);
    try std.testing.expectEqual(@as(usize, 1), r.doc.meta.tag_count);
    try std.testing.expectEqualStrings("home", r.doc.meta.tagsSlice()[0]);
    try std.testing.expect(std.mem.indexOf(u8, r.doc.body, "# Home") != null);
}

test "fixture: valid satellite-child" {
    const gpa = std.testing.allocator;
    const raw = try readFixture(gpa, "fixtures/content/valid/satellite-child.md");
    defer gpa.free(raw);
    const r = parse(raw);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqualStrings("home", r.doc.meta.parent.?);
    try std.testing.expectEqualStrings("Child Satellite", r.doc.meta.title.?);
    try std.testing.expect(r.doc.meta.status.? == .draft);
}

test "fixture: valid nested deep page" {
    const gpa = std.testing.allocator;
    const raw = try readFixture(gpa, "fixtures/content/valid/nested/deep/page.md");
    defer gpa.free(raw);
    const r = parse(raw);
    try std.testing.expect(r.isOk());
    try std.testing.expectEqualStrings("Nested Deep Page", r.doc.meta.title.?);
    try std.testing.expect(r.doc.meta.id == null); // path-derived later
    try std.testing.expect(r.doc.meta.parent == null);
}

test "fixture: invalid duplicate-key → EFRONTMATTER" {
    try expectFixtureCategory("content/invalid/duplicate-key.md", .EFRONTMATTER);
}

test "fixture: invalid unclosed-frontmatter → EFRONTMATTER" {
    try expectFixtureCategory("content/invalid/unclosed-frontmatter.md", .EFRONTMATTER);
}

test "fixture: invalid nested-mapping → EFRONTMATTER" {
    try expectFixtureCategory("content/invalid/nested-mapping.md", .EFRONTMATTER);
}

test "fixture: invalid invalid-utf8 → EINVALIDUTF8" {
    try expectFixtureCategory("content/invalid/invalid-utf8.md", .EINVALIDUTF8);
}

test "fixture: invalid invalid-path-id → EINVALIDPATH" {
    try expectFixtureCategory("content/invalid/invalid-path-id.md", .EINVALIDPATH);
    try expectFixtureCategory("content/invalid/invalid-page-ext-id.md", .EINVALIDPATH);
}

test "fixture: graph-invalid files still parse (not parser errors)" {
    // These fail at graph time; the frontmatter grammar itself is valid.
    const paths = [_][]const u8{
        "fixtures/content/invalid/missing-parent.md",
        "fixtures/content/invalid/self-parent.md",
        "fixtures/content/invalid/cycle/a.md",
        "fixtures/content/invalid/cycle/b.md",
        "fixtures/content/invalid/duplicate-id/a.md",
        "fixtures/content/invalid/duplicate-id/b.md",
        "fixtures/content/valid/multi-level-hierarchy/trunk.md",
        "fixtures/content/valid/multi-level-hierarchy/mid.md",
        "fixtures/content/valid/multi-level-hierarchy/leaf.md",
    };
    const gpa = std.testing.allocator;
    for (paths) |p| {
        const raw = try readFixture(gpa, p);
        defer gpa.free(raw);
        const r = parse(raw);
        try std.testing.expect(r.isOk());
    }
}

test "Category.name matches contract strings" {
    try std.testing.expectEqualStrings("EFRONTMATTER", Category.EFRONTMATTER.name());
    try std.testing.expectEqualStrings("EINVALIDUTF8", Category.EINVALIDUTF8.name());
    try std.testing.expectEqualStrings("EINVALIDPATH", Category.EINVALIDPATH.name());
}
