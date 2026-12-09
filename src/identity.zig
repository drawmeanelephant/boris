//! Centralized canonical identity and path derivation (milestone 4).
//!
//! Pure path logic — no I/O. Callers own allocation of returned strings.
//!
//! **Single derivation entry for entity ids:**
//!
//! ```text
//! canonicalEntityId(allocator, source_path)
//! ```
//!
//! Every product path that turns a content-root-relative source path into a
//! graph key or an output path must go through this module (not ad-hoc string
//! slicing). See docs/contracts/identity-and-paths.md and scanner.md.
//!
//! ## Rules (v0.1)
//!
//! - Entity ids preserve letter case of the source stem.
//! - Separators in logical metadata are always `/`.
//! - Page extensions are **case-sensitive**: `.md` / `.mdx` in the default
//!   input format, `.textile` in the explicit Textile input format, or `.cook`
//!   in the explicit Cooklang input format.
//! - Output paths are built only from validated entity ids (cannot escape).

const std = @import("std");
const unicode_caseless = @import("unicode_caseless.zig");

/// Max UTF-8 **bytes** for entity ids (path-derived and future frontmatter `id`).
pub const max_entity_id_bytes: usize = 255;

pub const PathError = error{
    EmptyPath,
    AbsolutePath,
    IllegalSegment,
    EmptyId,
    /// Path does not end with a recognized page extension.
    UnsupportedExtension,
    /// Derived entity id exceeds `max_entity_id_bytes`.
    IdTooLong,
} || std.mem.Allocator.Error;

/// Content kind derived from the trailing page extension.
pub const InputFormat = enum {
    markdown,
    textile,
    cook,

    pub fn accepts(self: InputFormat, kind: ContentKind) bool {
        return switch (self) {
            .markdown => kind == .md or kind == .mdx,
            .textile => kind == .textile,
            .cook => kind == .cook,
        };
    }
};

pub const ContentKind = enum {
    md,
    mdx,
    textile,
    cook,

    pub fn extension(self: ContentKind) []const u8 {
        return switch (self) {
            .md => ".md",
            .mdx => ".mdx",
            .textile => ".textile",
            .cook => ".cook",
        };
    }
};

fn isSep(c: u8) bool {
    return c == '/' or c == '\\';
}

/// Case-sensitive page-extension check on a basename or full relative path.
pub fn isPageFile(name: []const u8) bool {
    return std.mem.endsWith(u8, name, ".textile") or
        std.mem.endsWith(u8, name, ".cook") or
        std.mem.endsWith(u8, name, ".mdx") or
        std.mem.endsWith(u8, name, ".md");
}

/// Length of the accepted trailing page extension, or null if not a page file.
pub fn pageExtensionLen(path: []const u8) ?usize {
    if (std.mem.endsWith(u8, path, ".textile")) return 8;
    if (std.mem.endsWith(u8, path, ".cook")) return 5;
    if (std.mem.endsWith(u8, path, ".mdx")) return 4;
    if (std.mem.endsWith(u8, path, ".md")) return 3;
    return null;
}

/// Content kind for a path ending with an accepted page extension.
pub fn contentKind(path: []const u8) PathError!ContentKind {
    if (std.mem.endsWith(u8, path, ".textile")) return .textile;
    if (std.mem.endsWith(u8, path, ".cook")) return .cook;
    if (std.mem.endsWith(u8, path, ".mdx")) return .mdx;
    if (std.mem.endsWith(u8, path, ".md")) return .md;
    return error.UnsupportedExtension;
}

/// Normalize a content-root-relative path to canonical form.
///
/// Rules:
/// - Input must be relative (no leading `/`, no Windows drive prefix)
/// - `/` separators only in the result
/// - no leading `/` or `./`
/// - no empty, `.`, or `..` segments (after normalization — never fold `..`)
/// - no trailing `/`
/// - letter case preserved
///
/// Returns a newly allocated string from `allocator` on success.
pub fn canonicalize(allocator: std.mem.Allocator, raw: []const u8) PathError![]u8 {
    if (raw.len == 0) return error.EmptyPath;

    // Reject absolute paths (POSIX and Windows drive).
    if (isSep(raw[0])) return error.AbsolutePath;
    if (raw.len >= 2 and raw[1] == ':' and std.ascii.isAlphabetic(raw[0])) return error.AbsolutePath;

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);

    var i: usize = 0;
    // Strip a single leading "./" or ".\"
    if (i + 1 < raw.len and raw[i] == '.' and isSep(raw[i + 1])) i += 2;

    var need_slash = false;
    while (i < raw.len) {
        // Empty segment (leading sep after strip, `//`, or trailing `/`).
        if (isSep(raw[i])) return error.IllegalSegment;

        const seg_start = i;
        while (i < raw.len and !isSep(raw[i])) : (i += 1) {}
        const seg = raw[seg_start..i];

        if (seg.len == 0) return error.IllegalSegment;
        if (std.mem.eql(u8, seg, ".")) return error.IllegalSegment;
        if (std.mem.eql(u8, seg, "..")) return error.IllegalSegment;

        if (need_slash) try buf.append(allocator, '/');
        try buf.appendSlice(allocator, seg);
        need_slash = true;

        if (i < raw.len) {
            // Exactly one separator between segments; trailing sep → illegal.
            i += 1;
            if (i >= raw.len) return error.IllegalSegment;
            // Next char must start a segment (not another sep).
            if (isSep(raw[i])) return error.IllegalSegment;
        }
    }

    if (buf.items.len == 0) return error.EmptyPath;
    return try buf.toOwnedSlice(allocator);
}

/// True when `id` is a well-formed entity id for graph keys and output paths.
pub fn validateEntityId(id: []const u8) bool {
    if (id.len == 0) return false;
    if (id.len > max_entity_id_bytes) return false;
    if (id[0] == '/') return false;
    if (id[id.len - 1] == '/' or id[id.len - 1] == '\\') return false;

    var i: usize = 0;
    while (i < id.len) {
        const start = i;
        while (i < id.len and id[i] != '/' and id[i] != '\\') : (i += 1) {}
        if (i < id.len and id[i] == '\\') return false;
        const seg = id[start..i];
        if (seg.len == 0) return false;
        if (std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
        // An id must not be spellable as a page source path: a final segment
        // carrying a page extension can byte-equal another page's
        // sourcePath and conflate the untyped cache keys (#854, #815).
        if (i == id.len and isPageFile(seg)) return false;
        // Decode the segment as UTF-8: entity ids are valid UTF-8 per the
        // identity contract, so a non-UTF-8 segment is rejected rather than
        // partially checked. Reject the URL-significant bytes and every
        // Unicode whitespace code point (ASCII space/tab/LF/VT/FF/CR, NEL,
        // the `Zs` separators: NBSP, ideographic space, hair space, …, and
        // the `Zl`/`Zp` line/paragraph separators) so no raw whitespace can
        // reach a published filename or href (#830).
        var view = std.unicode.Utf8View.init(seg) catch return false;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            if (cp < 0x80) {
                switch (cp) {
                    ' ', '\t', '\n', 0x0B, 0x0C, '\r', '#', '?', '%' => return false,
                    else => {},
                }
            } else if (isUnicodeWhitespace(cp)) {
                return false;
            }
        }
        if (i < id.len) i += 1; // skip '/'
    }
    return true;
}

/// True for non-ASCII Unicode whitespace: `Zs` space separators (NBSP,
/// ideographic space, hair space, …), U+0085 NEXT LINE, and the `Zl`/`Zp`
/// separators U+2028/U+2029. ASCII White_Space (space, tab, LF, VT, FF, CR)
/// is rejected byte-wise in `validateEntityId` itself. The identity contract
/// rejects whitespace on the same footing as ASCII space, so the full
/// Unicode `White_Space` set is enforced.
fn isUnicodeWhitespace(c: u21) bool {
    return switch (c) {
        0x85, // NEXT LINE (White_Space)
        0xA0, // NO-BREAK SPACE
        0x1680, // OGHAM SPACE MARK
        0x2000...0x200A, // EN QUAD … HAIR SPACE
        0x2028, // LINE SEPARATOR (White_Space, Zl)
        0x2029, // PARAGRAPH SEPARATOR (White_Space, Zp)
        0x202F, // NARROW NO-BREAK SPACE
        0x205F, // MEDIUM MATHEMATICAL SPACE
        0x3000, // IDEOGRAPHIC SPACE
        => true,
        else => false,
    };
}

/// Strip a single recognized trailing page extension from a canonical
/// source path. Returns a slice into `source_path` (no allocation).
pub fn stemFromSourcePath(source_path: []const u8) PathError![]const u8 {
    const ext_len = pageExtensionLen(source_path) orelse return error.UnsupportedExtension;
    const stem = source_path[0 .. source_path.len - ext_len];
    if (stem.len == 0) return error.EmptyId;
    if (stem[stem.len - 1] == '/' or stem[stem.len - 1] == '\\') return error.EmptyId;
    return stem;
}

/// Normalize a path-stem or future frontmatter id into a stable entity id:
/// - replace every `\` with `/`
/// - **preserve** letter case
/// - reject empty / illegal segments and oversize ids
pub fn normalizeEntityId(allocator: std.mem.Allocator, stem: []const u8) PathError![]u8 {
    if (stem.len == 0) return error.EmptyId;
    if (stem.len > max_entity_id_bytes) return error.IdTooLong;

    const out = try allocator.alloc(u8, stem.len);
    errdefer allocator.free(out);
    for (stem, 0..) |c, i| {
        out[i] = if (c == '\\') '/' else c;
    }
    if (!validateEntityId(out)) {
        if (stem.len > 0 and (stem[0] == '/' or stem[0] == '\\')) return error.AbsolutePath;
        return error.IllegalSegment;
    }
    return out;
}

/// **Canonical entity-id derivation** — the single function for graph keys.
///
/// Input must be a content-root-relative source path (platform separators OK).
/// Steps:
/// 1. `canonicalize` (reject absolute, `.` / `..` / empty segments)
/// 2. require a recognized case-sensitive page extension
/// 3. strip one trailing extension
/// 4. validate entity-id shape (no leading `/`, no `\`, no empty/`.`/`..`)
/// 5. preserve letter case
///
/// Allocates; caller owns the returned slice.
pub fn canonicalEntityId(allocator: std.mem.Allocator, source_path: []const u8) PathError![]u8 {
    const canon = try canonicalize(allocator, source_path);
    defer allocator.free(canon);

    const stem = try stemFromSourcePath(canon);
    if (stem.len > max_entity_id_bytes) return error.IdTooLong;
    if (!validateEntityId(stem)) return error.IllegalSegment;
    return try allocator.dupe(u8, stem);
}

/// HTML (or other artifact) path relative to an output root, built **only**
/// from a validated entity id. Never introduces `..` or absolute segments.
///
/// Result: `{entity_id}.html` — safe to join under any output root.
pub fn safeOutputRelativePath(allocator: std.mem.Allocator, entity_id: []const u8) PathError![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try appendHtmlOutputPath(&out, allocator, entity_id);
    return try out.toOwnedSlice(allocator);
}

/// Append a validated HTML output path to caller-owned storage.
pub fn appendHtmlOutputPath(out: *std.ArrayList(u8), allocator: std.mem.Allocator, entity_id: []const u8) PathError!void {
    if (!validateEntityId(entity_id)) {
        if (entity_id.len == 0) return error.EmptyId;
        if (entity_id.len > max_entity_id_bytes) return error.IdTooLong;
        if (entity_id[0] == '/' or entity_id[0] == '\\') return error.AbsolutePath;
        return error.IllegalSegment;
    }
    try out.appendSlice(allocator, entity_id);
    try out.appendSlice(allocator, ".html");
}

/// Alias for HTML path derivation (historical name).
pub fn htmlOutputPath(allocator: std.mem.Allocator, entity_id: []const u8) PathError![]u8 {
    return safeOutputRelativePath(allocator, entity_id);
}

/// RAG page path relative to the RAG root (`content/pages/<entity_id>.md`).
pub fn ragPagePath(allocator: std.mem.Allocator, entity_id: []const u8) PathError![]u8 {
    if (!validateEntityId(entity_id)) {
        if (entity_id.len == 0) return error.EmptyId;
        if (entity_id.len > max_entity_id_bytes) return error.IdTooLong;
        if (entity_id[0] == '/' or entity_id[0] == '\\') return error.AbsolutePath;
        return error.IllegalSegment;
    }
    return try std.fmt.allocPrint(allocator, "content/pages/{s}.md", .{entity_id});
}

/// True when `a` and `b` are distinct byte strings that collapse to the same
/// Unicode portable filesystem case-fold key.
pub fn entityIdsCollideOnPortableFilesystem(a: []const u8, b: []const u8) bool {
    return unicode_caseless.idsCollideOnPortableFilesystem(a, b);
}

/// Relative `href` from a page at `from_output` to a page at `to_output`.
///
/// Both paths are site-root-relative with `/` separators and no leading `/`
/// (e.g. `guides/intro.html`, `index.html`). Result never uses a leading `/`.
///
/// Examples:
/// - `guides/intro.html` → `index.html` ⇒ `../index.html`
/// - `index.html` → `guides/intro.html` ⇒ `guides/intro.html`
/// - `guides/a.html` → `guides/b.html` ⇒ `b.html`
pub fn relativeHref(allocator: std.mem.Allocator, from_output: []const u8, to_output: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try appendRelativeHref(&out, allocator, from_output, to_output);
    return try out.toOwnedSlice(allocator);
}

/// Append a relative href without allocating intermediate path components.
/// Inputs must not alias `out`; directory depth is not bounded.
pub fn appendRelativeHref(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    from_output: []const u8,
    to_output: []const u8,
) !void {
    const from_dir = std.fs.path.dirnamePosix(from_output) orelse "";
    const to_dir = std.fs.path.dirnamePosix(to_output) orelse "";
    const to_base = std.fs.path.basenamePosix(to_output);

    var from_parts = std.mem.tokenizeScalar(u8, from_dir, '/');
    var to_parts = std.mem.tokenizeScalar(u8, to_dir, '/');
    const start = out.items.len;
    while (true) {
        const from = from_parts.next();
        const to = to_parts.next();
        if (from != null and to != null and std.mem.eql(u8, from.?, to.?)) continue;

        if (from != null) try out.appendSlice(allocator, "../");
        while (from_parts.next() != null) try out.appendSlice(allocator, "../");
        if (to) |part| {
            try out.appendSlice(allocator, part);
            try out.append(allocator, '/');
        }
        while (to_parts.next()) |part| {
            try out.appendSlice(allocator, part);
            try out.append(allocator, '/');
        }
        break;
    }
    try out.appendSlice(allocator, to_base);
    if (out.items.len == start) try out.append(allocator, '.');
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "relativeHref same dir one level up and root to nested" {
    const gpa = std.testing.allocator;

    const same = try relativeHref(gpa, "guides/a.html", "guides/b.html");
    defer gpa.free(same);
    try std.testing.expectEqualStrings("b.html", same);

    const up = try relativeHref(gpa, "guides/intro.html", "index.html");
    defer gpa.free(up);
    try std.testing.expectEqualStrings("../index.html", up);

    const down = try relativeHref(gpa, "index.html", "guides/intro.html");
    defer gpa.free(down);
    try std.testing.expectEqualStrings("guides/intro.html", down);

    const deep = try relativeHref(gpa, "a/b/c.html", "x/y.html");
    defer gpa.free(deep);
    try std.testing.expectEqualStrings("../../x/y.html", deep);

    const self = try relativeHref(gpa, "guides/intro.html", "guides/intro.html");
    defer gpa.free(self);
    try std.testing.expectEqualStrings("intro.html", self);
}

test "relative href appends preserve prefixes and reuse storage at arbitrary depth" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var from: std.ArrayList(u8) = .empty;
    defer from.deinit(gpa);
    var to: std.ArrayList(u8) = .empty;
    defer to.deinit(gpa);
    for (0..1024) |_| {
        try from.appendSlice(gpa, "common/");
        try to.appendSlice(gpa, "common/");
    }
    for (0..1024) |_| {
        try from.appendSlice(gpa, "from/");
        try to.appendSlice(gpa, "to/");
    }
    try from.appendSlice(gpa, "page.html");
    try to.appendSlice(gpa, "é.html");
    try out.ensureTotalCapacity(gpa, 12 * 1024);
    var no_alloc = std.testing.FailingAllocator.init(gpa, .{ .fail_index = 0 });
    const allocator = no_alloc.allocator();
    try out.appendSlice(allocator, "href=\"");
    try appendRelativeHref(&out, allocator, from.items, to.items);
    try std.testing.expectEqualStrings("href=\"", out.items[0..6]);
    try std.testing.expectEqual(@as(usize, 1024), std.mem.count(u8, out.items, "../"));
    try std.testing.expectEqual(@as(usize, 1024), std.mem.count(u8, out.items, "to/"));
    try std.testing.expect(std.mem.endsWith(u8, out.items, "to/é.html"));

    out.clearRetainingCapacity();
    try out.appendSlice(allocator, "prefix:");
    try appendRelativeHref(&out, allocator, "", "");
    try std.testing.expectEqualStrings("prefix:.", out.items);
    out.clearRetainingCapacity();
    try appendRelativeHref(&out, allocator, "a//b/page.html", "a///c//target.html");
    try std.testing.expectEqualStrings("../c/target.html", out.items);
    out.clearRetainingCapacity();
    try appendRelativeHref(&out, allocator, "a/b/page.html", "a/b/page.html");
    try std.testing.expectEqualStrings("page.html", out.items);
}

test "HTML output path appends retain validation and the full entity id byte limit" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var id: [max_entity_id_bytes]u8 = undefined;
    for (id[0..252], 0..) |*byte, i| byte.* = if (i % 2 == 0) 'a' else '/';
    @memcpy(id[252..], "éx");
    try std.testing.expectEqual(max_entity_id_bytes, id.len);
    try out.appendSlice(gpa, "prefix:");
    try appendHtmlOutputPath(&out, gpa, &id);
    try std.testing.expectEqualStrings("prefix:", out.items[0..7]);
    try std.testing.expectEqualStrings(&id, out.items[7..262]);
    try std.testing.expectEqualStrings(".html", out.items[262..]);
    const before = out.items.len;
    var too_long: [max_entity_id_bytes + 1]u8 = undefined;
    @memcpy(too_long[0..id.len], &id);
    too_long[id.len] = 'z';
    try std.testing.expectError(error.IdTooLong, appendHtmlOutputPath(&out, gpa, &too_long));
    try std.testing.expectError(error.EmptyId, appendHtmlOutputPath(&out, gpa, ""));
    try std.testing.expectError(error.AbsolutePath, appendHtmlOutputPath(&out, gpa, "/escape"));
    try std.testing.expectError(error.IllegalSegment, appendHtmlOutputPath(&out, gpa, "../escape"));
    try std.testing.expectError(error.IllegalSegment, appendHtmlOutputPath(&out, gpa, "a.md"));
    try std.testing.expectEqual(before, out.items.len);
}

test "canonicalize basic and nested" {
    const gpa = std.testing.allocator;
    const p = try canonicalize(gpa, "guides/intro.md");
    defer gpa.free(p);
    try std.testing.expectEqualStrings("guides/intro.md", p);

    const n = try canonicalize(gpa, "nested/deep/page.md");
    defer gpa.free(n);
    try std.testing.expectEqualStrings("nested/deep/page.md", n);
}

test "canonicalize rejects absolute empty and dot components" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.EmptyPath, canonicalize(gpa, ""));
    try std.testing.expectError(error.IllegalSegment, canonicalize(gpa, "../x.md"));
    try std.testing.expectError(error.IllegalSegment, canonicalize(gpa, "a/../b.md"));
    try std.testing.expectError(error.IllegalSegment, canonicalize(gpa, "a//b.md"));
    try std.testing.expectError(error.IllegalSegment, canonicalize(gpa, "a/./b.md"));
    try std.testing.expectError(error.IllegalSegment, canonicalize(gpa, "a/b/"));
    try std.testing.expectError(error.AbsolutePath, canonicalize(gpa, "/abs.md"));
    try std.testing.expectError(error.AbsolutePath, canonicalize(gpa, "C:\\abs.md"));
    try std.testing.expectError(error.AbsolutePath, canonicalize(gpa, "c:/abs.md"));
}

test "canonicalize normalizes backslash and leading dot-slash" {
    const gpa = std.testing.allocator;
    const p = try canonicalize(gpa, "./guides\\intro.md");
    defer gpa.free(p);
    try std.testing.expectEqualStrings("guides/intro.md", p);
}

test "isPageFile extension policy is case-sensitive lowercase only" {
    try std.testing.expect(isPageFile("x.md"));
    try std.testing.expect(isPageFile("x.mdx"));
    try std.testing.expect(isPageFile("x.textile"));
    try std.testing.expect(isPageFile("nested/x.md"));
    try std.testing.expect(!isPageFile("x.MD"));
    try std.testing.expect(!isPageFile("x.Md"));
    try std.testing.expect(!isPageFile("x.MDX"));
    try std.testing.expect(!isPageFile("x.Mdx"));
    try std.testing.expect(!isPageFile("x.TEXTILE"));
    try std.testing.expect(!isPageFile("x.Textile"));
    try std.testing.expect(!isPageFile("x.txt"));
    try std.testing.expect(!isPageFile("readme.TXT"));
    try std.testing.expect(!isPageFile("md"));
}

test "canonicalEntityId is the single derivation path" {
    const gpa = std.testing.allocator;

    const a = try canonicalEntityId(gpa, "index.md");
    defer gpa.free(a);
    try std.testing.expectEqualStrings("index", a);

    const b = try canonicalEntityId(gpa, "guides/intro.md");
    defer gpa.free(b);
    try std.testing.expectEqualStrings("guides/intro", b);

    const c = try canonicalEntityId(gpa, "Guides/Intro.md");
    defer gpa.free(c);
    try std.testing.expectEqualStrings("Guides/Intro", c);

    const d = try canonicalEntityId(gpa, "nested/deep/page.md");
    defer gpa.free(d);
    try std.testing.expectEqualStrings("nested/deep/page", d);

    const e = try canonicalEntityId(gpa, "Guides\\Intro.md");
    defer gpa.free(e);
    try std.testing.expectEqualStrings("Guides/Intro", e);

    const f = try canonicalEntityId(gpa, "my.notes.md");
    defer gpa.free(f);
    try std.testing.expectEqualStrings("my.notes", f);

    const g = try canonicalEntityId(gpa, "nested/Path/Page.mdx");
    defer gpa.free(g);
    try std.testing.expectEqualStrings("nested/Path/Page", g);

    const h = try canonicalEntityId(gpa, "notes/tribute.textile");
    defer gpa.free(h);
    try std.testing.expectEqualStrings("notes/tribute", h);
}

test "canonicalEntityId rejects traversal non-page and empty stem" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.IllegalSegment, canonicalEntityId(gpa, "../escape.md"));
    try std.testing.expectError(error.IllegalSegment, canonicalEntityId(gpa, "a/../b.md"));
    try std.testing.expectError(error.AbsolutePath, canonicalEntityId(gpa, "/abs.md"));
    try std.testing.expectError(error.UnsupportedExtension, canonicalEntityId(gpa, "notes.txt"));
    try std.testing.expectError(error.UnsupportedExtension, canonicalEntityId(gpa, "notes.MD"));
    try std.testing.expectError(error.EmptyId, canonicalEntityId(gpa, ".md"));
    try std.testing.expectError(error.EmptyId, canonicalEntityId(gpa, ".mdx"));
    try std.testing.expectError(error.EmptyId, canonicalEntityId(gpa, ".textile"));
    try std.testing.expectError(error.EmptyId, canonicalEntityId(gpa, ".cook"));
    try std.testing.expectError(error.UnsupportedExtension, canonicalEntityId(gpa, "notes.COOK"));
}

test "InputFormat admits one explicit source family" {
    try std.testing.expect(InputFormat.markdown.accepts(.md));
    try std.testing.expect(InputFormat.markdown.accepts(.mdx));
    try std.testing.expect(!InputFormat.markdown.accepts(.textile));
    try std.testing.expect(!InputFormat.markdown.accepts(.cook));
    try std.testing.expect(InputFormat.textile.accepts(.textile));
    try std.testing.expect(!InputFormat.textile.accepts(.md));
    try std.testing.expect(!InputFormat.textile.accepts(.mdx));
    try std.testing.expect(!InputFormat.textile.accepts(.cook));
    // A recipe tree is its own family: mixing `.cook` with Markdown would make
    // the ingredient index depend on which files happened to be scanned.
    try std.testing.expect(InputFormat.cook.accepts(.cook));
    try std.testing.expect(!InputFormat.cook.accepts(.md));
    try std.testing.expect(!InputFormat.cook.accepts(.mdx));
    try std.testing.expect(!InputFormat.cook.accepts(.textile));
}

test "a .cook path derives an entity id like any other page" {
    const gpa = std.testing.allocator;
    const id = try canonicalEntityId(gpa, "recipes/Carbonara.cook");
    defer gpa.free(id);
    try std.testing.expectEqualStrings("recipes/Carbonara", id);
    try std.testing.expect(isPageFile("Carbonara.cook"));
    try std.testing.expectEqual(@as(?usize, 5), pageExtensionLen("Carbonara.cook"));
    try std.testing.expectEqual(ContentKind.cook, try contentKind("Carbonara.cook"));
}

test "canonicalEntityId rejects oversize stem" {
    const gpa = std.testing.allocator;
    var long: [max_entity_id_bytes + 1 + 3]u8 = undefined;
    @memset(long[0 .. max_entity_id_bytes + 1], 'z');
    @memcpy(long[max_entity_id_bytes + 1 ..], ".md");
    try std.testing.expectError(error.IdTooLong, canonicalEntityId(gpa, &long));
}

test "safeOutputRelativePath never escapes via bad entity ids" {
    const gpa = std.testing.allocator;

    const html = try safeOutputRelativePath(gpa, "guides/intro");
    defer gpa.free(html);
    try std.testing.expectEqualStrings("guides/intro.html", html);

    const nested = try safeOutputRelativePath(gpa, "nested/deep/page");
    defer gpa.free(nested);
    try std.testing.expectEqualStrings("nested/deep/page.html", nested);

    try std.testing.expectError(error.IllegalSegment, safeOutputRelativePath(gpa, "../etc/passwd"));
    try std.testing.expectError(error.IllegalSegment, safeOutputRelativePath(gpa, "a/../../x"));
    try std.testing.expectError(error.AbsolutePath, safeOutputRelativePath(gpa, "/abs"));
    try std.testing.expectError(error.IllegalSegment, safeOutputRelativePath(gpa, "a\\b"));
    try std.testing.expectError(error.EmptyId, safeOutputRelativePath(gpa, ""));
}

test "validateEntityId shape" {
    try std.testing.expect(validateEntityId("guides/intro"));
    try std.testing.expect(validateEntityId("Guides/Intro"));
    try std.testing.expect(validateEntityId("my.notes"));
    // Valid non-ASCII UTF-8 ids stay valid (#830): no whitespace involved.
    try std.testing.expect(validateEntityId("caf\u{00E9}"));
    try std.testing.expect(validateEntityId("\u{65E5}\u{672C}\u{8A9E}"));
    try std.testing.expect(!validateEntityId(""));
    try std.testing.expect(!validateEntityId("/abs"));
    try std.testing.expect(!validateEntityId("a\\b"));
    try std.testing.expect(!validateEntityId("a//b"));
    try std.testing.expect(!validateEntityId("a/../b"));
    try std.testing.expect(!validateEntityId("a/./b"));
    try std.testing.expect(!validateEntityId("a/b/"));
    try std.testing.expect(!validateEntityId("has space"));
    try std.testing.expect(!validateEntityId("has#fragment"));
    try std.testing.expect(!validateEntityId("has?query"));
    try std.testing.expect(!validateEntityId("has%escape"));
    // An id may not be spellable as a page source path (#854): the final
    // segment must not carry a page extension, or it can byte-equal another
    // page's sourcePath and conflate the untyped cache keys.
    try std.testing.expect(!validateEntityId("guides/intro.md"));
    try std.testing.expect(!validateEntityId("guides/intro.mdx"));
    try std.testing.expect(!validateEntityId("intro.md"));
    try std.testing.expect(!validateEntityId("recipes/carbonara.cook"));
    try std.testing.expect(!validateEntityId("guides/intro.textile"));
    try std.testing.expect(validateEntityId("guides/intro.md.bak"));
    try std.testing.expect(validateEntityId("guides/intro.mdx.notes"));
    // Unicode whitespace is rejected like ASCII space (#830): `Zs` separators
    // and the remaining White_Space code points (VT, FF, NEL).
    try std.testing.expect(!validateEntityId("with_nbsp_\u{00A0}x"));
    try std.testing.expect(!validateEntityId("with_emspace_\u{2003}x"));
    try std.testing.expect(!validateEntityId("with_hairspace_\u{200A}x"));
    try std.testing.expect(!validateEntityId("with_ideographic_\u{3000}x"));
    try std.testing.expect(!validateEntityId("with_nbsp_\u{00A0}x/y"));
    try std.testing.expect(!validateEntityId("a\u{00A0}b"));
    try std.testing.expect(!validateEntityId("has\u{202F}nnbsp"));
    try std.testing.expect(!validateEntityId("has\u{0B}vt"));
    try std.testing.expect(!validateEntityId("has\u{0C}ff"));
    try std.testing.expect(!validateEntityId("has\u{85}nel"));
    try std.testing.expect(!validateEntityId("has\u{2028}ls"));
    try std.testing.expect(!validateEntityId("has\u{2029}ps"));
    // Invalid UTF-8 is out of contract for ids and is rejected.
    try std.testing.expect(!validateEntityId("\xff\xfe"));
}

test "relativeHref does not truncate deep paths" {
    const gpa = std.testing.allocator;
    var from: std.ArrayList(u8) = .empty;
    defer from.deinit(gpa);
    var to: std.ArrayList(u8) = .empty;
    defer to.deinit(gpa);
    for (0..40) |_| {
        try from.appendSlice(gpa, "from/");
        try to.appendSlice(gpa, "to/");
    }
    try from.appendSlice(gpa, "page.html");
    try to.appendSlice(gpa, "target.html");
    const href = try relativeHref(gpa, from.items, to.items);
    defer gpa.free(href);
    try std.testing.expect(std.mem.startsWith(u8, href, "../../../../"));
    try std.testing.expect(std.mem.endsWith(u8, href, "to/target.html"));
}

test "entityIdsCollideOnPortableFilesystem detects ASCII, Unicode, and NFC/NFD collisions" {
    try std.testing.expect(entityIdsCollideOnPortableFilesystem("guides/intro", "GUIDES/INTRO"));
    try std.testing.expect(entityIdsCollideOnPortableFilesystem("å", "Å"));
    try std.testing.expect(entityIdsCollideOnPortableFilesystem("å", "a\u{030A}"));
    try std.testing.expect(entityIdsCollideOnPortableFilesystem("ß", "ss"));
    try std.testing.expect(entityIdsCollideOnPortableFilesystem("ı", "I"));
    try std.testing.expect(!entityIdsCollideOnPortableFilesystem("å", "å"));
    try std.testing.expect(!entityIdsCollideOnPortableFilesystem("İ", "i"));
    try std.testing.expect(!entityIdsCollideOnPortableFilesystem("²", "2"));
}
