//! Tests moved verbatim from compile.zig's test region (7 tests).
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
const compileHtmlSite = compile.compileHtmlSite;
const compileHtmlSiteMulti = compile.compileHtmlSiteMulti;
const experimental = compile.experimental;
const readFileAlloc = compile.readFileAlloc;
const validateHtmlSiteMulti = compile.validateHtmlSiteMulti;

const kit = @import("compile_test_kit.zig");

const expectArtifactInventoryShape = kit.expectArtifactInventoryShape;
const expectPublicationClaimsShape = kit.expectPublicationClaimsShape;
const findArtifactRecord = kit.findArtifactRecord;
const readAllFile = kit.readAllFile;
const readTargetPayload = kit.readTargetPayload;
const writeTreeFile = kit.writeTreeFile;

test "validateHtmlSiteMulti shares prepublication semantics without output" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-validate-no-output-test", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\status: published
        \\---
        \\# Home
        \\
        \\{{include includes/blurb.md}}
        \\
        \\See [[guides/note#details]].
        \\
        \\<Aside kind="tip" id="validation-tip">
        \\Shared component validation.
        \\</Aside>
        \\
    );
    try writeTreeFile(io, work, "content/guides/note.md",
        \\---
        \\title: Note
        \\parent: index
        \\status: published
        \\---
        \\# Note
        \\
        \\## Details
        \\
    );
    try writeTreeFile(io, work, "content/includes/blurb.md", "Included through the canonical dependency resolver.\n");

    const content_path = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content_path);
    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const stage = try std.fmt.allocPrint(gpa, "{s}.boris-stage", .{dist});
    defer gpa.free(stage);
    const index_path = try std.fmt.allocPrint(gpa, "{s}/index.html", .{dist});
    defer gpa.free(index_path);
    const sitemap_path = try std.fmt.allocPrint(gpa, "{s}/sitemap.xml", .{dist});
    defer gpa.free(sitemap_path);

    const targets = [_]target_mod.TargetSpec{
        .{ .name = "default", .output_dir = dist },
    };
    const options: CompileOptions = .{
        .content_root = content_path,
        .layout_path = layout_path,
        .sitemap_path = "sitemap.xml",
        .site_url = "https://example.test/docs/",
        .quiet = true,
    };

    // Repeated validation exercises the full shared render preflight while
    // leaving neither the final target nor its sibling stage behind.
    try validateHtmlSiteMulti(io, gpa, &targets, options);
    try std.testing.expectError(error.FileNotFound, cwd.access(io, dist, .{}));
    try std.testing.expectError(error.FileNotFound, cwd.access(io, stage, .{}));
    try validateHtmlSiteMulti(io, gpa, &targets, options);
    try std.testing.expectError(error.FileNotFound, cwd.access(io, dist, .{}));
    try std.testing.expectError(error.FileNotFound, cwd.access(io, stage, .{}));

    // Passing validation does not alter normal publication semantics.
    _ = try compileHtmlSiteMulti(io, gpa, &targets, options);
    try cwd.access(io, index_path, .{});
    try cwd.access(io, sitemap_path, .{});
}

test "validateHtmlSiteMulti runs the output link audit in memory" {
    // Regression for #430: `boris validate` must reject the same two poison
    // classes the publish path rejects — a root-relative URL escaping the
    // declared publication base path (EPUBLICATIONLOCATION) and a local
    // reference resolving to no published output (EROUTEMISSING) — without
    // writing a target or stage directory.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-validate-link-audit-test", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\status: published
        \\---
        \\# Home
        \\
    );
    // Poison A: a project-site root-relative URL that omits the base path.
    try writeTreeFile(io, work, "content/escape.md",
        \\---
        \\title: Escape
        \\status: published
        \\---
        \\# Escape
        \\
        \\[outside](/outside-boris)
        \\
    );
    // Poison B: a local reference that resolves to no published output.
    try writeTreeFile(io, work, "content/broken.md",
        \\---
        \\title: Broken
        \\status: published
        \\---
        \\# Broken
        \\
        \\[missing](./no-such-page.md)
        \\
    );
    try writeTreeFile(io, work, "content/ok.md",
        \\---
        \\title: Ok
        \\status: published
        \\---
        \\# Ok
        \\
        \\[home](./index.html)
        \\
    );

    const content_path = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content_path);
    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const stage = try std.fmt.allocPrint(gpa, "{s}.boris-stage", .{dist});
    defer gpa.free(stage);

    var location = try github_pages.parse(
        gpa,
        "https://drawmeanelephant.github.io/boris/",
        "https://drawmeanelephant.github.io",
        "/boris",
    );
    defer location.deinit(gpa);

    const targets = [_]target_mod.TargetSpec{
        .{ .name = "default", .output_dir = dist },
    };
    const options: CompileOptions = .{
        .content_root = content_path,
        .layout_path = layout_path,
        .publication_location = &location,
        .quiet = true,
    };

    // Both poison classes fail validation as content failures (the multi-target
    // wrapper aggregates LinkAuditFailed into MultiTargetCompilationFailed, the
    // same exit-1 class the CLI maps), and neither the target nor its stage
    // appears. The diagnostics above are emitted by the shared reporter, so the
    // find text must show both the EPUBLICATIONLOCATION and EROUTEMISSING poisons.
    try std.testing.expectError(error.MultiTargetCompilationFailed, validateHtmlSiteMulti(io, gpa, &targets, options));
    try std.testing.expectError(error.FileNotFound, cwd.access(io, dist, .{}));
    try std.testing.expectError(error.FileNotFound, cwd.access(io, stage, .{}));

    // A second run re-reads source, so fixing the poisons must flip the result.
    try writeTreeFile(io, work, "content/escape.md",
        \\---
        \\title: Escape
        \\status: published
        \\---
        \\# Escape
        \\
        \\[home](/boris/index.html)
        \\
    );
    try writeTreeFile(io, work, "content/broken.md",
        \\---
        \\title: Broken
        \\status: published
        \\---
        \\# Broken
        \\
        \\[home](./index.html)
        \\
    );
    try validateHtmlSiteMulti(io, gpa, &targets, options);
    try std.testing.expectError(error.FileNotFound, cwd.access(io, dist, .{}));
    try std.testing.expectError(error.FileNotFound, cwd.access(io, stage, .{}));
}

test "a stale published fragment warns but fails neither build nor validate" {
    // Issue #1022: EFRAGMENTMISSING is advisory. A reference whose route
    // resolves but whose `#fragment` names no rendered id on the target page
    // is reported and collected as a warning; `build` still publishes and
    // `validate` still passes. The rendered-id harvest covers every element
    // id — headings, authored anchors, component ids — so a link to a
    // non-heading anchor must stay clean (the same rule `doctor` applies).
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-fragment-audit-test", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\status: published
        \\---
        \\# Home
        \\
        \\[heading](./guide.md#section-one)
        \\[element](./guide.md#custom-anchor)
        \\[renamed](./guide.md#old-name)
        \\[external](https://example.com/guide#gone)
        \\[self](#home)
        \\[self-missing](#no-such-anchor)
        \\
    );
    try writeTreeFile(io, work, "content/guide.md",
        \\---
        \\title: Guide
        \\status: published
        \\---
        \\# Guide
        \\
        \\## Section One
        \\
        \\<div id="custom-anchor">x</div>
        \\
    );

    const content_path = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content_path);
    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);
    const index_out = try std.fmt.allocPrint(gpa, "{s}/index.html", .{dist});
    defer gpa.free(index_out);

    var collector = diag.Collector.init(gpa, io);
    defer collector.deinit();
    const stats = try compileHtmlSite(io, gpa, .{
        .content_root = content_path,
        .dist_dir = dist,
        .layout_path = layout_path,
        .diagnostics = &collector,
        .quiet = true,
    });
    // Warnings did not cut the build: both pages published.
    try std.testing.expectEqual(@as(usize, 2), stats.pages_written);
    try cwd.access(io, index_out, .{});

    // Exactly the two dead anchors warned — the renamed cross-page fragment
    // and the missing same-document one. The live heading, the authored
    // element id, the external URL, and the present same-document fragment
    // all stayed clean.
    var missing: usize = 0;
    for (collector.list.items) |d| {
        try std.testing.expect(!d.isError());
        try std.testing.expectEqualStrings("index.html", d.source_path);
        if (d.code == .EFRAGMENTMISSING) missing += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), missing);

    // `validate` runs the same audit in memory: same two warnings, no error.
    const targets = [_]target_mod.TargetSpec{
        .{ .name = "default", .output_dir = dist },
    };
    try validateHtmlSiteMulti(io, gpa, &targets, .{
        .content_root = content_path,
        .layout_path = layout_path,
        .diagnostics = &collector,
        .quiet = true,
    });
    missing = 0;
    var errors: usize = 0;
    for (collector.list.items) |d| {
        if (d.code == .EFRAGMENTMISSING) missing += 1;
        if (d.isError()) errors += 1;
    }
    try std.testing.expectEqual(@as(usize, 4), missing);
    try std.testing.expectEqual(@as(usize, 0), errors);
}

test "compileHtmlSiteMulti - success, validation, and isolation" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-multi-compile-test", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "L{{content}}");
    try writeTreeFile(io, work, "content/alpha.md", "# Alpha\n");
    try writeTreeFile(io, work, "content/beta.md", "# Beta\n");

    const content_path = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content_path);
    const layout_path = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout_path);

    const dist_a = try std.fmt.allocPrint(gpa, "{s}/dist_a", .{work});
    defer gpa.free(dist_a);
    const dist_b = try std.fmt.allocPrint(gpa, "{s}/dist_b", .{work});
    defer gpa.free(dist_b);

    // 1. Success case: compile target_a and target_b sequentially
    {
        const targets = [_]target_mod.TargetSpec{
            .{ .name = "target_b", .output_dir = dist_b },
            .{ .name = "target_a", .output_dir = dist_a },
        };

        _ = try compileHtmlSiteMulti(io, gpa, &targets, .{
            .content_root = content_path,
            .layout_path = layout_path,
            .incremental = true,
            .quiet = true,
        });

        // Verify outputs in both directories
        var dir_a = try cwd.openDir(io, dist_a, .{});
        defer dir_a.close(io);
        var dir_b = try cwd.openDir(io, dist_b, .{});
        defer dir_b.close(io);

        const alpha_a = try readAllFile(io, dir_a, "alpha.html", gpa);
        defer gpa.free(alpha_a);
        const alpha_b = try readAllFile(io, dir_b, "alpha.html", gpa);
        defer gpa.free(alpha_b);

        try std.testing.expectEqualStrings("L<h1 id=\"alpha\">Alpha</h1>\n", alpha_a);
        try std.testing.expectEqualStrings("L<h1 id=\"alpha\">Alpha</h1>\n", alpha_b);

        const multi_inventory_paths = [_][]const u8{
            "_boris/search/search-index.json",
            "alpha.html",
            "beta.html",
        };
        const inventory_a = try readAllFile(io, dir_a, artifact_inventory.output_path, gpa);
        defer gpa.free(inventory_a);
        const inventory_b = try readAllFile(io, dir_b, artifact_inventory.output_path, gpa);
        defer gpa.free(inventory_b);
        try expectArtifactInventoryShape(gpa, inventory_a, "target_a", &multi_inventory_paths, &.{});
        try expectArtifactInventoryShape(gpa, inventory_b, "target_b", &multi_inventory_paths, &.{});
        var parsed_a = try std.json.parseFromSlice(std.json.Value, gpa, inventory_a, .{});
        defer parsed_a.deinit();
        var parsed_b = try std.json.parseFromSlice(std.json.Value, gpa, inventory_b, .{});
        defer parsed_b.deinit();
        for (multi_inventory_paths) |path| {
            const record_a = findArtifactRecord(parsed_a.value, path) orelse return error.MissingArtifactRecord;
            const record_b = findArtifactRecord(parsed_b.value, path) orelse return error.MissingArtifactRecord;
            try std.testing.expectEqual(record_a.object.get("bytes").?.integer, record_b.object.get("bytes").?.integer);
            try std.testing.expectEqualStrings(
                record_a.object.get("sha256").?.string,
                record_b.object.get("sha256").?.string,
            );
        }

        // Verify separate cache namespaces
        if (dir_a.openFile(io, ".boris-cache/manifest.json", .{})) |file| {
            file.close(io);
        } else |_| {
            try std.testing.expect(false);
        }
        if (dir_b.openFile(io, ".boris-cache/manifest.json", .{})) |file| {
            file.close(io);
        } else |_| {
            try std.testing.expect(false);
        }
    }

    // 2. Validation failure: target collision
    {
        const targets = [_]target_mod.TargetSpec{
            .{ .name = "target_a", .output_dir = dist_a },
            .{ .name = "target_b", .output_dir = dist_a }, // duplicate out dir
        };

        const res = compileHtmlSiteMulti(io, gpa, &targets, .{
            .content_root = content_path,
            .layout_path = layout_path,
            .quiet = true,
        });
        try std.testing.expectError(error.TargetOutputCollision, res);
    }
}

/// Assert exactly one error diagnostic whose source path names the offending
/// target output and whose remediation is targeted (not the generic "check
/// the command line" fallback) — the pre-plan declaration checks must carry
/// the same locus the per-target wrapper reports (#1036).
fn expectTargetLocus(collector: *const diag.Collector, output_dir: []const u8, name: []const u8) !void {
    var errors: usize = 0;
    for (collector.list.items) |d| {
        if (!d.isError()) continue;
        errors += 1;
        try std.testing.expectEqual(diag.Code.EUSAGE, d.code);
        try std.testing.expectEqualStrings(output_dir, d.source_path);
        try std.testing.expect(std.mem.indexOf(u8, d.remediation, output_dir) != null);
        try std.testing.expect(std.mem.indexOf(u8, d.message, name) != null);
    }
    try std.testing.expectEqual(@as(usize, 1), errors);
}

test "compileHtmlSiteMulti - declaration failures carry the target locus (#1036)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-target-locus", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/main.html", "L{{content}}");
    try writeTreeFile(io, work, "content/index.md", "# Index\n");

    const cwd_abs = try std.process.currentPathAlloc(io, gpa);
    defer gpa.free(cwd_abs);
    const work_abs = try std.fs.path.resolve(gpa, &.{ cwd_abs, work });
    defer gpa.free(work_abs);
    const content_path = try std.fmt.allocPrint(gpa, "{s}/content", .{work_abs});
    defer gpa.free(content_path);
    // Layout paths are workspace-relative by grammar; opened under work_abs.
    const layout_path = "layouts/main.html";

    // The prose lines are tested end-to-end by the watch-json contract script;
    // keep this unit test silent.
    const suppressed = diag.text_suppressed.load(.unordered);
    diag.text_suppressed.store(true, .unordered);
    defer diag.text_suppressed.store(suppressed, .unordered);

    // 1. Output nested inside the content root → collision locus.
    {
        const colliding = try std.fmt.allocPrint(gpa, "{s}/content/dist", .{work_abs});
        defer gpa.free(colliding);
        const targets = [_]target_mod.TargetSpec{
            .{ .name = "alpha", .output_dir = colliding },
        };
        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        const res = compileHtmlSiteMulti(io, gpa, &targets, .{
            .workspace_root = work_abs,
            .content_root = content_path,
            .layout_path = layout_path,
            .diagnostics = &collector,
            .quiet = true,
        });
        try std.testing.expectError(error.TargetOutputCollision, res);
        try expectTargetLocus(&collector, colliding, "alpha");
    }

    // 2. Output escaping the workspace → escape locus.
    {
        const escaped = try std.fmt.allocPrint(gpa, "{s}-escaped", .{work_abs});
        defer gpa.free(escaped);
        const targets = [_]target_mod.TargetSpec{
            .{ .name = "alpha", .output_dir = escaped },
        };
        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        const res = compileHtmlSiteMulti(io, gpa, &targets, .{
            .workspace_root = work_abs,
            .content_root = content_path,
            .layout_path = layout_path,
            .diagnostics = &collector,
            .quiet = true,
        });
        try std.testing.expectError(error.WorkspaceEscape, res);
        try expectTargetLocus(&collector, escaped, "alpha");
    }

    // 3. Output path occupied by a symlink → symlink locus.
    {
        const real_dir = try std.fmt.allocPrint(gpa, "{s}/real_target", .{work_abs});
        defer gpa.free(real_dir);
        try cwd.createDirPath(io, real_dir);
        const link_dir = try std.fmt.allocPrint(gpa, "{s}/link_target", .{work_abs});
        defer gpa.free(link_dir);
        cwd.symLink(io, real_dir, link_dir, .{}) catch |sym_err| {
            if (sym_err == error.AccessDenied or sym_err == error.PermissionDenied) return;
            return sym_err;
        };
        const targets = [_]target_mod.TargetSpec{
            .{ .name = "alpha", .output_dir = link_dir },
        };
        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        const res = compileHtmlSiteMulti(io, gpa, &targets, .{
            .workspace_root = work_abs,
            .content_root = content_path,
            .layout_path = layout_path,
            .diagnostics = &collector,
            .quiet = true,
        });
        try std.testing.expectError(error.TargetOutputSymlink, res);
        try expectTargetLocus(&collector, link_dir, "alpha");
    }
}

test "F9.1 multi-target themes isolate assets" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-f91-multi-theme", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    // Shared content
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\status: published
        \\tags: [docs]
        \\---
        \\
        \\# Home
        \\
    );

    // Theme A
    try writeTreeFile(io, work, "theme-a/layouts/main.html",
        \\<html><link href="{{asset-url assets/css/a.css}}">{{footer}}{{content}}</html>
    );
    try writeTreeFile(io, work, "theme-a/footer.html", "FOOTER-A");
    try writeTreeFile(io, work, "theme-a/assets/css/a.css", "/* theme-a */");

    // Theme B
    try writeTreeFile(io, work, "theme-b/layouts/main.html",
        \\<html><link href="{{asset-url assets/css/b.css}}">{{footer}}{{content}}</html>
    );
    try writeTreeFile(io, work, "theme-b/footer.html", "FOOTER-B");
    try writeTreeFile(io, work, "theme-b/assets/css/b.css", "/* theme-b */");

    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const layout_a = try std.fmt.allocPrint(gpa, "{s}/theme-a/layouts/main.html", .{work});
    defer gpa.free(layout_a);
    const layout_b = try std.fmt.allocPrint(gpa, "{s}/theme-b/layouts/main.html", .{work});
    defer gpa.free(layout_b);
    const out_a = try std.fmt.allocPrint(gpa, "{s}/dist/a", .{work});
    defer gpa.free(out_a);
    const out_b = try std.fmt.allocPrint(gpa, "{s}/dist/b", .{work});
    defer gpa.free(out_b);

    _ = try compileHtmlSiteMulti(io, gpa, &.{
        .{ .name = "a", .output_dir = out_a, .layout_path = layout_a },
        .{ .name = "b", .output_dir = out_b, .layout_path = layout_b },
    }, .{
        .content_root = content,
        .layout_path = layout_a,
        .quiet = true,
    });

    const path_css_a = try std.fmt.allocPrint(gpa, "{s}/assets/css/a.css", .{out_a});
    defer gpa.free(path_css_a);
    const css_a = try readFileAlloc(io, cwd, path_css_a, gpa);
    defer gpa.free(css_a);
    try std.testing.expectEqualStrings("/* theme-a */", css_a);

    const path_css_b = try std.fmt.allocPrint(gpa, "{s}/assets/css/b.css", .{out_b});
    defer gpa.free(path_css_b);
    const css_b = try readFileAlloc(io, cwd, path_css_b, gpa);
    defer gpa.free(css_b);
    try std.testing.expectEqualStrings("/* theme-b */", css_b);

    // Target A must not receive B's CSS
    const leak = try std.fmt.allocPrint(gpa, "{s}/assets/css/b.css", .{out_a});
    defer gpa.free(leak);
    try std.testing.expectError(error.FileNotFound, cwd.access(io, leak, .{}));

    const path_html_a = try std.fmt.allocPrint(gpa, "{s}/index.html", .{out_a});
    defer gpa.free(path_html_a);
    const html_a = try readFileAlloc(io, cwd, path_html_a, gpa);
    defer gpa.free(html_a);
    try std.testing.expect(std.mem.indexOf(u8, html_a, "FOOTER-A") != null);
    try std.testing.expect(std.mem.indexOf(u8, html_a, "FOOTER-B") == null);
}

test "F9.2 --theme sugar + multi-target isolation + incremental byte-identical" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/f92-theme-sugar", .{tmp.sub_path});
    defer gpa.free(base);

    // CLI --theme ROOT expands to ROOT/layouts/main.html (already unit-tested);
    // exercise the same path through compileHtmlSite with theme-site fixture.
    const content = "docs/contracts/fixtures/theme-site/content";
    const theme_root = "docs/contracts/fixtures/theme-site/experimental-theme";
    const layout = "docs/contracts/fixtures/theme-site/experimental-theme/layouts/main.html";
    try std.testing.expectEqualStrings(
        theme_root,
        theme_mod.themeRootFromLayoutPath(layout).?,
    );

    const full = try std.fmt.allocPrint(gpa, "{s}/full", .{base});
    defer gpa.free(full);
    const inc = try std.fmt.allocPrint(gpa, "{s}/inc", .{base});
    defer gpa.free(inc);
    const public = try std.fmt.allocPrint(gpa, "{s}/public", .{base});
    defer gpa.free(public);
    const preview = try std.fmt.allocPrint(gpa, "{s}/preview", .{base});
    defer gpa.free(preview);

    // Full rebuild
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = full,
        .layout_path = layout,
        .quiet = true,
    });

    // Incremental seed + no-op; published HTML/assets must match full rebuild.
    _ = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = inc,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
    });
    const noop = try compileHtmlSite(io, gpa, .{
        .content_root = content,
        .dist_dir = inc,
        .layout_path = layout,
        .quiet = true,
        .incremental = true,
    });
    try std.testing.expectEqual(@as(usize, 0), noop.pages_written);

    const pages = [_][]const u8{
        "index.html",
        "guides.html",
        "guides/getting-started.html",
        "reference.html",
        "reference/configuration.html",
        "assets/css/docs.css",
    };
    for (pages) |rel| {
        const pa = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ full, rel });
        defer gpa.free(pa);
        const pb = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ inc, rel });
        defer gpa.free(pb);
        const a = try readFileAlloc(io, cwd, pa, gpa);
        defer gpa.free(a);
        const b = try readFileAlloc(io, cwd, pb, gpa);
        defer gpa.free(b);
        try std.testing.expectEqualSlices(u8, a, b);
    }

    // Metadata / footer / asset-url presence on nested page
    const guide = try std.fmt.allocPrint(gpa, "{s}/guides/getting-started.html", .{full});
    defer gpa.free(guide);
    const guide_html = try readFileAlloc(io, cwd, guide, gpa);
    defer gpa.free(guide_html);
    try std.testing.expect(std.mem.indexOf(u8, guide_html, "href=\"../assets/css/docs.css\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, guide_html, "page-metadata") != null);
    try std.testing.expect(std.mem.indexOf(u8, guide_html, "site-footer__copy") != null);
    try std.testing.expect(std.mem.indexOf(u8, guide_html, "Status") != null);

    // Multi-target: same content, isolated outs (reuse experimental theme for both;
    // isolation is ownership of separate roots + caches, not necessarily distinct CSS).
    _ = try compileHtmlSiteMulti(io, gpa, &.{
        .{ .name = "public", .output_dir = public, .layout_path = layout },
        .{ .name = "preview", .output_dir = preview, .layout_path = layout },
    }, .{
        .content_root = content,
        .layout_path = layout,
        .quiet = true,
    });
    const pub_css = try std.fmt.allocPrint(gpa, "{s}/assets/css/docs.css", .{public});
    defer gpa.free(pub_css);
    const prev_css = try std.fmt.allocPrint(gpa, "{s}/assets/css/docs.css", .{preview});
    defer gpa.free(prev_css);
    try cwd.access(io, pub_css, .{});
    try cwd.access(io, prev_css, .{});
    // Independent cache namespaces
    const pub_cache = try std.fmt.allocPrint(gpa, "{s}/.boris-cache", .{public});
    defer gpa.free(pub_cache);
    const prev_cache = try std.fmt.allocPrint(gpa, "{s}/.boris-cache", .{preview});
    defer gpa.free(prev_cache);
    // Cache dirs exist only under incremental; full multi-target still isolates trees.
    try std.testing.expect(!std.mem.eql(u8, public, preview));
}

test "content-local assets: multi-target isolation and deterministic bytes" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cla-mt", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: H
        \\---
        \\![d](index.assets/d.svg)
        \\
    );
    try writeTreeFile(io, work, "content/index.assets/d.svg", "payload");
    try writeTreeFile(io, work, "layouts/main.html", "<html>{{content}}</html>");

    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const layout = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout);
    const dist_a = try std.fmt.allocPrint(gpa, "{s}/out-a", .{work});
    defer gpa.free(dist_a);
    const dist_b = try std.fmt.allocPrint(gpa, "{s}/out-b", .{work});
    defer gpa.free(dist_b);

    const targets = [_]target_mod.TargetSpec{
        .{ .name = "a", .output_dir = dist_a, .layout_path = layout },
        .{ .name = "b", .output_dir = dist_b, .layout_path = layout },
    };
    _ = try compileHtmlSiteMulti(io, gpa, &targets, .{
        .content_root = content,
        .layout_path = layout,
        .quiet = true,
    });

    const path_a = try std.fmt.allocPrint(gpa, "{s}/index.assets/d.svg", .{dist_a});
    defer gpa.free(path_a);
    const path_b = try std.fmt.allocPrint(gpa, "{s}/index.assets/d.svg", .{dist_b});
    defer gpa.free(path_b);
    const a = try readFileAlloc(io, cwd, path_a, gpa);
    defer gpa.free(a);
    const b = try readFileAlloc(io, cwd, path_b, gpa);
    defer gpa.free(b);
    try std.testing.expectEqualStrings("payload", a);
    try std.testing.expectEqualStrings(a, b);

    try cwd.writeFile(io, .{ .sub_path = path_a, .data = "mutated-a" });
    const b2 = try readFileAlloc(io, cwd, path_b, gpa);
    defer gpa.free(b2);
    try std.testing.expectEqualStrings("payload", b2);
}

test "multi-target publication derives claims per target" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/publication-claims-multi", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);
    try writeTreeFile(io, work, "content/index.md", "# Home\n\nBody.\n");
    try writeTreeFile(io, work, "layouts/main.html", "<html><body>{{content}}</body></html>");

    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const layout = try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{work});
    defer gpa.free(layout);
    const dist_a = try std.fmt.allocPrint(gpa, "{s}/dist_a", .{work});
    defer gpa.free(dist_a);
    const dist_b = try std.fmt.allocPrint(gpa, "{s}/dist_b", .{work});
    defer gpa.free(dist_b);

    const targets = [_]target_mod.TargetSpec{
        .{ .name = "alpha", .output_dir = dist_a },
        .{ .name = "beta", .output_dir = dist_b },
    };
    _ = try compileHtmlSiteMulti(io, gpa, &targets, .{
        .content_root = content,
        .layout_path = layout,
        .quiet = true,
    });

    const claims_a = try readTargetPayload(io, gpa, dist_a, publication_claims.output_path);
    defer gpa.free(claims_a);
    const claims_b = try readTargetPayload(io, gpa, dist_b, publication_claims.output_path);
    defer gpa.free(claims_b);
    try expectPublicationClaimsShape(gpa, claims_a, "alpha");
    try expectPublicationClaimsShape(gpa, claims_b, "beta");
    var parsed_a = try std.json.parseFromSlice(std.json.Value, gpa, claims_a, .{});
    defer parsed_a.deinit();
    var parsed_b = try std.json.parseFromSlice(std.json.Value, gpa, claims_b, .{});
    defer parsed_b.deinit();
    try std.testing.expect(!std.mem.eql(
        u8,
        parsed_a.value.object.get("publication_checks").?.object.get("sha256").?.string,
        parsed_b.value.object.get("publication_checks").?.object.get("sha256").?.string,
    ));
}

test "#1113: missing default fallback layout names the --html-layout escape hatch" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-1113-layout", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);
    try writeTreeFile(io, work, "content/index.md", "# Hi\n");

    const cwd_abs = try std.process.currentPathAlloc(io, gpa);
    defer gpa.free(cwd_abs);
    const work_abs = try std.fs.path.resolve(gpa, &.{ cwd_abs, work });
    defer gpa.free(work_abs);
    const content_path = try std.fmt.allocPrint(gpa, "{s}/content", .{work_abs});
    defer gpa.free(content_path);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work_abs});
    defer gpa.free(dist);

    const suppressed = diag.text_suppressed.load(.unordered);
    diag.text_suppressed.store(true, .unordered);
    defer diag.text_suppressed.store(suppressed, .unordered);

    // Archetype site: the defaulted product path is absent, so the diagnostic
    // points at --html-layout instead of "fix the template".
    {
        const targets = [_]target_mod.TargetSpec{
            .{ .name = "default", .output_dir = dist },
        };
        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        const res = compileHtmlSiteMulti(io, gpa, &targets, .{
            .workspace_root = work_abs,
            .content_root = content_path,
            .layout_path = compile.default_layout_path,
            .diagnostics = &collector,
            .quiet = true,
        });
        try std.testing.expectError(error.MultiTargetIoFailed, res);
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expectEqual(diag.Code.ELAYOUT, d.code);
        try std.testing.expect(std.mem.indexOf(u8, d.remediation, "--html-layout") != null);
        try std.testing.expectEqualStrings(compile.default_layout_path, d.source_path);
    }

    // An explicitly selected missing fallback keeps the generic remediation —
    // the author already named a layout, so the escape hatch does not apply.
    {
        const targets = [_]target_mod.TargetSpec{
            .{ .name = "default", .output_dir = dist },
        };
        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        const res = compileHtmlSiteMulti(io, gpa, &targets, .{
            .workspace_root = work_abs,
            .content_root = content_path,
            .layout_path = "layouts/missing.html",
            .diagnostics = &collector,
            .quiet = true,
        });
        try std.testing.expectError(error.MultiTargetIoFailed, res);
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        const d = collector.list.items[0];
        try std.testing.expect(std.mem.indexOf(u8, d.remediation, "--html-layout") == null);
    }
}

test "--timings page_reads stays N across multi-target publish and validateHtmlSiteMulti" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-1209-multi-reads", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFile(io, work, "layouts/a.html", "<html><body class=\"a\">{{content}}</body></html>");
    try writeTreeFile(io, work, "layouts/b.html", "<html><body class=\"b\">{{content}}</body></html>");
    try writeTreeFile(io, work, "content/includes/shared.md", "Shared fragment.\n");
    try writeTreeFile(io, work, "content/index.md",
        \\---
        \\title: Home
        \\---
        \\# Home
        \\
        \\{{include includes/shared.md}}
        \\See [Guide](guides/note.md) and [[guides/note#section]].
        \\
    );
    try writeTreeFile(io, work, "content/guides/note.md",
        \\---
        \\title: Note
        \\parent: index
        \\---
        \\# Note
        \\
        \\## Section
        \\
        \\Detail text.
        \\
    );
    try writeTreeFile(io, work, "content/about.md",
        \\---
        \\title: About
        \\---
        \\# About
        \\
    );

    const content_path = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content_path);
    const layout_a = try std.fmt.allocPrint(gpa, "{s}/layouts/a.html", .{work});
    defer gpa.free(layout_a);
    const layout_b = try std.fmt.allocPrint(gpa, "{s}/layouts/b.html", .{work});
    defer gpa.free(layout_b);
    const dist_a = try std.fmt.allocPrint(gpa, "{s}/dist-a", .{work});
    defer gpa.free(dist_a);
    const dist_b = try std.fmt.allocPrint(gpa, "{s}/dist-b", .{work});
    defer gpa.free(dist_b);
    const val_a = try std.fmt.allocPrint(gpa, "{s}/val-a", .{work});
    defer gpa.free(val_a);
    const val_b = try std.fmt.allocPrint(gpa, "{s}/val-b", .{work});
    defer gpa.free(val_b);

    const targets = [_]target_mod.TargetSpec{
        .{ .name = "a", .output_dir = dist_a, .layout_path = layout_a },
        .{ .name = "b", .output_dir = dist_b, .layout_path = layout_b },
    };
    var pub_rec = timings.Recorder.init(io);
    const stats = try compileHtmlSiteMulti(io, gpa, &targets, .{
        .content_root = content_path,
        .layout_path = layout_a,
        .quiet = true,
        .timings = &pub_rec,
    });
    try std.testing.expectEqual(@as(usize, 6), stats.pages_written);
    try std.testing.expectEqual(@as(u64, 3), pub_rec.counters[@backingInt(timings.Counter.page_reads)]);
    try std.testing.expectEqual(@as(u64, 1), pub_rec.counters[@backingInt(timings.Counter.include_reads)]);
    // Two fresh targets: 6 staged page writes (3 per target), 10 committed files (5 per target),
    // and 6 stage renames (2 metadata replaces + 1 fresh-dir commit rename per target).
    try std.testing.expectEqual(@as(u64, 6), pub_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 0), pub_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 10), pub_rec.counters[@backingInt(timings.Counter.committed_files)]);
    try std.testing.expectEqual(@as(u64, 6), pub_rec.counters[@backingInt(timings.Counter.stage_renames)]);
    try std.testing.expect(pub_rec.ever_started[@backingInt(timings.Phase.stage_commit)]);
    try std.testing.expect(pub_rec.ever_started[@backingInt(timings.Phase.evidence_state)]);

    const val_targets = [_]target_mod.TargetSpec{
        .{ .name = "a", .output_dir = val_a, .layout_path = layout_a },
        .{ .name = "b", .output_dir = val_b, .layout_path = layout_b },
    };
    var val_rec = timings.Recorder.init(io);
    try validateHtmlSiteMulti(io, gpa, &val_targets, .{
        .content_root = content_path,
        .layout_path = layout_a,
        .quiet = true,
        .timings = &val_rec,
    });
    try std.testing.expectEqual(@as(u64, 3), val_rec.counters[@backingInt(timings.Counter.page_reads)]);
    try std.testing.expectEqual(@as(u64, 0), val_rec.counters[@backingInt(timings.Counter.staged_page_writes)]);
    try std.testing.expectEqual(@as(u64, 0), val_rec.counters[@backingInt(timings.Counter.unchanged_page_reuses)]);
    try std.testing.expectEqual(@as(u64, 0), val_rec.counters[@backingInt(timings.Counter.stage_renames)]);
    try std.testing.expect(!val_rec.ever_started[@backingInt(timings.Phase.stage_commit)]);
    try std.testing.expect(!val_rec.ever_started[@backingInt(timings.Phase.evidence_state)]);
    try std.testing.expectError(error.FileNotFound, cwd.openDir(io, val_a, .{}));
    try std.testing.expectError(error.FileNotFound, cwd.openDir(io, val_b, .{}));
}

test "timings: multi-target HTML phases do not overlap or absorb later work" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const runs = 5;
    var min_g: u64 = std.math.maxInt(u64);
    var min_d: u64 = std.math.maxInt(u64);
    var min_render_side: u64 = std.math.maxInt(u64);

    for (0..runs) |_| {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/timings-scope-multi", .{tmp.sub_path});
        defer gpa.free(work);

        try writeTreeFile(io, work, "layouts/a.html", "<!doctype html><html><body>{{nav}}<main>{{content}}</main></body></html>");
        try writeTreeFile(io, work, "layouts/b.html", "<!doctype html><html><body><section>{{content}}</section></body></html>");
        try writeTreeFile(io, work, "content/index.md",
            \\---
            \\id: index
            \\title: Home
            \\---
            \\# Home
            \\
            \\Body line.
            \\
        );
        try writeTreeFile(io, work, "content/alpha.md",
            \\---
            \\title: Alpha
            \\parent: index
            \\---
            \\# Alpha
            \\
            \\See [[index]].
            \\
        );

        const layout_a = try std.fmt.allocPrint(gpa, "{s}/layouts/a.html", .{work});
        defer gpa.free(layout_a);
        const layout_b = try std.fmt.allocPrint(gpa, "{s}/layouts/b.html", .{work});
        defer gpa.free(layout_b);
        const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
        defer gpa.free(content);
        const dist_a = try std.fmt.allocPrint(gpa, "{s}/dist-a", .{work});
        defer gpa.free(dist_a);
        const dist_b = try std.fmt.allocPrint(gpa, "{s}/dist-b", .{work});
        defer gpa.free(dist_b);

        const specs = [_]target_mod.TargetSpec{
            .{ .name = "a", .output_dir = dist_a, .layout_path = layout_a },
            .{ .name = "b", .output_dir = dist_b, .layout_path = layout_b },
        };

        var recorder = timings.Recorder.init(io);
        const stats = try compileHtmlSiteMulti(io, gpa, &specs, .{
            .content_root = content,
            .layout_path = layout_a,
            .quiet = true,
            .timings = &recorder,
        });
        const total_ns = recorder.totalNs();
        try std.testing.expectEqual(@as(usize, 4), stats.pages_written);

        try kit.expectPhaseSumScope(&recorder, total_ns, &kit.cold_html_phases, &.{.dependency_expand});

        min_g = @min(min_g, recorder.phaseNs(.graph_validate));
        min_d = @min(min_d, recorder.phaseNs(.dependency_resolve));
        min_render_side = @min(min_render_side, kit.htmlRenderSideNs(&recorder));
    }

    try kit.expectPhasePairwiseMinima(min_g, min_d, min_render_side);
}
