//! HTML target orchestration: discover and promote pages, freeze the graph,
//! render through Oliver, stage output, and publish target-local artifacts.
//! `pipeline.zig` owns IR/RAG projections; `assemble.zig` owns layout splicing
//! and atomic page writes. This module coordinates those existing boundaries.
//! Normative behavior: docs/contracts/html-output.md.

const std = @import("std");
const builtin = @import("builtin");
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
const html4_strict = @import("html4_strict.zig");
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
const doctor_analysis_cache = @import("doctor_analysis_cache.zig");
const site_url = @import("site_url.zig");
const github_pages = @import("github_pages.zig");
const sitemap = @import("sitemap.zig");
const standard_site = @import("standard_site.zig");
const standard_site_emit = @import("standard_site_emit.zig");
const nostr_emit = @import("nostr_emit.zig");
const link_audit = @import("link_audit.zig");
const publication_location = @import("publication_location.zig");
const artifact_inventory = @import("artifact_inventory.zig");
const static_files = @import("static_files.zig");
const publication_checks = @import("publication_checks.zig");
const publication_claims = @import("publication_claims.zig");
const publication_touches = @import("publication_touches.zig");
const publication_evidence_state = @import("publication_evidence_state.zig");
const publication_proof_pack = @import("publication_proof_pack.zig");
const timings = @import("timings.zig");
const compile_stage = @import("compile_stage.zig");
const compile_cache = @import("compile_cache.zig");
const compile_heading = @import("compile_heading.zig");
const output_cleanup = @import("output_cleanup.zig");
const head_metadata = @import("head_metadata.zig");
const rss = @import("rss.zig");
const image_dimensions = @import("image_dimensions.zig");
const unicode_caseless = @import("unicode_caseless.zig");

/// Durable page store shared with the discovery/IR pipeline.
pub const PageDb = page_mod.PageDb;
/// Retain-owned metadata record, re-exported from `page.zig`.
pub const DurablePage = page_mod.DurablePage;

/// Long-lived frozen graph + nav for one HTML site compile (Feature 6).
/// Nodes view retain-owned PageDb strings; edges/nav owned by `gpa`.
pub const FrozenSite = struct {
    gpa: std.mem.Allocator,
    nodes: []graph_mod.Node,
    edges: []graph_mod.Edge,
    nav: []graph_mod.NavEntry,
    /// Site-nav fingerprint digest (GPA-owned): the fixed-size SHA-256 of the
    /// raw `(id, title, parent, role)` material, computed once per build
    /// (#727) so graph-chrome pages hash 32 bytes instead of O(pages) bytes.
    /// Empty when layout has no graph chrome.
    site_nav_digest: []const u8 = "",

    /// Free graph arrays, navigation, and digest through `gpa`, not borrowed
    /// PageDb strings. No renderer may still be using this site.
    pub fn deinit(self: *FrozenSite) void {
        if (self.site_nav_digest.len > 0) self.gpa.free(self.site_nav_digest);
        graph_mod.freeNav(self.gpa, self.nav);
        self.gpa.free(self.edges);
        self.gpa.free(self.nodes);
        self.* = undefined;
    }

    /// Look up an exact entity id without allocating; null means absent.
    pub fn indexOf(self: *const FrozenSite, entity_id: []const u8) ?u32 {
        for (self.nodes, 0..) |n, i| {
            if (std.mem.eql(u8, n.id, entity_id)) return @intCast(i);
        }
        return null;
    }
};

/// Explain an evidence-refresh failure after publication already committed.
/// Borrow inputs for this write; propagate the writer's failure.
pub fn writePublicationChecksFailure(
    writer: *Io.Writer,
    target_name: []const u8,
    err: anyerror,
) !void {
    try writer.print(
        "error: publication committed for target '{s}', but publication-check evidence was not refreshed: {s}\n",
        .{ target_name, @errorName(err) },
    );
}

fn writePublicationClaimsFailure(
    writer: *Io.Writer,
    target_name: []const u8,
    err: anyerror,
) !void {
    try writer.print(
        "error: publication committed for target '{s}', but publication-claims evidence was not refreshed: {s}\n",
        .{ target_name, @errorName(err) },
    );
}

fn writePublicationTouchesFailure(
    writer: *Io.Writer,
    target_name: []const u8,
    err: anyerror,
) !void {
    try writer.print(
        "error: publication committed for target '{s}', but the Touch Atlas was not refreshed: {s}\n",
        .{ target_name, @errorName(err) },
    );
}

fn writePublicationProofPackFailure(
    writer: *Io.Writer,
    target_name: []const u8,
    err: anyerror,
) !void {
    // A rollback that fails either to restore a preserved file or to remove a
    // newly installed file leaves the current pair possibly split or absent,
    // so both restore and remove errors classify as recovery failed.
    const name = @errorName(err);
    const recovery_failed = std.mem.eql(u8, name, "RestoreHtmlFailed") or
        std.mem.eql(u8, name, "RestoreJsonFailed") or
        std.mem.eql(u8, name, "RemoveHtmlFailed") or
        std.mem.eql(u8, name, "RemoveJsonFailed");
    if (recovery_failed) {
        try writer.print(
            "error: publication committed for target '{s}', but Proof Pack presentation recovery failed; the current pair may be split or absent: {s}\n",
            .{ target_name, @errorName(err) },
        );
    } else {
        try writer.print(
            "error: publication committed for target '{s}', but Proof Pack presentation was not refreshed: {s}\n",
            .{ target_name, @errorName(err) },
        );
    }
}

/// Build graph nodes from PageDb, validate, freeze, and buildNav.
/// On graph errors returns `error.GraphValidationFailed` after printing diags
/// when `quiet` is false.
pub fn freezeSiteFromPageDb(
    gpa: std.mem.Allocator,
    db: *PageDb,
    quiet: bool,
    include_nav_material: bool,
    recorder: ?*timings.Recorder,
    sink: ?*diag.Collector,
) !FrozenSite {
    if (recorder) |t| t.start(.graph_validate);
    const pages = db.items();
    const nodes = try gpa.alloc(graph_mod.Node, pages.len);
    errdefer gpa.free(nodes);

    for (pages, 0..) |p, i| {
        nodes[i] = .{
            .id = p.entity_id,
            .source_path = p.source_path,
            .id_explicit = p.id_explicit,
            .output_path = p.output_path,
            .title = p.title,
            .parent = p.parent,
            .parent_line = p.parent_line,
            .relations_line = p.relations_line,
            .status = if (p.status) |s| s.name() else null,
            .tags = p.tags,
            .body_offset = p.body_offset,
            .semantic_relations = p.relations,
        };
    }

    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    defer diags.deinit(gpa);
    // Diagnostic message/remediation strings live on a short-lived arena.
    var diag_arena = std.heap.ArenaAllocator.init(gpa);
    defer diag_arena.deinit();
    try graph_mod.validate(gpa, diag_arena.allocator(), nodes, &diags);
    if (diag.countErrors(diags.items) == 0) {
        try graph_mod.validateSemanticRelations(gpa, diag_arena.allocator(), nodes, &diags);
    }
    diag.sortDiagnostics(diags.items);
    if (diag.countErrors(diags.items) > 0) {
        // Errors always reach stderr. `--quiet` suppresses progress, success
        // output, and sub-error diagnostics — never the explanation for a
        // nonzero exit.
        if (sink) |s| for (diags.items) |d| s.append(d);
        for (diags.items) |d| {
            if (quiet and d.severity != .error_) continue;
            diag.printText(d, gpa);
        }
        return error.GraphValidationFailed;
    }

    const g = try graph_mod.freeze(gpa, nodes, null);
    errdefer gpa.free(g.edges);

    // HTML compilation consumes breadcrumbs and children only; skipping
    // per-node sibling arrays avoids O(k^2) allocations under wide fanout
    // while IR emission keeps calling `graph.buildNav` with siblings enabled.
    const nav = try graph_mod.buildNavWithOptions(gpa, g.nodes, .{ .include_siblings = false });
    errdefer graph_mod.freeNav(gpa, nav);

    // Sync durable graph fields onto PageDb by entity id.
    for (db.itemsMut()) |*p| {
        const gi = std.sort.binarySearch(graph_mod.Node, g.nodes, p.entity_id, nodeIdOrder) orelse continue;
        const n = g.nodes[gi];
        p.role = switch (n.role) {
            .trunk => .trunk,
            .satellite => .satellite,
        };
        p.index = n.index;
        p.parent_index = n.parent_index;
    }

    var site_nav_digest: []const u8 = "";
    if (include_nav_material) {
        const material = try html_nav.siteNavMaterial(gpa, g.nodes);
        defer gpa.free(material);
        const hashed = cache.hashBytes(material);
        site_nav_digest = try gpa.dupe(u8, &hashed);
    }
    if (recorder) |t| t.stop(.graph_validate);

    return .{
        .gpa = gpa,
        .nodes = g.nodes,
        .edges = g.edges,
        .nav = nav,
        .site_nav_digest = site_nav_digest,
    };
}

fn nodeIdOrder(id: []const u8, n: graph_mod.Node) std.math.Order {
    return std.mem.order(u8, id, n.id);
}

/// Experimental path marker — keep CLI default off this surface.
pub const experimental: bool = true;

/// Counts and scratch-arena capacities observed during an HTML compile.
pub const CompileStats = struct {
    pages_written: usize = 0,
    pages_rendered: usize = 0,
    pages_reused: usize = 0,
    pages_attempted: usize = 0,
    peak_whiteboard_capacity: usize = 0,
    last_reset_capacity: usize = 0,
};

/// Product default layout: the shipped `boris` theme's main template.
/// Archetype trees that ship another theme do not carry this path (#1113).
pub const default_layout_path = "themes/boris/layouts/main.html";

/// Borrowed configuration for one HTML target. Referenced paths, rules, and
/// optional collectors must outlive the compile; diagnostics own their copies.
pub const CompileOptions = struct {
    /// Profile-relative layout/theme reads and output containment use this
    /// workspace without changing the process CWD.
    workspace_root: ?[]const u8 = null,
    target_name: []const u8 = "default",
    content_root: []const u8 = "content",
    dist_dir: []const u8 = "dist",
    /// Fallback layout path (global / --target-layout / product default).
    layout_path: []const u8 = default_layout_path,
    /// Target-owned layout rules (`--layout-rule`). Empty → one layout for all pages.
    layout_rules: []const layout_select.LayoutRule = &.{},
    quiet: bool = true,
    /// Run the canonical HTML prepublication phases and return before creating
    /// an output/staging tree. Product callers should use
    /// `validateHtmlSiteMulti` rather than setting this directly.
    validation_only: bool = false,
    /// When set, force a render failure after promoting page `N` (0-based)
    /// without publishing — used to prove error-path Whiteboard reset + no
    /// final file. Production callers leave this `null`.
    test_fail_render_at: ?usize = null,
    /// When set, inject `assemble` publish failure for page `N` after a prior
    /// successful write of that path (caller should seed the final first).
    test_fail_publish_at: ?usize = null,
    /// Opt-in to fast incremental rendering.
    incremental: bool = false,
    /// Force full publication-evidence re-derivation even when the committed
    /// artifact set is byte-identical to what on-disk evidence describes (#728).
    refresh_evidence: bool = false,
    /// When set, inject failure before publishing cache manifest to test rollback.
    test_fail_cache_publish: bool = false,
    /// Test-only byte budget override for verified cached HTML retained from
    /// freshness verification into the post-render overlay pass. Production
    /// callers leave this `null` (`default_max_retained_output_bytes`).
    test_max_retained_output_bytes: ?usize = null,
    /// Test-only count of digest-keyed search-document cache hits in the
    /// post-render overlay. Production callers leave this null.
    test_analysis_cache_hits: ?*usize = null,
    /// Bounded parallel rendering worker count.
    jobs: usize = 1,
    /// Optional thread-safe collector for the HTML-path diagnostics report
    /// (`build`/`validate --report PATH`). When set, every HTML-path
    /// diagnostic is appended here in addition to the existing stderr text.
    /// Safe under the bounded parallel renderer (`jobs > 1`).
    diagnostics: ?*diag.Collector = null,
    /// Whole-tree authoring format. Markdown is the byte-compatible default.
    input_format: identity.InputFormat = .markdown,
    /// When set, page/include/layout reads go through this provider.
    sources: ?source_provider.Provider = null,
    /// When set, HTML pages are emitted here instead of a host `dist_dir`.
    sink: ?artifact_sink.Sink = null,
    /// Oliver serialization profile for this target's page bodies (#448).
    /// `.html` is the byte-identical default; `.xhtml` fails closed on
    /// verbatim raw HTML. The XHTML *document* wrapper (XML declaration +
    /// `xmlns`) is the layout template's responsibility.
    output_profile: render.OutputProfile = .html,
    /// Target-root-relative sitemap output path; null disables the projection.
    sitemap_path: ?[]const u8 = null,
    /// Project-relative static passthrough directory (#804). When set, its
    /// contents are copied byte-identically into the target root and declared
    /// as `static-file` inventory records. Null disables the projection.
    static_dir: ?[]const u8 = null,
    /// Strict public HTTP(S) base URL, required when `sitemap_path` is set.
    site_url: ?[]const u8 = null,
    /// Normalized publication identity used to audit Pages base paths and
    /// public metadata. The caller owns the pointed-to location.
    publication_location: ?*const publication_location.Location = null,
    /// Opt-in Standard.site verification emission (#475). When set, eligible
    /// pages emit deterministic `site.standard.document` head links into the
    /// compiler-owned `{{head}}` slot, the well-known file is emitted (or
    /// recorded as `limited` for base-path sites), and a verification report
    /// distinguishes `emitted`, `limited`, and `not verified`. The caller
    /// owns the pointed-to projection and surfaces, which must outlive the
    /// compile run.
    standard_site_verification: ?*const standard_site_emit.VerificationContext = null,
    /// Opt-in Nostr `nostr:naddr` alternate links (#571). When set, eligible
    /// allowlisted pages emit one link into the compiler-owned `{{head}}`
    /// slot. The caller owns the pointed-to config for the compile run.
    nostr_head: ?*const nostr_emit.HeadConfig = null,
    head: ?*const head_metadata.Declaration = null,
    feed: ?head_metadata.Feed = null,
    /// Allow the output link audit to accept literal `.md`/`.mdx` hrefs that the
    /// pre-render rewriter deliberately leaves in place (see
    /// docs/contracts/documentation-links.md). Off by default; suppresses only
    /// EROUTEMISSING for those extensions, never EROUTEESCAPE.
    allow_markdown_literals: bool = false,
    /// Test-only failure after sitemap staging and before target commit.
    test_fail_after_sitemap_stage: bool = false,
    /// Test-only failure before the artifact inventory writer runs.
    test_fail_before_inventory_write: bool = false,
    /// Test-only mid-commit failure injected immediately before publishing the
    /// matching target-relative path during `publishStageTreeWithOptions`.
    test_fail_commit_publish_path: ?[]const u8 = null,
    /// Test-only post-commit checker execution failure. Production callers
    /// leave both publication-check fault injections false.
    test_fail_publication_checks: bool = false,
    /// Test-only atomic checks-report write failure.
    test_fail_publication_checks_write: bool = false,
    /// Test-only post-checks claims derivation failure. Production callers
    /// leave both publication-claims fault injections false.
    test_fail_publication_claims: bool = false,
    /// Test-only atomic claims-report write failure.
    test_fail_publication_claims_write: bool = false,
    /// Test-only capture: when set, the post-commit claims diagnostic is
    /// written here instead of the process stderr, so tests can assert the
    /// line is emitted even under `--quiet`.
    publication_claims_failure_writer: ?*Io.Writer = null,
    /// Test-only post-claims Touch Atlas derivation failure. Production
    /// callers leave both publication-touches fault injections false.
    test_fail_publication_touches: bool = false,
    /// Test-only atomic touches-report write failure.
    test_fail_publication_touches_write: bool = false,
    /// Test-only capture: when set, the post-commit Touch Atlas diagnostic
    /// is written here instead of the process stderr, so tests can assert the
    /// line is emitted even under `--quiet`.
    publication_touches_failure_writer: ?*Io.Writer = null,
    /// Test-only post-touches Proof Pack derivation failure. Production
    /// callers leave every publication-proof-pack fault injection false.
    test_fail_publication_proof_pack: bool = false,
    /// Test-only Proof Pack JSON temporary write failure.
    test_fail_proof_pack_json_tmp_write: bool = false,
    /// Test-only Proof Pack HTML temporary write failure.
    test_fail_proof_pack_html_tmp_write: bool = false,
    /// Test-only Proof Pack prior-pair preservation failure.
    test_fail_proof_pack_preserve_prior: bool = false,
    /// Test-only Proof Pack HTML install failure.
    test_fail_proof_pack_install_html: bool = false,
    /// Test-only Proof Pack JSON install failure.
    test_fail_proof_pack_install_json: bool = false,
    /// Test-only Proof Pack HTML restore failure.
    test_fail_proof_pack_restore_html: bool = false,
    /// Test-only Proof Pack JSON restore failure.
    test_fail_proof_pack_restore_json: bool = false,
    /// Test-only capture: when set, the post-commit Proof Pack diagnostic
    /// is written here instead of the process stderr, so tests can assert the
    /// line is emitted even under `--quiet`.
    publication_proof_pack_failure_writer: ?*Io.Writer = null,
    /// Additive build provenance (#781): the opaque VCS revision token this
    /// binary was compiled from ("" when undetected). Carried only into the
    /// Proof Pack presentation pair; never into any evidence report.
    vcs_revision: []const u8 = "",
    /// Opt-in phase timing/counter recorder (`--timings`); null by default.
    timings: ?*timings.Recorder = null,
};

fn validateSitemapConfig(gpa: std.mem.Allocator, options: CompileOptions) !void {
    if (options.publication_location) |location| {
        if (options.site_url) |raw_url| {
            publication_location.validateSiteUrl(gpa, location, raw_url) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    // This gate runs before any per-target error printing, so
                    // emit the mismatch diagnostic here — stderr plus the
                    // report collector — mirroring the RSS twin path (#1035).
                    const msg = try std.fmt.allocPrint(gpa, "sitemap publication URL \"{s}\" does not match the declared publication location \"{s}\"", .{ raw_url, location.base_url });
                    defer gpa.free(msg);
                    if (!diag.text_suppressed.load(.unordered)) std.debug.print("error: {s}\n", .{msg});
                    appendHtmlDiagnostic(&options, .{
                        .severity = .error_,
                        .code = .EPUBLICATIONLOCATION,
                        .message = msg,
                        .remediation = "Set --site-url (or the profile site.url) to the declared publication location base URL",
                    });
                    return error.PublicationLocationMismatch;
                },
            };
        }
    }
    if (options.sitemap_path) |path| {
        try sitemap.validateOutputPath(gpa, path);
        const raw_url = options.site_url orelse return error.SitemapSiteUrlRequired;
        const normalized = try site_url.normalized(gpa, raw_url);
        gpa.free(normalized);
    } else if (options.site_url != null) {
        return error.SitemapSiteUrlWithoutOutput;
    }
}

pub fn readFileAlloc(io: Io, dir: Io.Dir, path: []const u8, allocator: std.mem.Allocator) ![]u8 {
    var file = try dir.openFile(io, path, .{});
    defer file.close(io);
    var reader = file.reader(io, &.{});
    return try reader.interface.allocRemaining(allocator, .unlimited);
}

/// Load layout once into long-lived `layout_arena` ownership.
/// Missing/duplicate `{{content}}` hard-fails **before** content compilation.
///
/// Layout errors are remapped to `LayoutMissingMarker` / `LayoutDuplicateMarker`
/// so call sites can distinguish template faults from I/O.
pub fn loadLayoutOnce(
    io: Io,
    dir: Io.Dir,
    layout_path: []const u8,
    layout_arena: std.mem.Allocator,
) !assemble.Layout {
    return assemble.loadLayout(io, dir, layout_path, layout_arena) catch |err| switch (err) {
        error.MissingContentMarker => return error.LayoutMissingMarker,
        error.DuplicateContentMarker => return error.LayoutDuplicateMarker,
        error.DuplicateLayoutMarker => return error.LayoutDuplicateMarker,
        error.UnknownLayoutMarker => return error.LayoutUnknownMarker,
        error.InvalidNavMarker => return error.LayoutInvalidNavMarker,
        error.TooManyLayoutSegments => return error.LayoutTooManySegments,
        error.InvalidAssetUrl => return error.LayoutInvalidAssetUrl,
        error.TooManyAssetUrls => return error.LayoutTooManyAssetUrls,
        error.InvalidUtf8 => return error.LayoutInvalidUtf8,
        else => |e| return e,
    };
}

fn loadLayoutForOptions(
    io: Io,
    dir: Io.Dir,
    options: CompileOptions,
    layout_arena: std.mem.Allocator,
) !assemble.Layout {
    if (options.sources) |sources| {
        const raw = try sources.readPage(options.layout_path, layout_arena);
        return assemble.loadLayoutFromBytes(raw) catch |err| switch (err) {
            error.MissingContentMarker => return error.LayoutMissingMarker,
            error.DuplicateContentMarker => return error.LayoutDuplicateMarker,
            error.DuplicateLayoutMarker => return error.LayoutDuplicateMarker,
            error.UnknownLayoutMarker => return error.LayoutUnknownMarker,
            error.InvalidNavMarker => return error.LayoutInvalidNavMarker,
            error.TooManyLayoutSegments => return error.LayoutTooManySegments,
            error.InvalidAssetUrl => return error.LayoutInvalidAssetUrl,
            error.TooManyAssetUrls => return error.LayoutTooManyAssetUrls,
            error.InvalidUtf8 => return error.LayoutInvalidUtf8,
            else => |e| return e,
        };
    }
    return loadLayoutOnce(io, dir, options.layout_path, layout_arena);
}

/// Sequential HTML compile into an artifact sink. Single-threaded; no staging
/// directory, incremental cache, sitemap, or --jobs.
pub fn compileHtmlToSink(
    io: Io,
    gpa: std.mem.Allocator,
    options: CompileOptions,
) !CompileStats {
    const sources = options.sources orelse return error.MissingSourceProvider;
    const sink = options.sink orelse return error.MissingArtifactSink;
    if (options.jobs != 1) return error.EmbedJobsUnsupported;

    var layout_arena = std.heap.ArenaAllocator.init(gpa);
    defer layout_arena.deinit();
    // Diagnostic parity with the native path below (#909): a missing or
    // broken layout is an ordinary, author-fixable content fault, so it is
    // mapped into the collector here instead of surfacing as an opaque
    // embed ABI error.
    const layout = loadLayoutForOptions(io, Io.Dir.cwd(), options, layout_arena.allocator()) catch |err| {
        const msg = try std.fmt.allocPrint(gpa, "failed to load layout {s}: {s}", .{ options.layout_path, @errorName(err) });
        defer gpa.free(msg);
        appendHtmlDiagnostic(&options, .{
            .severity = .error_,
            .code = layoutCodeFor(err),
            .message = msg,
            .remediation = layoutLoadRemediation(options.layout_path, err),
            .source_path = options.layout_path,
        });
        return err;
    };

    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    var db = PageDb.init(gpa, retain_arena.allocator());
    defer db.deinit();
    var retained_sources = RetainedSources.init(gpa);
    defer retained_sources.deinit();
    try loadAndPromoteFromProvider(io, gpa, &db, sources, options.input_format, options.timings, options.diagnostics, &retained_sources);

    var site = try freezeSiteFromPageDb(
        gpa,
        &db,
        options.quiet,
        layout.has_nav or layout.has_breadcrumb or layout.has_title or layout.has_children or layout.has_parent or layout.has_relations or layout.has_backlinks or options.layout_rules.len != 0,
        options.timings,
        options.diagnostics,
    );
    defer site.deinit();

    var stats: CompileStats = .{};
    // POSIX fakes a never-used fd; Windows needs a handle literal instead.
    const dummy_dir: Io.Dir = if (comptime builtin.os.tag == .windows)
        .{ .handle = undefined }
    else
        .{ .handle = 0 };
    for (db.items(), 0..) |*page, page_index| {
        var doc_arena = std.heap.ArenaAllocator.init(gpa);
        defer doc_arena.deinit();
        const slots = try renderPageSlots(
            io,
            gpa,
            dummy_dir,
            page,
            layout,
            &doc_arena,
            options,
            page_index,
            .{
                .site = &site,
                .source_bytes = retained_sources.items.items[page_index],
            },
        );
        const html = try assemble.renderPageAlloc(gpa, layout, slots);
        defer gpa.free(html);
        try sink.emit(page.output_path, "text/html; charset=utf-8", html);
        stats.pages_written += 1;
        stats.pages_rendered += 1;
        stats.pages_attempted += 1;
    }
    if (sources == .memory) {
        const mem = sources.memory;
        for (mem.paths, mem.bytes) |path, bytes| {
            if (!source_provider.isUnderAssetsTree(path) and !isThemeAssetPath(path)) continue;
            try sink.emit(path, mediaTypeForPath(path), bytes);
        }
    }
    return stats;
}

fn isThemeAssetPath(path: []const u8) bool {
    return std.mem.indexOf(u8, path, "/assets/") != null or std.mem.startsWith(u8, path, "assets/");
}

fn mediaTypeForPath(path: []const u8) []const u8 {
    if (std.mem.endsWith(u8, path, ".css")) return "text/css";
    if (std.mem.endsWith(u8, path, ".svg")) return "image/svg+xml";
    if (std.mem.endsWith(u8, path, ".js")) return "text/javascript";
    return "application/octet-stream";
}

/// F9.1 closed metadata fragment: status, parent, tags when set (escaped).
/// Title is owned by `{{title}}`; entity id is not repeated as chrome.
/// Empty string when no set fields.
fn renderMetadata(allocator: std.mem.Allocator, page: *const DurablePage, strict: bool) ![]const u8 {
    const has_status = page.status != null;
    const has_parent = if (page.parent) |p| p.len > 0 else false;
    const has_tags = page.tags.len > 0;
    if (!has_status and !has_parent and !has_tags) return "";

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    try buf.appendSlice(allocator, "<dl class=\"page-metadata\">\n");
    if (page.status) |st| {
        try buf.appendSlice(allocator, if (strict) "  <dt>Status</dt><dd>" else "  <div><dt>Status</dt><dd>");
        try html_nav.appendEscaped(&buf, allocator, st.name());
        try buf.appendSlice(allocator, if (strict) "</dd>\n" else "</dd></div>\n");
    }
    if (page.parent) |parent| {
        if (parent.len > 0) {
            try buf.appendSlice(allocator, if (strict) "  <dt>Parent</dt><dd>" else "  <div><dt>Parent</dt><dd>");
            try html_nav.appendEscaped(&buf, allocator, parent);
            try buf.appendSlice(allocator, if (strict) "</dd>\n" else "</dd></div>\n");
        }
    }
    if (page.tags.len > 0) {
        try buf.appendSlice(allocator, if (strict) "  <dt>Tags</dt><dd>" else "  <div><dt>Tags</dt><dd>");
        for (page.tags, 0..) |tag, i| {
            if (i > 0) try buf.appendSlice(allocator, ", ");
            try html_nav.appendEscaped(&buf, allocator, tag);
        }
        try buf.appendSlice(allocator, if (strict) "</dd>\n" else "</dd></div>\n");
    }
    try buf.appendSlice(allocator, "</dl>\n");
    return try buf.toOwnedSlice(allocator);
}

/// `{{tags}}` per-tag list fed from closed `tags` frontmatter (escaped), so
/// themes can style chips without splitting the frozen `<dl>` text (#1007).
/// Empty string when the page has no tags; search treats `ul.page-tags` as
/// compiler chrome (rendered-search contract).
fn renderTags(allocator: std.mem.Allocator, page: *const DurablePage) ![]const u8 {
    if (page.tags.len == 0) return "";
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    try buf.appendSlice(allocator, "<ul class=\"page-tags\">\n");
    for (page.tags) |tag| {
        try buf.appendSlice(allocator, "<li>");
        try html_nav.appendEscaped(&buf, allocator, tag);
        try buf.appendSlice(allocator, "</li>\n");
    }
    try buf.appendSlice(allocator, "</ul>\n");
    return try buf.toOwnedSlice(allocator);
}

/// Cache-key material identifying which body adapter produced a page's
/// Markdown. Empty for Markdown input so existing fingerprints do not move.
fn adapterIdentity(input_format: identity.InputFormat) []const u8 {
    return switch (input_format) {
        .markdown => "",
        .textile => textile.adapter_identity,
        .cook => cooklang_seam.adapter_identity,
    };
}

/// GPA-owned page source buffers retained from `promoteScannedPages` for the
/// duration of a single compile run.
///
/// Positional invariant: `items.items` is aligned 1:1 with `PageDb.items()`
/// (`items.items[i]` holds the immutable raw source bytes for `db.items()[i]`).
/// Each entry is appended immediately after `db.promote(...)`, and `PageDb`
/// preserves scan order throughout the run (`FrozenSite.nodes` is sorted
/// separately by entity id). Callers passing `items.items` to
/// `SharedCompileState.init` or `pipeline.populateDependencyIndexWithOptions`
/// must index by `PageDb` position, never by frozen graph index.
const RetainedSources = struct {
    gpa: std.mem.Allocator,
    items: std.ArrayList([]const u8) = .empty,

    fn init(gpa: std.mem.Allocator) RetainedSources {
        return .{ .gpa = gpa };
    }

    fn deinit(self: *RetainedSources) void {
        for (self.items.items) |buf| self.gpa.free(buf);
        self.items.deinit(self.gpa);
        self.* = undefined;
    }
};

/// Discover pages and promote durable frontmatter into `db` (PageDb retain).
///
/// Transient source buffers are GPA-owned and freed after each promote — no
/// parser slice is retained on PageDb.
pub fn loadAndPromote(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    content_root: []const u8,
) !void {
    return loadAndPromoteFormat(io, gpa, db, content_root, .markdown, null, null);
}

pub fn loadAndPromoteFormat(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    content_root: []const u8,
    input_format: identity.InputFormat,
    recorder: ?*timings.Recorder,
    /// Optional HTML-path diagnostic collector: parse-category failures are
    /// appended here in addition to stderr so `--report` never degrades to a
    /// bare `EIO: ParseFailed` fallback (#829).
    diagnostics: ?*diag.Collector,
) !void {
    return loadAndPromoteFormatWithSources(io, gpa, db, content_root, input_format, recorder, diagnostics, null);
}

fn loadAndPromoteFormatWithSources(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    content_root: []const u8,
    input_format: identity.InputFormat,
    recorder: ?*timings.Recorder,
    diagnostics: ?*diag.Collector,
    retained_sources: ?*RetainedSources,
) !void {
    var scan_list = page_mod.PageList.init(gpa, db.retain);
    defer scan_list.deinit();

    if (recorder) |t| t.start(.scan);
    scanner.scan(io, .{ .content_root = content_root, .input_format = input_format }, &scan_list) catch |err| switch (err) {
        error.ContentDirMissing => return error.ContentDirMissing,
        error.InvalidPath => {
            // The scanner records the offending walk path on the page list
            // (#851); name the file instead of failing with a bare
            // InvalidPath that leaves the author bisecting the content tree.
            if (!diag.text_suppressed.load(.unordered)) {
                if (scan_list.invalid_path) |p| {
                    std.debug.print("error: {s}: {s}/{s}: not a valid page path [{s}]\n", .{
                        diag.Code.EINVALIDPATH.name(),
                        content_root,
                        p,
                        "Rename the file; page paths cannot contain spaces, '..', or absolute segments",
                    });
                } else {
                    std.debug.print("error: {s}: {s} [{s}]\n", .{
                        diag.Code.EINVALIDPATH.name(),
                        "content path or entity id cannot be canonicalized",
                        "Rename paths so they have no empty, ., or .. segments",
                    });
                }
            }
            if (diagnostics) |collector| {
                collector.append(.{
                    .severity = .error_,
                    .code = .EINVALIDPATH,
                    .message = if (scan_list.invalid_path) |p|
                        try std.fmt.allocPrint(gpa, "{s}/{s}: not a valid page path", .{ content_root, p })
                    else
                        try gpa.dupe(u8, "content path or entity id cannot be canonicalized"),
                    .remediation = try gpa.dupe(u8, "Rename the file; page paths cannot contain spaces, '..', or absolute segments"),
                    .source_path = if (scan_list.invalid_path) |p| p else content_root,
                });
            }
            return error.InvalidPath;
        },
        error.InputFormatMismatch => {
            if (!diag.text_suppressed.load(.unordered)) {
                // Name the offending family so the fix (--cooklang /
                // --textile) is visible without trial and error (#744); the
                // code follows the offending family per
                // docs/contracts/scanner.md. Falls back to the requested-mode
                // wording when the tree cannot be re-probed.
                const offender: ?identity.ContentKind = blk: {
                    const root_dir = Io.Dir.cwd().openDir(io, content_root, .{ .iterate = true }) catch break :blk null;
                    defer root_dir.close(io);
                    break :blk scanner.probeForeignFamily(io, root_dir, input_format);
                };
                const guidance = scanner.modeMismatchGuidance(input_format, offender);
                std.debug.print("error: {s}: {s} [{s}]\n", .{ guidance.code.name(), guidance.message, guidance.remediation });
            }
            return error.InputFormatMismatch;
        },
        else => |e| return e,
    };

    if (recorder) |t| t.stop(.scan);

    return promoteScannedPages(io, gpa, db, content_root, input_format, recorder, &scan_list, null, diagnostics, retained_sources);
}

fn loadAndPromoteFromProvider(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    sources: source_provider.Provider,
    input_format: identity.InputFormat,
    recorder: ?*timings.Recorder,
    diagnostics: ?*diag.Collector,
    retained_sources: ?*RetainedSources,
) !void {
    var scan_list = page_mod.PageList.init(gpa, db.retain);
    defer scan_list.deinit();
    if (recorder) |t| t.start(.scan);
    try sources.scan(&scan_list);
    if (recorder) |t| t.stop(.scan);
    return promoteScannedPages(io, gpa, db, "", input_format, recorder, &scan_list, sources, diagnostics, retained_sources);
}

fn promoteScannedPages(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    content_root: []const u8,
    input_format: identity.InputFormat,
    recorder: ?*timings.Recorder,
    scan_list: *page_mod.PageList,
    sources: ?source_provider.Provider,
    diagnostics: ?*diag.Collector,
    retained_sources: ?*RetainedSources,
) !void {
    const cwd = Io.Dir.cwd();
    var opened_dir: ?Io.Dir = null;
    defer if (opened_dir) |*d| d.close(io);
    var content_dir: Io.Dir = undefined;
    if (sources == null) {
        opened_dir = try cwd.openDir(io, content_root, .{});
        content_dir = opened_dir.?;
    }

    if (recorder) |t| t.start(.parse);
    for (scan_list.items()) |disc| {
        const source = if (sources) |s|
            try s.readPage(disc.source_path, gpa)
        else
            try source_io.readPageAlloc(io, content_dir, disc.source_path, gpa);
        if (recorder) |t| t.bump(.page_reads, 1);
        var keep_source = false;
        defer if (!keep_source) gpa.free(source);

        const parsed = parser.parse(source);
        if (parsed.diagnostic) |pd| {
            // The structured parse diagnostic must reach the optional HTML-path
            // collector as well as stderr: a content-only failure must not
            // reduce `--report` to a bare `EIO: ParseFailed` fallback (#829).
            const d: diag.Diagnostic = .{
                .severity = .error_,
                .code = diag.parserCategoryToCode(pd.category),
                .message = pd.message,
                .remediation = if (pd.remediation.len > 0) pd.remediation else "Fix the frontmatter or encoding for this file",
                .source_path = disc.source_path,
                .line = pd.line,
                .column = pd.column,
            };
            diag.printText(d, gpa);
            if (diagnostics) |sink| sink.append(d);
            return error.ParseFailed;
        }
        // Forward the advisory zero-width Unicode warning the IR pipeline
        // already reports (pipeline.zig): "reported and never rewritten" per
        // diagnostics.md. This once-per-build promote pass is the only place
        // it surfaces — the render and heading-harvest parse calls stay
        // silent so the warning prints exactly once (#1124).
        if (parsed.doc.unicode_warning) |uw| {
            const d: diag.Diagnostic = .{
                .severity = .warning,
                .code = .EUNICODE,
                .message = uw.message,
                .remediation = uw.remediation,
                .source_path = disc.source_path,
                .line = uw.line,
                .column = uw.column,
            };
            diag.printText(d, gpa);
            if (diagnostics) |sink| sink.append(d);
        }
        // Validates the adapter subset for this page; the adapted body is
        // discarded because rendering adapts again per target.
        //
        // The recipe is discarded too, and deliberately: the HTML path has no
        // consumer for it — only the IR path in `pipeline.zig` promotes and
        // emits it. Adapting into `db.retain` to fill an unread field would pin
        // a second copy of every recipe body for the whole build.
        //
        // This is the one pass that prints degraded-structure warnings: it
        // runs once per build and always covers every page, including the
        // cache-reused pages an incremental build skips at render time. The
        // render and heading-harvest passes pass `print_warnings = false`, so
        // each warning surfaces exactly once.
        var body_arena = std.heap.ArenaAllocator.init(gpa);
        defer body_arena.deinit();
        _ = try html_body.bodyForInput(body_arena.allocator(), input_format, source, parsed.doc.body, parsed.doc.body_offset, disc.source_path, true, diagnostics);

        const final_id: []const u8 = if (parsed.doc.meta.id) |override| override else disc.entity_id;
        try db.promote(disc, final_id, parsed.doc.meta.id != null, parsed.doc.meta, parsed.doc.body_offset, .{});
        if (retained_sources) |rs| {
            try rs.items.append(rs.gpa, source);
            keep_source = true;
        }
    }
    if (recorder) |t| t.stop(.parse);
}

/// Optional rendering inputs for `renderAndPublishPage`. Defaults keep the
/// minimal path (no graph chrome, headings, theme, or page assets).
pub const RenderOptions = struct {
    /// Selected per-page layout (fallback when no rule wins).
    selected_layout_path: ?[]const u8 = null,
    site: ?*const FrozenSite = null,
    heading_index: ?*const wikilink.HeadingIndex = null,
    /// Prebuilt wiki id→node map covering `site.?.nodes`, shared across the
    /// page loop (#726). When null, each wiki-linked page builds its own.
    shared_node_map: ?*const wikilink.NodeMap = null,
    /// Prebuilt source_path→node map covering `site.?.nodes` for the
    /// documentation-link rewrite (#726). Same sharing contract.
    shared_doclink_map: ?*const doclink.SourceNodeMap = null,
    theme: ?*const theme_mod.ThemeBundle = null,
    page_assets: ?*const content_asset.PageAssetBundle = null,
    /// Standard.site verification surfaces for the compiler-owned `{{head}}`
    /// slot. Set automatically from `CompileOptions.standard_site_verification`
    /// by `renderAndPublishPage`; the validation path sets it explicitly.
    verification: ?*const standard_site.VerificationSurfaces = null,
    /// Nostr head config for the same slot. Composed after Standard.site.
    nostr_head: ?*const nostr_emit.HeadConfig = null,
    /// Build-scoped include expansion memo (#760); shared across pages and
    /// safe for concurrent workers. Null keeps per-call expansion caching.
    include_cache: ?*include_mod.IncludeCache = null,
    /// Optional preloaded immutable source bytes for this page. When provided,
    /// `renderPageSlots` borrows these bytes directly instead of rereading the
    /// page from disk or `options.sources`. Must outlive `doc_arena` usage.
    source_bytes: ?[]const u8 = null,
    /// Internal: when true, `dist_dir` is a fresh private staging directory
    /// discarded wholesale on error, so pages write directly without a
    /// redundant intra-stage temp+rename.
    direct_stage: bool = false,
    /// Internal: verified on-disk live output `(size, raw_digest)` for this page
    /// when it passed pre-expansion freshness checks. Allows skipping staging
    /// when a cascade-dirtied page re-renders to byte-identical HTML.
    verified_output: ?*const VerifiedPageOutput = null,
};

const PagePublishOutcome = enum {
    staged_direct,
    staged_atomic,
    reused_unchanged,
};

fn reportHtml4Failure(
    gpa: std.mem.Allocator,
    options: CompileOptions,
    page: *const DurablePage,
    source_path: []const u8,
    selected_layout_path: []const u8,
    reason: []const u8,
    detail: []const u8,
) void {
    const message = std.fmt.allocPrint(gpa, "HTML 4.01 Strict page '{s}': {s}{s}{s} (selected layout: {s})", .{
        page.output_path,
        reason,
        if (detail.len == 0) "" else ": ",
        detail,
        selected_layout_path,
    }) catch return;
    defer gpa.free(message);
    const d: diag.Diagnostic = .{
        .severity = .error_,
        .code = .EHTML4STRICT,
        .message = message,
        .remediation = "Use a Strict-compatible layout and content; remove raw HTML, duplicate/invalid ids, non-1 ordered-list starts, and unsupported markup",
        .source_path = source_path,
        .id = page.entity_id,
    };
    appendHtmlDiagnostic(&options, d);
    diag.printText(d, gpa);
}

fn checkHtml4Page(
    gpa: std.mem.Allocator,
    options: CompileOptions,
    page: *const DurablePage,
    bytes: []const u8,
    selected_layout_path: []const u8,
) !void {
    const finding = (try html4_strict.check(gpa, bytes)) orelse return;
    const through = bytes[0..@min(finding.offset, bytes.len)];
    const line = std.mem.count(u8, through, "\n") + 1;
    const last_newline = std.mem.lastIndexOfScalar(u8, through, '\n');
    const column = if (last_newline) |idx| through.len - idx else through.len + 1;
    const reason = try std.fmt.allocPrint(gpa, "{s} at assembled HTML {d}:{d}", .{ finding.reason, line, column });
    defer gpa.free(reason);
    reportHtml4Failure(gpa, options, page, page.source_path, selected_layout_path, reason, finding.detail);
    return error.Html4StrictFailed;
}

fn reportHtml4AssetFailure(gpa: std.mem.Allocator, options: CompileOptions, path: []const u8) void {
    const message = std.fmt.allocPrint(gpa, "HTML 4.01 Strict target contains an opaque HTML asset '{s}'", .{path}) catch return;
    defer gpa.free(message);
    const d: diag.Diagnostic = .{
        .severity = .error_,
        .code = .EHTML4STRICT,
        .message = message,
        .remediation = "Remove the HTML asset or make it a validated Boris page; only page and proof HTML are checked",
        .source_path = path,
    };
    appendHtmlDiagnostic(&options, d);
    diag.printText(d, gpa);
}

fn isOpaqueHtmlPath(path: []const u8) bool {
    const ext = std.fs.path.extension(path);
    return std.ascii.eqlIgnoreCase(ext, ".html") or
        std.ascii.eqlIgnoreCase(ext, ".htm") or
        std.ascii.eqlIgnoreCase(ext, ".xhtml");
}

/// Build the per-pass shared node maps (#726): wiki rewrite keys by entity id,
/// documentation-link rewrite by source_path. Null members let every page fall
/// back to its own per-page map exactly as before.
fn buildSharedWikiNodeMap(gpa: std.mem.Allocator, site: ?*const FrozenSite) !?wikilink.NodeMap {
    const s = site orelse return null;
    if (s.nodes.len == 0) return null;
    return try wikilink.buildNodeMap(gpa, s.nodes);
}

fn buildSharedDoclinkNodeMap(gpa: std.mem.Allocator, site: ?*const FrozenSite) !?doclink.SourceNodeMap {
    const s = site orelse return null;
    if (s.nodes.len == 0) return null;
    return try doclink.buildSourceNodeMap(gpa, s.nodes);
}

/// Render one page through the canonical prepublication body and layout-slot
/// preparation path. Returned slices live on `doc_arena`; callers must keep
/// the arena alive until they either publish or deliberately discard them.
///
/// **Caller owns Whiteboard lifecycle:** must `reset(.free_all)` only after
/// this function returns (success or error). This function never resets the
/// arena; it only allocates into it.
///
/// PageDb metadata must already be durable (from `loadAndPromote`). When
/// `render_opts.source_bytes` is provided, rendering reuses those immutable
/// bytes directly; otherwise it falls back to reading source for the body
/// only (and bumps `page_reads`). Parse views stay on the Whiteboard until
/// return.
///
/// `{{toc}}` is built from rendered body HTML (page-local; no graph required).
fn renderPageSlots(
    io: Io,
    gpa: std.mem.Allocator,
    content_dir: Io.Dir,
    page: *const DurablePage,
    layout: assemble.Layout,
    doc_arena: *std.heap.ArenaAllocator,
    options: CompileOptions,
    page_index: usize,
    render_opts: RenderOptions,
) !assemble.SlotValues {
    const arena = doc_arena.allocator();

    const source: []const u8 = render_opts.source_bytes orelse blk: {
        const loaded = if (options.sources) |sources|
            try sources.readPage(page.source_path, arena)
        else
            try source_io.readPageAlloc(io, content_dir, page.source_path, arena);
        if (options.timings) |t| t.bump(.page_reads, 1);
        break :blk loaded;
    };
    if (options.test_fail_render_at) |idx| {
        if (idx == page_index) return error.TestInjectedRenderFailure;
    }
    const html = html_body.renderSource(io, gpa, content_dir, doc_arena, source, page.source_path, page.output_path, .{
        .input_format = options.input_format,
        .nodes = if (render_opts.site) |s| s.nodes else &.{},
        .shared_node_map = render_opts.shared_node_map,
        .shared_doclink_map = render_opts.shared_doclink_map,
        .heading_index = render_opts.heading_index,
        .page_assets = render_opts.page_assets,
        .diagnostics = options.diagnostics,
        .output_profile = options.output_profile,
        .sources = options.sources,
        .include_cache = render_opts.include_cache,
    }) catch |err| {
        if (options.output_profile == .html4_strict and
            (err == error.RawHtmlNotHtml4Strict or err == error.OrderedListStartNotHtml4Strict or
                err == error.InvalidHtml4StrictId or err == error.DuplicateHtml4StrictId or
                err == error.EmptyTableNotHtml4Strict))
        {
            reportHtml4Failure(gpa, options, page, page.source_path, render_opts.selected_layout_path orelse options.layout_path, @errorName(err), "");
            return error.Html4StrictFailed;
        }
        return err;
    };

    var slots: assemble.SlotValues = .{ .content = html };
    const strict = options.output_profile == .html4_strict;

    if (layout.has_toc) {
        slots.toc = try html_toc.renderTocProfile(arena, html, strict);
    }
    if (layout.has_metadata) {
        slots.metadata = try renderMetadata(arena, page, strict);
    }
    if (layout.has_tags) {
        slots.tags = try renderTags(arena, page);
    }
    if (layout.has_page_status) {
        // Closed status names are lowercase ASCII: safe verbatim inside a
        // quoted attribute value (`<body data-status="{{page-status}}">`)
        // and in text. Unset status emits the empty string.
        slots.page_status = if (page.status) |st| st.name() else "";
    }
    if (layout.has_footer) {
        slots.footer = if (render_opts.theme) |t| t.footer() else "";
    }
    if (layout.has_asset_url) {
        const paths = layout.assetPaths();
        var hrefs = try arena.alloc([]const u8, paths.len);
        for (paths, 0..) |ap, i| {
            hrefs[i] = try identity.relativeHref(arena, page.output_path, ap);
        }
        slots.asset_hrefs = hrefs;
    }

    if (render_opts.site) |s| {
        const gi = s.indexOf(page.entity_id) orelse return error.GraphValidationFailed;
        const node = s.nodes[gi];
        if (layout.has_nav) {
            slots.nav = try html_nav.renderNavWithOptions(arena, s.nodes, s.nav, gi, page.output_path, .{
                .max_depth = layout.nav_depth,
                .scope = layout.nav_scope,
                .strict = strict,
            });
        }
        if (layout.has_breadcrumb) {
            slots.breadcrumb = try html_nav.renderBreadcrumbProfile(arena, s.nodes, s.nav, gi, page.output_path, strict);
        }
        if (layout.has_title) {
            slots.title = try html_nav.renderTitle(arena, node);
        }
        if (layout.has_children) {
            slots.children = try html_nav.renderChildrenProfile(arena, s.nodes, s.nav, gi, page.output_path, strict);
        }
        if (layout.has_parent) {
            slots.parent = try html_nav.renderParentProfile(arena, s.nodes, gi, page.output_path, strict);
        }
        if (layout.has_relations) {
            slots.relations = try html_relations.renderRelationsProfile(arena, s.nodes, gi, page.output_path, strict);
        }
        if (layout.has_backlinks) {
            slots.backlinks = try html_relations.renderBacklinksProfile(arena, s.nodes, gi, page.output_path, strict);
        }
    } else if (layout.has_nav or layout.has_breadcrumb or layout.has_title or layout.has_children or layout.has_parent or layout.has_relations or layout.has_backlinks) {
        // Layout requests graph chrome but no frozen site — treat as internal error.
        return error.GraphValidationFailed;
    }

    // Compiler-owned head output. The layout opts in via the closed `{{head}}`
    // slot; absence (or an ineligible page) leaves the slot empty so nothing
    // silently claims document verification. Standard.site and Nostr compose
    // when both are configured.
    if (layout.has_head) {
        const ss = if (render_opts.verification) |surfaces|
            try standard_site_emit.documentHeadFragment(arena, surfaces, page.entity_id)
        else
            "";
        const nostr_bytes = if (render_opts.nostr_head) |cfg|
            try nostr_emit.pageHeadFragment(arena, cfg, page)
        else
            "";
        const social = if (options.head) |cfg|
            try head_metadata.emit(arena, cfg, page, options.output_profile, options.feed)
        else
            "";
        if (options.head) |cfg| if (cfg.enabled and page.status != .draft) {
            head_metadata.rejectOwnedTagsProfile(html, options.output_profile) catch |err| {
                reportHeadFailure(gpa, options, page.source_path, page.entity_id, err);
                return err;
            };
            head_metadata.rejectOwnedTagsProfile(slots.footer, options.output_profile) catch |err| {
                reportHeadFailure(gpa, options, render_opts.selected_layout_path orelse options.layout_path, page.entity_id, err);
                return err;
            };
        };
        if (social.len == 0 and ss.len == 0) {
            slots.head = nostr_bytes;
        } else if (social.len == 0 and nostr_bytes.len == 0) {
            slots.head = ss;
        } else {
            slots.head = try std.fmt.allocPrint(arena, "{s}{s}{s}", .{ ss, nostr_bytes, social });
        }
    }

    return slots;
}

/// Render one page body through Oliver into the Whiteboard and publish HTML.
///
/// Publication is deliberately a thin wrapper over `renderPageSlots` so the
/// no-publication validator and normal HTML compiler cannot drift on source,
/// component, link, graph-chrome, TOC, metadata, footer, or asset-url rules.
pub fn renderAndPublishPage(
    io: Io,
    gpa: std.mem.Allocator,
    content_dir: Io.Dir,
    dist_dir: Io.Dir,
    page: *const DurablePage,
    layout: assemble.Layout,
    doc_arena: *std.heap.ArenaAllocator,
    options: CompileOptions,
    page_index: usize,
    render_opts_in: RenderOptions,
) !void {
    const outcome = try renderAndPublishPageOutcome(
        io,
        gpa,
        content_dir,
        dist_dir,
        page,
        layout,
        doc_arena,
        options,
        page_index,
        render_opts_in,
    );
    if (outcome == .staged_atomic) {
        if (options.timings) |t| t.bump(.stage_renames, 1);
    }
}

fn renderAndPublishPageOutcome(
    io: Io,
    gpa: std.mem.Allocator,
    content_dir: Io.Dir,
    dist_dir: Io.Dir,
    page: *const DurablePage,
    layout: assemble.Layout,
    doc_arena: *std.heap.ArenaAllocator,
    options: CompileOptions,
    page_index: usize,
    render_opts_in: RenderOptions,
) !PagePublishOutcome {
    // The compiler-owned {{head}} slot always mirrors the configured Standard.site
    // verification, so every production render path agrees with the report.
    var render_opts = render_opts_in;
    if (options.standard_site_verification) |ctx| {
        render_opts.verification = ctx.surfaces;
    }
    if (options.nostr_head) |cfg| {
        render_opts.nostr_head = cfg;
    }
    const slots = try renderPageSlots(
        io,
        gpa,
        content_dir,
        page,
        layout,
        doc_arena,
        options,
        page_index,
        render_opts,
    );

    if (options.output_profile == .html4_strict) {
        const assembled = try assemble.renderPageAlloc(doc_arena.allocator(), layout, slots);
        try checkHtml4Page(gpa, options, page, assembled, render_opts.selected_layout_path orelse options.layout_path);
    }
    const fail_publish = if (options.test_fail_publish_at) |idx| idx == page_index else false;
    if (!fail_publish) {
        if (render_opts.verified_output) |live| {
            if (live.has_digest and try assemble.matchesLayoutDigest(layout, slots, live.size, &live.raw_digest)) {
                return .reused_unchanged;
            }
        }
    }
    try assemble.writePageWithSlotsOpts(io, dist_dir, page.output_path, layout, slots, .{
        .fail_before_publish = fail_publish,
        .direct_stage = render_opts.direct_stage,
    });
    return if (render_opts.direct_stage) .staged_direct else .staged_atomic;
}

pub const CacheEntry = compile_cache.CacheEntry;
pub const CacheManifest = compile_cache.CacheManifest;
pub const ParsedCacheEntry = compile_cache.ParsedCacheEntry;
pub const ParsedCacheManifest = compile_cache.ParsedCacheManifest;

fn compareStrings(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn collectTransitIncludes(
    gpa: std.mem.Allocator,
    source: []const u8,
    dep_index: *const dependency.DependencyIndex,
    list: *std.ArrayList([]const u8),
    visited: *std.StringHashMapUnmanaged(void),
) !void {
    return compile_cache.collectTransitIncludes(gpa, source, dep_index, list, visited);
}

fn writeCacheManifest(allocator: std.mem.Allocator, writer: anytype, manifest: CacheManifest) !void {
    return compile_cache.writeCacheManifest(allocator, writer, manifest);
}

/// A content root that scans to zero pages still publishes a valid target
/// (proof, search, and theme assets) and exits 0 (#775). That success is easy
/// to misread as a populated site — most visibly when a `--timings` report
/// shows every counter at zero — so say it loudly on stderr. Mirrors the
/// publication-evidence warnings that also print under `--quiet`.
fn warnZeroPages(content_root: []const u8) void {
    if (!diag.text_suppressed.load(.unordered)) {
        std.debug.print("warning: no pages found under '{s}'; published output contains proof/search assets only\n", .{content_root});
    }
}

/// Compile and publish one HTML target under `options.dist_dir`.
/// `gpa` backs locally managed retain/scratch arenas and worker state; no
/// allocation ownership is transferred to the caller. Returns observed stats
/// or a configuration, content, I/O, rendering, or publication error. Evidence
/// refresh may fail after committed pages exist; diagnostics name that boundary.
/// See docs/contracts/html-output.md for staging and preservation semantics.
pub fn compileHtmlSite(
    io: Io,
    gpa: std.mem.Allocator,
    options: CompileOptions,
) !CompileStats {
    errdefer if (options.timings) |t| t.stopAll();
    const cwd = Io.Dir.cwd();

    validateSitemapConfig(gpa, options) catch |err| {
        if (isUsageTargetFailure(err)) reportTargetConfigFailure(&options, &.{}, 0, err);
        return err;
    };

    // 0. Lexical layout-path grammar before any open (no .. / absolute escapes).
    layout_select.validateLayoutPath(options.layout_path) catch |err| {
        const msg = try std.fmt.allocPrint(gpa, "invalid layout path {s}: {s}", .{ options.layout_path, @errorName(err) });
        defer gpa.free(msg);
        if (!diag.text_suppressed.load(.unordered)) std.debug.print("error: {s}\n", .{msg});
        appendHtmlDiagnostic(&options, .{
            .severity = .error_,
            .code = .ELAYOUTPATH,
            .message = msg,
            .remediation = diag.Code.remediationForLayout(.ELAYOUTPATH),
            .source_path = options.layout_path,
        });
        return err;
    };
    for (options.layout_rules) |rule| {
        layout_select.validateLayoutPath(rule.layout_path) catch |err| {
            const msg = try std.fmt.allocPrint(gpa, "invalid layout path {s}: {s}", .{ rule.layout_path, @errorName(err) });
            defer gpa.free(msg);
            if (!diag.text_suppressed.load(.unordered)) std.debug.print("error: {s}\n", .{msg});
            appendHtmlDiagnostic(&options, .{
                .severity = .error_,
                .code = .ELAYOUTPATH,
                .message = msg,
                .remediation = diag.Code.remediationForLayout(.ELAYOUTPATH),
                .source_path = rule.layout_path,
            });
            return err;
        };
    }

    // 1. Layout first — hard fail before any content walk on bad marker.
    var layout_arena = std.heap.ArenaAllocator.init(gpa);
    defer layout_arena.deinit();
    const layout = loadLayoutForOptions(io, cwd, options, layout_arena.allocator()) catch |err| {
        const msg = try std.fmt.allocPrint(gpa, "failed to load layout {s}: {s}", .{ options.layout_path, @errorName(err) });
        defer gpa.free(msg);
        appendHtmlDiagnostic(&options, .{
            .severity = .error_,
            .code = layoutCodeFor(err),
            .message = msg,
            .remediation = layoutLoadRemediation(options.layout_path, err),
            .source_path = options.layout_path,
        });
        return err;
    };

    // 2. Long-lived PageDb (retain arena for promoted metadata only).
    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    var db = PageDb.init(gpa, retain_arena.allocator());
    defer db.deinit();
    var retained_sources = RetainedSources.init(gpa);
    defer retained_sources.deinit();

    if (options.sources) |sources| {
        try loadAndPromoteFromProvider(io, gpa, &db, sources, options.input_format, options.timings, options.diagnostics, &retained_sources);
    } else {
        try loadAndPromoteFormatWithSources(io, gpa, &db, options.content_root, options.input_format, options.timings, options.diagnostics, &retained_sources);
    }
    if (db.len() == 0) warnZeroPages(options.content_root);

    // 3. Graph validate + freeze (shared rules with IR/RAG; Feature 6 nav).
    // Rules may select graph chrome even when the fallback layout has none.
    var site = try freezeSiteFromPageDb(gpa, &db, options.quiet, layout.has_nav or layout.has_breadcrumb or layout.has_title or layout.has_children or layout.has_parent or layout.has_relations or layout.has_backlinks or options.layout_rules.len != 0, options.timings, options.diagnostics);
    defer site.deinit();

    return compilePagesWithSiteSources(io, gpa, &db, layout, options, &site, retained_sources.items.items) catch |err| {
        // Usage-class failures no deeper phase diagnosed (static dir, sitemap /
        // feed collisions, site-url gates) get the same locus + remediation the
        // multi-target path emits; the CLI mapper only classifies the exit.
        if (isUsageTargetFailure(err) and !alreadyReportedTargetFailure(err))
            reportTargetConfigFailure(&options, &.{}, 0, err);
        return err;
    };
}

/// Shared, layout-independent fingerprint inputs built once for multi-target runs.
/// Layout path/bytes are applied per target (supports per-target layouts).
/// Owns all buffers; `dep_index` path strings live on `path_arena`.
const SharedCompileState = struct {
    gpa: std.mem.Allocator,
    path_arena: std.heap.ArenaAllocator,
    dep_index: dependency.DependencyIndex,
    doclink_materials: std.ArrayList([]const u8),
    /// Per-page immutable source bytes (parallel to PageDb). Owned by `gpa`
    /// when `owns_source_bytes` is true, or borrowed from caller-retained
    /// load/promote buffers when false.
    source_bytes: []const []const u8,
    owns_source_bytes: bool,
    /// Per-page transitive include contents in stable sorted path order. The
    /// byte buffers are **views** into `include_memo` (#760): each unique
    /// fragment is read once per build and shared across consumer pages.
    /// Only the outer per-page slices are individually GPA-owned.
    include_bytes: [][][]u8,
    /// Paths parallel to `include_bytes` (GPA-owned strings; same order).
    include_paths: [][][]u8,
    /// Unique transitive include bytes read once per build (#760); keys live
    /// on `path_arena`, values are GPA-owned.
    include_memo: std.StringHashMapUnmanaged([]u8) = .empty,

    fn deinit(self: *SharedCompileState) void {
        for (self.include_bytes) |list| self.gpa.free(list);
        self.gpa.free(self.include_bytes);
        for (self.include_paths) |list| {
            for (list) |p| self.gpa.free(p);
            self.gpa.free(list);
        }
        self.gpa.free(self.include_paths);
        var memo_it = self.include_memo.iterator();
        while (memo_it.next()) |entry| self.gpa.free(entry.value_ptr.*);
        self.include_memo.deinit(self.gpa);
        if (self.owns_source_bytes) {
            for (self.source_bytes) |b| self.gpa.free(b);
            self.gpa.free(self.source_bytes);
        }
        self.doclink_materials.deinit(self.gpa);
        self.dep_index.deinit();
        self.path_arena.deinit();
    }

    fn init(
        io: Io,
        gpa: std.mem.Allocator,
        db: *PageDb,
        content_root: []const u8,
        quiet: bool,
        input_format: identity.InputFormat,
        recorder: ?*timings.Recorder,
        sink: ?*diag.Collector,
        preloaded_sources: ?[]const []const u8,
    ) !SharedCompileState {
        const cwd = Io.Dir.cwd();
        _ = cwd;
        var content_dir = try Io.Dir.cwd().openDir(io, content_root, .{});
        defer content_dir.close(io);

        var path_arena = std.heap.ArenaAllocator.init(gpa);
        errdefer path_arena.deinit();
        const inc_alloc = path_arena.allocator();

        var dep_index = dependency.DependencyIndex.init(gpa);
        errdefer dep_index.deinit();

        var doclink_materials: std.ArrayList([]const u8) = .empty;
        errdefer doclink_materials.deinit(gpa);
        try doclink_materials.ensureTotalCapacity(gpa, db.len());

        var owned_source_bytes: ?[][]const u8 = null;
        var sources_filled: usize = 0;
        errdefer if (owned_source_bytes) |bufs| {
            for (bufs[0..sources_filled]) |s| gpa.free(s);
            gpa.free(bufs);
        };

        const source_bytes: []const []const u8 = if (preloaded_sources) |preloaded| blk: {
            std.debug.assert(preloaded.len == db.len());
            break :blk preloaded;
        } else blk: {
            const bufs = try gpa.alloc([]const u8, db.len());
            owned_source_bytes = bufs;
            for (db.items(), 0..) |p, i| {
                const src = try source_io.readPageAlloc(io, content_dir, p.source_path, gpa);
                bufs[i] = src;
                sources_filled = i + 1;
                if (recorder) |t| t.bump(.page_reads, 1);
            }
            break :blk bufs;
        };

        // F8.3: use the IR 0.2 resolver for direct parent/include/reference
        // edges. Forward include walks below derive transitive fingerprint input;
        // reverse walks later derive the affected page set.
        var dep_nodes = try gpa.alloc(graph_mod.Node, db.len());
        defer gpa.free(dep_nodes);
        for (db.items(), 0..) |p, i| {
            dep_nodes[i] = .{
                .id = p.entity_id,
                .source_path = p.source_path,
                .title = p.title,
                .parent = p.parent,
                .status = if (p.status) |s| s.name() else null,
                .tags = p.tags,
                .body_offset = p.body_offset,
            };
        }
        if (recorder) |t| t.start(.dependency_resolve);
        try pipeline.populateDependencyIndexWithOptions(io, gpa, inc_alloc, content_root, dep_nodes, &dep_index, .{
            .quiet = quiet,
            .input_format = input_format,
            .html_link_materials = &doclink_materials,
            .preloaded_sources = source_bytes,
            .recorder = recorder,
            .sink = sink,
        });
        std.debug.assert(doclink_materials.items.len == db.len());
        if (recorder) |t| t.stop(.dependency_resolve);

        const include_bytes = try gpa.alloc([][]u8, db.len());
        const include_paths = try gpa.alloc([][]u8, db.len());
        var includes_filled: usize = 0;
        errdefer {
            for (include_bytes[0..includes_filled]) |list| {
                // Byte buffers are shared memo views; only the containers are owned here.
                gpa.free(list);
            }
            gpa.free(include_bytes);
            for (include_paths[0..includes_filled]) |list| {
                for (list) |p| gpa.free(p);
                gpa.free(list);
            }
            gpa.free(include_paths);
        }

        // Memoize unique include reads per build (#760): a fragment consumed
        // by many pages is read once, and every consumer shares the bytes.
        var include_memo: std.StringHashMapUnmanaged([]u8) = .empty;
        errdefer {
            var memo_it = include_memo.iterator();
            while (memo_it.next()) |entry| gpa.free(entry.value_ptr.*);
            include_memo.deinit(gpa);
        }

        for (db.items(), 0..) |page, page_idx| {
            var transit_includes = std.ArrayList([]const u8).empty;
            defer {
                for (transit_includes.items) |inc| gpa.free(inc);
                transit_includes.deinit(gpa);
            }
            var visited_transit = std.StringHashMapUnmanaged(void).empty;
            defer visited_transit.deinit(gpa);

            try collectTransitIncludes(gpa, page.entity_id, &dep_index, &transit_includes, &visited_transit);
            std.mem.sort([]const u8, transit_includes.items, {}, compareStrings);

            var list = try gpa.alloc([]u8, transit_includes.items.len);
            var path_list = try gpa.alloc([]u8, transit_includes.items.len);
            var j: usize = 0;
            errdefer {
                // Byte views are memo-owned; only free the containers.
                gpa.free(list);
                for (path_list[0..j]) |p| gpa.free(p);
                gpa.free(path_list);
            }
            while (j < transit_includes.items.len) : (j += 1) {
                const inc_path = transit_includes.items[j];
                const bytes = blk: {
                    if (include_memo.get(inc_path)) |hit| break :blk hit;
                    const fresh = try readFileAlloc(io, content_dir, inc_path, gpa);
                    errdefer gpa.free(fresh);
                    const key = try inc_alloc.dupe(u8, inc_path);
                    try include_memo.put(gpa, key, fresh);
                    if (recorder) |t| t.bump(.include_reads, 1);
                    break :blk fresh;
                };
                list[j] = bytes;
                path_list[j] = try gpa.dupe(u8, inc_path);
            }
            include_bytes[page_idx] = list;
            include_paths[page_idx] = path_list;
            includes_filled = page_idx + 1;
        }

        return .{
            .gpa = gpa,
            .path_arena = path_arena,
            .dep_index = dep_index,
            .doclink_materials = doclink_materials,
            .source_bytes = source_bytes,
            .owns_source_bytes = owned_source_bytes != null,
            .include_bytes = include_bytes,
            .include_paths = include_paths,
            .include_memo = include_memo,
        };
    }
};

const CachedLayout = struct {
    layout: assemble.Layout,
    bytes: []u8,
    /// Theme fingerprint material for this layout (footer + its asset-url refs).
    theme_material: []u8 = &.{},
};

pub fn isContentCompileFailure(err: anyerror) bool {
    return switch (err) {
        error.GraphValidationFailed,
        error.IncludeFailed,
        error.ReferenceFailed,
        error.ParseFailed,
        error.ComponentFailed,
        error.TextileFailed,
        error.CooklangFailed,
        error.RawHtmlNotXmlWellFormed,
        error.InputFormatMismatch,
        error.LayoutMissingMarker,
        error.LayoutDuplicateMarker,
        error.LayoutUnknownMarker,
        error.LayoutInvalidNavMarker,
        error.LayoutTooManySegments,
        error.LayoutInvalidAssetUrl,
        error.LayoutTooManyAssetUrls,
        error.LayoutInvalidUtf8,
        error.AssetNotFound,
        error.AssetCollision,
        error.AssetSymlink,
        error.AssetPathEscape,
        error.AssetFailed,
        error.AssetPath,
        error.AssetMissing,
        error.AssetNotFile,
        error.AssetUnsafeSvg,
        error.LinkAuditFailed,
        error.Html4StrictFailed,
        error.InvalidHead,
        error.HeadBaseMismatch,
        error.HeadPageMissing,
        error.HeadImageMissing,
        error.HeadImageInvalid,
        error.HeadLayoutInvalid,
        error.HeadOwnedTagConflict,
        error.HeadOgpUnsupported,
        error.InvalidXml,
        error.ThemeRootMissing,
        error.InvalidThemePath,
        error.ThemeSymlink,
        error.FooterSymlink,
        error.FooterInvalidUtf8,
        error.SitemapDuplicateUrl,
        error.SitemapUrlLimitExceeded,
        error.SitemapSizeLimitExceeded,
        => true,
        // Layout-rule selection failures are usage (exit 2), not content.
        error.AmbiguousGlob,
        error.MixedThemeRoots,
        error.DuplicateSelector,
        error.InvalidLayoutPath,
        error.LayoutSelectionFailed,
        error.InvalidSiteUrl,
        error.InvalidSitemapPath,
        error.SitemapOutputCollision,
        error.SitemapSiteUrlRequired,
        error.SitemapSiteUrlWithoutOutput,
        error.AmbiguousSitemapTargets,
        error.InvalidRssPath,
        error.RssOutputCollision,
        => false,
        else => false,
    };
}

/// Usage-class (exit 2) target/configuration failures. This mirrors the usage
/// branch of the CLI's `mapHtmlError` so the multi-target wrapper can return
/// the specific error instead of collapsing it to `LayoutSelectionFailed`
/// (#1036), and so watch can label the failure without claiming I/O (#1035).
pub fn isUsageTargetFailure(err: anyerror) bool {
    return switch (err) {
        error.NoTargetsSpecified,
        error.InvalidTargetName,
        error.DuplicateTargetName,
        error.EmptyTargetDirectory,
        error.TargetOutputCollision,
        error.TargetOutputSymlink,
        error.WorkspaceEscape,
        error.MixedThemeRoots,
        error.AmbiguousGlob,
        error.DuplicateSelector,
        error.InvalidLayoutPath,
        error.LayoutSelectionFailed,
        error.InvalidSiteUrl,
        error.InvalidSitemapPath,
        error.SitemapOutputCollision,
        error.SitemapSiteUrlRequired,
        error.SitemapSiteUrlWithoutOutput,
        error.AmbiguousSitemapTargets,
        error.InvalidRssPath,
        error.RssOutputCollision,
        error.StaticDirMissing,
        error.StaticDirNotDirectory,
        error.StaticSymlink,
        error.StaticPathUnsafe,
        error.StaticPathCollision,
        => true,
        else => false,
    };
}

/// True when the deeper compile phase already printed the prose line and
/// appended the structured diagnostic for this failure (graph/include/wiki/
/// component faults, per-page layout selection, head metadata). Aggregate
/// wrappers and the CLI mapper must not report it a second time (#1036).
fn alreadyReportedTargetFailure(err: anyerror) bool {
    return err == error.IncludeFailed or err == error.ReferenceFailed or
        err == error.Html4StrictFailed or err == error.ComponentFailed or
        err == error.RawHtmlNotXmlWellFormed or err == error.CooklangFailed or
        err == error.GraphValidationFailed or err == error.AmbiguousGlob or
        err == error.DuplicateSelector or err == error.MixedThemeRoots or
        err == error.LayoutSelectionFailed or head_metadata.isFailure(err);
}

/// Emit the prose line and structured diagnostic for a target-configuration
/// failure raised before per-target compilation begins — the target
/// declaration checks (collision, workspace escape, symlink), the sitemap /
/// site-url gate, and the ambiguous-sitemap-targets guard — plus the
/// single-target path's undiagnosed usage failures. `spec_index <
/// targets.len` names the offending declaration; otherwise the failure is
/// global. The CLI mapper classifies the exit code only — the cause is
/// emitted here, once (#1035/#1036).
fn reportTargetConfigFailure(
    options: *const CompileOptions,
    targets: []const target_mod.TargetSpec,
    spec_index: usize,
    err: anyerror,
) void {
    const plan: ?target_mod.TargetPlan = if (spec_index < targets.len) blk: {
        const spec = targets[spec_index];
        break :blk .{
            .name = spec.name,
            .output_dir = spec.output_dir,
            .resolved_output_dir = "",
            .layout_path = target_mod.effectiveLayout(spec, options.layout_path),
            .layout_rules = spec.layout_rules,
            .html_profile = spec.html_profile,
            .head = spec.head,
            .feed = spec.feed,
        };
    } else null;
    var rem_buf: [1024]u8 = undefined;
    const locus = targetFailureLocus(err, plan, options.*, &rem_buf);
    var msg_buf: [512]u8 = undefined;
    const msg = if (plan) |p|
        std.fmt.bufPrint(&msg_buf, "invalid configuration for target '{s}': {s}", .{ p.name, @errorName(err) }) catch @errorName(err)
    else
        std.fmt.bufPrint(&msg_buf, "invalid target configuration: {s}", .{@errorName(err)}) catch @errorName(err);
    if (!diag.text_suppressed.load(.unordered)) {
        std.debug.print("error: {s}\n", .{msg});
        if (targets.len > 0) {
            std.debug.print("configured targets (canonical order):\n", .{});
            target_mod.printTargetConfigLines(targets, options.layout_path);
        }
    }
    appendHtmlDiagnostic(options, .{
        .severity = .error_,
        .code = locus.code,
        .message = msg,
        .remediation = locus.remediation,
        .source_path = locus.source_path,
    });
}

/// Orchestrate multiple HTML build targets with complete isolation and sorted sequence.
/// Enforces validate-all-first, single discovery, then sequential rendering.
/// Returns a content or I/O sentinel matching the aggregate target failures.
///
/// `targets` may be a subset (watch selective fan-out). `base_options.layout_path` is the
/// global default used when a target has no layout override.
pub fn compileHtmlSiteMulti(
    io: Io,
    gpa: std.mem.Allocator,
    targets: []const target_mod.TargetSpec,
    base_options: CompileOptions,
) !CompileStats {
    errdefer if (base_options.timings) |t| t.stopAll();
    if (base_options.sitemap_path != null and targets.len > 1) {
        reportTargetConfigFailure(&base_options, targets, targets.len, error.AmbiguousSitemapTargets);
        return error.AmbiguousSitemapTargets;
    }
    validateSitemapConfig(gpa, base_options) catch |err| {
        if (isUsageTargetFailure(err)) reportTargetConfigFailure(&base_options, targets, targets.len, err);
        return err;
    };

    // Declaration failures return before any per-target compile begins, so
    // emit the same locus diagnostic the per-target wrapper produces — the
    // CLI mapper classifies the exit and never re-prints the cause (#1036).
    var failed_spec: usize = targets.len;
    const plans = target_mod.validateTargets(io, gpa, targets, .{
        .workspace_root = base_options.workspace_root,
        .content_root = base_options.content_root,
        .layout_path = base_options.layout_path,
        .failure_index = &failed_spec,
    }) catch |err| {
        if (isUsageTargetFailure(err)) reportTargetConfigFailure(&base_options, targets, failed_spec, err);
        return err;
    };
    defer {
        for (plans) |plan| gpa.free(plan.resolved_output_dir);
        gpa.free(plans);
    }

    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    var db = PageDb.init(gpa, retain_arena.allocator());
    defer db.deinit();
    var retained_sources = RetainedSources.init(gpa);
    defer retained_sources.deinit();

    try loadAndPromoteFormatWithSources(io, gpa, &db, base_options.content_root, base_options.input_format, base_options.timings, base_options.diagnostics, &retained_sources);
    if (db.len() == 0) warnZeroPages(base_options.content_root);

    // Shared graph freeze once for all targets (Feature 6). Always compute nav
    // material; fingerprint mixes it in only when a layout has `{{nav}}`.
    var site = try freezeSiteFromPageDb(gpa, &db, base_options.quiet, true, base_options.timings, base_options.diagnostics);
    defer site.deinit();

    // Shared content/include fingerprint inputs once for all targets.
    var shared = try SharedCompileState.init(io, gpa, &db, base_options.content_root, base_options.quiet, base_options.input_format, base_options.timings, base_options.diagnostics, retained_sources.items.items);
    defer shared.deinit();

    try preflightValidateLayouts(gpa, plans, &db, base_options);

    // Layout templates cached by path (per-target layouts share the same arena).
    var layout_arena = std.heap.ArenaAllocator.init(gpa);
    defer layout_arena.deinit();
    var layout_cache: std.StringHashMapUnmanaged(CachedLayout) = .empty;
    defer layout_cache.deinit(gpa);

    var any_failed = false;
    var any_io_failed = false;
    var any_usage_failed = false;
    var first_usage_err: ?anyerror = null;
    // Aggregate page statistics across targets (watch `--watch-json` reports
    // the total written for the initial build; rebuild values are optional).
    var total_stats: CompileStats = .{};
    for (plans) |plan| {
        const load_failed = try loadLayoutsForPlan(io, gpa, plan, &layout_cache, layout_arena.allocator(), &base_options, &any_failed, &any_io_failed);
        if (load_failed) continue;

        if (compileOneTarget(io, gpa, &db, plan, base_options, &shared, &site, &layout_cache)) |st| {
            total_stats.pages_written += st.pages_written;
            total_stats.pages_rendered += st.pages_rendered;
            total_stats.pages_reused += st.pages_reused;
            total_stats.pages_attempted += st.pages_attempted;
            if (st.peak_whiteboard_capacity > total_stats.peak_whiteboard_capacity) {
                total_stats.peak_whiteboard_capacity = st.peak_whiteboard_capacity;
            }
            if (st.last_reset_capacity > total_stats.last_reset_capacity) {
                total_stats.last_reset_capacity = st.last_reset_capacity;
            }
        } else |err| {
            if (!alreadyReportedTargetFailure(err)) {
                if (!diag.text_suppressed.load(.unordered)) std.debug.print("error: target '{s}' compilation failed: {s}\n", .{ plan.name, @errorName(err) });
                const msg = try std.fmt.allocPrint(gpa, "target '{s}' compilation failed: {s}", .{ plan.name, @errorName(err) });
                defer gpa.free(msg);
                var rem_buf: [1024]u8 = undefined;
                const locus = targetFailureLocus(err, plan, base_options, &rem_buf);
                appendHtmlDiagnostic(&base_options, .{
                    .severity = .error_,
                    .code = locus.code,
                    .message = msg,
                    .remediation = locus.remediation,
                    .source_path = locus.source_path,
                });
            }
            any_failed = true;
            if (isUsageTargetFailure(err)) {
                any_usage_failed = true;
                if (first_usage_err == null) first_usage_err = err;
            } else {
                any_io_failed = any_io_failed or !isContentCompileFailure(err);
            }
            if (base_options.timings) |t| t.stopAll();
            continue;
        }
    }

    // Free layout bytes (arena owns Layout views into raw; bytes are GPA).
    var it = layout_cache.iterator();
    while (it.next()) |entry| {
        gpa.free(entry.value_ptr.bytes);
        if (entry.value_ptr.theme_material.len > 0) gpa.free(entry.value_ptr.theme_material);
    }

    if (any_failed) {
        // Usage-class failures keep their specific error name so the CLI and
        // the --report diagnostic blame the real locus (static dir, sitemap
        // path, target configuration), not layout selection (#1036).
        if (any_usage_failed) return first_usage_err orelse error.LayoutSelectionFailed;
        if (any_io_failed) return error.MultiTargetIoFailed;
        return error.MultiTargetCompilationFailed;
    }
    return total_stats;
}

fn preflightValidateLayouts(
    gpa: std.mem.Allocator,
    plans: []const target_mod.TargetPlan,
    db: *const PageDb,
    base_options: CompileOptions,
) !void {
    for (plans) |plan| {
        target_mod.rejectMixedThemeRoots(plan.layout_path, plan.layout_rules) catch |err| {
            if (!diag.text_suppressed.load(.unordered)) std.debug.print("error: target '{s}' mixed theme roots in layout rules: {s}\n", .{ plan.name, @errorName(err) });
            const msg = try std.fmt.allocPrint(gpa, "target '{s}' mixed theme roots in layout rules: {s}", .{ plan.name, @errorName(err) });
            defer gpa.free(msg);
            appendHtmlDiagnostic(&base_options, .{
                .severity = .error_,
                .code = .ELAYOUTRULE,
                .message = msg,
                .remediation = diag.Code.remediationForLayout(.ELAYOUTRULE),
                .source_path = plan.layout_path,
            });
            return error.MixedThemeRoots;
        };
        for (db.items()) |page| {
            _ = layout_select.selectLayout(page.entity_id, page.role, plan.layout_rules, plan.layout_path) catch |err| {
                if (!diag.text_suppressed.load(.unordered)) std.debug.print("error: target '{s}' layout selection failed for '{s}': {s}\n", .{
                    plan.name,
                    page.entity_id,
                    @errorName(err),
                });
                const msg = try std.fmt.allocPrint(gpa, "layout selection failed for '{s}': {s}", .{ page.entity_id, @errorName(err) });
                defer gpa.free(msg);
                appendHtmlDiagnostic(&base_options, .{
                    .severity = .error_,
                    .code = layoutCodeFor(err),
                    .message = msg,
                    .remediation = diag.Code.remediationForLayout(layoutCodeFor(err)),
                    .source_path = plan.layout_path,
                    .id = page.entity_id,
                });
                return switch (err) {
                    error.AmbiguousGlob => error.AmbiguousGlob,
                    error.DuplicateSelector => error.DuplicateSelector,
                    else => error.LayoutSelectionFailed,
                };
            };
        }
    }
}

fn loadLayoutsForPlan(
    io: Io,
    gpa: std.mem.Allocator,
    plan: target_mod.TargetPlan,
    layout_cache: *std.StringHashMapUnmanaged(CachedLayout),
    layout_arena: std.mem.Allocator,
    base_options: *const CompileOptions,
    any_failed: *bool,
    any_io_failed: *bool,
) !bool {
    const cwd = try openLayoutWorkspace(io, base_options.workspace_root);
    defer if (base_options.workspace_root != null) cwd.close(io);
    const declared = layout_select.collectDeclaredLayouts(gpa, plan.layout_path, plan.layout_rules) catch {
        any_failed.* = true;
        any_io_failed.* = true;
        return true;
    };
    defer gpa.free(declared);

    for (declared) |lp| {
        const gop = try layout_cache.getOrPut(gpa, lp);
        if (gop.found_existing) continue;
        const layout = loadLayoutOnce(io, cwd, lp, layout_arena) catch |err| {
            // The --html-layout escape hatch applies only when the missing
            // path is the target fallback, not a rule-declared layout (#1113).
            const remediation = if (std.mem.eql(u8, lp, plan.layout_path))
                layoutLoadRemediation(lp, err)
            else
                diag.Code.remediationForLayout(layoutCodeFor(err));
            if (!diag.text_suppressed.load(.unordered)) std.debug.print("error: target '{s}' failed to load layout {s}: {s} [{s}]\n", .{ plan.name, lp, @errorName(err), remediation });
            const msg = try std.fmt.allocPrint(gpa, "failed to load layout {s}: {s}", .{ lp, @errorName(err) });
            defer gpa.free(msg);
            appendHtmlDiagnostic(base_options, .{
                .severity = .error_,
                .code = layoutCodeFor(err),
                .message = msg,
                .remediation = remediation,
                .source_path = lp,
            });
            any_failed.* = true;
            any_io_failed.* = any_io_failed.* or !isContentCompileFailure(err);
            _ = layout_cache.remove(lp);
            return true;
        };
        const bytes = readFileAlloc(io, cwd, lp, gpa) catch |err| {
            if (!diag.text_suppressed.load(.unordered)) std.debug.print("error: target '{s}' failed to read layout {s}: {s}\n", .{ plan.name, lp, @errorName(err) });
            const msg = try std.fmt.allocPrint(gpa, "failed to read layout {s}: {s}", .{ lp, @errorName(err) });
            defer gpa.free(msg);
            appendHtmlDiagnostic(base_options, .{
                .severity = .error_,
                .code = .EIO,
                .message = msg,
                .remediation = "Check the layout path spelling and file permissions",
                .source_path = lp,
            });
            any_failed.* = true;
            any_io_failed.* = true;
            _ = layout_cache.remove(lp);
            return true;
        };
        gop.value_ptr.* = .{ .layout = layout, .bytes = bytes };
    }
    return false;
}

fn compileOneTarget(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    plan: target_mod.TargetPlan,
    base_options: CompileOptions,
    shared: *const SharedCompileState,
    site: *const FrozenSite,
    layout_cache: *std.StringHashMapUnmanaged(CachedLayout),
) !CompileStats {
    const cached = layout_cache.get(plan.layout_path).?;
    var target_options = base_options;
    target_options.target_name = plan.name;
    target_options.dist_dir = plan.output_dir;
    target_options.layout_path = plan.layout_path;
    target_options.layout_rules = plan.layout_rules;
    target_options.output_profile = plan.html_profile orelse base_options.output_profile;
    target_options.head = plan.head;
    target_options.feed = plan.feed;
    return try compilePagesWithSharedAndSite(io, gpa, db, cached.layout, target_options, shared, cached.bytes, site);
}

/// Run the canonical HTML source/target prepublication phases without writing
/// a site, stage tree, cache, structured projection, or publication evidence.
/// Target path isolation still observes the selected output paths so a later
/// build cannot disagree about configuration safety.
pub fn validateHtmlSiteMulti(
    io: Io,
    gpa: std.mem.Allocator,
    targets: []const target_mod.TargetSpec,
    base_options: CompileOptions,
) !void {
    var validation_options = base_options;
    validation_options.validation_only = true;
    validation_options.incremental = false;
    validation_options.jobs = 1;
    _ = compileHtmlSiteMulti(io, gpa, targets, validation_options) catch |err| return err;
}

fn openLayoutWorkspace(io: Io, root: ?[]const u8) !Io.Dir {
    return if (root) |path| try Io.Dir.cwd().openDir(io, path, .{}) else Io.Dir.cwd();
}

const ParallelContext = struct {
    gpa: std.mem.Allocator,
    io: Io,
    content_dir: Io.Dir,
    dist_dir: Io.Dir,
    db: *PageDb,
    /// Per-page selected layout (parallel to PageDb).
    page_layouts: []const assemble.Layout,
    page_sel_paths: []const []const u8,
    /// Immutable preloaded source bytes (parallel to PageDb). Workers read
    /// exclusively from these slices and never perform fallback disk reads.
    source_bytes: []const []const u8,
    options: CompileOptions,
    is_dirty: []const bool,
    verified_outputs: []const VerifiedPageOutput,
    /// Per-page staged flag written exclusively by the worker owning `page_index`.
    page_staged: []bool,
    site: ?*const FrozenSite,
    /// Immutable after workers start; concurrent read-only map access is safe.
    shared_node_map: ?*const wikilink.NodeMap = null,
    shared_doclink_map: ?*const doclink.SourceNodeMap = null,
    heading_index: ?*const wikilink.HeadingIndex,
    theme: ?*const theme_mod.ThemeBundle,
    content_assets: ?*const content_asset.SiteAssetInventory = null,
    /// Build-scoped include expansion memo (#760); internally locked, so
    /// concurrent workers may share it for the whole parallel pass.
    include_cache: ?*include_mod.IncludeCache = null,

    // Thread coordination
    mutex: std.Io.Mutex = std.Io.Mutex.init,
    next_page_index: usize = 0,
    shared_error: ?anyerror = null,

    // Statistics (mutex-protected)
    pages_written: usize = 0,
    staged_page_writes: u64 = 0,
    unchanged_page_reuses: u64 = 0,
    intra_stage_renames: u64 = 0,
    peak_whiteboard_capacity: usize = 0,
};

fn parallelWorker(ctx: *ParallelContext) void {
    var doc_arena = std.heap.ArenaAllocator.init(ctx.gpa);
    defer doc_arena.deinit();

    while (true) {
        ctx.mutex.lockUncancelable(ctx.io);
        if (ctx.shared_error != null) {
            ctx.mutex.unlock(ctx.io);
            break;
        }

        if (ctx.next_page_index >= ctx.db.len()) {
            ctx.mutex.unlock(ctx.io);
            break;
        }

        const page_index = ctx.next_page_index;
        ctx.next_page_index += 1;
        ctx.mutex.unlock(ctx.io);

        if (ctx.is_dirty[page_index]) {
            const page = &ctx.db.items()[page_index];
            const page_assets: ?*const content_asset.PageAssetBundle = if (ctx.content_assets) |inv|
                &inv.pages[page_index]
            else
                null;
            const outcome = renderAndPublishPageOutcome(
                ctx.io,
                ctx.gpa,
                ctx.content_dir,
                ctx.dist_dir,
                page,
                ctx.page_layouts[page_index],
                &doc_arena,
                ctx.options,
                page_index,
                .{
                    .site = ctx.site,
                    .selected_layout_path = ctx.page_sel_paths[page_index],
                    .shared_node_map = ctx.shared_node_map,
                    .shared_doclink_map = ctx.shared_doclink_map,
                    .heading_index = ctx.heading_index,
                    .theme = ctx.theme,
                    .page_assets = page_assets,
                    .include_cache = ctx.include_cache,
                    .source_bytes = ctx.source_bytes[page_index],
                    .direct_stage = true,
                    .verified_output = &ctx.verified_outputs[page_index],
                },
            ) catch |err| {
                ctx.mutex.lockUncancelable(ctx.io);
                if (ctx.shared_error == null) {
                    ctx.shared_error = err;
                }
                ctx.mutex.unlock(ctx.io);
                _ = doc_arena.reset(.free_all);
                break;
            };

            ctx.page_staged[page_index] = (outcome != .reused_unchanged);
            const cap = doc_arena.queryCapacity();
            ctx.mutex.lockUncancelable(ctx.io);
            switch (outcome) {
                .staged_direct => {
                    ctx.pages_written += 1;
                    ctx.staged_page_writes += 1;
                },
                .staged_atomic => {
                    ctx.pages_written += 1;
                    ctx.staged_page_writes += 1;
                    ctx.intra_stage_renames += 1;
                },
                .reused_unchanged => ctx.unchanged_page_reuses += 1,
            }
            if (cap > ctx.peak_whiteboard_capacity) {
                ctx.peak_whiteboard_capacity = cap;
            }
            ctx.mutex.unlock(ctx.io);
        }

        _ = doc_arena.reset(.free_all);
    }
}

/// Compile already-promoted PageDb pages to HTML under `options.dist_dir`.
///
/// `db` strings must outlive this call (retain arena). Whiteboard is local.
/// Builds fingerprint inputs locally (single-target path).
/// Prefer `compilePagesWithSite` when a frozen graph is available.
pub fn compilePages(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    layout: assemble.Layout,
    options: CompileOptions,
) !CompileStats {
    // Content-only layouts can compile without graph chrome; still freeze so
    // invalid parents fail loud on the HTML path.
    // Rules may select graph chrome even when the fallback layout has none.
    var site = try freezeSiteFromPageDb(gpa, db, options.quiet, layout.has_nav or layout.has_breadcrumb or layout.has_title or layout.has_children or layout.has_parent or layout.has_relations or layout.has_backlinks or options.layout_rules.len != 0, options.timings, options.diagnostics);
    defer site.deinit();
    return compilePagesWithSite(io, gpa, db, layout, options, &site);
}

/// Compile `db` using a caller-frozen graph and layout. Borrow all inputs for
/// this call, read layout fingerprint bytes locally, and return compile stats.
/// Propagates file, content, rendering, publication, and allocation failures.
pub fn compilePagesWithSite(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    layout: assemble.Layout,
    options: CompileOptions,
    site: *const FrozenSite,
) !CompileStats {
    return compilePagesWithSiteSources(io, gpa, db, layout, options, site, null);
}

fn compilePagesWithSiteSources(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    layout: assemble.Layout,
    options: CompileOptions,
    site: *const FrozenSite,
    preloaded_sources: ?[]const []const u8,
) !CompileStats {
    const layout_bytes = try readFileAlloc(io, Io.Dir.cwd(), options.layout_path, gpa);
    defer gpa.free(layout_bytes);
    return compilePagesInner(io, gpa, db, layout, options, null, layout_bytes, site, preloaded_sources);
}

/// Like `compilePages` but reuses shared content/include fingerprint inputs
/// (multi-target path: prepare once, render each target with its layout bytes).
pub fn compilePagesWithShared(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    layout: assemble.Layout,
    options: CompileOptions,
    shared: *const SharedCompileState,
    layout_bytes: []const u8,
) !CompileStats {
    // Rules may select graph chrome even when the fallback layout has none.
    var site = try freezeSiteFromPageDb(gpa, db, options.quiet, layout.has_nav or layout.has_breadcrumb or layout.has_title or layout.has_children or layout.has_parent or layout.has_relations or layout.has_backlinks or options.layout_rules.len != 0, options.timings, options.diagnostics);
    defer site.deinit();
    return compilePagesInner(io, gpa, db, layout, options, shared, layout_bytes, &site, null);
}

/// Compile one target while borrowing shared fingerprint inputs, layout bytes,
/// and a frozen graph prepared by the caller. All inputs must outlive the
/// call. Errors and output preservation match `compilePagesWithSite`.
pub fn compilePagesWithSharedAndSite(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    layout: assemble.Layout,
    options: CompileOptions,
    shared: *const SharedCompileState,
    layout_bytes: []const u8,
    site: *const FrozenSite,
) !CompileStats {
    return compilePagesInner(io, gpa, db, layout, options, shared, layout_bytes, site, null);
}

fn fingerprintHex(fp_bytes: [32]u8, gpa: std.mem.Allocator) ![]u8 {
    return compile_cache.fingerprintHex(fp_bytes, gpa);
}

pub const HEADING_HARVEST_FORMAT = compile_heading.HEADING_HARVEST_FORMAT;
const ParsedHeadingHarvestEntry = compile_heading.ParsedHeadingHarvestEntry;
const ParsedHeadingHarvest = compile_heading.ParsedHeadingHarvest;
const HeadingHarvestWriteEntry = compile_heading.HeadingHarvestWriteEntry;
const HeadingHarvestSnapshot = compile_heading.HeadingHarvestSnapshot;

fn writeHeadingHarvestCache(allocator: std.mem.Allocator, writer: anytype, entries: []const HeadingHarvestWriteEntry) !void {
    return compile_heading.writeHeadingHarvestCache(allocator, writer, entries);
}

/// Harvest Oliver-rendered heading ids for pages that are wiki-fragment targets.
/// Reuses the same pre-render + Oliver body pipeline as publish (no second slugger).
/// Wiki fragments are emitted but not validated here (index bootstrapping).
/// When no fragment links exist, returns an empty index (no render work).
///
/// When `harvest_keys` is non-null (incremental), each page's derived
/// resolution-aware harvest key can match entries in `prior_harvest` and skip
/// Oliver rendering (#58).
fn buildSiteHeadingIndex(
    io: Io,
    gpa: std.mem.Allocator,
    content_dir: Io.Dir,
    db: *const PageDb,
    site: *const FrozenSite,
    shared: *const SharedCompileState,
    input_format: identity.InputFormat,
    prior_harvest: ?*const ParsedHeadingHarvest,
    harvest_keys: ?[]const cache.HeadingHarvestKey,
    page_fragment_hits: ?[]const std.ArrayList(wikilink.IdLoc),
    recorder: ?*timings.Recorder,
    sink: ?*diag.Collector,
    include_cache: ?*include_mod.IncludeCache,
) !struct { wikilink.HeadingIndex, HeadingHarvestSnapshot } {
    return compile_heading.buildSiteHeadingIndex(
        io,
        gpa,
        content_dir,
        db.items(),
        site.nodes,
        shared.source_bytes,
        shared.include_bytes,
        shared.include_paths,
        input_format,
        prior_harvest,
        harvest_keys,
        page_fragment_hits,
        recorder,
        sink,
        include_cache,
    );
}

fn expandDirtySet(
    gpa: std.mem.Allocator,
    is_dirty: []bool,
    pages: []const DurablePage,
    nodes: []const graph_mod.Node,
    dep_index: *const dependency.DependencyIndex,
) !void {
    return compile_cache.expandDirtySet(gpa, is_dirty, pages, nodes, dep_index);
}

/// Sibling staging directory for a target: `{dist_dir}.boris-stage`.
fn stageRelForDist(gpa: std.mem.Allocator, dist_dir: []const u8) ![]u8 {
    return compile_cache.stageRelForDist(gpa, dist_dir);
}

const sitemap_ownership_path = compile_cache.sitemap_ownership_path;

const PriorSitemapOwnership = compile_cache.PriorSitemapOwnership;

fn readPriorSitemapOwnership(
    io: Io,
    gpa: std.mem.Allocator,
    dist_dir: Io.Dir,
    output_reads_counter: ?*u64,
) !PriorSitemapOwnership {
    return compile_cache.readPriorSitemapOwnershipCounted(io, gpa, dist_dir, output_reads_counter);
}

fn stageSitemapOwnership(
    io: Io,
    stage_dir: Io.Dir,
    current_path: ?[]const u8,
) !void {
    return compile_cache.stageSitemapOwnership(io, stage_dir, current_path);
}

fn ensureValidParentDirs(io: Io, final_dir: Io.Dir, parent_rel: []const u8) !void {
    return compile_stage.ensureValidParentDirs(io, final_dir, parent_rel);
}

fn publishStageFile(
    io: Io,
    source_dir: Io.Dir,
    source_path: []const u8,
    final_dir: Io.Dir,
    final_path: []const u8,
) !void {
    return compile_stage.publishStageFile(io, source_dir, source_path, final_dir, final_path);
}

/// Compare publication paths, treating slash directions as equivalent.
pub fn publishPathsEqual(left: []const u8, right: []const u8) bool {
    // Delegated to compile_stage's internal helper; kept for any direct callers.
    if (left.len != right.len) return false;
    for (left, right) |left_byte, right_byte| {
        if (left_byte == right_byte) continue;
        if ((left_byte == '/' and right_byte == '\\') or (left_byte == '\\' and right_byte == '/')) continue;
        return false;
    }
    return true;
}

/// Publish staged files into `final_dir`, skipping `deferred_path` when set.
/// Borrow both handles and the path; `gpa` owns temporary walk storage.
/// Propagate walk/read/write failures. Atomicity is per file, not per tree;
/// see docs/contracts/html-output.md.
pub fn publishStageTree(
    io: Io,
    gpa: std.mem.Allocator,
    stage_dir: Io.Dir,
    final_dir: Io.Dir,
    deferred_path: ?[]const u8,
) !void {
    return compile_stage.publishStageTree(io, gpa, stage_dir, final_dir, deferred_path);
}

/// Complete the source/compiler validity work for one selected HTML target
/// without creating or mutating its output tree.
///
/// Every operation here is also an existing normal-compile operation: heading
/// harvest and page rendering use the same body/Oliver path, while layout slots,
/// graph chrome, theme assets, content-local assets, and sitemap bytes use the
/// same typed helpers as publication. Rendered bytes are deliberately
/// discarded; search, output link audit, inventories, checks, claims, Touch
/// Atlas, and Proof Pack remain publication phases.
/// Append `d` to the optional HTML-path diagnostic collector (OOM-safe).
fn appendHtmlDiagnostic(options: *const CompileOptions, d: diag.Diagnostic) void {
    if (options.diagnostics) |sink| sink.append(d);
}

/// Diagnostic locus for a per-target compile failure (#1036). Usage-class
/// errors (static dir, sitemap, site URL, target configuration) name the
/// offending declaration — not the layout that never failed. `rem_buf` backs
/// any formatted remediation until the caller's collector copies it.
const TargetFailureLocus = struct {
    code: diag.Code,
    remediation: []const u8,
    source_path: []const u8,
};

fn targetFailureLocus(
    err: anyerror,
    plan: ?target_mod.TargetPlan,
    options: CompileOptions,
    rem_buf: []u8,
) TargetFailureLocus {
    const fmt = struct {
        fn print(buf: []u8, comptime f: []const u8, args: anytype) []const u8 {
            return std.fmt.bufPrint(buf, f, args) catch "Fix the target configuration and retry the build";
        }
    }.print;
    // Declaration-phase failures have no plan yet (and the raw single-target
    // path never builds one); fall back to the shared options so the locus
    // still names the effective layout/feed (#1036).
    const p: target_mod.TargetPlan = plan orelse .{
        .name = options.target_name,
        .output_dir = options.dist_dir,
        .resolved_output_dir = "",
        .layout_path = options.layout_path,
        .layout_rules = options.layout_rules,
        .html_profile = options.output_profile,
        .head = options.head,
        .feed = options.feed,
    };
    const static_dir = options.static_dir orelse "";
    const sitemap_path = options.sitemap_path orelse "";
    // The RSS feed path is declared per target (`rss.path`), not on the shared
    // options, so its locus comes from the failing target plan (#1036).
    const rss_path = if (p.feed) |feed| feed.path else "";
    return switch (err) {
        error.RssOutputCollision => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Choose an rss.path that does not collide with a page or asset output; \"{s}\" is taken", .{rss_path}),
            .source_path = rss_path,
        },
        error.InvalidRssPath => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Use a target-root-relative rss.path; \"{s}\" is not allowed", .{rss_path}),
            .source_path = rss_path,
        },
        error.NoTargetsSpecified => .{
            .code = .EUSAGE,
            .remediation = "Declare at least one HTML target (--target or a profile targets[] entry)",
            .source_path = "",
        },
        error.InvalidTargetName => .{
            .code = .EUSAGE,
            .remediation = "Use letters, digits, '-', '_' and '.' for target names; \".\" and \"..\" are not allowed",
            .source_path = "",
        },
        error.DuplicateTargetName => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Give each target a unique name; \"{s}\" is declared more than once", .{p.name}),
            .source_path = "",
        },
        error.EmptyTargetDirectory => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Give target '{s}' a non-empty output directory", .{p.name}),
            .source_path = "",
        },
        error.TargetOutputCollision => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Move target '{s}' output \"{s}\" so it does not nest with the content root, a layout path, or another target output", .{ p.name, p.output_dir }),
            .source_path = p.output_dir,
        },
        error.TargetOutputSymlink => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Remove the symlink at \"{s}\" or choose a different output directory for target '{s}'", .{ p.output_dir, p.name }),
            .source_path = p.output_dir,
        },
        error.WorkspaceEscape => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Move target '{s}' output \"{s}\" inside the workspace root", .{ p.name, p.output_dir }),
            .source_path = p.output_dir,
        },
        error.StaticDirMissing => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Create the static directory \"{s}\" or drop --static-dir", .{static_dir}),
            .source_path = static_dir,
        },
        error.StaticDirNotDirectory => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Point --static-dir at a directory; \"{s}\" is not one", .{static_dir}),
            .source_path = static_dir,
        },
        error.StaticSymlink => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Remove the symlink under static directory \"{s}\"; static entries must be regular files", .{static_dir}),
            .source_path = static_dir,
        },
        error.StaticPathUnsafe => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Remove the unsafe path under static directory \"{s}\"", .{static_dir}),
            .source_path = static_dir,
        },
        error.StaticPathCollision => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Rename the colliding entry under static directory \"{s}\" so it does not shadow a page or asset output", .{static_dir}),
            .source_path = static_dir,
        },
        error.SitemapOutputCollision => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Choose a --sitemap-path that does not collide with a page or asset output; \"{s}\" is taken", .{sitemap_path}),
            .source_path = sitemap_path,
        },
        error.InvalidSitemapPath => .{
            .code = .EUSAGE,
            .remediation = fmt(rem_buf, "Use a target-root-relative sitemap path; \"{s}\" is not allowed", .{sitemap_path}),
            .source_path = sitemap_path,
        },
        error.SitemapSiteUrlRequired => .{
            .code = .EUSAGE,
            .remediation = "Pass --site-url with the absolute base URL the sitemap publishes under",
            .source_path = sitemap_path,
        },
        error.SitemapSiteUrlWithoutOutput => .{
            .code = .EUSAGE,
            .remediation = "Enable --sitemap (or a target sitemap) when passing --site-url",
            .source_path = "",
        },
        error.AmbiguousSitemapTargets => .{
            .code = .EUSAGE,
            .remediation = "Set the sitemap path on one target's profile instead of across multiple targets",
            .source_path = "",
        },
        error.InvalidSiteUrl => .{
            .code = .EUSAGE,
            .remediation = "Pass an absolute http(s) --site-url",
            .source_path = "",
        },
        else => .{
            .code = layoutCodeFor(err),
            .remediation = diag.Code.remediationForLayout(layoutCodeFor(err)),
            .source_path = p.layout_path,
        },
    };
}

/// Remediation for a failed *fallback* layout load. A FileNotFound on the
/// product default means the site ships another theme and never selected a
/// layout (archetype trees carry no themes/boris), so name the --html-layout
/// escape hatch (#1113); every other failure keeps the code-table text.
/// Callers pass rule-declared paths only when they are also the target
/// fallback — a missing rule layout is not fixed by --html-layout.
fn layoutLoadRemediation(path: []const u8, err: anyerror) []const u8 {
    if (err == error.FileNotFound and std.mem.eql(u8, path, default_layout_path)) {
        return "The default layout path assumes the shipped themes/boris theme; pass --html-layout PATH to select an existing template";
    }
    return diag.Code.remediationForLayout(layoutCodeFor(err));
}

/// Stable diagnostic code for layout/theme load failures.
pub fn layoutCodeFor(err: anyerror) diag.Code {
    return switch (err) {
        error.AssetBackslashName => .EASSET,
        error.LayoutMissingMarker => .ELAYOUTMISSINGMARKER,
        error.LayoutUnknownMarker => .ELAYOUTUNKNOWNMARKER,
        error.LayoutInvalidNavMarker, error.InvalidNavMarker => .ELAYOUTNAVDEPTH,
        error.LayoutDuplicateMarker => .ELAYOUTDUPLICATEMARKER,
        error.LayoutInvalidAssetUrl => .ELAYOUTASSET,
        error.LayoutTooManyAssetUrls => .ELAYOUTASSET,
        error.InvalidLayoutPath => .ELAYOUTPATH,
        error.AmbiguousGlob,
        error.DuplicateSelector,
        error.EmptySelector,
        error.InvalidSelector,
        error.UnknownSelectorKind,
        error.RuleLimitExceeded,
        error.LayoutSelectionFailed,
        error.MixedThemeRoots,
        => .ELAYOUTRULE,
        else => .ELAYOUT,
    };
}

/// Report link-audit findings on stderr and through the collector, then fail
/// the pipeline when any finding is error-severity. Warning findings
/// (`EFRAGMENTMISSING`) are reported and collected without changing the
/// outcome. Shared by the publish path (staged/live overlay audit) and the
/// validation path (in-memory audit) so the two diagnostics cannot drift.
fn reportLinkAuditFindings(sink: ?*diag.Collector, findings: []const link_audit.Finding) error{LinkAuditFailed}!void {
    var saw_error = false;
    for (findings) |f| {
        const severity = link_audit.severityFor(f.code);
        const detail = switch (f.code) {
            .EROUTEESCAPE => "climbs above the output root and can never be served [point it at a published output, or drop the reference]",
            .EPUBLICATIONLOCATION => "does not match the declared publication origin/base path [use a target-relative URL or include the Pages base path]",
            .EFRAGMENTMISSING => "resolves to a published page, but its #fragment matches no rendered id there [update the fragment, or point the reference at an anchor the page emits]",
            else => "does not resolve to a published output [fix the path, or publish the file it names]",
        };
        const remediation = switch (f.code) {
            .EROUTEESCAPE => "Point the link at a published output, or drop the reference",
            .EPUBLICATIONLOCATION => "Use a target-relative URL or include the declared publication base path",
            .EFRAGMENTMISSING => "Update the fragment to a rendered id on the target page, or drop it",
            else => "Fix the path, or publish the file it names",
        };
        if (severity == .error_) saw_error = true;
        if (!diag.text_suppressed.load(.unordered)) {
            std.debug.print("{s}: {s}: {s}:{d}: {s}=\"{s}\" {s}\n", .{
                severity.textName(),
                f.code.name(),
                f.source,
                f.line,
                f.attribute,
                f.target,
                detail,
            });
        }
        if (sink) |s| s.append(.{
            .severity = severity,
            .code = f.code,
            .message = detail,
            .remediation = remediation,
            .source_path = f.source,
            .line = f.line,
        });
    }
    if (saw_error) return error.LinkAuditFailed;
}

fn validatePrepublicationTarget(
    io: Io,
    gpa: std.mem.Allocator,
    content_dir: Io.Dir,
    db: *PageDb,
    page_layouts: []const assemble.Layout,
    page_sel_paths: []const []const u8,
    options: CompileOptions,
    shared: *const SharedCompileState,
    site: *const FrozenSite,
    theme_bundle: *const theme_mod.ThemeBundle,
    content_assets: *const content_asset.SiteAssetInventory,
    static_entries: []const static_files.Entry,
    include_cache: ?*include_mod.IncludeCache,
) !CompileStats {
    // Validate has no fingerprint phase, but it still must scan wiki links in
    // their authored bodies. Scanning only the include-expanded render input
    // would rewrite every fragment diagnostic to the including page; these
    // hits preserve the fragment path, line, column, and frontmatter shift in
    // the same form publication fingerprinting uses.
    var ref_node_map = try wikilink.buildNodeMap(gpa, site.nodes);
    defer ref_node_map.deinit(gpa);
    const validate_fragment_hits = try gpa.alloc(std.ArrayList(wikilink.IdLoc), db.len());
    for (validate_fragment_hits) |*list| list.* = .empty;
    defer {
        for (validate_fragment_hits) |*list| list.deinit(gpa);
        gpa.free(validate_fragment_hits);
    }
    {
        if (options.timings) |t| t.start(.dependency_resolve);
        defer if (options.timings) |t| t.stop(.dependency_resolve);
        for (db.items(), 0..) |page, page_idx| {
            const wiki_scan = try scanPageWikiReferences(
                gpa,
                page,
                page_idx,
                options,
                shared,
                &ref_node_map,
                &validate_fragment_hits[page_idx],
            );
            gpa.free(wiki_scan.ref_material);
        }
    }

    if (options.timings) |t| t.start(.heading_harvest);
    const heading_built = try buildSiteHeadingIndex(
        io,
        gpa,
        content_dir,
        db,
        site,
        shared,
        options.input_format,
        null,
        null,
        validate_fragment_hits,
        options.timings,
        options.diagnostics,
        include_cache,
    );
    if (options.timings) |t| t.stop(.heading_harvest);
    var heading_index = heading_built[0];
    defer heading_index.deinit(gpa);
    var heading_snapshot = heading_built[1];
    defer heading_snapshot.deinit();

    for (db.items(), 0..) |page, page_idx| {
        if (validate_fragment_hits[page_idx].items.len == 0) continue;
        var wiki_fail: wikilink.FailInfo = .{};
        wikilink.validateFragmentHits(validate_fragment_hits[page_idx].items, &heading_index, &wiki_fail) catch |err| {
            if (err == error.ReferenceMissing or err == error.ReferenceSyntax or err == error.PathError) {
                wikilink.printDiagnostic(gpa, err, page.source_path, wiki_fail, options.diagnostics);
                return error.ReferenceFailed;
            }
            return err;
        };
    }

    // Output link audit, in memory. `validate` writes nothing, so instead of
    // the publish path's staged/live overlay it audits the exact assembled
    // page bytes (same render helper + layout splice as `writePageWithSlots`)
    // against the intended output set: every page plus published content,
    // theme, and sitemap assets. This keeps validate authoritative for
    // EROUTEMISSING / EROUTEESCAPE / EPUBLICATIONLOCATION without ever
    // creating a target or stage directory.
    var audit_assets: std.ArrayList([]const u8) = .empty;
    defer audit_assets.deinit(gpa);
    const audit_content_outs = try content_assets.collectOutputPaths(gpa);
    defer gpa.free(audit_content_outs);
    try audit_assets.appendSlice(gpa, audit_content_outs);
    for (theme_bundle.assets) |a| try audit_assets.append(gpa, a.rel_path);
    for (static_entries) |entry| try audit_assets.append(gpa, entry.rel_path);
    if (options.sitemap_path) |path| try audit_assets.append(gpa, path);
    if (options.feed) |feed| try audit_assets.append(gpa, feed.path);

    var intended: std.StringHashMapUnmanaged(void) = .empty;
    defer intended.deinit(gpa);
    for (db.items()) |page| try intended.put(gpa, page.output_path, {});
    for (audit_assets.items) |path| try intended.put(gpa, path, {});

    var findings: std.ArrayList(link_audit.Finding) = .empty;
    defer link_audit.freeFindings(gpa, &findings);
    // Fragment checking shares the per-page audit: each page's rendered ids
    // feed `id_index`, and fragment-bearing references are discharged by
    // `checkPendingFragments` after every page has been audited.
    var id_index: link_audit.IdIndex = .{};
    defer link_audit.freeIdIndex(gpa, &id_index);
    var pending_fragments: std.ArrayList(link_audit.PendingFragment) = .empty;
    defer link_audit.freePendingFragments(gpa, &pending_fragments);
    var link_audit_opts = link_audit.Options{
        .publication_location = options.publication_location,
        .allow_markdown_literals = options.allow_markdown_literals,
        .id_index = &id_index,
        .fragments = &pending_fragments,
    };
    if (options.timings) |t| {
        link_audit_opts.resolution_counter = t.counterPtr(.link_resolutions);
        link_audit_opts.fast_path_counter = t.counterPtr(.fast_path_hits);
    }

    var stats: CompileStats = .{};
    var doc_arena = std.heap.ArenaAllocator.init(gpa);
    defer doc_arena.deinit();

    {
        if (options.timings) |t| t.start(.render);
        defer if (options.timings) |t| t.stop(.render);
        for (db.items(), 0..) |*page, page_index| {
            defer {
                _ = doc_arena.reset(.free_all);
                stats.last_reset_capacity = doc_arena.queryCapacity();
            }

            const slots = try renderPageSlots(
                io,
                gpa,
                content_dir,
                page,
                page_layouts[page_index],
                &doc_arena,
                options,
                page_index,
                .{
                    .site = site,
                    .selected_layout_path = page_sel_paths[page_index],
                    .heading_index = &heading_index,
                    .theme = theme_bundle,
                    .page_assets = &content_assets.pages[page_index],
                    .verification = if (options.standard_site_verification) |ctx| ctx.surfaces else null,
                    .nostr_head = options.nostr_head,
                    .include_cache = include_cache,
                    .source_bytes = shared.source_bytes[page_index],
                },
            );

            // Assemble the exact published bytes in memory (same splice ordering
            // as `writePageWithSlotsOpts`) and audit them while the arena is live.
            var sink = assemble.HoldUntilFlush.init(gpa);
            defer sink.deinit();
            try assemble.spliceToHoldSlots(page_layouts[page_index], slots, &sink);
            if (options.output_profile == .html4_strict) {
                try checkHtml4Page(gpa, options, page, sink.materialized.?, page_sel_paths[page_index]);
            }
            if (options.timings) |t| t.stop(.render);
            {
                if (options.timings) |t| t.start(.link_audit);
                defer if (options.timings) |t| t.stop(.link_audit);
                try link_audit.auditDocumentWithOptions(
                    gpa,
                    &intended,
                    page.output_path,
                    sink.materialized.?,
                    link_audit_opts,
                    &findings,
                );
            }
            if (options.timings) |t| t.start(.render);

            stats.pages_attempted += 1;
            const cap = doc_arena.queryCapacity();
            if (cap > stats.peak_whiteboard_capacity) stats.peak_whiteboard_capacity = cap;
        }
    }
    {
        if (options.timings) |t| t.start(.link_audit);
        defer if (options.timings) |t| t.stop(.link_audit);
        try link_audit.checkPendingFragments(gpa, pending_fragments.items, &id_index, &findings);
    }
    try reportLinkAuditFindings(options.diagnostics, findings.items);

    // Sitemap configuration is source/target validity, but sitemap publication
    // is not. Render its deterministic bytes in memory to exercise the exact
    // URL, duplicate, count, and size rules, then discard them.
    if (options.sitemap_path != null) {
        var page_paths: std.ArrayList([]const u8) = .empty;
        defer page_paths.deinit(gpa);
        for (db.items()) |page| {
            if (page.status == .draft) continue;
            try page_paths.append(gpa, page.output_path);
        }
        const sitemap_bytes = if (options.publication_location) |location|
            try sitemap.renderForLocation(gpa, location, page_paths.items)
        else
            try sitemap.render(gpa, options.site_url.?, page_paths.items);
        gpa.free(sitemap_bytes);
    }

    return stats;
}

const PageLayoutSelection = struct {
    layouts_by_path: std.StringHashMapUnmanaged(CachedLayout),
    page_sel_paths: []const []const u8,
    page_layouts: []assemble.Layout,
    page_layout_bytes: []const []const u8,

    fn deinit(self: *PageLayoutSelection, gpa: std.mem.Allocator, fallback_bytes: []const u8) void {
        var it = self.layouts_by_path.iterator();
        while (it.next()) |e| {
            // Fallback bytes may be borrowed from the caller; only free owned.
            if (e.value_ptr.bytes.ptr != fallback_bytes.ptr) {
                gpa.free(e.value_ptr.bytes);
            }
            if (e.value_ptr.theme_material.len > 0) gpa.free(e.value_ptr.theme_material);
        }
        self.layouts_by_path.deinit(gpa);
        gpa.free(self.page_sel_paths);
        gpa.free(self.page_layouts);
        gpa.free(self.page_layout_bytes);
    }
};

fn preparePageLayouts(
    io: Io,
    gpa: std.mem.Allocator,
    cwd: Io.Dir,
    db: *const PageDb,
    layout: assemble.Layout,
    options: CompileOptions,
    layout_bytes: []const u8,
    layout_arena: std.mem.Allocator,
) !PageLayoutSelection {
    // Layout selection: load every declared layout (fallback + rules), select per page.
    try layout_select.validateLayoutPath(options.layout_path);
    for (options.layout_rules) |rule| {
        try layout_select.validateLayoutPath(rule.layout_path);
    }
    target_mod.rejectMixedThemeRoots(options.layout_path, options.layout_rules) catch |err| {
        if (!diag.text_suppressed.load(.unordered)) std.debug.print("error: target '{s}' mixed theme roots in layout rules: {s}\n", .{ options.target_name, @errorName(err) });
        const msg = try std.fmt.allocPrint(gpa, "target '{s}' mixed theme roots in layout rules: {s}", .{ options.target_name, @errorName(err) });
        defer gpa.free(msg);
        appendHtmlDiagnostic(&options, .{
            .severity = .error_,
            .code = .ELAYOUTRULE,
            .message = msg,
            .remediation = diag.Code.remediationForLayout(.ELAYOUTRULE),
            .source_path = options.layout_path,
        });
        return err;
    };
    const declared = try layout_select.collectDeclaredLayouts(gpa, options.layout_path, options.layout_rules);
    defer gpa.free(declared);

    var layouts_by_path: std.StringHashMapUnmanaged(CachedLayout) = .empty;
    errdefer {
        var it = layouts_by_path.iterator();
        while (it.next()) |e| {
            // Fallback bytes may be borrowed from the caller; only free owned.
            if (e.value_ptr.bytes.ptr != layout_bytes.ptr) {
                gpa.free(e.value_ptr.bytes);
            }
            if (e.value_ptr.theme_material.len > 0) gpa.free(e.value_ptr.theme_material);
        }
        layouts_by_path.deinit(gpa);
    }

    // Seed with the caller-provided fallback layout (bytes may be shared).
    try layouts_by_path.put(gpa, options.layout_path, .{
        .layout = layout,
        .bytes = @constCast(layout_bytes),
    });
    for (declared) |lp| {
        if (layouts_by_path.contains(lp)) continue;
        const loaded = try loadLayoutOnce(io, cwd, lp, layout_arena);
        const bytes = try readFileAlloc(io, cwd, lp, gpa);
        try layouts_by_path.put(gpa, lp, .{ .layout = loaded, .bytes = bytes });
    }

    const page_sel_paths = try gpa.alloc([]const u8, db.len());
    errdefer gpa.free(page_sel_paths);
    const page_layouts = try gpa.alloc(assemble.Layout, db.len());
    errdefer gpa.free(page_layouts);
    const page_layout_bytes = try gpa.alloc([]const u8, db.len());
    errdefer gpa.free(page_layout_bytes);

    for (db.items(), 0..) |page, i| {
        const sel = layout_select.selectLayout(page.entity_id, page.role, options.layout_rules, options.layout_path) catch |err| {
            if (!diag.text_suppressed.load(.unordered)) std.debug.print("error: layout selection failed for target '{s}' page '{s}': {s}\n", .{
                options.target_name,
                page.entity_id,
                @errorName(err),
            });
            const msg = try std.fmt.allocPrint(gpa, "layout selection failed for '{s}': {s}", .{ page.entity_id, @errorName(err) });
            defer gpa.free(msg);
            appendHtmlDiagnostic(&options, .{
                .severity = .error_,
                .code = layoutCodeFor(err),
                .message = msg,
                .remediation = diag.Code.remediationForLayout(layoutCodeFor(err)),
                .source_path = options.layout_path,
                .id = page.entity_id,
            });
            return switch (err) {
                error.AmbiguousGlob => error.AmbiguousGlob,
                error.DuplicateSelector => error.DuplicateSelector,
                else => error.LayoutSelectionFailed,
            };
        };
        // #395 / #557: record which layout won and why. Informational —
        // never affects exit codes or errorCount. Fallback winners emit
        // only when the target has rules, so a rule-less site stays silent.
        if (sel.kind != .fallback or options.layout_rules.len > 0) {
            const msg = if (sel.kind == .fallback)
                try std.fmt.allocPrint(gpa, "layout fallback selected {s}", .{sel.layout_path})
            else blk: {
                const rule = options.layout_rules[sel.rule_index orelse return error.LayoutSelectionFailed];
                break :blk try std.fmt.allocPrint(gpa, "layout rule {s}:{s} selected {s}", .{
                    @tagName(rule.kind),
                    rule.value,
                    sel.layout_path,
                });
            };
            defer gpa.free(msg);
            appendHtmlDiagnostic(&options, .{
                .severity = .info,
                .code = .ILAYOUTSELECTED,
                .message = msg,
                .source_path = page.source_path,
                .id = page.entity_id,
            });
        }
        page_sel_paths[i] = sel.layout_path;
        const cached = layouts_by_path.get(sel.layout_path) orelse return error.LayoutSelectionFailed;
        page_layouts[i] = cached.layout;
        page_layout_bytes[i] = cached.bytes;
    }

    return .{
        .layouts_by_path = layouts_by_path,
        .page_sel_paths = page_sel_paths,
        .page_layouts = page_layouts,
        .page_layout_bytes = page_layout_bytes,
    };
}

fn validateVerificationSurfaces(
    gpa: std.mem.Allocator,
    db: *const PageDb,
    page_layouts: []const assemble.Layout,
    page_sel_paths: []const []const u8,
    options: CompileOptions,
) !void {
    // Standard.site verification is opt-in and cross-checks the offline
    // projection against the live page set before any publication: every
    // planned document record must resolve to the same canonical URL as the
    // rendered page (fail closed). Layouts that omit the compiler-owned
    // {{head}} slot are reported as a warning so absence never silently
    // claims verification; the report artifact still records those pages as
    // `not_verified`. Runs for both the publish and validation paths.
    if (options.standard_site_verification) |ctx| {
        var page_paths: std.ArrayList(standard_site_emit.PagePath) = .empty;
        defer page_paths.deinit(gpa);
        for (db.items()) |p| try page_paths.append(gpa, .{
            .entity_id = p.entity_id,
            .output_path = p.output_path,
        });
        try standard_site_emit.validateProjection(gpa, ctx, page_paths.items);

        for (db.items(), 0..) |p, i| {
            if (page_layouts[i].has_head) continue;
            if (standard_site_emit.documentAtUri(gpa, ctx.surfaces, p.entity_id) == null) continue;
            const msg = try std.fmt.allocPrint(
                gpa,
                "Standard.site verification configured but selected layout omits the compiler-owned {{head}} slot; page '{s}' cannot emit its document AT-URI link (recorded as not verified)",
                .{p.entity_id},
            );
            defer gpa.free(msg);
            appendHtmlDiagnostic(&options, .{
                .severity = .warning,
                .code = .EVERIFICATIONHEAD,
                .message = msg,
                .remediation = "Add {{head}} inside the layout <head> so eligible pages can emit site.standard.document links",
                .source_path = page_sel_paths[i],
                .id = p.entity_id,
            });
        }
    }

    if (options.nostr_head) |cfg| {
        for (db.items(), 0..) |p, i| {
            if (page_layouts[i].has_head) continue;
            if (!nostr_emit.pageEligible(cfg, &p)) continue;
            const msg = try std.fmt.allocPrint(
                gpa,
                "Nostr publication is configured but selected layout omits the compiler-owned {{head}} slot; page '{s}' cannot emit its nostr:naddr alternate link",
                .{p.entity_id},
            );
            defer gpa.free(msg);
            appendHtmlDiagnostic(&options, .{
                .severity = .warning,
                .code = .ENOSTRHEAD,
                .message = msg,
                .remediation = "Add {{head}} inside the layout <head> so eligible Nostr articles can emit their naddr link",
                .source_path = page_sel_paths[i],
                .id = p.entity_id,
            });
        }
    }
}

fn prepareThemeBundle(
    io: Io,
    gpa: std.mem.Allocator,
    cwd: Io.Dir,
    db: *const PageDb,
    options: CompileOptions,
    layouts_by_path: *const std.StringHashMapUnmanaged(CachedLayout),
) !theme_mod.ThemeBundle {
    // F9.1 theme: one root per target from the fallback layout (rules share it).
    const theme_root = theme_mod.themeRootFromLayoutPath(options.layout_path) orelse "";
    // Any selected/declared layout with asset-url requires a managed theme root.
    {
        var it = layouts_by_path.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.layout.has_asset_url and theme_root.len == 0) return error.ThemeRootMissing;
        }
    }
    var theme_bundle = try theme_mod.loadThemeBundle(io, gpa, cwd, theme_root, options.diagnostics);
    errdefer theme_bundle.deinit();
    // Validate asset refs for every declared layout (stale rules cannot hide broken templates).
    {
        var it = layouts_by_path.iterator();
        while (it.next()) |e| {
            try theme_mod.requireReferencedAssets(&theme_bundle, e.value_ptr.layout.assetPaths());
        }
    }
    {
        var outs: std.ArrayList([]const u8) = .empty;
        defer outs.deinit(gpa);
        try outs.ensureTotalCapacity(gpa, db.len());
        for (db.items()) |p| try outs.append(gpa, p.output_path);
        try theme_mod.checkAssetPageCollisions(gpa, theme_bundle.assets, outs.items);
    }
    return theme_bundle;
}

fn reportHeadFailure(gpa: std.mem.Allocator, options: CompileOptions, path: []const u8, id: ?[]const u8, err: anyerror) void {
    const message = std.fmt.allocPrint(gpa, "target '{s}' compiler-owned head metadata: {s}", .{ options.target_name, @errorName(err) }) catch return;
    defer gpa.free(message);
    const d: diag.Diagnostic = .{
        .severity = .error_,
        .code = .EHEAD,
        .message = message,
        .source_path = path,
        .id = id orelse "",
        .remediation = "Use a target-local public base and declared image, put {{head}} directly inside <head>, and remove hand-authored owned tags",
    };
    appendHtmlDiagnostic(&options, d);
    diag.printText(d, gpa);
}

fn requireHeadImage(io: Io, gpa: std.mem.Allocator, cwd: Io.Dir, options: CompileOptions, image: head_metadata.Image, theme: *const theme_mod.ThemeBundle, content: *const content_asset.SiteAssetInventory, static: []const static_files.Entry) !void {
    switch (image.source) {
        .theme => for (theme.assets) |a| {
            if (!std.mem.eql(u8, a.rel_path, image.path)) continue;
            if (image_dimensions.dimensions(image.path, a.bytes) == null) return error.HeadImageInvalid;
            return;
        },
        .static => for (static) |a| {
            if (!std.mem.eql(u8, a.rel_path, image.path)) continue;
            var dir = try cwd.openDir(io, options.static_dir.?, .{});
            defer dir.close(io);
            const bytes = try readFileAlloc(io, dir, image.path, gpa);
            defer gpa.free(bytes);
            if (image_dimensions.dimensions(image.path, bytes) == null) return error.HeadImageInvalid;
            return;
        },
        .content => for (content.pages) |p| {
            for (p.entries) |a| {
                if (!std.mem.eql(u8, a.output_rel, image.path)) continue;
                if (image_dimensions.dimensions(image.path, a.bytes) == null) return error.HeadImageInvalid;
                return;
            }
        },
    }
    return error.HeadImageMissing;
}

fn renderTargetFeed(gpa: std.mem.Allocator, db: *const PageDb, options: CompileOptions) ![]u8 {
    const feed = options.feed orelse return error.InvalidHead;
    const head = options.head orelse return error.InvalidHead;
    if (!head.enabled) return error.InvalidHead;
    const nodes = try gpa.alloc(graph_mod.Node, db.len());
    defer gpa.free(nodes);
    for (db.items(), 0..) |p, i| nodes[i] = .{
        .id = p.entity_id,
        .source_path = p.source_path,
        .output_path = p.output_path,
        .title = p.title,
        .status = if (p.status) |s| s.name() else null,
        .published_at = p.published_at,
        .summary = p.summary,
        .tags = p.tags,
    };
    return rss.render(gpa, nodes, .{
        .site_url = head.base_url orelse return error.InvalidHead,
        .title = feed.title,
        .description = feed.description,
        .limit = feed.limit,
        .publication_location = options.publication_location,
    });
}

fn preflightHead(
    io: Io,
    cwd: Io.Dir,
    gpa: std.mem.Allocator,
    db: *const PageDb,
    layouts: *const PageLayoutSelection,
    options: CompileOptions,
    theme: *const theme_mod.ThemeBundle,
    content: *const content_asset.SiteAssetInventory,
    static: []const static_files.Entry,
) !void {
    const cfg = options.head orelse {
        if (options.feed != null) return error.InvalidHead;
        return;
    };
    if (!cfg.enabled) {
        if (options.feed != null) return error.InvalidHead;
        return;
    }
    const base = cfg.base_url orelse return error.InvalidHead;
    const normalized = try site_url.normalized(gpa, base);
    defer gpa.free(normalized);
    if (!std.mem.eql(u8, base, normalized)) return error.InvalidHead;
    if (options.site_url) |url| {
        const normalized_site = try site_url.normalized(gpa, url);
        defer gpa.free(normalized_site);
        if (!std.mem.eql(u8, base, normalized_site)) return error.HeadBaseMismatch;
    }
    if (options.publication_location) |location| {
        if (!std.mem.eql(u8, base, location.base_url)) return error.HeadBaseMismatch;
    }
    if (cfg.defaults.image) |image| try requireHeadImage(io, gpa, cwd, options, image, theme, content, static);
    for (cfg.pages) |override| {
        var found = false;
        for (db.items()) |p| if (std.mem.eql(u8, p.entity_id, override.id)) {
            found = true;
            break;
        };
        if (!found) return error.HeadPageMissing;
        if (override.values.image) |image| try requireHeadImage(io, gpa, cwd, options, image, theme, content, static);
    }
    if (options.output_profile == .html4_strict) {
        if (cfg.ogp == .required) return error.HeadOgpUnsupported;
        const d: diag.Diagnostic = .{
            .severity = .warning,
            .code = .WHEADOGP,
            .message = "HTML 4.01 Strict omits optional OpenGraph and article property tags; canonical, description, Twitter and RSS links remain available",
            .remediation = "Use the html or xhtml output profile to emit OpenGraph tags",
            .source_path = options.layout_path,
        };
        appendHtmlDiagnostic(&options, d);
        diag.printText(d, gpa);
    }
    for (db.items(), 0..) |*p, i| {
        if (p.status == .draft) continue;
        head_metadata.validateLayoutProfile(layouts.page_layouts[i].raw, options.output_profile) catch |err| {
            reportHeadFailure(gpa, options, layouts.page_sel_paths[i], p.entity_id, err);
            return err;
        };
        _ = try head_metadata.resolve(cfg, p);
    }
    if (options.feed) |feed| {
        // The feed path is authored as `rss.path`; remap the shared output-path
        // validator's sitemap error names so downstream diagnostics blame the
        // RSS declaration, not a sitemap the target may not declare (#1036).
        sitemap.validateOutputPath(gpa, feed.path) catch |err| return switch (err) {
            error.InvalidSitemapPath => error.InvalidRssPath,
            error.SitemapOutputCollision => error.RssOutputCollision,
            else => err,
        };
        const feed_key = try unicode_caseless.allocPortablePathKey(gpa, feed.path);
        defer gpa.free(feed_key);
        if (unicode_caseless.pathKeyHasPrefix(feed_key, "_boris")) return error.InvalidHead;
        var paths: std.ArrayList([]const u8) = .empty;
        defer paths.deinit(gpa);
        for (db.items()) |p| try paths.append(gpa, p.output_path);
        for (theme.assets) |a| try paths.append(gpa, a.rel_path);
        for (content.pages) |p| for (p.entries) |a| try paths.append(gpa, a.output_rel);
        for (static) |a| try paths.append(gpa, a.rel_path);
        try paths.append(gpa, search_index.output_path);
        try paths.appendSlice(gpa, &artifact_inventory.reserved_paths);
        if (options.sitemap_path) |path| try paths.append(gpa, path);
        sitemap.rejectOutputCollisions(gpa, feed.path, paths.items) catch |err| return switch (err) {
            error.InvalidSitemapPath => error.InvalidRssPath,
            error.SitemapOutputCollision => error.RssOutputCollision,
            else => err,
        };
        const bytes = try renderTargetFeed(gpa, db, options);
        gpa.free(bytes);
    }
}

/// Located EASSET diagnostic for a published-path collision (#868): names the
/// shared output path and the page/entity (or theme asset) it collides with.
/// `fail` carries the colliding path recorded by checkCollisions.
fn reportPublishedPathCollision(
    gpa: std.mem.Allocator,
    db: *const PageDb,
    content_assets: *const content_asset.SiteAssetInventory,
    theme_outs: []const []const u8,
    fail: *content_asset.FailInfo,
    sink: ?*diag.Collector,
) void {
    const path = fail.detail();
    if (path.len == 0) {
        content_asset.printDiagnostic(gpa, error.AssetCollision, "", fail.*, sink);
        return;
    }
    var asset_owner: []const u8 = "";
    for (content_assets.pages) |bundle| {
        for (bundle.entries) |e| {
            if (std.mem.eql(u8, e.output_rel, path)) {
                asset_owner = bundle.source_path;
                break;
            }
        }
        if (asset_owner.len > 0) break;
    }
    var buf: [2048]u8 = undefined;
    for (db.items()) |p| {
        if (unicode_caseless.portablePathsOverlap(gpa, p.output_path, path) catch std.mem.eql(u8, p.output_path, path)) {
            const detail = std.fmt.bufPrint(&buf, "\"{s}\" from \"{s}\" collides with page \"{s}\" ({s})", .{ path, asset_owner, p.entity_id, p.source_path }) catch path;
            fail.set(1, 1, detail, p.source_path);
            content_asset.printDiagnostic(gpa, error.AssetCollision, "", fail.*, sink);
            return;
        }
    }
    for (theme_outs) |t| {
        if (unicode_caseless.portablePathsOverlap(gpa, t, path) catch std.mem.eql(u8, t, path)) {
            const detail = std.fmt.bufPrint(&buf, "\"{s}\" from \"{s}\" collides with theme output", .{ path, asset_owner }) catch path;
            fail.set(1, 1, detail, asset_owner);
            content_asset.printDiagnostic(gpa, error.AssetCollision, "", fail.*, sink);
            return;
        }
    }
    const detail = std.fmt.bufPrint(&buf, "\"{s}\" from \"{s}\" collides with another content-local asset", .{ path, asset_owner }) catch path;
    fail.set(1, 1, detail, asset_owner);
    content_asset.printDiagnostic(gpa, error.AssetCollision, "", fail.*, sink);
}

fn discoverContentAssets(
    io: Io,
    gpa: std.mem.Allocator,
    content_dir: Io.Dir,
    db: *const PageDb,
    options: CompileOptions,
    theme_bundle: *const theme_mod.ThemeBundle,
) !content_asset.SiteAssetInventory {
    // Content-local sibling assets: discover and collide-check before any asset
    // bytes are staged. Theme + content assets publish together below.
    var source_paths = try gpa.alloc([]const u8, db.len());
    defer gpa.free(source_paths);
    var entity_ids = try gpa.alloc([]const u8, db.len());
    defer gpa.free(entity_ids);
    for (db.items(), 0..) |p, i| {
        source_paths[i] = p.source_path;
        entity_ids[i] = p.entity_id;
    }
    var asset_discovery_fail: content_asset.FailInfo = .{};
    var content_assets = content_asset.loadSiteAssets(io, gpa, content_dir, source_paths, entity_ids, &asset_discovery_fail) catch |err| {
        if (err == error.AssetUnsafeSvg) {
            content_asset.printDiagnostic(gpa, error.AssetUnsafeSvg, "", asset_discovery_fail, options.diagnostics);
        } else if (!diag.text_suppressed.load(.unordered)) {
            std.debug.print("error: content-local asset discovery failed: {s}\n", .{@errorName(err)});
        }
        return err;
    };
    errdefer content_assets.deinit();
    {
        const content_outs = try content_assets.collectOutputPaths(gpa);
        defer gpa.free(content_outs);
        var page_outs: std.ArrayList([]const u8) = .empty;
        defer page_outs.deinit(gpa);
        try page_outs.ensureTotalCapacity(gpa, db.len());
        for (db.items()) |p| try page_outs.append(gpa, p.output_path);
        var theme_outs: std.ArrayList([]const u8) = .empty;
        defer theme_outs.deinit(gpa);
        try theme_outs.ensureTotalCapacity(gpa, theme_bundle.assets.len);
        for (theme_bundle.assets) |a| try theme_outs.append(gpa, a.rel_path);
        var collision_fail: content_asset.FailInfo = .{};
        content_asset.checkCollisions(gpa, content_outs, page_outs.items, theme_outs.items, &collision_fail) catch |err| {
            if (err == error.AssetCollision) {
                reportPublishedPathCollision(gpa, db, &content_assets, theme_outs.items, &collision_fail, options.diagnostics);
            }
            return err;
        };

        var inventory_owned_paths: std.ArrayList([]const u8) = .empty;
        defer inventory_owned_paths.deinit(gpa);
        try inventory_owned_paths.ensureTotalCapacity(
            gpa,
            page_outs.items.len + theme_outs.items.len + content_outs.len + 2,
        );
        try inventory_owned_paths.appendSlice(gpa, page_outs.items);
        try inventory_owned_paths.appendSlice(gpa, theme_outs.items);
        try inventory_owned_paths.appendSlice(gpa, content_outs);
        if (options.sitemap_path) |sitemap_path| try inventory_owned_paths.append(gpa, sitemap_path);
        try artifact_inventory.rejectOutputCollision(gpa, search_index.output_path, inventory_owned_paths.items);
        try inventory_owned_paths.append(gpa, search_index.output_path);

        if (options.sitemap_path) |sitemap_path| {
            var owned_paths: std.ArrayList([]const u8) = .empty;
            defer owned_paths.deinit(gpa);
            try owned_paths.ensureTotalCapacity(
                gpa,
                page_outs.items.len + theme_outs.items.len + content_outs.len + 1 + artifact_inventory.reserved_paths.len,
            );
            try owned_paths.appendSlice(gpa, page_outs.items);
            try owned_paths.appendSlice(gpa, theme_outs.items);
            try owned_paths.appendSlice(gpa, content_outs);
            try owned_paths.append(gpa, search_index.output_path);
            try owned_paths.appendSlice(gpa, &artifact_inventory.reserved_paths);
            try sitemap.rejectOutputCollisions(gpa, sitemap_path, owned_paths.items);
        }
        try artifact_inventory.rejectOutputCollisions(gpa, &artifact_inventory.reserved_paths, inventory_owned_paths.items);
    }
    return content_assets;
}

/// Static passthrough discovery (#804): load the declared directory's file
/// inventory and fail loudly on missing dir, symlinks, unsafe paths, or any
/// collision with compiler-owned output paths. Runs before any page render so
/// validation (`validation_only`) covers the same prepublication boundary.
fn discoverStaticFiles(
    io: Io,
    gpa: std.mem.Allocator,
    cwd: Io.Dir,
    db: *const PageDb,
    options: CompileOptions,
    theme_bundle: *const theme_mod.ThemeBundle,
    content_assets: *const content_asset.SiteAssetInventory,
) static_files.Error![]static_files.Entry {
    const dir_rel = options.static_dir orelse return &.{};
    const entries = try static_files.loadInventory(io, gpa, cwd, dir_rel);
    errdefer static_files.freeInventory(gpa, entries);

    var page_outs: std.ArrayList([]const u8) = .empty;
    defer page_outs.deinit(gpa);
    try page_outs.ensureTotalCapacity(gpa, db.len());
    for (db.items()) |p| try page_outs.append(gpa, p.output_path);

    var theme_outs: std.ArrayList([]const u8) = .empty;
    defer theme_outs.deinit(gpa);
    try theme_outs.ensureTotalCapacity(gpa, theme_bundle.assets.len);
    for (theme_bundle.assets) |a| try theme_outs.append(gpa, a.rel_path);

    const content_outs = try content_assets.collectOutputPaths(gpa);
    defer gpa.free(content_outs);

    const standard_site_owned = [_][]const u8{standard_site.well_known_path};
    const standard_site_well_known_emittable = if (options.standard_site_verification) |ctx|
        ctx.surfaces.well_known.emittable
    else
        false;
    const extra_owned_paths: []const []const u8 = if (standard_site_well_known_emittable) &standard_site_owned else &.{};
    try static_files.checkCollisions(
        gpa,
        entries,
        page_outs.items,
        theme_outs.items,
        content_outs,
        search_index.output_path,
        options.sitemap_path,
        extra_owned_paths,
    );
    return entries;
}

fn prepareThemeMaterial(
    gpa: std.mem.Allocator,
    db: *const PageDb,
    layouts_by_path: *const std.StringHashMapUnmanaged(CachedLayout),
    theme_bundle: *const theme_mod.ThemeBundle,
    page_sel_paths: []const []const u8,
) ![][]const u8 {
    // Per-layout theme fingerprint material (footer + that layout's asset-url refs).
    {
        var it = layouts_by_path.iterator();
        while (it.next()) |e| {
            e.value_ptr.theme_material = try theme_mod.referencedAssetMaterial(
                gpa,
                theme_bundle,
                e.value_ptr.layout.assetPaths(),
                e.value_ptr.layout.has_footer,
            );
        }
    }
    const page_theme_material = try gpa.alloc([]const u8, db.len());
    errdefer gpa.free(page_theme_material);
    for (page_sel_paths, 0..) |lp, i| {
        page_theme_material[i] = layouts_by_path.get(lp).?.theme_material;
    }
    return page_theme_material;
}

const IncrementalCacheState = struct {
    manifest_missing: bool = false,
    manifest_bytes: ?[]u8 = null,
    parsed_manifest: ?std.json.Parsed(ParsedCacheManifest) = null,
    legacy_v6_manifest: ?std.json.Parsed(ParsedCacheManifest) = null,
    heading_harvest_bytes: ?[]u8 = null,
    parsed_heading_harvest: ?std.json.Parsed(ParsedHeadingHarvest) = null,

    fn deinit(self: *IncrementalCacheState, gpa: std.mem.Allocator) void {
        if (self.parsed_heading_harvest) |ph| ph.deinit();
        if (self.heading_harvest_bytes) |hb| gpa.free(hb);
        if (self.legacy_v6_manifest) |lm| lm.deinit();
        if (self.parsed_manifest) |pm| pm.deinit();
        if (self.manifest_bytes) |mb| gpa.free(mb);
    }
};

const legacy_v6_cache_format_version = "boris-cache-v6-content-digest";

fn loadIncrementalCacheState(
    io: Io,
    gpa: std.mem.Allocator,
    dist_dir: Io.Dir,
    incremental: bool,
    output_reads_counter: ?*u64,
) IncrementalCacheState {
    var state: IncrementalCacheState = .{};
    if (!incremental) return state;
    if (output_cleanup.readFileAllocConfined(io, dist_dir, ".boris-cache/manifest.json", gpa)) |bytes| {
        if (output_reads_counter) |c| c.* += 1;
        state.manifest_bytes = bytes;
        if (std.json.parseFromSlice(ParsedCacheManifest, gpa, bytes, .{ .ignore_unknown_fields = true })) |pm| {
            // Reject pre-P3.3 or foreign manifests so fingerprints cannot be misread.
            if (std.mem.eql(u8, pm.value.format_version, cache.CACHE_FORMAT_VERSION)) {
                state.parsed_manifest = pm;
            } else if (std.mem.eql(u8, pm.value.format_version, legacy_v6_cache_format_version)) {
                state.legacy_v6_manifest = pm;
            } else {
                pm.deinit();
            }
        } else |_| {}
    } else |err| {
        state.manifest_missing = err == error.FileNotFound;
    }
    if (output_cleanup.readFileAllocConfined(io, dist_dir, ".boris-cache/heading-harvest.json", gpa)) |bytes| {
        if (output_reads_counter) |c| c.* += 1;
        state.heading_harvest_bytes = bytes;
        if (std.json.parseFromSlice(ParsedHeadingHarvest, gpa, bytes, .{ .ignore_unknown_fields = true })) |ph| {
            if (std.mem.eql(u8, ph.value.format, HEADING_HARVEST_FORMAT)) {
                state.parsed_heading_harvest = ph;
            } else {
                ph.deinit();
            }
        } else |_| {}
    } else |_| {}
    return state;
}

fn publishEvidenceReports(
    io: Io,
    gpa: std.mem.Allocator,
    dist_dir: Io.Dir,
    options: CompileOptions,
    analysis_cache_reuse_possible: bool,
) !void {
    // Evidence reuse (Option A, #728): when the committed artifact set is
    // byte-identical to the set the on-disk evidence was derived from — and
    // every derived report still hashes to its recorded digest — the fully
    // deterministic chain below would rewrite identical bytes. Skip it.
    // `--refresh-evidence` always derives; any mismatch falls back to the
    // full chain, so reuse is an optimization and never an authority.
    if (!options.refresh_evidence) {
        if (options.timings) |t| t.start(.evidence_state);
        const reuse_valid = publication_evidence_state.reuseValidCounted(
            io,
            dist_dir,
            gpa,
            options.target_name,
            pipeline.compiler_id,
            if (options.timings) |t| .{
                .output_reads = t.counterPtr(.output_reads),
                .output_hashes = t.counterPtr(.output_hashes),
            } else .{},
        );
        if (options.timings) |t| t.stop(.evidence_state);
        if (reuse_valid) return;
    }

    // The payload transaction, including artifacts.json as its deferred last
    // file, is complete before checks read the target. Checks are a separate
    // atomic report publication and never participate in that transaction.
    if (options.timings) |t| t.start(.checks);
    var check_outcomes: std.ArrayList(publication_checks.Outcome) = .empty;
    defer check_outcomes.deinit(gpa);
    publication_checks.writeAfterCommit(io, gpa, dist_dir, options.target_name, .{
        .test_fail_execution = options.test_fail_publication_checks,
        .test_fail_write = options.test_fail_publication_checks_write,
        .outcomes_out = &check_outcomes,
        .output_reads_counter = if (options.timings) |t| t.counterPtr(.output_reads) else null,
        .output_hashes_counter = if (options.timings) |t| t.counterPtr(.output_hashes) else null,
        .incremental_analysis_cache = options.incremental and !options.refresh_evidence and analysis_cache_reuse_possible,
        .incremental_analysis_cache_write = options.incremental,
        .compiler_id = pipeline.compiler_id,
    }) catch |err| {
        // Prose suppression is active under --watch-json and in unit-test
        // binaries (#768): the same failure still fails the compile and
        // reaches collectors/writer-injected assertions.
        if (!diag.text_suppressed.load(.unordered)) {
            const stderr = std.debug.lockStderr(&.{});
            defer std.debug.unlockStderr();
            writePublicationChecksFailure(&stderr.file_writer.interface, options.target_name, err) catch {};
        }
        return error.PublicationChecksFailed;
    };
    if (options.timings) |t| t.stop(.checks);

    // A failed check never fails the committed target by design
    // (docs/contracts/publication-checks.md), but it must not be invisible:
    // surface every non-passing verdict even under --quiet, with the pointer
    // to its per-finding evidence (#740, #741). The prose form is skipped
    // where text diagnostics are suppressed (--watch-json, unit tests).
    for (check_outcomes.items) |outcome| {
        if (outcome.status == .passed or outcome.status == .not_applicable) continue;
        if (diag.text_suppressed.load(.unordered)) continue;
        const stderr = std.debug.lockStderr(&.{});
        defer std.debug.unlockStderr();
        stderr.file_writer.interface.print(
            "warning: publication check '{s}' for target '{s}' reported status '{s}'; per-finding detail lives in _boris/proof/checks.json findings[] and the claim mirrors it in _boris/proof/claims.json\n",
            .{ outcome.id, options.target_name, outcome.status.name() },
        ) catch {};
    }

    // Claims are derived from the exact committed artifacts and checks bytes.
    // A derivation, stale-binding, parser, I/O, or atomic-write failure keeps
    // the committed target, inventory, and checks and leaves any prior claims
    // report untouched; the diagnostic is emitted even under --quiet.
    if (options.timings) |t| t.start(.claims);
    publication_claims.writeAfterChecks(io, gpa, dist_dir, options.target_name, .{
        .test_fail_execution = options.test_fail_publication_claims,
        .test_fail_write = options.test_fail_publication_claims_write,
        .output_reads_counter = if (options.timings) |t| t.counterPtr(.output_reads) else null,
        .output_hashes_counter = if (options.timings) |t| t.counterPtr(.output_hashes) else null,
    }) catch |err| {
        if (options.publication_claims_failure_writer) |writer| {
            writePublicationClaimsFailure(writer, options.target_name, err) catch {};
        } else if (!diag.text_suppressed.load(.unordered)) {
            const stderr = std.debug.lockStderr(&.{});
            defer std.debug.unlockStderr();
            writePublicationClaimsFailure(&stderr.file_writer.interface, options.target_name, err) catch {};
        }
        return error.PublicationClaimsFailed;
    };
    if (options.timings) |t| t.stop(.claims);

    // The Touch Atlas is derived from the exact committed artifacts, checks,
    // and claims bytes. A derivation, stale-binding, parser, I/O, or
    // atomic-write failure keeps the committed target, inventory, checks, and
    // claims and leaves any prior touches report untouched; the diagnostic is
    // emitted even under --quiet.
    if (options.timings) |t| t.start(.touches);
    publication_touches.writeAfterClaims(io, gpa, dist_dir, options.target_name, .{
        .test_fail_execution = options.test_fail_publication_touches,
        .test_fail_write = options.test_fail_publication_touches_write,
        .output_reads_counter = if (options.timings) |t| t.counterPtr(.output_reads) else null,
        .output_hashes_counter = if (options.timings) |t| t.counterPtr(.output_hashes) else null,
    }) catch |err| {
        if (options.publication_touches_failure_writer) |writer| {
            writePublicationTouchesFailure(writer, options.target_name, err) catch {};
        } else if (!diag.text_suppressed.load(.unordered)) {
            const stderr = std.debug.lockStderr(&.{});
            defer std.debug.unlockStderr();
            writePublicationTouchesFailure(&stderr.file_writer.interface, options.target_name, err) catch {};
        }
        return error.PublicationTouchesFailed;
    };
    if (options.timings) |t| t.stop(.touches);

    // The Proof Pack is the final presentation layer, derived exclusively
    // from the exact committed artifacts, checks, claims, and touches bytes.
    // A derivation, stale-binding, parser, render, I/O, or transaction
    // failure keeps the committed target and all four evidence reports and
    // restores (or explicitly reports) the prior presentation pair; the
    // diagnostic is emitted even under --quiet.
    if (options.timings) |t| t.start(.proof_pack);
    publication_proof_pack.writeAfterTouches(io, gpa, dist_dir, options.target_name, .{
        .vcs_revision = options.vcs_revision,
        .html4_strict = options.output_profile == .html4_strict,
        .test_fail_execution = options.test_fail_publication_proof_pack,
        .test_fail_json_tmp_write = options.test_fail_proof_pack_json_tmp_write,
        .test_fail_html_tmp_write = options.test_fail_proof_pack_html_tmp_write,
        .test_fail_preserve_prior = options.test_fail_proof_pack_preserve_prior,
        .test_fail_install_html = options.test_fail_proof_pack_install_html,
        .test_fail_install_json = options.test_fail_proof_pack_install_json,
        .test_fail_restore_html = options.test_fail_proof_pack_restore_html,
        .test_fail_restore_json = options.test_fail_proof_pack_restore_json,
        .output_reads_counter = if (options.timings) |t| t.counterPtr(.output_reads) else null,
        .output_hashes_counter = if (options.timings) |t| t.counterPtr(.output_hashes) else null,
    }) catch |err| {
        if (options.publication_proof_pack_failure_writer) |writer| {
            writePublicationProofPackFailure(writer, options.target_name, err) catch {};
        } else if (!diag.text_suppressed.load(.unordered)) {
            const stderr = std.debug.lockStderr(&.{});
            defer std.debug.unlockStderr();
            writePublicationProofPackFailure(&stderr.file_writer.interface, options.target_name, err) catch {};
        }
        return error.PublicationProofPackFailed;
    };
    if (options.timings) |t| t.stop(.proof_pack);

    // Persist reuse state so a later unchanged incremental build can skip the
    // chain above. Incremental-only, mirroring the .boris-cache write rule;
    // best-effort — no state simply means the next build re-derives.
    if (options.incremental) {
        if (options.timings) |t| t.start(.evidence_state);
        publication_evidence_state.recordCounted(
            io,
            dist_dir,
            gpa,
            options.target_name,
            pipeline.compiler_id,
            if (options.timings) |t| .{
                .output_reads = t.counterPtr(.output_reads),
                .output_hashes = t.counterPtr(.output_hashes),
            } else .{},
        );
        if (options.timings) |t| t.stop(.evidence_state);
    }
}

/// Bound retained verified cached HTML carried from `fingerprint` into the
/// post-render overlay pass so large whole-site navigation trees cannot grow
/// peak RSS without bound. Clean pages within the cap are read once total
/// pre-commit; pages past the cap retain their verified `(size, digest)` and
/// are read once in the unified post-render overlay pass without re-hashing.
const default_max_retained_output_bytes: usize = 32 * 1024 * 1024;

const VerifiedPageOutput = struct {
    has_digest: bool = false,
    size: u64 = 0,
    raw_digest: [32]u8 = undefined,
    digest: [64]u8 = undefined,
    /// Owned by coordinator `gpa`; null for pages that did not pass freshness
    /// verification, pages spilled past the retention cap, or dirty pages
    /// whose replacement bytes were staged during `renderPages`. Freed
    /// immediately after `renderPages` stages a page or as soon as the
    /// post-render overlay pass finishes consuming it.
    bytes: ?[]u8 = null,
};

const FingerprintPlan = struct {
    fingerprints: [][]const u8,
    harvest_keys: []cache.HeadingHarvestKey,
    is_dirty: []bool,
    verified_outputs: []VerifiedPageOutput,
    /// Fragment-bearing wiki hits captured during the fingerprint scan,
    /// consumed by heading harvest and deferred fragment validation (#1216).
    /// Views into shared source/include bytes — live for the build.
    page_fragment_hits: []std.ArrayList(wikilink.IdLoc),
    /// Per-page body byte offset and frontmatter line shift captured once
    /// during fingerprinting so deferred validation does not re-parse sources.
    page_body_offsets: []usize,
    page_line_bases: []u32,

    fn deinit(self: *FingerprintPlan, gpa: std.mem.Allocator) void {
        for (self.fingerprints) |fp| {
            if (fp.len > 0) gpa.free(fp);
        }
        gpa.free(self.fingerprints);
        gpa.free(self.harvest_keys);
        gpa.free(self.is_dirty);
        for (self.verified_outputs) |vo| {
            if (vo.bytes) |b| gpa.free(b);
        }
        gpa.free(self.verified_outputs);
        for (self.page_fragment_hits) |*list| list.deinit(gpa);
        gpa.free(self.page_fragment_hits);
        gpa.free(self.page_body_offsets);
        gpa.free(self.page_line_bases);
    }
};

const PageFingerprint = struct {
    hex: []u8,
    content_digest: [32]u8,
    harvest_key: cache.HeadingHarvestKey,
    body_offset: usize,
    line_base: u32,
    hashed: u64,
};

const LayoutConstantDigests = struct {
    layout: [32]u8,
    theme: ?[32]u8,
};

const WikiReferenceScan = struct {
    ref_material: []u8,
    body_offset: usize,
    line_base: u32,
};

/// Scan the page body plus every transitive include body in their authored
/// loci. The scan both produces compact reference material and captures
/// fragment-bearing hits with the fragment file path/line/column preserved.
fn scanPageWikiReferences(
    gpa: std.mem.Allocator,
    page: DurablePage,
    page_idx: usize,
    options: CompileOptions,
    shared: *const SharedCompileState,
    ref_node_map: *const wikilink.NodeMap,
    fragment_hits: *std.ArrayList(wikilink.IdLoc),
) !WikiReferenceScan {
    const inc_owned = shared.include_bytes[page_idx];
    const page_source = shared.source_bytes[page_idx];
    const parsed_src = parser.parse(page_source);
    const body_offset: usize = if (parsed_src.diagnostic == null) parsed_src.doc.body_offset else 0;
    const body_for_wiki: []const u8 = if (parsed_src.diagnostic == null) parsed_src.doc.body else page_source;
    // Scanners measure offsets in the body; the diagnostics contract
    // specifies the full-source line. Shift by the frontmatter.
    const fail_line_base = include_mod.frontmatterLineBase(page_source, body_offset);
    const inc_paths = shared.include_paths[page_idx];
    var wiki_bodies = try gpa.alloc([]const u8, 1 + inc_owned.len);
    defer gpa.free(wiki_bodies);
    var wiki_paths = try gpa.alloc([]const u8, 1 + inc_owned.len);
    defer gpa.free(wiki_paths);
    var wiki_line_bases = try gpa.alloc(u32, 1 + inc_owned.len);
    defer gpa.free(wiki_line_bases);
    wiki_bodies[0] = body_for_wiki;
    wiki_paths[0] = page.source_path;
    wiki_line_bases[0] = fail_line_base;
    for (inc_owned, 0..) |inc_file, j| {
        const inc = include_mod.bodyAndLineBase(inc_file);
        wiki_bodies[1 + j] = inc.body;
        wiki_paths[1 + j] = inc_paths[j];
        wiki_line_bases[1 + j] = inc.line_base;
    }
    var wiki_fail: wikilink.FailInfo = .{};
    const ref_material = wikilink.referenceMaterialMultiWithMap(
        gpa,
        wiki_bodies,
        wiki_paths,
        ref_node_map,
        &wiki_fail,
        .{
            // Fragment validation is deferred until the heading index is built
            // after this scan; hits are captured in the same pass.
            .heading_index = null,
            .validate_fragments = false,
            .fragment_hits = fragment_hits,
            .body_line_bases = wiki_line_bases,
        },
    ) catch |err| {
        if (err == error.ReferenceMissing or err == error.ReferenceSyntax or err == error.PathError) {
            wikilink.printDiagnostic(gpa, err, page.source_path, wiki_fail, options.diagnostics);
            return error.ReferenceFailed;
        }
        return err;
    };
    return .{
        .ref_material = ref_material,
        .body_offset = body_offset,
        .line_base = fail_line_base,
    };
}

fn fingerprintPage(
    gpa: std.mem.Allocator,
    page: DurablePage,
    page_idx: usize,
    options: CompileOptions,
    shared: *const SharedCompileState,
    page_layouts: []const assemble.Layout,
    page_sel_paths: []const []const u8,
    layout_digest: [32]u8,
    theme_digest: ?[32]u8,
    site: *const FrozenSite,
    ref_node_map: *const wikilink.NodeMap,
    fragment_hits: *std.ArrayList(wikilink.IdLoc),
) !PageFingerprint {
    // Convert owned []u8 include lists to []const u8 views for the hasher.
    const inc_owned = shared.include_bytes[page_idx];
    const inc_views = try gpa.alloc([]const u8, inc_owned.len);
    defer gpa.free(inc_views);
    for (inc_owned, 0..) |b, j| inc_views[j] = b;

    const page_layout = page_layouts[page_idx];
    // Graph chrome (nav, breadcrumb, title, children, parent) depends on the
    // frozen site. `children`/`parent` use the same complete graph digest
    // conservatively: it keeps add/remove/rename/title changes correct across
    // incremental runs (a parent title edit must dirty `{{parent}}` pages).
    const needs_site_material = page_layout.has_nav or page_layout.has_breadcrumb or page_layout.has_title or page_layout.has_children or page_layout.has_parent;
    const nav_material: []const u8 = if (needs_site_material) site.site_nav_digest else "";
    var relation_material: []u8 = &.{};
    if (page_layout.has_relations or page_layout.has_backlinks) {
        const relation_index = site.indexOf(page.entity_id) orelse return error.GraphValidationFailed;
        relation_material = try html_relations.relationMaterial(
            gpa,
            site.nodes,
            relation_index,
            page_layout.has_relations,
            page_layout.has_backlinks,
        );
    }
    defer if (relation_material.len > 0) gpa.free(relation_material);
    // Wiki reference material from page body + transitive include fragment bodies
    // so title/path renames dirty parents that only wiki-link via includes.
    // The same scan captures fragment hits in their authored loci for deferred
    // validation after heading harvest.
    const wiki_scan = try scanPageWikiReferences(
        gpa,
        page,
        page_idx,
        options,
        shared,
        ref_node_map,
        fragment_hits,
    );
    const ref_material = wiki_scan.ref_material;
    defer gpa.free(ref_material);
    const body_offset = wiki_scan.body_offset;
    const fail_line_base = wiki_scan.line_base;

    const head_material = if (options.head) |cfg|
        try head_metadata.emit(gpa, cfg, &page, options.output_profile, options.feed)
    else
        try gpa.dupe(u8, "");
    defer gpa.free(head_material);

    // Hash heading-/body-producing inputs once into the shared content digest
    // (reused by heading harvest), then fold that fixed 32-byte digest with
    // target, per-page non-body materials, and once-per-build constant
    // layout/theme/nav digests into the outer page fingerprint (#1215, #1216).
    var content_hashed: u64 = 0;
    const content_digest = cache.computePageContentDigestCounted(
        page.entity_id,
        shared.source_bytes[page_idx],
        inc_views,
        ref_material,
        adapterIdentity(options.input_format),
        &content_hashed,
    );
    // Canonical documentation-link resolution material is variable-length, so
    // hash it exactly once per page. The fixed-size digest is then reused by
    // both the outer page fingerprint and the heading-harvest key composition.
    var doclink_hashed: u64 = 0;
    const doclink_digest = cache.computeDoclinkResolutionDigestCounted(
        shared.doclink_materials.items[page_idx],
        &doclink_hashed,
    );
    var fp_hashed: u64 = 0;
    const fp_bytes = cache.computePageFingerprintFromDigestsCounted(
        options.target_name,
        page_sel_paths[page_idx],
        content_digest,
        .{
            .relation_material = relation_material,
            .output_profile = if (options.output_profile == .html) "" else options.output_profile.jsonName(),
            .head_material = head_material,
            .doclink_digest = doclink_digest,
        },
        layout_digest,
        nav_material,
        theme_digest,
        &fp_hashed,
    );
    const harvest_key = cache.composeHeadingHarvestKey(content_digest, doclink_digest);
    const hex = try fingerprintHex(fp_bytes, gpa);
    return .{
        .hex = hex,
        .content_digest = content_digest,
        .harvest_key = harvest_key,
        .body_offset = body_offset,
        .line_base = fail_line_base,
        .hashed = content_hashed + fp_hashed + doclink_hashed,
    };
}

/// Check whether every existing progressive component of `parent_rel` under
/// `dist_dir` is a real directory (never a symlink or non-directory). Used to
/// ensure cached/reused live outputs never bypass H-03 symlink checks.
fn isSafeExistingParentDir(io: Io, dist_dir: Io.Dir, parent_rel: []const u8) bool {
    if (parent_rel.len == 0 or std.mem.eql(u8, parent_rel, ".")) return true;
    var start: usize = 0;
    while (start < parent_rel.len) {
        if (parent_rel[start] == '/' or parent_rel[start] == '\\') {
            start += 1;
            continue;
        }
        const slash = std.mem.indexOfAnyPos(u8, parent_rel, start, "/\\") orelse parent_rel.len;
        const progressive = parent_rel[0..slash];
        if (progressive.len > 0 and !std.mem.eql(u8, progressive, ".") and !std.mem.eql(u8, progressive, "..")) {
            const st = dist_dir.statFile(io, progressive, .{ .follow_symlinks = false }) catch return false;
            if (st.kind != .directory) return false;
        }
        if (slash >= parent_rel.len) break;
        start = slash + 1;
    }
    return true;
}

fn pageOutputIsFresh(
    io: Io,
    gpa: std.mem.Allocator,
    dist_dir_opt: ?Io.Dir,
    page: DurablePage,
    options: CompileOptions,
    fingerprint: []const u8,
    selected_layout: []const u8,
    freshness_index: ?*const compile_cache.FreshnessIndex,
    parent_safe_cache: *std.StringHashMapUnmanaged(bool),
    retained_bytes: *usize,
    retained_cap: usize,
    verified_out: *VerifiedPageOutput,
) bool {
    if (!options.incremental) return false;
    const dist_dir = dist_dir_opt orelse return false;
    const index = freshness_index orelse return false;

    var it = index.matchChain(fingerprint, page.entity_id, page.output_path);
    if (it.current == null) return false;

    var open_checked = false;
    var opened_file: ?Io.File = null;
    defer if (opened_file) |f| f.close(io);
    var output_size: u64 = 0;

    var digest_checked = false;
    var output_digest_raw: ?[32]u8 = null;
    var output_digest_hex: ?[64]u8 = null;
    var output_bytes: ?[]u8 = null;
    defer if (output_bytes) |b| gpa.free(b);

    while (it.nextEntry()) |entry| {
        if (entry.selected_layout.len != 0 and !std.mem.eql(u8, entry.selected_layout, selected_layout)) {
            continue;
        }
        if (entry.output_digest.len == 0) continue;

        if (!open_checked) {
            open_checked = true;
            if (std.fs.path.dirname(page.output_path)) |parent| {
                if (parent.len > 0) {
                    const parent_ok = if (parent_safe_cache.get(parent)) |cached|
                        cached
                    else blk: {
                        const ok = isSafeExistingParentDir(io, dist_dir, parent);
                        parent_safe_cache.put(gpa, parent, ok) catch {};
                        break :blk ok;
                    };
                    if (!parent_ok) return false;
                }
            }
            if (dist_dir.openFile(io, page.output_path, .{ .follow_symlinks = false })) |file| {
                if (file.stat(io)) |st| {
                    if (st.kind == .file and st.size > 0) {
                        opened_file = file;
                        output_size = st.size;
                    } else {
                        file.close(io);
                    }
                } else |_| {
                    file.close(io);
                }
            } else |_| {}
            if (opened_file == null) return false;
        }

        // Content-addressed output freshness: require a non-empty
        // digest that matches on-disk HTML. Size is a cheap
        // prefilter only (same-size corruption still fails digest).
        if (entry.output_size != 0 and entry.output_size != output_size) continue;

        if (!digest_checked) {
            digest_checked = true;
            var reader = opened_file.?.reader(io, &.{});
            if (reader.interface.allocRemaining(gpa, .unlimited)) |out_bytes| {
                if (options.timings) |t| t.bump(.output_reads, 1);
                const raw = cache.hashBytes(out_bytes);
                output_digest_raw = raw;
                output_digest_hex = cache.hexDigest(raw);
                output_size = out_bytes.len;
                if (options.timings) |t| t.bump(.output_hashes, 1);
                output_bytes = out_bytes;
            } else |_| {}
            opened_file.?.close(io);
            opened_file = null;
        }

        if (output_digest_hex) |dig_hex| {
            if (std.mem.eql(u8, entry.output_digest, &dig_hex)) {
                const bytes = output_bytes.?;
                verified_out.* = .{
                    .has_digest = true,
                    .size = bytes.len,
                    .raw_digest = output_digest_raw.?,
                    .digest = dig_hex,
                    .bytes = null,
                };
                if (retained_bytes.* <= retained_cap and
                    bytes.len <= retained_cap - retained_bytes.*)
                {
                    verified_out.bytes = bytes;
                    retained_bytes.* += bytes.len;
                    output_bytes = null;
                }
                return true;
            }
        } else {
            return false;
        }
    }
    return false;
}

fn computeFingerprintsAndDirty(
    io: Io,
    gpa: std.mem.Allocator,
    db: *const PageDb,
    options: CompileOptions,
    shared: *const SharedCompileState,
    page_layouts: []const assemble.Layout,
    page_sel_paths: []const []const u8,
    page_layout_bytes: []const []const u8,
    page_theme_material: []const []const u8,
    site: *const FrozenSite,
    dist_dir: ?Io.Dir,
    parsed_manifest: ?std.json.Parsed(ParsedCacheManifest),
) !FingerprintPlan {
    const fingerprints = try gpa.alloc([]const u8, db.len());
    for (fingerprints) |*fp| fp.* = &.{};
    errdefer {
        for (fingerprints) |fp| {
            if (fp.len > 0) gpa.free(fp);
        }
        gpa.free(fingerprints);
    }

    const harvest_keys = try gpa.alloc(cache.HeadingHarvestKey, db.len());
    errdefer gpa.free(harvest_keys);

    const is_dirty = try gpa.alloc(bool, db.len());
    @memset(is_dirty, false);
    errdefer gpa.free(is_dirty);

    const verified_outputs = try gpa.alloc(VerifiedPageOutput, db.len());
    for (verified_outputs) |*vo| vo.* = .{};
    errdefer {
        for (verified_outputs) |vo| {
            if (vo.bytes) |b| gpa.free(b);
        }
        gpa.free(verified_outputs);
    }

    const page_fragment_hits = try gpa.alloc(std.ArrayList(wikilink.IdLoc), db.len());
    for (page_fragment_hits) |*list| list.* = .empty;
    errdefer {
        for (page_fragment_hits) |*list| list.deinit(gpa);
        gpa.free(page_fragment_hits);
    }

    const page_body_offsets = try gpa.alloc(usize, db.len());
    errdefer gpa.free(page_body_offsets);

    const page_line_bases = try gpa.alloc(u32, db.len());
    errdefer gpa.free(page_line_bases);

    if (options.timings) |t| t.start(.fingerprint);

    // One shared wiki id→node map for every page fingerprint (#727); the
    // per-page reference-material pass reuses it instead of rebuilding.
    var ref_node_map = try wikilink.buildNodeMap(gpa, site.nodes);
    defer ref_node_map.deinit(gpa);

    var freshness_index: ?compile_cache.FreshnessIndex = null;
    defer if (freshness_index) |*idx| idx.deinit(gpa);
    if (options.incremental) {
        if (parsed_manifest) |pm| {
            freshness_index = try compile_cache.FreshnessIndex.init(gpa, pm.value.entries);
        }
    }

    var parent_safe_cache: std.StringHashMapUnmanaged(bool) = .empty;
    defer parent_safe_cache.deinit(gpa);

    // Hash each distinct selected layout's bytes and theme material once per
    // target build; every page using that layout mixes the fixed-size digests.
    var constant_digests: std.StringHashMapUnmanaged(LayoutConstantDigests) = .empty;
    defer constant_digests.deinit(gpa);

    const retained_cap = options.test_max_retained_output_bytes orelse default_max_retained_output_bytes;
    var retained_bytes: usize = 0;

    for (db.items(), 0..) |page, page_idx| {
        const sel_path = page_sel_paths[page_idx];
        const gop = try constant_digests.getOrPut(gpa, sel_path);
        if (!gop.found_existing) {
            var layout_hashed: u64 = 0;
            const layout_digest = cache.constantDigestCounted(
                cache.LAYOUT_DIGEST_DOMAIN,
                page_layout_bytes[page_idx],
                &layout_hashed,
            );
            var theme_hashed: u64 = 0;
            const theme_digest: ?[32]u8 = if (page_theme_material[page_idx].len > 0)
                cache.constantDigestCounted(
                    cache.THEME_DIGEST_DOMAIN,
                    page_theme_material[page_idx],
                    &theme_hashed,
                )
            else
                null;
            if (options.timings) |t| t.bump(.hash_bytes, layout_hashed + theme_hashed);
            gop.value_ptr.* = .{
                .layout = layout_digest,
                .theme = theme_digest,
            };
        }

        const fp = try fingerprintPage(
            gpa,
            page,
            page_idx,
            options,
            shared,
            page_layouts,
            page_sel_paths,
            gop.value_ptr.layout,
            gop.value_ptr.theme,
            site,
            &ref_node_map,
            &page_fragment_hits[page_idx],
        );
        fingerprints[page_idx] = fp.hex;
        harvest_keys[page_idx] = fp.harvest_key;
        page_body_offsets[page_idx] = fp.body_offset;
        page_line_bases[page_idx] = fp.line_base;
        if (options.timings) |t| {
            // Exact payload bytes fed across the shared content digest and
            // outer page fingerprint hashers so accounting cannot drift.
            t.bump(.hash_bytes, fp.hashed);
        }

        const skip_render = pageOutputIsFresh(
            io,
            gpa,
            dist_dir,
            page,
            options,
            fingerprints[page_idx],
            page_sel_paths[page_idx],
            if (freshness_index) |*idx| idx else null,
            &parent_safe_cache,
            &retained_bytes,
            retained_cap,
            &verified_outputs[page_idx],
        );
        is_dirty[page_idx] = !skip_render;
        if (skip_render) {
            if (options.timings) |t| t.bump(.fast_path_hits, 1);
        }
    }
    if (options.timings) |t| t.stop(.fingerprint);

    // Fingerprints identify changed page inputs; the shared frozen reverse
    // dependency story expands those seeds to parent/reference dependents.
    // This happens before workers and mutates only coordinator-owned state.
    // Keep verified_outputs across renderPages so dependency-expanded pages
    // whose assembled HTML matches their verified live bytes skip staging and
    // feed the post-render overlay from already-verified bytes/digests; any
    // page actually staged in renderPages clears its stale entry before the
    // overlay pass runs.
    if (options.incremental) {
        if (options.timings) |t| t.start(.dependency_expand);
        defer if (options.timings) |t| t.stop(.dependency_expand);
        try expandDirtySet(gpa, is_dirty, db.items(), site.nodes, &shared.dep_index);
    }

    return .{
        .fingerprints = fingerprints,
        .harvest_keys = harvest_keys,
        .is_dirty = is_dirty,
        .verified_outputs = verified_outputs,
        .page_fragment_hits = page_fragment_hits,
        .page_body_offsets = page_body_offsets,
        .page_line_bases = page_line_bases,
    };
}

/// Deferred per-page validation that depends on the heading index (#1216).
/// Runs in page order after heading harvest, checking each page's captured
/// fragment hits before its content-local images so diagnostic ordering,
/// loci, line numbers (`line_base`), and exit paths match the prior in-loop
/// validation exactly.
fn validateDeferredFragmentsAndAssets(
    gpa: std.mem.Allocator,
    db: *const PageDb,
    options: CompileOptions,
    shared: *const SharedCompileState,
    page_fragment_hits: []const std.ArrayList(wikilink.IdLoc),
    page_body_offsets: []const usize,
    page_line_bases: []const u32,
    heading_index: *const wikilink.HeadingIndex,
    content_assets: *const content_asset.SiteAssetInventory,
) !void {
    for (db.items(), 0..) |page, page_idx| {
        if (page_fragment_hits[page_idx].items.len > 0) {
            var wiki_fail: wikilink.FailInfo = .{};
            wikilink.validateFragmentHits(page_fragment_hits[page_idx].items, heading_index, &wiki_fail) catch |err| {
                if (err == error.ReferenceMissing or err == error.ReferenceSyntax or err == error.PathError) {
                    wikilink.printDiagnostic(gpa, err, page.source_path, wiki_fail, options.diagnostics);
                    return error.ReferenceFailed;
                }
                return err;
            };
        }

        // Validate content-local Markdown images every build (even when HTML is
        // cached). Asset *bytes* are not fingerprint inputs: a byte-only change
        // republishes the file without re-rendering HTML.
        const fail_line_base = page_line_bases[page_idx];
        const body_for_assets = shared.source_bytes[page_idx][page_body_offsets[page_idx]..];
        var asset_fail: content_asset.FailInfo = .{ .line_base = fail_line_base };
        const rewritten = content_asset.rewriteImageLinks(
            gpa,
            body_for_assets,
            &content_assets.pages[page_idx],
            page.output_path,
            &asset_fail,
            null,
        ) catch |err| {
            content_asset.printDiagnostic(gpa, err, page.source_path, asset_fail, options.diagnostics);
            return error.AssetFailed;
        };
        if (rewritten.ptr != body_for_assets.ptr) gpa.free(rewritten);
    }
}

const RenderPagesResult = struct {
    stats: CompileStats,
    staged_page_writes: u64 = 0,
    unchanged_page_reuses: u64 = 0,
};

fn renderPages(
    io: Io,
    gpa: std.mem.Allocator,
    content_dir: Io.Dir,
    stage_dir: Io.Dir,
    db: *PageDb,
    options: CompileOptions,
    source_bytes: []const []const u8,
    page_layouts: []const assemble.Layout,
    page_sel_paths: []const []const u8,
    is_dirty: []const bool,
    verified_outputs: []const VerifiedPageOutput,
    page_staged: []bool,
    site: *const FrozenSite,
    heading_index: *wikilink.HeadingIndex,
    theme_bundle: *theme_mod.ThemeBundle,
    content_assets: *content_asset.SiteAssetInventory,
    include_cache: ?*include_mod.IncludeCache,
) !RenderPagesResult {
    std.debug.assert(source_bytes.len == db.len());
    std.debug.assert(page_staged.len == db.len());
    @memset(page_staged, false);
    var stats: CompileStats = .{};
    var staged_page_writes: u64 = 0;
    var unchanged_page_reuses: u64 = 0;
    var intra_stage_renames: u64 = 0;

    if (options.timings) |t| t.start(.render);
    // Per-pass shared node maps (#726): workers/serial pages reuse them
    // read-only instead of rebuilding maps on every page.
    var shared_wiki_map = try buildSharedWikiNodeMap(gpa, site);
    defer if (shared_wiki_map) |*m| m.deinit(gpa);
    var shared_doclink_map = try buildSharedDoclinkNodeMap(gpa, site);
    defer if (shared_doclink_map) |*m| m.deinit(gpa);
    if (options.jobs > 1) {
        // Workers reuse immutable `source_bytes` and must never touch the
        // coordinator's non-atomic timing recorder.
        var worker_options = options;
        worker_options.timings = null;
        var ctx = ParallelContext{
            .gpa = gpa,
            .io = io,
            .content_dir = content_dir,
            .dist_dir = stage_dir,
            .db = db,
            .page_layouts = page_layouts,
            .page_sel_paths = page_sel_paths,
            .source_bytes = source_bytes,
            .options = worker_options,
            .is_dirty = is_dirty,
            .verified_outputs = verified_outputs,
            .page_staged = page_staged,
            .site = site,
            .shared_node_map = if (shared_wiki_map) |*m| m else null,
            .shared_doclink_map = if (shared_doclink_map) |*m| m else null,
            .heading_index = heading_index,
            .theme = theme_bundle,
            .content_assets = content_assets,
            .include_cache = include_cache,
        };

        const num_workers = @min(options.jobs, db.len());
        var threads = try gpa.alloc(std.Thread, num_workers);
        defer gpa.free(threads);

        var spawned_count: usize = 0;
        errdefer {
            ctx.mutex.lockUncancelable(io);
            ctx.shared_error = error.ThreadSpawnFailed;
            ctx.mutex.unlock(io);
            for (threads[0..spawned_count]) |t| {
                t.join();
            }
        }

        for (threads[0..num_workers]) |*t| {
            t.* = try std.Thread.spawn(.{}, parallelWorker, .{&ctx});
            spawned_count += 1;
        }

        const spawned_threads = threads[0..spawned_count];
        spawned_count = 0; // Disable errdefer joining

        for (spawned_threads) |t| {
            t.join();
        }

        if (ctx.shared_error) |err| {
            return err;
        }

        stats.pages_attempted = db.len();
        stats.pages_written = ctx.pages_written;
        stats.pages_reused = @intCast(ctx.unchanged_page_reuses);
        stats.pages_rendered = stats.pages_written + stats.pages_reused;
        staged_page_writes = ctx.staged_page_writes;
        unchanged_page_reuses = ctx.unchanged_page_reuses;
        intra_stage_renames = ctx.intra_stage_renames;
        stats.peak_whiteboard_capacity = ctx.peak_whiteboard_capacity;
        stats.last_reset_capacity = 0;

        for (db.items(), 0..) |page, page_idx| {
            if (is_dirty[page_idx]) {
                if (!options.quiet) {
                    if (page_staged[page_idx]) {
                        std.debug.print("  wrote {s}/{s}\n", .{ options.dist_dir, page.output_path });
                    } else {
                        std.debug.print("  unchanged {s}/{s}\n", .{ options.dist_dir, page.output_path });
                    }
                }
            } else {
                if (!options.quiet) {
                    std.debug.print("  cached {s}/{s}\n", .{ options.dist_dir, page.output_path });
                }
            }
        }
    } else {
        var doc_arena = std.heap.ArenaAllocator.init(gpa);
        defer doc_arena.deinit();

        for (db.items(), 0..) |*page, page_index| {
            defer {
                _ = doc_arena.reset(.free_all);
                stats.last_reset_capacity = doc_arena.queryCapacity();
            }

            stats.pages_attempted += 1;

            if (is_dirty[page_index]) {
                const outcome = try renderAndPublishPageOutcome(
                    io,
                    gpa,
                    content_dir,
                    stage_dir,
                    page,
                    page_layouts[page_index],
                    &doc_arena,
                    options,
                    page_index,
                    .{
                        .site = site,
                        .selected_layout_path = page_sel_paths[page_index],
                        .shared_node_map = if (shared_wiki_map) |*m| m else null,
                        .shared_doclink_map = if (shared_doclink_map) |*m| m else null,
                        .heading_index = heading_index,
                        .theme = theme_bundle,
                        .page_assets = &content_assets.pages[page_index],
                        .include_cache = include_cache,
                        .source_bytes = source_bytes[page_index],
                        .direct_stage = true,
                        .verified_output = &verified_outputs[page_index],
                    },
                );
                page_staged[page_index] = (outcome != .reused_unchanged);
                stats.pages_rendered += 1;
                switch (outcome) {
                    .staged_direct, .staged_atomic => {
                        stats.pages_written += 1;
                        staged_page_writes += 1;
                        if (outcome == .staged_atomic) intra_stage_renames += 1;
                        if (!options.quiet) {
                            std.debug.print("  wrote {s}/{s}\n", .{ options.dist_dir, page.output_path });
                        }
                    },
                    .reused_unchanged => {
                        stats.pages_reused += 1;
                        unchanged_page_reuses += 1;
                        if (!options.quiet) {
                            std.debug.print("  unchanged {s}/{s}\n", .{ options.dist_dir, page.output_path });
                        }
                    },
                }
            } else {
                if (!options.quiet) {
                    std.debug.print("  cached {s}/{s}\n", .{ options.dist_dir, page.output_path });
                }
            }

            const cap = doc_arena.queryCapacity();
            if (cap > stats.peak_whiteboard_capacity) stats.peak_whiteboard_capacity = cap;
        }
    }
    if (options.timings) |t| {
        t.bump(.staged_page_writes, staged_page_writes);
        t.bump(.unchanged_page_reuses, unchanged_page_reuses);
        if (intra_stage_renames > 0) t.bump(.stage_renames, intra_stage_renames);
        t.stop(.render);
    }

    return .{
        .stats = stats,
        .staged_page_writes = staged_page_writes,
        .unchanged_page_reuses = unchanged_page_reuses,
    };
}

fn writeIncrementalCaches(
    io: Io,
    gpa: std.mem.Allocator,
    db: *const PageDb,
    options: CompileOptions,
    stage_dir: Io.Dir,
    fingerprints: []const []const u8,
    page_sel_paths: []const []const u8,
    verified_outputs: []const VerifiedPageOutput,
    heading_snapshot: *const HeadingHarvestSnapshot,
) !u64 {
    if (!options.incremental) return 0;
    if (options.test_fail_cache_publish) return error.TestInjectedCachePublishFailure;

    const cache_entries = try gpa.alloc(CacheEntry, db.len());
    defer gpa.free(cache_entries);
    for (db.items(), 0..) |page, page_idx| {
        const verified = &verified_outputs[page_idx];
        cache_entries[page_idx] = .{
            .entity_id = page.entity_id,
            .source_path = page.source_path,
            .fingerprint = fingerprints[page_idx],
            .output_path = page.output_path,
            .selected_layout = page_sel_paths[page_idx],
            .output_size = if (verified.has_digest) verified.size else 0,
            .output_digest = if (verified.has_digest) &verified.digest else "",
        };
    }

    var atomic_manifest = try stage_dir.createFileAtomic(io, ".boris-cache/manifest.json", .{
        .replace = true,
        .make_path = true,
    });
    defer atomic_manifest.deinit(io);

    var m_buf: [64 * 1024]u8 = undefined;
    var m_writer = atomic_manifest.file.writer(io, &m_buf);
    try writeCacheManifest(gpa, &m_writer.interface, .{
        .format_version = cache.CACHE_FORMAT_VERSION,
        .entries = cache_entries,
    });
    try m_writer.flush();

    try atomic_manifest.replace(io);
    if (options.timings) |t| t.bump(.stage_renames, 1);

    // Persist heading harvest for the next incremental run (#58).
    {
        var atomic_hh = try stage_dir.createFileAtomic(io, ".boris-cache/heading-harvest.json", .{
            .replace = true,
            .make_path = true,
        });
        defer atomic_hh.deinit(io);
        var hh_buf: [64 * 1024]u8 = undefined;
        var hh_writer = atomic_hh.file.writer(io, &hh_buf);
        try writeHeadingHarvestCache(gpa, &hh_writer.interface, heading_snapshot.entries);
        try hh_writer.flush();
        try atomic_hh.replace(io);
        if (options.timings) |t| t.bump(.stage_renames, 1);
    }
    return 2;
}

const SiteOverlay = struct {
    wke: ?standard_site_emit.WellKnownEmission = null,
    prior_emitted: bool = false,
    staged_files: u64 = 0,

    fn deinit(self: *SiteOverlay, gpa: std.mem.Allocator) void {
        if (self.wke) |*w| w.deinit(gpa);
    }
};

/// Single coordinator-sequential post-render overlay pass (#1206 + #1211).
///
/// Each page's HTML bytes are visited once: unstaged pages (clean cached pages
/// and dependency-expanded unchanged reuses) within the retention cap reuse the
/// verified bytes already read during freshness verification; actually-staged
/// pages are read once from `stage_dir` and hashed once; spilled unstaged pages
/// are read once directly from `dist_dir` (never probing `stage_dir`) while
/// reusing their verified digest. Those bytes feed rendered-search extraction,
/// output link auditing, incremental manifest digests, sitemap verification,
/// and artifact inventory without repeated overlay scans.
///
/// Post-commit evidence (`publication_checks`, `publication_claims`,
/// `publication_touches`, `publication_proof_pack`, and `evidence_state`)
/// deliberately remains outside this pass and reopens committed target files
/// after `commitStagedTree` per `docs/contracts/publication-checks.md`.
fn runPostRenderOverlay(
    io: Io,
    gpa: std.mem.Allocator,
    db: *const PageDb,
    options: CompileOptions,
    stage_dir: Io.Dir,
    dist_dir_opt: ?Io.Dir,
    fingerprints: []const []const u8,
    page_sel_paths: []const []const u8,
    page_staged: []const bool,
    verified_outputs: []VerifiedPageOutput,
    heading_snapshot: *const HeadingHarvestSnapshot,
    theme_bundle: *const theme_mod.ThemeBundle,
    content_assets: *const content_asset.SiteAssetInventory,
    static_entries: []const static_files.Entry,
    prior_sitemap_marker_present: bool,
    current_cleanup_paths: *std.ArrayList([]const u8),
) !SiteOverlay {
    if (options.incremental and options.test_fail_cache_publish) {
        return error.TestInjectedCachePublishFailure;
    }

    const live_overlay_dir = dist_dir_opt orelse stage_dir;
    var staged_files: u64 = 0;

    var analysis_cache_arena = std.heap.ArenaAllocator.init(gpa);
    defer analysis_cache_arena.deinit();
    var analysis_cache: ?doctor_analysis_cache.Cache = null;
    var analysis_cache_reuse_possible = false;
    for (page_staged) |staged| {
        if (!staged) analysis_cache_reuse_possible = true;
    }
    if (options.incremental and analysis_cache_reuse_possible) {
        if (options.timings) |t| t.start(.search);
        analysis_cache = doctor_analysis_cache.load(io, live_overlay_dir, analysis_cache_arena.allocator(), options.target_name, pipeline.compiler_id);
        if (options.timings) |t| t.stop(.search);
    }

    var feed_precomputed: ?artifact_inventory.Precomputed = null;
    if (options.feed) |feed| {
        const bytes = try renderTargetFeed(gpa, db, options);
        defer gpa.free(bytes);
        if (std.fs.path.dirname(feed.path)) |parent| try stage_dir.createDirPath(io, parent);
        try stage_dir.writeFile(io, .{ .sub_path = feed.path, .data = bytes });
        staged_files += 1;
        feed_precomputed = .{
            .bytes = bytes.len,
            .sha256 = cache.hexDigest(cache.hashBytes(bytes)),
        };
        if (options.timings) |t| t.bump(.output_hashes, 1);
    }

    // Complete intended output route manifest for the output link audit.
    var intended: std.StringHashMapUnmanaged(void) = .empty;
    defer intended.deinit(gpa);
    const audit_content_outs = try content_assets.collectOutputPaths(gpa);
    defer gpa.free(audit_content_outs);
    const intended_cap = db.len() + audit_content_outs.len + theme_bundle.assets.len + static_entries.len + 2;
    if (std.math.cast(u32, intended_cap)) |cap| {
        try intended.ensureTotalCapacity(gpa, cap);
    }
    for (db.items()) |page| try intended.put(gpa, page.output_path, {});
    for (audit_content_outs) |p| try intended.put(gpa, p, {});
    for (theme_bundle.assets) |a| try intended.put(gpa, a.rel_path, {});
    for (static_entries) |entry| try intended.put(gpa, entry.rel_path, {});
    if (options.sitemap_path) |path| try intended.put(gpa, path, {});
    if (options.feed) |feed| try intended.put(gpa, feed.path, {});

    var search_docs: std.ArrayList(search_index.Document) = .empty;
    var search_docs_owned: std.ArrayList(bool) = .empty;
    defer {
        for (search_docs.items, search_docs_owned.items) |doc, owned| {
            if (owned) search_index.freeDocument(gpa, doc);
        }
        search_docs.deinit(gpa);
        search_docs_owned.deinit(gpa);
    }
    try search_docs.ensureTotalCapacity(gpa, db.len());
    try search_docs_owned.ensureTotalCapacity(gpa, db.len());

    var sitemap_page_paths: std.ArrayList([]const u8) = .empty;
    defer sitemap_page_paths.deinit(gpa);
    if (options.sitemap_path != null) {
        try sitemap_page_paths.ensureTotalCapacity(gpa, db.len());
    }

    var id_index: link_audit.IdIndex = .{};
    defer link_audit.freeIdIndex(gpa, &id_index);
    var pending_fragments: std.ArrayList(link_audit.PendingFragment) = .empty;
    defer link_audit.freePendingFragments(gpa, &pending_fragments);
    var findings: std.ArrayList(link_audit.Finding) = .empty;
    defer link_audit.freeFindings(gpa, &findings);
    var link_audit_opts = link_audit.Options{
        .publication_location = options.publication_location,
        .allow_markdown_literals = options.allow_markdown_literals,
        .id_index = &id_index,
        .fragments = &pending_fragments,
    };
    if (options.timings) |t| {
        link_audit_opts.resolution_counter = t.counterPtr(.link_resolutions);
        link_audit_opts.fast_path_counter = t.counterPtr(.fast_path_hits);
    }

    for (db.items(), 0..) |page, page_idx| {
        var owned_html: ?[]u8 = null;
        defer if (owned_html) |b| gpa.free(b);
        var html_digest_exact = false;

        if (verified_outputs[page_idx].bytes) |retained| {
            std.debug.assert(!page_staged[page_idx] and verified_outputs[page_idx].has_digest);
            owned_html = retained;
            html_digest_exact = true;
            verified_outputs[page_idx].bytes = null;
        } else if (page_staged[page_idx]) {
            const bytes = readFileAlloc(io, stage_dir, page.output_path, gpa) catch |err| switch (err) {
                error.FileNotFound => {
                    if (page.status != .draft) return error.FileNotFound;
                    if (std.mem.endsWith(u8, page.output_path, ".html")) {
                        try link_audit.appendMissingPageFinding(gpa, &findings, page.output_path);
                    }
                    continue;
                },
                else => return err,
            };
            owned_html = bytes;
            if (options.timings) |t| t.bump(.output_reads, 1);
            const raw = cache.hashBytes(bytes);
            const digest = cache.hexDigest(raw);
            if (options.timings) |t| t.bump(.output_hashes, 1);
            verified_outputs[page_idx] = .{
                .has_digest = true,
                .size = bytes.len,
                .raw_digest = raw,
                .digest = digest,
                .bytes = null,
            };
            html_digest_exact = true;
        } else {
            // Unstaged page (clean cached or unchanged cascade reuse) spilled
            // past the retained-bytes cap: read once directly from `dist_dir`
            // (never probing `stage_dir`) and reuse its verified digest unless
            // the length changed.
            const bytes = readFileAlloc(io, live_overlay_dir, page.output_path, gpa) catch |err| switch (err) {
                error.FileNotFound => {
                    if (page.status != .draft) return error.FileNotFound;
                    if (std.mem.endsWith(u8, page.output_path, ".html")) {
                        try link_audit.appendMissingPageFinding(gpa, &findings, page.output_path);
                    }
                    continue;
                },
                else => return err,
            };
            owned_html = bytes;
            if (options.timings) |t| t.bump(.output_reads, 1);
            if (!verified_outputs[page_idx].has_digest or bytes.len != verified_outputs[page_idx].size) {
                const raw = cache.hashBytes(bytes);
                const digest = cache.hexDigest(raw);
                if (options.timings) |t| t.bump(.output_hashes, 1);
                verified_outputs[page_idx] = .{
                    .has_digest = true,
                    .size = bytes.len,
                    .raw_digest = raw,
                    .digest = digest,
                    .bytes = null,
                };
                html_digest_exact = true;
            }
        }

        const html = owned_html.?;
        if (page.status != .draft) {
            {
                if (options.timings) |t| t.start(.search);
                defer if (options.timings) |t| t.stop(.search);
                var doc: ?search_index.Document = null;
                if (analysis_cache) |*entries_cache| {
                    if (html_digest_exact) {
                        if (entries_cache.lookup(verified_outputs[page_idx].digest)) |cached| {
                            if (cached.search_document) |cached_document| {
                                if (options.test_analysis_cache_hits) |hits| hits.* += 1;
                                doc = .{
                                    .path = page.output_path,
                                    .title = if (cached.search_title_is_path) page.output_path else cached_document.title,
                                    .sections = cached_document.sections,
                                };
                            }
                        }
                    }
                }
                var doc_owned = true;
                if (doc == null) {
                    doc = try search_index.indexHtml(gpa, page.output_path, html, false);
                } else {
                    doc_owned = false;
                }
                search_docs.appendAssumeCapacity(doc.?);
                search_docs_owned.appendAssumeCapacity(doc_owned);
            }
            if (options.sitemap_path != null) {
                sitemap_page_paths.appendAssumeCapacity(page.output_path);
            }
        }
        if (std.mem.endsWith(u8, page.output_path, ".html")) {
            if (options.timings) |t| t.start(.link_audit);
            defer if (options.timings) |t| t.stop(.link_audit);
            try link_audit.auditDocumentWithOptions(gpa, &intended, page.output_path, html, link_audit_opts, &findings);
        }
    }

    staged_files += try writeIncrementalCaches(
        io,
        gpa,
        db,
        options,
        stage_dir,
        fingerprints,
        page_sel_paths,
        verified_outputs,
        heading_snapshot,
    );

    const search_precomputed: artifact_inventory.Precomputed = blk: {
        if (options.timings) |t| t.start(.search);
        defer if (options.timings) |t| t.stop(.search);
        const written = try search_index.writeDocumentsHashed(io, gpa, stage_dir, search_docs.items);
        if (options.timings) |t| {
            t.bump(.output_hashes, 1);
            t.bump(.stage_renames, 1);
        }
        staged_files += 1;
        break :blk .{
            .bytes = written.bytes,
            .sha256 = cache.hexDigest(written.digest),
        };
    };

    var sitemap_precomputed: ?artifact_inventory.Precomputed = null;
    if (options.sitemap_path) |sitemap_path| {
        const written = try sitemap.writeStagedHashed(
            io,
            gpa,
            stage_dir,
            sitemap_path,
            options.site_url.?,
            sitemap_page_paths.items,
        );
        if (options.timings) |t| {
            t.bump(.output_hashes, 1);
            t.bump(.stage_renames, 1);
        }
        staged_files += 1;
        sitemap_precomputed = .{
            .bytes = written.bytes,
            .sha256 = cache.hexDigest(written.digest),
        };
        if (options.test_fail_after_sitemap_stage) return error.TestInjectedSitemapFailure;
    }
    if (options.sitemap_path != null or prior_sitemap_marker_present) {
        try stageSitemapOwnership(io, stage_dir, options.sitemap_path);
        if (options.timings) |t| t.bump(.stage_renames, 1);
        staged_files += 1;
    }

    var wke: ?standard_site_emit.WellKnownEmission = null;
    errdefer if (wke) |*w| w.deinit(gpa);
    var prior_emitted = false;
    if (options.standard_site_verification) |ctx| {
        if (dist_dir_opt) |dist_dir| {
            prior_emitted = (try standard_site_emit.readPriorOwnershipCounted(
                io,
                gpa,
                dist_dir,
                if (options.timings) |t| t.counterPtr(.output_reads) else null,
            )).emitted;
        }
        wke = try standard_site_emit.writeWellKnownOverlay(io, gpa, stage_dir, ctx.surfaces);
        if (options.timings) |t| t.bump(.stage_renames, 1);
        staged_files += 1;
        try standard_site_emit.stageOwnership(io, stage_dir, ctx.surfaces.well_known.emittable);
        if (options.timings) |t| t.bump(.stage_renames, 1);
        staged_files += 1;
    }

    {
        if (options.timings) |t| t.start(.link_audit);
        defer if (options.timings) |t| t.stop(.link_audit);
        try link_audit.checkPendingFragments(gpa, pending_fragments.items, &id_index, &findings);
    }
    try reportLinkAuditFindings(options.diagnostics, findings.items);

    try writeInventoryOverlay(
        io,
        gpa,
        db,
        options,
        stage_dir,
        live_overlay_dir,
        verified_outputs,
        search_precomputed,
        sitemap_precomputed,
        feed_precomputed,
        theme_bundle,
        content_assets,
        static_entries,
        current_cleanup_paths,
    );
    staged_files += 1;

    return .{ .wke = wke, .prior_emitted = prior_emitted, .staged_files = staged_files };
}

fn writeInventoryOverlay(
    io: Io,
    gpa: std.mem.Allocator,
    db: *const PageDb,
    options: CompileOptions,
    stage_dir: Io.Dir,
    dist_dir: Io.Dir,
    verified_outputs: []const VerifiedPageOutput,
    search_precomputed: artifact_inventory.Precomputed,
    sitemap_precomputed: ?artifact_inventory.Precomputed,
    feed_precomputed: ?artifact_inventory.Precomputed,
    theme_bundle: *const theme_mod.ThemeBundle,
    content_assets: *const content_asset.SiteAssetInventory,
    static_entries: []const static_files.Entry,
    current_cleanup_paths: *std.ArrayList([]const u8),
) !void {
    var inventory_inputs: std.ArrayList(artifact_inventory.Input) = .empty;
    defer inventory_inputs.deinit(gpa);
    var content_asset_count: usize = 0;
    for (content_assets.pages) |page_assets| content_asset_count += page_assets.entries.len;
    try inventory_inputs.ensureTotalCapacity(
        gpa,
        db.len() + theme_bundle.assets.len + content_asset_count + static_entries.len + 3,
    );
    for (db.items(), 0..) |page, page_idx| {
        const verified = &verified_outputs[page_idx];
        try inventory_inputs.append(gpa, .{
            .spec = .{
                .path = page.output_path,
                .kind = .html_page,
                .producer = "html-render",
                .required = true,
                .allow_live = true,
                // #752: a draft page is emitted but deliberately unadvertised.
                // The rendered-search check consumes this so its eligible subject
                // set mirrors the search producer's own filtered slice.
                .advertised = page.status != .draft,
            },
            .source = if (verified.has_digest) .{ .precomputed = .{
                .bytes = @intCast(verified.size),
                .sha256 = verified.digest,
            } } else .overlay,
        });
    }
    for (theme_bundle.assets) |asset| {
        try inventory_inputs.append(gpa, .{
            .spec = .{
                .path = asset.rel_path,
                .kind = .theme_asset,
                .producer = "theme-assets",
                .required = true,
            },
            .source = .{ .memory = asset.bytes },
        });
    }
    for (content_assets.pages) |page_assets| {
        for (page_assets.entries) |asset| {
            try inventory_inputs.append(gpa, .{
                .spec = .{
                    .path = asset.output_rel,
                    .kind = .content_asset,
                    .producer = "content-assets",
                    .required = true,
                },
                .source = .{ .memory = asset.bytes },
            });
        }
    }
    try inventory_inputs.append(gpa, .{
        .spec = .{
            .path = search_index.output_path,
            .kind = .rendered_search,
            .producer = "rendered-search",
            .required = true,
            .format_version = "1",
        },
        .source = .{ .precomputed = search_precomputed },
    });
    if (options.sitemap_path) |sitemap_path| {
        try inventory_inputs.append(gpa, .{
            .spec = .{
                .path = sitemap_path,
                .kind = .sitemap,
                .producer = "sitemap",
                .required = true,
                .format_version = "1",
            },
            .source = .{ .precomputed = sitemap_precomputed.? },
        });
    }
    if (options.feed) |feed| {
        try inventory_inputs.append(gpa, .{
            .spec = .{
                .path = feed.path,
                .kind = .rss,
                .producer = "rss",
                .required = true,
                .format_version = "2.0",
            },
            .source = .{ .precomputed = feed_precomputed.? },
        });
    }
    for (static_entries) |entry| {
        try inventory_inputs.append(gpa, .{
            .spec = .{
                .path = entry.rel_path,
                .kind = .static_file,
                .producer = "static-files",
                .required = true,
            },
            .source = .overlay,
        });
    }
    // Cleanup ownership is derived from the same inventory inputs that prove
    // publication, so a newly inventoried producer cannot be omitted from the
    // protection set by a separate hand-maintained list.
    try current_cleanup_paths.ensureUnusedCapacity(gpa, inventory_inputs.items.len);
    for (inventory_inputs.items) |input| {
        current_cleanup_paths.appendAssumeCapacity(input.spec.path);
    }
    if (options.test_fail_before_inventory_write) return error.TestInjectedInventoryWriteFailure;
    if (options.timings) |t| t.start(.inventory);
    defer if (options.timings) |t| t.stop(.inventory);
    try artifact_inventory.writeInputsOverlayCounted(
        io,
        gpa,
        stage_dir,
        dist_dir,
        options.target_name,
        inventory_inputs.items,
        if (options.timings) |t| .{
            .output_reads = t.counterPtr(.output_reads),
            .output_hashes = t.counterPtr(.output_hashes),
        } else .{},
    );
    if (options.timings) |t| t.bump(.stage_renames, 1);
}

fn protectLegacyV6OutputPaths(
    gpa: std.mem.Allocator,
    victim_selection: *output_cleanup.CleanupVictimSelection,
    legacy_v6_manifest: ?std.json.Parsed(ParsedCacheManifest),
) !void {
    const lm = legacy_v6_manifest orelse return;
    for (lm.value.entries) |entry| {
        try victim_selection.protectLegacyV6OutputPath(gpa, entry.output_path);
    }
}

fn commitStagedTree(
    io: Io,
    gpa: std.mem.Allocator,
    cwd: Io.Dir,
    stage_dir: Io.Dir,
    dist_dir: Io.Dir,
    prior_sitemap_path: ?[]const u8,
    sitemap_path: ?[]const u8,
    dist_dir_rel: []const u8,
    prior_inventory: ?*const artifact_inventory.Inventory,
    current_cleanup_paths: []const []const u8,
    legacy_v6_manifest: ?std.json.Parsed(ParsedCacheManifest),
    test_fail_commit_publish_path: ?[]const u8,
    recorder: ?*timings.Recorder,
) !void {
    if (recorder) |t| t.start(.stage_commit);
    defer if (recorder) |t| t.stop(.stage_commit);

    // Move an obsolete compiler-owned sitemap aside immediately before commit.
    // A failed commit restores it; a successful commit removes the backup with
    // checked I/O rather than leaving best-effort post-commit debris.
    const sitemap_backup_rel = try std.fmt.allocPrint(gpa, "{s}.boris-sitemap-prev", .{dist_dir_rel});
    defer gpa.free(sitemap_backup_rel);
    var sitemap_backed_up = false;
    const sitemap_changed = if (prior_sitemap_path) |old|
        sitemap_path == null or !std.mem.eql(u8, old, sitemap_path.?)
    else
        false;
    if (sitemap_changed) {
        const prior_path = prior_sitemap_path.?;
        var precommit_outputs = output_cleanup.CurrentOutputs.init(current_cleanup_paths);
        defer precommit_outputs.deinit(gpa);
        var victim_selection = output_cleanup.CleanupVictimSelection.init(prior_inventory, &precommit_outputs);
        defer victim_selection.deinit(gpa);
        try protectLegacyV6OutputPaths(gpa, &victim_selection, legacy_v6_manifest);
        const ownership_transfer = try victim_selection.mayDeletePriorArtifact(io, gpa, dist_dir, .sitemap, prior_path);
        if (ownership_transfer) {
            cwd.deleteFile(io, sitemap_backup_rel) catch |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            };
            if (output_cleanup.statFileConfined(io, dist_dir, prior_path)) |stat| {
                if (stat.kind == .sym_link) return error.TargetOutputSymlink;
                if (stat.kind != .file) return error.SitemapOwnershipCorrupt;
                try output_cleanup.renameFileFromConfinedSource(io, dist_dir, prior_path, cwd, sitemap_backup_rel);
                sitemap_backed_up = true;
            } else |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            }
        }
    }

    // Search, sitemap, and ownership metadata are members of the same staged
    // target commit as HTML.
    var publish_stats: compile_stage.PublishStats = .{};
    defer if (recorder) |t| {
        t.bump(.committed_files, publish_stats.committed_files);
        t.bump(.stage_renames, publish_stats.renames);
    };
    compile_stage.publishStageTreeWithOptions(
        io,
        gpa,
        stage_dir,
        dist_dir,
        .{
            .deferred_path = artifact_inventory.output_path,
            .stats = &publish_stats,
            .test_fail_before_publish_path = test_fail_commit_publish_path,
        },
    ) catch |err| {
        if (sitemap_backed_up) {
            try output_cleanup.renameFileToConfinedDestination(io, cwd, sitemap_backup_rel, dist_dir, prior_sitemap_path.?);
            // Restore the ownership marker too in case `.boris-cache/sitemap-output-path`
            // was already promoted before the failing payload, so a subsequent retry
            // still sees and cleans up `prior_sitemap_path`.
            stageSitemapOwnership(io, dist_dir, prior_sitemap_path) catch {};
        }
        return err;
    };
    if (sitemap_backed_up) try cwd.deleteFile(io, sitemap_backup_rel);
}

fn publishStandardSiteReport(
    io: Io,
    gpa: std.mem.Allocator,
    db: *const PageDb,
    dist_dir: Io.Dir,
    page_layouts: []const assemble.Layout,
    ctx: *const standard_site_emit.VerificationContext,
    wke: *const standard_site_emit.WellKnownEmission,
    prior_emitted: bool,
    victim_selection: *output_cleanup.CleanupVictimSelection,
) !void {
    if (prior_emitted and !ctx.surfaces.well_known.emittable) {
        const ownership_proven = output_cleanup.fileBytesMatchConfined(io, dist_dir, standard_site.well_known_path, ctx.surfaces.well_known.content) catch |err| switch (err) {
            error.TargetOutputSymlink => return err,
            else => false,
        };
        if (ownership_proven and !try victim_selection.conflicts(io, gpa, dist_dir, standard_site.well_known_path)) {
            output_cleanup.deleteFileConfined(io, dist_dir, standard_site.well_known_path) catch |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            };
        }
    }
    var doc_emissions: std.ArrayList(standard_site_emit.DocumentEmission) = .empty;
    defer {
        for (doc_emissions.items) |d| d.deinit(gpa);
        doc_emissions.deinit(gpa);
    }
    for (db.items(), 0..) |p, i| {
        const at_uri = standard_site_emit.documentAtUri(gpa, ctx.surfaces, p.entity_id) orelse continue;
        try doc_emissions.append(gpa, .{
            .entity_id = try gpa.dupe(u8, p.entity_id),
            .at_uri = try gpa.dupe(u8, at_uri),
            .status = if (page_layouts[i].has_head) .emitted else .not_verified,
        });
    }
    const report_json = try standard_site_emit.renderReport(gpa, wke, doc_emissions.items);
    defer gpa.free(report_json);
    try standard_site_emit.writeReport(io, dist_dir, report_json);
}

fn cacheEntryHexFieldWellFormed(value: []const u8) bool {
    if (value.len != 64) return false;
    for (value) |byte| {
        if (!((byte >= '0' and byte <= '9') or (byte >= 'a' and byte <= 'f'))) return false;
    }
    return true;
}

fn cacheEntryOutputPathIsConsistent(entry: ParsedCacheEntry) bool {
    if (!identity.validateEntityId(entry.entity_id)) return false;
    if (entry.output_path.len != entry.entity_id.len + ".html".len) return false;
    if (!std.mem.startsWith(u8, entry.output_path, entry.entity_id)) return false;
    return std.mem.endsWith(u8, entry.output_path, ".html");
}

fn legacyV6RetirementCandidateWellFormed(entry: ParsedCacheEntry) bool {
    if (!cacheEntryOutputPathIsConsistent(entry)) return false;
    if (!artifact_inventory.validateRelativePath(entry.output_path)) return false;
    if (!cacheEntryHexFieldWellFormed(entry.fingerprint)) return false;
    if (!cacheEntryHexFieldWellFormed(entry.output_digest)) return false;
    return entry.output_size != 0;
}

fn legacyV6InventoryRecordCorroboratesEntry(entry: ParsedCacheEntry, record: artifact_inventory.Record) bool {
    const record_bytes = std.math.cast(u64, record.bytes) orelse return false;
    if (entry.output_size != record_bytes) return false;
    return std.mem.eql(u8, entry.output_digest, &record.sha256);
}

fn mayDeleteLegacyV6RetirementCandidate(
    io: Io,
    gpa: std.mem.Allocator,
    dist_dir: Io.Dir,
    victim_selection: *output_cleanup.CleanupVictimSelection,
    entry: ParsedCacheEntry,
) !bool {
    if (!legacyV6RetirementCandidateWellFormed(entry)) return false;
    const inventory = victim_selection.prior_inventory orelse return false;
    const record = output_cleanup.committedArtifactRecord(inventory, .html_page, entry.output_path) orelse return false;
    if (!legacyV6InventoryRecordCorroboratesEntry(entry, record)) return false;
    return victim_selection.mayDeletePriorArtifact(io, gpa, dist_dir, .html_page, entry.output_path);
}

/// Select retired pages while the committed ownership proof is still intact.
/// An unsafe parent must fail here, before the new inventory replaces it.
/// Paths borrow the prior inventory/manifest through post-commit cleanup.
fn planPageRetirements(
    io: Io,
    gpa: std.mem.Allocator,
    dist_dir: Io.Dir,
    prior_inventory: ?*const artifact_inventory.Inventory,
    current_cleanup_paths: []const []const u8,
    cache_state: *const IncrementalCacheState,
    retired: *std.ArrayList([]const u8),
) !void {
    const inventory = prior_inventory orelse return;
    var current_outputs = output_cleanup.CurrentOutputs.init(current_cleanup_paths);
    defer current_outputs.deinit(gpa);
    var selection = output_cleanup.CleanupVictimSelection.init(inventory, &current_outputs);
    defer selection.deinit(gpa);

    if (cache_state.legacy_v6_manifest) |lm| {
        for (lm.value.entries) |entry| {
            if (try mayDeleteLegacyV6RetirementCandidate(io, gpa, dist_dir, &selection, entry)) {
                try retired.append(gpa, entry.output_path);
            }
        }
        return;
    }

    // Full builds can leave no manifest, or a v7 manifest from an older
    // incremental build. Only the inventory describes the last publication.
    // Never interpret an unreadable, malformed or unknown cache as absent.
    if (!cache_state.manifest_missing and cache_state.parsed_manifest == null) return;
    var live: std.StringHashMapUnmanaged(void) = .empty;
    defer live.deinit(gpa);
    for (current_cleanup_paths) |path| try live.put(gpa, path, {});
    for (inventory.records) |record| {
        if (record.kind != .html_page or record.status != .committed or live.contains(record.path)) continue;
        if (!std.mem.endsWith(u8, record.path, ".html") or
            !identity.validateEntityId(record.path[0 .. record.path.len - ".html".len])) continue;
        if (try selection.mayDeletePriorArtifact(io, gpa, dist_dir, .html_page, record.path)) {
            try retired.append(gpa, record.path);
        }
    }
}

fn cleanupStaleOutputs(
    io: Io,
    gpa: std.mem.Allocator,
    dist_dir: Io.Dir,
    db: *const PageDb,
    options: CompileOptions,
    theme_bundle: *const theme_mod.ThemeBundle,
    content_assets: *const content_asset.SiteAssetInventory,
    theme_root: []const u8,
    retired_pages: []const []const u8,
    static_entries: []const static_files.Entry,
    victim_selection: *output_cleanup.CleanupVictimSelection,
) !void {
    // Live page-output set for this build. Shared by stale cleanup AND the theme
    // scrub below, so a page published under `assets/` is never mistaken for an
    // orphan theme asset.
    var live_paths: std.StringHashMapUnmanaged(void) = .empty;
    defer live_paths.deinit(gpa);
    for (db.items()) |p| {
        try live_paths.put(gpa, p.output_path, {});
    }
    if (options.sitemap_path) |path| try live_paths.put(gpa, path, {});
    if (options.feed) |feed| try live_paths.put(gpa, feed.path, {});

    if (options.incremental) {
        for (retired_pages) |path| {
            // Recheck live bytes and runtime aliases against the committed tree.
            if (!try victim_selection.mayDeletePriorArtifact(io, gpa, dist_dir, .html_page, path)) continue;
            output_cleanup.deleteFileConfined(io, dist_dir, path) catch |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            };
        }
    } else {
        // Full rebuild: remove html outputs under dist that are not in this build.
        // Skip live theme-owned assets (e.g. assets/embed.html): copyAssetsToOutput
        // publishes them into dist/, and they are not page outputs. Orphan theme
        // assets are handled by scrubOrphanThemeAssets below (#61).
        // Skip content-local `*.assets/**` files (including .html embeds).
        var theme_html_assets: std.StringHashMapUnmanaged(void) = .empty;
        defer theme_html_assets.deinit(gpa);
        for (theme_bundle.assets) |a| {
            if (std.mem.endsWith(u8, a.rel_path, ".html")) {
                try theme_html_assets.put(gpa, a.rel_path, {});
            }
        }
        var content_html_assets: std.StringHashMapUnmanaged(void) = .empty;
        defer content_html_assets.deinit(gpa);
        for (content_assets.pages) |page_bundle| {
            for (page_bundle.entries) |e| {
                if (std.mem.endsWith(u8, e.output_rel, ".html")) {
                    try content_html_assets.put(gpa, e.output_rel, {});
                }
            }
        }
        // Skip currently-declared static passthrough files (e.g. a root-level
        // `.html` embed): they are committed generations, not stale page
        // outputs. Retired static files that the ownership-aware static scrub
        // preserved (for example because their bytes were replaced) remain
        // protected prior-inventory candidates for this walker rather than
        // becoming independent scan victims.
        var static_html_paths: std.StringHashMapUnmanaged(void) = .empty;
        defer static_html_paths.deinit(gpa);
        for (static_entries) |entry| {
            if (std.mem.endsWith(u8, entry.rel_path, ".html")) {
                try static_html_paths.put(gpa, entry.rel_path, {});
            }
        }
        var walker = try dist_dir.walk(gpa);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file) continue;
            // The walk reports native separators; page outputs, asset
            // inventories, and the skip-lists below are all authored in the
            // '/'-separated output-path grammar. Compare against a
            // normalized path or every nested output looks stale (and gets
            // deleted) on Windows.
            var rel: []const u8 = entry.path;
            var rel_buf: ?[]u8 = null;
            defer if (rel_buf) |buf| gpa.free(buf);
            if (comptime builtin.os.tag == .windows) {
                rel_buf = try gpa.dupe(u8, entry.path);
                for (rel_buf.?) |*c| {
                    if (c.* == '\\') c.* = '/';
                }
                rel = rel_buf.?;
            }
            if (!std.mem.endsWith(u8, rel, ".html")) continue;
            if (std.mem.startsWith(u8, rel, ".boris-cache")) continue;
            if (theme_html_assets.contains(rel)) continue;
            if (content_html_assets.contains(rel)) continue;
            if (static_html_paths.contains(rel)) continue;
            if (content_asset.isContentLocalOutputPath(rel)) continue;
            // The Proof Pack presentation pair is a committed generation,
            // not a stale page output: the pair transaction snapshots the
            // exact prior state and restores it on failure, so the walker
            // must never delete `index.html` out from under it.
            if (std.mem.eql(u8, rel, artifact_inventory.proof_index_output_path)) continue;
            if (!live_paths.contains(rel)) {
                if (!try victim_selection.mayDeleteScanCandidate(io, gpa, dist_dir, rel)) continue;
                output_cleanup.deleteFileConfined(io, dist_dir, rel) catch |err| switch (err) {
                    error.FileNotFound, error.InvalidArtifactPath => {},
                    error.TargetOutputSymlink => return err,
                    else => {},
                };
            }
        }
    }

    // F9.2: when a managed theme owns `assets/`, drop files removed or renamed
    // in the theme inventory so prior dist does not retain orphans — but never a
    // live page output published under assets/.
    if (theme_root.len > 0) {
        try theme_mod.scrubOrphanThemeAssets(io, dist_dir, gpa, theme_bundle.assets, &live_paths, victim_selection);
    }

    // Content-local sibling assets: drop removed/renamed files under `*.assets/`.
    // Theme-owned `assets/` is never touched.
    try content_asset.scrubOrphanContentAssets(io, dist_dir, gpa, content_assets, victim_selection);
}

const HeadingIndexes = struct {
    index: wikilink.HeadingIndex,
    snapshot: HeadingHarvestSnapshot,

    fn deinit(self: *HeadingIndexes, gpa: std.mem.Allocator) void {
        self.index.deinit(gpa);
        self.snapshot.deinit();
    }
};

fn runHeadingHarvest(
    io: Io,
    gpa: std.mem.Allocator,
    content_dir: Io.Dir,
    db: *const PageDb,
    options: CompileOptions,
    shared: *const SharedCompileState,
    site: *const FrozenSite,
    parsed_heading_harvest: ?std.json.Parsed(ParsedHeadingHarvest),
    harvest_keys: ?[]const cache.HeadingHarvestKey,
    page_fragment_hits: ?[]const std.ArrayList(wikilink.IdLoc),
    include_cache: ?*include_mod.IncludeCache,
) !HeadingIndexes {
    // Heading id index for wiki `[[entity#heading]]` (Oliver-rendered ids only;
    // only pages that are fragment targets are rendered for the index).
    // Incremental: reuse resolution-aware harvest keys so unchanged targets
    // skip Oliver rendering without rehashing bytes (#58).
    const prior_harvest: ?*const ParsedHeadingHarvest = if (parsed_heading_harvest) |*ph| &ph.value else null;
    if (options.timings) |t| t.start(.heading_harvest);
    const heading_built = try buildSiteHeadingIndex(
        io,
        gpa,
        content_dir,
        db,
        site,
        shared,
        options.input_format,
        prior_harvest,
        harvest_keys,
        page_fragment_hits,
        options.timings,
        options.diagnostics,
        include_cache,
    );
    if (options.timings) |t| t.stop(.heading_harvest);
    return .{ .index = heading_built[0], .snapshot = heading_built[1] };
}

fn compilePagesInner(
    io: Io,
    gpa: std.mem.Allocator,
    db: *PageDb,
    layout: assemble.Layout,
    options: CompileOptions,
    shared_opt: ?*const SharedCompileState,
    layout_bytes: []const u8,
    site: *const FrozenSite,
    preloaded_sources: ?[]const []const u8,
) !CompileStats {
    const cwd = Io.Dir.cwd();

    var content_dir = try cwd.openDir(io, options.content_root, .{});
    defer content_dir.close(io);

    var layout_arena_local = std.heap.ArenaAllocator.init(gpa);
    defer layout_arena_local.deinit();
    const layout_cwd = try openLayoutWorkspace(io, options.workspace_root);
    defer if (options.workspace_root != null) layout_cwd.close(io);
    var layouts = try preparePageLayouts(io, gpa, layout_cwd, db, layout, options, layout_bytes, layout_arena_local.allocator());
    defer layouts.deinit(gpa, layout_bytes);

    const layouts_by_path = &layouts.layouts_by_path;
    const page_sel_paths = layouts.page_sel_paths;
    const page_layouts = layouts.page_layouts;
    const page_layout_bytes = layouts.page_layout_bytes;

    try validateVerificationSurfaces(gpa, db, layouts.page_layouts, layouts.page_sel_paths, options);

    var theme_bundle = try prepareThemeBundle(io, gpa, layout_cwd, db, options, layouts_by_path);
    defer theme_bundle.deinit();
    var content_assets = try discoverContentAssets(io, gpa, content_dir, db, options, &theme_bundle);
    defer content_assets.deinit();
    const static_entries = try discoverStaticFiles(io, gpa, cwd, db, options, &theme_bundle, &content_assets);
    defer static_files.freeInventory(gpa, static_entries);
    preflightHead(io, cwd, gpa, db, &layouts, options, &theme_bundle, &content_assets, static_entries) catch |err| {
        // Layout failures already name their selected page/layout; usage-class
        // feed-path failures are reported by the caller's target-failure locus
        // with the offending rss.path, not as a head-metadata fault (#1036).
        if (err != error.HeadLayoutInvalid and err != error.HeadOwnedTagConflict and
            err != error.InvalidRssPath and err != error.RssOutputCollision)
            reportHeadFailure(gpa, options, options.layout_path, null, err);
        return err;
    };
    if (options.output_profile == .html4_strict) {
        // Opaque HTML assets are copied verbatim and have no page/layout
        // provenance or renderer pass. Refuse them rather than claiming the
        // complete target conforms while an unchecked .html file survives.
        for (theme_bundle.assets) |asset| {
            if (!isOpaqueHtmlPath(asset.rel_path)) continue;
            reportHtml4AssetFailure(gpa, options, asset.rel_path);
            return error.Html4StrictFailed;
        }
        for (content_assets.pages) |page_assets| for (page_assets.entries) |asset| {
            if (!isOpaqueHtmlPath(asset.output_rel)) continue;
            reportHtml4AssetFailure(gpa, options, asset.output_rel);
            return error.Html4StrictFailed;
        };
        for (static_entries) |asset| {
            if (!isOpaqueHtmlPath(asset.rel_path)) continue;
            reportHtml4AssetFailure(gpa, options, asset.rel_path);
            return error.Html4StrictFailed;
        }
    }
    const page_theme_material = try prepareThemeMaterial(gpa, db, layouts_by_path, &theme_bundle, page_sel_paths);
    defer gpa.free(page_theme_material);
    const theme_root = theme_mod.themeRootFromLayoutPath(options.layout_path) orelse "";

    // Own shared state when the caller did not supply one (single-target).
    var local_shared: ?SharedCompileState = null;
    defer if (local_shared) |*s| s.deinit();
    const shared: *const SharedCompileState = if (shared_opt) |s| s else blk: {
        local_shared = try SharedCompileState.init(io, gpa, db, options.content_root, options.quiet, options.input_format, options.timings, options.diagnostics, preloaded_sources);
        break :blk &(local_shared.?);
    };

    // One include expansion memo per target compile (#760): heading harvest,
    // validation, and render workers share it so each unique fragment is read
    // and expanded once. Safe for concurrent workers (internal locking); it
    // must outlive every page render below.
    var include_cache = include_mod.IncludeCache.init(gpa);
    defer include_cache.deinit();

    if (options.validation_only) {
        return validatePrepublicationTarget(
            io,
            gpa,
            content_dir,
            db,
            page_layouts,
            page_sel_paths,
            options,
            shared,
            site,
            &theme_bundle,
            &content_assets,
            static_entries,
            &include_cache,
        );
    }

    // Publication begins here. No code above this boundary creates, removes,
    // or mutates the selected target or sibling staging tree.
    // Re-check for symlink swap after validation (TOCTOU shrink — issue #11).
    try target_mod.rejectSymlinkAlongPath(io, cwd, gpa, options.dist_dir);

    const has_trailing_sep = options.dist_dir.len > 0 and
        (options.dist_dir[options.dist_dir.len - 1] == '/' or options.dist_dir[options.dist_dir.len - 1] == '\\');
    const dist_basename = std.fs.path.basename(options.dist_dir);
    const can_use_fresh_target = !has_trailing_sep and
        dist_basename.len > 0 and
        !std.mem.eql(u8, dist_basename, ".") and
        !std.mem.eql(u8, dist_basename, "..") and
        options.test_fail_commit_publish_path == null;

    var fresh_target = false;
    if (can_use_fresh_target) {
        if (cwd.statFile(io, options.dist_dir, .{ .follow_symlinks = false })) |st| {
            if (st.kind == .sym_link) return error.TargetOutputSymlink;
        } else |err| switch (err) {
            error.FileNotFound => fresh_target = true,
            else => return err,
        }
    }

    var dist_dir_opt: ?Io.Dir = null;
    defer if (dist_dir_opt) |d| d.close(io);
    if (!fresh_target) {
        try cwd.createDirPath(io, options.dist_dir);
        try target_mod.rejectSymlinkAlongPath(io, cwd, gpa, options.dist_dir);
        dist_dir_opt = try cwd.openDir(io, options.dist_dir, .{ .iterate = true });
    }

    const output_reads_counter = if (options.timings) |t| t.counterPtr(.output_reads) else null;

    // Establish the cache root with no-follow semantics before reading or
    // scrubbing any cache metadata. A symlinked/non-directory `.boris-cache`
    // is not compiler-owned scratch and fails closed before deletion.
    if (dist_dir_opt) |dist_dir| {
        try assemble.scrubStaleAtomicTemps(io, dist_dir, gpa);
    }

    var prior_sitemap: PriorSitemapOwnership = if (dist_dir_opt) |dist_dir|
        try readPriorSitemapOwnership(io, gpa, dist_dir, output_reads_counter)
    else
        .{};
    defer prior_sitemap.deinit(gpa);

    // Sibling staging: render dirty pages here; commit only after full target success.
    const stage_rel = try stageRelForDist(gpa, options.dist_dir);
    defer gpa.free(stage_rel);
    var stage_dir_moved = false;
    cwd.deleteTree(io, stage_rel) catch {};
    try cwd.createDirPath(io, stage_rel);
    errdefer if (!stage_dir_moved) cwd.deleteTree(io, stage_rel) catch {};
    try target_mod.rejectSymlinkAlongPath(io, cwd, gpa, stage_rel);
    if (fresh_target) {
        // Re-check parents created by `createDirPath(stage_rel)` against symlink swaps.
        try target_mod.rejectSymlinkAlongPath(io, cwd, gpa, options.dist_dir);
    }

    var stage_dir_opt: ?Io.Dir = try cwd.openDir(io, stage_rel, .{ .iterate = true });
    defer if (stage_dir_opt) |d| d.close(io);
    const stage_dir = stage_dir_opt.?;

    // Assets are target-owned members of the same staging transaction.
    var staged_file_count: u64 = 0;
    try theme_mod.copyAssetsToOutput(io, stage_dir, theme_bundle.assets);
    staged_file_count += theme_bundle.assets.len;
    try content_asset.copyAssetsToOutput(io, stage_dir, &content_assets);
    for (content_assets.pages) |page_assets| staged_file_count += page_assets.entries.len;
    if (static_entries.len > 0) {
        try static_files.copyToStage(io, cwd, stage_dir, options.static_dir.?, static_entries);
        staged_file_count += static_entries.len;
    }

    var cache_state = if (dist_dir_opt) |dist_dir|
        loadIncrementalCacheState(io, gpa, dist_dir, options.incremental, output_reads_counter)
    else
        IncrementalCacheState{};
    defer cache_state.deinit(gpa);

    var fp_plan = try computeFingerprintsAndDirty(
        io,
        gpa,
        db,
        options,
        shared,
        page_layouts,
        page_sel_paths,
        page_layout_bytes,
        page_theme_material,
        site,
        dist_dir_opt,
        cache_state.parsed_manifest,
    );
    defer fp_plan.deinit(gpa);
    const fingerprints = fp_plan.fingerprints;
    const is_dirty = fp_plan.is_dirty;

    // Precreate output directories under staging only for dirty pages that do
    // not have a verified live output to reuse; cascade-dirtied pages whose
    // assembled bytes end up changing create their parent dir on demand.
    {
        var dirty_paths: std.ArrayList([]const u8) = .empty;
        defer dirty_paths.deinit(gpa);
        for (db.items(), 0..) |p, i| {
            if (is_dirty[i] and !fp_plan.verified_outputs[i].has_digest) {
                try dirty_paths.append(gpa, p.output_path);
            }
        }
        try assemble.precreateOutputDirs(io, stage_dir, gpa, dirty_paths.items);
    }

    var heading_indexes = try runHeadingHarvest(
        io,
        gpa,
        content_dir,
        db,
        options,
        shared,
        site,
        cache_state.parsed_heading_harvest,
        if (options.incremental) fp_plan.harvest_keys else null,
        fp_plan.page_fragment_hits,
        &include_cache,
    );
    defer heading_indexes.deinit(gpa);

    {
        if (options.timings) |t| t.start(.fingerprint);
        defer if (options.timings) |t| t.stop(.fingerprint);
        try validateDeferredFragmentsAndAssets(
            gpa,
            db,
            options,
            shared,
            fp_plan.page_fragment_hits,
            fp_plan.page_body_offsets,
            fp_plan.page_line_bases,
            &heading_indexes.index,
            &content_assets,
        );
    }

    if (options.timings) |t| {
        var dirty_count: u64 = 0;
        var cached_count: u64 = 0;
        for (is_dirty) |dirty| {
            if (dirty) dirty_count += 1 else cached_count += 1;
        }
        t.bump(.dirty_pages, dirty_count);
        t.bump(.cached_page_skips, cached_count);
    }

    const page_staged = try gpa.alloc(bool, db.len());
    defer gpa.free(page_staged);

    const render_res = try renderPages(
        io,
        gpa,
        content_dir,
        stage_dir,
        db,
        options,
        shared.source_bytes,
        page_layouts,
        page_sel_paths,
        is_dirty,
        fp_plan.verified_outputs,
        page_staged,
        site,
        &heading_indexes.index,
        &theme_bundle,
        &content_assets,
        &include_cache,
    );
    const stats = render_res.stats;
    staged_file_count += render_res.staged_page_writes;

    // Any dirty page that actually changed and staged replacement HTML must
    // drop its pre-expansion verified live bytes/digest before the post-render
    // overlay pass reads the newly staged bytes from `stage_dir`. Unchanged
    // reused pages keep their verified bytes/digest so the overlay consumes
    // them with zero extra reads or hashes.
    for (page_staged, 0..) |staged, i| {
        if (staged) {
            if (fp_plan.verified_outputs[i].bytes) |b| {
                gpa.free(b);
                fp_plan.verified_outputs[i].bytes = null;
            }
            fp_plan.verified_outputs[i].has_digest = false;
        }
    }

    var analysis_cache_reuse_possible = false;
    for (page_staged) |staged| {
        if (!staged) analysis_cache_reuse_possible = true;
    }

    var current_cleanup_paths: std.ArrayList([]const u8) = .empty;
    defer current_cleanup_paths.deinit(gpa);

    var site_overlay = try runPostRenderOverlay(
        io,
        gpa,
        db,
        options,
        stage_dir,
        dist_dir_opt,
        fingerprints,
        page_sel_paths,
        page_staged,
        fp_plan.verified_outputs,
        &heading_indexes.snapshot,
        &theme_bundle,
        &content_assets,
        static_entries,
        prior_sitemap.marker_present,
        &current_cleanup_paths,
    );
    defer site_overlay.deinit(gpa);
    staged_file_count += site_overlay.staged_files;

    // Prior static-file and feed ownership is read from the committed inventory
    // once before the swap so stale files can be scrubbed after a successful
    // commit (#804). An unreadable inventory declares no prior ownership.
    var prior_cleanup: static_files.PriorCleanupPaths = if (dist_dir_opt) |dist_dir|
        try static_files.readPriorCleanupPathsCounted(io, gpa, dist_dir, options.target_name, output_reads_counter)
    else
        .{};
    defer prior_cleanup.deinit(gpa);
    const prior_inventory: ?*const artifact_inventory.Inventory = if (prior_cleanup.inventory) |*inventory| inventory else null;

    var committed_via_fresh_dir = false;
    if (fresh_target) {
        if (options.timings) |t| t.start(.stage_commit);
        var fresh_stats: compile_stage.PublishStats = .{};
        const fresh_res = compile_stage.tryPublishFreshStageDir(
            io,
            gpa,
            cwd,
            stage_rel,
            options.dist_dir,
            &stage_dir_opt,
            &fresh_stats,
        ) catch |err| {
            if (options.timings) |t| t.stop(.stage_commit);
            return err;
        };
        if (fresh_res == .published) {
            stage_dir_moved = true;
            committed_via_fresh_dir = true;
            if (options.timings) |t| {
                t.bump(.committed_files, staged_file_count);
                t.bump(.stage_renames, fresh_stats.renames);
                t.stop(.stage_commit);
            }
            dist_dir_opt = try cwd.openDir(io, options.dist_dir, .{ .iterate = true });
        } else {
            if (options.timings) |t| t.stop(.stage_commit);
            if (stage_dir_opt == null) {
                stage_dir_opt = try cwd.openDir(io, stage_rel, .{ .iterate = true });
            }
            try cwd.createDirPath(io, options.dist_dir);
            try target_mod.rejectSymlinkAlongPath(io, cwd, gpa, options.dist_dir);
            dist_dir_opt = try cwd.openDir(io, options.dist_dir, .{ .iterate = true });
        }
    }

    if (options.standard_site_verification != null) {
        try current_cleanup_paths.append(gpa, standard_site_emit.ownership_path);
        try current_cleanup_paths.append(gpa, standard_site_emit.report_output_path);
        if (site_overlay.wke) |wke| {
            if (wke.project_path) |path| try current_cleanup_paths.append(gpa, path);
            if (wke.sideband_path) |path| try current_cleanup_paths.append(gpa, path);
        }
    }
    try current_cleanup_paths.appendSlice(gpa, &artifact_inventory.reserved_paths);

    const dist_dir = dist_dir_opt.?;
    var retired_pages: std.ArrayList([]const u8) = .empty;
    defer retired_pages.deinit(gpa);
    if (!committed_via_fresh_dir) {
        if (options.incremental) try planPageRetirements(
            io,
            gpa,
            dist_dir,
            prior_inventory,
            current_cleanup_paths.items,
            &cache_state,
            &retired_pages,
        );
        try commitStagedTree(
            io,
            gpa,
            cwd,
            stage_dir_opt.?,
            dist_dir,
            prior_sitemap.path,
            options.sitemap_path,
            options.dist_dir,
            prior_inventory,
            current_cleanup_paths.items,
            cache_state.legacy_v6_manifest,
            options.test_fail_commit_publish_path,
            options.timings,
        );
    }

    var current_outputs = output_cleanup.CurrentOutputs.init(current_cleanup_paths.items);
    defer current_outputs.deinit(gpa);
    var victim_selection = output_cleanup.CleanupVictimSelection.init(prior_inventory, &current_outputs);
    defer victim_selection.deinit(gpa);
    try protectLegacyV6OutputPaths(gpa, &victim_selection, cache_state.legacy_v6_manifest);

    for (prior_cleanup.feed_paths) |path| {
        // Do not remove a route that another current producer now owns or a
        // spelling that resolves into that producer's output tree on the target
        // filesystem. Prior inventory ownership must also still match the exact
        // committed bytes before the record can authorize deletion.
        if (!try victim_selection.mayDeletePriorArtifact(io, gpa, dist_dir, .rss, path)) continue;
        output_cleanup.deleteFileConfined(io, dist_dir, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }

    try static_files.scrubStaleStaticFiles(io, gpa, dist_dir, &prior_cleanup, &victim_selection);

    // Standard.site verification evidence, derived from the exact committed
    // bytes and written post-commit like the other proof artifacts.
    if (options.standard_site_verification) |ctx| {
        try publishStandardSiteReport(io, gpa, db, dist_dir, page_layouts, ctx, &site_overlay.wke.?, site_overlay.prior_emitted, &victim_selection);
    }

    if (!committed_via_fresh_dir) {
        try cleanupStaleOutputs(io, gpa, dist_dir, db, options, &theme_bundle, &content_assets, theme_root, retired_pages.items, static_entries, &victim_selection);

        // Drop staging tree (errdefer also cleans on earlier failure).
        if (stage_dir_opt) |d| {
            d.close(io);
            stage_dir_opt = null;
        }
        cwd.deleteTree(io, stage_rel) catch {};
    }

    try publishEvidenceReports(io, gpa, dist_dir, options, analysis_cache_reuse_possible);

    return stats;
}

/// Allocator lifecycle probe: many small pages then one large page.
/// Observes Whiteboard capacity after each `free_all` only — not process RSS.
pub fn observeWhiteboardLifecycle(
    gpa: std.mem.Allocator,
    small_pages: usize,
    large_body_bytes: usize,
) !struct { after_small_reset: usize, after_large_reset: usize, peak_large: usize } {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();

    var i: usize = 0;
    while (i < small_pages) : (i += 1) {
        const a = arena.allocator();
        const md = try std.fmt.allocPrint(a, "# p{d}\n\nsmall body {d}\n", .{ i, i });
        _ = try render.render(md, &arena);
        _ = arena.reset(.free_all);
    }
    const after_small = arena.queryCapacity();

    {
        const a = arena.allocator();
        var md: std.ArrayList(u8) = .empty;
        try md.appendSlice(a, "# Large\n\n");
        var filled: usize = 0;
        const line = "word **bold** paragraph filler line\n";
        while (filled < large_body_bytes) : (filled += line.len) {
            try md.appendSlice(a, line);
        }
        _ = try render.render(md.items, &arena);
    }
    const peak_large = arena.queryCapacity();
    _ = arena.reset(.free_all);
    const after_large = arena.queryCapacity();

    return .{
        .after_small_reset = after_small,
        .after_large_reset = after_large,
        .peak_large = peak_large,
    };
}

// =============================================================================
// Tests
// =============================================================================

// Test region moved verbatim to compile_test_kit.zig and the
// compile_*_test.zig siblings (pure move; see PR for the move audit).
// This file remains the test root, so the siblings run under `test-compile`.

test "targetFailureLocus: every usage-class error maps off the layout fallback" {
    const plan: target_mod.TargetPlan = .{
        .name = "a",
        .output_dir = "dist-a",
        .resolved_output_dir = "dist-a",
        .layout_path = "layouts/main.html",
        .feed = .{ .path = "rss.xml", .title = "Feed", .description = "Updates" },
    };
    const options: CompileOptions = .{
        .static_dir = "static",
        .sitemap_path = "sitemap.xml",
    };
    var buf: [1024]u8 = undefined;
    const usage_errors = [_]anyerror{
        error.NoTargetsSpecified,      error.InvalidTargetName,
        error.DuplicateTargetName,     error.EmptyTargetDirectory,
        error.TargetOutputCollision,   error.TargetOutputSymlink,
        error.WorkspaceEscape,         error.StaticDirMissing,
        error.StaticDirNotDirectory,   error.StaticSymlink,
        error.StaticPathUnsafe,        error.StaticPathCollision,
        error.InvalidSitemapPath,      error.SitemapOutputCollision,
        error.SitemapSiteUrlRequired,  error.SitemapSiteUrlWithoutOutput,
        error.AmbiguousSitemapTargets, error.InvalidSiteUrl,
        error.InvalidRssPath,          error.RssOutputCollision,
    };
    for (usage_errors) |err| {
        const locus = targetFailureLocus(err, plan, options, &buf);
        try std.testing.expectEqual(diag.Code.EUSAGE, locus.code);
        try std.testing.expect(locus.remediation.len > 0);
    }
    // RSS and sitemap collisions share the sitemap projection's validation but
    // must report their own declaration locus (#1036).
    const rss_locus = targetFailureLocus(error.RssOutputCollision, plan, options, &buf);
    try std.testing.expectEqualStrings("rss.xml", rss_locus.source_path);
    const sm = targetFailureLocus(error.SitemapOutputCollision, plan, options, &buf);
    try std.testing.expectEqualStrings("sitemap.xml", sm.source_path);
    // The symlink arm blames the target output, not the layout.
    const sym = targetFailureLocus(error.TargetOutputSymlink, plan, options, &buf);
    try std.testing.expectEqualStrings("dist-a", sym.source_path);
}

test "freeze-sync lookup: binary search matches linear scan over id-sorted frozen nodes" {
    const gpa = std.testing.allocator;
    const nodes = try gpa.alloc(graph_mod.Node, 5);
    defer gpa.free(nodes);
    nodes[0] = .{ .id = "zeta", .source_path = "zeta.md" };
    nodes[1] = .{ .id = "alpha", .source_path = "alpha.md" };
    nodes[2] = .{ .id = "mid", .source_path = "mid.md" };
    nodes[3] = .{ .id = "gamma", .source_path = "gamma.md" };
    nodes[4] = .{ .id = "beta", .source_path = "beta.md" };

    const g = try graph_mod.freeze(gpa, nodes, null);
    defer gpa.free(g.edges);

    for (g.nodes, 0..) |n, i| {
        try std.testing.expectEqual(@as(u32, @intCast(i)), n.index);
    }

    for (g.nodes) |n| {
        const gi = std.sort.binarySearch(graph_mod.Node, g.nodes, n.id, nodeIdOrder) orelse
            return error.TestUnexpectedResult;
        try std.testing.expectEqualStrings(n.id, g.nodes[gi].id);
        var lin: ?usize = null;
        for (g.nodes, 0..) |m, i| {
            if (std.mem.eql(u8, m.id, n.id)) {
                lin = i;
                break;
            }
        }
        try std.testing.expectEqual(lin, gi);
    }
    for ([_][]const u8{ "", "00-before", "missing", "zzzz" }) |absent| {
        try std.testing.expect(std.sort.binarySearch(graph_mod.Node, g.nodes, absent, nodeIdOrder) == null);
    }
    try std.testing.expect(std.sort.binarySearch(graph_mod.Node, &.{}, @as([]const u8, "alpha"), nodeIdOrder) == null);
}

test "freezeSiteFromPageDb syncs role, index, and parent_index across unsorted PageDb" {
    const gpa = std.testing.allocator;
    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    var db = PageDb.init(gpa, retain_arena.allocator());
    defer db.deinit();

    try db.append(.{
        .entity_id = "beta",
        .id_explicit = true,
        .source_path = "01-beta.md",
        .output_path = "beta.html",
        .parent = "zeta",
    });
    try db.append(.{
        .entity_id = "mid",
        .source_path = "02-mid.md",
        .output_path = "mid.html",
        .parent = "gamma",
    });
    try db.append(.{
        .entity_id = "zeta",
        .id_explicit = true,
        .source_path = "03-root-z.md",
        .output_path = "zeta.html",
        .parent = null,
    });
    try db.append(.{
        .entity_id = "gamma",
        .source_path = "04-gamma.md",
        .output_path = "gamma.html",
        .parent = "alpha",
    });
    try db.append(.{
        .entity_id = "alpha",
        .id_explicit = true,
        .source_path = "05-root-a.md",
        .output_path = "alpha.html",
        .parent = null,
    });

    var site = try freezeSiteFromPageDb(gpa, &db, true, true, null, null);
    defer site.deinit();

    const pages = db.items();
    try std.testing.expectEqual(@as(usize, 5), pages.len);
    try std.testing.expectEqualStrings("beta", pages[0].entity_id);
    try std.testing.expectEqual(page_mod.Role.satellite, pages[0].role);
    try std.testing.expectEqual(@as(u32, 1), pages[0].index);
    try std.testing.expectEqual(@as(?u32, 4), pages[0].parent_index);

    try std.testing.expectEqualStrings("mid", pages[1].entity_id);
    try std.testing.expectEqual(page_mod.Role.satellite, pages[1].role);
    try std.testing.expectEqual(@as(u32, 3), pages[1].index);
    try std.testing.expectEqual(@as(?u32, 2), pages[1].parent_index);

    try std.testing.expectEqualStrings("zeta", pages[2].entity_id);
    try std.testing.expectEqual(page_mod.Role.trunk, pages[2].role);
    try std.testing.expectEqual(@as(u32, 4), pages[2].index);
    try std.testing.expectEqual(@as(?u32, null), pages[2].parent_index);

    try std.testing.expectEqualStrings("gamma", pages[3].entity_id);
    try std.testing.expectEqual(page_mod.Role.satellite, pages[3].role);
    try std.testing.expectEqual(@as(u32, 2), pages[3].index);
    try std.testing.expectEqual(@as(?u32, 0), pages[3].parent_index);

    try std.testing.expectEqualStrings("alpha", pages[4].entity_id);
    try std.testing.expectEqual(page_mod.Role.trunk, pages[4].role);
    try std.testing.expectEqual(@as(u32, 0), pages[4].index);
    try std.testing.expectEqual(@as(?u32, null), pages[4].parent_index);

    for (pages) |p| {
        const n = site.nodes[p.index];
        try std.testing.expectEqualStrings(p.entity_id, n.id);
        try std.testing.expectEqual(p.index, n.index);
        try std.testing.expectEqual(p.parent_index, n.parent_index);
        try std.testing.expectEqual(
            switch (n.role) {
                .trunk => page_mod.Role.trunk,
                .satellite => page_mod.Role.satellite,
            },
            p.role,
        );
    }
    try std.testing.expect(site.site_nav_digest.len > 0);
}

test "freezeSiteFromPageDb rejects duplicate and case-colliding ids without mutating PageDb" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    {
        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try db.append(.{
            .entity_id = "dup",
            .source_path = "a.md",
            .output_path = "dup.html",
            .index = 77,
        });
        try db.append(.{
            .entity_id = "dup",
            .source_path = "b.md",
            .output_path = "dup.html",
            .index = 88,
        });

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        try std.testing.expectError(
            error.GraphValidationFailed,
            freezeSiteFromPageDb(gpa, &db, true, false, null, &collector),
        );
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        try std.testing.expectEqual(diag.Code.EDUPLICATEID, collector.list.items[0].code);
        try std.testing.expectEqualStrings("b.md", collector.list.items[0].source_path);
        try std.testing.expectEqual(@as(u32, 77), db.items()[0].index);
        try std.testing.expectEqual(@as(u32, 88), db.items()[1].index);
    }

    {
        var retain_arena = std.heap.ArenaAllocator.init(gpa);
        defer retain_arena.deinit();
        var db = PageDb.init(gpa, retain_arena.allocator());
        defer db.deinit();
        try db.append(.{
            .entity_id = "guides/intro",
            .source_path = "a.md",
            .output_path = "guides/intro.html",
        });
        try db.append(.{
            .entity_id = "GUIDES/INTRO",
            .source_path = "b.md",
            .output_path = "GUIDES/INTRO.html",
        });

        var collector = diag.Collector.init(gpa, io);
        defer collector.deinit();
        try std.testing.expectError(
            error.GraphValidationFailed,
            freezeSiteFromPageDb(gpa, &db, true, false, null, &collector),
        );
        try std.testing.expectEqual(@as(usize, 1), collector.list.items.len);
        try std.testing.expectEqual(diag.Code.EINVALIDPATH, collector.list.items[0].code);
        try std.testing.expectEqualStrings("b.md", collector.list.items[0].source_path);
    }
}

test {
    _ = @import("html4_strict.zig");
    _ = @import("compile_cache.zig");
    _ = @import("compile_stage.zig");
    _ = @import("compile_test_kit.zig");
    _ = @import("compile_site_core_test.zig");
    _ = @import("compile_failures_parallel_test.zig");
    _ = @import("compile_wikilinks_includes_test.zig");
    _ = @import("compile_incremental_test.zig");
    _ = @import("compile_multi_target_test.zig");
    _ = @import("compile_search_sitemap_test.zig");
    _ = @import("compile_assets_themes_test.zig");
    _ = @import("compile_static_files_test.zig");
    _ = @import("compile_head_test.zig");
    _ = @import("compile_publication_evidence_test.zig");
    _ = @import("compile_standard_site_test.zig");
    _ = @import("output_cleanup.zig");
}
