//! Maintainer-only Unicode 17.0.0 table generator for `src/unicode_caseless_tables.zig`.
//!
//! Reads locally downloaded UCD 17.0.0 `CaseFolding.txt` and `UnicodeData.txt`,
//! verifies their pinned SHA-256 digests, and writes static Zig tables for:
//!   - full case folding (statuses `C` and `F` only, excluding `S` and `T`) plus
//!     the single NTFS portability supplement `U+0131 -> U+0069`,
//!   - recursively expanded canonical decompositions (excluding compatibility
//!     decompositions marked with `<tag>` and excluding algorithmic Hangul syllables),
//!   - non-zero Canonical_Combining_Class (`ccc`) merged into contiguous ranges.

const std = @import("std");
const Io = std.Io;

pub const unicode_version = "17.0.0";
pub const case_folding_url = "https://www.unicode.org/Public/17.0.0/ucd/CaseFolding.txt";
pub const case_folding_sha256 = "ff8d8fefbf123574205085d6714c36149eb946d717a0c585c27f0f4ef58c4183";
pub const unicode_data_url = "https://www.unicode.org/Public/17.0.0/ucd/UnicodeData.txt";
pub const unicode_data_sha256 = "2e1efc1dcb59c575eedf5ccae60f95229f706ee6d031835247d843c11d96470c";

const hangul_s_base: u21 = 0xAC00;
const hangul_s_end: u21 = 0xD7A3;

const Options = struct {
    case_folding_path: ?[]const u8 = null,
    unicode_data_path: ?[]const u8 = null,
    out_path: []const u8 = "src/unicode_caseless_tables.zig",
    help: bool = false,
};

const Mapping = struct {
    cp: u21,
    seq: [4]u21 = @splat(0),
    len: u8 = 0,
};

const CccEntry = struct {
    cp: u21,
    ccc: u8,
};

const CccRange = struct {
    first: u21,
    last: u21,
    ccc: u8,
};

const ParsedTables = struct {
    case_folds: []Mapping,
    canon_decomps: []Mapping,
    ccc_ranges: []CccRange,

    fn deinit(self: *ParsedTables, gpa: std.mem.Allocator) void {
        gpa.free(self.case_folds);
        gpa.free(self.canon_decomps);
        gpa.free(self.ccc_ranges);
    }
};

fn parseOptions(args: []const []const u8) !Options {
    var opts: Options = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            opts.help = true;
        } else if (std.mem.startsWith(u8, arg, "--case-folding=")) {
            opts.case_folding_path = arg["--case-folding=".len..];
        } else if (std.mem.eql(u8, arg, "--case-folding")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            opts.case_folding_path = args[i];
        } else if (std.mem.startsWith(u8, arg, "--unicode-data=")) {
            opts.unicode_data_path = arg["--unicode-data=".len..];
        } else if (std.mem.eql(u8, arg, "--unicode-data")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            opts.unicode_data_path = args[i];
        } else if (std.mem.startsWith(u8, arg, "--out=")) {
            opts.out_path = arg["--out=".len..];
        } else if (std.mem.eql(u8, arg, "--out")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            opts.out_path = args[i];
        } else {
            return error.UnknownFlag;
        }
    }
    return opts;
}

fn printUsage() void {
    std.debug.print(
        \\boris-ucd-tablegen — generate Unicode 17.0.0 portable case-fold tables
        \\
        \\Usage:
        \\  zig build --build-file tools/ucd-tablegen/build.zig run -- \
        \\    --case-folding PATH/CaseFolding.txt \
        \\    --unicode-data PATH/UnicodeData.txt \
        \\    [--out src/unicode_caseless_tables.zig]
        \\
        \\Pinned inputs (Unicode 17.0.0):
        \\  {s}
        \\    sha256: {s}
        \\  {s}
        \\    sha256: {s}
        \\
    , .{ case_folding_url, case_folding_sha256, unicode_data_url, unicode_data_sha256 });
}

fn sha256Hex(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

fn parseHexCp(raw: []const u8) !u21 {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0) return error.InvalidCodepoint;
    const val = std.fmt.parseInt(u32, trimmed, 16) catch return error.InvalidCodepoint;
    if (val > 0x10FFFF or (val >= 0xD800 and val <= 0xDFFF)) return error.InvalidCodepoint;
    return @intCast(val);
}

fn parseCaseFolding(gpa: std.mem.Allocator, content: []const u8) ![]Mapping {
    var list: std.ArrayList(Mapping) = .empty;
    errdefer list.deinit(gpa);

    var has_dotless_i = false;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const no_comment = if (std.mem.indexOfScalar(u8, raw_line, '#')) |idx| raw_line[0..idx] else raw_line;
        const line = std.mem.trim(u8, no_comment, " \t\r");
        if (line.len == 0) continue;

        var fields = std.mem.splitScalar(u8, line, ';');
        const cp_field = fields.next() orelse return error.MalformedCaseFolding;
        const status_field = fields.next() orelse return error.MalformedCaseFolding;
        const mapping_field = fields.next() orelse return error.MalformedCaseFolding;

        const status = std.mem.trim(u8, status_field, " \t");
        if (!std.mem.eql(u8, status, "C") and !std.mem.eql(u8, status, "F")) {
            continue;
        }

        const cp = try parseHexCp(cp_field);
        if (cp == 0x0131) has_dotless_i = true;

        var entry: Mapping = .{ .cp = cp };
        var tokens = std.mem.tokenizeAny(u8, mapping_field, " \t");
        while (tokens.next()) |tok| {
            if (entry.len >= 3) return error.CaseFoldTooLong;
            const target = try parseHexCp(tok);
            if (target == 0) return error.UnexpectedNulMapping;
            entry.seq[entry.len] = target;
            entry.len += 1;
        }
        if (entry.len == 0) return error.MalformedCaseFolding;
        try list.append(gpa, entry);
    }

    // Documented NTFS portability supplement: U+0131 (LATIN SMALL LETTER DOTLESS I) -> U+0069 ('i').
    if (has_dotless_i) return error.UnexpectedDotlessIMapping;
    try list.append(gpa, .{
        .cp = 0x0131,
        .seq = .{ 0x0069, 0, 0, 0 },
        .len = 1,
    });

    std.mem.sort(Mapping, list.items, {}, struct {
        fn less(_: void, a: Mapping, b: Mapping) bool {
            return a.cp < b.cp;
        }
    }.less);

    for (list.items, 0..) |item, idx| {
        if (idx > 0 and list.items[idx - 1].cp >= item.cp) return error.DuplicateCaseFold;
    }

    return try list.toOwnedSlice(gpa);
}

fn parseUnicodeData(gpa: std.mem.Allocator, content: []const u8) !struct {
    canon_decomps: []Mapping,
    ccc_ranges: []CccRange,
} {
    var direct_decomps: std.AutoHashMapUnmanaged(u21, Mapping) = .empty;
    defer direct_decomps.deinit(gpa);
    var decomp_keys: std.ArrayList(u21) = .empty;
    defer decomp_keys.deinit(gpa);

    var ccc_entries: std.ArrayList(CccEntry) = .empty;
    defer ccc_entries.deinit(gpa);

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0) continue;

        var fields = std.mem.splitScalar(u8, line, ';');
        const cp_field = fields.next() orelse return error.MalformedUnicodeData;
        const name_field = fields.next() orelse return error.MalformedUnicodeData;
        _ = fields.next() orelse return error.MalformedUnicodeData; // General_Category
        const ccc_field = fields.next() orelse return error.MalformedUnicodeData;
        _ = fields.next() orelse return error.MalformedUnicodeData; // Bidi_Class
        const decomp_field = fields.next() orelse return error.MalformedUnicodeData;

        const ccc = std.fmt.parseInt(u8, std.mem.trim(u8, ccc_field, " \t"), 10) catch return error.MalformedUnicodeData;
        const decomp_trim = std.mem.trim(u8, decomp_field, " \t");

        const is_range = std.mem.endsWith(u8, name_field, ", First>") or std.mem.endsWith(u8, name_field, ", Last>");
        if (is_range) {
            if (ccc != 0 or decomp_trim.len != 0) return error.UnexpectedRangeProperty;
            continue;
        }

        const cp = try parseHexCp(cp_field);

        if (ccc != 0) {
            try ccc_entries.append(gpa, .{ .cp = cp, .ccc = ccc });
        }

        if (decomp_trim.len != 0 and decomp_trim[0] != '<') {
            var entry: Mapping = .{ .cp = cp };
            var tokens = std.mem.tokenizeAny(u8, decomp_trim, " \t");
            while (tokens.next()) |tok| {
                if (entry.len >= 2) return error.DirectDecompTooLong;
                const target = try parseHexCp(tok);
                if (target == 0) return error.UnexpectedNulMapping;
                if (target >= hangul_s_base and target <= hangul_s_end) return error.UnexpectedHangulTarget;
                entry.seq[entry.len] = target;
                entry.len += 1;
            }
            if (entry.len == 0) return error.MalformedUnicodeData;
            if (try direct_decomps.fetchPut(gpa, cp, entry) != null) return error.DuplicateDecomp;
            try decomp_keys.append(gpa, cp);
        }
    }

    // Recursively expand every canonical decomposition so runtime NFD needs no recursion.
    std.mem.sort(u21, decomp_keys.items, {}, struct {
        fn less(_: void, a: u21, b: u21) bool {
            return a < b;
        }
    }.less);

    var expanded = try gpa.alloc(Mapping, decomp_keys.items.len);
    errdefer gpa.free(expanded);
    for (decomp_keys.items, 0..) |cp, i| {
        var out: Mapping = .{ .cp = cp };
        try expandCanonical(&direct_decomps, cp, &out, 0);
        if (out.len == 0) return error.EmptyExpansion;
        expanded[i] = out;
    }

    // Merge contiguous identical-CCC code points into compact sorted ranges.
    std.mem.sort(CccEntry, ccc_entries.items, {}, struct {
        fn less(_: void, a: CccEntry, b: CccEntry) bool {
            return a.cp < b.cp;
        }
    }.less);
    var ranges: std.ArrayList(CccRange) = .empty;
    errdefer ranges.deinit(gpa);
    for (ccc_entries.items) |e| {
        if (ranges.items.len > 0) {
            const last = &ranges.items[ranges.items.len - 1];
            if (last.last == e.cp) return error.DuplicateCcc;
            if (last.last + 1 == e.cp and last.ccc == e.ccc) {
                last.last = e.cp;
                continue;
            }
        }
        try ranges.append(gpa, .{ .first = e.cp, .last = e.cp, .ccc = e.ccc });
    }

    return .{
        .canon_decomps = expanded,
        .ccc_ranges = try ranges.toOwnedSlice(gpa),
    };
}

fn expandCanonical(
    direct: *const std.AutoHashMapUnmanaged(u21, Mapping),
    cp: u21,
    out: *Mapping,
    depth: u8,
) !void {
    if (depth > 8) return error.DecompCycle;
    if (direct.get(cp)) |d| {
        for (d.seq[0..d.len]) |sub| {
            try expandCanonical(direct, sub, out, depth + 1);
        }
        return;
    }
    if (out.len >= out.seq.len) return error.ExpandedDecompTooLong;
    out.seq[out.len] = cp;
    out.len += 1;
}

fn parseAll(gpa: std.mem.Allocator, case_folding_bytes: []const u8, unicode_data_bytes: []const u8) !ParsedTables {
    const case_folds = try parseCaseFolding(gpa, case_folding_bytes);
    errdefer gpa.free(case_folds);
    const ud = try parseUnicodeData(gpa, unicode_data_bytes);
    return .{
        .case_folds = case_folds,
        .canon_decomps = ud.canon_decomps,
        .ccc_ranges = ud.ccc_ranges,
    };
}

fn renderZigSource(gpa: std.mem.Allocator, tables: ParsedTables) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    var cf_pool: std.ArrayList(u21) = .empty;
    defer cf_pool.deinit(gpa);
    var decomp_pool: std.ArrayList(u21) = .empty;
    defer decomp_pool.deinit(gpa);

    try out.appendSlice(gpa,
        \\//! GENERATED FILE — DO NOT EDIT BY HAND.
        \\//!
        \\//! Unicode 17.0.0 tables for Boris portable filesystem case-fold identity matching.
        \\//!
        \\//! Pinned inputs:
        \\//!   - CaseFolding.txt:
        \\//!       URL:    https://www.unicode.org/Public/17.0.0/ucd/CaseFolding.txt
        \\//!       SHA256: ff8d8fefbf123574205085d6714c36149eb946d717a0c585c27f0f4ef58c4183
        \\//!   - UnicodeData.txt:
        \\//!       URL:    https://www.unicode.org/Public/17.0.0/ucd/UnicodeData.txt
        \\//!       SHA256: 2e1efc1dcb59c575eedf5ccae60f95229f706ee6d031835247d843c11d96470c
        \\//!
        \\//! Case-folding policy:
        \\//!   - Unicode CaseFolding.txt statuses C and F only (excludes S and T).
        \\//!   - Plus one documented NTFS portability supplement: U+0131 (dotless ı) -> U+0069 ('i').
        \\//! Canonical-decomposition policy:
        \\//!   - UnicodeData.txt canonical decompositions only (excludes <...> compatibility
        \\//!     decompositions), pre-expanded recursively. Hangul syllables U+AC00..U+D7A3 are
        \\//!     decomposed algorithmically in `src/unicode_caseless.zig`.
        \\//!
        \\//! Regenerate with:
        \\//!   zig build --build-file tools/ucd-tablegen/build.zig run -- \
        \\//!     --case-folding <path>/CaseFolding.txt \
        \\//!     --unicode-data <path>/UnicodeData.txt \
        \\//!     --out src/unicode_caseless_tables.zig
        \\
        \\pub const unicode_version = "17.0.0";
        \\pub const case_folding_url = "https://www.unicode.org/Public/17.0.0/ucd/CaseFolding.txt";
        \\pub const case_folding_sha256 = "ff8d8fefbf123574205085d6714c36149eb946d717a0c585c27f0f4ef58c4183";
        \\pub const unicode_data_url = "https://www.unicode.org/Public/17.0.0/ucd/UnicodeData.txt";
        \\pub const unicode_data_sha256 = "2e1efc1dcb59c575eedf5ccae60f95229f706ee6d031835247d843c11d96470c";
        \\
        \\pub const SeqEntry = struct {
        \\    cp: u21,
        \\    offset: u16,
        \\    len: u8,
        \\};
        \\
        \\pub const CccRange = struct {
        \\    first: u21,
        \\    last: u21,
        \\    ccc: u8,
        \\};
        \\
        \\pub const case_fold_index = [_]SeqEntry{
        \\
    );

    for (tables.case_folds) |entry| {
        const offset = cf_pool.items.len;
        if (offset + entry.len > std.math.maxInt(u16)) return error.PoolOverflow;
        try cf_pool.appendSlice(gpa, entry.seq[0..entry.len]);
        try out.print(gpa, "    .{{ .cp = 0x{X:0>4}, .offset = {d}, .len = {d} }},\n", .{
            @as(u32, entry.cp),
            offset,
            entry.len,
        });
    }
    try out.appendSlice(gpa, "};\n\npub const case_fold_data = [_]u21{\n");
    try appendCodepointPool(&out, gpa, cf_pool.items);
    try out.appendSlice(gpa, "};\n\npub const canon_decomp_index = [_]SeqEntry{\n");

    for (tables.canon_decomps) |entry| {
        const offset = decomp_pool.items.len;
        if (offset + entry.len > std.math.maxInt(u16)) return error.PoolOverflow;
        try decomp_pool.appendSlice(gpa, entry.seq[0..entry.len]);
        try out.print(gpa, "    .{{ .cp = 0x{X:0>4}, .offset = {d}, .len = {d} }},\n", .{
            @as(u32, entry.cp),
            offset,
            entry.len,
        });
    }
    try out.appendSlice(gpa, "};\n\npub const canon_decomp_data = [_]u21{\n");
    try appendCodepointPool(&out, gpa, decomp_pool.items);
    try out.appendSlice(gpa, "};\n\npub const ccc_ranges = [_]CccRange{\n");

    for (tables.ccc_ranges) |r| {
        try out.print(gpa, "    .{{ .first = 0x{X:0>4}, .last = 0x{X:0>4}, .ccc = {d} }},\n", .{
            @as(u32, r.first),
            @as(u32, r.last),
            r.ccc,
        });
    }
    try out.appendSlice(gpa, "};\n");

    return try out.toOwnedSlice(gpa);
}

fn appendCodepointPool(out: *std.ArrayList(u8), gpa: std.mem.Allocator, pool: []const u21) !void {
    var i: usize = 0;
    while (i < pool.len) {
        try out.appendSlice(gpa, "   ");
        const end = @min(i + 8, pool.len);
        while (i < end) : (i += 1) {
            try out.print(gpa, " 0x{X:0>6},", .{@as(u32, pool[i])});
        }
        try out.append(gpa, '\n');
    }
}

fn readWholeFile(io: Io, gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    var file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var reader = file.reader(io, &.{});
    return try reader.interface.allocRemaining(gpa, .unlimited);
}

pub fn main(init: std.process.Init) u8 {
    const gpa = init.gpa;
    const cold = init.arena.allocator();
    const args_z = init.minimal.args.toSlice(cold) catch {
        std.debug.print("ucd-tablegen: unable to read process arguments\n", .{});
        return 2;
    };
    var args: std.ArrayList([]const u8) = .empty;
    defer args.deinit(cold);
    args.ensureTotalCapacity(cold, args_z.len) catch return 2;
    for (args_z) |arg| args.appendAssumeCapacity(arg);

    const opts = parseOptions(args.items) catch |err| {
        std.debug.print("ucd-tablegen: {s}\n", .{@errorName(err)});
        printUsage();
        return 2;
    };
    if (opts.help) {
        printUsage();
        return 0;
    }
    const cf_path = opts.case_folding_path orelse {
        std.debug.print("ucd-tablegen: missing --case-folding PATH\n", .{});
        printUsage();
        return 2;
    };
    const ud_path = opts.unicode_data_path orelse {
        std.debug.print("ucd-tablegen: missing --unicode-data PATH\n", .{});
        printUsage();
        return 2;
    };

    const cf_bytes = readWholeFile(init.io, gpa, cf_path) catch |err| {
        std.debug.print("ucd-tablegen: failed reading {s}: {s}\n", .{ cf_path, @errorName(err) });
        return 3;
    };
    defer gpa.free(cf_bytes);

    const ud_bytes = readWholeFile(init.io, gpa, ud_path) catch |err| {
        std.debug.print("ucd-tablegen: failed reading {s}: {s}\n", .{ ud_path, @errorName(err) });
        return 3;
    };
    defer gpa.free(ud_bytes);

    const cf_digest = sha256Hex(cf_bytes);
    if (!std.mem.eql(u8, &cf_digest, case_folding_sha256)) {
        std.debug.print(
            "ucd-tablegen: CaseFolding.txt SHA-256 mismatch\n  expected: {s}\n  actual:   {s}\n",
            .{ case_folding_sha256, cf_digest },
        );
        return 1;
    }

    const ud_digest = sha256Hex(ud_bytes);
    if (!std.mem.eql(u8, &ud_digest, unicode_data_sha256)) {
        std.debug.print(
            "ucd-tablegen: UnicodeData.txt SHA-256 mismatch\n  expected: {s}\n  actual:   {s}\n",
            .{ unicode_data_sha256, ud_digest },
        );
        return 1;
    }

    var tables = parseAll(gpa, cf_bytes, ud_bytes) catch |err| {
        std.debug.print("ucd-tablegen: parse failed: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer tables.deinit(gpa);

    const rendered = renderZigSource(gpa, tables) catch |err| {
        std.debug.print("ucd-tablegen: render failed: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer gpa.free(rendered);

    Io.Dir.cwd().writeFile(init.io, .{ .sub_path = opts.out_path, .data = rendered }) catch |err| {
        std.debug.print("ucd-tablegen: failed writing {s}: {s}\n", .{ opts.out_path, @errorName(err) });
        return 3;
    };

    std.debug.print(
        "ucd-tablegen: wrote {s} (Unicode {s}: case_fold={d}, canon_decomp={d}, ccc_ranges={d})\n",
        .{ opts.out_path, unicode_version, tables.case_folds.len, tables.canon_decomps.len, tables.ccc_ranges.len },
    );
    return 0;
}

test "parseCaseFolding selects C+F only, excludes S and T, and adds U+0131 supplement" {
    const gpa = std.testing.allocator;
    const sample =
        \\# comment
        \\0049; C; 0069; # LATIN CAPITAL LETTER I
        \\0049; T; 0131; # LATIN CAPITAL LETTER I (Turkic — must exclude)
        \\00DF; F; 0073 0073; # LATIN SMALL LETTER SHARP S
        \\1E9E; F; 0073 0073; # LATIN CAPITAL LETTER SHARP S
        \\1E9E; S; 00DF; # simple — must exclude
        \\0130; F; 0069 0307; # LATIN CAPITAL LETTER I WITH DOT ABOVE
        \\0130; T; 0069; # Turkic — must exclude
        \\
    ;
    const cf = try parseCaseFolding(gpa, sample);
    defer gpa.free(cf);

    // 0049, 00DF, 0130, 0131 (supplement), 1E9E -> 5 entries
    try std.testing.expectEqual(@as(usize, 5), cf.len);
    try std.testing.expectEqual(@as(u21, 0x0049), cf[0].cp);
    try std.testing.expectEqual(@as(u8, 1), cf[0].len);
    try std.testing.expectEqual(@as(u21, 0x0069), cf[0].seq[0]);

    try std.testing.expectEqual(@as(u21, 0x00DF), cf[1].cp);
    try std.testing.expectEqual(@as(u8, 2), cf[1].len);
    try std.testing.expectEqual(@as(u21, 0x0073), cf[1].seq[0]);
    try std.testing.expectEqual(@as(u21, 0x0073), cf[1].seq[1]);

    try std.testing.expectEqual(@as(u21, 0x0130), cf[2].cp);
    try std.testing.expectEqual(@as(u8, 2), cf[2].len);
    try std.testing.expectEqual(@as(u21, 0x0069), cf[2].seq[0]);
    try std.testing.expectEqual(@as(u21, 0x0307), cf[2].seq[1]);

    try std.testing.expectEqual(@as(u21, 0x0131), cf[3].cp);
    try std.testing.expectEqual(@as(u8, 1), cf[3].len);
    try std.testing.expectEqual(@as(u21, 0x0069), cf[3].seq[0]);

    try std.testing.expectEqual(@as(u21, 0x1E9E), cf[4].cp);
    try std.testing.expectEqual(@as(u8, 2), cf[4].len);
}

test "parseUnicodeData expands canonical decompositions recursively, excludes compatibility, merges CCC ranges" {
    const gpa = std.testing.allocator;
    const sample =
        \\00B2;SUPERSCRIPT TWO;No;0;EN;<super> 0032;;2;2;N;SUPERSCRIPT DIGIT TWO;;;;
        \\00C5;LATIN CAPITAL LETTER A WITH RING ABOVE;Lu;0;L;0041 030A;;;;N;LATIN CAPITAL LETTER A RING;;;00E5;
        \\0300;COMBINING GRAVE ACCENT;Mn;230;NSM;;;;;N;NON-SPACING GRAVE;;;;
        \\0301;COMBINING ACUTE ACCENT;Mn;230;NSM;;;;;N;NON-SPACING ACUTE;;;;
        \\0327;COMBINING CEDILLA;Mn;202;NSM;;;;;N;NON-SPACING CEDILLA;;;;
        \\212B;ANGSTROM SIGN;Lu;0;L;00C5;;;;N;ANGSTROM UNIT;;;;
        \\AC00;<Hangul Syllable, First>;Lo;0;L;;;;;N;;;;;
        \\D7A3;<Hangul Syllable, Last>;Lo;0;L;;;;;N;;;;;
        \\D800;<Non Private Use High Surrogate, First>;Cs;0;L;;;;;N;;;;;
        \\DB7F;<Non Private Use High Surrogate, Last>;Cs;0;L;;;;;N;;;;;
        \\
    ;
    const ud = try parseUnicodeData(gpa, sample);
    defer gpa.free(ud.canon_decomps);
    defer gpa.free(ud.ccc_ranges);

    // 00B2 (<super>) must be excluded; 00C5 and 212B (expanded to 0041 030A) included.
    try std.testing.expectEqual(@as(usize, 2), ud.canon_decomps.len);
    try std.testing.expectEqual(@as(u21, 0x00C5), ud.canon_decomps[0].cp);
    try std.testing.expectEqualSlices(u21, &.{ 0x0041, 0x030A }, ud.canon_decomps[0].seq[0..ud.canon_decomps[0].len]);
    try std.testing.expectEqual(@as(u21, 0x212B), ud.canon_decomps[1].cp);
    try std.testing.expectEqualSlices(u21, &.{ 0x0041, 0x030A }, ud.canon_decomps[1].seq[0..ud.canon_decomps[1].len]);

    // 0300..0301 merge to one ccc=230 range; 0327 stays separate ccc=202.
    try std.testing.expectEqual(@as(usize, 2), ud.ccc_ranges.len);
    try std.testing.expectEqual(CccRange{ .first = 0x0300, .last = 0x0301, .ccc = 230 }, ud.ccc_ranges[0]);
    try std.testing.expectEqual(CccRange{ .first = 0x0327, .last = 0x0327, .ccc = 202 }, ud.ccc_ranges[1]);
}
