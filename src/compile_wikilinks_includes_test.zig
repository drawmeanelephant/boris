//! Tests moved verbatim from compile.zig's test region (18 tests).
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
const HEADING_HARVEST_FORMAT = compile.HEADING_HARVEST_FORMAT;
const PageDb = compile.PageDb;
const compileHtmlSite = compile.compileHtmlSite;
const compilePages = compile.compilePages;
const loadAndPromote = compile.loadAndPromote;
const loadLayoutOnce = compile.loadLayoutOnce;
const readFileAlloc = compile.readFileAlloc;

const kit = @import("compile_test_kit.zig");

const readAllFile = kit.readAllFile;
const writeTreeFile = kit.writeTreeFile;

test "Feature 7 HTML: include expands and wiki becomes relative href" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f7-include-wiki-ok", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\# Home
        \\
        \\{{include includes/blurb.md}}
        \\
        \\See [[guides/note]] for more.
        \\
    );
    try writeTreeFile(io, work, "content/guides/note.md",
        \\---
        \\title: Note
        \\parent: index
        \\---
        \\# Note
        \\
        \\Satellite page.
        \\
    );
    try writeTreeFile(io, work, "content/includes/blurb.md", "INCLUDED_BLURB and [[guides/note|Note link]].\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    const stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 2), stats.pages_written);

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const page = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(page);

    try std.testing.expect(std.mem.indexOf(u8, page, "INCLUDED_BLURB") != null);
    try std.testing.expect(std.mem.indexOf(u8, page, "{{include") == null);
    try std.testing.expect(std.mem.indexOf(u8, page, "[[") == null);
    // Wiki rewrite → Markdown link → Oliver <a href="…">
    try std.testing.expect(std.mem.indexOf(u8, page, "href=\"guides/note.html\"") != null);
}

test "Feature 7 HTML: fail-loud missing include" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f7-missing-include", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\{{include includes/does-not-exist.md}}
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    try std.testing.expectError(error.IncludeFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    }));
}

test "Feature 7 HTML: fail-loud include cycle" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f7-include-cycle", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\{{include includes/c1.md}}
        \\
    );
    try writeTreeFile(io, work, "content/includes/c1.md", "{{include includes/c2.md}}\n");
    try writeTreeFile(io, work, "content/includes/c2.md", "{{include includes/c1.md}}\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    try std.testing.expectError(error.IncludeFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    }));
}

test "Feature 7 HTML: nested include missing reports fragment locus" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f7-nested-locus", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\{{include includes/outer.md}}
        \\
    );
    try writeTreeFile(io, work, "content/includes/outer.md", "line1\n{{include includes/nope.md}}\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    // Plan-time collect fails; FailInfo locus is the outer fragment (unit-tested).
    try std.testing.expectError(error.IncludeFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    }));
}

test "Feature 7 HTML: fail-loud missing wiki target" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f7-missing-wiki", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\See [[no/such/page]] please.
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    }));
}

test "Feature 7 HTML: fenced and inline-code include and wiki stay literal" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f7-fences", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\# Home
        \\
        \\```
        \\{{include includes/secret.md}}
        \\[[fenced/wiki]]
        \\```
        \\
        \\~~~
        \\{{include includes/secret.md}}
        \\[[fenced/wiki]]
        \\~~~
        \\
        \\Inline `{{include includes/secret.md}}` and `[[fenced/wiki]]` remain literal.
        \\
        \\Live text.
        \\
    );
    // If fences were broken, missing include / missing wiki would fail loud.
    try writeTreeFile(io, work, "content/includes/secret.md", "SHOULD_NOT_APPEAR\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    const stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 1), stats.pages_written);

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const page = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(page);

    try std.testing.expect(std.mem.indexOf(u8, page, "SHOULD_NOT_APPEAR") == null);
    // Literal directive text survives inside code blocks (HTML-escaped or raw).
    try std.testing.expect(
        std.mem.indexOf(u8, page, "{{include") != null or
            std.mem.indexOf(u8, page, "{{include includes/secret.md}}") != null or
            std.mem.indexOf(u8, page, "include includes/secret") != null,
    );
}

test "Feature 7 incremental: title rename dirties parent that only wiki-links via include" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f7-wiki-via-include", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    // alpha: wiki only via include (no direct [[beta]])
    try writeTreeFile(io, work, "content/alpha.md",
        \\---
        \\title: Alpha
        \\---
        \\# Alpha
        \\
        \\{{include includes/blurb.md}}
        \\
    );
    try writeTreeFile(io, work, "content/beta.md",
        \\---
        \\title: Beta Original
        \\---
        \\# Beta
        \\
    );
    // gamma: control page — must stay cached when only beta title changes
    try writeTreeFile(io, work, "content/gamma.md",
        \\---
        \\title: Gamma
        \\---
        \\# Gamma independent
        \\
    );
    try writeTreeFile(io, work, "content/includes/blurb.md", "See [[beta]] from include.\n");

    // Cold build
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
        try std.testing.expectEqual(@as(usize, 3), stats.pages_written);
    }

    // Unchanged → zero writes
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
    }

    // Rename beta title only — beta source dirty + alpha via multi-body wiki material.
    // gamma must remain cached.
    try writeTreeFile(io, work, "content/beta.md",
        \\---
        \\title: Beta Renamed
        \\---
        \\# Beta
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
        try std.testing.expectEqual(@as(usize, 2), stats.pages_written);
        try std.testing.expectEqual(@as(usize, 3), stats.pages_attempted);
    }

    // alpha HTML should show the new wiki label from the renamed title
    {
        var dist_dir = try cwd.openDir(io, dist, .{});
        defer dist_dir.close(io);
        const alpha_html = try readAllFile(io, dist_dir, "alpha.html", gpa);
        defer gpa.free(alpha_html);
        try std.testing.expect(std.mem.indexOf(u8, alpha_html, "Beta Renamed") != null);
        try std.testing.expect(std.mem.indexOf(u8, alpha_html, "href=\"beta.html\"") != null);
    }
}

test "Feature 9 HTML: heading fragment wiki links resolve to rendered ids" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-heading-ok", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\Page-only: [[guides/target]].
        \\
        \\[[x(y]] and [[x(y#one|wiki]]
        \\
        \\Fragment: [[guides/target#section-one]].
        \\
        \\Labeled: [[guides/target#code-x-y|Code heading]].
        \\
        \\Dup: [[guides/target#dup]].
        \\
        \\Unicode: [[guides/target#caf-rsum]].
        \\
        \\Punctuation: [[guides/target#hello-world]].
        \\
        \\Via include:
        \\
        \\{{include includes/blurb.md}}
        \\
    );
    try writeTreeFile(io, work, "content/guides/target.md",
        \\---
        \\title: Target
        \\parent: index
        \\---
        \\
        \\# Target Page
        \\
        \\## Section One
        \\
        \\## Code `x` Y
        \\
        \\## Café résumé
        \\
        \\## Hello, World!
        \\
        \\## Dup
        \\
        \\## Dup
        \\
        \\### Nested Deep
        \\
        \\#### Deep Four
        \\
        \\See trunk [[index#home]].
        \\
    );
    try writeTreeFile(io, work, "content/guides/from.md",
        \\---
        \\title: From Satellite
        \\parent: index
        \\---
        \\
        \\# From Satellite
        \\
        \\[[index#home]] and [[guides/target#nested-deep]] and [[guides/target#deep-four]].
        \\
    );
    try writeTreeFile(io, work, "content/includes/blurb.md", "Include-borne: [[guides/target#section-one|Section from include]].\n");

    try writeTreeFile(io, work, "content/punctuation.md", "---\nid: x(y\n---\n## One\n");
    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    const stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 4), stats.pages_written);

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);

    const index_html = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(index_html);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "<a href=\"x(y.html\">x(y</a> and <a href=\"x(y.html#one\">wiki</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "href=\"guides/target.html\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "href=\"guides/target.html#section-one\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "href=\"guides/target.html#code-x-y\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "href=\"guides/target.html#dup\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "href=\"guides/target.html#caf-rsum\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "href=\"guides/target.html#hello-world\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "[[") == null);

    const target_html = try readAllFile(io, dist_dir, "guides/target.html", gpa);
    defer gpa.free(target_html);
    try std.testing.expect(std.mem.indexOf(u8, target_html, "id=\"section-one\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, target_html, "id=\"code-x-y\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, target_html, "id=\"caf-rsum\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, target_html, "id=\"dup\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, target_html, "href=\"../index.html#home\"") != null);

    const from_html = try readAllFile(io, dist_dir, "guides/from.html", gpa);
    defer gpa.free(from_html);
    try std.testing.expect(std.mem.indexOf(u8, from_html, "href=\"../index.html#home\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, from_html, "href=\"target.html#nested-deep\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, from_html, "href=\"target.html#deep-four\"") != null);

    // Determinism: second full build matches first.
    const dist2 = try std.fmt.allocPrint(gpa, "{s}/dist2", .{work});
    defer gpa.free(dist2);
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist2,
        .layout_path = layout_path,
        .quiet = true,
    });
    var dist2_dir = try cwd.openDir(io, dist2, .{});
    defer dist2_dir.close(io);
    const index2 = try readAllFile(io, dist2_dir, "index.html", gpa);
    defer gpa.free(index2);
    try std.testing.expectEqualStrings(index_html, index2);

    // Incremental rebuild is byte-identical for unchanged pages.
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    const index_inc = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(index_inc);
    try std.testing.expectEqualStrings(index_html, index_inc);
}

test "Feature 9 incremental: heading harvest cache skips rendering on no-op (#58)" {
    // Sites with [[entity#heading]] must not re-render every fragment target on a
    // no-op incremental build. Cold build writes heading-harvest.json; warm
    // no-op reuses harvest keys and still emits correct fragment hrefs.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-heading-harvest", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html>{{content}}</html>");
    try writeTreeFile(io, work, "content/guides/target.md",
        \\---
        \\title: Target
        \\parent: guides
        \\---
        \\
        \\# Section One
        \\
        \\Body.
        \\
    );
    try writeTreeFile(io, work, "content/guides.md",
        \\---
        \\title: Guides
        \\---
        \\
        \\# Guides
        \\
    );
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\See [[guides/target#section-one]].
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    // Cold incremental: harvest + publish.
    const stats_cold = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    try std.testing.expect(stats_cold.pages_written >= 1);

    const harvest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/heading-harvest.json", .{dist});
    defer gpa.free(harvest_path);
    const harvest1 = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(harvest1);
    try std.testing.expect(std.mem.indexOf(u8, harvest1, HEADING_HARVEST_FORMAT) != null);
    try std.testing.expect(std.mem.indexOf(u8, harvest1, "guides/target") != null);
    try std.testing.expect(std.mem.indexOf(u8, harvest1, "section-one") != null);

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const index_html = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(index_html);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "guides/target.html#section-one") != null);

    // No-op warm: zero pages written; harvest file stable; HTML unchanged.
    const stats_warm = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 0), stats_warm.pages_written);

    const harvest2 = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(harvest2);
    try std.testing.expectEqualStrings(harvest1, harvest2);

    const index_warm = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(index_warm);
    try std.testing.expectEqualStrings(index_html, index_warm);

    // Change only non-heading body text on the target → harvest key changes,
    // fragment id `section-one` still valid, rebuild succeeds and harvest updates.
    try writeTreeFile(io, work, "content/guides/target.md",
        \\---
        \\title: Target
        \\parent: guides
        \\---
        \\
        \\# Section One
        \\
        \\Body changed.
        \\
    );
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    const harvest3 = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(harvest3);
    try std.testing.expect(std.mem.indexOf(u8, harvest3, "section-one") != null);
    // Harvest key must have changed (source bytes changed).
    try std.testing.expect(!std.mem.eql(u8, harvest1, harvest3));

    const index_after = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(index_after);
    try std.testing.expect(std.mem.indexOf(u8, index_after, "guides/target.html#section-one") != null);
}

test "Feature 9 HTML: missing heading fragment fails loud" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-heading-missing", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\Broken: [[guides/target#does-not-exist]].
        \\
    );
    try writeTreeFile(io, work, "content/guides/target.md",
        \\---
        \\title: Target
        \\parent: index
        \\---
        \\
        \\# Target Page
        \\
        \\## Real Section
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    }));
}

test "Feature 9 HTML: empty fragment is syntax failure" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-empty-frag", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\Bad: [[index#]].
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    }));
}

test "Feature 9 HTML: missing entity still fails" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-missing-entity", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\[[no/such/page#heading]].
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    }));
}

test "Feature 9 HTML: fenced fragment wiki stays literal" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-fence", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\Live: [[index#home]].
        \\
        \\```
        \\[[index#home]]
        \\```
        \\
    );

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
        .quiet = true,
    });

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const page = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(page);
    try std.testing.expect(std.mem.indexOf(u8, page, "href=\"index.html#home\"") != null);
    // Fenced form remains as author text (escaped or raw in code block).
    try std.testing.expect(std.mem.indexOf(u8, page, "[[index#home]]") != null);
}

test "Feature 9 HTML: jobs path resolves fragments" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-jobs", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\[[guides/a#alpha]] [[guides/b#beta]]
        \\
    );
    try writeTreeFile(io, work, "content/guides/a.md",
        \\---
        \\title: A
        \\parent: index
        \\---
        \\
        \\# A
        \\
        \\## Alpha
        \\
    );
    try writeTreeFile(io, work, "content/guides/b.md",
        \\---
        \\title: B
        \\parent: index
        \\---
        \\
        \\# B
        \\
        \\## Beta
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    const stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .jobs = 4,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 3), stats.pages_written);

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const page = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(page);
    try std.testing.expect(std.mem.indexOf(u8, page, "href=\"guides/a.html#alpha\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, page, "href=\"guides/b.html#beta\"") != null);
}

test "Feature 9 HTML: include-borne missing fragment reports locus" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-inc-miss", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\{{include includes/bad.md}}
        \\
    );
    try writeTreeFile(io, work, "content/includes/bad.md", "See [[index#no-such-heading]].\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    }));
}

fn expectMissingIncludeFragmentDiagnostic(items: []const diag.Diagnostic) !void {
    try std.testing.expectEqual(@as(usize, 1), items.len);
    const d = items[0];
    try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, d.code);
    try std.testing.expectEqualStrings("includes/x.md", d.source_path);
    try std.testing.expectEqual(@as(?u32, 1), d.line);
    try std.testing.expectEqual(@as(?u32, 1), d.column);
    try std.testing.expectEqualStrings("a#gone", d.id);
}

test "validate and HTML builds agree on include fragment wiki locus (#1258)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    const suppressed = diag.text_suppressed.load(.unordered);
    diag.text_suppressed.store(true, .unordered);
    defer diag.text_suppressed.store(suppressed, .unordered);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-validate-inc-locus", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/a.md", "{{include includes/x.md}}\n");
    try writeTreeFile(io, work, "content/includes/x.md", "[[a#gone]]\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    const Mode = enum { validate, clean, incremental };
    for ([_]Mode{ .validate, .clean, .incremental }) |mode| {
        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        switch (mode) {
            .validate => try std.testing.expectError(error.MultiTargetCompilationFailed, compile.validateHtmlSiteMulti(io, gpa, &.{.{ .name = "default", .output_dir = dist }}, .{
                .content_root = content,
                .layout_path = layout_path,
                .quiet = true,
                .diagnostics = &collector,
            })),
            .clean => try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
                .content_root = content,
                .dist_dir = dist,
                .layout_path = layout_path,
                .quiet = true,
                .diagnostics = &collector,
            })),
            .incremental => try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
                .content_root = content,
                .dist_dir = dist,
                .layout_path = layout_path,
                .incremental = true,
                .quiet = true,
                .diagnostics = &collector,
            })),
        }
        try expectMissingIncludeFragmentDiagnostic(collector.list.items);
    }

    // The same provenance must survive a second include hop.
    try writeTreeFile(io, work, "content/a.md", "{{include includes/outer.md}}\n");
    try writeTreeFile(io, work, "content/includes/outer.md", "{{include includes/x.md}}\n");
    for ([_]Mode{ .validate, .clean, .incremental }) |mode| {
        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        switch (mode) {
            .validate => try std.testing.expectError(error.MultiTargetCompilationFailed, compile.validateHtmlSiteMulti(io, gpa, &.{.{ .name = "default", .output_dir = dist }}, .{
                .content_root = content,
                .layout_path = layout_path,
                .quiet = true,
                .diagnostics = &collector,
            })),
            .clean => try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
                .content_root = content,
                .dist_dir = dist,
                .layout_path = layout_path,
                .quiet = true,
                .diagnostics = &collector,
            })),
            .incremental => try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
                .content_root = content,
                .dist_dir = dist,
                .layout_path = layout_path,
                .incremental = true,
                .quiet = true,
                .diagnostics = &collector,
            })),
        }
        try expectMissingIncludeFragmentDiagnostic(collector.list.items);
    }
}

test "Feature 9 HTML: manual heading id with slash is percent-encoded in href" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-manual-id", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\## Manual {#has/slash}
        \\
        \\Link: [[index#has/slash]].
        \\
    );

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
        .quiet = true,
    });

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const page = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(page);
    try std.testing.expect(std.mem.indexOf(u8, page, "id=\"has/slash\"") != null);
    // Destination uses percent-encoding; browsers decode back to the id.
    try std.testing.expect(std.mem.indexOf(u8, page, "href=\"index.html#has%2Fslash\"") != null);
}

test "Feature 9 HTML: heading introduced by include is a valid target" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-inc-heading", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\{{include includes/extra.md}}
        \\
        \\Jump: [[index#from-include]].
        \\
    );
    try writeTreeFile(io, work, "content/includes/extra.md", "## From Include\n\nBlurb.\n");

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
        .quiet = true,
    });

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const page = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(page);
    try std.testing.expect(std.mem.indexOf(u8, page, "id=\"from-include\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, page, "href=\"index.html#from-include\"") != null);
}

test "Feature 9 HTML: no fragment links skips heading-index render work path" {
    // Regression: pages with only page-only wiki still compile; empty index ok.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-no-frag", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\See [[guides/a]].
        \\
    );
    try writeTreeFile(io, work, "content/guides/a.md",
        \\---
        \\title: A
        \\parent: index
        \\---
        \\
        \\# A
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    const stats = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 2), stats.pages_written);
}

test "doclinks and multi-line frontmatter preserve exact diagnostic line mapping across dependency and render phases" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    const suppressed = diag.text_suppressed.load(.unordered);
    diag.text_suppressed.store(true, .unordered);
    defer diag.text_suppressed.store(suppressed, .unordered);

    const guide_src =
        \\---
        \\title: Guide
        \\status: published
        \\---
        \\# Guide
        \\
        \\## Real Section
        \\
    ;

    // 1. Dependency-phase EINCLUDEMISSING after multi-line frontmatter + doclinks.
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-1209-line-inc", .{tmp.sub_path});
        defer gpa.free(work);
        try cwd.createDirPath(io, work);
        try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
        try writeTreeFile(io, work, "content/guide.md", guide_src);
        try writeTreeFile(io, work, "content/index.md",
            \\---
            \\title: Home
            \\status: published
            \\tags: [docs, perf]
            \\---
            \\# Home
            \\
            \\See [Guide](<guide.md?view=all#real-section> "Guide title").
            \\
            \\{{include includes/missing.md}}
            \\
        );

        const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
        defer gpa.free(layout_path);
        const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
        defer gpa.free(content);
        const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
        defer gpa.free(dist);

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        try std.testing.expectError(error.IncludeFailed, compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .diagnostics = &collector,
            .quiet = true,
        }));
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.EINCLUDEMISSING, d.code);
        try std.testing.expectEqualStrings("index.md", d.source_path);
        try std.testing.expectEqual(@as(u32, 10), d.line);
        try std.testing.expectEqual(@as(u32, 1), d.column);
    }

    // 2. Dependency-phase EREFERENCEMISSING (missing entity) after multi-line frontmatter + doclink.
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-1209-line-wiki-dep", .{tmp.sub_path});
        defer gpa.free(work);
        try cwd.createDirPath(io, work);
        try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
        try writeTreeFile(io, work, "content/guide.md", guide_src);
        try writeTreeFile(io, work, "content/index.md",
            \\---
            \\title: Home
            \\status: published
            \\tags: [docs, perf]
            \\---
            \\# Home
            \\
            \\See [Guide](guide.md#real-section).
            \\
            \\Broken wiki: [[missing/target]].
            \\
        );

        const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
        defer gpa.free(layout_path);
        const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
        defer gpa.free(content);
        const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
        defer gpa.free(dist);

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .diagnostics = &collector,
            .quiet = true,
        }));
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, d.code);
        try std.testing.expectEqualStrings("index.md", d.source_path);
        try std.testing.expectEqual(@as(u32, 10), d.line);
        try std.testing.expectEqual(@as(u32, 14), d.column);
    }

    // 3. Render-phase EREFERENCEMISSING (missing heading fragment) after multi-line frontmatter + doclink.
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-1209-line-wiki-render", .{tmp.sub_path});
        defer gpa.free(work);
        try cwd.createDirPath(io, work);
        try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
        try writeTreeFile(io, work, "content/guide.md", guide_src);
        try writeTreeFile(io, work, "content/index.md",
            \\---
            \\title: Home
            \\status: published
            \\tags: [docs, perf]
            \\---
            \\# Home
            \\
            \\See [Guide](guide.md#real-section).
            \\
            \\Missing anchor: [[guide#no-such-heading]].
            \\
        );

        const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
        defer gpa.free(layout_path);
        const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
        defer gpa.free(content);
        const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
        defer gpa.free(dist);

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .diagnostics = &collector,
            .quiet = true,
        }));
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, d.code);
        try std.testing.expectEqualStrings("index.md", d.source_path);
        try std.testing.expectEqual(@as(u32, 10), d.line);
        try std.testing.expectEqual(@as(u32, 17), d.column);
    }

    // 4. Render-phase ECOMPONENT after multi-line frontmatter + doclink.
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-1209-line-comp", .{tmp.sub_path});
        defer gpa.free(work);
        try cwd.createDirPath(io, work);
        try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
        try writeTreeFile(io, work, "content/guide.md", guide_src);
        try writeTreeFile(io, work, "content/index.md",
            \\---
            \\title: Home
            \\status: published
            \\tags: [docs, perf]
            \\---
            \\# Home
            \\
            \\See [Guide](guide.md#real-section).
            \\
            \\<Aside kind="bogus">
            \\Not an allowlisted kind.
            \\</Aside>
            \\
        );

        const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
        defer gpa.free(layout_path);
        const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
        defer gpa.free(content);
        const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
        defer gpa.free(dist);

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        try std.testing.expectError(error.ComponentFailed, compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .diagnostics = &collector,
            .quiet = true,
        }));
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.ECOMPONENT, d.code);
        try std.testing.expectEqualStrings("index.md", d.source_path);
        try std.testing.expectEqual(@as(u32, 10), d.line);
    }

    // 5. Render-phase include failure in embedded sink matches dependency-phase line/col.
    {
        const files = [_]source_provider.File{
            .{ .path = "layouts/main.html", .bytes = "<html><body>{{content}}</body></html>" },
            .{ .path = "guide.md", .bytes = guide_src },
            .{
                .path = "index.md",
                .bytes =
                \\---
                \\title: Home
                \\status: published
                \\tags: [docs, perf]
                \\---
                \\# Home
                \\
                \\See [Guide](<guide.md?view=all#real-section> "Guide title").
                \\
                \\{{include includes/missing.md}}
                \\
                ,
            },
        };
        var mem = try source_provider.Memory.init(gpa, &files, .markdown);
        defer mem.deinit();
        var sink = artifact_sink.Memory.init(gpa);
        defer sink.deinit();
        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        var rec = timings.Recorder.init(io);
        try std.testing.expectError(error.IncludeFailed, compile.compileHtmlToSink(io, gpa, .{
            .content_root = "",
            .dist_dir = "",
            .layout_path = "layouts/main.html",
            .sources = .{ .memory = &mem },
            .sink = .{ .memory = &sink },
            .diagnostics = &collector,
            .timings = &rec,
            .quiet = true,
        }));
        try std.testing.expectEqual(@as(u64, 2), rec.counters[@backingInt(timings.Counter.page_reads)]);
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.EINCLUDEMISSING, d.code);
        try std.testing.expectEqualStrings("index.md", d.source_path);
        try std.testing.expectEqual(@as(u32, 10), d.line);
        try std.testing.expectEqual(@as(u32, 1), d.column);
    }

    // 6. Included fragment with its own frontmatter preserves fragment locus and line.
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-1209-line-nested", .{tmp.sub_path});
        defer gpa.free(work);
        try cwd.createDirPath(io, work);
        try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
        try writeTreeFile(io, work, "content/guide.md", guide_src);
        try writeTreeFile(io, work, "content/includes/frag.md",
            \\---
            \\title: Fragment
            \\---
            \\Intro line.
            \\Broken fragment wiki: [[missing/from-frag]].
            \\
        );
        try writeTreeFile(io, work, "content/index.md",
            \\---
            \\title: Home
            \\status: published
            \\---
            \\See [Guide](guide.md#real-section).
            \\
            \\{{include includes/frag.md}}
            \\
        );

        const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
        defer gpa.free(layout_path);
        const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
        defer gpa.free(content);
        const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
        defer gpa.free(dist);

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .diagnostics = &collector,
            .quiet = true,
        }));
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, d.code);
        try std.testing.expectEqualStrings("includes/frag.md", d.source_path);
        try std.testing.expectEqual(@as(u32, 5), d.line);
        try std.testing.expectEqual(@as(u32, 23), d.column);
    }
}

test "Feature 9 HTML: fragment inside included body validates deferred (#1216)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-include-frag", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/includes/part.md", "See [[guides/target#real-section]].\n");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\{{include includes/part.md}}
        \\
    );
    try writeTreeFile(io, work, "content/guides/target.md",
        \\---
        \\title: Target
        \\parent: index
        \\---
        \\
        \\# Target Page
        \\
        \\## Real Section
        \\
    );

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
        .quiet = true,
    });
    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const index_html = try readAllFile(io, dist_dir, "index.html", gpa);
    defer gpa.free(index_html);
    try std.testing.expect(std.mem.indexOf(u8, index_html, "guides/target.html#real-section") != null);

    // Break the include's fragment: deferred validation must fail and blame the include locus.
    try writeTreeFile(io, work, "content/includes/part.md", "See [[guides/target#does-not-exist]].\n");
    var collector = diag.Collector.init(gpa, io);
    defer collector.deinit();
    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
        .diagnostics = &collector,
    }));
    const diags = collector.list.items;
    try std.testing.expect(diags.len >= 1);
    try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, diags[0].code);
    try std.testing.expectEqualStrings("includes/part.md", diags[0].source_path);
    try std.testing.expectEqual(@as(?u32, 1), diags[0].line);
    try std.testing.expectEqual(@as(?u32, 5), diags[0].column);
    try std.testing.expectEqualStrings("guides/target#does-not-exist", diags[0].id);
}

test "Feature 9 incremental: heading harvest invalidates on include edit and wiki-referenced title edit (#1216)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-inc-ref-inval", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/includes/section.md", "## Included Heading\n\nBody.\n");
    try writeTreeFile(io, work, "content/guides/ref.md",
        \\---
        \\title: Alpha
        \\parent: index
        \\---
        \\
        \\# Alpha
        \\
    );
    try writeTreeFile(io, work, "content/guides/target.md",
        \\---
        \\title: Target
        \\parent: index
        \\---
        \\
        \\## About [[guides/ref]]
        \\
        \\{{include includes/section.md}}
        \\
    );
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\See [[guides/target#about-alpha]] and [[guides/target#included-heading]].
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const dist_clean = try std.fmt.allocPrint(gpa, "{s}/dist-clean", .{work});
    defer gpa.free(dist_clean);

    // Cold incremental build succeeds.
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });

    // 1. Edit only the transitive include on target: removing the heading must
    // invalidate heading harvest and fail deferred fragment validation.
    try writeTreeFile(io, work, "content/includes/section.md", "## Renamed Heading\n\nBody.\n");
    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    }));

    // Update caller to the renamed include heading and verify success.
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\See [[guides/target#about-alpha]] and [[guides/target#renamed-heading]].
        \\
    );
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });

    // 2. Edit ONLY guides/ref.md's title (leaving guides/target.md untouched).
    // Because guides/target.md's heading `## About [[guides/ref]]` slugs to
    // `about-beta`, ref_material in the shared content digest must invalidate
    // target's heading harvest so `[[guides/target#about-alpha]]` fails loud.
    try writeTreeFile(io, work, "content/guides/ref.md",
        \\---
        \\title: Beta
        \\parent: index
        \\---
        \\
        \\# Beta
        \\
    );
    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    }));

    // Point index at the updated heading id and compare byte-for-byte with a clean build.
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\See [[guides/target#about-beta]] and [[guides/target#renamed-heading]].
        \\
    );
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist_clean,
        .layout_path = layout_path,
        .quiet = true,
    });

    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    var clean_dir = try cwd.openDir(io, dist_clean, .{});
    defer clean_dir.close(io);
    for ([_][]const u8{ "index.html", "guides/target.html", "guides/ref.html" }) |rel| {
        const got = try readAllFile(io, dist_dir, rel, gpa);
        defer gpa.free(got);
        const want = try readAllFile(io, clean_dir, rel, gpa);
        defer gpa.free(want);
        try std.testing.expectEqualStrings(want, got);
    }
}

test "Feature 9 incremental: layout, theme, and unrelated nav-title edits reuse verified heading harvest cache (#1216)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-no-overinval", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "theme/layouts/main.html", "<html><body>{{nav}}{{content}}{{footer}}</body></html>");
    try writeTreeFile(io, work, "theme/footer.html", "<footer>v1</footer>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\See [[guides/target#section-one]].
        \\
    );
    try writeTreeFile(io, work, "content/guides/target.md",
        \\---
        \\title: Target
        \\parent: index
        \\---
        \\
        \\## Section One
        \\
        \\Target body.
        \\
    );
    try writeTreeFile(io, work, "content/guides/unrelated.md",
        \\---
        \\title: Unrelated One
        \\parent: index
        \\---
        \\
        \\# Unrelated
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/theme/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const dist_clean = try std.fmt.allocPrint(gpa, "{s}/dist-clean", .{work});
    defer gpa.free(dist_clean);
    const harvest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/heading-harvest.json", .{dist});
    defer gpa.free(harvest_path);

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });

    // Inject a harmless sentinel id into guides/target's cached ids array and
    // recompute its v3 ids_digest, producing an internally consistent cache entry. A cache
    // hit preserves the sentinel in the rewritten harvest file; a cache miss
    // re-harvests from Oliver and drops it.
    const initial_harvest = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(initial_harvest);
    const parsed_harvest = try std.json.parseFromSlice(compile_heading.ParsedHeadingHarvest, gpa, initial_harvest, .{ .ignore_unknown_fields = true });
    defer parsed_harvest.deinit();
    var target_harvest_key: ?[]const u8 = null;
    var target_ids_digest: ?[]const u8 = null;
    for (parsed_harvest.value.entries) |entry| {
        if (std.mem.eql(u8, entry.entity_id, "guides/target")) {
            target_harvest_key = entry.harvest_key;
            target_ids_digest = entry.ids_digest;
        }
    }
    const harvest_key = target_harvest_key orelse return error.TestUnexpectedResult;
    const old_ids_digest = target_ids_digest orelse return error.TestUnexpectedResult;
    const sentinel_ids = [_][]const u8{ "section-one", "cached-proof" };
    const sentinel_digest = cache.hexDigest(cache.computeHeadingHarvestIdsDigest("guides/target", harvest_key, &sentinel_ids));
    const needle = "\"ids\": [\"section-one\"]";
    const sentinel_replacement = "\"ids\": [\"section-one\", \"cached-proof\"]";
    const with_sentinel_ids = try std.mem.replaceOwned(u8, gpa, initial_harvest, needle, sentinel_replacement);
    defer gpa.free(with_sentinel_ids);
    const seeded_harvest = try std.mem.replaceOwned(u8, gpa, with_sentinel_ids, old_ids_digest, &sentinel_digest);
    defer gpa.free(seeded_harvest);
    try std.testing.expect(std.mem.indexOf(u8, seeded_harvest, "cached-proof") != null);
    try writeTreeFile(io, work, "dist/.boris-cache/heading-harvest.json", seeded_harvest);

    // 1. Layout edit dirties all pages, but must reuse the verified heading-harvest cache.
    try writeTreeFile(io, work, "theme/layouts/main.html", "<html><body class=\"v2\">{{nav}}{{content}}{{footer}}</body></html>");
    const stats_layout = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 3), stats_layout.pages_written);
    {
        const after_layout = try readFileAlloc(io, cwd, harvest_path, gpa);
        defer gpa.free(after_layout);
        try std.testing.expect(std.mem.indexOf(u8, after_layout, "cached-proof") != null);
    }

    // 2. Theme footer edit dirties all pages, but must reuse heading harvest.
    try writeTreeFile(io, work, "theme/footer.html", "<footer>v2</footer>");
    const stats_footer = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 3), stats_footer.pages_written);
    {
        const after_footer = try readFileAlloc(io, cwd, harvest_path, gpa);
        defer gpa.free(after_footer);
        try std.testing.expect(std.mem.indexOf(u8, after_footer, "cached-proof") != null);
    }

    // 3. Unrelated page title edit changes site_nav_digest for {{nav}} and dirties
    // all pages, yet must STILL reuse guides/target's verified heading-harvest entry.
    try writeTreeFile(io, work, "content/guides/unrelated.md",
        \\---
        \\title: Unrelated Two
        \\parent: index
        \\---
        \\
        \\# Unrelated
        \\
    );
    const stats_nav = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 3), stats_nav.pages_written);
    {
        const after_nav = try readFileAlloc(io, cwd, harvest_path, gpa);
        defer gpa.free(after_nav);
        try std.testing.expect(std.mem.indexOf(u8, after_nav, "cached-proof") != null);
    }

    // Rendered HTML matches a clean full build byte-for-byte.
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist_clean,
        .layout_path = layout_path,
        .quiet = true,
    });
    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    var clean_dir = try cwd.openDir(io, dist_clean, .{});
    defer clean_dir.close(io);
    for ([_][]const u8{ "index.html", "guides/target.html", "guides/unrelated.html" }) |rel| {
        const got = try readAllFile(io, dist_dir, rel, gpa);
        defer gpa.free(got);
        const want = try readAllFile(io, clean_dir, rel, gpa);
        defer gpa.free(want);
        try std.testing.expectEqualStrings(want, got);
    }

    // 4. Control check: editing guides/target.md itself MUST miss harvest cache
    // and evict the sentinel, even though the heading text did not change.
    try writeTreeFile(io, work, "content/guides/target.md",
        \\---
        \\title: Target
        \\parent: index
        \\---
        \\
        \\## Section One
        \\
        \\Target body edited.
        \\
    );
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    const after_source = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(after_source);
    try std.testing.expect(std.mem.indexOf(u8, after_source, "cached-proof") == null);
    try std.testing.expect(std.mem.indexOf(u8, after_source, "section-one") != null);
}

test "Feature 9 incremental: damaged heading harvest ids cannot invert fragment validation (#1257)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    const suppressed = diag.text_suppressed.load(.unordered);
    diag.text_suppressed.store(true, .unordered);
    defer diag.text_suppressed.store(suppressed, .unordered);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-damaged-harvest", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/a.md", "[[b#a]]\n");
    try writeTreeFile(io, work, "content/b.md", "## A\n");

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const harvest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/heading-harvest.json", .{dist});
    defer gpa.free(harvest_path);

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });

    const needle_ids = "\"ids\": [\"a\"]";
    const damaged_ids = "\"ids\": [\"c\"]";

    // Damage only the cached id sequence. The unchanged valid link must still
    // succeed: the integrity mismatch reharvests b.md instead of trusting "c".
    const initial_harvest = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(initial_harvest);
    try std.testing.expect(std.mem.indexOf(u8, initial_harvest, needle_ids) != null);
    const damaged_valid = try std.mem.replaceOwned(u8, gpa, initial_harvest, needle_ids, damaged_ids);
    defer gpa.free(damaged_valid);
    try writeTreeFile(io, work, "dist/.boris-cache/heading-harvest.json", damaged_valid);

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    var dist_dir = try cwd.openDir(io, dist, .{});
    defer dist_dir.close(io);
    const valid_html = try readAllFile(io, dist_dir, "a.html", gpa);
    defer gpa.free(valid_html);
    try std.testing.expect(std.mem.indexOf(u8, valid_html, "href=\"b.html#a\"") != null);

    // Damage the repaired cache again, now with the source pointing at the
    // cached-but-unrendered id. Validation must still reharvest and reject.
    try writeTreeFile(io, work, "content/a.md", "[[b#c]]\n");
    const repaired_harvest = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(repaired_harvest);
    try std.testing.expect(std.mem.indexOf(u8, repaired_harvest, needle_ids) != null);
    const damaged_invalid = try std.mem.replaceOwned(u8, gpa, repaired_harvest, needle_ids, damaged_ids);
    defer gpa.free(damaged_invalid);
    try writeTreeFile(io, work, "dist/.boris-cache/heading-harvest.json", damaged_invalid);

    var collector = diag.Collector.init(gpa, io);
    defer collector.deinit();
    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
        .diagnostics = &collector,
    }));
    try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
    const d = collector.list.items[0];
    try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, d.code);
    try std.testing.expectEqualStrings("a.md", d.source_path);
    try std.testing.expectEqual(@as(?u32, 1), d.line);
    try std.testing.expectEqual(@as(?u32, 1), d.column);
    try std.testing.expectEqualStrings("b#c", d.id);

    const preserved_html = try readAllFile(io, dist_dir, "a.html", gpa);
    defer gpa.free(preserved_html);
    try std.testing.expect(std.mem.indexOf(u8, preserved_html, "href=\"b.html#a\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, preserved_html, "href=\"b.html#c\"") == null);
}

test "Feature 9 incremental: heading harvest adapter identity invalidates across Markdown, Textile, and Cooklang (#1216)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-adapter-harvest", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    // 1. End-to-end Textile incremental build: verifies Textile pages build
    // cleanly, persist current fingerprints incorporating textile.adapter_identity,
    // and reuse cache on no-op incremental rebuild.
    const textile_src =
        \\---
        \\title: Target
        \\---
        \\
        \\h2. Section One
        \\
        \\Textile target body.
        \\
    ;
    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content-textile/index.textile", textile_src);

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const textile_content = try std.fmt.allocPrint(gpa, "{s}/content-textile", .{work});
    defer gpa.free(textile_content);
    const textile_dist = try std.fmt.allocPrint(gpa, "{s}/dist-textile", .{work});
    defer gpa.free(textile_dist);

    const cold = try compileHtmlSite(io, gpa, .{
        .content_root = textile_content,
        .dist_dir = textile_dist,
        .layout_path = layout_path,
        .input_format = .textile,
        .incremental = true,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 1), cold.pages_written);
    const warm = try compileHtmlSite(io, gpa, .{
        .content_root = textile_content,
        .dist_dir = textile_dist,
        .layout_path = layout_path,
        .input_format = .textile,
        .incremental = true,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 0), warm.pages_written);

    // 2. Directly exercise buildSiteHeadingIndex with Textile and Cooklang
    // adapters: a v3 prior harvest keyed by Markdown's empty adapter identity
    // must miss under Textile/Cooklang and re-harvest real adapted headings,
    // whereas a matching adapter digest hits cache.
    var textile_dir = try cwd.openDir(io, textile_content, .{});
    defer textile_dir.close(io);

    const pages = [_]page_mod.DurablePage{.{
        .entity_id = "index",
        .source_path = "index.textile",
        .output_path = "index.html",
        .title = "Target",
        .body_offset = 0,
    }};
    const nodes = [_]graph_mod.Node{.{
        .id = "index",
        .source_path = "index.textile",
        .title = "Target",
        .role = .trunk,
        .index = 0,
    }};
    const source_bytes = [_][]const u8{textile_src};
    var inc_bytes = [_][][]u8{&.{}};
    var inc_paths = [_][][]u8{&.{}};

    var hits_list: std.ArrayList(wikilink.IdLoc) = .empty;
    defer hits_list.deinit(gpa);
    try hits_list.append(gpa, .{ .id = "index", .line = 1, .column = 1, .locus = "caller.md", .fragment = "section-one" });
    const hits_per_page = [_]std.ArrayList(wikilink.IdLoc){hits_list};

    const md_digest = cache.computePageContentDigest("index", textile_src, &.{}, "", "");
    const textile_digest = cache.computePageContentDigest("index", textile_src, &.{}, "", textile.adapter_identity);
    try std.testing.expect(!std.mem.eql(u8, &md_digest, &textile_digest));
    const doclink_material = "boris-doclink-resolution-v1";
    const doclink_digest = cache.computeDoclinkResolutionDigestCounted(doclink_material, null);
    const md_key = cache.composeHeadingHarvestKey(md_digest, doclink_digest);
    const textile_key = cache.composeHeadingHarvestKey(textile_digest, doclink_digest);
    try std.testing.expect(!std.mem.eql(u8, &md_key, &textile_key));

    const md_key_hex = cache.hexHeadingHarvestKey(md_key);
    const stale_ids = [_][]const u8{"stale-markdown-only"};
    const stale_ids_digest = cache.hexDigest(cache.computeHeadingHarvestIdsDigest("index", &md_key_hex, &stale_ids));
    var wrong_entries = [_]compile_heading.ParsedHeadingHarvestEntry{.{
        .entity_id = "index",
        .harvest_key = &md_key_hex,
        .ids_digest = &stale_ids_digest,
        .ids = &stale_ids,
    }};
    const wrong_prior: compile_heading.ParsedHeadingHarvest = .{
        .format = HEADING_HARVEST_FORMAT,
        .entries = &wrong_entries,
    };

    const textile_harvest_keys = [_]cache.HeadingHarvestKey{textile_key};
    var rec_miss = timings.Recorder.init(io);
    const built_miss = try compile_heading.buildSiteHeadingIndex(
        io,
        gpa,
        textile_dir,
        &pages,
        &nodes,
        &source_bytes,
        &inc_bytes,
        &inc_paths,
        .textile,
        &wrong_prior,
        &textile_harvest_keys,
        &hits_per_page,
        &rec_miss,
        null,
        null,
    );
    var idx_miss = built_miss[0];
    defer idx_miss.deinit(gpa);
    var snap_miss = built_miss[1];
    defer snap_miss.deinit();

    // Mismatched adapter key missed cache and harvested real Textile heading.
    try std.testing.expectEqual(@as(u64, 0), rec_miss.counters[@backingInt(timings.Counter.fast_path_hits)]);
    try std.testing.expect(idx_miss.has("index", "section-one"));
    try std.testing.expect(!idx_miss.has("index", "stale-markdown-only"));

    // Matching Textile adapter digest hits cache (fast_path_hits == 1).
    const textile_key_hex = cache.hexHeadingHarvestKey(textile_key);
    const good_ids = [_][]const u8{"section-one"};
    const good_ids_digest = cache.hexDigest(cache.computeHeadingHarvestIdsDigest("index", &textile_key_hex, &good_ids));
    var good_entries = [_]compile_heading.ParsedHeadingHarvestEntry{.{
        .entity_id = "index",
        .harvest_key = &textile_key_hex,
        .ids_digest = &good_ids_digest,
        .ids = &good_ids,
    }};
    const good_prior: compile_heading.ParsedHeadingHarvest = .{
        .format = HEADING_HARVEST_FORMAT,
        .entries = &good_entries,
    };
    var rec_hit = timings.Recorder.init(io);
    const built_hit = try compile_heading.buildSiteHeadingIndex(
        io,
        gpa,
        textile_dir,
        &pages,
        &nodes,
        &source_bytes,
        &inc_bytes,
        &inc_paths,
        .textile,
        &good_prior,
        &textile_harvest_keys,
        &hits_per_page,
        &rec_hit,
        null,
        null,
    );
    var idx_hit = built_hit[0];
    defer idx_hit.deinit(gpa);
    var snap_hit = built_hit[1];
    defer snap_hit.deinit();
    try std.testing.expectEqual(@as(u64, 1), rec_hit.counters[@backingInt(timings.Counter.fast_path_hits)]);
    try std.testing.expect(idx_hit.has("index", "section-one"));

    // The same input key must not redeem damaged cached ids: a mismatched
    // ids_digest is a fail-safe miss and reharvests the real Oliver ids.
    const damaged_ids = [_][]const u8{"stale-cache-only"};
    var damaged_entries = [_]compile_heading.ParsedHeadingHarvestEntry{.{
        .entity_id = "index",
        .harvest_key = &textile_key_hex,
        .ids_digest = &good_ids_digest,
        .ids = &damaged_ids,
    }};
    const damaged_prior: compile_heading.ParsedHeadingHarvest = .{
        .format = HEADING_HARVEST_FORMAT,
        .entries = &damaged_entries,
    };
    var rec_damaged = timings.Recorder.init(io);
    const built_damaged = try compile_heading.buildSiteHeadingIndex(
        io,
        gpa,
        textile_dir,
        &pages,
        &nodes,
        &source_bytes,
        &inc_bytes,
        &inc_paths,
        .textile,
        &damaged_prior,
        &textile_harvest_keys,
        &hits_per_page,
        &rec_damaged,
        null,
        null,
    );
    var idx_damaged = built_damaged[0];
    defer idx_damaged.deinit(gpa);
    var snap_damaged = built_damaged[1];
    defer snap_damaged.deinit();
    try std.testing.expectEqual(@as(u64, 0), rec_damaged.counters[@backingInt(timings.Counter.fast_path_hits)]);
    try std.testing.expect(idx_damaged.has("index", "section-one"));
    try std.testing.expect(!idx_damaged.has("index", "stale-cache-only"));

    // Cooklang adapter produces a third distinct harvest key for the same bytes.
    const cook_digest = cache.computePageContentDigest("index", textile_src, &.{}, "", cooklang_seam.adapter_identity);
    const cook_key = cache.composeHeadingHarvestKey(cook_digest, doclink_digest);
    try std.testing.expect(!std.mem.eql(u8, &cook_key, &md_key));
    try std.testing.expect(!std.mem.eql(u8, &cook_key, &textile_key));
}

test "Feature 9 incremental: explicit cache migration invalidates legacy heading harvest and v5 manifest once (#1216)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-cache-migration", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\
        \\See [[guides/target#section-one]].
        \\
    );
    try writeTreeFile(io, work, "content/guides/target.md",
        \\---
        \\title: Target
        \\parent: index
        \\---
        \\
        \\## Section One
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const harvest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/heading-harvest.json", .{dist});
    defer gpa.free(harvest_path);
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/.boris-cache/manifest.json", .{dist});
    defer gpa.free(manifest_path);

    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    const v3_harvest = try readFileAlloc(io, cwd, harvest_path, gpa);
    defer gpa.free(v3_harvest);
    const current_manifest = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(current_manifest);
    try std.testing.expect(std.mem.indexOf(u8, v3_harvest, HEADING_HARVEST_FORMAT) != null);
    try std.testing.expect(std.mem.indexOf(u8, current_manifest, cache.CACHE_FORMAT_VERSION) != null);

    // 1. Legacy v1/v2 heading-harvest caches (even with bogus stale ids) are
    // ignored and cleanly migrated once to v3; the subsequent build reuses v3.
    const v1_harvest =
        \\{
        \\  "format": "boris-heading-harvest-v1",
        \\  "entries": [
        \\    {
        \\      "entity_id": "guides/target",
        \\      "harvest_key": "0000000000000000000000000000000000000000000000000000000000000000",
        \\      "ids": ["stale-legacy-only"]
        \\    }
        \\  ]
        \\}
        \\
    ;
    for ([_][]const u8{ "boris-heading-harvest-v1", "boris-heading-harvest-v2" }) |legacy_format| {
        const legacy_harvest = try std.mem.replaceOwned(u8, gpa, v1_harvest, "boris-heading-harvest-v1", legacy_format);
        defer gpa.free(legacy_harvest);
        try writeTreeFile(io, work, "dist/.boris-cache/heading-harvest.json", legacy_harvest);
        _ = try compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
        });
        const migrated_harvest = try readFileAlloc(io, cwd, harvest_path, gpa);
        defer gpa.free(migrated_harvest);
        try std.testing.expectEqualStrings(v3_harvest, migrated_harvest);
    }

    // 2. Legacy v5 page manifest triggers one-time cold rebuild and rewrites
    // the current format; the subsequent incremental build writes 0 pages.
    const current_pos = std.mem.indexOf(u8, current_manifest, cache.CACHE_FORMAT_VERSION) orelse return error.TestUnexpectedResult;
    const prior_manifest = try std.fmt.allocPrint(gpa, "{s}boris-cache-v5-constant-digests{s}", .{
        current_manifest[0..current_pos],
        current_manifest[current_pos + cache.CACHE_FORMAT_VERSION.len ..],
    });
    defer gpa.free(prior_manifest);
    try writeTreeFile(io, work, "dist/.boris-cache/manifest.json", prior_manifest);

    const rebuilt = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 2), rebuilt.pages_written);
    const migrated_manifest = try readFileAlloc(io, cwd, manifest_path, gpa);
    defer gpa.free(migrated_manifest);
    try std.testing.expectEqualStrings(current_manifest, migrated_manifest);

    const noop = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .incremental = true,
        .quiet = true,
    });
    try std.testing.expectEqual(@as(usize, 0), noop.pages_written);
}

test "Feature 9 HTML: deferred fragment diagnostics preserve frontmatter line numbers and page ordering (#1216)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-diag-order", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    // Page 0 (lexicographically first): 4 lines of frontmatter + blank + heading + blank + broken fragment on line 8.
    try writeTreeFile(io, work, "content/a.md",
        \\---
        \\title: A
        \\status: published
        \\---
        \\
        \\# A
        \\
        \\Broken: [[guides/target#missing-heading]].
        \\
    );
    // Page 1: broken content-local asset. Page 0's fragment failure must still win.
    try writeTreeFile(io, work, "content/b.md",
        \\---
        \\title: B
        \\---
        \\
        \\![missing](b.assets/nope.png)
        \\
    );
    try writeTreeFile(io, work, "content/guides/target.md",
        \\---
        \\title: Target
        \\---
        \\
        \\## Real Heading
        \\
    );

    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    var collector = diag.Collector.init(gpa, io);
    defer collector.deinit();
    try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = dist,
        .layout_path = layout_path,
        .quiet = true,
        .diagnostics = &collector,
    }));
    const diags = collector.list.items;
    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, diags[0].code);
    try std.testing.expectEqualStrings("a.md", diags[0].source_path);
    try std.testing.expectEqual(@as(?u32, 8), diags[0].line);
    try std.testing.expectEqualStrings("guides/target#missing-heading", diags[0].id);
}

test "Feature 9 HTML: deferred fragment diagnostics use include locus line_base instead of parent frontmatter" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    const suppressed = diag.text_suppressed.load(.unordered);
    diag.text_suppressed.store(true, .unordered);
    defer diag.text_suppressed.store(suppressed, .unordered);

    const target_src =
        \\---
        \\title: Target
        \\---
        \\
        \\## Real Heading
        \\
    ;
    const parent_src =
        \\---
        \\title: Home
        \\status: published
        \\tags: [docs]
        \\---
        \\# Home
        \\
        \\Valid parent link: [[guides/target#real-heading]].
        \\
        \\{{include includes/frag.md}}
        \\
    ;

    // 1. Parent has 5-line frontmatter; include has NO frontmatter.
    //    Bad fragment is physically line 2, column 5 of includes/frag.md (not 2 + 5 = 7).
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-inc-no-fm-line", .{tmp.sub_path});
        defer gpa.free(work);
        try cwd.createDirPath(io, work);

        try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
        try writeTreeFile(io, work, "content/guides/target.md", target_src);
        try writeTreeFile(io, work, "content/index.md", parent_src);
        try writeTreeFile(io, work, "content/includes/frag.md",
            \\First line of include.
            \\See [[guides/target#missing]].
            \\
        );

        const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
        defer gpa.free(layout_path);
        const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
        defer gpa.free(content);
        const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
        defer gpa.free(dist);

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        var rec = timings.Recorder.init(io);
        try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .quiet = true,
            .diagnostics = &collector,
            .timings = &rec,
        }));
        try std.testing.expectEqual(@as(u64, 2), rec.counters[@backingInt(timings.Counter.page_reads)]);
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, d.code);
        try std.testing.expectEqualStrings("includes/frag.md", d.source_path);
        try std.testing.expectEqual(@as(?u32, 2), d.line);
        try std.testing.expectEqual(@as(?u32, 5), d.column);
        try std.testing.expectEqualStrings("guides/target#missing", d.id);
    }

    // 2. Parent has 5-line frontmatter; include has its own 3-line frontmatter.
    //    Bad fragment is physically line 5, column 5 of includes/frag.md (not 2 + 5 = 7).
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-inc-own-fm-line", .{tmp.sub_path});
        defer gpa.free(work);
        try cwd.createDirPath(io, work);

        try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
        try writeTreeFile(io, work, "content/guides/target.md", target_src);
        try writeTreeFile(io, work, "content/index.md", parent_src);
        try writeTreeFile(io, work, "content/includes/frag.md",
            \\---
            \\title: Fragment
            \\---
            \\First body line.
            \\See [[guides/target#missing]].
            \\
        );

        const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
        defer gpa.free(layout_path);
        const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
        defer gpa.free(content);
        const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
        defer gpa.free(dist);

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .quiet = true,
            .diagnostics = &collector,
        }));
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, d.code);
        try std.testing.expectEqualStrings("includes/frag.md", d.source_path);
        try std.testing.expectEqual(@as(?u32, 5), d.line);
        try std.testing.expectEqual(@as(?u32, 5), d.column);
        try std.testing.expectEqualStrings("guides/target#missing", d.id);
    }

    // 3. Transitive nested include: parent (5-line FM) -> outer (3-line FM) -> inner (NO FM).
    //    Bad fragment on line 2, column 5 of includes/inner.md must report includes/inner.md:2:5.
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-inc-nested-line", .{tmp.sub_path});
        defer gpa.free(work);
        try cwd.createDirPath(io, work);

        try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
        try writeTreeFile(io, work, "content/guides/target.md", target_src);
        try writeTreeFile(io, work, "content/index.md", parent_src);
        try writeTreeFile(io, work, "content/includes/frag.md",
            \\---
            \\title: Outer
            \\---
            \\Outer intro.
            \\{{include includes/inner.md}}
            \\
        );
        try writeTreeFile(io, work, "content/includes/inner.md",
            \\Inner intro.
            \\See [[guides/target#missing]].
            \\
        );

        const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
        defer gpa.free(layout_path);
        const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
        defer gpa.free(content);
        const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
        defer gpa.free(dist);

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .quiet = true,
            .diagnostics = &collector,
        }));
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, d.code);
        try std.testing.expectEqualStrings("includes/inner.md", d.source_path);
        try std.testing.expectEqual(@as(?u32, 2), d.line);
        try std.testing.expectEqual(@as(?u32, 5), d.column);
        try std.testing.expectEqualStrings("guides/target#missing", d.id);
    }

    // 4. Ordering & parent shift preserved when both parent and include have bad fragments:
    //    parent hit (5-line FM + body line 3 = line 8) still wins before include hit.
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f9-parent-before-inc-line", .{tmp.sub_path});
        defer gpa.free(work);
        try cwd.createDirPath(io, work);

        try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
        try writeTreeFile(io, work, "content/guides/target.md", target_src);
        try writeTreeFile(io, work, "content/index.md",
            \\---
            \\title: Home
            \\status: published
            \\tags: [docs]
            \\---
            \\# Home
            \\
            \\Broken parent: [[guides/target#parent-missing]].
            \\
            \\{{include includes/frag.md}}
            \\
        );
        try writeTreeFile(io, work, "content/includes/frag.md",
            \\First line of include.
            \\See [[guides/target#include-missing]].
            \\
        );

        const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
        defer gpa.free(layout_path);
        const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
        defer gpa.free(content);
        const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
        defer gpa.free(dist);

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        try std.testing.expectError(error.ReferenceFailed, compileHtmlSite(io, gpa, .{
            .content_root = content,
            .dist_dir = dist,
            .layout_path = layout_path,
            .quiet = true,
            .diagnostics = &collector,
        }));
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, d.code);
        try std.testing.expectEqualStrings("index.md", d.source_path);
        try std.testing.expectEqual(@as(?u32, 8), d.line);
        try std.testing.expectEqual(@as(?u32, 16), d.column);
        try std.testing.expectEqualStrings("guides/target#parent-missing", d.id);
    }
}
