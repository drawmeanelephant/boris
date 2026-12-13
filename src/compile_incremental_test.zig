//! Tests moved verbatim from compile.zig's test region (8 tests).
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
const CompileOptions = compile.CompileOptions;
const CompileStats = compile.CompileStats;
const PageDb = compile.PageDb;
const compileHtmlSite = compile.compileHtmlSite;
const compilePages = compile.compilePages;
const loadAndPromote = compile.loadAndPromote;
const loadLayoutOnce = compile.loadLayoutOnce;
const readFileAlloc = compile.readFileAlloc;

const kit = @import("compile_test_kit.zig");

const readAllFile = kit.readAllFile;
const readTargetPayload = kit.readTargetPayload;
const writeTreeFile = kit.writeTreeFile;

test "incremental semantic backlink material dirties only affected relation pages" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-semantic-fp", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "theme/layouts/main.html", "<main>{{content}}</main>");
    try writeTreeFile(io, work, "theme/layouts/relations.html", "<main>{{relations}}{{backlinks}}{{content}}</main>");
    try writeTreeFile(io, work, "content/guides/source.md", "---\ntitle: Source\nrelations: [verified_by=reference/spec]\n---\n\n# Source\n");
    try writeTreeFile(io, work, "content/reference/spec.md", "---\ntitle: Specification\n---\n\n# Spec\n");
    try writeTreeFile(io, work, "content/control.md", "---\ntitle: Control\n---\n\n# Control\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/theme/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const relation_layout_path = try std.fmt.allocPrint(gpa, "{s}/theme/layouts/relations.html", .{work});
    defer gpa.free(relation_layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const rules = [_]layout_select.LayoutRule{
        .{ .kind = .id, .value = "guides/source", .layout_path = relation_layout_path },
        .{ .kind = .id, .value = "reference/spec", .layout_path = relation_layout_path },
    };
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .layout_rules = &rules,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 3), (try compileHtmlSite(io, gpa, options)).pages_written);
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, options)).pages_written);
    try writeTreeFile(io, work, "content/guides/source.md", "---\ntitle: Source\nrelations: [validated_by=reference/spec]\n---\n\n# Source\n");
    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, options)).pages_written);
}

test "F8.3 incremental: changed page expands through parent and reference reverse edges" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f8-3-page-reverse", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md", "---\ntitle: Home\n---\n\n# Home\nOriginal body.\n");
    try writeTreeFile(io, work, "content/child.md", "---\ntitle: Child\nparent: index\n---\n\n# Child\nSee [[index]].\n");
    try writeTreeFile(io, work, "content/control.md", "---\ntitle: Control\n---\n\n# Control\nIndependent.\n");

    // Cold build and unchanged control run establish a valid cache.
    for ([_]usize{ 3, 0 }) |expected_writes| {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());
        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);
        const stats = try compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
        });
        try std.testing.expectEqual(expected_writes, stats.pages_written);
    }

    // Body-only target change does not alter the child's own fingerprint
    // material. The frozen reverse parent/reference edges must still dirty it;
    // the unrelated control remains cached. Because the child re-renders to
    // identical HTML bytes, it is reused unchanged rather than rewritten.
    try writeTreeFile(io, work, "content/index.md", "---\ntitle: Home\n---\n\n# Home\nEdited body only.\n");
    {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());
        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);
        var rec = timings.Recorder.init(io);
        const stats = try compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 1), stats.pages_reused);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_rendered);
        try std.testing.expectEqual(@as(usize, 3), stats.pages_attempted);
        try std.testing.expectEqual(@as(u64, 2), rec.counters[@backingInt(timings.Counter.dirty_pages)]);
        try std.testing.expectEqual(@as(u64, 1), rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
        try std.testing.expectEqual(@as(u64, 1), rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
        try std.testing.expectEqual(@as(u64, 1), rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    }
}

test "incremental HTML build mode - full verification suite" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-m9-incremental-suite", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const full_dist = try std.fmt.allocPrint(gpa, "{s}/dist-full", .{work});
    defer gpa.free(full_dist);

    // Write initial layouts and content files
    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/alpha.md",
        \\---
        \\title: Alpha Page
        \\---
        \\# Alpha
        \\
        \\{{include includes/sidebar.md}}
        \\
    );
    try writeTreeFile(io, work, "content/beta.md",
        \\---
        \\title: Beta Page
        \\---
        \\# Beta
        \\
        \\No includes here.
        \\
    );
    try writeTreeFile(io, work, "content/includes/sidebar.md", "Sidebar {{include includes/widget.md}} content.");
    try writeTreeFile(io, work, "content/includes/widget.md", "Widget nested content.");

    // ---- 1. Cold cache / first run ----
    // This is the first incremental run: must render all pages (2) and write manifest.json
    {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());

        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);

        const stats = try compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
        });
        try std.testing.expectEqual(@as(usize, 2), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }

    // A cold incremental build must be byte-equivalent to a full build.
    {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());
        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);
        const stats = try compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = full_dist,
            .layout_path = layout_path,
            .incremental = false,
            .quiet = true,
        });
        try std.testing.expectEqual(@as(usize, 2), stats.pages_written);
    }
    {
        var inc_dir = try cwd.openDir(io, dist, .{});
        defer inc_dir.close(io);
        var full_dir = try cwd.openDir(io, full_dist, .{});
        defer full_dir.close(io);
        for ([_][]const u8{ "alpha.html", "beta.html" }) |path| {
            const incremental = try readAllFile(io, inc_dir, path, gpa);
            defer gpa.free(incremental);
            const full = try readAllFile(io, full_dir, path, gpa);
            defer gpa.free(full);
            try std.testing.expectEqualSlices(u8, full, incremental);
        }
    }

    // Verify manifest was written
    {
        var dist_dir = try cwd.openDir(io, dist, .{});
        defer dist_dir.close(io);
        const manifest_bytes = try readAllFile(io, dist_dir, ".boris-cache/manifest.json", gpa);
        defer gpa.free(manifest_bytes);
        try std.testing.expect(std.mem.indexOf(u8, manifest_bytes, cache.CACHE_FORMAT_VERSION) != null);
    }

    // ---- 2. Subsequent unchanged run ----
    // No files have changed, output exists, so zero pages should be rendered.
    {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());

        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);

        const stats = try compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
        });
        try std.testing.expectEqual(@as(usize, 0), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }

    // ---- 3. Modifying one page source ----
    // Edit beta.md. Only beta.md should re-render.
    try writeTreeFile(io, work, "content/beta.md",
        \\---
        \\title: Beta Page Edited
        \\---
        \\# Beta
        \\
        \\No includes here. Some edited content!
        \\
    );

    {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());

        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);

        const stats = try compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
        });
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }

    // ---- 4. Modifying a transitive include file ----
    // Edit content/includes/widget.md.
    // Since alpha.md depends on includes/sidebar.md which depends on includes/widget.md,
    // editing widget.md should trigger a re-render of alpha.md but NOT beta.md!
    try writeTreeFile(io, work, "content/includes/widget.md", "Widget nested content edited!");

    {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());

        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);

        const stats = try compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
        });
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }

    // ---- 5. Modifying the layout template ----
    // Changing layouts/main.html. All layout-dependent pages (both alpha and beta) must re-render.
    try writeTreeFile(io, work, "layouts/main.html", "<html><body>Layout changed! {{content}}</body></html>");

    {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());

        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);

        const stats = try compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
        });
        try std.testing.expectEqual(@as(usize, 2), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }

    // ---- 6. Page deletion cleans up output file and cache entry ----
    // Delete content/beta.md. The output file beta.html and its cache entry should be removed.
    {
        var content_dir = try cwd.openDir(io, content, .{});
        defer content_dir.close(io);
        try content_dir.deleteFile(io, "beta.md");
    }

    {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());

        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);
        try std.testing.expectEqual(@as(usize, 1), db.len());

        const stats = try compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
        });
        try std.testing.expectEqual(@as(usize, 0), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 1), stats.pages_attempted);

        // Verify beta.html output file is deleted
        var dist_dir = try cwd.openDir(io, dist, .{});
        defer dist_dir.close(io);
        try std.testing.expectError(error.FileNotFound, dist_dir.openFile(io, "beta.html", .{}));
    }

    // ---- 7. Malformed cache metadata fallback ----
    // Corrupt the manifest.json file. Run again. It should safely fall back and re-render everything (1 page left).
    {
        try writeTreeFile(io, dist, ".boris-cache/manifest.json", "{ malformed json }");
    }

    {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());

        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);

        const stats = try compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
        });
        // Falls back to cold build, so it re-renders alpha.md (1 page)
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 1), stats.pages_attempted);
    }

    // ---- 8. Fault injection: compile failure leaves manifest/output intact ----
    // Modify alpha.md to trigger a compilation error, and inject test_fail_cache_publish.
    // Verify that the failure does NOT save/publish the manifest.
    try writeTreeFile(io, work, "content/alpha.md", "Modified again!");

    {
        var layout_arena = std.heap.ArenaAllocator.init(gpa);
        defer layout_arena.deinit();
        const layout = try loadLayoutOnce(io, cwd, layout_path, layout_arena.allocator());

        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try loadAndPromote(io, gpa, &db, content);

        const res = compilePages(io, gpa, &db, layout, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .test_fail_cache_publish = true,
            .quiet = true,
        });
        try std.testing.expectError(error.TestInjectedCachePublishFailure, res);
    }
}

test "P4 cache freshness: same-size corruption, truncation, reuse, full=inc, manifest determinism" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-p4-cache-freshness", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const dist_full = try std.fmt.allocPrint(gpa, "{s}/dist-full", .{work});
    defer gpa.free(dist_full);
    const dist_inc = try std.fmt.allocPrint(gpa, "{s}/dist-inc", .{work});
    defer gpa.free(dist_inc);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/alpha.md",
        \\---
        \\title: Alpha
        \\---
        \\# Alpha
        \\
        \\Body line one.
        \\
    );
    try writeTreeFile(io, work, "content/beta.md",
        \\---
        \\title: Beta
        \\---
        \\# Beta
        \\
        \\Stable body.
        \\
    );

    const runHtml = struct {
        fn call(
            gpa_: std.mem.Allocator,
            io_: Io,
            content_: []const u8,
            dist_: []const u8,
            layout_path_: []const u8,
            incremental: bool,
        ) !CompileStats {
            const cwd_ = Io.Dir.cwd();
            var layout_arena = std.heap.ArenaAllocator.init(gpa_);
            defer layout_arena.deinit();
            const layout = try loadLayoutOnce(io_, cwd_, layout_path_, layout_arena.allocator());
            var retain_arena = std.heap.ArenaAllocator.init(gpa_);
            defer retain_arena.deinit();
            var db = PageDb.init(gpa_, retain_arena.allocator());
            defer db.deinit();
            try loadAndPromote(io_, gpa_, &db, content_);
            return try compilePages(io_, gpa_, &db, layout, .{
                .content_root = content_,
                .dist_dir = dist_,
                .layout_path = layout_path_,
                .incremental = incremental,
                .quiet = true,
            });
        }
    }.call;

    // Cold incremental build writes both pages and records output digests.
    {
        const stats = try runHtml(gpa, io, content, dist, layout_path, true);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_written);
        var dist_dir = try cwd.openDir(io, dist, .{});
        defer dist_dir.close(io);
        const man = try readAllFile(io, dist_dir, ".boris-cache/manifest.json", gpa);
        defer gpa.free(man);
        try std.testing.expect(std.mem.indexOf(u8, man, "output_digest") != null);
        try std.testing.expect(std.mem.indexOf(u8, man, cache.CACHE_FORMAT_VERSION) != null);
    }

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const alpha_clean = try readAllFile(io, dist_dir, "alpha.html", gpa);
    defer gpa.free(alpha_clean);
    try std.testing.expect(alpha_clean.len >= 2);

    // Same-size corruption must re-render only the corrupted page.
    {
        var corrupted = try gpa.dupe(u8, alpha_clean);
        defer gpa.free(corrupted);
        corrupted[0] = if (corrupted[0] == 'X') 'Y' else 'X';
        if (corrupted.len > 1) corrupted[1] = if (corrupted[1] == 'Z') 'W' else 'Z';
        const alpha_path = try std.fmt.allocPrint(gpa, "{s}/alpha.html", .{dist});
        defer gpa.free(alpha_path);
        try cwd.writeFile(io, .{ .sub_path = alpha_path, .data = corrupted });

        const stats = try runHtml(gpa, io, content, dist, layout_path, true);
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
        const restored = try readAllFile(io, dist_dir, "alpha.html", gpa);
        defer gpa.free(restored);
        try std.testing.expectEqualStrings(alpha_clean, restored);
    }

    // Truncation / replacement must re-render.
    {
        const alpha_path = try std.fmt.allocPrint(gpa, "{s}/alpha.html", .{dist});
        defer gpa.free(alpha_path);
        try cwd.writeFile(io, .{ .sub_path = alpha_path, .data = "x" });
        const stats = try runHtml(gpa, io, content, dist, layout_path, true);
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        const restored = try readAllFile(io, dist_dir, "alpha.html", gpa);
        defer gpa.free(restored);
        try std.testing.expectEqualStrings(alpha_clean, restored);
    }

    // Intact outputs are reused.
    {
        const stats = try runHtml(gpa, io, content, dist, layout_path, true);
        try std.testing.expectEqual(@as(usize, 0), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }

    // Manifest is byte-identical across two no-op incremental runs.
    {
        const man1 = try readAllFile(io, dist_dir, ".boris-cache/manifest.json", gpa);
        defer gpa.free(man1);
        const stats = try runHtml(gpa, io, content, dist, layout_path, true);
        try std.testing.expectEqual(@as(usize, 0), stats.pages_written);
        const man2 = try readAllFile(io, dist_dir, ".boris-cache/manifest.json", gpa);
        defer gpa.free(man2);
        try std.testing.expectEqualStrings(man1, man2);
    }

    // After source / include / layout edits, full and incremental trees match.
    try writeTreeFile(io, work, "content/alpha.md",
        \\---
        \\title: Alpha Edited
        \\---
        \\# Alpha
        \\
        \\Body line one edited.
        \\
    );
    try writeTreeFile(io, work, "layouts/main.html", "<html><body class=\"v2\">{{content}}</body></html>");
    try writeTreeFile(io, work, "content/includes/note.md", "shared note");
    try writeTreeFile(io, work, "content/beta.md",
        \\---
        \\title: Beta
        \\---
        \\# Beta
        \\
        \\{{include includes/note.md}}
        \\
    );

    _ = try runHtml(gpa, io, content, dist_full, layout_path, false);
    _ = try runHtml(gpa, io, content, dist_inc, layout_path, true);

    const files = [_][]const u8{ "alpha.html", "beta.html" };
    for (files) |f| {
        var dir_f = try cwd.openDir(io, dist_full, .{});
        defer dir_f.close(io);
        var dir_i = try cwd.openDir(io, dist_inc, .{});
        defer dir_i.close(io);
        const bf = try readAllFile(io, dir_f, f, gpa);
        defer gpa.free(bf);
        const bi = try readAllFile(io, dir_i, f, gpa);
        defer gpa.free(bi);
        try std.testing.expectEqualStrings(bf, bi);
    }

    // Dirty rebuild from an older cache also matches the full-tree baseline.
    {
        const stats = try runHtml(gpa, io, content, dist, layout_path, true);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_written);
        for (files) |f| {
            var dir_f = try cwd.openDir(io, dist_full, .{});
            defer dir_f.close(io);
            const bf = try readAllFile(io, dir_f, f, gpa);
            defer gpa.free(bf);
            const bd = try readAllFile(io, dist_dir, f, gpa);
            defer gpa.free(bd);
            try std.testing.expectEqualStrings(bf, bd);
        }
    }
}

const ManifestBufferSink = struct {
    buf: *std.ArrayList(u8),
    gpa: std.mem.Allocator,

    pub fn writeAll(self: *ManifestBufferSink, bytes: []const u8) !void {
        try self.buf.appendSlice(self.gpa, bytes);
    }
};

test "P4 indexed manifest freshness preserves duplicate first-match-wins and same-size corruption rebuild" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-p4-dup-manifest", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/alpha.md",
        \\---
        \\title: Alpha
        \\---
        \\# Alpha
        \\
        \\Body line one.
        \\
    );
    try writeTreeFile(io, work, "content/beta.md",
        \\---
        \\title: Beta
        \\---
        \\# Beta
        \\
        \\Stable body.
        \\
    );

    const runHtml = struct {
        fn call(
            gpa_: std.mem.Allocator,
            io_: Io,
            content_: []const u8,
            dist_: []const u8,
            layout_path_: []const u8,
        ) !CompileStats {
            const cwd_ = Io.Dir.cwd();
            var layout_arena = std.heap.ArenaAllocator.init(gpa_);
            defer layout_arena.deinit();
            const layout = try loadLayoutOnce(io_, cwd_, layout_path_, layout_arena.allocator());
            var retain_arena = std.heap.ArenaAllocator.init(gpa_);
            defer retain_arena.deinit();
            var db = PageDb.init(gpa_, retain_arena.allocator());
            defer db.deinit();
            try loadAndPromote(io_, gpa_, &db, content_);
            return try compilePages(io_, gpa_, &db, layout, .{
                .content_root = content_,
                .dist_dir = dist_,
                .layout_path = layout_path_,
                .incremental = true,
                .quiet = true,
            });
        }
    }.call;

    const rewriteManifest = struct {
        fn call(
            gpa_: std.mem.Allocator,
            io_: Io,
            cwd_: Io.Dir,
            man_path_: []const u8,
            entries: []const compile_cache.CacheEntry,
        ) !void {
            var m_buf: std.ArrayList(u8) = .empty;
            defer m_buf.deinit(gpa_);
            var sink = ManifestBufferSink{ .buf = &m_buf, .gpa = gpa_ };
            try compile_cache.writeCacheManifest(gpa_, &sink, .{
                .format_version = cache.CACHE_FORMAT_VERSION,
                .entries = entries,
            });
            try cwd_.writeFile(io_, .{ .sub_path = man_path_, .data = m_buf.items });
        }
    }.call;

    {
        const stats = try runHtml(gpa, io, content, dist, layout_path);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_written);
    }

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const alpha_clean = try readAllFile(io, dist_dir, "alpha.html", gpa);
    defer gpa.free(alpha_clean);
    const man = try readAllFile(io, dist_dir, ".boris-cache/manifest.json", gpa);
    defer gpa.free(man);
    const pm = try std.json.parseFromSlice(compile_cache.ParsedCacheManifest, gpa, man, .{ .ignore_unknown_fields = true });
    defer pm.deinit();
    try std.testing.expectEqual(@as(usize, 2), pm.value.entries.len);

    const man_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(man_path);
    const bad_digest = "0000000000000000000000000000000000000000000000000000000000000000";

    // Corrupt digest, mismatched size, and mismatched layout duplicates before the valid entry
    // must still allow the later valid entry to match and reuse alpha.
    {
        var entries = try gpa.alloc(compile_cache.CacheEntry, pm.value.entries.len + 3);
        defer gpa.free(entries);
        var out_i: usize = 0;
        for (pm.value.entries) |e| {
            if (std.mem.eql(u8, e.entity_id, "alpha")) {
                entries[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = e.selected_layout,
                    .output_size = e.output_size,
                    .output_digest = bad_digest,
                };
                out_i += 1;
                entries[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = e.selected_layout,
                    .output_size = e.output_size + 1,
                    .output_digest = e.output_digest,
                };
                out_i += 1;
                entries[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = "layouts/other.html",
                    .output_size = e.output_size,
                    .output_digest = e.output_digest,
                };
                out_i += 1;
            }
            entries[out_i] = .{
                .entity_id = e.entity_id,
                .fingerprint = e.fingerprint,
                .output_path = e.output_path,
                .selected_layout = e.selected_layout,
                .output_size = e.output_size,
                .output_digest = e.output_digest,
            };
            out_i += 1;
        }
        try std.testing.expectEqual(@as(usize, 5), out_i);
        try rewriteManifest(gpa, io, cwd, man_path, entries);

        const stats = try runHtml(gpa, io, content, dist, layout_path);
        try std.testing.expectEqual(@as(usize, 0), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }

    // Valid empty-layout wildcard entry before a corrupt duplicate still wins first.
    {
        var entries = try gpa.alloc(compile_cache.CacheEntry, pm.value.entries.len + 1);
        defer gpa.free(entries);
        var out_i: usize = 0;
        for (pm.value.entries) |e| {
            if (std.mem.eql(u8, e.entity_id, "alpha")) {
                entries[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = "",
                    .output_size = e.output_size,
                    .output_digest = e.output_digest,
                };
                out_i += 1;
                entries[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = e.selected_layout,
                    .output_size = e.output_size,
                    .output_digest = bad_digest,
                };
                out_i += 1;
            } else {
                entries[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = e.selected_layout,
                    .output_size = e.output_size,
                    .output_digest = e.output_digest,
                };
                out_i += 1;
            }
        }
        try rewriteManifest(gpa, io, cwd, man_path, entries);

        const stats = try runHtml(gpa, io, content, dist, layout_path);
        try std.testing.expectEqual(@as(usize, 0), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }

    // Corrupt-only entry forces alpha to re-render while beta stays cached.
    {
        var entries = try gpa.alloc(compile_cache.CacheEntry, pm.value.entries.len);
        defer gpa.free(entries);
        for (pm.value.entries, 0..) |e, i| {
            entries[i] = .{
                .entity_id = e.entity_id,
                .fingerprint = e.fingerprint,
                .output_path = e.output_path,
                .selected_layout = e.selected_layout,
                .output_size = e.output_size,
                .output_digest = if (std.mem.eql(u8, e.entity_id, "alpha")) bad_digest else e.output_digest,
            };
        }
        try rewriteManifest(gpa, io, cwd, man_path, entries);

        const stats = try runHtml(gpa, io, content, dist, layout_path);
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }

    // Same-size corruption of on-disk alpha.html forces rebuild even when manifest has
    // duplicate entries (corrupt + valid) for alpha.
    {
        var entries = try gpa.alloc(compile_cache.CacheEntry, pm.value.entries.len + 1);
        defer gpa.free(entries);
        var out_i: usize = 0;
        for (pm.value.entries) |e| {
            if (std.mem.eql(u8, e.entity_id, "alpha")) {
                entries[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = e.selected_layout,
                    .output_size = e.output_size,
                    .output_digest = bad_digest,
                };
                out_i += 1;
            }
            entries[out_i] = .{
                .entity_id = e.entity_id,
                .fingerprint = e.fingerprint,
                .output_path = e.output_path,
                .selected_layout = e.selected_layout,
                .output_size = e.output_size,
                .output_digest = e.output_digest,
            };
            out_i += 1;
        }
        try rewriteManifest(gpa, io, cwd, man_path, entries);

        var corrupted = try gpa.dupe(u8, alpha_clean);
        defer gpa.free(corrupted);
        corrupted[0] = if (corrupted[0] == 'X') 'Y' else 'X';
        const alpha_path = try std.fmt.allocPrint(gpa, "{s}/alpha.html", .{dist});
        defer gpa.free(alpha_path);
        try cwd.writeFile(io, .{ .sub_path = alpha_path, .data = corrupted });

        const stats = try runHtml(gpa, io, content, dist, layout_path);
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
        const restored = try readAllFile(io, dist_dir, "alpha.html", gpa);
        defer gpa.free(restored);
        try std.testing.expectEqualStrings(alpha_clean, restored);
    }
}

test "P4 indexed manifest freshness isolates JSON-escaped NUL boundary-shifted entries" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-p4-nul-boundary", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/alpha.md", "---\ntitle: Alpha\n---\n\n# Alpha\n");
    try writeTreeFile(io, work, "content/beta.md", "---\ntitle: Beta\n---\n\n# Beta\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const man_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(man_path);

    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);

    const man = try readFileAlloc(io, cwd, man_path, gpa);
    defer gpa.free(man);
    const pm = try std.json.parseFromSlice(compile_cache.ParsedCacheManifest, gpa, man, .{ .ignore_unknown_fields = true });
    defer pm.deinit();
    try std.testing.expectEqual(@as(usize, 2), pm.value.entries.len);

    const alpha = if (std.mem.eql(u8, pm.value.entries[0].entity_id, "alpha")) pm.value.entries[0] else pm.value.entries[1];
    const beta = if (std.mem.eql(u8, pm.value.entries[0].entity_id, "beta")) pm.value.entries[0] else pm.value.entries[1];

    // Construct boundary-shifted keys that share alpha's exact NUL-delimited concatenation:
    //   `alpha.fingerprint || '\0' || alpha.entity_id || '\0' || alpha.output_path`
    const fp_plus_id = try std.fmt.allocPrint(gpa, "{s}\x00{s}", .{ alpha.fingerprint, alpha.entity_id });
    defer gpa.free(fp_plus_id);
    const id_plus_out = try std.fmt.allocPrint(gpa, "{s}\x00{s}", .{ alpha.entity_id, alpha.output_path });
    defer gpa.free(id_plus_out);

    const writeManifest = struct {
        fn call(
            gpa_: std.mem.Allocator,
            io_: Io,
            cwd_: Io.Dir,
            path_: []const u8,
            entries: []const compile_cache.CacheEntry,
        ) !void {
            var m_buf: std.ArrayList(u8) = .empty;
            defer m_buf.deinit(gpa_);
            var sink = ManifestBufferSink{ .buf = &m_buf, .gpa = gpa_ };
            try compile_cache.writeCacheManifest(gpa_, &sink, .{
                .format_version = cache.CACHE_FORMAT_VERSION,
                .entries = entries,
            });
            try std.testing.expect(std.mem.indexOf(u8, m_buf.items, "\\u0000") != null);
            try cwd_.writeFile(io_, .{ .sub_path = path_, .data = m_buf.items });
        }
    }.call;

    // Boundary-shifted entries carrying alpha's real output digest must NOT
    // match alpha; alpha rebuilds while beta stays cached.
    {
        const shifted_only = [_]compile_cache.CacheEntry{
            .{
                .entity_id = "",
                .fingerprint = fp_plus_id,
                .output_path = alpha.output_path,
                .selected_layout = alpha.selected_layout,
                .output_size = alpha.output_size,
                .output_digest = alpha.output_digest,
            },
            .{
                .entity_id = id_plus_out,
                .fingerprint = alpha.fingerprint,
                .output_path = "",
                .selected_layout = alpha.selected_layout,
                .output_size = alpha.output_size,
                .output_digest = alpha.output_digest,
            },
            .{
                .entity_id = beta.entity_id,
                .fingerprint = beta.fingerprint,
                .output_path = beta.output_path,
                .selected_layout = beta.selected_layout,
                .output_size = beta.output_size,
                .output_digest = beta.output_digest,
            },
        };
        try writeManifest(gpa, io, cwd, man_path, &shifted_only);
        const stats = try compileHtmlSite(io, gpa, opts);
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }

    // Hostile manifest containing a family of C(24, 2) = 276 boundary-shifted
    // NUL-containing junk entries plus valid alpha/beta entries still reuses both.
    {
        const nul_buf: [24]u8 = @splat(0);
        var entries: std.ArrayList(compile_cache.CacheEntry) = .empty;
        defer entries.deinit(gpa);
        for (0..nul_buf.len) |i| {
            for (i + 1..nul_buf.len) |j| {
                try entries.append(gpa, .{
                    .fingerprint = nul_buf[0..i],
                    .entity_id = nul_buf[i + 1 .. j],
                    .output_path = nul_buf[j + 1 ..],
                    .selected_layout = alpha.selected_layout,
                    .output_size = alpha.output_size,
                    .output_digest = alpha.output_digest,
                });
            }
        }
        try entries.append(gpa, .{
            .entity_id = alpha.entity_id,
            .fingerprint = alpha.fingerprint,
            .output_path = alpha.output_path,
            .selected_layout = alpha.selected_layout,
            .output_size = alpha.output_size,
            .output_digest = alpha.output_digest,
        });
        try entries.append(gpa, .{
            .entity_id = beta.entity_id,
            .fingerprint = beta.fingerprint,
            .output_path = beta.output_path,
            .selected_layout = beta.selected_layout,
            .output_size = beta.output_size,
            .output_digest = beta.output_digest,
        });

        try writeManifest(gpa, io, cwd, man_path, entries.items);
        const stats = try compileHtmlSite(io, gpa, opts);
        try std.testing.expectEqual(@as(usize, 0), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 2), stats.pages_attempted);
    }
}

test "incremental evidence reuse skips derivation and --refresh-evidence forces it" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/evidence-reuse", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "themes/docs/layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md", "# Home\n\nStable body.\n");

    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const layout = try std.fmt.allocPrint(gpa, "{s}/themes/docs/layouts/main.html", .{work});
    defer gpa.free(layout);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    const state_path = publication_evidence_state.state_dir_sub_path ++ "/default.json";
    const canonical_checks = blk: {
        const base: CompileOptions = .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .incremental = true,
            .quiet = true,
        };
        _ = try compileHtmlSite(io, gpa, base);
        break :blk try readTargetPayload(io, gpa, dist, publication_checks.output_path);
    };
    defer gpa.free(canonical_checks);

    // State was recorded by the first incremental build.
    const state_bytes = try readTargetPayload(io, gpa, dist, state_path);
    gpa.free(state_bytes);

    const expectChecksEqual = struct {
        fn go(g: std.mem.Allocator, io_l: std.Io, d: []const u8, want: []const u8) !void {
            const got = try readTargetPayload(io_l, g, d, publication_checks.output_path);
            defer g.free(got);
            try std.testing.expectEqualStrings(want, got);
        }
    }.go;

    // Unchanged tree + injected checks failure still succeeds: reuse skipped
    // the derivation entirely while evidence-state validation stays attributed.
    var reuse_rec = timings.Recorder.init(io);
    var reuse_options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .incremental = true,
        .quiet = true,
        .test_fail_publication_checks = true,
        .timings = &reuse_rec,
    };
    _ = try compileHtmlSite(io, gpa, reuse_options);
    const reuse_total = reuse_rec.totalNs();
    try kit.expectPhaseSumScope(&reuse_rec, reuse_total, &kit.incremental_reuse_html_phases, &kit.evidence_derivation_phases);
    try expectChecksEqual(gpa, io, dist, canonical_checks);

    // The same injection with --refresh-evidence must fail loud.
    var refresh_fail_rec = timings.Recorder.init(io);
    reuse_options.refresh_evidence = true;
    reuse_options.timings = &refresh_fail_rec;
    try std.testing.expectError(error.PublicationChecksFailed, compileHtmlSite(io, gpa, reuse_options));
    const refresh_fail_total = refresh_fail_rec.totalNs();
    try std.testing.expect(!refresh_fail_rec.ever_started[@backingInt(timings.Phase.evidence_state)]);
    try std.testing.expect(refresh_fail_rec.ever_started[@backingInt(timings.Phase.checks)]);
    try std.testing.expect(!refresh_fail_rec.ever_started[@backingInt(timings.Phase.claims)]);
    try std.testing.expectEqual(@as(u64, 0), refresh_fail_rec.overlap_count);
    try std.testing.expectEqual(@as(usize, 0), refresh_fail_rec.activePhaseCount());
    try std.testing.expect(refresh_fail_rec.sumPhaseNs() <= refresh_fail_total);
    try expectChecksEqual(gpa, io, dist, canonical_checks);

    // A corrupt state file falls back to full derivation (injection fires).
    var corrupt_fail_rec = timings.Recorder.init(io);
    reuse_options.refresh_evidence = false;
    reuse_options.timings = &corrupt_fail_rec;
    try writeTreeFile(io, work, "dist/.boris-cache/evidence-state/default.json", "{ broken");
    try std.testing.expectError(error.PublicationChecksFailed, compileHtmlSite(io, gpa, reuse_options));
    const corrupt_fail_total = corrupt_fail_rec.totalNs();
    try std.testing.expect(corrupt_fail_rec.ever_started[@backingInt(timings.Phase.evidence_state)]);
    try std.testing.expect(corrupt_fail_rec.ever_started[@backingInt(timings.Phase.checks)]);
    try std.testing.expect(!corrupt_fail_rec.ever_started[@backingInt(timings.Phase.claims)]);
    try std.testing.expectEqual(@as(u64, 0), corrupt_fail_rec.overlap_count);
    try std.testing.expectEqual(@as(usize, 0), corrupt_fail_rec.activePhaseCount());
    try std.testing.expect(corrupt_fail_rec.sumPhaseNs() <= corrupt_fail_total);
    try expectChecksEqual(gpa, io, dist, canonical_checks);

    // A state file with a different compiler_id forces re-derivation: an
    // upgraded binary must not silently reuse stale evidence.
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .incremental = true,
        .quiet = true,
    });
    const fake_json =
        \\{"format":"boris-evidence-state-v1","compiler_id":"boris/0.9.9","target":"default","artifacts_sha256":"0000000000000000000000000000000000000000000000000000000000000000","reports":[]}
    ;
    try writeTreeFile(io, work, "dist/.boris-cache/evidence-state/default.json", fake_json);
    try std.testing.expectError(error.PublicationChecksFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .incremental = true,
        .quiet = true,
        .test_fail_publication_checks = true,
    }));
    try expectChecksEqual(gpa, io, dist, canonical_checks);

    // A tampered report digest also forces re-derivation, which restores the
    // canonical bytes.
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .incremental = true,
        .quiet = true,
    });
    try writeTreeFile(io, work, "dist/_boris/proof/checks.json", "{\"tampered\":true}\n");
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .incremental = true,
        .quiet = true,
    });
    try expectChecksEqual(gpa, io, dist, canonical_checks);
}

test "F9.1 referenced asset change invalidates page fingerprint material" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f91-asset-fp", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
    );
    try writeTreeFile(io, work, "theme/layouts/main.html",
        \\<html><link href="{{asset-url assets/css/a.css}}">{{content}}</html>
    );
    try writeTreeFile(io, work, "theme/assets/css/a.css", "v1");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/theme/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
        .incremental = true,
    });
    // Second build should cache (0 pages written if fingerprints match)
    const stats_cached = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
        .incremental = true,
    });
    try std.testing.expectEqual(@as(usize, 0), stats_cached.pages_written);

    // Change asset bytes
    try writeTreeFile(io, work, "theme/assets/css/a.css", "v2");
    const stats_dirty = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
        .incremental = true,
    });
    try std.testing.expectEqual(@as(usize, 1), stats_dirty.pages_written);

    const css_path = try std.fmt.allocPrint(gpa, "{s}/assets/css/a.css", .{dist});
    defer gpa.free(css_path);
    const css = try readFileAlloc(io, cwd, css_path, gpa);
    defer gpa.free(css);
    try std.testing.expectEqualStrings("v2", css);
}

test "F9.1 footer change dirties pages; unreferenced asset does not" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/f91-footer-unref", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
    );
    try writeTreeFile(io, work, "theme/layouts/main.html",
        \\<html>{{footer}}<link href="{{asset-url assets/css/used.css}}">{{content}}</html>
    );
    try writeTreeFile(io, work, "theme/footer.html", "FOOTER-V1");
    try writeTreeFile(io, work, "theme/assets/css/used.css", "used-v1");
    try writeTreeFile(io, work, "theme/assets/css/unused.css", "unused-v1");

    const layout = try std.fmt.allocPrint(gpa, "{s}/theme/layouts/main.html", .{work});
    defer gpa.free(layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
    });
    const noop = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
    });
    try std.testing.expectEqual(@as(usize, 0), noop.pages_written);

    // Unreferenced asset change: pages stay cached; asset file still republished.
    try writeTreeFile(io, work, "theme/assets/css/unused.css", "unused-v2");
    const after_unref = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
    });
    try std.testing.expectEqual(@as(usize, 0), after_unref.pages_written);
    const unused_path = try std.fmt.allocPrint(gpa, "{s}/assets/css/unused.css", .{dist});
    defer gpa.free(unused_path);
    const unused_bytes = try readFileAlloc(io, cwd, unused_path, gpa);
    defer gpa.free(unused_bytes);
    try std.testing.expectEqualStrings("unused-v2", unused_bytes);

    // Footer change dirties every page using the layout.
    try writeTreeFile(io, work, "theme/footer.html", "FOOTER-V2");
    const after_footer = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
    });
    try std.testing.expectEqual(@as(usize, 1), after_footer.pages_written);
    const index_path = try std.fmt.allocPrint(gpa, "{s}/index.html", .{dist});
    defer gpa.free(index_path);
    const html = try readFileAlloc(io, cwd, index_path, gpa);
    defer gpa.free(html);
    try std.testing.expect(std.mem.indexOf(u8, html, "FOOTER-V2") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "FOOTER-V1") == null);
}

// =============================================================================
// Content-local page assets (post-v0.5.0)
// =============================================================================

test "content-local assets: byte change does not re-render HTML" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cla-bytes", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\![d](index.assets/d.svg)
        \\
    );
    try writeTreeFile(io, work, "content/index.assets/d.svg", "v1");
    try writeTreeFile(io, work, "layouts/main.html", "<html>{{content}}</html>");

    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const layout = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
    });
    const html_path = try std.fmt.allocPrint(gpa, "{s}/index.html", .{dist});
    defer gpa.free(html_path);
    const html_before = try readFileAlloc(io, cwd, html_path, gpa);
    defer gpa.free(html_before);

    try writeTreeFile(io, work, "content/index.assets/d.svg", "v2-bytes-changed");
    const stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
    });
    try std.testing.expectEqual(@as(usize, 0), stats.pages_written);

    const html_after = try readFileAlloc(io, cwd, html_path, gpa);
    defer gpa.free(html_after);
    try std.testing.expectEqualStrings(html_before, html_after);

    const asset_path = try std.fmt.allocPrint(gpa, "{s}/index.assets/d.svg", .{dist});
    defer gpa.free(asset_path);
    const asset = try readFileAlloc(io, cwd, asset_path, gpa);
    defer gpa.free(asset);
    try std.testing.expectEqualStrings("v2-bytes-changed", asset);
}

test "--timings page_reads stays N across cold, unchanged, true-leaf edit, and doclink target rename" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-1209-inc-reads", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/includes/shared.md", "Shared include note.\n");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\# Home
        \\
        \\{{include includes/shared.md}}
        \\See [[guide#details]].
        \\
    );
    try writeTreeFile(io, work, "content/guide.md",
        \\---
        \\title: Guide
        \\---
        \\# Guide
        \\
        \\## Details
        \\
        \\Body v1.
        \\
    );
    try writeTreeFile(io, work, "content/referrer.md",
        \\---
        \\title: Referrer
        \\---
        \\# Referrer
        \\
        \\Read the [Guide](guide.md#details) and {{include includes/shared.md}}
        \\
    );
    try writeTreeFile(io, work, "content/leaf.md",
        \\---
        \\title: Leaf
        \\---
        \\# Leaf
        \\
        \\Leaf body v1.
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    // 1. Cold incremental build: 4 pages read once each, shared include once.
    {
        var rec = timings.Recorder.init(io);
        const stats = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(@as(usize, 4), stats.pages_written);
        try std.testing.expectEqual(@as(u64, 4), rec.counters[@backingInt(timings.Counter.page_reads)]);
        try std.testing.expectEqual(@as(u64, 1), rec.counters[@backingInt(timings.Counter.include_reads)]);
    }

    // 2. Unchanged incremental build: 0 pages written, still 4 reads (load/parse).
    {
        var rec = timings.Recorder.init(io);
        const stats = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(@as(usize, 0), stats.pages_written);
        try std.testing.expectEqual(@as(u64, 4), rec.counters[@backingInt(timings.Counter.page_reads)]);
    }

    // 3. True-leaf edit: 1 page written, still 4 reads (no render reread).
    try writeTreeFile(io, work, "content/leaf.md",
        \\---
        \\title: Leaf
        \\---
        \\# Leaf
        \\
        \\Leaf body v2.
        \\
    );
    {
        var rec = timings.Recorder.init(io);
        const stats = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        try std.testing.expectEqual(@as(u64, 4), rec.counters[@backingInt(timings.Counter.page_reads)]);
    }

    // 4. Doclink target id override moves output path: referrer must invalidate
    // through scan-only doclink dependency edges and rewrite href.
    try writeTreeFile(io, work, "content/guide.md",
        \\---
        \\id: guide-v2
        \\title: Guide
        \\---
        \\# Guide
        \\
        \\## Details
        \\
        \\Body v2.
        \\
    );
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\# Home
        \\
        \\{{include includes/shared.md}}
        \\See [[guide-v2#details]].
        \\
    );
    {
        var rec = timings.Recorder.init(io);
        const stats = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(@as(usize, 3), stats.pages_written);
        try std.testing.expectEqual(@as(u64, 4), rec.counters[@backingInt(timings.Counter.page_reads)]);
        var dist_dir = try cwd.openDir(io, dist, .{});
        defer dist_dir.close(io);
        const ref_html = try readAllFile(io, dist_dir, "referrer.html", gpa);
        defer gpa.free(ref_html);
        try std.testing.expect(std.mem.indexOf(u8, ref_html, "href=\"guide-v2.html#details\"") != null);
    }
}

test "incremental Markdown links follow explicit-id source path swaps like a clean build" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-doclink-id-swap", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/a.md", "[go](b.md)\n");
    try writeTreeFile(io, work, "content/b.md", "---\nid: b\n---\nb\n");
    try writeTreeFile(io, work, "content/c.md", "---\nid: c\n---\nc\n");
    try writeTreeFile(io, work, "content/control.md", "# Control\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const clean_dist = try std.fmt.allocPrint(gpa, "{s}/dist-clean", .{work});
    defer gpa.free(clean_dist);
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 4), (try compileHtmlSite(io, gpa, options)).pages_written);
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, options)).pages_written);

    const b_source = try std.fmt.allocPrint(gpa, "{s}/b.md", .{content});
    defer gpa.free(b_source);
    const c_source = try std.fmt.allocPrint(gpa, "{s}/c.md", .{content});
    defer gpa.free(c_source);
    const swap_source = try std.fmt.allocPrint(gpa, "{s}/swap.tmp", .{content});
    defer gpa.free(swap_source);
    try cwd.rename(b_source, cwd, swap_source, io);
    try cwd.rename(c_source, cwd, b_source, io);
    try cwd.rename(swap_source, cwd, c_source, io);

    try std.testing.expectEqual(@as(usize, 1), (try compileHtmlSite(io, gpa, options)).pages_written);
    const incremental_html = try readTargetPayload(io, gpa, dist, "a.html");
    defer gpa.free(incremental_html);
    try std.testing.expect(std.mem.indexOf(u8, incremental_html, "href=\"c.html\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, incremental_html, "href=\"b.html\"") == null);

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = clean_dist,
        .layout_path = layout_path,
        .incremental = false,
        .quiet = true,
    });
    const clean_html = try readTargetPayload(io, gpa, clean_dist, "a.html");
    defer gpa.free(clean_html);
    try std.testing.expectEqualStrings(clean_html, incremental_html);
}

test "incremental Markdown links match clean failure when a linked source path disappears" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-doclink-path-move", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/a.md", "[go](b.md)\n");
    try writeTreeFile(io, work, "content/b.md", "---\nid: stable\n---\nstable\n");
    try writeTreeFile(io, work, "content/control.md", "# Control\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const clean_dist = try std.fmt.allocPrint(gpa, "{s}/dist-clean", .{work});
    defer gpa.free(clean_dist);
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 3), (try compileHtmlSite(io, gpa, options)).pages_written);
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, options)).pages_written);

    const b_source = try std.fmt.allocPrint(gpa, "{s}/b.md", .{content});
    defer gpa.free(b_source);
    const c_source = try std.fmt.allocPrint(gpa, "{s}/c.md", .{content});
    defer gpa.free(c_source);
    try cwd.rename(b_source, cwd, c_source, io);

    var incremental_collector = diag.Collector.init(gpa, io);
    defer incremental_collector.deinit();
    var incremental_options = options;
    incremental_options.diagnostics = &incremental_collector;
    try std.testing.expectError(error.LinkAuditFailed, compileHtmlSite(io, gpa, incremental_options));

    var clean_collector = diag.Collector.init(gpa, io);
    defer clean_collector.deinit();
    try std.testing.expectError(error.LinkAuditFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = clean_dist,
        .layout_path = layout_path,
        .incremental = false,
        .quiet = true,
        .diagnostics = &clean_collector,
    }));

    try std.testing.expectEqual(clean_collector.list.items.len, incremental_collector.list.items.len);
    for (incremental_collector.list.items, clean_collector.list.items) |actual, expected| {
        try std.testing.expectEqual(expected.severity, actual.severity);
        try std.testing.expectEqual(expected.code, actual.code);
        try std.testing.expectEqualStrings(expected.message, actual.message);
        try std.testing.expectEqualStrings(expected.remediation, actual.remediation);
        try std.testing.expectEqualStrings(expected.source_path, actual.source_path);
        try std.testing.expectEqual(expected.line, actual.line);
        try std.testing.expectEqual(expected.column, actual.column);
        try std.testing.expectEqualStrings(expected.id, actual.id);
    }
    try std.testing.expectEqual(@as(usize, 1), incremental_collector.list.items.len);
    try std.testing.expectEqual(diag.Code.EROUTEMISSING, incremental_collector.list.items[0].code);
}

test "incremental Markdown links keep heading harvest valid for structurally unsafe ids" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-doclink-heading-structure", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/t.md", "---\nid: t\n---\n# [l](target.md)\n\nIf a < b, [see](target.md).\n\n    [example](target.md)\n");
    try writeTreeFile(io, work, "content/target.md", "---\nid: safe\n---\ntarget\n");
    try writeTreeFile(io, work, "content/ref.md", "---\nid: ref\n---\n[[t#l]]\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const clean_dist = try std.fmt.allocPrint(gpa, "{s}/dist-clean", .{work});
    defer gpa.free(clean_dist);
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 3), (try compileHtmlSite(io, gpa, options)).pages_written);
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, options)).pages_written);
    const harvest_before = try readTargetPayload(io, gpa, dist, ".boris-cache/heading-harvest.json");
    defer gpa.free(harvest_before);
    try std.testing.expect(std.mem.indexOf(u8, harvest_before, "\"ids\": [\"l\"]") != null);

    try writeTreeFile(io, work, "content/target.md", "---\nid: foo(\n---\ntarget\n");

    var incremental_collector = diag.Collector.init(gpa, io);
    defer incremental_collector.deinit();
    var incremental_options = options;
    incremental_options.diagnostics = &incremental_collector;
    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, incremental_options)).pages_written);

    const incremental_html = try readTargetPayload(io, gpa, dist, "t.html");
    defer gpa.free(incremental_html);
    try std.testing.expectEqualStrings("<h1 id=\"l\"><a href=\"foo(.html\">l</a></h1>\n<p>If a &lt; b, <a href=\"foo(.html\">see</a>.</p>\n<pre><code>[example](target.md)\n</code></pre>\n", incremental_html);
    const harvest_after = try readTargetPayload(io, gpa, dist, ".boris-cache/heading-harvest.json");
    defer gpa.free(harvest_after);
    // The rendered heading id stays `l`, but the resolution-dependent harvest
    // key must still change so cached ids are never trusted across a target
    // output-path rewrite.
    try std.testing.expect(!std.mem.eql(u8, harvest_before, harvest_after));
    try std.testing.expect(std.mem.indexOf(u8, harvest_after, "\"ids\": [\"l\"]") != null);
    try std.testing.expectEqual(@as(usize, 0), incremental_collector.list.items.len);

    var clean_collector = diag.Collector.init(gpa, io);
    defer clean_collector.deinit();
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = clean_dist,
        .layout_path = layout_path,
        .incremental = false,
        .quiet = true,
        .diagnostics = &clean_collector,
    });
    const clean_html = try readTargetPayload(io, gpa, clean_dist, "t.html");
    defer gpa.free(clean_html);
    try std.testing.expectEqualStrings(clean_html, incremental_html);
    try std.testing.expectEqual(@as(usize, 0), clean_collector.list.items.len);

    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, options)).pages_written);
}

fn expectNonLinkIncrementalParity(
    case_name: []const u8,
    heading_line: []const u8,
    fragment: []const u8,
    expected_html: []const u8,
) !void {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-doclink-nonlink-{s}", .{ tmp.sub_path, case_name });
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    const t_source = try std.fmt.allocPrint(gpa, "---\nid: t\n---\n{s}\n", .{heading_line});
    defer gpa.free(t_source);
    try writeTreeFile(io, work, "content/t.md", t_source);
    try writeTreeFile(io, work, "content/target.md", "---\nid: safe\n---\ntarget\n");
    const ref_source = try std.fmt.allocPrint(gpa, "---\nid: ref\n---\n[[t#{s}]]\n", .{fragment});
    defer gpa.free(ref_source);
    try writeTreeFile(io, work, "content/ref.md", ref_source);

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const clean_dist = try std.fmt.allocPrint(gpa, "{s}/dist-clean", .{work});
    defer gpa.free(clean_dist);
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 3), (try compileHtmlSite(io, gpa, options)).pages_written);
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, options)).pages_written);
    const harvest_before = try readTargetPayload(io, gpa, dist, ".boris-cache/heading-harvest.json");
    defer gpa.free(harvest_before);

    try writeTreeFile(io, work, "content/target.md", "---\nid: zz\n---\ntarget\n");

    var incremental_collector = diag.Collector.init(gpa, io);
    defer incremental_collector.deinit();
    var incremental_options = options;
    incremental_options.diagnostics = &incremental_collector;
    _ = try compileHtmlSite(io, gpa, incremental_options);
    try std.testing.expectEqual(@as(usize, 0), incremental_collector.list.items.len);

    const incremental_html = try readTargetPayload(io, gpa, dist, "t.html");
    defer gpa.free(incremental_html);
    try std.testing.expectEqualStrings(expected_html, incremental_html);
    const harvest_after = try readTargetPayload(io, gpa, dist, ".boris-cache/heading-harvest.json");
    defer gpa.free(harvest_after);
    try std.testing.expectEqualStrings(harvest_before, harvest_after);

    var clean_collector = diag.Collector.init(gpa, io);
    defer clean_collector.deinit();
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = clean_dist,
        .layout_path = layout_path,
        .incremental = false,
        .quiet = true,
        .diagnostics = &clean_collector,
    });
    const clean_html = try readTargetPayload(io, gpa, clean_dist, "t.html");
    defer gpa.free(clean_html);
    try std.testing.expectEqualStrings(clean_html, incremental_html);
    try std.testing.expectEqual(clean_collector.list.items.len, incremental_collector.list.items.len);

    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, options)).pages_written);
}

fn expectDoclinkEndToEnd(
    case_name: []const u8,
    body: []const u8,
    include_path: ?[]const u8,
    include_bytes: []const u8,
    expected_html: []const u8,
) !void {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-doclink-e2e-{s}", .{ tmp.sub_path, case_name });
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/a.md", body);
    try writeTreeFile(io, work, "content/target.md", "---\nid: safe\n---\ntarget\n");
    if (include_path) |path| try writeTreeFile(io, work, path, include_bytes);

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = false,
        .quiet = true,
    });
    const html = try readTargetPayload(io, gpa, dist, "a.html");
    defer gpa.free(html);
    try std.testing.expectEqualStrings(expected_html, html);
}

test "documentation links follow Oliver in indented code and after comparisons" {
    try expectDoclinkEndToEnd(
        "comparisons",
        "    [example](target.md)\n\nIf a < b, see [Guide](target.md).\n\nUse `x < y` and [Guide](target.md).\n",
        null,
        "",
        "<pre><code>[example](target.md)\n</code></pre>\n" ++
            "<p>If a &lt; b, see <a href=\"safe.html\">Guide</a>.</p>\n" ++
            "<p>Use <code>x &lt; y</code> and <a href=\"safe.html\">Guide</a>.</p>\n",
    );
}

test "documentation links respect Oliver block boundaries in multiline titles" {
    try expectDoclinkEndToEnd("interrupted-titles",
        \\[l](target.md "title
        \\# interrupt
        \\")
        \\
        \\[l](target.md "title
        \\
        \\more")
        \\
        \\[l](target.md "title
        \\> interrupt
        \\")
        \\
        \\[l](target.md "title
        \\- interrupt
        \\")
        \\
        \\[l](target.md "title
        \\# [real](target.md)
        \\")
        \\
    , null, "",
        \\<p>[l](target.md &quot;title</p>
        \\<h1 id="interrupt">interrupt</h1>
        \\<p>&quot;)</p>
        \\<p>[l](target.md &quot;title</p>
        \\<p>more&quot;)</p>
        \\<p>[l](target.md &quot;title</p>
        \\<blockquote>
        \\<p>interrupt
        \\&quot;)</p>
        \\</blockquote>
        \\<p>[l](target.md &quot;title</p>
        \\<ul>
        \\<li>interrupt
        \\&quot;)</li>
        \\</ul>
        \\<p>[l](target.md &quot;title</p>
        \\<h1 id="real"><a href="safe.html">real</a></h1>
        \\<p>&quot;)</p>
        \\
    );
    try expectDoclinkEndToEnd(
        "image-title",
        "![alt](https://example.org/x \"image\n[literal](target.md)\") [real](target.md)\n",
        null,
        "",
        "<p><img src=\"https://example.org/x\" alt=\"alt\" title=\"image\n[literal](target.md)\" /> <a href=\"safe.html\">real</a></p>\n",
    );
    try expectDoclinkEndToEnd(
        "continued-titles",
        "[l](target.md \"title\nmore\")\n\n[l](target.md \"a \\\"b\\\"\nmore\")\n\n[l](\n<target.md>\n'title'\n)\n",
        null,
        "",
        "<p><a href=\"safe.html\" title=\"title\nmore\">l</a></p>\n" ++
            "<p><a href=\"safe.html\" title=\"a &quot;b&quot;\nmore\">l</a></p>\n" ++
            "<p><a href=\"safe.html\" title=\"title\">l</a></p>\n",
    );
}

test "documentation links after include-created code ignore a stray backtick in a prior block" {
    try expectDoclinkEndToEnd(
        "stray-before-include-code",
        "stray `\n\n{{include includes/tick.md}}literal{{include includes/tick.md}} [real](target.md)\n",
        "content/includes/tick.md",
        "`",
        "<p>stray `</p>\n<p><code>literal</code> <a href=\"safe.html\">real</a></p>\n",
    );
}

test "documentation links stay literal in include-created code spans" {
    try expectDoclinkEndToEnd(
        "code-span",
        "[a](target.md){{include includes/tick.md}}[l](target.md){{include includes/tick.md}}[b](target.md)\n",
        "content/includes/tick.md",
        "`",
        "<p><a href=\"safe.html\">a</a><code>[l](target.md)</code><a href=\"safe.html\">b</a></p>\n",
    );
    try expectDoclinkEndToEnd(
        "span-from-root",
        "``[l](target.md){{include includes/close.md}}[real](target.md)\n",
        "content/includes/close.md",
        "``",
        "<p><code>[l](target.md)</code><a href=\"safe.html\">real</a></p>\n",
    );
    try expectDoclinkEndToEnd(
        "span-before-multiline-titles",
        "{{include includes/tick.md}}[l](target.md)`\n\n[l](target.md \"title\n# interrupt\n\")\n\n[real](target.md \"title\nmore\")\n",
        "content/includes/tick.md",
        "`",
        "<p><code>[l](target.md)</code></p>\n<p>[l](target.md &quot;title</p>\n<h1 id=\"interrupt\">interrupt</h1>\n<p>&quot;)</p>\n" ++
            "<p><a href=\"safe.html\" title=\"title\nmore\">real</a></p>\n",
    );
}

test "documentation links stay literal in include-created fences" {
    try expectDoclinkEndToEnd(
        "open-fence",
        "{{include includes/open.md}}[l](target.md)\n",
        "content/includes/open.md",
        "```\n",
        "<pre><code>[l](target.md)\n</code></pre>\n",
    );
    try expectDoclinkEndToEnd(
        "split-fence",
        "{{include includes/tilde.md}}~~\n[l](target.md)\n~~~\n[real](target.md)\n",
        "content/includes/tilde.md",
        "~",
        "<pre><code>[l](target.md)\n</code></pre>\n<p><a href=\"safe.html\">real</a></p>\n",
    );
    try expectDoclinkEndToEnd(
        "quoted-fence",
        "> {{include includes/open.md}}\n> [l](target.md)\n> ~~~\n\n[real](target.md)\n",
        "content/includes/open.md",
        "~~~",
        "<blockquote>\n<pre><code>[l](target.md)\n</code></pre>\n</blockquote>\n<p><a href=\"safe.html\">real</a></p>\n",
    );
}

test "nested include edits toggle literal code and root link resolution incrementally" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try writeTreeFile(io, work, "layout.html", "{{content}}");
    try writeTreeFile(io, work, "content/guides/a.md", "---\nid: out/a\n---\n{{include includes/outer.md}}{{include includes/tick.md}}[local](target.md) [root](/target.md)``\n");
    try writeTreeFile(io, work, "content/includes/outer.md", "{{include includes/tick.md}}");
    try writeTreeFile(io, work, "content/guides/target.md", "---\nid: local\n---\nlocal\n");
    try writeTreeFile(io, work, "content/target.md", "---\nid: root\n---\nroot\n");
    const opts: CompileOptions = .{
        .content_root = try std.fs.path.join(a, &.{ work, "content" }),
        .layout_path = try std.fs.path.join(a, &.{ work, "layout.html" }),
        .dist_dir = try std.fs.path.join(a, &.{ work, "dist" }),
        .incremental = true,
        .quiet = true,
    };
    var clean = opts;
    clean.incremental = false;
    clean.dist_dir = try std.fs.path.join(a, &.{ work, "clean" });
    const code = "<p><code>[local](target.md) [root](/target.md)</code></p>\n";
    const links = "<p><a href=\"../local.html\">local</a> <a href=\"../root.html\">root</a>``</p>\n";
    for ([_][]const u8{ "`", "", "`" }, [_][]const u8{ code, links, code }, 0..) |tick, expected, i| {
        try writeTreeFile(io, work, "content/includes/tick.md", tick);
        const stats = try compileHtmlSite(io, gpa, opts);
        try std.testing.expectEqual(@as(usize, if (i == 0) 3 else 1), stats.pages_written);
        const html = try readTargetPayload(io, a, opts.dist_dir, "out/a.html");
        try std.testing.expectEqualStrings(expected, html);
        _ = try compileHtmlSite(io, gpa, clean);
        for ([_][]const u8{ "out/a.html", "root.html", "local.html" }) |path| {
            try std.testing.expectEqualStrings(try readTargetPayload(io, a, clean.dist_dir, path), try readTargetPayload(io, a, opts.dist_dir, path));
        }
        try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, opts)).pages_written);
    }
}

test "documentation links preserve nested reference boundaries through rendering" {
    try expectDoclinkEndToEnd("images-and-escapes",
        \\[outer ![img][inner]](target.md)
        \\
        \\[outer ![img [inner]](https://image.test)](target.md)
        \\
        \\[outer \[inner\]](target.md)
        \\
        \\[outer [inner]](target.md "[real](target.md)")
        \\
        \\[outer [text][inner](target.md) label](target.md)
        \\
        \\[outer [inner][other] label](target.md)
        \\
        \\[inner]: https://inner.test
        \\
    , null, "",
        \\<p><a href="safe.html">outer <img src="https://inner.test" alt="img" /></a></p>
        \\<p>[outer <img src="https://image.test" alt="img inner" />](target.md)</p>
        \\<p><a href="safe.html">outer [inner]</a></p>
        \\<p>[outer <a href="https://inner.test">inner</a>](target.md &quot;<a href="safe.html">real</a>&quot;)</p>
        \\<p>[outer <a href="https://inner.test">text</a>(target.md) label](target.md)</p>
        \\<p><a href="safe.html">outer [inner][other] label</a></p>
        \\
    );
    try expectDoclinkEndToEnd(
        "reference-components",
        "<Aside kind=\"tip\">\n[outer [inner]](target.md)\n</Aside>\n[outer [inner]](target.md)\n\n[inner]: https://inner.test\n",
        null,
        "",
        "<aside class=\"admonition admonition--tip\" aria-label=\"Tip\">\n" ++
            "<p class=\"admonition__title\">Tip</p>\n<div class=\"admonition__body\">\n" ++
            "<p><a href=\"safe.html\">outer [inner]</a></p>\n</div>\n</aside>\n" ++
            "<p>[outer <a href=\"https://inner.test\">inner</a>](target.md)</p>\n",
    );
    try expectDoclinkEndToEnd(
        "nested-reference-include",
        "[outer [inner] label](target.md)\n\n{{include includes/extra.md}}\n\n[inner]: https://inner.test\n",
        "content/includes/extra.md",
        "extra\n",
        "<p>[outer <a href=\"https://inner.test\">inner</a> label](target.md)</p>\n<p>extra</p>\n",
    );
    try expectDoclinkEndToEnd(
        "included-definition",
        "[outer [inner] label](target.md)\n\n{{include includes/refs.md}}\n",
        "content/includes/refs.md",
        "[inner]: https://inner.test\n",
        "<p>[outer <a href=\"https://inner.test\">inner</a> label](target.md)</p>\n",
    );
    try expectDoclinkEndToEnd(
        "included-inner-link",
        "[outer {{include includes/inner.md}} label](target.md)\n\n[inner]: https://inner.test\n",
        "content/includes/inner.md",
        "[inner][]",
        "<p>[outer <a href=\"https://inner.test\">inner</a> label](target.md)</p>\n",
    );
}

test "documentation links keep valid include and nested-label forms end to end" {
    try expectDoclinkEndToEnd(
        "title-include",
        "[l](target.md \"{{include includes/title.md}}\")\n",
        "content/includes/title.md",
        "safe title",
        "<p><a href=\"safe.html\" title=\"safe title\">l</a></p>\n",
    );
    try expectDoclinkEndToEnd(
        "middle-include-label",
        "[pre {{include includes/mid.md}} post](target.md)\n",
        "content/includes/mid.md",
        "middle",
        "<p><a href=\"safe.html\">pre middle post</a></p>\n",
    );
    try expectDoclinkEndToEnd(
        "nested-unrelated-reference",
        "[outer [inner] label](target.md)\n\n[x]: https://x.test\n",
        null,
        "",
        "<p><a href=\"safe.html\">outer [inner] label</a></p>\n",
    );
    try expectDoclinkEndToEnd(
        "nested-benign-include",
        "[outer [inner] label](target.md)\n\n{{include includes/benign.md}}\n",
        "content/includes/benign.md",
        "inc\n",
        "<p><a href=\"safe.html\">outer [inner] label</a></p>\n<p>inc</p>\n",
    );
    try expectDoclinkEndToEnd(
        "blank-line-reference-title",
        "[outer [x] label](target.md)\n\n[x]: https://inner.test \"a\n\nb\"\n",
        null,
        "",
        "<p><a href=\"safe.html\">outer [x] label</a></p>\n<p>[x]: https://inner.test &quot;a</p>\n<p>b&quot;</p>\n",
    );
    try expectDoclinkEndToEnd(
        "atx-interrupted-reference-title",
        "[outer [x] label](target.md)\n\n[x]: https://inner.test \"a\n# interrupt\n\"\n",
        null,
        "",
        "<p><a href=\"safe.html\">outer [x] label</a></p>\n<p>[x]: https://inner.test &quot;a</p>\n<h1 id=\"interrupt\">interrupt</h1>\n<p>&quot;</p>\n",
    );
    try expectDoclinkEndToEnd(
        "blockquote-lazy-continuation",
        "[outer [x] label](target.md)\n\n> ordinary\n[x]: https://inner.test\n",
        null,
        "",
        "<p><a href=\"safe.html\">outer [x] label</a></p>\n<blockquote>\n<p>ordinary\n[x]: https://inner.test</p>\n</blockquote>\n",
    );
    try expectDoclinkEndToEnd(
        "list-lazy-continuation",
        "[outer [x] label](target.md)\n\n- ordinary\n[x]: https://inner.test\n",
        null,
        "",
        "<p><a href=\"safe.html\">outer [x] label</a></p>\n<ul>\n<li>ordinary\n[x]: https://inner.test</li>\n</ul>\n",
    );
    try expectDoclinkEndToEnd(
        "indented-list-lazy-continuation",
        "[outer [x] label](target.md)\n\n- ordinary\n  [x]: https://inner.test\n",
        null,
        "",
        "<p><a href=\"safe.html\">outer [x] label</a></p>\n<ul>\n<li>ordinary\n[x]: https://inner.test</li>\n</ul>\n",
    );
    try expectDoclinkEndToEnd(
        "inline-code-wiki-shaped-label",
        "[see `[[missing]]`](target.md)\n",
        null,
        "",
        "<p><a href=\"safe.html\">see <code>[[missing]]</code></a></p>\n",
    );
    try expectDoclinkEndToEnd(
        "real-wiki-token-label",
        "[see [[safe]]](target.md)\n",
        null,
        "",
        "<p>[see <a href=\"safe.html\">safe</a>](target.md)</p>\n",
    );
}

test "documentation links scan independent links after opener overflow end to end" {
    const gpa = std.testing.allocator;
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(gpa);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(gpa);
    try expected.appendSlice(gpa, "<p>");
    for (0..1024) |_| {
        try body.appendSlice(gpa, "[a");
        try expected.appendSlice(gpa, "[a");
    }
    try body.appendSlice(gpa, "\n[x](target.md)\n");
    try expected.appendSlice(gpa, "\n<a href=\"safe.html\">x</a></p>\n");

    try expectDoclinkEndToEnd("opener-overflow", body.items, null, "", expected.items);
}

test "incremental Markdown links leave escaped and nested non-links stable like clean builds" {
    try expectNonLinkIncrementalParity(
        "nested-reference",
        "# [outer [inner] label](target.md)\n\n[inner]: https://inner.test",
        "outer-inner-labeltargetmd",
        "<h1 id=\"outer-inner-labeltargetmd\">[outer <a href=\"https://inner.test\">inner</a> label](target.md)</h1>\n",
    );
    try expectNonLinkIncrementalParity(
        "escaped",
        "# \\[l](target.md)",
        "ltargetmd",
        "<h1 id=\"ltargetmd\">[l](target.md)</h1>\n",
    );
    try expectNonLinkIncrementalParity(
        "nested",
        "# [outer [inner](https://example.test)](target.md)",
        "outer-innertargetmd",
        "<h1 id=\"outer-innertargetmd\">[outer <a href=\"https://example.test\">inner</a>](target.md)</h1>\n",
    );
}

test "incremental heading harvest naturally migrates raw v3 content-digest keys" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-harvest-key-migration", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/index.md", "---\nid: index\n---\n[[safe#l]]\n");
    const target_source = "---\nid: safe\n---\n# [l](target.md)\n";
    try writeTreeFile(io, work, "content/target.md", target_source);

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const harvest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/heading-harvest.json", .{dist});
    defer gpa.free(harvest_path);
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, options)).pages_written);
    const harvest_current = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(harvest_current);

    // Rewrite the otherwise-current v3 entry to the pre-fix key shape: the raw
    // shared content digest, before documentation-link resolution became part
    // of the derivation. Its ids_digest is recomputed over that same raw key,
    // so the next build proves natural key migration rather than an integrity
    // failure: it must miss once and then write the resolution-aware key.
    const raw_key = cache.hexDigest(cache.computePageContentDigest("safe", target_source, &.{}, "", ""));
    const key_marker = "\"harvest_key\": \"";
    const key_start = std.mem.indexOf(u8, harvest_current, key_marker).? + key_marker.len;
    const key_end = std.mem.indexOfScalarPos(u8, harvest_current, key_start, '"') orelse return error.TestUnexpectedResult;
    const current_key = harvest_current[key_start..key_end];
    try std.testing.expect(!std.mem.eql(u8, current_key, &raw_key));
    const with_raw_key = try std.fmt.allocPrint(gpa, "{s}{s}{s}", .{
        harvest_current[0..key_start],
        raw_key,
        harvest_current[key_end..],
    });
    defer gpa.free(with_raw_key);

    const legacy_ids = [_][]const u8{"l"};
    const raw_ids_digest = cache.hexDigest(cache.computeHeadingHarvestIdsDigest("safe", &raw_key, &legacy_ids));
    const digest_marker = "\"ids_digest\": \"";
    const digest_start = std.mem.indexOf(u8, with_raw_key, digest_marker).? + digest_marker.len;
    const legacy_harvest = try std.fmt.allocPrint(gpa, "{s}{s}{s}", .{
        with_raw_key[0..digest_start],
        raw_ids_digest,
        with_raw_key[digest_start + 64 ..],
    });
    defer gpa.free(legacy_harvest);
    try cwd.writeFile(io, .{ .sub_path = harvest_path, .data = legacy_harvest });

    var migration_rec = timings.Recorder.init(io);
    const migration_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .timings = &migration_rec,
    });
    try std.testing.expectEqual(@as(usize, 0), migration_stats.pages_written);
    const harvest_migrated = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(harvest_migrated);
    try std.testing.expectEqualStrings(harvest_current, harvest_migrated);

    // The migration cost is exactly the harvest re-render: unchanged page
    // freshness/evidence fast paths are the same in both builds, while the
    // second build gains one heading-harvest cache hit.
    var warm_rec = timings.Recorder.init(io);
    const warm_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .timings = &warm_rec,
    });
    try std.testing.expectEqual(@as(usize, 0), warm_stats.pages_written);
    try std.testing.expectEqual(
        migration_rec.counters[@backingInt(timings.Counter.fast_path_hits)] + 1,
        warm_rec.counters[@backingInt(timings.Counter.fast_path_hits)],
    );
    const harvest_warm = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(harvest_warm);
    try std.testing.expectEqualStrings(harvest_current, harvest_warm);
}

test "incremental: prior v4 cache format forces exactly one cold rebuild then reuses" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-cache-v5-migration", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/alpha.md", "---\ntitle: Alpha\n---\n\n# Alpha\n");
    try writeTreeFile(io, work, "content/beta.md", "---\ntitle: Beta\n---\n\n# Beta\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, opts)).pages_written);

    // Downgrade on-disk manifest format_version to v4 to simulate pre-upgrade cache.
    const man_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(man_path);
    const man_v5 = try readFileAlloc(io, cwd, man_path, gpa);
    defer gpa.free(man_v5);
    try std.testing.expect(std.mem.indexOf(u8, man_v5, cache.CACHE_FORMAT_VERSION) != null);
    const man_v4 = try std.mem.replaceOwned(u8, gpa, man_v5, cache.CACHE_FORMAT_VERSION, "boris-cache-v4-table-viewport");
    defer gpa.free(man_v4);
    try cwd.writeFile(io, .{ .sub_path = man_path, .data = man_v4 });

    // One cold rebuild migrates the cache back to v5; the next unchanged build reuses all pages.
    const cold = try compileHtmlSite(io, gpa, opts);
    try std.testing.expectEqual(@as(usize, 2), cold.pages_written);
    try std.testing.expectEqual(@as(usize, 2), cold.pages_attempted);

    const migrated = try readFileAlloc(io, cwd, man_path, gpa);
    defer gpa.free(migrated);
    try std.testing.expect(std.mem.indexOf(u8, migrated, cache.CACHE_FORMAT_VERSION) != null);
    try std.testing.expectEqualStrings(man_v5, migrated);

    const warm = try compileHtmlSite(io, gpa, opts);
    try std.testing.expectEqual(@as(usize, 0), warm.pages_written);
}

test "incremental v6 migration retires inventory-proven page without render reuse" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-v6-retirement-migration", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}\n");
    try writeTreeFile(io, work, "content/keep.md", "Keep\n");
    try writeTreeFile(io, work, "content/gone.md", "Retired\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);
    const gone_output = try std.fmt.allocPrint(gpa, "{s}/gone.html", .{dist});
    defer gpa.free(gone_output);
    const gone_source = try std.fmt.allocPrint(gpa, "{s}/gone.md", .{content});
    defer gpa.free(gone_source);
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);
    const man_current = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(man_current);
    const man_v6 = try std.mem.replaceOwned(u8, gpa, man_current, cache.CACHE_FORMAT_VERSION, "boris-cache-v6-content-digest");
    defer gpa.free(man_v6);
    try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = man_v6 });
    try cwd.deleteFile(io, gone_source);

    const migration = try compileHtmlSite(io, gpa, opts);
    try std.testing.expectEqual(@as(usize, 1), migration.pages_written);
    try std.testing.expectError(error.FileNotFound, cwd.statFile(io, gone_output, .{ .follow_symlinks = false }));

    const migrated = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(migrated);
    try std.testing.expect(std.mem.indexOf(u8, migrated, cache.CACHE_FORMAT_VERSION) != null);
    try std.testing.expect(std.mem.indexOf(u8, migrated, "gone.html") == null);
    const artifacts_path = try std.fmt.allocPrint(gpa, "{s}/_boris/proof/artifacts.json", .{dist});
    defer gpa.free(artifacts_path);
    const artifacts = try readFileAlloc(io, cwd, artifacts_path, gpa);
    defer gpa.free(artifacts);
    try std.testing.expect(std.mem.indexOf(u8, artifacts, "gone.html") == null);

    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, opts)).pages_written);
    try std.testing.expectError(error.FileNotFound, cwd.statFile(io, gone_output, .{ .follow_symlinks = false }));
}

test "incremental v6 migration rejects a symlinked retired parent before cache commit" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-v6-retirement-symlink-parent", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}\n");
    try writeTreeFile(io, work, "content/keep.md", "Keep\n");
    try writeTreeFile(io, work, "content/sub/gone.md", "Retired\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);
    const artifacts_path = try std.fmt.allocPrint(gpa, "{s}/_boris/proof/artifacts.json", .{dist});
    defer gpa.free(artifacts_path);
    const gone_output = try std.fmt.allocPrint(gpa, "{s}/sub/gone.html", .{dist});
    defer gpa.free(gone_output);
    const gone_source = try std.fmt.allocPrint(gpa, "{s}/sub/gone.md", .{content});
    defer gpa.free(gone_source);
    const retired_parent = try std.fmt.allocPrint(gpa, "{s}/sub", .{dist});
    defer gpa.free(retired_parent);
    const outside_output = try std.fmt.allocPrint(gpa, "{s}/outside/gone.html", .{work});
    defer gpa.free(outside_output);
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);
    const victim_bytes = try readFileAlloc(io, cwd, gone_output, gpa);
    defer gpa.free(victim_bytes);
    const artifacts_before = try readFileAlloc(io, cwd, artifacts_path, gpa);
    defer gpa.free(artifacts_before);
    const man_current = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(man_current);
    const man_v6 = try std.mem.replaceOwned(u8, gpa, man_current, cache.CACHE_FORMAT_VERSION, "boris-cache-v6-content-digest");
    defer gpa.free(man_v6);
    try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = man_v6 });
    try cwd.deleteFile(io, gone_source);

    try cwd.deleteTree(io, retired_parent);
    try writeTreeFile(io, work, "outside/gone.html", victim_bytes);
    cwd.symLink(io, "../outside", retired_parent, .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    try std.testing.expectError(error.TargetOutputSymlink, compileHtmlSite(io, gpa, opts));
    const outside_after_failure = try readFileAlloc(io, cwd, outside_output, gpa);
    defer gpa.free(outside_after_failure);
    try std.testing.expectEqualStrings(victim_bytes, outside_after_failure);

    const failed_manifest = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(failed_manifest);
    try std.testing.expectEqualStrings(man_v6, failed_manifest);
    try std.testing.expect(std.mem.indexOf(u8, failed_manifest, "sub/gone.html") != null);
    const artifacts_after_failure = try readFileAlloc(io, cwd, artifacts_path, gpa);
    defer gpa.free(artifacts_after_failure);
    try std.testing.expectEqualStrings(artifacts_before, artifacts_after_failure);

    try cwd.deleteFile(io, retired_parent);
    try cwd.createDirPath(io, retired_parent);
    try cwd.writeFile(io, .{ .sub_path = gone_output, .data = victim_bytes });
    const migration = try compileHtmlSite(io, gpa, opts);
    try std.testing.expectEqual(@as(usize, 1), migration.pages_written);
    try std.testing.expectError(error.FileNotFound, cwd.statFile(io, gone_output, .{ .follow_symlinks = false }));
    const migrated = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(migrated);
    try std.testing.expect(std.mem.indexOf(u8, migrated, cache.CACHE_FORMAT_VERSION) != null);
    try std.testing.expect(std.mem.indexOf(u8, migrated, "sub/gone.html") == null);
    const artifacts_after_migration = try readFileAlloc(io, cwd, artifacts_path, gpa);
    defer gpa.free(artifacts_after_migration);
    try std.testing.expect(std.mem.indexOf(u8, artifacts_after_migration, "sub/gone.html") == null);
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, opts)).pages_written);
}

test "incremental v6 migration preserves unproven and inconsistent candidates" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-v6-unproven-retirement", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}\n");
    try writeTreeFile(io, work, "content/keep.md", "Keep\n");
    try writeTreeFile(io, work, "content/gone.md", "Retired\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);
    const gone_output = try std.fmt.allocPrint(gpa, "{s}/gone.html", .{dist});
    defer gpa.free(gone_output);
    const sentinel_output = try std.fmt.allocPrint(gpa, "{s}/owner.txt", .{dist});
    defer gpa.free(sentinel_output);
    const gone_source = try std.fmt.allocPrint(gpa, "{s}/gone.md", .{content});
    defer gpa.free(gone_source);
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);
    const foreign = "foreign replacement bytes\n";
    try cwd.writeFile(io, .{ .sub_path = gone_output, .data = foreign });
    try cwd.writeFile(io, .{ .sub_path = sentinel_output, .data = "deployment owned\n" });
    const man_current = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(man_current);
    const man_v6 = try std.mem.replaceOwned(u8, gpa, man_current, cache.CACHE_FORMAT_VERSION, "boris-cache-v6-content-digest");
    defer gpa.free(man_v6);
    try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = man_v6 });
    try cwd.deleteFile(io, gone_source);

    _ = try compileHtmlSite(io, gpa, opts);
    const after = try readFileAlloc(io, cwd, gone_output, gpa);
    defer gpa.free(after);
    try std.testing.expectEqualStrings(foreign, after);
    const sentinel = try readFileAlloc(io, cwd, sentinel_output, gpa);
    defer gpa.free(sentinel);
    try std.testing.expectEqualStrings("deployment owned\n", sentinel);
}

test "incremental v6 migration preserves current static output at a retired page path" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-v6-static-handoff", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}\n");
    try writeTreeFile(io, work, "content/keep.md", "Keep\n");
    try writeTreeFile(io, work, "content/gone.md", "Retired\n");
    const static_root = try std.fmt.allocPrint(gpa, "{s}/static", .{work});
    defer gpa.free(static_root);
    try cwd.createDirPath(io, static_root);

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const static_dir = try std.fmt.allocPrint(gpa, "{s}/static", .{work});
    defer gpa.free(static_dir);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);
    const gone_output = try std.fmt.allocPrint(gpa, "{s}/gone.html", .{dist});
    defer gpa.free(gone_output);
    const gone_source = try std.fmt.allocPrint(gpa, "{s}/gone.md", .{content});
    defer gpa.free(gone_source);
    const static_gone = try std.fmt.allocPrint(gpa, "{s}/gone.html", .{static_dir});
    defer gpa.free(static_gone);
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .static_dir = static_dir,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);
    const prior_bytes = try readFileAlloc(io, cwd, gone_output, gpa);
    defer gpa.free(prior_bytes);
    try cwd.writeFile(io, .{ .sub_path = static_gone, .data = prior_bytes });
    const man_current = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(man_current);
    const man_v6 = try std.mem.replaceOwned(u8, gpa, man_current, cache.CACHE_FORMAT_VERSION, "boris-cache-v6-content-digest");
    defer gpa.free(man_v6);
    try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = man_v6 });
    try cwd.deleteFile(io, gone_source);

    _ = try compileHtmlSite(io, gpa, opts);
    const after = try readFileAlloc(io, cwd, gone_output, gpa);
    defer gpa.free(after);
    try std.testing.expectEqualStrings(prior_bytes, after);
    const artifacts_path = try std.fmt.allocPrint(gpa, "{s}/_boris/proof/artifacts.json", .{dist});
    defer gpa.free(artifacts_path);
    const artifacts = try readFileAlloc(io, cwd, artifacts_path, gpa);
    defer gpa.free(artifacts);
    try std.testing.expect(std.mem.indexOf(u8, artifacts, "\"kind\": \"static-file\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, artifacts, "gone.html") != null);
}

test "incremental v6 migration malformed candidates fail closed without breaking compilation" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-v6-malformed-retirement", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}\n");
    try writeTreeFile(io, work, "content/keep.md", "Keep\n");
    try writeTreeFile(io, work, "content/badhex.md", "BadHex\n");
    try writeTreeFile(io, work, "content/badpath.md", "BadPath\n");
    try writeTreeFile(io, work, "content/badsize.md", "BadSize\n");
    try writeTreeFile(io, work, "content/wrongdigest.md", "WrongDigest\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 5), (try compileHtmlSite(io, gpa, opts)).pages_written);

    // Record the genuine retired bytes for later comparison, then rewrite the
    // manifest as v6 with one malformed or inconsistent field per candidate.
    var genuine: [4][]u8 = undefined;
    const names = [_][]const u8{ "badhex", "badpath", "badsize", "wrongdigest" };
    for (names, 0..) |name, i| {
        const out_path = try std.fmt.allocPrint(gpa, "{s}/{s}.html", .{ dist, name });
        defer gpa.free(out_path);
        genuine[i] = try readFileAlloc(io, cwd, out_path, gpa);
    }
    defer for (genuine) |bytes| gpa.free(bytes);

    const man_current = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(man_current);
    var parsed = try std.json.parseFromSlice(compile_cache.ParsedCacheManifest, gpa, man_current, .{});
    defer parsed.deinit();
    for (parsed.value.entries) |*entry| {
        if (std.mem.eql(u8, entry.entity_id, "badhex")) {
            entry.output_digest = "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz";
        } else if (std.mem.eql(u8, entry.entity_id, "badpath")) {
            entry.output_path = "badpath2.html";
        } else if (std.mem.eql(u8, entry.entity_id, "badsize")) {
            entry.output_size += 1;
        } else if (std.mem.eql(u8, entry.entity_id, "wrongdigest")) {
            entry.output_digest = "0000000000000000000000000000000000000000000000000000000000000000";
        }
    }
    parsed.value.format_version = "boris-cache-v6-content-digest";
    const man_v6 = try std.json.Stringify.valueAlloc(gpa, parsed.value, .{});
    defer gpa.free(man_v6);
    try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = man_v6 });

    // Place genuine `badpath` bytes at the bit-flipped path too: even when the
    // flipped nomination lands on real bytes, entity/path inconsistency must
    // keep cleanup from treating it as a proven victim.
    const flipped_output = try std.fmt.allocPrint(gpa, "{s}/badpath2.html", .{dist});
    defer gpa.free(flipped_output);
    try cwd.writeFile(io, .{ .sub_path = flipped_output, .data = genuine[1] });

    for (names) |name| {
        const source_path = try std.fmt.allocPrint(gpa, "{s}/{s}.md", .{ content, name });
        defer gpa.free(source_path);
        try cwd.deleteFile(io, source_path);
    }

    // Compilation itself must stay green: unproven legacy candidates are
    // preserved fail-closed, never treated as fatal.
    const migration = try compileHtmlSite(io, gpa, opts);
    try std.testing.expectEqual(@as(usize, 1), migration.pages_written);
    for (names, 0..) |name, i| {
        const out_path = try std.fmt.allocPrint(gpa, "{s}/{s}.html", .{ dist, name });
        defer gpa.free(out_path);
        const after = try readFileAlloc(io, cwd, out_path, gpa);
        defer gpa.free(after);
        try std.testing.expectEqualStrings(genuine[i], after);
    }
    const flipped_after = try readFileAlloc(io, cwd, flipped_output, gpa);
    defer gpa.free(flipped_after);
    try std.testing.expectEqualStrings(genuine[1], flipped_after);
}

test "incremental v6 migration without prior inventory preserves retired page fail-closed" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-v6-no-inventory-retirement", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}\n");
    try writeTreeFile(io, work, "content/keep.md", "Keep\n");
    try writeTreeFile(io, work, "content/gone.md", "Retired\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);
    const artifacts_path = try std.fmt.allocPrint(gpa, "{s}/_boris/proof/artifacts.json", .{dist});
    defer gpa.free(artifacts_path);
    const gone_output = try std.fmt.allocPrint(gpa, "{s}/gone.html", .{dist});
    defer gpa.free(gone_output);
    const gone_source = try std.fmt.allocPrint(gpa, "{s}/gone.md", .{content});
    defer gpa.free(gone_source);
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);
    const genuine = try readFileAlloc(io, cwd, gone_output, gpa);
    defer gpa.free(genuine);
    const man_current = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(man_current);
    const man_v6 = try std.mem.replaceOwned(u8, gpa, man_current, cache.CACHE_FORMAT_VERSION, "boris-cache-v6-content-digest");
    defer gpa.free(man_v6);
    try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = man_v6 });
    // Remove the corroborating inventory: ownership can no longer be proven,
    // so the candidate must survive even though its live bytes are genuine.
    try cwd.deleteFile(io, artifacts_path);
    try cwd.deleteFile(io, gone_source);

    const migration = try compileHtmlSite(io, gpa, opts);
    try std.testing.expectEqual(@as(usize, 1), migration.pages_written);
    const after = try readFileAlloc(io, cwd, gone_output, gpa);
    defer gpa.free(after);
    try std.testing.expectEqualStrings(genuine, after);
}

test "incremental v6 migration namespace protection is transitional scan ownership" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-v6-namespace-transition", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}\n");
    try writeTreeFile(io, work, "content/keep.md", "Keep\n");
    try writeTreeFile(io, work, "content/victim.md", "---\nid: x.assets/foo\n---\nRetired\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);
    const victim_output = try std.fmt.allocPrint(gpa, "{s}/x.assets/foo.html", .{dist});
    defer gpa.free(victim_output);
    const victim_source = try std.fmt.allocPrint(gpa, "{s}/victim.md", .{content});
    defer gpa.free(victim_source);
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);
    const foreign = "foreign namespace replacement\n";
    try cwd.writeFile(io, .{ .sub_path = victim_output, .data = foreign });
    const man_current = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(man_current);
    const man_v6 = try std.mem.replaceOwned(u8, gpa, man_current, cache.CACHE_FORMAT_VERSION, "boris-cache-v6-content-digest");
    defer gpa.free(man_v6);
    try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = man_v6 });
    try cwd.deleteFile(io, victim_source);

    const migration = try compileHtmlSite(io, gpa, opts);
    try std.testing.expectEqual(@as(usize, 1), migration.pages_written);
    const after_first = try readFileAlloc(io, cwd, victim_output, gpa);
    defer gpa.free(after_first);
    try std.testing.expectEqualStrings(foreign, after_first);

    // The protection is deliberately scoped to the migration run. Once the
    // successful v7 inventory no longer records the retired page, ordinary
    // content-local scan ownership applies to the unrecorded namespace file.
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, opts)).pages_written);
    try std.testing.expectError(error.FileNotFound, cwd.statFile(io, victim_output, .{ .follow_symlinks = false }));
}

test "incremental v6 migration protects missing-inventory namespace victim for one run" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-v6-missing-inventory-namespace", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}\n");
    try writeTreeFile(io, work, "content/keep.md", "Keep\n");
    try writeTreeFile(io, work, "content/victim.md", "---\nid: x.assets/foo\n---\nRetired\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);
    const artifacts_path = try std.fmt.allocPrint(gpa, "{s}/_boris/proof/artifacts.json", .{dist});
    defer gpa.free(artifacts_path);
    const victim_output = try std.fmt.allocPrint(gpa, "{s}/x.assets/foo.html", .{dist});
    defer gpa.free(victim_output);
    const victim_source = try std.fmt.allocPrint(gpa, "{s}/victim.md", .{content});
    defer gpa.free(victim_source);
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);
    const foreign = "foreign namespace replacement\n";
    try cwd.writeFile(io, .{ .sub_path = victim_output, .data = foreign });
    const man_current = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(man_current);
    const man_v6 = try std.mem.replaceOwned(u8, gpa, man_current, cache.CACHE_FORMAT_VERSION, "boris-cache-v6-content-digest");
    defer gpa.free(man_v6);
    try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = man_v6 });
    try cwd.deleteFile(io, artifacts_path);
    try cwd.deleteFile(io, victim_source);

    // Without inventory, html-page ownership can never be proven. The legacy
    // manifest path is still same-run protection evidence, so content-local
    // scan cleanup cannot delete the foreign file during the migration run.
    try std.testing.expectEqual(@as(usize, 1), (try compileHtmlSite(io, gpa, opts)).pages_written);
    const after_first = try readFileAlloc(io, cwd, victim_output, gpa);
    defer gpa.free(after_first);
    try std.testing.expectEqualStrings(foreign, after_first);

    // Once the v7 commit has retired the legacy evidence, the ordinary
    // transitional scan-owned namespace rule applies on the next run.
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, opts)).pages_written);
    try std.testing.expectError(error.FileNotFound, cwd.statFile(io, victim_output, .{ .follow_symlinks = false }));
}

test "incremental v6 migration wrong-kind inventory cannot delete through static cleanup" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-v6-wrong-kind-inventory", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}\n");
    try writeTreeFile(io, work, "content/keep.md", "Keep\n");
    try writeTreeFile(io, work, "content/victim.md", "Retired\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);
    const artifacts_path = try std.fmt.allocPrint(gpa, "{s}/_boris/proof/artifacts.json", .{dist});
    defer gpa.free(artifacts_path);
    const victim_output = try std.fmt.allocPrint(gpa, "{s}/victim.html", .{dist});
    defer gpa.free(victim_output);
    const victim_source = try std.fmt.allocPrint(gpa, "{s}/victim.md", .{content});
    defer gpa.free(victim_source);
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);
    const genuine = try readFileAlloc(io, cwd, victim_output, gpa);
    defer gpa.free(genuine);
    const man_current = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(man_current);
    const man_v6 = try std.mem.replaceOwned(u8, gpa, man_current, cache.CACHE_FORMAT_VERSION, "boris-cache-v6-content-digest");
    defer gpa.free(man_v6);
    try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = man_v6 });

    const inventory_bytes = try readFileAlloc(io, cwd, artifacts_path, gpa);
    defer gpa.free(inventory_bytes);
    var inventory_json = try std.json.parseFromSlice(std.json.Value, gpa, inventory_bytes, .{});
    defer inventory_json.deinit();
    const artifacts = inventory_json.value.object.getPtr("artifacts").?;
    var mutated = false;
    for (artifacts.array.items) |*record| {
        const path = record.object.get("path").?.string;
        if (!std.mem.eql(u8, path, "victim.html")) continue;
        try record.object.put(inventory_json.arena.allocator(), "kind", .{ .string = "static-file" });
        try record.object.put(inventory_json.arena.allocator(), "producer", .{ .string = "static-files" });
        try record.object.put(inventory_json.arena.allocator(), "semantics", .{ .string = "static" });
        mutated = true;
    }
    try std.testing.expect(mutated);
    const wrong_kind_inventory = try std.json.Stringify.valueAlloc(gpa, inventory_json.value, .{});
    defer gpa.free(wrong_kind_inventory);
    try cwd.writeFile(io, .{ .sub_path = artifacts_path, .data = wrong_kind_inventory });
    try cwd.deleteFile(io, victim_source);

    const migration = try compileHtmlSite(io, gpa, opts);
    try std.testing.expectEqual(@as(usize, 1), migration.pages_written);
    const after_first = try readFileAlloc(io, cwd, victim_output, gpa);
    defer gpa.free(after_first);
    try std.testing.expectEqualStrings(genuine, after_first);

    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, opts)).pages_written);
    const after_second = try readFileAlloc(io, cwd, victim_output, gpa);
    defer gpa.free(after_second);
    try std.testing.expectEqualStrings(genuine, after_second);
}

test "incremental: constant layout and theme digests preserve per-layout invalidation" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-const-per-layout", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "theme/layouts/main.html", "<html><link href=\"{{asset-url assets/css/main.css}}\">{{content}}{{footer}}</html>");
    try writeTreeFile(io, work, "theme/layouts/alt.html", "<html><link href=\"{{asset-url assets/css/alt.css}}\">{{content}}</html>");
    try writeTreeFile(io, work, "theme/footer.html", "<footer>v1</footer>");
    try writeTreeFile(io, work, "theme/assets/css/main.css", "/* main v1 */");
    try writeTreeFile(io, work, "theme/assets/css/alt.css", "/* alt v1 */");
    try writeTreeFile(io, work, "content/alpha.md", "---\ntitle: Alpha\n---\n\n# Alpha\n");
    try writeTreeFile(io, work, "content/beta.md", "---\ntitle: Beta\n---\n\n# Beta\n");
    try writeTreeFile(io, work, "content/gamma.md", "---\ntitle: Gamma\n---\n\n# Gamma\n");

    const main_layout = try std.fmt.allocPrint(gpa, "{s}/theme/layouts/main.html", .{work});
    defer gpa.free(main_layout);
    const alt_layout = try std.fmt.allocPrint(gpa, "{s}/theme/layouts/alt.html", .{work});
    defer gpa.free(alt_layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    const rules = [_]layout_select.LayoutRule{
        .{ .kind = .id, .value = "beta", .layout_path = alt_layout },
    };
    const opts: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = main_layout,
        .layout_rules = &rules,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 3), (try compileHtmlSite(io, gpa, opts)).pages_written);
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, opts)).pages_written);

    // Editing alt.html invalidates only beta.
    try writeTreeFile(io, work, "theme/layouts/alt.html", "<html><link href=\"{{asset-url assets/css/alt.css}}\"><section>{{content}}</section></html>");
    try std.testing.expectEqual(@as(usize, 1), (try compileHtmlSite(io, gpa, opts)).pages_written);

    // Editing main.css invalidates only alpha and gamma (layouts referencing main.css).
    try writeTreeFile(io, work, "theme/assets/css/main.css", "/* main v2 */");
    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);

    // Editing footer.html invalidates only alpha and gamma (main.html has {{footer}}, alt.html does not).
    try writeTreeFile(io, work, "theme/footer.html", "<footer>v2</footer>");
    try std.testing.expectEqual(@as(usize, 2), (try compileHtmlSite(io, gpa, opts)).pages_written);

    // Editing alt.css invalidates only beta.
    try writeTreeFile(io, work, "theme/assets/css/alt.css", "/* alt v2 */");
    try std.testing.expectEqual(@as(usize, 1), (try compileHtmlSite(io, gpa, opts)).pages_written);

    // Unchanged run reuses every page.
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, opts)).pages_written);
}

test "incremental: constant layout and theme digests preserve multi-target isolation" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-const-multitarget", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "theme-a/layouts/main.html", "<html data-t=\"a\"><link href=\"{{asset-url assets/css/a.css}}\">{{content}}</html>");
    try writeTreeFile(io, work, "theme-a/assets/css/a.css", "/* a v1 */");
    try writeTreeFile(io, work, "theme-b/layouts/main.html", "<html data-t=\"b\"><link href=\"{{asset-url assets/css/b.css}}\">{{content}}</html>");
    try writeTreeFile(io, work, "theme-b/assets/css/b.css", "/* b v1 */");
    try writeTreeFile(io, work, "content/index.md", "---\ntitle: Home\n---\n\n# Home\n");
    try writeTreeFile(io, work, "content/about.md", "---\ntitle: About\n---\n\n# About\n");

    const layout_a = try std.fmt.allocPrint(gpa, "{s}/theme-a/layouts/main.html", .{work});
    defer gpa.free(layout_a);
    const layout_b = try std.fmt.allocPrint(gpa, "{s}/theme-b/layouts/main.html", .{work});
    defer gpa.free(layout_b);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist_a = try std.fmt.allocPrint(gpa, "{s}/dist-a", .{work});
    defer gpa.free(dist_a);
    const dist_b = try std.fmt.allocPrint(gpa, "{s}/dist-b", .{work});
    defer gpa.free(dist_b);

    const targets = [_]target_mod.TargetSpec{
        .{ .name = "alpha", .output_dir = dist_a, .layout_path = layout_a },
        .{ .name = "beta", .output_dir = dist_b, .layout_path = layout_b },
    };
    const base_opts: CompileOptions = .{
        .content_root = content,
        .layout_path = layout_a,
        .incremental = true,
        .quiet = true,
    };

    try std.testing.expectEqual(@as(usize, 4), (try compile.compileHtmlSiteMulti(io, gpa, &targets, base_opts)).pages_written);
    try std.testing.expectEqual(@as(usize, 0), (try compile.compileHtmlSiteMulti(io, gpa, &targets, base_opts)).pages_written);

    // Theme-a asset edit rebuilds only target alpha (2 pages), leaving beta cached.
    try writeTreeFile(io, work, "theme-a/assets/css/a.css", "/* a v2 */");
    try std.testing.expectEqual(@as(usize, 2), (try compile.compileHtmlSiteMulti(io, gpa, &targets, base_opts)).pages_written);

    // Theme-b layout edit rebuilds only target beta (2 pages), leaving alpha cached.
    try writeTreeFile(io, work, "theme-b/layouts/main.html", "<html data-t=\"b2\"><link href=\"{{asset-url assets/css/b.css}}\">{{content}}</html>");
    try std.testing.expectEqual(@as(usize, 2), (try compile.compileHtmlSiteMulti(io, gpa, &targets, base_opts)).pages_written);

    // Subsequent unchanged build reuses both targets; both manifests carry v5.
    try std.testing.expectEqual(@as(usize, 0), (try compile.compileHtmlSiteMulti(io, gpa, &targets, base_opts)).pages_written);
    const man_a_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist_a});
    defer gpa.free(man_a_path);
    const man_b_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist_b});
    defer gpa.free(man_b_path);
    const man_a = try readFileAlloc(io, cwd, man_a_path, gpa);
    defer gpa.free(man_a);
    const man_b = try readFileAlloc(io, cwd, man_b_path, gpa);
    defer gpa.free(man_b);
    try std.testing.expect(std.mem.indexOf(u8, man_a, cache.CACHE_FORMAT_VERSION) != null);
    try std.testing.expect(std.mem.indexOf(u8, man_b, cache.CACHE_FORMAT_VERSION) != null);
    try std.testing.expect(!std.mem.eql(u8, man_a, man_b));
}

test "incremental: layout/theme-heavy corpus hashes constant inputs once per build" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-const-hash-bytes", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const layout_pad_len: usize = 16 * 1024;
    const css_pad_len: usize = 32 * 1024;
    const footer_pad_len: usize = 4 * 1024;
    const page_count: usize = 24;

    var layout_buf: std.ArrayList(u8) = .empty;
    defer layout_buf.deinit(gpa);
    try layout_buf.appendSlice(gpa, "<html><link href=\"{{asset-url assets/css/site.css}}\"><body>{{content}}{{footer}}<!-- ");
    try layout_buf.appendNTimes(gpa, 'L', layout_pad_len);
    try layout_buf.appendSlice(gpa, " --></body></html>");

    var css_buf: std.ArrayList(u8) = .empty;
    defer css_buf.deinit(gpa);
    try css_buf.appendSlice(gpa, "/* ");
    try css_buf.appendNTimes(gpa, 'C', css_pad_len);
    try css_buf.appendSlice(gpa, " */");

    var footer_buf: std.ArrayList(u8) = .empty;
    defer footer_buf.deinit(gpa);
    try footer_buf.appendSlice(gpa, "<footer>");
    try footer_buf.appendNTimes(gpa, 'F', footer_pad_len);
    try footer_buf.appendSlice(gpa, "</footer>");

    try writeTreeFile(io, work, "theme/layouts/main.html", layout_buf.items);
    try writeTreeFile(io, work, "theme/assets/css/site.css", css_buf.items);
    try writeTreeFile(io, work, "theme/footer.html", footer_buf.items);

    for (0..page_count) |i| {
        const rel = try std.fmt.allocPrint(gpa, "content/page-{d:0>2}.md", .{i});
        defer gpa.free(rel);
        const body = try std.fmt.allocPrint(gpa, "---\ntitle: Page {d}\n---\n\n# Page {d}\n\nShort body.\n", .{ i, i });
        defer gpa.free(body);
        try writeTreeFile(io, work, rel, body);
    }

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/theme/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    const constant_payload_bytes: u64 = layout_buf.items.len + css_buf.items.len + footer_buf.items.len;

    // Cold build, then measured incremental no-op build.
    try std.testing.expectEqual(page_count, (try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    })).pages_written);

    var recorder = timings.Recorder.init(io);
    const warm = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .timings = &recorder,
    });
    try std.testing.expectEqual(@as(usize, 0), warm.pages_written);

    const hashed = recorder.counters[@backingInt(timings.Counter.hash_bytes)];
    // Constant layout/theme bytes are hashed once (included in hash_bytes),
    // not repeated for each of the 24 pages.
    try std.testing.expect(hashed > constant_payload_bytes);
    try std.testing.expect(hashed < constant_payload_bytes * 2);

    // Editing layout still invalidates every page sharing it.
    try layout_buf.appendSlice(gpa, "<!-- edit -->");
    try writeTreeFile(io, work, "theme/layouts/main.html", layout_buf.items);
    try std.testing.expectEqual(page_count, (try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    })).pages_written);

    // Editing theme CSS still invalidates every page referencing it.
    try css_buf.appendSlice(gpa, "\n/* edit */");
    try writeTreeFile(io, work, "theme/assets/css/site.css", css_buf.items);
    try std.testing.expectEqual(page_count, (try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    })).pages_written);

    // Unchanged rebuild reuses all pages.
    try std.testing.expectEqual(@as(usize, 0), (try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    })).pages_written);
}

test "--timings attributes dependency_expand and distinguishes leaf, cascade, include, and unchanged incremental builds" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/timings-inc-attr", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<!doctype html><html><body><main>{{content}}</main><footer>{{parent}}</footer></body></html>");
    try writeTreeFile(io, work, "content/includes/shared.md", "Shared note v1.\n");
    try writeTreeFile(io, work, "content/page-0.md", "---\nid: page-0\ntitle: Root\n---\n\n# Root\n\nNext: [[page-1]]\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/page-1.md", "---\nid: page-1\ntitle: Ring One\nparent: page-0\n---\n\n# Ring One\n\nNext: [[page-2]]\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/page-2.md", "---\nid: page-2\ntitle: Ring Two\nparent: page-0\n---\n\n# Ring Two\n\nBack: [[page-0]]\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/leaf.md", "---\nid: leaf\ntitle: Unreferenced Leaf\nparent: page-0\n---\n\n# Unreferenced Leaf\n\nRoot: [[page-0]]\n\n{{include includes/shared.md}}\n\nLeaf v1\n");

    const layout = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    // 1. Cold non-incremental build: no dependency_expand phase, all 4 pages dirty.
    var cold_rec = timings.Recorder.init(io);
    const cold_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = false,
        .timings = &cold_rec,
    });
    try std.testing.expectEqual(@as(usize, 4), cold_stats.pages_written);
    try std.testing.expect(!cold_rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
    try std.testing.expectEqual(@as(u64, 4), cold_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 0), cold_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 21), cold_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 21), cold_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 6), cold_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 4), cold_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 0), cold_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    // Cold fresh target: 0 intra-stage page renames + 2 metadata replaces (search, inventory) + 1 fresh-dir commit rename.
    try std.testing.expectEqual(@as(u64, 3), cold_rec.counters[@backingInt(timings.Counter.stage_renames)]);
    try std.testing.expect(cold_rec.ever_started[@backingInt(timings.Phase.stage_commit)]);
    const cold_json = try cold_rec.renderJson(gpa, "html");
    defer gpa.free(cold_json);
    try std.testing.expect(std.mem.indexOf(u8, cold_json, "\"dependency_expand\"") == null);
    try std.testing.expect(std.mem.indexOf(u8, cold_json, "\"stage_commit\"") != null);

    // 2. Seed incremental cache (first incremental build over existing dist).
    var seed_rec = timings.Recorder.init(io);
    const seed_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &seed_rec,
    });
    try std.testing.expectEqual(@as(usize, 4), seed_stats.pages_written);
    try std.testing.expect(seed_rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
    try std.testing.expect(seed_rec.ever_started[@backingInt(timings.Phase.stage_commit)]);
    try std.testing.expectEqual(@as(u64, 4), seed_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 0), seed_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 28), seed_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 27), seed_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 8), seed_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 4), seed_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 0), seed_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    // Existing target: 4 metadata intra-stage replaces + 8 per-file commit renames (0 intra-stage page renames).
    try std.testing.expectEqual(@as(u64, 12), seed_rec.counters[@backingInt(timings.Counter.stage_renames)]);

    // 3. Unchanged incremental rebuild: dependency_expand still attributed, 0 dirty, 4 cached.
    var unchanged_rec = timings.Recorder.init(io);
    const unchanged_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &unchanged_rec,
    });
    try std.testing.expectEqual(@as(usize, 0), unchanged_stats.pages_written);
    try std.testing.expect(unchanged_rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
    try std.testing.expect(unchanged_rec.ever_started[@backingInt(timings.Phase.stage_commit)]);
    try std.testing.expectEqual(@as(u64, 0), unchanged_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 4), unchanged_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 4), unchanged_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 0), unchanged_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 0), unchanged_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 8), unchanged_rec.counters[@backingInt(timings.Counter.stage_renames)]);
    try std.testing.expectEqual(@as(u64, 14), unchanged_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 11), unchanged_rec.counters[@backingInt(timings.Counter.output_hashes)]);

    // 4. True-leaf edit: only the unreferenced leaf renders (1 dirty, 3 cached skips, 5 committed files).
    try writeTreeFile(io, work, "content/leaf.md", "---\nid: leaf\ntitle: Unreferenced Leaf\nparent: page-0\n---\n\n# Unreferenced Leaf\n\nRoot: [[page-0]]\n\n{{include includes/shared.md}}\n\nLeaf v2\n");
    var leaf_rec = timings.Recorder.init(io);
    const leaf_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &leaf_rec,
    });
    try std.testing.expectEqual(@as(usize, 1), leaf_stats.pages_written);
    try std.testing.expect(leaf_rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
    try std.testing.expect(leaf_rec.ever_started[@backingInt(timings.Phase.stage_commit)]);
    try std.testing.expectEqual(@as(u64, 1), leaf_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 3), leaf_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 5), leaf_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 1), leaf_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 0), leaf_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 9), leaf_rec.counters[@backingInt(timings.Counter.stage_renames)]);
    try std.testing.expectEqual(@as(u64, 32), leaf_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 28), leaf_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    const leaf_json = try leaf_rec.renderJson(gpa, "html");
    defer gpa.free(leaf_json);
    try std.testing.expect(std.mem.indexOf(u8, leaf_json, "\"dependency_expand\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, leaf_json, "\"dirty_pages\": 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, leaf_json, "\"cached_page_skips\": 3") != null);

    // 5. Ring-cascade edit: editing page-2 cascades through page-1 -> page-0 -> leaf.
    //    fast_path_hits still records pre-expansion freshness hits, while dirty_pages /
    //    cached_page_skips report the true post-expansion render set (4 dirty, 0 skips).
    //    Because page-0, page-1, and leaf re-render to bytes identical to their
    //    verified live outputs, only page-2.html is staged and committed (5 committed files)
    //    and the 3 unchanged pages feed the post-render overlay from retained verified bytes
    //    (0 extra reads, 0 extra hashes — matching true-leaf's 32 reads / 28 hashes).
    try writeTreeFile(io, work, "content/page-2.md", "---\nid: page-2\ntitle: Ring Two\nparent: page-0\n---\n\n# Ring Two\n\nBack: [[page-0]]\n\n{{include includes/shared.md}}\n\nCascade v2\n");
    var cascade_rec = timings.Recorder.init(io);
    const cascade_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &cascade_rec,
    });
    try std.testing.expectEqual(@as(usize, 1), cascade_stats.pages_written);
    try std.testing.expectEqual(@as(usize, 3), cascade_stats.pages_reused);
    try std.testing.expectEqual(@as(usize, 4), cascade_stats.pages_rendered);
    try std.testing.expect(cascade_rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
    try std.testing.expect(cascade_rec.ever_started[@backingInt(timings.Phase.stage_commit)]);
    try std.testing.expectEqual(@as(u64, 4), cascade_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 0), cascade_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expect(cascade_rec.counters[@backingInt(timings.Counter.fast_path_hits)] > 0);
    try std.testing.expectEqual(@as(u64, 5), cascade_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 1), cascade_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 3), cascade_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 9), cascade_rec.counters[@backingInt(timings.Counter.stage_renames)]);
    try std.testing.expectEqual(@as(u64, 32), cascade_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 28), cascade_rec.counters[@backingInt(timings.Counter.output_hashes)]);

    // 6. Shared include edit: invalidates all 4 consumer pages directly at fingerprint time.
    //    Every page changes rendered HTML, so all 4 are staged and committed (8 files, 12 renames).
    try writeTreeFile(io, work, "content/includes/shared.md", "Shared note v2.\n");
    var include_rec = timings.Recorder.init(io);
    const include_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &include_rec,
    });
    try std.testing.expectEqual(@as(usize, 4), include_stats.pages_written);
    try std.testing.expect(include_rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
    try std.testing.expect(include_rec.ever_started[@backingInt(timings.Phase.stage_commit)]);
    try std.testing.expectEqual(@as(u64, 4), include_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 0), include_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 8), include_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 4), include_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 0), include_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 12), include_rec.counters[@backingInt(timings.Counter.stage_renames)]);
    try std.testing.expectEqual(@as(u64, 32), include_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 28), include_rec.counters[@backingInt(timings.Counter.output_hashes)]);
}

test "--timings exact output_reads and output_hashes across full evidence derivation and reuse" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/timings-exact-output-io", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<!doctype html><html><body><main>{{content}}</main></body></html>");
    try writeTreeFile(io, work, "content/page-0.md", "---\nid: page-0\ntitle: Root\n---\n\n# Root\n");
    try writeTreeFile(io, work, "content/page-1.md", "---\nid: page-1\ntitle: Child\nparent: page-0\n---\n\n# Child\n");

    const layout = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    var first_rec = timings.Recorder.init(io);
    const first_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &first_rec,
    });
    const first_total = first_rec.totalNs();
    try std.testing.expectEqual(@as(usize, 2), first_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 2), first_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 0), first_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 6), first_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 23), first_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 23), first_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try kit.expectPhaseSumScope(&first_rec, first_total, &kit.incremental_html_phases, &.{});

    var reuse_rec = timings.Recorder.init(io);
    const reuse_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &reuse_rec,
    });
    const reuse_total = reuse_rec.totalNs();
    try std.testing.expectEqual(@as(usize, 0), reuse_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 0), reuse_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 2), reuse_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 4), reuse_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 12), reuse_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 9), reuse_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try kit.expectPhaseSumScope(&reuse_rec, reuse_total, &kit.incremental_reuse_html_phases, &kit.evidence_derivation_phases);
    const reuse_json = try reuse_rec.renderJson(gpa, "html");
    defer gpa.free(reuse_json);
    try std.testing.expect(std.mem.indexOf(u8, reuse_json, "\"evidence_state\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, reuse_json, "\"checks\"") == null);
    try std.testing.expect(std.mem.indexOf(u8, reuse_json, "\"claims\"") == null);
    try std.testing.expect(std.mem.indexOf(u8, reuse_json, "\"touches\"") == null);
    try std.testing.expect(std.mem.indexOf(u8, reuse_json, "\"proof_pack\"") == null);

    try writeTreeFile(io, work, "content/page-1.md", "---\nid: page-1\ntitle: Child\nparent: page-0\n---\n\n# Child\n\nUpdated.\n");
    var leaf_rec = timings.Recorder.init(io);
    const leaf_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &leaf_rec,
    });
    const leaf_total = leaf_rec.totalNs();
    try std.testing.expectEqual(@as(usize, 1), leaf_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 1), leaf_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 1), leaf_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 5), leaf_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 28), leaf_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 24), leaf_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try kit.expectPhaseSumScope(&leaf_rec, leaf_total, &kit.incremental_html_phases, &.{});

    var refresh_rec = timings.Recorder.init(io);
    const refresh_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .refresh_evidence = true,
        .timings = &refresh_rec,
    });
    const refresh_total = refresh_rec.totalNs();
    try std.testing.expectEqual(@as(usize, 0), refresh_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 0), refresh_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 2), refresh_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 4), refresh_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 26), refresh_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 23), refresh_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try kit.expectPhaseSumScope(&refresh_rec, refresh_total, &kit.incremental_html_phases, &.{});
    const refresh_json = try refresh_rec.renderJson(gpa, "html");
    defer gpa.free(refresh_json);
    try std.testing.expect(std.mem.indexOf(u8, refresh_json, "\"evidence_state\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, refresh_json, "\"checks\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, refresh_json, "\"claims\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, refresh_json, "\"touches\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, refresh_json, "\"proof_pack\"") != null);

    var cold_refresh_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = false,
        .refresh_evidence = true,
        .timings = &cold_refresh_rec,
    });
    const cold_refresh_total = cold_refresh_rec.totalNs();
    try kit.expectPhaseSumScope(
        &cold_refresh_rec,
        cold_refresh_total,
        &kit.evidence_derivation_phases,
        &.{ .dependency_expand, .evidence_state },
    );
    const cold_refresh_json = try cold_refresh_rec.renderJson(gpa, "html");
    defer gpa.free(cold_refresh_json);
    try std.testing.expect(std.mem.indexOf(u8, cold_refresh_json, "\"evidence_state\"") == null);
    try std.testing.expect(std.mem.indexOf(u8, cold_refresh_json, "\"checks\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, cold_refresh_json, "\"claims\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, cold_refresh_json, "\"touches\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, cold_refresh_json, "\"proof_pack\"") != null);
}

test "--timings attributes v5-to-v7 migration, legacy heading harvest, and keeps dirty_pages zero on deferred fragment failure" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/timings-v7-migration", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<!doctype html><html><body><main>{{content}}</main></body></html>");
    try writeTreeFile(io, work, "content/index.md", "---\ntitle: Home\n---\n\n# Home\n\nSee [[guides/target#section-one]].\n");
    try writeTreeFile(io, work, "content/guides/target.md", "---\ntitle: Target\nparent: index\n---\n\n## Section One\n");

    const layout = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);
    const harvest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/heading-harvest.json", .{dist});
    defer gpa.free(harvest_path);

    // Seed the current v7 manifest + v3 heading harvest.
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
    });
    const man_current = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(man_current);
    const hh_v3 = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(hh_v3);
    try std.testing.expect(std.mem.indexOf(u8, man_current, cache.CACHE_FORMAT_VERSION) != null);
    try std.testing.expect(std.mem.indexOf(u8, hh_v3, compile_heading.HEADING_HARVEST_FORMAT) != null);

    // Downgrade both cache files to pre-#1231 v5/v1 formats.
    const man_v5 = try std.mem.replaceOwned(u8, gpa, man_current, cache.CACHE_FORMAT_VERSION, "boris-cache-v5-constant-digests");
    defer gpa.free(man_v5);
    try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = man_v5 });
    const hh_v1 = try std.mem.replaceOwned(u8, gpa, hh_v3, compile_heading.HEADING_HARVEST_FORMAT, "boris-heading-harvest-v1");
    defer gpa.free(hh_v1);
    try cwd.writeFile(io, .{ .sub_path = harvest_path, .data = hh_v1 });

    // Migration build: reads both legacy cache files (+2 output_reads), skips
    // stale freshness checks (0), re-renders both pages, rewrites the current
    // manifest/v3 harvest, and reuses unchanged evidence because rendered HTML
    // bytes are identical.
    var mig_rec = timings.Recorder.init(io);
    const mig_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &mig_rec,
    });
    try std.testing.expectEqual(@as(usize, 2), mig_stats.pages_written);
    try std.testing.expect(mig_rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
    try std.testing.expectEqual(@as(u64, 2), mig_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 0), mig_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 6), mig_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 12), mig_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 9), mig_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 2), mig_rec.counters[@backingInt(timings.Counter.page_reads)]);

    const migrated_man = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(migrated_man);
    const migrated_hh = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(migrated_hh);
    try std.testing.expectEqualStrings(man_current, migrated_man);
    try std.testing.expectEqualStrings(hh_v3, migrated_hh);

    // Subsequent unchanged rebuild reuses both pages and the v3 heading harvest.
    var warm_rec = timings.Recorder.init(io);
    const warm_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &warm_rec,
    });
    try std.testing.expectEqual(@as(usize, 0), warm_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 0), warm_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 2), warm_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 4), warm_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 12), warm_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 9), warm_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 2), warm_rec.counters[@backingInt(timings.Counter.page_reads)]);
    try std.testing.expect(warm_rec.counters[@backingInt(timings.Counter.fast_path_hits)] >= 3);

    // Deferred fragment validation failure aborts before render: dirty_pages,
    // cached_page_skips, and committed_files stay zero.
    try writeTreeFile(io, work, "content/index.md", "---\ntitle: Home\n---\n\n# Home\n\nSee [[guides/target#missing]].\n");
    var fail_rec = timings.Recorder.init(io);
    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &fail_rec,
    }));
    try std.testing.expectEqual(@as(u64, 0), fail_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 0), fail_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 0), fail_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 0), fail_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 0), fail_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 0), fail_rec.counters[@backingInt(timings.Counter.stage_renames)]);
    try std.testing.expect(!fail_rec.ever_started[@backingInt(timings.Phase.stage_commit)]);
}

test "--timings: FreshnessIndex duplicate chains read and hash each page output at most once" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/timings-freshness-dup", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<!doctype html><html><body><main>{{content}}</main></body></html>");
    try writeTreeFile(io, work, "content/alpha.md", "---\nid: alpha\ntitle: Alpha\n---\n\n# Alpha\n");
    try writeTreeFile(io, work, "content/beta.md", "---\nid: beta\ntitle: Beta\n---\n\n# Beta\n");

    const layout = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const man_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(man_path);

    const rewriteManifest = struct {
        fn call(
            gpa_: std.mem.Allocator,
            io_: Io,
            cwd_: Io.Dir,
            path_: []const u8,
            entries: []const compile_cache.CacheEntry,
        ) !void {
            var m_buf: std.ArrayList(u8) = .empty;
            defer m_buf.deinit(gpa_);
            var sink = ManifestBufferSink{ .buf = &m_buf, .gpa = gpa_ };
            try compile_cache.writeCacheManifest(gpa_, &sink, .{
                .format_version = cache.CACHE_FORMAT_VERSION,
                .entries = entries,
            });
            try cwd_.writeFile(io_, .{ .sub_path = path_, .data = m_buf.items });
        }
    }.call;

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
    });

    const man = try readFileAlloc(io, cwd, man_path, gpa);
    defer gpa.free(man);
    const pm = try std.json.parseFromSlice(compile_cache.ParsedCacheManifest, gpa, man, .{ .ignore_unknown_fields = true });
    defer pm.deinit();
    try std.testing.expectEqual(@as(usize, 2), pm.value.entries.len);

    var base_rec = timings.Recorder.init(io);
    const base_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &base_rec,
    });
    try std.testing.expectEqual(@as(usize, 0), base_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 0), base_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 2), base_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    const base_reads = base_rec.counters[@backingInt(timings.Counter.output_reads)];
    const base_hashes = base_rec.counters[@backingInt(timings.Counter.output_hashes)];
    try std.testing.expectEqual(@as(u64, 12), base_reads);
    try std.testing.expectEqual(@as(u64, 9), base_hashes);

    const bad_digest = "0000000000000000000000000000000000000000000000000000000000000000";

    {
        var entries = try gpa.alloc(compile_cache.CacheEntry, pm.value.entries.len + 2);
        defer gpa.free(entries);
        var out_i: usize = 0;
        for (pm.value.entries) |e| {
            if (std.mem.eql(u8, e.entity_id, "alpha")) {
                for (0..2) |_| {
                    entries[out_i] = .{
                        .entity_id = e.entity_id,
                        .fingerprint = e.fingerprint,
                        .output_path = e.output_path,
                        .selected_layout = e.selected_layout,
                        .output_size = e.output_size,
                        .output_digest = bad_digest,
                    };
                    out_i += 1;
                }
            }
            entries[out_i] = .{
                .entity_id = e.entity_id,
                .fingerprint = e.fingerprint,
                .output_path = e.output_path,
                .selected_layout = e.selected_layout,
                .output_size = e.output_size,
                .output_digest = e.output_digest,
            };
            out_i += 1;
        }
        try rewriteManifest(gpa, io, cwd, man_path, entries);

        var dup_rec = timings.Recorder.init(io);
        const dup_stats = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &dup_rec,
        });
        try std.testing.expectEqual(@as(usize, 0), dup_stats.pages_written);
        try std.testing.expectEqual(@as(u64, 0), dup_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
        try std.testing.expectEqual(@as(u64, 2), dup_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
        try std.testing.expectEqual(base_reads, dup_rec.counters[@backingInt(timings.Counter.output_reads)]);
        try std.testing.expectEqual(base_hashes, dup_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    }

    {
        var entries = try gpa.alloc(compile_cache.CacheEntry, pm.value.entries.len + 1);
        defer gpa.free(entries);
        var out_i: usize = 0;
        for (pm.value.entries) |e| {
            if (std.mem.eql(u8, e.entity_id, "alpha")) {
                entries[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = "",
                    .output_size = e.output_size,
                    .output_digest = e.output_digest,
                };
                out_i += 1;
                entries[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = e.selected_layout,
                    .output_size = e.output_size,
                    .output_digest = bad_digest,
                };
                out_i += 1;
            } else {
                entries[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = e.selected_layout,
                    .output_size = e.output_size,
                    .output_digest = e.output_digest,
                };
                out_i += 1;
            }
        }
        try rewriteManifest(gpa, io, cwd, man_path, entries);

        var wild_rec = timings.Recorder.init(io);
        const wild_stats = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &wild_rec,
        });
        try std.testing.expectEqual(@as(usize, 0), wild_stats.pages_written);
        try std.testing.expectEqual(@as(u64, 0), wild_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
        try std.testing.expectEqual(@as(u64, 2), wild_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
        try std.testing.expectEqual(base_reads, wild_rec.counters[@backingInt(timings.Counter.output_reads)]);
        try std.testing.expectEqual(base_hashes, wild_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    }

    {
        var single_bad = try gpa.alloc(compile_cache.CacheEntry, pm.value.entries.len);
        defer gpa.free(single_bad);
        for (pm.value.entries, 0..) |e, i| {
            single_bad[i] = .{
                .entity_id = e.entity_id,
                .fingerprint = e.fingerprint,
                .output_path = e.output_path,
                .selected_layout = e.selected_layout,
                .output_size = e.output_size,
                .output_digest = if (std.mem.eql(u8, e.entity_id, "alpha")) bad_digest else e.output_digest,
            };
        }
        try rewriteManifest(gpa, io, cwd, man_path, single_bad);

        var one_rec = timings.Recorder.init(io);
        const one_stats = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &one_rec,
        });
        try std.testing.expectEqual(@as(usize, 1), one_stats.pages_written);
        try std.testing.expectEqual(@as(u64, 1), one_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
        try std.testing.expectEqual(@as(u64, 1), one_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);

        var two_bad = try gpa.alloc(compile_cache.CacheEntry, pm.value.entries.len + 1);
        defer gpa.free(two_bad);
        var out_i: usize = 0;
        for (pm.value.entries) |e| {
            if (std.mem.eql(u8, e.entity_id, "alpha")) {
                for (0..2) |_| {
                    two_bad[out_i] = .{
                        .entity_id = e.entity_id,
                        .fingerprint = e.fingerprint,
                        .output_path = e.output_path,
                        .selected_layout = e.selected_layout,
                        .output_size = e.output_size,
                        .output_digest = bad_digest,
                    };
                    out_i += 1;
                }
            } else {
                two_bad[out_i] = .{
                    .entity_id = e.entity_id,
                    .fingerprint = e.fingerprint,
                    .output_path = e.output_path,
                    .selected_layout = e.selected_layout,
                    .output_size = e.output_size,
                    .output_digest = e.output_digest,
                };
                out_i += 1;
            }
        }
        try rewriteManifest(gpa, io, cwd, man_path, two_bad);

        var two_rec = timings.Recorder.init(io);
        const two_stats = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &two_rec,
        });
        try std.testing.expectEqual(@as(usize, 1), two_stats.pages_written);
        try std.testing.expectEqual(@as(u64, 1), two_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
        try std.testing.expectEqual(@as(u64, 1), two_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
        try std.testing.expectEqual(
            one_rec.counters[@backingInt(timings.Counter.output_reads)],
            two_rec.counters[@backingInt(timings.Counter.output_reads)],
        );
        try std.testing.expectEqual(
            one_rec.counters[@backingInt(timings.Counter.output_hashes)],
            two_rec.counters[@backingInt(timings.Counter.output_hashes)],
        );
    }
}

test "#1211: fresh-target vs existing-target determinism, parallel counter parity, cascade title update, and H-03 symlink enforcement" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/stage-commit-1211", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<!doctype html><html><head><title>{{title}}</title></head><body><main>{{content}}</main><footer>{{parent}}</footer></body></html>");
    try writeTreeFile(io, work, "content/includes/shared.md", "Shared v1.\n");
    try writeTreeFile(io, work, "content/root.md", "---\nid: root\ntitle: Root Title\n---\n\n# Root\n\nSee [[guides/one]].\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/guides/one.md", "---\nid: guides/one\ntitle: Guide One\nparent: root\n---\n\n# One\n\nSee [[guides/two]].\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/guides/two.md", "---\nid: guides/two\ntitle: Guide Two\nparent: root\n---\n\n# Two\n\nBack to [[root]].\n\n{{include includes/shared.md}}\n");

    const layout = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist_fresh = try std.fmt.allocPrint(gpa, "{s}/dist-fresh", .{work});
    defer gpa.free(dist_fresh);
    const dist_existing = try std.fmt.allocPrint(gpa, "{s}/dist-existing", .{work});
    defer gpa.free(dist_existing);
    const dist_par = try std.fmt.allocPrint(gpa, "{s}/dist-par", .{work});
    defer gpa.free(dist_par);

    // Pre-create `dist_existing` empty so it exercises the per-file commit path
    // while `dist_fresh` exercises the fresh-target single-directory rename path.
    try cwd.createDirPath(io, dist_existing);

    var fresh_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist_fresh,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &fresh_rec,
    });
    var existing_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist_existing,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &existing_rec,
    });
    var par_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist_par,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .jobs = 4,
        .timings = &par_rec,
    });

    // Fresh-target commits 7 files (3 pages + 2 caches + search + inventory) with
    // 4 metadata intra-stage replaces + 1 dir rename = 5 renames; existing empty
    // target commits the same 7 files with 4 + 7 = 11 renames.
    try std.testing.expectEqual(@as(u64, 7), fresh_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 5), fresh_rec.counters[@backingInt(timings.Counter.stage_renames)]);
    try std.testing.expectEqual(@as(u64, 7), existing_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 11), existing_rec.counters[@backingInt(timings.Counter.stage_renames)]);
    // Parallel --jobs 4 matches sequential --jobs 1 counters identically.
    try std.testing.expectEqual(fresh_rec.counters[@backingInt(timings.Counter.committed_files)], par_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(fresh_rec.counters[@backingInt(timings.Counter.staged_page_writes)], par_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(fresh_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)], par_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(fresh_rec.counters[@backingInt(timings.Counter.stage_renames)], par_rec.counters[@backingInt(timings.Counter.stage_renames)]);

    // Byte-for-byte identity across fresh, existing, and parallel targets.
    const checked_paths = [_][]const u8{
        "root.html",
        "guides/one.html",
        "guides/two.html",
        "_boris/search/search-index.json",
        "_boris/proof/artifacts.json",
        "_boris/proof/checks.json",
        "_boris/proof/claims.json",
        "_boris/proof/touches.json",
        ".boris-cache/manifest.json",
    };
    for (checked_paths) |rel| {
        const pf = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ dist_fresh, rel });
        defer gpa.free(pf);
        const pe = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ dist_existing, rel });
        defer gpa.free(pe);
        const pp = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ dist_par, rel });
        defer gpa.free(pp);
        const bf = try readFileAlloc(io, cwd, pf, gpa);
        defer gpa.free(bf);
        const be = try readFileAlloc(io, cwd, pe, gpa);
        defer gpa.free(be);
        const bp = try readFileAlloc(io, cwd, pp, gpa);
        defer gpa.free(bp);
        try std.testing.expectEqualStrings(bf, be);
        try std.testing.expectEqualStrings(bf, bp);
    }

    // Body-only ring cascade: sequential and parallel both reuse the 2 unchanged pages.
    try writeTreeFile(io, work, "content/guides/two.md", "---\nid: guides/two\ntitle: Guide Two\nparent: root\n---\n\n# Two\n\nBack to [[root]].\n\nBody v2.\n\n{{include includes/shared.md}}\n");
    var casc_seq = timings.Recorder.init(io);
    const casc_seq_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist_fresh,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .jobs = 1,
        .timings = &casc_seq,
    });
    var casc_par = timings.Recorder.init(io);
    const casc_par_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist_par,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .jobs = 4,
        .timings = &casc_par,
    });
    try std.testing.expectEqual(@as(usize, 1), casc_seq_stats.pages_written);
    try std.testing.expectEqual(@as(usize, 2), casc_seq_stats.pages_reused);
    try std.testing.expectEqual(@as(usize, 3), casc_seq_stats.pages_rendered);
    try std.testing.expectEqual(casc_seq_stats.pages_written, casc_par_stats.pages_written);
    try std.testing.expectEqual(casc_seq_stats.pages_reused, casc_par_stats.pages_reused);
    try std.testing.expectEqual(casc_seq_stats.pages_rendered, casc_par_stats.pages_rendered);
    try std.testing.expectEqual(@as(u64, 3), casc_seq.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 1), casc_seq.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 2), casc_seq.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 5), casc_seq.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 9), casc_seq.counters[@backingInt(timings.Counter.stage_renames)]);
    try std.testing.expectEqual(casc_seq.counters[@backingInt(timings.Counter.staged_page_writes)], casc_par.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(casc_seq.counters[@backingInt(timings.Counter.unchanged_page_reuses)], casc_par.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(casc_seq.counters[@backingInt(timings.Counter.committed_files)], casc_par.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(casc_seq.counters[@backingInt(timings.Counter.stage_renames)], casc_par.counters[@backingInt(timings.Counter.stage_renames)]);

    // Cascade that genuinely changes dependent HTML (parent title change updates
    // `{{parent}}` footer on both children): zero unchanged reuses, all 3 staged!
    // Run with `--jobs 4` on `dist_par` as well to exercise concurrent on-demand
    // parent-dir creation in `stage_dir`.
    try writeTreeFile(io, work, "content/root.md", "---\nid: root\ntitle: Root Title Renamed\n---\n\n# Root\n\nSee [[guides/one]].\n\n{{include includes/shared.md}}\n");
    var title_rec = timings.Recorder.init(io);
    const title_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist_fresh,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &title_rec,
    });
    var title_par_rec = timings.Recorder.init(io);
    const title_par_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist_par,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .jobs = 4,
        .timings = &title_par_rec,
    });
    try std.testing.expectEqual(@as(usize, 3), title_stats.pages_written);
    try std.testing.expectEqual(@as(usize, 0), title_stats.pages_reused);
    try std.testing.expectEqual(@as(usize, 3), title_stats.pages_rendered);
    try std.testing.expectEqual(title_stats.pages_written, title_par_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 3), title_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 0), title_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 7), title_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(title_rec.counters[@backingInt(timings.Counter.staged_page_writes)], title_par_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(title_rec.counters[@backingInt(timings.Counter.committed_files)], title_par_rec.counters[@backingInt(timings.Counter.committed_files)]);
    const one_html_path = try std.fmt.allocPrint(gpa, "{s}/guides/one.html", .{dist_fresh});
    defer gpa.free(one_html_path);
    const one_html = try readFileAlloc(io, cwd, one_html_path, gpa);
    defer gpa.free(one_html);
    try std.testing.expect(std.mem.indexOf(u8, one_html, "Root Title Renamed") != null);
    const one_par_path = try std.fmt.allocPrint(gpa, "{s}/guides/one.html", .{dist_par});
    defer gpa.free(one_par_path);
    const one_par_html = try readFileAlloc(io, cwd, one_par_path, gpa);
    defer gpa.free(one_par_html);
    try std.testing.expectEqualStrings(one_html, one_par_html);

    // H-03 symlink enforcement under incremental cascade: replacing `dist-fresh/guides`
    // with a symlink to an outside directory containing byte-identical copies must
    // NOT reuse live outputs; it must fail loud with TargetOutputSymlink.
    const outside_guides = try std.fmt.allocPrint(gpa, "{s}/outside-guides", .{work});
    defer gpa.free(outside_guides);
    const dist_guides = try std.fmt.allocPrint(gpa, "{s}/guides", .{dist_fresh});
    defer gpa.free(dist_guides);
    try cwd.rename(dist_guides, cwd, outside_guides, io);
    cwd.symLink(io, "../outside-guides", dist_guides, .{}) catch |sym_err| switch (sym_err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return sym_err,
    };
    try std.testing.expectError(
        error.TargetOutputSymlink,
        compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist_fresh,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
        }),
    );
}

test "unified output overlay: byte-identical outputs/reports and exact counters across cold, warm, cap-spill, leaf, cascade, missing-output, same-size corruption, and parallel --jobs" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/unified-output-overlay", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "themes/site/layouts/main.html", "<!doctype html><html><head>{{head}}<link rel=\"stylesheet\" href=\"{{asset-url assets/css/site.css}}\"></head><body><main>{{content}}</main><footer>{{parent}}</footer></body></html>");
    try writeTreeFile(io, work, "themes/site/assets/css/site.css", "body{color:#222}\n");
    try writeTreeFile(io, work, "static/robots.txt", "User-agent: *\nDisallow:\n");
    try writeTreeFile(io, work, "content/includes/shared.md", "Shared note v1.\n");
    try writeTreeFile(io, work, "content/page-0.assets/note.txt", "asset-v1\n");
    try writeTreeFile(io, work, "content/page-0.md", "---\nid: page-0\ntitle: Root\n---\n\n# Root\n\nNext: [[page-1]]\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/page-1.md", "---\nid: page-1\ntitle: Ring One\nparent: page-0\n---\n\n# Ring One\n\nNext: [[page-2]]\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/page-2.md", "---\nid: page-2\ntitle: Ring Two\nparent: page-0\n---\n\n# Ring Two\n\nBack: [[page-0]]\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/leaf.md", "---\nid: leaf\ntitle: Unreferenced Leaf\nparent: page-0\n---\n\n# Unreferenced Leaf\n\nRoot: [[page-0]]\n\n{{include includes/shared.md}}\n\nLeaf v1\n");
    try writeTreeFile(io, work, "content/draft.md", "---\nid: draft\ntitle: Draft Note\nparent: page-0\nstatus: draft\n---\n\n# Draft Note\n\nRoot: [[page-0]]\n");

    const layout = try std.fmt.allocPrint(gpa, "{s}/themes/site/layouts/main.html", .{work});
    defer gpa.free(layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const static_dir = try std.fmt.allocPrint(gpa, "{s}/static", .{work});
    defer gpa.free(static_dir);
    const dist_cold = try std.fmt.allocPrint(gpa, "{s}/dist-cold", .{work});
    defer gpa.free(dist_cold);
    const dist_cold_par = try std.fmt.allocPrint(gpa, "{s}/dist-cold-par", .{work});
    defer gpa.free(dist_cold_par);
    const dist_inc = try std.fmt.allocPrint(gpa, "{s}/dist-inc", .{work});
    defer gpa.free(dist_inc);
    const dist_inc_par = try std.fmt.allocPrint(gpa, "{s}/dist-inc-par", .{work});
    defer gpa.free(dist_inc_par);
    const dist_ref = try std.fmt.allocPrint(gpa, "{s}/dist-ref", .{work});
    defer gpa.free(dist_ref);

    const head_metadata = @import("head_metadata.zig");
    const head_cfg = head_metadata.Declaration{
        .enabled = true,
        .base_url = "https://example.test",
    };
    const feed_cfg = head_metadata.Feed{
        .path = "feed.xml",
        .title = "Unified Feed",
        .description = "Unified overlay verification feed",
    };

    const checked_outputs = [_][]const u8{
        "page-0.html",
        "page-1.html",
        "page-2.html",
        "leaf.html",
        "draft.html",
        "assets/css/site.css",
        "page-0.assets/note.txt",
        "robots.txt",
        "sitemap.xml",
        "feed.xml",
        "_boris/search/search-index.json",
        "_boris/proof/artifacts.json",
        "_boris/proof/checks.json",
        "_boris/proof/claims.json",
        "_boris/proof/touches.json",
        "_boris/proof/proof-pack.json",
        "_boris/proof/index.html",
    };

    const expectTreesEqual = struct {
        fn call(io_: Io, gpa_: std.mem.Allocator, left_dir: []const u8, right_dir: []const u8) !void {
            for (checked_outputs) |rel| {
                const a = try readTargetPayload(io_, gpa_, left_dir, rel);
                defer gpa_.free(a);
                const b = try readTargetPayload(io_, gpa_, right_dir, rel);
                defer gpa_.free(b);
                try std.testing.expectEqualStrings(a, b);
            }
        }
    }.call;

    const makeOpts = struct {
        fn call(
            content_: []const u8,
            dist_: []const u8,
            layout_: []const u8,
            static_: []const u8,
            head_: *const head_metadata.Declaration,
            feed_: head_metadata.Feed,
            incremental: bool,
            jobs: usize,
            rec: *timings.Recorder,
            cap: ?usize,
        ) CompileOptions {
            return .{
                .content_root = content_,
                .dist_dir = dist_,
                .layout_path = layout_,
                .static_dir = static_,
                .sitemap_path = "sitemap.xml",
                .site_url = "https://example.test",
                .head = head_,
                .feed = feed_,
                .quiet = true,
                .incremental = incremental,
                .jobs = jobs,
                .timings = rec,
                .test_max_retained_output_bytes = cap,
            };
        }
    }.call;

    // 1. Cold builds: sequential (--jobs 1) vs parallel (--jobs 4) produce
    //    byte-identical outputs/reports and identical exact counters.
    var cold_seq_rec = timings.Recorder.init(io);
    const cold_seq_stats = try compileHtmlSite(io, gpa, makeOpts(content, dist_cold, layout, static_dir, &head_cfg, feed_cfg, false, 1, &cold_seq_rec, null));
    try std.testing.expectEqual(@as(usize, 5), cold_seq_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 29), cold_seq_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 33), cold_seq_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 13), cold_seq_rec.counters[@backingInt(timings.Counter.committed_files)]);

    var cold_par_rec = timings.Recorder.init(io);
    const cold_par_stats = try compileHtmlSite(io, gpa, makeOpts(content, dist_cold_par, layout, static_dir, &head_cfg, feed_cfg, false, 4, &cold_par_rec, null));
    try std.testing.expectEqual(@as(usize, 5), cold_par_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 29), cold_par_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 33), cold_par_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 13), cold_par_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_cold, dist_cold_par);

    // 2. Seed incremental targets (seq + parallel) and verify byte-identity with cold.
    var seed_seq_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc, layout, static_dir, &head_cfg, feed_cfg, true, 1, &seed_seq_rec, null));
    try std.testing.expectEqual(@as(u64, 35), seed_seq_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 39), seed_seq_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 15), seed_seq_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_cold, dist_inc);

    var seed_par_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc_par, layout, static_dir, &head_cfg, feed_cfg, true, 4, &seed_par_rec, null));
    try std.testing.expectEqual(@as(u64, 35), seed_par_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 39), seed_par_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 15), seed_par_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_cold, dist_inc_par);

    // 3. Unchanged warm rebuild (within retention cap): clean pages are read
    //    once in freshness and never reread post-render.
    var warm_seq_rec = timings.Recorder.init(io);
    const warm_seq_stats = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc, layout, static_dir, &head_cfg, feed_cfg, true, 1, &warm_seq_rec, null));
    try std.testing.expectEqual(@as(usize, 0), warm_seq_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 0), warm_seq_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 5), warm_seq_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 17), warm_seq_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 17), warm_seq_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 10), warm_seq_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_cold, dist_inc);

    var warm_par_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc_par, layout, static_dir, &head_cfg, feed_cfg, true, 4, &warm_par_rec, null));
    try std.testing.expectEqual(@as(u64, 17), warm_par_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 17), warm_par_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try expectTreesEqual(io, gpa, dist_cold, dist_inc_par);

    // 4. Retention cap spill (cap = 0 and partial cap): spilled clean pages are
    //    read once from dist_dir post-render without re-hashing, and every
    //    output and proof report stays byte-identical.
    var spill_zero_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc, layout, static_dir, &head_cfg, feed_cfg, true, 1, &spill_zero_rec, 0));
    try std.testing.expectEqual(@as(u64, 22), spill_zero_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 17), spill_zero_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try expectTreesEqual(io, gpa, dist_cold, dist_inc);

    const leaf_html = try readTargetPayload(io, gpa, dist_cold, "leaf.html");
    defer gpa.free(leaf_html);
    var spill_partial_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc, layout, static_dir, &head_cfg, feed_cfg, true, 1, &spill_partial_rec, leaf_html.len * 2));
    try std.testing.expect(spill_partial_rec.counters[@backingInt(timings.Counter.output_reads)] > 17);
    try std.testing.expect(spill_partial_rec.counters[@backingInt(timings.Counter.output_reads)] < 22);
    try std.testing.expectEqual(@as(u64, 17), spill_partial_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try expectTreesEqual(io, gpa, dist_cold, dist_inc);

    // 5. Missing output recovery: deleting dist-inc/leaf.html triggers re-render
    //    of only that page without reading the missing path in freshness.
    {
        var inc_dir = try cwd.openDir(io, dist_inc, .{});
        defer inc_dir.close(io);
        try inc_dir.deleteFile(io, "leaf.html");
    }
    var missing_rec = timings.Recorder.init(io);
    const missing_stats = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc, layout, static_dir, &head_cfg, feed_cfg, true, 1, &missing_rec, null));
    try std.testing.expectEqual(@as(usize, 1), missing_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 1), missing_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 4), missing_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 17), missing_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 17), missing_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 11), missing_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_cold, dist_inc);

    // 6. Same-size corruption recovery: flipping one byte in dist-inc/leaf.html
    //    passes size prefilter, fails digest check in freshness (+1 read/hash),
    //    never retains corrupted bytes, and restores byte-identical output.
    {
        const corrupt = try gpa.dupe(u8, leaf_html);
        defer gpa.free(corrupt);
        const pos = std.mem.indexOf(u8, corrupt, "Leaf v1").?;
        corrupt[pos] = 'X';
        var inc_dir = try cwd.openDir(io, dist_inc, .{});
        defer inc_dir.close(io);
        try inc_dir.writeFile(io, .{ .sub_path = "leaf.html", .data = corrupt });
    }
    var corrupt_rec = timings.Recorder.init(io);
    const corrupt_stats = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc, layout, static_dir, &head_cfg, feed_cfg, true, 1, &corrupt_rec, null));
    try std.testing.expectEqual(@as(usize, 1), corrupt_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 1), corrupt_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 4), corrupt_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 18), corrupt_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 18), corrupt_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 11), corrupt_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_cold, dist_inc);

    // 7. True-leaf edit: seq and --jobs 4 match clean reference build byte-for-byte
    //    and record identical exact counters.
    try writeTreeFile(io, work, "content/leaf.md", "---\nid: leaf\ntitle: Unreferenced Leaf\nparent: page-0\n---\n\n# Unreferenced Leaf\n\nRoot: [[page-0]]\n\n{{include includes/shared.md}}\n\nLeaf v2\n");
    var ref_leaf_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, makeOpts(content, dist_ref, layout, static_dir, &head_cfg, feed_cfg, false, 1, &ref_leaf_rec, null));

    var leaf_seq_rec = timings.Recorder.init(io);
    const leaf_seq_stats = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc, layout, static_dir, &head_cfg, feed_cfg, true, 1, &leaf_seq_rec, null));
    try std.testing.expectEqual(@as(usize, 1), leaf_seq_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 1), leaf_seq_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 4), leaf_seq_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 41), leaf_seq_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 40), leaf_seq_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 11), leaf_seq_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_ref, dist_inc);

    var leaf_par_rec = timings.Recorder.init(io);
    const leaf_par_stats = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc_par, layout, static_dir, &head_cfg, feed_cfg, true, 4, &leaf_par_rec, null));
    try std.testing.expectEqual(@as(usize, 1), leaf_par_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 41), leaf_par_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 40), leaf_par_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 11), leaf_par_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_ref, dist_inc_par);

    // 8. Ring-cascade edit (within retention cap): seq and --jobs 4 expand to
    //    all 5 pages, stage only page-2 (4 unchanged siblings skip staging AND
    //    reuse their retained verified bytes in the overlay), match clean
    //    reference byte-for-byte, and record identical exact counters.
    try writeTreeFile(io, work, "content/page-2.md", "---\nid: page-2\ntitle: Ring Two\nparent: page-0\n---\n\n# Ring Two\n\nBack: [[page-0]]\n\n{{include includes/shared.md}}\n\nCascade v2\n");
    cwd.deleteTree(io, dist_ref) catch {};
    var ref_cas_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, makeOpts(content, dist_ref, layout, static_dir, &head_cfg, feed_cfg, false, 1, &ref_cas_rec, null));

    var cas_seq_rec = timings.Recorder.init(io);
    const cas_seq_stats = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc, layout, static_dir, &head_cfg, feed_cfg, true, 1, &cas_seq_rec, null));
    try std.testing.expectEqual(@as(usize, 1), cas_seq_stats.pages_written);
    try std.testing.expectEqual(@as(usize, 4), cas_seq_stats.pages_reused);
    try std.testing.expectEqual(@as(usize, 5), cas_seq_stats.pages_rendered);
    try std.testing.expectEqual(@as(u64, 5), cas_seq_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 0), cas_seq_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try std.testing.expectEqual(@as(u64, 1), cas_seq_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 4), cas_seq_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 41), cas_seq_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 40), cas_seq_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 11), cas_seq_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_ref, dist_inc);

    var cas_par_rec = timings.Recorder.init(io);
    const cas_par_stats = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc_par, layout, static_dir, &head_cfg, feed_cfg, true, 4, &cas_par_rec, null));
    try std.testing.expectEqual(@as(usize, 1), cas_par_stats.pages_written);
    try std.testing.expectEqual(@as(usize, 4), cas_par_stats.pages_reused);
    try std.testing.expectEqual(@as(usize, 5), cas_par_stats.pages_rendered);
    try std.testing.expectEqual(@as(u64, 41), cas_par_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 40), cas_par_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 11), cas_par_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_ref, dist_inc_par);

    // 9. Ring-cascade edit with retention cap = 0 (spilled unchanged reuse):
    //    4 unchanged siblings still skip staging/commit via their verified
    //    digest, read once directly from dist_dir in the overlay (never
    //    probing stage_dir) with zero extra hashes, and stay byte-identical.
    try writeTreeFile(io, work, "content/page-2.md", "---\nid: page-2\ntitle: Ring Two\nparent: page-0\n---\n\n# Ring Two\n\nBack: [[page-0]]\n\n{{include includes/shared.md}}\n\nCascade v3 spilled\n");
    cwd.deleteTree(io, dist_ref) catch {};
    var ref_cas3_rec = timings.Recorder.init(io);
    _ = try compileHtmlSite(io, gpa, makeOpts(content, dist_ref, layout, static_dir, &head_cfg, feed_cfg, false, 1, &ref_cas3_rec, null));

    var cas_spill_rec = timings.Recorder.init(io);
    const cas_spill_stats = try compileHtmlSite(io, gpa, makeOpts(content, dist_inc, layout, static_dir, &head_cfg, feed_cfg, true, 1, &cas_spill_rec, 0));
    try std.testing.expectEqual(@as(usize, 1), cas_spill_stats.pages_written);
    try std.testing.expectEqual(@as(usize, 4), cas_spill_stats.pages_reused);
    try std.testing.expectEqual(@as(usize, 5), cas_spill_stats.pages_rendered);
    try std.testing.expectEqual(@as(u64, 1), cas_spill_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 4), cas_spill_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 45), cas_spill_rec.counters[@backingInt(timings.Counter.output_reads)]);
    try std.testing.expectEqual(@as(u64, 40), cas_spill_rec.counters[@backingInt(timings.Counter.output_hashes)]);
    try std.testing.expectEqual(@as(u64, 11), cas_spill_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try expectTreesEqual(io, gpa, dist_ref, dist_inc);
}

test "incremental ring cascade matches clean build across early and late ring seeds, leaf edits, doclinks, and includes" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/ring-cascade-equiv", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const n: usize = 20;
    const ring_len = n - 1;
    try writeTreeFile(io, work, "layouts/main.html", "<!doctype html><html><body><main>{{content}}</main><footer>{{parent}}</footer></body></html>\n");
    try writeTreeFile(io, work, "content/includes/shared.md", "Shared fragment v1.\n");

    const writeRingPage = struct {
        fn call(io_arg: Io, alloc: std.mem.Allocator, root: []const u8, idx: usize, total: usize, rev: []const u8) !void {
            const parent_line = if (idx == 0) "" else "parent: page-0\n";
            const next_idx = if (idx == total - 1) 0 else (idx + 1) % (total - 1);
            const path = try std.fmt.allocPrint(alloc, "content/page-{d}.md", .{idx});
            defer alloc.free(path);
            const doclink_line = if (idx == 1)
                "Doc link: [Ring 2](page-2.md)\n\n"
            else
                "";
            const body = try std.fmt.allocPrint(
                alloc,
                "---\nid: page-{d}\ntitle: Page {d}\n{s}---\n\n# Page {d}\n\nNext [[page-{d}]] and [[page-0]].\n\n{s}{{{{include includes/shared.md}}}}\n\nRev: {s}\n",
                .{ idx, idx, parent_line, idx, next_idx, doclink_line, rev },
            );
            defer alloc.free(body);
            try writeTreeFile(io_arg, root, path, body);
        }
    }.call;

    for (0..n) |i| try writeRingPage(io, gpa, work, i, n, "v1");

    const layout = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const clean_dist = try std.fmt.allocPrint(gpa, "{s}/dist-clean", .{work});
    defer gpa.free(clean_dist);

    // Seed incremental cache.
    {
        var rec = timings.Recorder.init(io);
        const st = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(n, st.pages_written);
        try std.testing.expect(rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
        try std.testing.expectEqual(@as(u64, n), rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    }

    // Unchanged rebuild: 0 dirty, N cached skips, dependency_expand attributed.
    {
        var rec = timings.Recorder.init(io);
        const st = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(@as(usize, 0), st.pages_written);
        try std.testing.expect(rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
        try std.testing.expectEqual(@as(u64, 0), rec.counters[@backingInt(timings.Counter.dirty_pages)]);
        try std.testing.expectEqual(@as(u64, n), rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    }

    // True unreferenced leaf edit: only page-(n-1) renders.
    try writeRingPage(io, gpa, work, n - 1, n, "leaf-v2");
    {
        var rec = timings.Recorder.init(io);
        const st = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(@as(usize, 1), st.pages_written);
        try std.testing.expect(rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
        try std.testing.expectEqual(@as(u64, 1), rec.counters[@backingInt(timings.Counter.dirty_pages)]);
        try std.testing.expectEqual(@as(u64, n - 1), rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    }

    // Early lexicographic ring seed (page-1): cascades to all N pages without re-walking.
    // Only page-1 changes rendered HTML; the remaining N-1 dirty pages are reused unchanged.
    try writeRingPage(io, gpa, work, 1, n, "early-cascade-v2");
    {
        var rec = timings.Recorder.init(io);
        const st = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(@as(usize, 1), st.pages_written);
        try std.testing.expectEqual(n - 1, st.pages_reused);
        try std.testing.expectEqual(n, st.pages_rendered);
        try std.testing.expect(rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
        try std.testing.expectEqual(@as(u64, n), rec.counters[@backingInt(timings.Counter.dirty_pages)]);
        try std.testing.expectEqual(@as(u64, 0), rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    }

    // Late ring seed (page-(ring_len-1)): cascades to all N pages and matches clean build byte-for-byte.
    try writeRingPage(io, gpa, work, ring_len - 1, n, "late-cascade-v3");
    {
        var rec = timings.Recorder.init(io);
        const st = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(@as(usize, 1), st.pages_written);
        try std.testing.expectEqual(n - 1, st.pages_reused);
        try std.testing.expectEqual(n, st.pages_rendered);
        try std.testing.expect(rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
        try std.testing.expectEqual(@as(u64, n), rec.counters[@backingInt(timings.Counter.dirty_pages)]);
        try std.testing.expectEqual(@as(u64, 0), rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    }

    // Shared include edit: all N pages dirty and match clean build byte-for-byte.
    try writeTreeFile(io, work, "content/includes/shared.md", "Shared fragment v2.\n");
    {
        var rec = timings.Recorder.init(io);
        const st = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &rec,
        });
        try std.testing.expectEqual(n, st.pages_written);
        try std.testing.expect(rec.ever_started[@backingInt(timings.Phase.dependency_expand)]);
        try std.testing.expectEqual(@as(u64, n), rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    }

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = clean_dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = false,
    });

    var inc_dir = try cwd.openDir(io, dist, .{});
    defer inc_dir.close(io);
    var clean_dir = try cwd.openDir(io, clean_dist, .{});
    defer clean_dir.close(io);
    for (0..n) |i| {
        const html_name = try std.fmt.allocPrint(gpa, "page-{d}.html", .{i});
        defer gpa.free(html_name);
        const inc_bytes = try readAllFile(io, inc_dir, html_name, gpa);
        defer gpa.free(inc_bytes);
        const clean_bytes = try readAllFile(io, clean_dir, html_name, gpa);
        defer gpa.free(clean_bytes);
        try std.testing.expectEqualSlices(u8, clean_bytes, inc_bytes);
    }
}

test "timings: incremental HTML dependency_expand stays strictly scoped without overlap" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/timings-scope-inc", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<!doctype html><html><body><main>{{content}}</main><footer>{{parent}}</footer></body></html>");
    try writeTreeFile(io, work, "content/includes/shared.md", "Shared note v1.\n");
    try writeTreeFile(io, work, "content/page-0.md", "---\nid: page-0\ntitle: Root\n---\n\n# Root\n\nNext: [[page-1]]\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/page-1.md", "---\nid: page-1\ntitle: Ring One\nparent: page-0\n---\n\n# Ring One\n\nNext: [[page-2]]\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/page-2.md", "---\nid: page-2\ntitle: Ring Two\nparent: page-0\n---\n\n# Ring Two\n\nBack: [[page-0]]\n\n{{include includes/shared.md}}\n");
    try writeTreeFile(io, work, "content/leaf.md", "---\nid: leaf\ntitle: Unreferenced Leaf\nparent: page-0\n---\n\n# Unreferenced Leaf\n\nRoot: [[page-0]]\n\n{{include includes/shared.md}}\n\nLeaf seed\n");

    const layout = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    // 1. Incremental seed build: dependency_expand runs and stays disjoint.
    var seed_rec = timings.Recorder.init(io);
    const seed_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &seed_rec,
    });
    const seed_total = seed_rec.totalNs();
    try std.testing.expectEqual(@as(usize, 4), seed_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 4), seed_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 0), seed_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try kit.expectPhaseSumScope(&seed_rec, seed_total, &kit.incremental_html_phases, &.{});

    // 2. Unchanged incremental build: dependency_expand and evidence_state
    //    attributed with zero overlap; reused evidence omits derivation phases.
    var unchanged_rec = timings.Recorder.init(io);
    const unchanged_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &unchanged_rec,
    });
    const unchanged_total = unchanged_rec.totalNs();
    try std.testing.expectEqual(@as(usize, 0), unchanged_stats.pages_written);
    try std.testing.expectEqual(@as(u64, 0), unchanged_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 4), unchanged_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try kit.expectPhaseSumScope(&unchanged_rec, unchanged_total, &kit.incremental_reuse_html_phases, &kit.evidence_derivation_phases);

    // 3. Repeated true-leaf edits: load-invariant overlap/sum check per run,
    //    plus contention-robust per-phase minima verifying graph_validate,
    //    dependency_resolve, and dependency_expand do not absorb later phases.
    const runs = 5;
    var min_g: u64 = std.math.maxInt(u64);
    var min_d: u64 = std.math.maxInt(u64);
    var min_expand: u64 = std.math.maxInt(u64);
    var min_render_side: u64 = std.math.maxInt(u64);
    var min_post_expand: u64 = std.math.maxInt(u64);

    for (0..runs) |i| {
        const leaf_body = try std.fmt.allocPrint(
            gpa,
            "---\nid: leaf\ntitle: Unreferenced Leaf\nparent: page-0\n---\n\n# Unreferenced Leaf\n\nRoot: [[page-0]]\n\n{{{{include includes/shared.md}}}}\n\nLeaf revision {d}\n",
            .{i + 1},
        );
        defer gpa.free(leaf_body);
        try writeTreeFile(io, work, "content/leaf.md", leaf_body);

        var rec = timings.Recorder.init(io);
        const stats = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .quiet = true,
            .incremental = true,
            .timings = &rec,
        });
        const total_ns = rec.totalNs();
        try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
        try std.testing.expectEqual(@as(u64, 1), rec.counters[@backingInt(timings.Counter.dirty_pages)]);
        try std.testing.expectEqual(@as(u64, 3), rec.counters[@backingInt(timings.Counter.cached_page_skips)]);

        try kit.expectPhaseSumScope(&rec, total_ns, &kit.incremental_html_phases, &.{});

        min_g = @min(min_g, rec.phaseNs(.graph_validate));
        min_d = @min(min_d, rec.phaseNs(.dependency_resolve));
        min_expand = @min(min_expand, rec.phaseNs(.dependency_expand));
        min_render_side = @min(min_render_side, kit.htmlRenderSideNs(&rec));
        min_post_expand = @min(min_post_expand, kit.htmlPostExpandNs(&rec));
    }

    try kit.expectPhasePairwiseMinima(min_g, min_d, min_render_side);
    try std.testing.expect(min_post_expand > 0);
    try std.testing.expect(min_expand < min_post_expand);

    // 4. Cascade edit: all 4 pages dirty via dependency_expand, still strictly disjoint.
    try writeTreeFile(io, work, "content/page-2.md", "---\nid: page-2\ntitle: Ring Two\nparent: page-0\n---\n\n# Ring Two\n\nBack: [[page-0]]\n\n{{include includes/shared.md}}\n\nCascade revision\n");
    var cascade_rec = timings.Recorder.init(io);
    const cascade_stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
        .timings = &cascade_rec,
    });
    const cascade_total = cascade_rec.totalNs();
    try std.testing.expectEqual(@as(usize, 1), cascade_stats.pages_written);
    try std.testing.expectEqual(@as(usize, 3), cascade_stats.pages_reused);
    try std.testing.expectEqual(@as(usize, 4), cascade_stats.pages_rendered);
    try std.testing.expectEqual(@as(u64, 4), cascade_rec.counters[@backingInt(timings.Counter.dirty_pages)]);
    try std.testing.expectEqual(@as(u64, 0), cascade_rec.counters[@backingInt(timings.Counter.cached_page_skips)]);
    try kit.expectPhaseSumScope(&cascade_rec, cascade_total, &kit.incremental_html_phases, &.{});
}

test "renderAndPublishPage counts intra-stage atomic replace in stage_renames only when direct_stage is false" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/stage-renames-direct-vs-atomic", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const source_text = "---\nid: page-0\ntitle: Home\n---\n\n# Home\n\nHello.\n";
    try writeTreeFile(io, work, "content/page-0.md", source_text);
    const content_path = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content_path);
    const direct_path = try std.fmt.allocPrint(gpa, "{s}/dist-direct", .{work});
    defer gpa.free(direct_path);
    const atomic_path = try std.fmt.allocPrint(gpa, "{s}/dist-atomic", .{work});
    defer gpa.free(atomic_path);
    try cwd.createDirPath(io, direct_path);
    try cwd.createDirPath(io, atomic_path);

    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    var db = PageDb.init(gpa, retain_arena.allocator());
    defer db.deinit();
    try loadAndPromote(io, gpa, &db, content_path);
    try std.testing.expectEqual(@as(usize, 1), db.len());

    var content_dir = try cwd.openDir(io, content_path, .{ .iterate = true });
    defer content_dir.close(io);
    var dist_direct = try cwd.openDir(io, direct_path, .{ .iterate = true });
    defer dist_direct.close(io);
    var dist_atomic = try cwd.openDir(io, atomic_path, .{ .iterate = true });
    defer dist_atomic.close(io);

    const layout = try assemble.Layout.split("<main>{{content}}</main>");
    const page = &db.items()[0];

    var doc_arena = std.heap.ArenaAllocator.init(gpa);
    defer doc_arena.deinit();

    var direct_rec = timings.Recorder.init(io);
    try compile.renderAndPublishPage(io, gpa, content_dir, dist_direct, page, layout, &doc_arena, .{
        .content_root = content_path,
        .dist_dir = direct_path,
        .layout_path = "layout.html",
        .quiet = true,
        .timings = &direct_rec,
    }, 0, .{
        .source_bytes = source_text,
        .direct_stage = true,
    });
    try std.testing.expectEqual(@as(u64, 0), direct_rec.counters[@backingInt(timings.Counter.stage_renames)]);

    _ = doc_arena.reset(.free_all);

    var atomic_rec = timings.Recorder.init(io);
    try compile.renderAndPublishPage(io, gpa, content_dir, dist_atomic, page, layout, &doc_arena, .{
        .content_root = content_path,
        .dist_dir = atomic_path,
        .layout_path = "layout.html",
        .quiet = true,
        .timings = &atomic_rec,
    }, 0, .{
        .source_bytes = source_text,
        .direct_stage = false,
    });
    try std.testing.expectEqual(@as(u64, 1), atomic_rec.counters[@backingInt(timings.Counter.stage_renames)]);

    const direct_bytes = try dist_direct.readFileAlloc(io, "page-0.html", gpa, .unlimited);
    defer gpa.free(direct_bytes);
    const atomic_bytes = try dist_atomic.readFileAlloc(io, "page-0.html", gpa, .unlimited);
    defer gpa.free(atomic_bytes);
    try std.testing.expectEqualStrings(direct_bytes, atomic_bytes);
}

test "incremental search cache rebinds path fallback titles for identical pages" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/incremental-search-title-rebind", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "theme/layouts/main.html", "<html><body><main data-boris-search-root>{{content}}</main></body></html>");
    try writeTreeFile(io, work, "content/a.md", "---\ntitle: Alpha\n---\n\nSame prose.\n");
    try writeTreeFile(io, work, "content/b.md", "---\ntitle: Beta\n---\n\nSame prose.\n");

    const layout = try std.fmt.allocPrint(gpa, "{s}/theme/layouts/main.html", .{work});
    defer gpa.free(layout);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist_cold = try std.fmt.allocPrint(gpa, "{s}/dist-cold", .{work});
    defer gpa.free(dist_cold);
    const dist_inc = try std.fmt.allocPrint(gpa, "{s}/dist-inc", .{work});
    defer gpa.free(dist_inc);

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist_cold,
        .layout_path = layout,
        .quiet = true,
    });
    const cold_search = try readTargetPayload(io, gpa, dist_cold, search_index.output_path);
    defer gpa.free(cold_search);
    try std.testing.expect(std.mem.indexOf(u8, cold_search, "\"title\": \"a.html\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, cold_search, "\"title\": \"b.html\"") != null);

    const inc_options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist_inc,
        .layout_path = layout,
        .incremental = true,
        .quiet = true,
    };
    _ = try compileHtmlSite(io, gpa, inc_options);
    var search_cache_hits: usize = 0;
    var reuse_options = inc_options;
    reuse_options.test_analysis_cache_hits = &search_cache_hits;
    _ = try compileHtmlSite(io, gpa, reuse_options);
    try std.testing.expectEqual(@as(usize, 2), search_cache_hits);
    const inc_search = try readTargetPayload(io, gpa, dist_inc, search_index.output_path);
    defer gpa.free(inc_search);
    try std.testing.expectEqualStrings(cold_search, inc_search);
}

test "incremental search cache mixes reused and fresh documents in canonical path order" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});

    // The shorter entity ID sorts first during discovery. The hyphen sorts
    // before the dot in .html, reversing that order in the search index.
    try writeTreeFile(io, work, "content/guides/page.md", "---\ntitle: Guide\n---\n\n# Guide\n\nOriginal guide.\n");
    try writeTreeFile(io, work, "content/guides/page-leaf.md", "---\ntitle: Leaf\nparent: guides/page\n---\n\n# Leaf\n\nOriginal leaf.\n");
    try writeTreeFile(io, work, "layouts/main.html", "<main>{{content}}</main>");

    var options: CompileOptions = .{
        .content_root = try std.fmt.allocPrint(a, "{s}/content", .{work}),
        .dist_dir = try std.fmt.allocPrint(a, "{s}/dist", .{work}),
        .layout_path = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work}),
        .quiet = true,
    };
    _ = try compileHtmlSite(io, gpa, options);
    options.incremental = true;
    _ = try compileHtmlSite(io, gpa, options);

    try writeTreeFile(io, work, "content/guides/page-leaf.md", "---\ntitle: Leaf\nparent: guides/page\n---\n\n# Leaf\n\nUpdated leaf.\n");
    var search_cache_hits: usize = 0;
    options.test_analysis_cache_hits = &search_cache_hits;
    const stats = try compileHtmlSite(io, gpa, options);
    try std.testing.expectEqual(@as(usize, 1), stats.pages_written);
    try std.testing.expectEqual(@as(usize, 1), search_cache_hits);

    const inc_search = try readTargetPayload(io, gpa, options.dist_dir, search_index.output_path);
    defer gpa.free(inc_search);
    options.incremental = false;
    options.dist_dir = try std.fmt.allocPrint(a, "{s}/dist-clean", .{work});
    _ = try compileHtmlSite(io, gpa, options);
    const clean_search = try readTargetPayload(io, gpa, options.dist_dir, search_index.output_path);
    defer gpa.free(clean_search);
    try std.testing.expectEqualStrings(clean_search, inc_search);
    const leaf = std.mem.indexOf(u8, inc_search, "\"path\": \"guides/page-leaf.html\"") orelse return error.TestUnexpectedResult;
    const guide = std.mem.indexOf(u8, inc_search, "\"path\": \"guides/page.html\"") orelse return error.TestUnexpectedResult;
    try std.testing.expect(leaf < guide);
    try std.testing.expect(std.mem.indexOf(u8, inc_search, "Updated leaf.") != null);
}

test "incremental cleanup preserves static handoff and removes retired pages" {
    for ([_]bool{ false, true }) |incremental| try expectPageRetirement(incremental);
}

fn expectPageRetirement(incremental: bool) !void {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/incremental-static-handoff", .{tmp.sub_path});
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/index.md", "Home\n");
    try writeTreeFile(io, work, "content/a.md", "First\n");
    try writeTreeFile(io, work, "content/retired.md", "Retired\n");
    try writeTreeFile(io, work, "content/replaced.md", "Original\n");
    const static_root = try std.fmt.allocPrint(a, "{s}/static", .{work});
    try cwd.createDirPath(io, static_root);

    var options: CompileOptions = .{
        .content_root = try std.fmt.allocPrint(a, "{s}/content", .{work}),
        .dist_dir = try std.fmt.allocPrint(a, "{s}/dist", .{work}),
        .layout_path = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work}),
        .static_dir = static_root,
        .incremental = incremental,
        .quiet = true,
    };
    const first = try compileHtmlSite(io, gpa, options);
    try std.testing.expectEqual(@as(usize, 4), first.pages_written);

    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/content/a.md", .{work}));
    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/content/retired.md", .{work}));
    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/content/replaced.md", .{work}));
    try writeTreeFile(io, work, "dist/replaced.html", "Replacement\n");
    try writeTreeFile(io, work, "dist/unrelated.html", "Unrelated\n");
    options.incremental = true;
    const static_bytes = "Static\n";
    try writeTreeFile(io, work, "static/a.html", static_bytes);
    var dist_dir = try cwd.openDir(io, options.dist_dir, .{});
    defer dist_dir.close(io);
    for (0..2) |_| {
        _ = try compileHtmlSite(io, gpa, options);
        try std.testing.expectError(error.FileNotFound, dist_dir.statFile(io, "retired.html", .{}));
        try std.testing.expectEqualStrings("Replacement\n", try readTargetPayload(io, a, options.dist_dir, "replaced.html"));
        try std.testing.expectEqualStrings("Unrelated\n", try readTargetPayload(io, a, options.dist_dir, "unrelated.html"));
        try std.testing.expectEqualStrings(static_bytes, try readTargetPayload(io, a, options.dist_dir, "a.html"));
    }

    const inventory_bytes = try kit.readArtifactInventory(io, gpa, options.dist_dir);
    defer gpa.free(inventory_bytes);
    var inventory = try std.json.parseFromSlice(std.json.Value, gpa, inventory_bytes, .{});
    defer inventory.deinit();
    try kit.expectArtifactRecord(inventory.value, "a.html", "static-file", "static-files", static_bytes);

    const checks_bytes = try readTargetPayload(io, gpa, options.dist_dir, publication_checks.output_path);
    defer gpa.free(checks_bytes);
    try kit.expectPublicationChecksShape(gpa, checks_bytes, options.target_name);
}

test "incremental cleanup rejects a symlinked retired parent and preserves the outside victim" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/incremental-retired-symlink-parent", .{tmp.sub_path});
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/index.md", "Home\n");
    try writeTreeFile(io, work, "content/dir/page.md", "Retired\n");
    try writeTreeFile(io, work, "content/dir/replaced.md", "Retired\n");
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work}),
        .incremental = true,
        .quiet = true,
    };
    _ = try compileHtmlSite(io, gpa, options);

    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/content/dir/page.md", .{work}));
    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/content/dir/replaced.md", .{work}));
    const manifest = try readTargetPayload(io, a, dist, ".boris-cache/manifest.json");
    const inventory = try kit.readArtifactInventory(io, a, dist);
    const retired_parent = try std.fmt.allocPrint(a, "{s}/dist/dir", .{work});
    const saved = try std.fmt.allocPrint(a, "{s}/saved", .{work});
    try cwd.rename(retired_parent, cwd, saved, io);
    const victim_bytes = "Victim\n";
    try writeTreeFile(io, work, "victim-dir/page.html", victim_bytes);
    cwd.symLink(io, "../victim-dir", retired_parent, .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    try std.testing.expectError(error.TargetOutputSymlink, compileHtmlSite(io, gpa, options));
    const victim_after = try readFileAlloc(io, cwd, try std.fmt.allocPrint(a, "{s}/victim-dir/page.html", .{work}), gpa);
    defer gpa.free(victim_after);
    try std.testing.expectEqualStrings(victim_bytes, victim_after);
    try std.testing.expectEqualStrings(manifest, try readTargetPayload(io, a, dist, ".boris-cache/manifest.json"));
    try std.testing.expectEqualStrings(inventory, try kit.readArtifactInventory(io, a, dist));

    try cwd.deleteFile(io, retired_parent);
    try cwd.rename(saved, cwd, retired_parent, io);
    try writeTreeFile(io, work, "dist/dir/replaced.html", "Foreign\n");
    for (0..2) |_| {
        _ = try compileHtmlSite(io, gpa, options);
        try std.testing.expectError(error.FileNotFound, readTargetPayload(io, a, dist, "dir/page.html"));
        try std.testing.expectEqualStrings("Foreign\n", try readTargetPayload(io, a, dist, "dir/replaced.html"));
    }
}

test "incremental cleanup preserves current output aliased by a case rename" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/incremental-case-rename", .{tmp.sub_path});
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/a.md", "First\n");
    const layout = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work});
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout,
        .incremental = true,
        .quiet = true,
    };
    _ = try compileHtmlSite(io, gpa, options);
    const initial_bytes = try readTargetPayload(io, gpa, dist, "a.html");
    defer gpa.free(initial_bytes);

    const probe_lower = try std.fmt.allocPrint(a, "{s}/caseprobe.tmp", .{dist});
    const probe_upper = try std.fmt.allocPrint(a, "{s}/CASEPROBE.TMP", .{dist});
    try cwd.writeFile(io, .{ .sub_path = probe_lower, .data = "probe" });
    const case_variants_alias = blk: {
        cwd.access(io, probe_upper, .{}) catch break :blk false;
        break :blk true;
    };
    try cwd.deleteFile(io, probe_lower);

    const lower_source = try std.fmt.allocPrint(a, "{s}/content/a.md", .{work});
    const upper_source = try std.fmt.allocPrint(a, "{s}/content/A.md", .{work});
    try cwd.rename(lower_source, cwd, upper_source, io);
    _ = try compileHtmlSite(io, gpa, options);

    const renamed_bytes = try readTargetPayload(io, gpa, dist, "A.html");
    defer gpa.free(renamed_bytes);
    try std.testing.expectEqualStrings(initial_bytes, renamed_bytes);

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    if (case_variants_alias) {
        const aliased_bytes = try readTargetPayload(io, gpa, dist, "a.html");
        defer gpa.free(aliased_bytes);
        try std.testing.expectEqualStrings(renamed_bytes, aliased_bytes);
    } else {
        try std.testing.expectError(error.FileNotFound, dist_dir.statFile(io, "a.html", .{}));
    }
}

test "incremental cleanup rejects inconsistent manifest output authority" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/incremental-cleanup-authority", .{tmp.sub_path});
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/a.md", "One\n");
    const layout = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work});
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const foreign_bytes = "Foreign\n";

    for ([_][]const u8{ "a.htmm", "owner.txt" }, 0..) |foreign_name, scenario_index| {
        const dist = try std.fmt.allocPrint(a, "{s}/dist-{d}", .{ work, scenario_index });
        const options: CompileOptions = .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout,
            .incremental = true,
            .quiet = true,
        };
        const first = try compileHtmlSite(io, gpa, options);
        try std.testing.expectEqual(@as(usize, 1), first.pages_written);
        const clean_page = try readTargetPayload(io, gpa, dist, "a.html");
        defer gpa.free(clean_page);

        try writeTreeFile(io, dist, foreign_name, foreign_bytes);
        const control = try compileHtmlSite(io, gpa, options);
        try std.testing.expectEqual(@as(usize, 0), control.pages_written);
        const control_foreign = try readTargetPayload(io, gpa, dist, foreign_name);
        defer gpa.free(control_foreign);
        try std.testing.expectEqualStrings(foreign_bytes, control_foreign);

        const manifest_path = try std.fmt.allocPrint(a, "{s}/.boris-cache/manifest.json", .{dist});
        const manifest = try readFileAlloc(io, cwd, manifest_path, gpa);
        defer gpa.free(manifest);
        const needle = "\"output_path\": \"a.html\"";
        const replacement = try std.fmt.allocPrint(a, "\"output_path\": \"{s}\"", .{foreign_name});
        try std.testing.expect(std.mem.indexOf(u8, manifest, needle) != null);
        const corrupted = try std.mem.replaceOwned(u8, gpa, manifest, needle, replacement);
        defer gpa.free(corrupted);
        try std.testing.expect(std.mem.indexOf(u8, corrupted, needle) == null);
        try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = corrupted });

        const repaired = try compileHtmlSite(io, gpa, options);
        try std.testing.expectEqual(@as(usize, 1), repaired.pages_written);
        const foreign_after = try readTargetPayload(io, gpa, dist, foreign_name);
        defer gpa.free(foreign_after);
        try std.testing.expectEqualStrings(foreign_bytes, foreign_after);
        const page_after = try readTargetPayload(io, gpa, dist, "a.html");
        defer gpa.free(page_after);
        try std.testing.expectEqualStrings(clean_page, page_after);

        const checks_bytes = try readTargetPayload(io, gpa, dist, publication_checks.output_path);
        defer gpa.free(checks_bytes);
        try kit.expectPublicationChecksShape(gpa, checks_bytes, options.target_name);
    }
}

test "incremental cleanup preserves foreign replacement bytes at a retired page path" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/retired-page-foreign-bytes", .{tmp.sub_path});
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/index.md", "Home\n");
    try writeTreeFile(io, work, "content/retired.md", "Retired\n");
    try writeTreeFile(io, work, "content/genuine.md", "Genuine\n");
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work}),
        .incremental = true,
        .quiet = true,
    };
    _ = try compileHtmlSite(io, gpa, options);

    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/content/retired.md", .{work}));
    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/content/genuine.md", .{work}));
    const foreign_bytes = "Foreign deployment replacement\n";
    try writeTreeFile(io, work, "dist/retired.html", foreign_bytes);

    _ = try compileHtmlSite(io, gpa, options);

    const retired_after = try readFileAlloc(io, cwd, try std.fmt.allocPrint(a, "{s}/dist/retired.html", .{work}), gpa);
    defer gpa.free(retired_after);
    try std.testing.expectEqualStrings(foreign_bytes, retired_after);
    try std.testing.expectError(error.FileNotFound, cwd.access(io, try std.fmt.allocPrint(a, "{s}/dist/genuine.html", .{work}), .{}));
}

test "incremental cleanup preserves foreign replacement bytes at a retired static path" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/retired-static-foreign-bytes", .{tmp.sub_path});
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/index.md", "Home\n");
    try writeTreeFile(io, work, "static/retired.txt", "Retired static\n");
    try writeTreeFile(io, work, "static/genuine.txt", "Genuine static\n");
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work}),
        .static_dir = try std.fmt.allocPrint(a, "{s}/static", .{work}),
        .incremental = true,
        .quiet = true,
    };
    _ = try compileHtmlSite(io, gpa, options);

    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/static/retired.txt", .{work}));
    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/static/genuine.txt", .{work}));
    const foreign_bytes = "Foreign static replacement\n";
    try writeTreeFile(io, work, "dist/retired.txt", foreign_bytes);

    _ = try compileHtmlSite(io, gpa, options);

    const retired_after = try readFileAlloc(io, cwd, try std.fmt.allocPrint(a, "{s}/dist/retired.txt", .{work}), gpa);
    defer gpa.free(retired_after);
    try std.testing.expectEqualStrings(foreign_bytes, retired_after);
    try std.testing.expectError(error.FileNotFound, cwd.access(io, try std.fmt.allocPrint(a, "{s}/dist/genuine.txt", .{work}), .{}));
}

test "cache scrub rejects a symlinked cache root in incremental and full rebuilds" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();

    for ([_]bool{ true, false }, 0..) |incremental_mode, scenario_index| {
        const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/cache-root-symlink-{d}", .{ tmp.sub_path, scenario_index });
        try cwd.createDirPath(io, work);
        try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
        try writeTreeFile(io, work, "content/index.md", "Home\n");

        const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
        const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
        var options: CompileOptions = .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work}),
            .incremental = true,
            .quiet = true,
        };
        _ = try compileHtmlSite(io, gpa, options);

        try cwd.deleteTree(io, try std.fmt.allocPrint(a, "{s}/.boris-cache", .{dist}));
        const victim_hex = try std.fmt.allocPrint(a, "{s}/victim-cache/0123456789abcdef", .{work});
        const victim_tmp = try std.fmt.allocPrint(a, "{s}/victim-cache/worker.tmp", .{work});
        try writeTreeFile(io, work, "victim-cache/0123456789abcdef", "hex\n");
        try writeTreeFile(io, work, "victim-cache/worker.tmp", "tmp\n");
        try writeTreeFile(io, work, "victim-cache/keep.txt", "keep\n");
        cwd.symLink(io, "../victim-cache", try std.fmt.allocPrint(a, "{s}/.boris-cache", .{dist}), .{}) catch |err| switch (err) {
            error.AccessDenied, error.PermissionDenied => return,
            else => return err,
        };

        options.incremental = incremental_mode;
        try std.testing.expectError(error.TargetOutputSymlink, compileHtmlSite(io, gpa, options));
        const hex_after = try readFileAlloc(io, cwd, victim_hex, gpa);
        defer gpa.free(hex_after);
        try std.testing.expectEqualStrings("hex\n", hex_after);
        const tmp_after = try readFileAlloc(io, cwd, victim_tmp, gpa);
        defer gpa.free(tmp_after);
        try std.testing.expectEqualStrings("tmp\n", tmp_after);
    }
}

test "full rebuild scan preserves current output aliased by a case rename" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/full-scan-case-rename", .{tmp.sub_path});
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/a.md", "First\n");
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work}),
        .quiet = true,
    };
    _ = try compileHtmlSite(io, gpa, options);
    const initial_bytes = try readTargetPayload(io, gpa, dist, "a.html");
    defer gpa.free(initial_bytes);

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const case_variants_alias = try kit.caseVariantsAlias(io, dist_dir);

    try cwd.rename(try std.fmt.allocPrint(a, "{s}/content/a.md", .{work}), cwd, try std.fmt.allocPrint(a, "{s}/content/A.md", .{work}), io);
    _ = try compileHtmlSite(io, gpa, options);

    const renamed_bytes = try readTargetPayload(io, gpa, dist, "A.html");
    defer gpa.free(renamed_bytes);
    try std.testing.expectEqualStrings(initial_bytes, renamed_bytes);
    if (case_variants_alias) {
        const aliased_bytes = try readTargetPayload(io, gpa, dist, "a.html");
        defer gpa.free(aliased_bytes);
        try std.testing.expectEqualStrings(renamed_bytes, aliased_bytes);
    } else {
        try std.testing.expectError(error.FileNotFound, dist_dir.statFile(io, "a.html", .{}));
    }

    const checks_bytes = try readTargetPayload(io, gpa, dist, publication_checks.output_path);
    defer gpa.free(checks_bytes);
    try kit.expectPublicationChecksShape(gpa, checks_bytes, options.target_name);
}

test "full rebuild scan preserves foreign prior static html bytes" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths = std.heap.ArenaAllocator.init(gpa);
    defer paths.deinit();
    const a = paths.allocator();
    const work = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/full-scan-prior-static-html", .{tmp.sub_path});
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "{{content}}");
    try writeTreeFile(io, work, "content/index.md", "Home\n");
    try writeTreeFile(io, work, "static/victim.html", "<p>victim original</p>\n");
    try writeTreeFile(io, work, "static/genuine.html", "<p>genuine original</p>\n");
    const content = try std.fmt.allocPrint(a, "{s}/content", .{work});
    const dist = try std.fmt.allocPrint(a, "{s}/dist", .{work});
    const options: CompileOptions = .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = try std.fmt.allocPrint(a, "{s}/layouts/main.html", .{work}),
        .static_dir = try std.fmt.allocPrint(a, "{s}/static", .{work}),
        .quiet = true,
    };
    _ = try compileHtmlSite(io, gpa, options);

    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/static/victim.html", .{work}));
    try cwd.deleteFile(io, try std.fmt.allocPrint(a, "{s}/static/genuine.html", .{work}));
    const foreign_bytes = "Foreign full-scan static replacement\n";
    try writeTreeFile(io, work, "dist/victim.html", foreign_bytes);
    _ = try compileHtmlSite(io, gpa, options);

    const victim_after = try readTargetPayload(io, gpa, dist, "victim.html");
    defer gpa.free(victim_after);
    try std.testing.expectEqualStrings(foreign_bytes, victim_after);
    try std.testing.expectError(error.FileNotFound, cwd.access(io, try std.fmt.allocPrint(a, "{s}/genuine.html", .{dist}), .{}));
}
