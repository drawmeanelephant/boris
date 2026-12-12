//! Tests moved verbatim from compile.zig's test region (2 tests).
//! Wiring: trailing import block in compile.zig (the `test-compile` root).

const std = @import("std");
const Io = std.Io;
const page_mod = @import("page.zig");
const parser = @import("parser.zig");
const render = @import("render.zig");
const assemble = @import("assemble.zig");
const scanner = @import("scanner.zig");
const identity = @import("identity.zig");
const cache = @import("cache.zig");
const dependency = @import("dependency.zig");
const target_mod = @import("target.zig");
const graph_mod = @import("graph.zig");
const diag = @import("diag.zig");
const html_nav = @import("html_nav.zig");
const html_relations = @import("html_relations.zig");
const html_toc = @import("html_toc.zig");
const html_body = @import("html_body.zig");
const include_mod = @import("include.zig");
const wikilink = @import("wikilink.zig");
const doclink = @import("doclink.zig");
const json_out = @import("json_out.zig");
const pipeline = @import("pipeline.zig");
const theme_mod = @import("theme.zig");
const layout_select = @import("layout_select.zig");
const textile = @import("textile.zig");
const cooklang_seam = @import("cooklang_seam.zig");
const content_asset = @import("content_asset.zig");
const source_io = @import("source_io.zig");
const source_provider = @import("source_provider.zig");
const artifact_sink = @import("artifact_sink.zig");
const search_index = @import("search_index.zig");
const site_url = @import("site_url.zig");
const github_pages = @import("github_pages.zig");
const sitemap = @import("sitemap.zig");
const standard_site = @import("standard_site.zig");
const standard_site_emit = @import("standard_site_emit.zig");
const nostr_emit = @import("nostr_emit.zig");
const link_audit = @import("link_audit.zig");
const publication_location = @import("publication_location.zig");
const artifact_inventory = @import("artifact_inventory.zig");
const publication_checks = @import("publication_checks.zig");
const publication_claims = @import("publication_claims.zig");
const publication_touches = @import("publication_touches.zig");
const publication_evidence_state = @import("publication_evidence_state.zig");
const publication_proof_pack = @import("publication_proof_pack.zig");
const timings = @import("timings.zig");
const compile_stage = @import("compile_stage.zig");
const compile_cache = @import("compile_cache.zig");
const compile_heading = @import("compile_heading.zig");

// Byte-identity aliases: bodies below call these bare, exactly as they
// did when they lived inside compile.zig.
const compile = @import("compile.zig");
const PageDb = compile.PageDb;
const compilePages = compile.compilePages;
const loadAndPromote = compile.loadAndPromote;
const loadLayoutOnce = compile.loadLayoutOnce;

const kit = @import("compile_test_kit.zig");

const readTargetPayload = kit.readTargetPayload;
const writeTreeFile = kit.writeTreeFile;

fn freeVerificationSurfaces(gpa: std.mem.Allocator, surfaces: standard_site.VerificationSurfaces) void {
    gpa.free(surfaces.well_known.content);
    gpa.free(surfaces.well_known.required_public_url);
    if (surfaces.well_known.project_path) |path| gpa.free(path);
    for (surfaces.document_links) |link| {
        gpa.free(link.page);
        gpa.free(link.href);
    }
    gpa.free(surfaces.document_links);
}

const VerificationFixture = struct {
    config: standard_site.TargetConfig,
    projection: standard_site.Projection,
    surfaces: standard_site.VerificationSurfaces,

    fn init(gpa: std.mem.Allocator, base_path: []const u8, pages: []const standard_site.PageInput) !VerificationFixture {
        const root_site = base_path.len == 0;
        const base_url = if (root_site) "https://example.com/" else "https://example.com/docs/";
        var config: standard_site.TargetConfig = .{
            .location = try standard_site.parseLocation(gpa, base_url, "https://example.com", base_path),
            .did = try gpa.dupe(u8, "did:plc:testtesttesttesttest"),
        };
        errdefer config.deinit(gpa);
        var projection = try standard_site.project(gpa, .{
            .config = &config,
            .site_title = "Boris",
            .pages = pages,
        });
        errdefer projection.deinit(gpa);
        const surfaces = try standard_site.verificationSurfaces(gpa, &config, &projection);
        errdefer freeVerificationSurfaces(gpa, surfaces);
        return .{ .config = config, .projection = projection, .surfaces = surfaces };
    }

    fn deinit(self: *VerificationFixture, gpa: std.mem.Allocator) void {
        freeVerificationSurfaces(gpa, self.surfaces);
        self.projection.deinit(gpa);
        self.config.deinit(gpa);
    }
};

fn appendVerificationPageInputs(gpa: std.mem.Allocator, db: *const PageDb, page_inputs: *std.ArrayList(standard_site.PageInput)) !void {
    for (db.items()) |p| {
        try page_inputs.append(gpa, .{
            .entity_id = p.entity_id,
            .output_path = p.output_path,
            .title = p.title,
            .status = if (p.status) |s| switch (s) {
                .published => .published,
                .archived => .archived,
                .draft => .draft,
            } else .none,
            .published_at = p.published_at,
            .summary = p.summary,
            .tags = p.tags,
        });
    }
}

test "standard-site verification emits head links, well-known file, and report" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-standard-site-emit", .{tmp.sub_path});
    defer gpa.free(work);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);

    try writeTreeFile(io, work, "layouts/main.html",
        \\<!DOCTYPE html>
        \\<html>
        \\<head>
        \\  <title>{{title}}</title>
        \\  {{head}}
        \\</head>
        \\<body>{{content}}</body>
        \\</html>
        \\
    );
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\id: index
        \\title: Home
        \\published_at: 2026-08-15T00:00:00Z
        \\summary: The front page.
        \\---
        \\# Home
        \\
    );
    try writeTreeFile(io, work, "content/guide.md",
        \\---
        \\title: Guide
        \\published_at: 2026-08-15T00:00:00Z
        \\summary: The guide.
        \\---
        \\# Guide
        \\
    );
    try writeTreeFile(io, work, "content/draft.md",
        \\---
        \\title: Draft
        \\status: draft
        \\---
        \\# Draft
        \\
    );

    var layout_arena = std.heap.ArenaAllocator.init(gpa);
    defer layout_arena.deinit();
    const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());
    try std.testing.expect(layout.has_head);

    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    var db = PageDb.init(gpa, retain_arena.allocator());
    defer db.deinit();
    try loadAndPromote(io, gpa, &db, content);

    var page_inputs: std.ArrayList(standard_site.PageInput) = .empty;
    defer page_inputs.deinit(gpa);
    for (db.items()) |p| {
        try page_inputs.append(gpa, .{
            .entity_id = p.entity_id,
            .output_path = p.output_path,
            .title = p.title,
            .status = if (p.status) |s| switch (s) {
                .published => .published,
                .archived => .archived,
                .draft => .draft,
            } else .none,
            .published_at = p.published_at,
            .summary = p.summary,
            .tags = p.tags,
        });
    }

    var config: standard_site.TargetConfig = .{
        .location = try standard_site.parseLocation(gpa, "https://example.com/", "https://example.com", ""),
        .did = try gpa.dupe(u8, "did:plc:testtesttesttesttest"),
    };
    defer config.deinit(gpa);
    var projection = try standard_site.project(gpa, .{
        .config = &config,
        .site_title = "Boris",
        .pages = page_inputs.items,
    });
    defer projection.deinit(gpa);
    const surfaces = try standard_site.verificationSurfaces(gpa, &config, &projection);
    defer {
        gpa.free(surfaces.well_known.content);
        gpa.free(surfaces.well_known.required_public_url);
        if (surfaces.well_known.project_path) |path| gpa.free(path);
        for (surfaces.document_links) |link| {
            gpa.free(link.page);
            gpa.free(link.href);
        }
        gpa.free(surfaces.document_links);
    }
    const vctx: standard_site_emit.VerificationContext = .{ .surfaces = &surfaces, .projection = &projection };
    const social: @import("head_metadata.zig").Declaration = .{ .enabled = true, .base_url = "https://example.com" };
    const ncfg: nostr_emit.HeadConfig = .{
        .pubkey = "a695f6b60119d9521934a691347d9f78e8770b56da16bb255ee286ddf9fda919",
        .articles = &.{"index"},
        .relays = &.{"wss://relay.example.test"},
    };

    const stats = try compilePages(io, gpa, &db, layout, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
        .standard_site_verification = &vctx,
        .head = &social,
        .nostr_head = &ncfg,
    });
    try std.testing.expectEqual(@as(usize, 3), stats.pages_written);

    // Eligible pages carry the exact document AT-URI in <head>, never the body.
    const index_html = try readTargetPayload(io, gpa, dist, "index.html");
    defer gpa.free(index_html);
    const index_at_uri = standard_site_emit.documentAtUri(gpa, &surfaces, "index").?;
    try std.testing.expect(std.mem.indexOf(u8, index_html, index_at_uri) != null);
    const head_open = std.mem.indexOf(u8, index_html, "<head>").?;
    const body_open = std.mem.indexOf(u8, index_html, "<body>").?;
    const link_pos = std.mem.indexOf(u8, index_html, "site.standard.document").?;
    try std.testing.expect(link_pos > head_open and link_pos < body_open);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "nostr:naddr") != null);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "property=\"og:url\" content=\"https://example.com/index.html\"") != null);

    // The well-known file matches the configured publication location.
    const well_known_bytes = try readTargetPayload(io, gpa, dist, standard_site.well_known_path);
    defer gpa.free(well_known_bytes);
    try std.testing.expectEqualStrings(projection.publication.at_uri, well_known_bytes);

    // The report records emitted documents (never ineligible drafts).
    const report_json = try readTargetPayload(io, gpa, dist, standard_site_emit.report_output_path);
    defer gpa.free(report_json);
    try std.testing.expect(std.mem.indexOf(u8, report_json, "\"emitted\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, report_json, "\"index\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, report_json, "\"draft\"") == null);
}

test "standard-site base-path build records limited and reports missing head slots" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-standard-site-limited", .{tmp.sub_path});
    defer gpa.free(work);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);

    // Layout deliberately omits the compiler-owned {{head}} slot.
    try writeTreeFile(io, work, "layouts/main.html",
        \\<html>
        \\<head><title>{{title}}</title></head>
        \\<body>{{content}}</body>
        \\</html>
        \\
    );
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\published_at: 2026-08-15T00:00:00Z
        \\summary: The front page.
        \\---
        \\# Home
        \\
    );

    var layout_arena = std.heap.ArenaAllocator.init(gpa);
    defer layout_arena.deinit();
    const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());
    try std.testing.expect(!layout.has_head);

    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    var db = PageDb.init(gpa, retain_arena.allocator());
    defer db.deinit();
    try loadAndPromote(io, gpa, &db, content);

    var page_inputs: std.ArrayList(standard_site.PageInput) = .empty;
    defer page_inputs.deinit(gpa);
    for (db.items()) |p| {
        try page_inputs.append(gpa, .{
            .entity_id = p.entity_id,
            .output_path = p.output_path,
            .title = p.title,
            .status = if (p.status) |s| switch (s) {
                .published => .published,
                .archived => .archived,
                .draft => .draft,
            } else .none,
            .published_at = p.published_at,
            .summary = p.summary,
            .tags = p.tags,
        });
    }

    var config: standard_site.TargetConfig = .{
        .location = try standard_site.parseLocation(gpa, "https://example.com/repo/", "https://example.com", "/repo"),
        .did = try gpa.dupe(u8, "did:plc:testtesttesttesttest"),
    };
    defer config.deinit(gpa);
    var projection = try standard_site.project(gpa, .{
        .config = &config,
        .site_title = "Boris",
        .pages = page_inputs.items,
    });
    defer projection.deinit(gpa);
    const surfaces = try standard_site.verificationSurfaces(gpa, &config, &projection);
    defer {
        gpa.free(surfaces.well_known.content);
        gpa.free(surfaces.well_known.required_public_url);
        if (surfaces.well_known.project_path) |path| gpa.free(path);
        for (surfaces.document_links) |link| {
            gpa.free(link.page);
            gpa.free(link.href);
        }
        gpa.free(surfaces.document_links);
    }
    const vctx: standard_site_emit.VerificationContext = .{ .surfaces = &surfaces, .projection = &projection };

    var collector = diag.Collector.init(gpa, io);
    defer collector.deinit();

    var first_rec = timings.Recorder.init(io);
    const stats = try compilePages(io, gpa, &db, layout, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
        .standard_site_verification = &vctx,
        .diagnostics = &collector,
        .timings = &first_rec,
    });
    try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
    try std.testing.expectEqual(@as(u64, 15), first_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 15), first_rec.counters[@backingInt(timings.Counter.output_hashes)]);

    var second_rec = timings.Recorder.init(io);
    const stats_second = try compilePages(io, gpa, &db, layout, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
        .standard_site_verification = &vctx,
        .timings = &second_rec,
    });
    try std.testing.expectEqual(@as(usize, 1), stats_second.pages_written);
    try std.testing.expectEqual(@as(u64, 17), second_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 15), second_rec.counters[@backingInt(timings.Counter.output_hashes)]);

    // The base-path limitation is explicit: no plausible public well-known
    // file, the exact bytes preserved as a sideband artifact, and the
    // report records `limited` plus the missing-head `not_verified` page.
    try std.testing.expectError(error.FileNotFound, readTargetPayload(io, gpa, dist, standard_site.well_known_path));
    const sideband = try readTargetPayload(io, gpa, dist, standard_site_emit.sideband_output_path);
    defer gpa.free(sideband);
    try std.testing.expectEqualStrings(projection.publication.at_uri, sideband);

    const report_json = try readTargetPayload(io, gpa, dist, standard_site_emit.report_output_path);
    defer gpa.free(report_json);
    try std.testing.expect(std.mem.indexOf(u8, report_json, "\"limited\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, report_json, "\"not_verified\"") != null);

    // Layouts that omit {{head}} are reported so absence is never silent.
    var saw_head_warning = false;
    for (collector.list.items) |d| {
        if (d.code == .EVERIFICATIONHEAD and d.severity == .warning) saw_head_warning = true;
    }
    try std.testing.expect(saw_head_warning);
}

test "standard-site limited transition rejects a symlinked well-known parent" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/standard-site-limited-symlink", .{tmp.sub_path});

    try writeTreeFile(io, work, "layouts/main.html", "<html><head>{{head}}</head><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\published_at: 2026-08-15T00:00:00Z
        \\summary: The front page.
        \\---
        \\# Home
        \\
    );
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const layout_path = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work});

    var layout_arena = std.heap.ArenaAllocator.init(gpa);
    defer layout_arena.deinit();
    const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());
    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    var db = PageDb.init(gpa, retain_arena.allocator());
    defer db.deinit();
    try loadAndPromote(io, gpa, &db, content);
    var page_inputs: std.ArrayList(standard_site.PageInput) = .empty;
    defer page_inputs.deinit(gpa);
    try appendVerificationPageInputs(gpa, &db, &page_inputs);

    var root_fixture = try VerificationFixture.init(gpa, "", page_inputs.items);
    defer root_fixture.deinit(gpa);
    const root_ctx: standard_site_emit.VerificationContext = .{
        .surfaces = &root_fixture.surfaces,
        .projection = &root_fixture.projection,
    };
    _ = try compilePages(io, gpa, &db, layout, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &root_ctx,
    });
    const emitted = try readTargetPayload(io, gpa, dist, standard_site.well_known_path);
    defer gpa.free(emitted);
    try std.testing.expectEqualStrings(root_fixture.projection.publication.at_uri, emitted);

    const well_known_parent = try std.fmt.allocPrint(a, "{s}/.well-known", .{dist});
    try cwd.deleteTree(io, well_known_parent);
    const victim_bytes = "Victim\n";
    try writeTreeFile(io, work, "victim-dir/site.standard.publication", victim_bytes);
    cwd.symLink(io, "../victim-dir", well_known_parent, .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    var limited_fixture = try VerificationFixture.init(gpa, "/docs", page_inputs.items);
    defer limited_fixture.deinit(gpa);
    const limited_ctx: standard_site_emit.VerificationContext = .{
        .surfaces = &limited_fixture.surfaces,
        .projection = &limited_fixture.projection,
    };
    try std.testing.expectError(error.TargetOutputSymlink, compilePages(io, gpa, &db, layout, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &limited_ctx,
    }));

    const victim_path = try std.fmt.allocPrint(a, "{s}/victim-dir/site.standard.publication", .{work});
    const victim_after = try kit.readAllFile(io, cwd, victim_path, gpa);
    defer gpa.free(victim_after);
    try std.testing.expectEqualStrings(victim_bytes, victim_after);
}

test "standard-site emitted well-known is current output during static cleanup" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/standard-site-static-transition", .{tmp.sub_path});

    try writeTreeFile(io, work, "layouts/main.html", "<html><head>{{head}}</head><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\published_at: 2026-08-15T00:00:00Z
        \\summary: The front page.
        \\---
        \\# Home
        \\
    );
    const static_bytes = "Static\n";
    try writeTreeFile(io, work, "static/.well-known/site.standard.publication", static_bytes);
    try writeTreeFile(io, work, "static/retired.txt", "Retired\n");
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const layout_path = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work});
    const static_dir = try std.fmt.allocPrint(a, "{s}/static", .{work});

    var layout_arena = std.heap.ArenaAllocator.init(gpa);
    defer layout_arena.deinit();
    const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());
    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    var db = PageDb.init(gpa, retain_arena.allocator());
    defer db.deinit();
    try loadAndPromote(io, gpa, &db, content);
    var page_inputs: std.ArrayList(standard_site.PageInput) = .empty;
    defer page_inputs.deinit(gpa);
    try appendVerificationPageInputs(gpa, &db, &page_inputs);

    var limited_fixture = try VerificationFixture.init(gpa, "/docs", page_inputs.items);
    defer limited_fixture.deinit(gpa);
    const limited_ctx: standard_site_emit.VerificationContext = .{
        .surfaces = &limited_fixture.surfaces,
        .projection = &limited_fixture.projection,
    };
    _ = try compilePages(io, gpa, &db, layout, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .static_dir = static_dir,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &limited_ctx,
    });
    const static_committed = try readTargetPayload(io, gpa, dist, standard_site.well_known_path);
    defer gpa.free(static_committed);
    try std.testing.expectEqualStrings(static_bytes, static_committed);

    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/.well-known/site.standard.publication", .{static_dir}));
    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/retired.txt", .{static_dir}));

    var root_fixture = try VerificationFixture.init(gpa, "", page_inputs.items);
    defer root_fixture.deinit(gpa);
    const root_ctx: standard_site_emit.VerificationContext = .{
        .surfaces = &root_fixture.surfaces,
        .projection = &root_fixture.projection,
    };
    _ = try compilePages(io, gpa, &db, layout, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .static_dir = static_dir,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &root_ctx,
    });

    const emitted = try readTargetPayload(io, gpa, dist, standard_site.well_known_path);
    defer gpa.free(emitted);
    try std.testing.expectEqualStrings(root_fixture.projection.publication.at_uri, emitted);
    try std.testing.expectError(error.FileNotFound, readTargetPayload(io, gpa, dist, "retired.txt"));

    const owner = try readTargetPayload(io, gpa, dist, standard_site_emit.ownership_path);
    defer gpa.free(owner);
    try std.testing.expectEqualStrings("emitted\n", owner);
    const report_json = try readTargetPayload(io, gpa, dist, standard_site_emit.report_output_path);
    defer gpa.free(report_json);
    try std.testing.expect(std.mem.indexOf(u8, report_json, "\"status\": \"emitted\"") != null);
}

test "standard-site evidence artifacts are current outputs during stale static cleanup" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/standard-site-evidence-cleanup", .{tmp.sub_path});

    try writeTreeFile(io, work, "layout.html", "<html><head>{{head}}</head><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\published_at: 2026-08-15T00:00:00Z
        \\summary: The front page.
        \\---
        \\# Home
        \\
    );
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const layout_path = try std.fmt.allocPrint(a, "{s}/layout.html", .{work});
    const page_inputs = [_]standard_site.PageInput{.{
        .entity_id = "index",
        .output_path = "index.html",
        .title = "Home",
        .status = .published,
        .published_at = "2026-08-15T00:00:00Z",
        .summary = "The front page.",
    }};

    var fixture = try VerificationFixture.init(gpa, "/docs", &page_inputs);
    defer fixture.deinit(gpa);
    const ctx: standard_site_emit.VerificationContext = .{
        .surfaces = &fixture.surfaces,
        .projection = &fixture.projection,
    };
    const options: compile.CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &ctx,
    };
    _ = try compile.compileHtmlSite(io, gpa, options);

    const owner_before = try readTargetPayload(io, gpa, dist, standard_site_emit.ownership_path);
    defer gpa.free(owner_before);
    const report_before = try readTargetPayload(io, gpa, dist, standard_site_emit.report_output_path);
    defer gpa.free(report_before);
    const sideband_before = try readTargetPayload(io, gpa, dist, standard_site_emit.sideband_output_path);
    defer gpa.free(sideband_before);

    // A forged-but-schema-valid prior inventory must not make static cleanup
    // delete evidence artifacts committed by the current Standard.site producer.
    const inventory_path = try std.fmt.allocPrint(a, "{s}/_boris/proof/artifacts.json", .{dist});
    const inventory = try cwd.readFileAlloc(io, inventory_path, gpa, .unlimited);
    defer gpa.free(inventory);
    const array_open = "  \"artifacts\": [\n";
    const array_pos = std.mem.indexOf(u8, inventory, array_open) orelse return error.TestUnexpectedResult;
    const insert_at = array_pos + array_open.len;

    const forged = [_]struct { path: []const u8, bytes: []const u8 }{
        .{ .path = standard_site_emit.sideband_output_path, .bytes = sideband_before },
        .{ .path = standard_site_emit.report_output_path, .bytes = report_before },
        .{ .path = standard_site_emit.ownership_path, .bytes = owner_before },
    };
    var tampered: std.ArrayList(u8) = .empty;
    defer tampered.deinit(gpa);
    try tampered.appendSlice(gpa, inventory[0..insert_at]);
    for (forged) |record| {
        const digest = cache.hexDigest(cache.hashBytes(record.bytes));
        const record_json = try std.fmt.allocPrint(gpa,
            \\    {{
            \\      "path": "{s}",
            \\      "kind": "static-file",
            \\      "producer": "static-files",
            \\      "required": true,
            \\      "status": "committed",
            \\      "bytes": {d},
            \\      "sha256": "{s}",
            \\      "format_version": null,
            \\      "dimensions": null,
            \\      "semantics": "static",
            \\      "advertised": null
            \\    }},
            \\
        , .{ record.path, record.bytes.len, &digest });
        defer gpa.free(record_json);
        try tampered.appendSlice(gpa, record_json);
    }
    try tampered.appendSlice(gpa, inventory[insert_at..]);
    try cwd.writeFile(io, .{ .sub_path = inventory_path, .data = tampered.items });

    _ = try compile.compileHtmlSite(io, gpa, options);

    const owner_after = try readTargetPayload(io, gpa, dist, standard_site_emit.ownership_path);
    defer gpa.free(owner_after);
    try std.testing.expectEqualStrings(owner_before, owner_after);
    const report_after = try readTargetPayload(io, gpa, dist, standard_site_emit.report_output_path);
    defer gpa.free(report_after);
    try std.testing.expectEqualStrings(report_before, report_after);
    const sideband_after = try readTargetPayload(io, gpa, dist, standard_site_emit.sideband_output_path);
    defer gpa.free(sideband_after);
    try std.testing.expectEqualStrings(sideband_before, sideband_after);
}

test "standard-site limited cleanup preserves a static handoff" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/standard-site-static-handoff", .{tmp.sub_path});

    try writeTreeFile(io, work, "layout.html", "<html><head>{{head}}</head><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\published_at: 2026-08-15T00:00:00Z
        \\summary: The front page.
        \\---
        \\# Home
        \\
    );
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const layout_path = try std.fmt.allocPrint(a, "{s}/layout.html", .{work});
    const static_dir = try std.fmt.allocPrint(a, "{s}/static", .{work});
    const page_inputs = [_]standard_site.PageInput{.{
        .entity_id = "index",
        .output_path = "index.html",
        .title = "Home",
        .status = .published,
        .published_at = "2026-08-15T00:00:00Z",
        .summary = "The front page.",
    }};

    var root_fixture = try VerificationFixture.init(gpa, "", &page_inputs);
    defer root_fixture.deinit(gpa);
    const root_ctx: standard_site_emit.VerificationContext = .{
        .surfaces = &root_fixture.surfaces,
        .projection = &root_fixture.projection,
    };
    var limited_fixture = try VerificationFixture.init(gpa, "/docs", &page_inputs);
    defer limited_fixture.deinit(gpa);
    const limited_ctx: standard_site_emit.VerificationContext = .{
        .surfaces = &limited_fixture.surfaces,
        .projection = &limited_fixture.projection,
    };

    _ = try compile.compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &root_ctx,
    });
    const emitted = try readTargetPayload(io, gpa, dist, standard_site.well_known_path);
    defer gpa.free(emitted);
    try std.testing.expectEqualStrings(root_fixture.projection.publication.at_uri, emitted);

    _ = try compile.compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &limited_ctx,
    });
    try std.testing.expectError(error.FileNotFound, readTargetPayload(io, gpa, dist, standard_site.well_known_path));

    _ = try compile.compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &root_ctx,
    });
    const static_bytes = "Static\n";
    try writeTreeFile(io, work, "static/.well-known/site.standard.publication", static_bytes);
    _ = try compile.compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .static_dir = static_dir,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &limited_ctx,
    });

    const handed_off = try readTargetPayload(io, gpa, dist, standard_site.well_known_path);
    defer gpa.free(handed_off);
    try std.testing.expectEqualStrings(static_bytes, handed_off);
    const owner = try readTargetPayload(io, gpa, dist, standard_site_emit.ownership_path);
    defer gpa.free(owner);
    try std.testing.expectEqualStrings("limited\n", owner);
}

test "standard-site limited cleanup preserves foreign replacement bytes" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/standard-site-foreign-bytes", .{tmp.sub_path});

    try writeTreeFile(io, work, "layout.html", "<html><head>{{head}}</head><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\published_at: 2026-08-15T00:00:00Z
        \\summary: The front page.
        \\---
        \\# Home
        \\
    );
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const layout_path = try std.fmt.allocPrint(a, "{s}/layout.html", .{work});
    const page_inputs = [_]standard_site.PageInput{.{
        .entity_id = "index",
        .output_path = "index.html",
        .title = "Home",
        .status = .published,
        .published_at = "2026-08-15T00:00:00Z",
        .summary = "The front page.",
    }};

    var root_fixture = try VerificationFixture.init(gpa, "", &page_inputs);
    defer root_fixture.deinit(gpa);
    const root_ctx: standard_site_emit.VerificationContext = .{
        .surfaces = &root_fixture.surfaces,
        .projection = &root_fixture.projection,
    };
    var limited_fixture = try VerificationFixture.init(gpa, "/docs", &page_inputs);
    defer limited_fixture.deinit(gpa);
    const limited_ctx: standard_site_emit.VerificationContext = .{
        .surfaces = &limited_fixture.surfaces,
        .projection = &limited_fixture.projection,
    };

    _ = try compile.compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &root_ctx,
    });

    const foreign_bytes = "Foreign deployment bytes\n";
    try writeTreeFile(io, work, "dist/.well-known/site.standard.publication", foreign_bytes);
    _ = try compile.compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &limited_ctx,
    });

    const after = try readTargetPayload(io, gpa, dist, standard_site.well_known_path);
    defer gpa.free(after);
    try std.testing.expectEqualStrings(foreign_bytes, after);
}

test "standard-site emitted well-known rejects a simultaneous static producer" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/standard-site-static-collision", .{tmp.sub_path});

    try writeTreeFile(io, work, "layout.html", "<html><head>{{head}}</head><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\published_at: 2026-08-15T00:00:00Z
        \\summary: The front page.
        \\---
        \\# Home
        \\
    );
    try writeTreeFile(io, work, "static/.well-known/site.standard.publication", "Static\n");
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const layout_path = try std.fmt.allocPrint(a, "{s}/layout.html", .{work});
    const static_dir = try std.fmt.allocPrint(a, "{s}/static", .{work});
    const page_inputs = [_]standard_site.PageInput{.{
        .entity_id = "index",
        .output_path = "index.html",
        .title = "Home",
        .status = .published,
        .published_at = "2026-08-15T00:00:00Z",
        .summary = "The front page.",
    }};

    var root_fixture = try VerificationFixture.init(gpa, "", &page_inputs);
    defer root_fixture.deinit(gpa);
    const root_ctx: standard_site_emit.VerificationContext = .{
        .surfaces = &root_fixture.surfaces,
        .projection = &root_fixture.projection,
    };
    const options: compile.CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .static_dir = static_dir,
        .incremental = true,
        .quiet = true,
        .standard_site_verification = &root_ctx,
    };

    try std.testing.expectError(error.StaticPathCollision, compile.compileHtmlSite(io, gpa, options));
    try std.testing.expectError(error.FileNotFound, cwd.statFile(io, dist, .{}));

    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/static/.well-known/site.standard.publication", .{work}));
    _ = try compile.compileHtmlSite(io, gpa, options);
    const emitted = try readTargetPayload(io, gpa, dist, standard_site.well_known_path);
    defer gpa.free(emitted);
    try std.testing.expectEqualStrings(root_fixture.projection.publication.at_uri, emitted);
}
