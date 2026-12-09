//! Portable filesystem case-fold identity key and collision predicate.
//!
//! Computes a deterministic canonical key over validated UTF-8 entity ids:
//!
//! ```text
//! portableKey(id) = UTF8-encode(canonicallyOrder(NFD(portableFullCaseFold(NFD(id)))))
//! ```
//!
//! Semantics:
//! - Full case folding from Unicode 17.0.0 `CaseFolding.txt` statuses `C` and `F`
//!   only (excludes `S` and `T`), so multi-character folds like `ß` → `ss` and
//!   `ﬃ` → `ffi` collide while Turkic `T` mappings are not applied wholesale.
//! - One documented NTFS portability supplement: `U+0131` (dotless `ı`) → `U+0069` (`i`),
//!   the only simple-uppercase equivalence in Unicode 17.0.0 not already unified by
//!   full case folding. `İ` (`U+0130`) still full-folds to `i` + `U+0307`, so `İ`
//!   collides with `i` + `U+0307` and does NOT collide with plain `i`.
//! - Canonical decomposition from Unicode 17.0.0 `UnicodeData.txt` only (excludes
//!   `<...>` compatibility decompositions such as `²` → `2` or `Ⅻ` → `XII`), with
//!   Hangul syllables `U+AC00..U+D7A3` decomposed algorithmically.
//! - Canonical combining-mark ordering using Unicode 17.0.0 `ccc` ranges, applied
//!   in both NFD stages so canonical equivalence is preserved even across combining
//!   marks whose case folding changes their combining class (e.g. `U+0345`).
//! - ASCII fast path: any pure-ASCII string (`byte < 0x80`) has no canonical
//!   decomposition, zero `ccc`, and strictly `A`–`Z` → `a`–`z` folding, so its
//!   lowercased ASCII bytes are already the exact canonical UTF-8 key. Both ASCII
//!   and non-ASCII paths hash and compare the same UTF-8 byte domain.

const std = @import("std");
const tables = @import("unicode_caseless_tables.zig");

/// Fixed UTF-8 key buffer size. Validated Boris entity ids are at most 255
/// UTF-8 bytes; worst-case Unicode 17.0.0 expansion is 3x UTF-8 bytes per input
/// byte (12 bytes for a 4-byte scalar, <= 777 bytes for any 255-byte id), so
/// 2048 bytes holds every valid id without heap allocation.
pub const key_buffer_bytes: usize = 2048;

/// Fixed intermediate scalar scratch capacity. Worst-case Unicode 17.0.0 scalar
/// expansion is 1.5 scalars per input UTF-8 byte (<= 386 scalars for 255 bytes).
const max_scratch_scalars: usize = 1024;

const hangul_s_base: u21 = 0xAC00;
const hangul_s_end: u21 = 0xD7A3;
const hangul_l_base: u21 = 0x1100;
const hangul_v_base: u21 = 0x1161;
const hangul_t_base: u21 = 0x11A7;
const hangul_v_count: u21 = 21;
const hangul_t_count: u21 = 28;
const hangul_n_count: u21 = hangul_v_count * hangul_t_count;

pub const KeyError = error{
    InvalidUtf8,
    BufferTooSmall,
};

/// Returns true when every byte in `bytes` is 7-bit ASCII (`< 0x80`).
pub inline fn isAscii(bytes: []const u8) bool {
    var or_bits: u8 = 0;
    for (bytes) |b| or_bits |= b;
    return or_bits < 0x80;
}

/// Write the canonical portable filesystem key for `input` into `out` and
/// return the written UTF-8 slice.
pub fn writePortableKey(input: []const u8, out: []u8) KeyError![]const u8 {
    if (input.len <= out.len) {
        var or_bits: u8 = 0;
        for (input, 0..) |b, i| {
            or_bits |= b;
            out[i] = std.ascii.toLower(b);
        }
        if (or_bits < 0x80) return out[0..input.len];
    } else if (isAscii(input)) {
        return error.BufferTooSmall;
    }

    return writePortableKeyUnicode(input, out);
}

noinline fn writePortableKeyUnicode(input: []const u8, out: []u8) KeyError![]const u8 {
    var stage_a: [max_scratch_scalars]u21 = undefined;
    var stage_b: [max_scratch_scalars]u21 = undefined;

    // 1. NFD(input): decode UTF-8, canonically decompose, canonically order.
    var len_a: usize = 0;
    const view = std.unicode.Utf8View.init(input) catch return error.InvalidUtf8;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        try appendCanonDecomp(cp, &stage_a, &len_a);
    }
    canonicallyOrder(stage_a[0..len_a]);

    // 2. portableFullCaseFold(stage_a) -> stage_b.
    var len_b: usize = 0;
    for (stage_a[0..len_a]) |cp| {
        try appendCaseFold(cp, &stage_b, &len_b);
    }

    // 3. NFD(stage_b) -> stage_a: canonically decompose again and canonically order.
    len_a = 0;
    for (stage_b[0..len_b]) |cp| {
        try appendCanonDecomp(cp, &stage_a, &len_a);
    }
    canonicallyOrder(stage_a[0..len_a]);

    // 4. Encode final scalars back to UTF-8.
    var out_len: usize = 0;
    for (stage_a[0..len_a]) |cp| {
        const enc_len = std.unicode.utf8CodepointSequenceLength(cp) catch unreachable;
        if (out_len + enc_len > out.len) return error.BufferTooSmall;
        _ = std.unicode.utf8Encode(cp, out[out_len .. out_len + enc_len]) catch unreachable;
        out_len += enc_len;
    }
    return out[0..out_len];
}

fn appendScalar(cp: u21, buf: *[max_scratch_scalars]u21, len: *usize) KeyError!void {
    if (len.* >= buf.len) return error.BufferTooSmall;
    buf[len.*] = cp;
    len.* += 1;
}

fn appendCanonDecomp(cp: u21, buf: *[max_scratch_scalars]u21, len: *usize) KeyError!void {
    if (cp < 0x00C0) {
        return appendScalar(cp, buf, len);
    }
    if (cp >= hangul_s_base and cp <= hangul_s_end) {
        const s_index = cp - hangul_s_base;
        const l = hangul_l_base + s_index / hangul_n_count;
        const v = hangul_v_base + (s_index % hangul_n_count) / hangul_t_count;
        const t = s_index % hangul_t_count;
        try appendScalar(l, buf, len);
        try appendScalar(v, buf, len);
        if (t != 0) try appendScalar(hangul_t_base + t, buf, len);
        return;
    }
    if (lookupSeq(&tables.canon_decomp_index, &tables.canon_decomp_data, cp)) |seq| {
        for (seq) |sub| try appendScalar(sub, buf, len);
        return;
    }
    return appendScalar(cp, buf, len);
}

fn appendCaseFold(cp: u21, buf: *[max_scratch_scalars]u21, len: *usize) KeyError!void {
    if (cp < 0x80) {
        const folded: u21 = if (cp >= 'A' and cp <= 'Z') cp + 32 else cp;
        return appendScalar(folded, buf, len);
    }
    if (lookupSeq(&tables.case_fold_index, &tables.case_fold_data, cp)) |seq| {
        for (seq) |sub| try appendScalar(sub, buf, len);
        return;
    }
    return appendScalar(cp, buf, len);
}

fn lookupSeq(index: []const tables.SeqEntry, data: []const u21, cp: u21) ?[]const u21 {
    var lo: usize = 0;
    var hi: usize = index.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const entry = index[mid];
        if (entry.cp < cp) {
            lo = mid + 1;
        } else if (entry.cp > cp) {
            hi = mid;
        } else {
            return data[entry.offset .. entry.offset + entry.len];
        }
    }
    return null;
}

fn lookupCcc(cp: u21) u8 {
    if (cp < 0x0300) return 0;
    var lo: usize = 0;
    var hi: usize = tables.ccc_ranges.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const r = tables.ccc_ranges[mid];
        if (r.last < cp) {
            lo = mid + 1;
        } else if (r.first > cp) {
            hi = mid;
        } else {
            return r.ccc;
        }
    }
    return 0;
}

/// Stable Unicode Canonical Ordering Algorithm over combining-mark sequences.
fn canonicallyOrder(scalars: []u21) void {
    var i: usize = 0;
    while (i < scalars.len) {
        if (lookupCcc(scalars[i]) == 0) {
            i += 1;
            continue;
        }
        const run_start = i;
        i += 1;
        while (i < scalars.len and lookupCcc(scalars[i]) != 0) : (i += 1) {}
        // Stable insertion sort on [run_start..i) by ccc ascending.
        var j = run_start + 1;
        while (j < i) : (j += 1) {
            const cur = scalars[j];
            const cur_ccc = lookupCcc(cur);
            var k = j;
            while (k > run_start and lookupCcc(scalars[k - 1]) > cur_ccc) : (k -= 1) {
                scalars[k] = scalars[k - 1];
            }
            scalars[k] = cur;
        }
    }
}

/// Hash-map context keying entity ids by their canonical portable UTF-8 key.
///
/// ASCII and non-ASCII inputs hash the exact same UTF-8 byte domain via
/// `Wyhash.init(0)`. Any valid entity id (`<= 255` UTF-8 bytes) fits inside
/// fixed stack buffers with zero heap allocation.
pub const PortableFoldContext = struct {
    pub fn hash(_: @This(), key: []const u8) u64 {
        if (key.len <= 256) {
            var small: [256]u8 = undefined;
            var or_bits: u8 = 0;
            for (key, 0..) |c, i| {
                or_bits |= c;
                small[i] = std.ascii.toLower(c);
            }
            if (or_bits < 0x80) {
                return std.hash.Wyhash.hash(0, small[0..key.len]);
            }
            return hashNonAscii(key);
        }
        return hashLongOrUnicode(key);
    }

    pub fn eql(_: @This(), a: []const u8, b: []const u8) bool {
        return keysEqual(a, b);
    }
};

noinline fn hashNonAscii(key: []const u8) u64 {
    var buf: [key_buffer_bytes]u8 = undefined;
    const folded = writePortableKeyUnicode(key, &buf) catch {
        // Unreachable for valid Boris entity ids (UTF-8, <= 255 bytes).
        // Consistent raw-byte fallback keeps hash/eql a sound equivalence.
        return std.hash.Wyhash.hash(0, key);
    };
    return std.hash.Wyhash.hash(0, folded);
}

noinline fn hashLongOrUnicode(key: []const u8) u64 {
    if (isAscii(key)) {
        var hasher = std.hash.Wyhash.init(0);
        var buf: [256]u8 = undefined;
        var offset: usize = 0;
        while (offset < key.len) {
            const chunk = @min(buf.len, key.len - offset);
            for (key[offset .. offset + chunk], 0..) |c, i| {
                buf[i] = std.ascii.toLower(c);
            }
            hasher.update(buf[0..chunk]);
            offset += chunk;
        }
        return hasher.final();
    }
    return hashNonAscii(key);
}

/// True when `a` and `b` map to the same canonical portable filesystem key
/// (including when `a` and `b` are already byte-identical).
pub fn keysEqual(a: []const u8, b: []const u8) bool {
    if (a.len == b.len) {
        var i: usize = 0;
        while (i < a.len) : (i += 1) {
            const ca = a[i];
            const cb = b[i];
            if ((ca | cb) >= 0x80) return keysEqualNonAscii(a, b);
            if (std.ascii.toLower(ca) != std.ascii.toLower(cb)) {
                if (isAscii(a[i + 1 ..]) and isAscii(b[i + 1 ..])) return false;
                return keysEqualNonAscii(a, b);
            }
        }
        return true;
    }
    if (isAscii(a) and isAscii(b)) return false;
    return keysEqualNonAscii(a, b);
}

noinline fn keysEqualNonAscii(a: []const u8, b: []const u8) bool {
    if (isAscii(a)) {
        var buf_b: [key_buffer_bytes]u8 = undefined;
        const kb = writePortableKeyUnicode(b, &buf_b) catch return false;
        return a.len == kb.len and std.ascii.eqlIgnoreCase(a, kb);
    }
    if (isAscii(b)) {
        var buf_a: [key_buffer_bytes]u8 = undefined;
        const ka = writePortableKeyUnicode(a, &buf_a) catch return false;
        return b.len == ka.len and std.ascii.eqlIgnoreCase(b, ka);
    }

    var buf_a: [key_buffer_bytes]u8 = undefined;
    var buf_b: [key_buffer_bytes]u8 = undefined;
    const ka_res = writePortableKeyUnicode(a, &buf_a);
    const kb_res = writePortableKeyUnicode(b, &buf_b);
    if (ka_res) |ka| {
        if (kb_res) |kb| {
            return std.mem.eql(u8, ka, kb);
        } else |_| {
            return false;
        }
    } else |_| {
        if (kb_res) |_| {
            return false;
        } else |_| {
            return std.mem.eql(u8, a, b);
        }
    }
}

/// True when `a` and `b` are distinct byte strings that collapse to the same
/// portable filesystem key (case-folding and/or canonical-equivalence collision).
pub fn idsCollideOnPortableFilesystem(a: []const u8, b: []const u8) bool {
    if (std.mem.eql(u8, a, b)) return false;
    return keysEqual(a, b);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "positive portable filesystem collisions match and hash identically" {
    const Case = struct {
        a: []const u8,
        b: []const u8,
        note: []const u8,
    };
    const cases = [_]Case{
        .{ .a = "guides/intro", .b = "GUIDES/INTRO", .note = "ASCII case" },
        .{ .a = "å", .b = "Å", .note = "Latin a-ring case" },
        .{ .a = "å", .b = "a\u{030A}", .note = "NFC vs NFD lower a-ring" },
        .{ .a = "Å", .b = "A\u{030A}", .note = "NFC vs NFD upper A-ring" },
        .{ .a = "Å", .b = "a\u{030A}", .note = "NFC upper vs NFD lower a-ring" },
        .{ .a = "\u{212B}", .b = "å", .note = "Angstrom sign singleton decomp" },
        .{ .a = "ß", .b = "ss", .note = "German sharp s full fold" },
        .{ .a = "ß", .b = "SS", .note = "German sharp s vs ASCII upper" },
        .{ .a = "ẞ", .b = "ss", .note = "German capital sharp S full fold" },
        .{ .a = "ẞ", .b = "ß", .note = "Capital vs small sharp s" },
        .{ .a = "ﬃ", .b = "ffi", .note = "ffi ligature full fold" },
        .{ .a = "ﬃ", .b = "FFI", .note = "ffi ligature vs upper ASCII" },
        .{ .a = "ς", .b = "σ", .note = "Greek final sigma vs medial sigma" },
        .{ .a = "Σ", .b = "σ", .note = "Greek capital vs small sigma" },
        .{ .a = "Σ", .b = "ς", .note = "Greek capital vs final sigma" },
        .{ .a = "\u{212A}", .b = "k", .note = "Kelvin sign vs ASCII k" },
        .{ .a = "\u{212A}", .b = "K", .note = "Kelvin sign vs ASCII K" },
        .{ .a = "İ", .b = "i\u{0307}", .note = "Dotted I full fold to i + dot above" },
        .{ .a = "İ", .b = "I\u{0307}", .note = "Dotted I vs I + dot above" },
        .{ .a = "ı", .b = "I", .note = "Dotless i NTFS portability supplement vs I" },
        .{ .a = "ı", .b = "i", .note = "Dotless i NTFS portability supplement vs i" },
        .{ .a = "\u{AC00}", .b = "\u{1100}\u{1161}", .note = "Hangul LV syllable vs conjoining Jamo" },
        .{ .a = "\u{AC01}", .b = "\u{1100}\u{1161}\u{11A8}", .note = "Hangul LVT syllable vs conjoining Jamo" },
        .{ .a = "\u{D7A3}", .b = "\u{1112}\u{1175}\u{11C2}", .note = "Last Hangul syllable U+D7A3 vs conjoining Jamo" },
        .{ .a = "a\u{0301}\u{0327}", .b = "a\u{0327}\u{0301}", .note = "Combining mark canonical reorder (ccc 230 vs 202)" },
        .{ .a = "A\u{0301}\u{0327}", .b = "a\u{0327}\u{0301}", .note = "Case + combining mark reorder" },
        .{ .a = "a\u{0301}\u{0345}", .b = "a\u{0345}\u{0301}", .note = "Canonical reorder before U+0345 -> iota starter fold" },
        .{ .a = "naïve/ångström", .b = "naïve/Ångström", .note = "Path with non-ASCII case difference" },
        .{ .a = "café", .b = "CAFÉ", .note = "Mixed ASCII + Latin-1 case" },
    };

    const ctx: PortableFoldContext = .{};
    for (cases) |c| {
        try std.testing.expect(idsCollideOnPortableFilesystem(c.a, c.b));
        try std.testing.expect(idsCollideOnPortableFilesystem(c.b, c.a));
        try std.testing.expect(ctx.eql(c.a, c.b));
        try std.testing.expect(ctx.eql(c.b, c.a));
        try std.testing.expectEqual(ctx.hash(c.a), ctx.hash(c.b));

        var buf_a: [key_buffer_bytes]u8 = undefined;
        var buf_b: [key_buffer_bytes]u8 = undefined;
        const ka = try writePortableKey(c.a, &buf_a);
        const kb = try writePortableKey(c.b, &buf_b);
        try std.testing.expectEqualStrings(ka, kb);
    }
}

test "negative controls must not collide" {
    const Case = struct {
        a: []const u8,
        b: []const u8,
    };
    const cases = [_]Case{
        // İ full-folds to i + U+0307, NOT plain i / I / ı.
        .{ .a = "İ", .b = "i" },
        .{ .a = "İ", .b = "I" },
        .{ .a = "İ", .b = "ı" },
        // Compatibility decompositions must NOT collapse (NFKD excluded).
        .{ .a = "²", .b = "2" },
        .{ .a = "Ⅻ", .b = "XII" },
        .{ .a = "①", .b = "1" },
        .{ .a = "㌀", .b = "アパート" },
        .{ .a = "㌀", .b = "カタカナ" },
        .{ .a = "\u{216B}", .b = "xii" }, // Roman numeral XII (compat only)
        // Equal non-zero CCC marks must NOT reorder (canonical ordering is stable).
        .{ .a = "a\u{0300}\u{0301}", .b = "a\u{0301}\u{0300}" },
        // Unrelated confusables / lookalikes across scripts stay distinct.
        .{ .a = "a", .b = "а" }, // Latin a vs Cyrillic а (U+0430)
        .{ .a = "A", .b = "Α" }, // Latin A vs Greek Alpha (U+0391)
        .{ .a = "e\u{0301}", .b = "e" },
        .{ .a = "å", .b = "a" },
        .{ .a = "ss", .b = "s" },
        .{ .a = "guides/intro", .b = "guides/outro" },
    };

    const ctx: PortableFoldContext = .{};
    for (cases) |c| {
        try std.testing.expect(!idsCollideOnPortableFilesystem(c.a, c.b));
        try std.testing.expect(!idsCollideOnPortableFilesystem(c.b, c.a));
        try std.testing.expect(!ctx.eql(c.a, c.b));
        try std.testing.expect(!ctx.eql(c.b, c.a));
    }
}

test "writePortableKey reports invalid UTF-8 and tight output buffer errors" {
    var tiny: [2]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, writePortableKey("abc", &tiny));
    try std.testing.expectError(error.BufferTooSmall, writePortableKey("å", &tiny)); // NFD a+U+030A is 3 bytes
    var buf: [64]u8 = undefined;
    try std.testing.expectError(error.InvalidUtf8, writePortableKey("\xff\xfe", &buf));
}

test "byte-exact identical ids are not portable collisions (handled as EDUPLICATEID)" {
    try std.testing.expect(!idsCollideOnPortableFilesystem("guides/intro", "guides/intro"));
    try std.testing.expect(!idsCollideOnPortableFilesystem("å", "å"));
    try std.testing.expect(!idsCollideOnPortableFilesystem("ß", "ß"));
    try std.testing.expect(keysEqual("å", "å"));
}

test "ASCII fast path and streaming hash match writePortableKey across chunk boundaries" {
    const ctx: PortableFoldContext = .{};
    var lower: [320]u8 = @splat('a');
    var upper: [320]u8 = @splat('a');
    upper[0] = 'A';
    upper[255] = 'A';
    upper[256] = 'A';
    upper[319] = 'A';

    try std.testing.expect(ctx.eql(&lower, &upper));
    try std.testing.expectEqual(ctx.hash(&lower), ctx.hash(&upper));

    // Also verify one-shot Wyhash.hash matches streaming Wyhash.init/update/final.
    const one_shot = std.hash.Wyhash.hash(0, &lower);
    try std.testing.expectEqual(one_shot, ctx.hash(&lower));

    // ASCII vs non-ASCII cross-path hash equality for multi-byte fold to ASCII.
    try std.testing.expectEqual(ctx.hash("ss"), ctx.hash("ß"));
    try std.testing.expectEqual(ctx.hash("SS"), ctx.hash("ẞ"));
    try std.testing.expectEqual(ctx.hash("ffi"), ctx.hash("ﬃ"));
    try std.testing.expectEqual(ctx.hash("k"), ctx.hash("\u{212A}"));
    try std.testing.expectEqual(ctx.hash("i"), ctx.hash("ı"));
    try std.testing.expectEqual(ctx.hash("I"), ctx.hash("ı"));
}

test "worst-case 255-byte valid Unicode entity id fits inside key_buffer_bytes" {
    // U+0390 (2 UTF-8 bytes) expands to U+03B9 U+0308 U+0301 (6 UTF-8 bytes, 3x).
    // 127 copies = 254 bytes + 'a' = 255 bytes -> 763 UTF-8 bytes (<= 2048).
    var worst: [255]u8 = undefined;
    var i: usize = 0;
    while (i + 2 <= 254) : (i += 2) {
        worst[i] = 0xCE;
        worst[i + 1] = 0x90;
    }
    worst[254] = 'a';

    var buf: [key_buffer_bytes]u8 = undefined;
    const key = try writePortableKey(&worst, &buf);
    try std.testing.expectEqual(@as(usize, 127 * 6 + 1), key.len);
    try std.testing.expect(key.len < key_buffer_bytes);
}

test "tables are strictly sorted and well-formed" {
    for (tables.case_fold_index, 0..) |e, i| {
        if (i > 0) try std.testing.expect(tables.case_fold_index[i - 1].cp < e.cp);
        try std.testing.expect(e.len >= 1 and e.len <= 3);
        try std.testing.expect(@as(usize, e.offset) + e.len <= tables.case_fold_data.len);
    }
    for (tables.canon_decomp_index, 0..) |e, i| {
        if (i > 0) try std.testing.expect(tables.canon_decomp_index[i - 1].cp < e.cp);
        try std.testing.expect(e.len >= 1 and e.len <= 4);
        try std.testing.expect(@as(usize, e.offset) + e.len <= tables.canon_decomp_data.len);
    }
    for (tables.ccc_ranges, 0..) |r, i| {
        try std.testing.expect(r.first <= r.last);
        try std.testing.expect(r.ccc != 0);
        if (i > 0) try std.testing.expect(tables.ccc_ranges[i - 1].last < r.first);
    }
    // Verify U+0300 lower-bound optimization in lookupCcc.
    try std.testing.expect(tables.ccc_ranges[0].first >= 0x0300);
    // Verify U+00C0 lower-bound optimization in appendCanonDecomp.
    try std.testing.expect(tables.canon_decomp_index[0].cp >= 0x00C0);
}
