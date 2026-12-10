//! Content-addressed cache for Doctor's compact per-page HTML analysis.
//!
//! Publication checks must still open, count, and hash every committed HTML
//! payload. When that post-commit digest matches a cache entry, the scan and
//! rendered-search reduction derived from those exact bytes may be reused
//! instead of reparsing the payload. The cache is strictly incremental-build
//! bookkeeping: malformed or incompatible bytes are ignored, and storage is
//! best-effort.

const std = @import("std");
const Io = std.Io;
const doctor = @import("doctor.zig");
const search_index = @import("search_index.zig");

const magic = "BORISDA1";
const checksum_bytes = 8;
const max_cache_bytes: usize = 128 * 1024 * 1024;
const max_string_bytes: usize = 64 * 1024 * 1024;
const min_entry_bytes: usize = 64 + 1 + 4 + 4;
const min_id_bytes: usize = 4 + 8 + 4 + 4 + 1;
const min_reference_bytes: usize = 4 + 4 + 8 + 4 + 4 + 1;
const min_section_bytes: usize = 1 + 4 * 4;
pub const cache_dir_sub_path = ".boris-cache/doctor-analysis";

pub const Cache = struct {
    source_bytes: []const u8 = &.{},
    entries: std.AutoHashMapUnmanaged([64]u8, doctor.PageAnalysis) = .empty,

    pub fn lookup(self: *const Cache, digest: [64]u8) ?doctor.PageAnalysis {
        return self.entries.get(digest);
    }
};

fn cacheSubPath(gpa: std.mem.Allocator, target_name: []const u8) ?[]u8 {
    if (target_name.len == 0) return null;
    for (target_name) |c| {
        if (c == '/' or c == '\\' or c == 0) return null;
    }
    if (std.mem.eql(u8, target_name, ".") or std.mem.eql(u8, target_name, "..")) return null;
    return std.fmt.allocPrint(gpa, cache_dir_sub_path ++ "/{s}.bin", .{target_name}) catch null;
}

fn appendInt(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, comptime T: type, value: T) !void {
    var bytes: [@divExact(@typeInfo(T).int.bits, 8)]u8 = undefined;
    std.mem.writeInt(T, &bytes, value, .little);
    try buf.appendSlice(gpa, &bytes);
}

fn appendString(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, value: []const u8) !void {
    try appendInt(buf, gpa, u32, std.math.cast(u32, value.len) orelse return error.FileTooBig);
    try buf.appendSlice(gpa, value);
}

fn ownerCode(owner: doctor.Owner) u8 {
    return switch (owner) {
        .content => 0,
        .theme => 1,
        .publication => 2,
        .configuration => 3,
        .unknown => 4,
    };
}

fn ownerFromCode(code: u8) ?doctor.Owner {
    return switch (code) {
        0 => .content,
        1 => .theme,
        2 => .publication,
        3 => .configuration,
        4 => .unknown,
        else => null,
    };
}

fn appendAnalysis(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, digest: [64]u8, analysis: doctor.PageAnalysis) !void {
    try buf.appendSlice(gpa, &digest);
    var flags: u8 = 0;
    if (analysis.root != null) flags |= 1;
    if (analysis.search_document != null) flags |= 2;
    if (analysis.search_index_failed) flags |= 4;
    if (analysis.search_title_is_path) flags |= 8;
    try buf.append(gpa, flags);

    if (analysis.root) |root| {
        try appendInt(buf, gpa, u64, @intCast(root.start));
        try appendInt(buf, gpa, u64, @intCast(root.end));
    }

    try appendInt(buf, gpa, u32, std.math.cast(u32, analysis.ids.len) orelse return error.FileTooBig);
    for (analysis.ids) |id| {
        try appendString(buf, gpa, id.value);
        try appendInt(buf, gpa, u64, @intCast(id.offset));
        try appendInt(buf, gpa, u32, id.line);
        try appendInt(buf, gpa, u32, id.column);
        try buf.append(gpa, ownerCode(id.owner));
    }

    try appendInt(buf, gpa, u32, std.math.cast(u32, analysis.references.len) orelse return error.FileTooBig);
    for (analysis.references) |reference| {
        try appendString(buf, gpa, reference.target);
        try appendString(buf, gpa, reference.attribute);
        try appendInt(buf, gpa, u64, @intCast(reference.offset));
        try appendInt(buf, gpa, u32, reference.line);
        try appendInt(buf, gpa, u32, reference.column);
        try buf.append(gpa, ownerCode(reference.owner));
    }

    if (analysis.search_document) |document| {
        try appendString(buf, gpa, if (analysis.search_title_is_path) &.{} else document.title);
        try appendInt(buf, gpa, u32, std.math.cast(u32, document.sections.len) orelse return error.FileTooBig);
        for (document.sections) |section| {
            try buf.append(gpa, section.level);
            try appendString(buf, gpa, section.heading);
            try appendString(buf, gpa, section.fragment);
            try appendString(buf, gpa, section.text);
            try appendString(buf, gpa, section.code);
        }
    }
}

const Reader = struct {
    bytes: []const u8,
    pos: usize = 0,

    fn take(self: *Reader, len: usize) ?[]const u8 {
        if (len > self.bytes.len - self.pos) return null;
        const result = self.bytes[self.pos .. self.pos + len];
        self.pos += len;
        return result;
    }

    fn int(self: *Reader, comptime T: type) ?T {
        const len = @divExact(@typeInfo(T).int.bits, 8);
        const bytes = self.take(len) orelse return null;
        return std.mem.readInt(T, bytes[0..len], .little);
    }

    fn string(self: *Reader) ?[]const u8 {
        const len = self.int(u32) orelse return null;
        if (len > max_string_bytes) return null;
        return self.take(len);
    }
};

fn readAnalysis(reader: *Reader, gpa: std.mem.Allocator) !struct { digest: [64]u8, analysis: doctor.PageAnalysis } {
    const digest_bytes = reader.take(64) orelse return error.InvalidCache;
    var digest: [64]u8 = undefined;
    @memcpy(&digest, digest_bytes);
    const flags = (reader.int(u8) orelse return error.InvalidCache);
    if ((flags & ~@as(u8, 15)) != 0) return error.InvalidCache;

    var analysis: doctor.PageAnalysis = .{};
    if ((flags & 1) != 0) {
        const start = reader.int(u64) orelse return error.InvalidCache;
        const end = reader.int(u64) orelse return error.InvalidCache;
        if (start > end or end > std.math.maxInt(usize)) return error.InvalidCache;
        analysis.root = .{ .start = @intCast(start), .end = @intCast(end) };
    }
    analysis.search_index_failed = (flags & 4) != 0;
    analysis.search_title_is_path = (flags & 8) != 0;

    const id_count = reader.int(u32) orelse return error.InvalidCache;
    if (id_count > (reader.bytes.len - reader.pos) / min_id_bytes) return error.InvalidCache;
    const ids = try gpa.alloc(doctor.IdOccurrence, id_count);
    for (ids) |*id| {
        const value = reader.string() orelse return error.InvalidCache;
        const offset = reader.int(u64) orelse return error.InvalidCache;
        const line = reader.int(u32) orelse return error.InvalidCache;
        const column = reader.int(u32) orelse return error.InvalidCache;
        const owner_code = reader.int(u8) orelse return error.InvalidCache;
        if (offset > std.math.maxInt(usize)) return error.InvalidCache;
        id.* = .{
            .value = value,
            .offset = @intCast(offset),
            .line = line,
            .column = column,
            .owner = ownerFromCode(owner_code) orelse return error.InvalidCache,
        };
    }
    analysis.ids = ids;

    const reference_count = reader.int(u32) orelse return error.InvalidCache;
    if (reference_count > (reader.bytes.len - reader.pos) / min_reference_bytes) return error.InvalidCache;
    const references = try gpa.alloc(doctor.Reference, reference_count);
    for (references) |*reference| {
        const target = reader.string() orelse return error.InvalidCache;
        const attribute = reader.string() orelse return error.InvalidCache;
        const offset = reader.int(u64) orelse return error.InvalidCache;
        const line = reader.int(u32) orelse return error.InvalidCache;
        const column = reader.int(u32) orelse return error.InvalidCache;
        const owner_code = reader.int(u8) orelse return error.InvalidCache;
        if (offset > std.math.maxInt(usize)) return error.InvalidCache;
        reference.* = .{
            .target = target,
            .attribute = attribute,
            .offset = @intCast(offset),
            .line = line,
            .column = column,
            .owner = ownerFromCode(owner_code) orelse return error.InvalidCache,
        };
    }
    analysis.references = references;

    if ((flags & 2) != 0) {
        const title = reader.string() orelse return error.InvalidCache;
        const section_count = reader.int(u32) orelse return error.InvalidCache;
        if (section_count > (reader.bytes.len - reader.pos) / min_section_bytes) return error.InvalidCache;
        const sections = try gpa.alloc(search_index.Section, section_count);
        for (sections) |*section| {
            const level = reader.int(u8) orelse return error.InvalidCache;
            const heading = reader.string() orelse return error.InvalidCache;
            const fragment = reader.string() orelse return error.InvalidCache;
            const text = reader.string() orelse return error.InvalidCache;
            const code = reader.string() orelse return error.InvalidCache;
            section.* = .{
                .level = level,
                .heading = heading,
                .fragment = fragment,
                .text = text,
                .code = code,
            };
        }
        analysis.search_document = .{
            .path = &.{},
            .title = title,
            .sections = sections,
        };
    }

    return .{ .digest = digest, .analysis = analysis };
}

/// Load a target's cache. Any malformed, oversized, or checksum-mismatched
/// input returns null so callers fall back to normal scanning.
pub fn load(io: Io, root: Io.Dir, gpa: std.mem.Allocator, target_name: []const u8, compiler_id: []const u8) ?Cache {
    const sub = cacheSubPath(gpa, target_name) orelse return null;
    defer gpa.free(sub);
    var file = root.openFile(io, sub, .{}) catch return null;
    defer file.close(io);
    var file_reader = file.reader(io, &.{});
    const bytes = file_reader.interface.allocRemaining(gpa, .limited(max_cache_bytes)) catch return null;
    if (bytes.len < magic.len + checksum_bytes + 4) return null;
    if (!std.mem.eql(u8, bytes[0..magic.len], magic)) return null;

    const payload = bytes[magic.len + checksum_bytes ..];
    const recorded_digest = bytes[magic.len .. magic.len + checksum_bytes];
    const actual = std.hash.XxHash3.hash(0, payload);
    var actual_bytes: [checksum_bytes]u8 = undefined;
    std.mem.writeInt(u64, &actual_bytes, actual, .little);
    if (!std.mem.eql(u8, recorded_digest, &actual_bytes)) return null;

    var reader: Reader = .{ .bytes = payload };
    const recorded_compiler_len = reader.int(u32) orelse return null;
    if (recorded_compiler_len != compiler_id.len) return null;
    const recorded_compiler = reader.take(compiler_id.len) orelse return null;
    if (!std.mem.eql(u8, compiler_id, recorded_compiler)) return null;
    const count = reader.int(u32) orelse return null;
    if (count > (reader.bytes.len - reader.pos) / min_entry_bytes) return null;
    var result: Cache = .{ .source_bytes = bytes };
    result.entries.ensureTotalCapacity(gpa, count) catch return null;
    for (0..count) |_| {
        const item = readAnalysis(&reader, gpa) catch return null;
        const gop = result.entries.getOrPutAssumeCapacity(item.digest);
        if (gop.found_existing) return null;
        gop.value_ptr.* = item.analysis;
    }
    if (reader.pos != reader.bytes.len) return null;
    return result;
}

fn digestLess(_: void, left: [64]u8, right: [64]u8) bool {
    return std.mem.order(u8, &left, &right) == .lt;
}

/// Persist the entries used for the current target. This is best-effort cache
/// bookkeeping; every failure is intentionally ignored by callers.
pub fn write(io: Io, root: Io.Dir, gpa: std.mem.Allocator, target_name: []const u8, compiler_id: []const u8, entries: *const std.AutoHashMapUnmanaged([64]u8, doctor.PageAnalysis), existing_bytes: ?[]const u8) !void {
    const sub = cacheSubPath(gpa, target_name) orelse return;
    defer gpa.free(sub);

    var keys: std.ArrayList([64]u8) = .empty;
    defer keys.deinit(gpa);
    try keys.ensureTotalCapacity(gpa, entries.count());
    var key_it = entries.iterator();
    while (key_it.next()) |entry| keys.appendAssumeCapacity(entry.key_ptr.*);
    std.mem.sort([64]u8, keys.items, {}, digestLess);

    var payload: std.ArrayList(u8) = .empty;
    defer payload.deinit(gpa);
    try appendInt(&payload, gpa, u32, std.math.cast(u32, compiler_id.len) orelse return error.FileTooBig);
    try payload.appendSlice(gpa, compiler_id);
    try appendInt(&payload, gpa, u32, std.math.cast(u32, keys.items.len) orelse return error.FileTooBig);
    for (keys.items) |digest| {
        try appendAnalysis(&payload, gpa, digest, entries.get(digest).?);
    }
    if (payload.items.len > max_cache_bytes) return error.FileTooBig;

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.appendSlice(gpa, magic);
    var digest_bytes: [checksum_bytes]u8 = undefined;
    std.mem.writeInt(u64, &digest_bytes, std.hash.XxHash3.hash(0, payload.items), .little);
    try out.appendSlice(gpa, &digest_bytes);
    try out.appendSlice(gpa, payload.items);
    if (existing_bytes) |existing| {
        if (std.mem.eql(u8, existing, out.items)) return;
    }

    var atomic = root.createFileAtomic(io, sub, .{
        .replace = true,
        .make_path = true,
    }) catch return;
    defer atomic.deinit(io);
    var writer_buffer: [4096]u8 = undefined;
    var writer = atomic.file.writer(io, &writer_buffer);
    writer.interface.writeAll(out.items) catch return;
    writer.interface.flush() catch return;
    atomic.replace(io) catch {};
}

test "empty search section round-trips through cache" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var digest: [64]u8 = undefined;
    for (&digest) |*byte| byte.* = '0';
    const sections = try gpa.alloc(search_index.Section, 1);
    sections[0] = .{ .level = 0, .heading = "", .fragment = "", .text = "", .code = "" };
    var entries: std.AutoHashMapUnmanaged([64]u8, doctor.PageAnalysis) = .empty;
    try entries.put(gpa, digest, .{
        .search_document = .{ .path = "", .title = "", .sections = sections },
    });

    try write(io, tmp.dir, gpa, "public", "boris/test", &entries, null);
    const loaded = load(io, tmp.dir, gpa, "public", "boris/test") orelse return error.TestUnexpectedResult;
    const cached = loaded.lookup(digest) orelse return error.TestUnexpectedResult;
    const document = cached.search_document orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 1), document.sections.len);
    try std.testing.expectEqual(@as(u8, 0), document.sections[0].level);
}
