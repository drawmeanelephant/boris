//! Deterministic XML Sitemap Protocol projection for published Boris HTML.

const std = @import("std");
const github_pages = @import("github_pages.zig");
const publication_location = @import("publication_location.zig");
const site_url = @import("site_url.zig");
const structured_out = @import("structured_out.zig");
const unicode_caseless = @import("unicode_caseless.zig");

const Sink = structured_out.Sink;

pub const default_output_path = "sitemap.xml";
pub const max_urls: usize = 50_000;
pub const max_uncompressed_bytes: usize = 50 * 1024 * 1024;

pub const Error = error{
    InvalidSitemapPath,
    SitemapOutputCollision,
    SitemapDuplicateUrl,
    SitemapUrlLimitExceeded,
    SitemapSizeLimitExceeded,
    SitemapPageMissing,
    OutOfMemory,
};

fn bytePathHasPrefix(path: []const u8, prefix: []const u8) bool {
    return std.mem.eql(u8, path, prefix) or
        (path.len > prefix.len and std.mem.startsWith(u8, path, prefix) and path[prefix.len] == '/');
}

fn bytePathsOverlap(left: []const u8, right: []const u8) bool {
    return bytePathHasPrefix(left, right) or bytePathHasPrefix(right, left);
}

fn validateOutputPathGrammar(path: []const u8) Error!void {
    if (path.len == 0 or path.len >= std.fs.max_path_bytes) return error.InvalidSitemapPath;
    if (!std.unicode.utf8ValidateSlice(path)) return error.InvalidSitemapPath;
    if (std.fs.path.isAbsolute(path) or path[0] == '/' or path[path.len - 1] == '/') return error.InvalidSitemapPath;
    if (std.mem.indexOfScalar(u8, path, '\\') != null) return error.InvalidSitemapPath;
    for (path) |byte| if (byte < 0x20 or byte == 0x7f) return error.InvalidSitemapPath;

    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |segment| {
        if (segment.len == 0 or std.mem.eql(u8, segment, ".") or std.mem.eql(u8, segment, "..")) {
            return error.InvalidSitemapPath;
        }
    }
}

/// Sitemap paths are target-root-relative file paths. Boris's cache and search
/// namespaces remain compiler-owned and cannot be repurposed, including under
/// Unicode portable filesystem folding and canonical equivalence.
pub fn validateOutputPath(gpa: std.mem.Allocator, path: []const u8) Error!void {
    try validateOutputPathGrammar(path);
    const key = unicode_caseless.allocPortablePathKey(gpa, path) catch return error.OutOfMemory;
    defer gpa.free(key);
    if (unicode_caseless.pathKeysOverlap(key, ".boris-cache") or unicode_caseless.pathKeysOverlap(key, "_boris/search")) {
        return error.SitemapOutputCollision;
    }
}

/// Validate ownership metadata written before portable-key hardening. This is
/// only for migration cleanup reads: it preserves the prior byte-exact reserved
/// namespace rules so an old-but-readable marker does not brick replacement or
/// removal of the output it owns. New output declarations must use
/// `validateOutputPath`.
pub fn validateHistoricalOutputPath(path: []const u8) Error!void {
    try validateOutputPathGrammar(path);
    if (bytePathsOverlap(path, ".boris-cache") or bytePathsOverlap(path, "_boris/search")) {
        return error.SitemapOutputCollision;
    }
}

/// Reject exact and file-vs-directory collisions with every output already
/// owned by pages, theme/content assets, or another structured projection.
/// Comparisons use portable filesystem keys with `/` segment-boundary prefix
/// semantics rather than byte-prefix matching.
pub fn rejectOutputCollisions(
    gpa: std.mem.Allocator,
    sitemap_path: []const u8,
    owned_paths: []const []const u8,
) Error!void {
    try validateOutputPath(gpa, sitemap_path);
    const sitemap_key = unicode_caseless.allocPortablePathKey(gpa, sitemap_path) catch return error.OutOfMemory;
    defer gpa.free(sitemap_key);
    const owned_keys = unicode_caseless.allocPortablePathKeys(gpa, owned_paths) catch return error.OutOfMemory;
    defer unicode_caseless.freePortablePathKeys(gpa, owned_keys);
    for (owned_keys) |owned_key| {
        if (unicode_caseless.pathKeysOverlap(sitemap_key, owned_key)) {
            return error.SitemapOutputCollision;
        }
    }
}

pub fn absoluteUrl(
    allocator: std.mem.Allocator,
    normalized_base: []const u8,
    output_path: []const u8,
) ![]u8 {
    var url = Sink.init(allocator);
    errdefer url.deinit();
    try url.rawTrusted("site_url.normalized admits only reviewed ASCII RFC 3986 base bytes", normalized_base);
    try url.lit("/");
    try url.uriPath(output_path);
    return try url.toOwnedSlice();
}

fn urlLess(_: void, left: []u8, right: []u8) bool {
    return std.mem.order(u8, left, right) == .lt;
}

/// Render exactly one XML Sitemap Protocol URL set containing only `<loc>`
/// metadata. `page_paths` must be the final eligible HTML output set.
fn renderWithLimits(
    allocator: std.mem.Allocator,
    raw_site_url: []const u8,
    page_paths: []const []const u8,
    url_limit: usize,
    byte_limit: usize,
) ![]u8 {
    var out = Sink.init(allocator);
    errdefer out.deinit();
    try renderInto(&out, allocator, raw_site_url, page_paths, url_limit, byte_limit);
    return try out.toOwnedSlice();
}

fn renderInto(
    out: *Sink,
    allocator: std.mem.Allocator,
    raw_site_url: []const u8,
    page_paths: []const []const u8,
    url_limit: usize,
    byte_limit: usize,
) !void {
    if (page_paths.len > url_limit) return error.SitemapUrlLimitExceeded;
    const normalized_base = try site_url.normalized(allocator, raw_site_url);
    defer allocator.free(normalized_base);

    var urls = try allocator.alloc([]u8, page_paths.len);
    var urls_filled: usize = 0;
    defer {
        for (urls[0..urls_filled]) |url| allocator.free(url);
        allocator.free(urls);
    }
    for (page_paths, 0..) |path, index| {
        urls[index] = try absoluteUrl(allocator, normalized_base, path);
        urls_filled = index + 1;
    }
    std.mem.sort([]u8, urls, {}, urlLess);
    if (urls.len > 1) {
        for (urls[1..], urls[0 .. urls.len - 1]) |current, previous| {
            if (std.mem.eql(u8, current, previous)) return error.SitemapDuplicateUrl;
        }
    }

    // Count the exact encoded bytes before emitting, including the closing tag.
    // The URL list is retained for sorting; the complete XML is not.
    var count = std.Io.Writer.Discarding.init(&.{});
    var counter = Sink.initWriter(allocator, &count.writer);
    try writeUrlset(&counter, urls);
    if (count.fullCount() > byte_limit) return error.SitemapSizeLimitExceeded;
    try writeUrlset(out, urls);
}

fn writeUrlset(out: *Sink, urls: []const []u8) !void {
    try out.lit("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    try out.lit("<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n");
    for (urls) |url| {
        try out.lit("  <url><loc>");
        try out.field(.xml_text, url);
        try out.lit("</loc></url>\n");
    }
    try out.lit("</urlset>\n");
}

pub fn render(
    allocator: std.mem.Allocator,
    raw_site_url: []const u8,
    page_paths: []const []const u8,
) ![]u8 {
    return renderWithLimits(allocator, raw_site_url, page_paths, max_urls, max_uncompressed_bytes);
}

/// Render a sitemap from the normalized publication identity. Each generated
/// `<loc>` is checked as a public URL before the XML is returned, so a future
/// emitter change cannot silently drop a project-site base path.
pub fn renderForLocation(
    allocator: std.mem.Allocator,
    location: *const github_pages.Location,
    page_paths: []const []const u8,
) ![]u8 {
    for (page_paths) |path| {
        const url = try absoluteUrl(allocator, location.base_url, path);
        defer allocator.free(url);
        try publication_location.validatePublicUrl(allocator, location, url);
    }
    return render(allocator, location.base_url, page_paths);
}

fn overlayContains(
    io: std.Io,
    staged_dir: std.Io.Dir,
    live_dir: std.Io.Dir,
    path: []const u8,
) !bool {
    if (staged_dir.openFile(io, path, .{})) |file| {
        file.close(io);
        return true;
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }
    if (live_dir.openFile(io, path, .{})) |file| {
        file.close(io);
        return true;
    } else |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    }
}

pub const StagedDigest = struct {
    bytes: usize,
    digest: [32]u8,
};

const HashingWriter = struct {
    underlying: *std.Io.Writer,
    hasher: std.crypto.hash.sha2.Sha256 = std.crypto.hash.sha2.Sha256.init(.{}),
    bytes: usize = 0,
    writer: std.Io.Writer = .{ .buffer = &.{}, .vtable = &.{ .drain = drain } },

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *@This() = @alignCast(@fieldParentPtr("writer", w));
        var written: usize = 0;
        for (data[0 .. data.len - 1]) |part| {
            if (part.len == 0) continue;
            try self.underlying.writeAll(part);
            self.hasher.update(part);
            self.bytes += part.len;
            written += part.len;
        }
        const pattern = data[data.len - 1];
        if (pattern.len > 0) {
            for (0..splat) |_| {
                try self.underlying.writeAll(pattern);
                self.hasher.update(pattern);
                self.bytes += pattern.len;
                written += pattern.len;
            }
        }
        return written;
    }

    fn finish(self: *@This()) StagedDigest {
        var digest: [32]u8 = undefined;
        self.hasher.final(&digest);
        return .{ .bytes = self.bytes, .digest = digest };
    }
};

/// Atomically stage the sitemap for `page_paths` whose presence in the
/// staged/live overlay has already been verified by the caller, returning the
/// exact byte length and SHA-256 digest of the bytes written.
pub fn writeStagedHashed(
    io: std.Io,
    allocator: std.mem.Allocator,
    staged_dir: std.Io.Dir,
    output_path: []const u8,
    raw_site_url: []const u8,
    page_paths: []const []const u8,
) !StagedDigest {
    try validateOutputPath(allocator, output_path);
    var atomic = try staged_dir.createFileAtomic(io, output_path, .{ .replace = true, .make_path = true });
    defer atomic.deinit(io);
    var buffer: [64 * 1024]u8 = undefined;
    var writer = atomic.file.writer(io, &buffer);
    var hashing: HashingWriter = .{ .underlying = &writer.interface };
    var out = Sink.initWriter(allocator, &hashing.writer);
    try renderInto(&out, allocator, raw_site_url, page_paths, max_urls, max_uncompressed_bytes);
    try writer.interface.flush();
    try atomic.replace(io);
    return hashing.finish();
}

/// Verify every selected page exists in the staged/live overlay, then stage the
/// sitemap atomically. The target publisher commits it with the HTML tree.
pub fn writeOverlay(
    io: std.Io,
    allocator: std.mem.Allocator,
    staged_dir: std.Io.Dir,
    live_dir: std.Io.Dir,
    output_path: []const u8,
    raw_site_url: []const u8,
    page_paths: []const []const u8,
) !void {
    try validateOutputPath(allocator, output_path);
    for (page_paths) |path| {
        if (!try overlayContains(io, staged_dir, live_dir, path)) return error.SitemapPageMissing;
    }
    _ = try writeStagedHashed(io, allocator, staged_dir, output_path, raw_site_url, page_paths);
}

test "sitemap XML is declaration-first, namespace-correct, escaped, Unicode-safe, and byte sorted" {
    const rendered = try render(std.testing.allocator, "https://example.test/docs&guides/", &.{
        "zeta.html",
        "index.html",
        "nested/café.html",
    });
    defer std.testing.allocator.free(rendered);
    try std.testing.expect(std.mem.startsWith(u8, rendered, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"));
    try std.testing.expect(std.mem.indexOf(u8, rendered, "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "https://example.test/docs&amp;guides/index.html") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "nested/caf%C3%A9.html") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "index.html").? < std.mem.indexOf(u8, rendered, "zeta.html").?);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "lastmod") == null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "changefreq") == null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "priority") == null);
}

test "sitemap rejects duplicate URLs and the protocol URL limit without truncation" {
    try std.testing.expectError(error.SitemapDuplicateUrl, render(
        std.testing.allocator,
        "https://example.test",
        &.{ "same.html", "same.html" },
    ));
    const over = try std.testing.allocator.alloc([]const u8, max_urls + 1);
    defer std.testing.allocator.free(over);
    @memset(over, "index.html");
    try std.testing.expectError(error.SitemapUrlLimitExceeded, render(
        std.testing.allocator,
        "https://example.test",
        over,
    ));
    try std.testing.expectError(error.SitemapSizeLimitExceeded, renderWithLimits(
        std.testing.allocator,
        "https://example.test",
        &.{"index.html"},
        max_urls,
        80,
    ));
}

test "sitemap streaming counts escaped bytes and closing tag at the exact limit" {
    const gpa = std.testing.allocator;
    const base = "https://example.test/a&b";
    const paths: []const []const u8 = &.{ "café.html", "index.html" };
    const expected = try render(gpa, base, paths);
    defer gpa.free(expected);
    const exact = try renderWithLimits(gpa, base, paths, paths.len, expected.len);
    defer gpa.free(exact);
    try std.testing.expectEqualStrings(expected, exact);
    try std.testing.expectError(error.SitemapSizeLimitExceeded, renderWithLimits(gpa, base, paths, paths.len, expected.len - 1));
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var sink = Sink.initWriter(gpa, &writer);
    try std.testing.expectError(error.SitemapSizeLimitExceeded, renderInto(&sink, gpa, base, paths, paths.len, expected.len - 1));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    try renderInto(&sink, gpa, base, paths, paths.len, expected.len);
    try std.testing.expectEqualStrings(expected, writer.buffered());
    var full = std.Io.Writer.fixed(&.{});
    var failing_sink = Sink.initWriter(gpa, &full);
    try std.testing.expectError(error.WriteFailed, renderInto(&failing_sink, gpa, base, paths, paths.len, expected.len));
}

test "sitemap overlay streams exact bytes and preserves the prior file on invalid input" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var stage = std.testing.tmpDir(.{ .iterate = true });
    defer stage.cleanup();
    var live = std.testing.tmpDir(.{});
    defer live.cleanup();
    try stage.dir.writeFile(io, .{ .sub_path = "z.html", .data = "<main>Z</main>" });
    try live.dir.writeFile(io, .{ .sub_path = "a.html", .data = "<main>A</main>" });
    const paths: []const []const u8 = &.{ "z.html", "a.html" };
    try writeOverlay(io, gpa, stage.dir, live.dir, default_output_path, "https://example.test", paths);
    const expected = try render(gpa, "https://example.test", paths);
    defer gpa.free(expected);
    try std.testing.expectError(error.SitemapDuplicateUrl, writeOverlay(
        io,
        gpa,
        stage.dir,
        live.dir,
        default_output_path,
        "https://example.test",
        &.{ "a.html", "a.html" },
    ));
    const actual = try stage.dir.readFileAlloc(io, default_output_path, gpa, .unlimited);
    defer gpa.free(actual);
    try std.testing.expectEqualStrings(expected, actual);
    var iterator = stage.dir.iterate();
    var entries: usize = 0;
    while (try iterator.next(io)) |entry| {
        entries += 1;
        try std.testing.expect(std.mem.eql(u8, entry.name, "z.html") or std.mem.eql(u8, entry.name, default_output_path));
    }
    try std.testing.expectEqual(@as(usize, 2), entries);
}

test "sitemap path validation rejects empty absolute escaping and owned paths" {
    const invalid = [_][]const u8{
        "",
        "/sitemap.xml",
        "../sitemap.xml",
        "nested/../../sitemap.xml",
        "nested/",
        "nested//sitemap.xml",
        "nested\\sitemap.xml",
        ".boris-cache/sitemap.xml",
        "_boris/search/sitemap.xml",
        "_boris",
    };
    for (invalid) |path| {
        try std.testing.expectError(
            if (std.mem.startsWith(u8, path, ".boris-cache") or std.mem.startsWith(u8, path, "_boris"))
                error.SitemapOutputCollision
            else
                error.InvalidSitemapPath,
            validateOutputPath(std.testing.allocator, path),
        );
    }
    try validateOutputPath(std.testing.allocator, "meta/discovery.xml");
    try std.testing.expectError(error.SitemapOutputCollision, validateOutputPath(std.testing.allocator, ".BORIS-CACHE/sitemap.xml"));
    try std.testing.expectError(error.SitemapOutputCollision, validateOutputPath(std.testing.allocator, "_Boris/Search/sitemap.xml"));
    try std.testing.expectError(error.SitemapOutputCollision, rejectOutputCollisions(
        std.testing.allocator,
        "meta/discovery.xml",
        &.{"meta/discovery.xml/index.html"},
    ));
    try std.testing.expectError(error.SitemapOutputCollision, rejectOutputCollisions(
        std.testing.allocator,
        "META/discovery.xml",
        &.{"meta/discovery.xml/index.html"},
    ));
    try std.testing.expectError(error.SitemapOutputCollision, rejectOutputCollisions(
        std.testing.allocator,
        "å/site.xml",
        &.{"Å/site.xml/index.html"},
    ));
    try rejectOutputCollisions(
        std.testing.allocator,
        "meta-discovery.xml",
        &.{"meta/discovery.xml/index.html"},
    );
}

test "sitemap publication locations retain project-site prefixes" {
    const pages_location_mod = @import("github_pages.zig");
    var location = try pages_location_mod.parse(
        std.testing.allocator,
        "https://owner.github.io/boris/",
        "https://owner.github.io",
        "/boris/",
    );
    defer location.deinit(std.testing.allocator);
    const rendered = try renderForLocation(std.testing.allocator, &location, &.{ "index.html", "guides/start.html" });
    defer std.testing.allocator.free(rendered);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "https://owner.github.io/boris/index.html") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "https://owner.github.io/boris/guides/start.html") != null);
}
