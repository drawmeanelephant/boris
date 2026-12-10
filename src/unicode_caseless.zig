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

pub const AllocKeyError = KeyError || std.mem.Allocator.Error;

fn expandedScalarCapacity(input_len: usize) std.mem.Allocator.Error!usize {
    // Unicode 17.0.0's worst scalar expansion for this pipeline is 1.5 scalars
    // per input UTF-8 byte. Twice the input plus a small constant is therefore
    // conservative while remaining linear for arbitrary output paths.
    const scaled = std.math.mul(usize, input_len, 2) catch return error.OutOfMemory;
    return std.math.add(usize, scaled, 8) catch return error.OutOfMemory;
}

fn expandedByteCapacity(input_len: usize) std.mem.Allocator.Error!usize {
    // Unicode 17.0.0's worst measured UTF-8 expansion for this pipeline is 3x
    // input bytes (12 bytes for a 4-byte scalar).
    const scaled = std.math.mul(usize, input_len, 3) catch return error.OutOfMemory;
    return std.math.add(usize, scaled, 8) catch return error.OutOfMemory;
}

fn allocAsciiLower(gpa: std.mem.Allocator, input: []const u8) std.mem.Allocator.Error![]u8 {
    const key = try gpa.alloc(u8, input.len);
    for (input, 0..) |c, i| key[i] = std.ascii.toLower(c);
    return key;
}

fn allocPortableKeyUnicode(gpa: std.mem.Allocator, input: []const u8) AllocKeyError![]u8 {
    const scalar_capacity = try expandedScalarCapacity(input.len);
    const byte_capacity = try expandedByteCapacity(input.len);
    const stage_a = try gpa.alloc(u21, scalar_capacity);
    defer gpa.free(stage_a);
    const stage_b = try gpa.alloc(u21, scalar_capacity);
    defer gpa.free(stage_b);
    const scratch = try gpa.alloc(u8, byte_capacity);
    defer gpa.free(scratch);

    const scalars = try normalizedScalars(input, stage_a, stage_b);
    const encoded = try encodeNormalizedScalars(scalars, scratch);
    return try gpa.dupe(u8, encoded);
}

/// Allocate the canonical portable filesystem key for valid UTF-8 `input`.
/// Unlike `writePortableKey`, this API has no entity-id length ceiling and is
/// suitable for arbitrary target-relative output paths.
pub fn allocPortableKey(gpa: std.mem.Allocator, input: []const u8) AllocKeyError![]u8 {
    if (isAscii(input)) return allocAsciiLower(gpa, input);
    return allocPortableKeyUnicode(gpa, input);
}

/// Allocate a conservative filesystem path key. Valid UTF-8 receives the full
/// Unicode portable key. POSIX host paths may contain invalid UTF-8 bytes;
/// those cannot participate in Unicode filesystem folding, so the fallback
/// lowercases ASCII bytes and preserves non-ASCII bytes exactly.
pub fn allocPortablePathKey(gpa: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]u8 {
    if (isAscii(path)) return allocAsciiLower(gpa, path);
    return allocPortableKey(gpa, path) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidUtf8 => try allocAsciiLower(gpa, path),
        // The expanded capacities are sized from the Unicode 17.0.0 worst
        // expansion used by this pipeline; exceeding it would mean the pinned
        // tables and capacity proof disagree, which is a programming error rather than a
        // user-input condition.
        error.BufferTooSmall => unreachable,
    };
}

/// Allocate portable path keys for a slice of paths. Caller frees with
/// `freePortablePathKeys`.
pub fn allocPortablePathKeys(gpa: std.mem.Allocator, paths: []const []const u8) std.mem.Allocator.Error![][]u8 {
    const keys = try gpa.alloc([]u8, paths.len);
    var filled: usize = 0;
    errdefer {
        for (keys[0..filled]) |key| gpa.free(key);
        gpa.free(keys);
    }
    for (paths, 0..) |path, i| {
        keys[i] = try allocPortablePathKey(gpa, path);
        filled = i + 1;
    }
    return keys;
}

pub fn freePortablePathKeys(gpa: std.mem.Allocator, keys: []const []u8) void {
    for (keys) |key| gpa.free(key);
    if (keys.len > 0) gpa.free(keys);
}

/// True when `path_key` equals `prefix_key` or names a descendant after a
/// `/` segment boundary. Inputs must already be portable path keys. Folding
/// and canonical decomposition never produce or consume `/`, and canonical
/// ordering cannot move combining marks across that starter, so path
/// boundaries survive keying intact.
pub fn pathKeyHasPrefix(path_key: []const u8, prefix_key: []const u8) bool {
    return std.mem.eql(u8, path_key, prefix_key) or
        (path_key.len > prefix_key.len and std.mem.startsWith(u8, path_key, prefix_key) and path_key[prefix_key.len] == '/');
}

pub fn pathKeysOverlap(left_key: []const u8, right_key: []const u8) bool {
    return pathKeyHasPrefix(left_key, right_key) or pathKeyHasPrefix(right_key, left_key);
}

/// Convenience exact portable-path comparison. Prefer precomputing keys with
/// `allocPortablePathKeys` inside batch validators.
pub fn portablePathsEqual(gpa: std.mem.Allocator, left: []const u8, right: []const u8) std.mem.Allocator.Error!bool {
    const left_key = try allocPortablePathKey(gpa, left);
    defer gpa.free(left_key);
    const right_key = try allocPortablePathKey(gpa, right);
    defer gpa.free(right_key);
    return std.mem.eql(u8, left_key, right_key);
}

/// Convenience file-vs-directory portable-path comparison. Prefer
/// precomputing keys with `allocPortablePathKeys` inside batch validators.
pub fn portablePathsOverlap(gpa: std.mem.Allocator, left: []const u8, right: []const u8) std.mem.Allocator.Error!bool {
    const left_key = try allocPortablePathKey(gpa, left);
    defer gpa.free(left_key);
    const right_key = try allocPortablePathKey(gpa, right);
    defer gpa.free(right_key);
    return pathKeysOverlap(left_key, right_key);
}

pub const PortablePathSetViolation = enum {
    none,
    duplicate,
    overlap,
};

fn portableKeyIndexLess(keys: []const []u8, left: usize, right: usize) bool {
    return std.mem.order(u8, keys[left], keys[right]) == .lt;
}

fn asciiLowerByte(c: u8) u8 {
    return std.ascii.toLower(c);
}

fn asciiFoldLess(a: []const u8, b: []const u8) bool {
    const len = @min(a.len, b.len);
    for (0..len) |i| {
        const ca = asciiLowerByte(a[i]);
        const cb = asciiLowerByte(b[i]);
        if (ca != cb) return ca < cb;
    }
    return a.len < b.len;
}

fn asciiFoldEql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        if (asciiLowerByte(ca) != asciiLowerByte(cb)) return false;
    }
    return true;
}

fn asciiFoldStartsWith(path: []const u8, prefix: []const u8) bool {
    if (path.len < prefix.len) return false;
    for (prefix, 0..) |pc, i| {
        if (asciiLowerByte(path[i]) != asciiLowerByte(pc)) return false;
    }
    return true;
}

fn asciiPathIndexLess(paths: []const []const u8, left: usize, right: usize) bool {
    return asciiFoldLess(paths[left], paths[right]);
}

fn scanAsciiPathSet(paths: []const []const u8, ordered: []usize) PortablePathSetViolation {
    var saw_duplicate = false;
    var saw_overlap = false;
    for (ordered, 0..) |index, position| {
        const key = paths[index];
        var next_position = position + 1;
        while (next_position < ordered.len and asciiFoldStartsWith(paths[ordered[next_position]], key)) : (next_position += 1) {
            const candidate = paths[ordered[next_position]];
            if (asciiFoldEql(candidate, key)) {
                saw_duplicate = true;
            } else if (candidate.len > key.len and candidate[key.len] == '/') {
                saw_overlap = true;
            }
        }
    }
    if (saw_duplicate) return .duplicate;
    if (saw_overlap) return .overlap;
    return .none;
}

/// Detect folded duplicate file keys and file-vs-directory overlap in a path
/// set. Runs in sorted-key order rather than quadratic input order and accepts
/// arbitrary path lengths. Exact byte-prefix continuations that are not segment
/// boundaries (for example `aa-x` below `aa`) do not overlap.
pub fn findPortablePathSetViolation(gpa: std.mem.Allocator, paths: []const []const u8) std.mem.Allocator.Error!PortablePathSetViolation {
    if (paths.len < 2) return .none;

    var all_ascii = true;
    for (paths) |path| {
        if (!isAscii(path)) {
            all_ascii = false;
            break;
        }
    }
    if (all_ascii) {
        var small_ordered: [128]usize = undefined;
        if (paths.len <= small_ordered.len) {
            const ordered = small_ordered[0..paths.len];
            for (ordered, 0..) |*slot, i| slot.* = i;
            std.mem.sort(usize, ordered, paths, asciiPathIndexLess);
            return scanAsciiPathSet(paths, ordered);
        }
        const ordered = try gpa.alloc(usize, paths.len);
        defer gpa.free(ordered);
        for (ordered, 0..) |*slot, i| slot.* = i;
        std.mem.sort(usize, ordered, paths, asciiPathIndexLess);
        return scanAsciiPathSet(paths, ordered);
    }

    const keys = try allocPortablePathKeys(gpa, paths);
    defer freePortablePathKeys(gpa, keys);

    const ordered = try gpa.alloc(usize, paths.len);
    defer gpa.free(ordered);
    for (ordered, 0..) |*slot, i| slot.* = i;
    std.mem.sort(usize, ordered, keys, portableKeyIndexLess);

    var saw_duplicate = false;
    var saw_overlap = false;
    for (ordered, 0..) |index, position| {
        const key = keys[index];
        var next_position = position + 1;
        // Every folded key beginning with `key` is contiguous in sorted key
        // order. Non-boundary continuations do not themselves overlap, but
        // scanning must continue through them because a boundary child may
        // sort later inside the same byte-prefix run.
        while (next_position < ordered.len and std.mem.startsWith(u8, keys[ordered[next_position]], key)) : (next_position += 1) {
            const candidate = keys[ordered[next_position]];
            if (std.mem.eql(u8, candidate, key)) {
                saw_duplicate = true;
            } else if (candidate.len > key.len and candidate[key.len] == '/') {
                saw_overlap = true;
            }
        }
    }
    if (saw_duplicate) return .duplicate;
    if (saw_overlap) return .overlap;
    return .none;
}

fn normalizedScalars(input: []const u8, stage_a: []u21, stage_b: []u21) KeyError![]const u21 {
    // 1. NFD(input): decode UTF-8, canonically decompose, canonically order.
    var len_a: usize = 0;
    const view = std.unicode.Utf8View.init(input) catch return error.InvalidUtf8;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        try appendCanonDecomp(cp, stage_a, &len_a);
    }
    canonicallyOrder(stage_a[0..len_a]);

    // 2. portableFullCaseFold(stage_a) -> stage_b.
    var len_b: usize = 0;
    for (stage_a[0..len_a]) |cp| {
        try appendCaseFold(cp, stage_b, &len_b);
    }

    // 3. NFD(stage_b) -> stage_a: canonically decompose again and canonically order.
    len_a = 0;
    for (stage_b[0..len_b]) |cp| {
        try appendCanonDecomp(cp, stage_a, &len_a);
    }
    canonicallyOrder(stage_a[0..len_a]);
    return stage_a[0..len_a];
}

fn encodeNormalizedScalars(scalars: []const u21, out: []u8) KeyError![]const u8 {
    var out_len: usize = 0;
    for (scalars) |cp| {
        const enc_len = std.unicode.utf8CodepointSequenceLength(cp) catch unreachable;
        if (out_len + enc_len > out.len) return error.BufferTooSmall;
        _ = std.unicode.utf8Encode(cp, out[out_len .. out_len + enc_len]) catch unreachable;
        out_len += enc_len;
    }
    return out[0..out_len];
}

noinline fn writePortableKeyUnicode(input: []const u8, out: []u8) KeyError![]const u8 {
    var stage_a: [max_scratch_scalars]u21 = undefined;
    var stage_b: [max_scratch_scalars]u21 = undefined;
    const scalars = try normalizedScalars(input, stage_a[0..], stage_b[0..]);
    return encodeNormalizedScalars(scalars, out);
}

fn appendScalar(cp: u21, buf: []u21, len: *usize) KeyError!void {
    if (len.* >= buf.len) return error.BufferTooSmall;
    buf[len.*] = cp;
    len.* += 1;
}

fn appendCanonDecomp(cp: u21, buf: []u21, len: *usize) KeyError!void {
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

fn appendCaseFold(cp: u21, buf: []u21, len: *usize) KeyError!void {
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

test "allocator path keys handle arbitrary lengths and segment-wise overlap" {
    const gpa = std.testing.allocator;

    var lower: [600]u8 = undefined;
    var upper: [600]u8 = undefined;
    for (0..300) |i| {
        @memcpy(lower[i * 2 .. i * 2 + 2], "å");
        @memcpy(upper[i * 2 .. i * 2 + 2], "Å");
    }
    try std.testing.expect(try portablePathsEqual(gpa, &lower, &upper));

    var long_ascii: [1200]u8 = @splat('a');
    var long_ascii_upper: [1200]u8 = @splat('A');
    long_ascii[599] = '/';
    long_ascii_upper[599] = '/';
    try std.testing.expect(try portablePathsEqual(gpa, &long_ascii, &long_ascii_upper));

    // U+0390 is the worst measured UTF-8 expansion in this pipeline: two input
    // bytes become six key bytes. Exercise it beyond the 255-byte entity-id
    // ceiling so the dynamic capacity proof remains covered.
    var expanding: [900]u8 = undefined;
    for (0..450) |i| @memcpy(expanding[i * 2 .. i * 2 + 2], "ΐ");
    const expanded = try allocPortableKey(gpa, &expanding);
    defer gpa.free(expanded);
    try std.testing.expectEqual(@as(usize, 2700), expanded.len);

    const parent = try allocPortablePathKey(gpa, "Assets/å");
    defer gpa.free(parent);
    const child = try allocPortablePathKey(gpa, "assets/Å/image.png");
    defer gpa.free(child);
    const sibling = try allocPortablePathKey(gpa, "assets/å-image.png");
    defer gpa.free(sibling);
    try std.testing.expect(pathKeysOverlap(parent, child));
    try std.testing.expect(!pathKeysOverlap(parent, sibling));
}

test "portable path set scanner classifies duplicates overlap and safe siblings" {
    const gpa = std.testing.allocator;

    try std.testing.expectEqual(.duplicate, try findPortablePathSetViolation(gpa, &.{ "index.html", "INDEX.HTML" }));
    try std.testing.expectEqual(.duplicate, try findPortablePathSetViolation(gpa, &.{ "ss.txt", "ß.txt" }));
    try std.testing.expectEqual(.overlap, try findPortablePathSetViolation(gpa, &.{ "aa", "aa-x", "aa/file" }));
    try std.testing.expectEqual(.overlap, try findPortablePathSetViolation(gpa, &.{ "ÅSSETS", "åssets/x.png" }));
    try std.testing.expectEqual(.none, try findPortablePathSetViolation(gpa, &.{ "aa-x", "aa/file" }));
    try std.testing.expectEqual(.none, try findPortablePathSetViolation(gpa, &.{ "meta-discovery.xml", "meta/discovery.xml/index.html" }));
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
