//! Content compiler pipeline (Feature 8):
//!   scan → parse frontmatter → promote PageDb → graph validate → freeze
//!   → IR emit (`run`) or shared compile for RAG (`compile`)
//!
//! No HTML, layouts, or Markdown rendering on this path.

const std = @import("std");
const Io = std.Io;
const diag = @import("diag.zig");
const scanner = @import("scanner.zig");
const parser = @import("parser.zig");
const aside = @import("aside.zig");
const graph_mod = @import("graph.zig");
const ir_emit = @import("ir_emit.zig");
const page_mod = @import("page.zig");
const include_mod = @import("include.zig");
const wikilink = @import("wikilink.zig");
const dependency = @import("dependency.zig");
const identity = @import("identity.zig");
const textile = @import("textile.zig");
const cooklang_seam = @import("cooklang_seam.zig");
const source_provider = @import("source_provider.zig");
const artifact_sink = @import("artifact_sink.zig");
const doclink = @import("doclink.zig");
const target_mod = @import("target.zig");
const timings = @import("timings.zig");
const source_model = @import("source_model.zig");

pub const schema_version = "0.2.0";
pub const compiler_id = "boris/2026.12.2";
pub const semantic_schema_version = "0.3.0";
pub const semantic_compiler_id = "boris/2026.12.2+semantic-relations";
/// IR 0.4 adds the `recipe` node facet. Like semantic relations before it, the
/// bump is conditional: a corpus with no recipes still publishes 0.2.0 or
/// 0.3.0, so adding Cooklang support does not reshape existing artifacts.
pub const recipe_schema_version = "0.4.0";
pub const recipe_compiler_id = "boris/2026.12.2+cooklang";
/// Product version string (package / catalog_meta.boris_version).
pub const boris_version = "2026.12.2";

pub const Options = struct {
    content_root: []const u8 = "content",
    out_dir: []const u8 = ".boris",
    quiet: bool = false,
    input_format: identity.InputFormat = .markdown,
    /// Opt-in phase timing/counter recorder (`--timings`); null by default.
    timings: ?*timings.Recorder = null,
    /// When null, `run` opens a filesystem source adapter on `content_root`.
    sources: ?source_provider.Provider = null,
    /// When null, `run` publishes through a filesystem sink on `out_dir`.
    sink: ?artifact_sink.Sink = null,
};

/// GPA-owned immutable page source buffers retained across `pipeline.compile`.
///
/// Positional invariant: populated only when `compile` succeeds (`result.ok`),
/// and reordered after `graph.freeze` so `items.items.len == result.pages.items.len`
/// and `items.items[i]` holds the raw source bytes for frozen
/// `result.pages.items[i]` (indexed by `page.index`). On failure, `items`
/// remains empty.
///
/// Ownership is explicit and decoupled from `Result`: the caller initializes
/// `RetainedSources.init(gpa)` and owns `defer retained.deinit()`, so downstream
/// projections reuse already-read sources and release them as soon as emission
/// finishes instead of pinning raw source bytes inside `Result`.
pub const RetainedSources = struct {
    gpa: std.mem.Allocator,
    items: std.ArrayList([]const u8) = .empty,

    pub fn init(gpa: std.mem.Allocator) RetainedSources {
        return .{ .gpa = gpa };
    }

    pub fn clear(self: *RetainedSources) void {
        for (self.items.items) |buf| self.gpa.free(buf);
        self.items.clearRetainingCapacity();
    }

    pub fn deinit(self: *RetainedSources) void {
        for (self.items.items) |buf| self.gpa.free(buf);
        self.items.deinit(self.gpa);
        self.* = undefined;
    }

    pub fn slice(self: *const RetainedSources) []const []const u8 {
        return self.items.items;
    }
};

/// Shared load options for IR and RAG (no output paths).
pub const CompileOptions = struct {
    content_root: []const u8 = "content",
    quiet: bool = false,
    input_format: identity.InputFormat = .markdown,
    /// Opt-in phase timing/counter recorder (`--timings`); null by default.
    timings: ?*timings.Recorder = null,
    /// When null, `compile` opens a filesystem adapter on `content_root`.
    sources: ?source_provider.Provider = null,
    /// Retain per-source scan/frontmatter evidence for the read-only source
    /// model. Default false so publication and analysis compiles do not pay
    /// for a second metadata copy they never emit.
    collect_source_model: bool = false,
    /// Optional caller-owned container to receive already-read raw page source
    /// bytes aligned 1:1 with frozen `result.pages.items` on success. Default
    /// null so IR/graph/scan/RSS callers release source bytes before `compile`
    /// returns.
    retained_sources: ?*RetainedSources = null,
};

pub const PageEntry = graph_mod.Node;

pub const EndpointType = enum {
    page,
    source,

    pub fn name(self: EndpointType) []const u8 {
        return @tagName(self);
    }
};

pub const Endpoint = struct {
    type: EndpointType,
    value: []const u8,
};

pub const DependencyEdge = struct {
    from: Endpoint,
    to: Endpoint,
    kind: []const u8,
};

pub const ReverseEntry = struct {
    target: Endpoint,
    incoming_edges: []const u32,
};

/// Pipeline failure class for CLI exit mapping.
pub const FailureKind = enum {
    none,
    content,
    io,
};

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    pages: std.ArrayList(PageEntry),
    edges: std.ArrayList(DependencyEdge),
    reverse_index: std.ArrayList(ReverseEntry),
    diagnostics: std.ArrayList(diag.Diagnostic),
    /// Canonical scan evidence for every discovered source, including pages
    /// whose frontmatter/body failure keeps them out of the graph `pages` list.
    source_pages: std.ArrayList(source_model.Page),
    content_root: []const u8,
    input_format: identity.InputFormat,
    out_dir: []const u8,
    ok: bool,
    graph_frozen: bool = false,
    /// True when graph-dependent artifacts (manifest + graph) were published.
    published_graph_ir: bool = false,
    failure: FailureKind = .none,

    pub fn deinit(self: *Result) void {
        const gpa = self.arena.child_allocator;
        self.pages.deinit(gpa);
        self.edges.deinit(gpa);
        for (self.reverse_index.items) |entry| gpa.free(entry.incoming_edges);
        self.reverse_index.deinit(gpa);
        self.diagnostics.deinit(gpa);
        self.source_pages.deinit(gpa);
        self.arena.deinit();
    }

    pub fn errorCount(self: *const Result) usize {
        return diag.countErrors(self.diagnostics.items);
    }
};

fn log(opts: Options, comptime fmt: []const u8, args: anytype) void {
    if (!opts.quiet) {
        std.debug.print(fmt, args);
    }
}

fn readFileAlloc(io: Io, dir: Io.Dir, path: []const u8, allocator: std.mem.Allocator) ![]u8 {
    var file = try dir.openFile(io, path, .{});
    defer file.close(io);
    var reader = file.reader(io, &.{});
    return try reader.interface.allocRemaining(allocator, .unlimited);
}

fn endpointLess(a: Endpoint, b: Endpoint) bool {
    const type_order = std.mem.order(u8, a.type.name(), b.type.name());
    if (type_order != .eq) return type_order == .lt;
    return std.mem.order(u8, a.value, b.value) == .lt;
}

fn endpointEql(a: Endpoint, b: Endpoint) bool {
    return a.type == b.type and std.mem.eql(u8, a.value, b.value);
}

fn edgeLess(_: void, a: DependencyEdge, b: DependencyEdge) bool {
    if (!endpointEql(a.from, b.from)) return endpointLess(a.from, b.from);
    if (!endpointEql(a.to, b.to)) return endpointLess(a.to, b.to);
    return std.mem.order(u8, a.kind, b.kind) == .lt;
}

fn edgeEql(a: DependencyEdge, b: DependencyEdge) bool {
    return endpointEql(a.from, b.from) and endpointEql(a.to, b.to) and
        std.mem.eql(u8, a.kind, b.kind);
}

const ReverseEndpointContext = struct {
    pub fn hash(_: @This(), endpoint: Endpoint) u64 {
        var hasher = std.hash.Wyhash.init(0);
        hasher.update(&[_]u8{@intCast(@backingInt(endpoint.type))});
        hasher.update(endpoint.value);
        return hasher.final();
    }

    pub fn eql(_: @This(), a: Endpoint, b: Endpoint) bool {
        return endpointEql(a, b);
    }
};

const ReverseBucket = struct {
    target: Endpoint,
    incoming_edges: std.ArrayList(u32),
};

fn reverseBucketLess(_: void, a: ReverseBucket, b: ReverseBucket) bool {
    return endpointLess(a.target, b.target);
}

const PageIndex = struct {
    map: std.StringHashMapUnmanaged(void) = .empty,

    fn build(allocator: std.mem.Allocator, nodes: []const PageEntry) !PageIndex {
        var index: PageIndex = .{};
        errdefer index.map.deinit(allocator);
        try index.map.ensureTotalCapacity(allocator, @intCast(nodes.len));
        for (nodes) |node| {
            const gop = index.map.getOrPutAssumeCapacity(node.id);
            if (!gop.found_existing) gop.value_ptr.* = {};
        }
        return index;
    }

    fn deinit(self: *PageIndex, allocator: std.mem.Allocator) void {
        self.map.deinit(allocator);
        self.* = .{};
    }

    fn contains(self: *const PageIndex, id: []const u8) bool {
        return self.map.contains(id);
    }
};

const DependencyResolver = struct {
    gpa: std.mem.Allocator,
    retain: std.mem.Allocator,
    sources: source_provider.Provider,
    nodes: []const PageEntry,
    edges: *std.ArrayList(DependencyEdge),
    diagnostics: *std.ArrayList(diag.Diagnostic),
    scanned_sources: std.StringHashMapUnmanaged(void) = .empty,
    /// Lazily built once per resolver (#1212). Replaces the per-hit linear
    /// page scan in `scanWiki` with O(1) membership lookups while skipping
    /// allocation when a pass sees no wiki-links.
    page_index: ?PageIndex = null,
    /// Lazily built once per resolver (#731). Rebuilding the same source→node
    /// map for every page made dependency resolution O(pages × nodes); with
    /// the map shared, the whole pass stays linear like every other consumer
    /// of the #726 seam.
    doclink_source_map: ?doclink.SourceNodeMap = null,
    /// Optional positional HTML fingerprint-material output, one entry per
    /// scanned page. Material bytes are retain-owned; list storage uses `gpa`.
    html_link_materials: ?*std.ArrayList([]const u8) = null,

    fn deinit(self: *DependencyResolver) void {
        self.scanned_sources.deinit(self.gpa);
        if (self.page_index) |*idx| idx.deinit(self.gpa);
        if (self.doclink_source_map) |*m| m.deinit(self.gpa);
    }

    fn pageIndex(self: *DependencyResolver) !*const PageIndex {
        if (self.page_index == null) {
            self.page_index = try PageIndex.build(self.gpa, self.nodes);
        }
        return &self.page_index.?;
    }

    fn doclinkMap(self: *DependencyResolver) !*const doclink.SourceNodeMap {
        if (self.doclink_source_map == null) {
            self.doclink_source_map = try doclink.buildSourceNodeMap(self.gpa, self.nodes);
        }
        return &self.doclink_source_map.?;
    }

    fn appendEdge(self: *DependencyResolver, from: Endpoint, to: Endpoint, kind: []const u8) !void {
        try self.edges.append(self.gpa, .{
            .from = .{ .type = from.type, .value = try self.retain.dupe(u8, from.value) },
            .to = .{ .type = to.type, .value = try self.retain.dupe(u8, to.value) },
            .kind = kind,
        });
    }

    fn scanWiki(self: *DependencyResolver, body: []const u8, locus: []const u8, from: Endpoint, line_base: u32) !void {
        var hits: std.ArrayList(wikilink.WikiHit) = .empty;
        defer hits.deinit(self.gpa);
        // Offsets are body-relative; the diagnostics contract wants the file line.
        var fail: wikilink.FailInfo = .{ .line_base = line_base };
        wikilink.scanWikiLinks(body, self.gpa, &hits, &fail, locus) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try self.diagnostics.append(self.gpa, try wikilink.makeDiagnostic(self.retain, err, locus, fail));
                return;
            },
        };

        if (hits.items.len == 0) return;
        const page_index = try self.pageIndex();
        for (hits.items) |hit| {
            if (!page_index.contains(hit.entity_id)) {
                fail.set(hit.line, hit.column, hit.entity_id, locus);
                if (wikilink.nearestNodeIdInNodes(self.gpa, self.nodes, hit.entity_id)) |s| fail.setHint(s);
                try self.diagnostics.append(self.gpa, try wikilink.makeDiagnostic(
                    self.retain,
                    error.ReferenceMissing,
                    locus,
                    fail,
                ));
                continue;
            }
            try self.appendEdge(from, .{ .type = .page, .value = hit.entity_id }, "reference");
        }
    }

    fn scanIncludes(
        self: *DependencyResolver,
        body: []const u8,
        locus: []const u8,
        from: Endpoint,
        stack: *std.ArrayList([]const u8),
        depth: usize,
        line_base: u32,
    ) !void {
        var hits: std.ArrayList(include_mod.ScanHit) = .empty;
        defer hits.deinit(self.gpa);
        // Offsets are body-relative; the diagnostics contract wants the file line.
        var fail: include_mod.FailInfo = .{ .line_base = line_base };
        include_mod.scanIncludeDirectives(body, self.gpa, &hits, &fail, locus) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try self.diagnostics.append(self.gpa, try include_mod.makeDiagnostic(self.retain, err, locus, fail));
                return;
            },
        };

        for (hits.items) |hit| {
            try self.appendEdge(from, .{ .type = .source, .value = hit.path }, "include");

            var in_stack = false;
            for (stack.items) |path| {
                if (std.mem.eql(u8, path, hit.path)) {
                    in_stack = true;
                    break;
                }
            }
            if (in_stack) {
                fail.set(hit.line, hit.column, hit.path, locus);
                try self.diagnostics.append(self.gpa, try include_mod.makeDiagnostic(
                    self.retain,
                    error.IncludeCycle,
                    locus,
                    fail,
                ));
                continue;
            }
            if (depth + 1 > include_mod.max_include_depth) {
                fail.set(hit.line, hit.column, hit.path, locus);
                try self.diagnostics.append(self.gpa, try include_mod.makeDiagnostic(
                    self.retain,
                    error.DepthExceeded,
                    locus,
                    fail,
                ));
                continue;
            }
            if (self.scanned_sources.contains(hit.path)) continue;

            const source = self.sources.readInclude(hit.path, self.gpa) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    fail.set(hit.line, hit.column, hit.path, locus);
                    try self.diagnostics.append(self.gpa, try include_mod.makeDiagnostic(self.retain, err, locus, fail));
                    continue;
                },
            };
            defer self.gpa.free(source);

            try stack.append(self.gpa, hit.path);
            defer _ = stack.pop();
            const source_body = include_mod.bodyOfSource(source);
            const source_from: Endpoint = .{ .type = .source, .value = hit.path };
            try self.scanWiki(source_body, hit.path, source_from, include_mod.lineBaseOfSource(source));
            try self.scanIncludes(source_body, hit.path, source_from, stack, depth + 1, include_mod.lineBaseOfSource(source));

            const retained_path = try self.retain.dupe(u8, hit.path);
            try self.scanned_sources.put(self.gpa, retained_path, {});
        }
    }

    fn scanPage(self: *DependencyResolver, page: PageEntry, body: []const u8, line_base: u32) !void {
        const from: Endpoint = .{ .type = .page, .value = page.id };
        try self.scanWiki(body, page.source_path, from, line_base);
        var stack: std.ArrayList([]const u8) = .empty;
        defer stack.deinit(self.gpa);
        try stack.append(self.gpa, page.source_path);
        try self.scanIncludes(body, page.source_path, from, &stack, 0, line_base);
    }

    fn scanPageWithHtmlLinks(self: *DependencyResolver, page: PageEntry, body: []const u8, cache: *include_mod.IncludeCache, line_base: u32) !void {
        try self.scanPage(page, body, line_base);
        if (self.diagnostics.items.len != 0) return;

        var material_buf: std.ArrayList(u8) = .empty;
        defer material_buf.deinit(self.gpa);
        // The root must supply the contiguous ]( even when its label
        // contains an include. Don't expand fragment-only links for planning.
        if (std.mem.indexOf(u8, body, "](") != null) {
            var scratch = std.heap.ArenaAllocator.init(self.gpa);
            defer scratch.deinit();
            const dir = self.sources.dir;
            var fail: include_mod.FailInfo = .{ .line_base = line_base };
            const expanded = include_mod.expandWithInsertions(dir.io, dir.dir, null, self.gpa, scratch.allocator(), body, page.source_path, &fail, cache) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                try self.diagnostics.append(self.gpa, try include_mod.makeDiagnostic(self.retain, err, page.source_path, fail));
                return;
            };
            var references: std.ArrayList([]const u8) = .empty;
            defer references.deinit(self.gpa);
            try doclink.collectExpandedReferences(
                self.gpa,
                expanded,
                page.source_path,
                try self.doclinkMap(),
                &references,
                if (self.html_link_materials == null) null else &material_buf,
            );
            const from: Endpoint = .{ .type = .page, .value = page.id };
            for (references.items) |id| {
                try self.appendEdge(from, .{ .type = .page, .value = id }, "html-link");
            }
        }
        if (self.html_link_materials) |materials| {
            try materials.append(self.gpa, try self.retain.dupe(u8, material_buf.items));
        }
    }
};

fn resolveDependencies(
    gpa: std.mem.Allocator,
    retain: std.mem.Allocator,
    sources: source_provider.Provider,
    input_format: identity.InputFormat,
    preloaded_sources: ?[]const []const u8,
    recorder: ?*timings.Recorder,
    result: *Result,
) !void {
    if (preloaded_sources) |preloaded| {
        std.debug.assert(preloaded.len == result.pages.items.len);
    }
    var resolver: DependencyResolver = .{
        .gpa = gpa,
        .retain = retain,
        .sources = sources,
        .nodes = result.pages.items,
        .edges = &result.edges,
        .diagnostics = &result.diagnostics,
    };
    defer resolver.deinit();

    for (result.pages.items, 0..) |page, page_idx| {
        var owned_source: ?[]u8 = null;
        defer if (owned_source) |buf| gpa.free(buf);
        const source: []const u8 = if (preloaded_sources) |preloaded|
            preloaded[page_idx]
        else blk: {
            const loaded = sources.readPage(page.source_path, gpa) catch |err| {
                try result.diagnostics.append(gpa, .{
                    .severity = .error_,
                    .code = .EIO,
                    .message = try std.fmt.allocPrint(retain, "failed to read \"{s}\" while resolving dependencies: {s}", .{ page.source_path, @errorName(err) }),
                    .remediation = try retain.dupe(u8, "Ensure the page source is readable"),
                    .source_path = page.source_path,
                    .line = 1,
                    .column = 1,
                });
                result.failure = .io;
                continue;
            };
            if (recorder) |t| t.bump(.page_reads, 1);
            owned_source = loaded;
            break :blk loaded;
        };
        if (page.body_offset > source.len) return error.InvalidBodyOffset;
        if (input_format == .textile) {
            const adapted = try textile.toMarkdown(source[page.body_offset..], gpa);
            if (!adapted.isOk()) return error.InvalidTextile;
            defer gpa.free(adapted.markdown);
            try resolver.scanPage(page, adapted.markdown, 0);
        } else if (input_format == .cook) {
            // The adapted Markdown is what carries a recipe reference's wiki
            // link, so dependency resolution has to see the adapted body or
            // `@./sauces/Hollandaise` would never become a graph edge.
            const adapted = try cooklang_seam.toMarkdown(source[page.body_offset..], gpa);
            defer adapted.deinit(gpa);
            if (!adapted.isOk()) return error.InvalidCooklang;
            try resolver.scanPage(page, adapted.markdown, 0);
        } else {
            try resolver.scanPage(page, source[page.body_offset..], include_mod.frontmatterLineBase(source, page.body_offset));
        }
    }
}

pub const PopulateDependencyOptions = struct {
    quiet: bool = false,
    input_format: identity.InputFormat = .markdown,
    /// Optional positional output receiving documentation-link resolution
    /// material for every scanned page, in `nodes` order. Used only by the
    /// HTML incremental fingerprint; bytes are retain-owned and never emitted
    /// as IR, graph, or RAG dependency data.
    html_link_materials: ?*std.ArrayList([]const u8) = null,
    /// Optional preloaded immutable source bytes matching `nodes` positionally
    /// 1:1 (`preloaded[i]` must hold the raw source bytes for `nodes[i]`).
    /// Callers constructing `nodes` from `PageDb.items()` must preserve `PageDb`
    /// scan order rather than frozen `id` order; debug builds assert equal lengths.
    /// When set, dependency indexing reuses them instead of rereading pages from disk.
    preloaded_sources: ?[]const []const u8 = null,
    recorder: ?*timings.Recorder = null,
    sink: ?*diag.Collector = null,
};

/// resolver used by IR 0.2. Page endpoints are keyed by entity id and source
/// endpoints by content-root-relative path, matching `getAffectedPages`.
/// Layout/asset dependencies remain HTML-internal and are added by that path.
pub fn populateDependencyIndex(
    io: Io,
    gpa: std.mem.Allocator,
    retain: std.mem.Allocator,
    content_root: []const u8,
    nodes: []const graph_mod.Node,
    quiet: bool,
    index: *dependency.DependencyIndex,
    sink: ?*diag.Collector,
) !void {
    return populateDependencyIndexWithOptions(io, gpa, retain, content_root, nodes, index, .{
        .quiet = quiet,
        .input_format = .markdown,
        .sink = sink,
    });
}

/// Mode-aware dependency population used by explicit Textile builds. The
/// Markdown wrapper above preserves its pre-existing call contract.
pub fn populateDependencyIndexFormat(
    io: Io,
    gpa: std.mem.Allocator,
    retain: std.mem.Allocator,
    content_root: []const u8,
    nodes: []const graph_mod.Node,
    quiet: bool,
    input_format: identity.InputFormat,
    index: *dependency.DependencyIndex,
    sink: ?*diag.Collector,
) !void {
    return populateDependencyIndexWithOptions(io, gpa, retain, content_root, nodes, index, .{
        .quiet = quiet,
        .input_format = input_format,
        .sink = sink,
    });
}

/// Populate `index` with direct parent, wiki-link, documentation-link, and
/// include edges for `nodes`. When `options.preloaded_sources` is non-null, it
/// must match `nodes` positionally 1:1 (`preloaded[i]` is the raw source for
/// `nodes[i]`, matching `PageDb.items()` order when called from `compile.zig`).
pub fn populateDependencyIndexWithOptions(
    io: Io,
    gpa: std.mem.Allocator,
    retain: std.mem.Allocator,
    content_root: []const u8,
    nodes: []const graph_mod.Node,
    index: *dependency.DependencyIndex,
    options: PopulateDependencyOptions,
) !void {
    if (options.preloaded_sources) |preloaded| {
        std.debug.assert(preloaded.len == nodes.len);
    }
    var content_dir = try Io.Dir.cwd().openDir(io, content_root, .{});
    defer content_dir.close(io);

    var edges: std.ArrayList(DependencyEdge) = .empty;
    defer edges.deinit(gpa);
    var diagnostics: std.ArrayList(diag.Diagnostic) = .empty;
    defer diagnostics.deinit(gpa);

    var dir_adapter = source_provider.Dir{
        .io = io,
        .dir = content_dir,
        .input_format = options.input_format,
        .owns_dir = false,
    };
    var include_cache = include_mod.IncludeCache.init(gpa);
    defer include_cache.deinit();
    var resolver: DependencyResolver = .{
        .gpa = gpa,
        .retain = retain,
        .sources = .{ .dir = &dir_adapter },
        .nodes = nodes,
        .edges = &edges,
        .diagnostics = &diagnostics,
        .html_link_materials = options.html_link_materials,
    };
    defer resolver.deinit();

    for (nodes, 0..) |page, page_idx| {
        var owned_source: ?[]u8 = null;
        defer if (owned_source) |buf| gpa.free(buf);
        const source: []const u8 = if (options.preloaded_sources) |preloaded|
            preloaded[page_idx]
        else blk: {
            const loaded = dir_adapter.readPage(page.source_path, gpa) catch |err| {
                std.debug.print("error: EIO: failed to read {s}: {s}\n", .{ page.source_path, @errorName(err) });
                return err;
            };
            if (options.recorder) |t| t.bump(.page_reads, 1);
            owned_source = loaded;
            break :blk loaded;
        };
        if (page.body_offset > source.len) return error.InvalidBodyOffset;
        if (options.input_format == .textile) {
            const adapted = try textile.toMarkdown(source[page.body_offset..], gpa);
            if (!adapted.isOk()) return error.InvalidTextile;
            defer gpa.free(adapted.markdown);
            try resolver.scanPageWithHtmlLinks(page, adapted.markdown, &include_cache, 0);
        } else if (options.input_format == .cook) {
            const adapted = try cooklang_seam.toMarkdown(source[page.body_offset..], gpa);
            defer adapted.deinit(gpa);
            if (!adapted.isOk()) return error.InvalidCooklang;
            try resolver.scanPageWithHtmlLinks(page, adapted.markdown, &include_cache, 0);
        } else {
            try resolver.scanPageWithHtmlLinks(page, source[page.body_offset..], &include_cache, include_mod.frontmatterLineBase(source, page.body_offset));
        }
        if (page.parent) |parent| {
            try resolver.appendEdge(
                .{ .type = .page, .value = page.id },
                .{ .type = .page, .value = parent },
                "parent",
            );
        }
    }

    if (diag.countErrors(diagnostics.items) > 0) {
        var include_failure = false;
        // Errors always reach stderr. `--quiet` suppresses progress, success
        // output, and sub-error diagnostics — never the explanation for a
        // nonzero exit.
        diag.sortDiagnostics(diagnostics.items);
        if (options.sink) |s| for (diagnostics.items) |d| s.append(d);
        for (diagnostics.items) |d| {
            if (options.quiet and d.severity != .error_) continue;
            diag.printText(d, gpa);
        }
        for (diagnostics.items) |d| switch (d.code) {
            .EINCLUDESYNTAX, .EINCLUDEMISSING, .EINCLUDECYCLE, .EINVALIDPATH => include_failure = true,
            else => {},
        };
        if (include_failure) return error.IncludeFailed;
        return error.ReferenceFailed;
    }

    std.mem.sort(DependencyEdge, edges.items, {}, edgeLess);
    var write: usize = 0;
    for (edges.items) |edge| {
        if (write == 0 or !edgeEql(edges.items[write - 1], edge)) {
            edges.items[write] = edge;
            write += 1;
        }
    }
    edges.items.len = write;

    for (edges.items) |edge| {
        const kind: dependency.DependencyKind = if (std.mem.eql(u8, edge.kind, "parent"))
            .parent
        else if (std.mem.eql(u8, edge.kind, "include"))
            .include
        else if (std.mem.eql(u8, edge.kind, "reference"))
            .reference
        else if (std.mem.eql(u8, edge.kind, "html-link"))
            .html_link
        else
            unreachable;
        try index.addDependency(edge.from.value, edge.to.value, kind);
    }
}

fn freezeDependencyIndex(gpa: std.mem.Allocator, result: *Result) !void {
    // Parent edges join resolved authored edges only after page indices/ids are frozen.
    for (result.pages.items) |page| {
        if (page.parent) |parent| {
            try result.edges.append(gpa, .{
                .from = .{ .type = .page, .value = page.id },
                .to = .{ .type = .page, .value = parent },
                .kind = "parent",
            });
        }
    }

    std.mem.sort(DependencyEdge, result.edges.items, {}, edgeLess);
    var write: usize = 0;
    for (result.edges.items) |edge| {
        if (write == 0 or !edgeEql(result.edges.items[write - 1], edge)) {
            result.edges.items[write] = edge;
            write += 1;
        }
    }
    result.edges.items.len = write;

    // Edges are already canonical, so one scan both discovers each target and
    // appends ascending final edge indices to its bucket. Hash-map iteration is
    // deliberately not used for output; buckets are sorted below.
    var buckets: std.ArrayList(ReverseBucket) = .empty;
    defer {
        for (buckets.items) |*bucket| bucket.incoming_edges.deinit(gpa);
        buckets.deinit(gpa);
    }
    var bucket_by_target: std.HashMapUnmanaged(
        Endpoint,
        usize,
        ReverseEndpointContext,
        std.hash_map.default_max_load_percentage,
    ) = .empty;
    defer bucket_by_target.deinit(gpa);

    for (result.edges.items, 0..) |edge, edge_index| {
        const target_entry = try bucket_by_target.getOrPut(gpa, edge.to);
        if (!target_entry.found_existing) {
            const bucket_index = buckets.items.len;
            try buckets.append(gpa, .{
                .target = edge.to,
                .incoming_edges = .empty,
            });
            target_entry.value_ptr.* = bucket_index;
        }
        try buckets.items[target_entry.value_ptr.*].incoming_edges.append(gpa, @intCast(edge_index));
    }

    std.mem.sort(ReverseBucket, buckets.items, {}, reverseBucketLess);
    for (buckets.items) |*bucket| {
        const incoming_edges = try bucket.incoming_edges.toOwnedSlice(gpa);
        errdefer gpa.free(incoming_edges);
        try result.reverse_index.append(gpa, .{
            .target = bucket.target,
            .incoming_edges = incoming_edges,
        });
    }
}

fn statusName(st: ?page_mod.Status) ?[]const u8 {
    if (st) |s| return s.name();
    return null;
}

// ---------------------------------------------------------------------------
// JSON renderers
// ---------------------------------------------------------------------------

pub fn renderManifest(gpa: std.mem.Allocator, result: *const Result) ![]u8 {
    return ir_emit.renderManifest(gpa, result, .{
        .schema_version = schema_version,
        .compiler_id = compiler_id,
        .semantic_schema_version = semantic_schema_version,
        .semantic_compiler_id = semantic_compiler_id,
        .recipe_schema_version = recipe_schema_version,
        .recipe_compiler_id = recipe_compiler_id,
    });
}

pub fn renderGraph(gpa: std.mem.Allocator, result: *const Result) ![]u8 {
    return ir_emit.renderGraph(gpa, result, .{
        .schema_version = schema_version,
        .compiler_id = compiler_id,
        .semantic_schema_version = semantic_schema_version,
        .semantic_compiler_id = semantic_compiler_id,
        .recipe_schema_version = recipe_schema_version,
        .recipe_compiler_id = recipe_compiler_id,
    });
}

pub fn renderCompletion(gpa: std.mem.Allocator, result: *const Result) ![]u8 {
    return ir_emit.renderCompletion(gpa, result, .{
        .schema_version = schema_version,
        .compiler_id = compiler_id,
        .semantic_schema_version = semantic_schema_version,
        .semantic_compiler_id = semantic_compiler_id,
        .recipe_schema_version = recipe_schema_version,
        .recipe_compiler_id = recipe_compiler_id,
    });
}

pub fn renderBuildReport(gpa: std.mem.Allocator, result: *const Result) ![]u8 {
    return ir_emit.renderBuildReport(gpa, result, .{
        .schema_version = schema_version,
        .compiler_id = compiler_id,
        .semantic_schema_version = semantic_schema_version,
        .semantic_compiler_id = semantic_compiler_id,
        .recipe_schema_version = recipe_schema_version,
        .recipe_compiler_id = recipe_compiler_id,
    });
}

// ---------------------------------------------------------------------------
// Output publication
// ---------------------------------------------------------------------------

/// Artifact publication policy (v0.1):
///
/// **Success (`ok`):** write `manifest.json`, `graph.json`, `completion.json`,
/// and `build-report.json` under a sibling staging directory
/// (`{out_dir}.boris-stage`), then rename each file into `out_dir`. This avoids
/// publishing a partial file set if a mid-write fails. Staging lives
/// next to the final directory (same parent) so same-filesystem rename is
/// likely; **cross-volume atomic replace is not claimed**.
///
/// **Content failure:** do **not** publish graph-dependent artifacts
/// (`manifest.json`, `graph.json`). Write only `build-report.json` with
/// `ok: false` and diagnostics. Remove any prior graph/manifest in `out_dir`
/// so a failed rebuild cannot leave a valid-looking IR set.
///
/// Limitations: directory rename of the whole tree is not used; per-file
/// rename from staging is preferred. On `error.CrossDevice`, copy+delete is
/// used (same as HTML stage publish). Cross-volume **atomic** replace is not
/// claimed. Not proven cross-platform atomic for concurrent readers. Temp
/// staging path names never appear inside JSON.
fn publishArtifacts(io: Io, gpa: std.mem.Allocator, result: *Result, sink_opt: ?artifact_sink.Sink) !void {
    const report = try renderBuildReport(gpa, result);
    defer gpa.free(report);

    var dir_sink: ?artifact_sink.Dir = null;
    defer if (dir_sink) |*d| d.deinit();
    const sink = sink_opt orelse blk: {
        dir_sink = artifact_sink.Dir.init(io, gpa, result.out_dir, result.content_root);
        break :blk artifact_sink.Sink{ .dir = &dir_sink.? };
    };

    if (!result.ok) {
        try sink.emit("build-report.json", artifact_sink.json_media_type, report);
        try sink.commit(false);
        result.published_graph_ir = false;
        return;
    }

    const manifest = try renderManifest(gpa, result);
    defer gpa.free(manifest);
    const graph_json = try renderGraph(gpa, result);
    defer gpa.free(graph_json);
    const completion_json = try renderCompletion(gpa, result);
    defer gpa.free(completion_json);

    try sink.emit("manifest.json", artifact_sink.json_media_type, manifest);
    try sink.emit("graph.json", artifact_sink.json_media_type, graph_json);
    try sink.emit("completion.json", artifact_sink.json_media_type, completion_json);
    try sink.emit("build-report.json", artifact_sink.json_media_type, report);
    try sink.commit(true);
    result.published_graph_ir = true;
}

// ---------------------------------------------------------------------------
// Pipeline
// ---------------------------------------------------------------------------

fn logCompile(quiet: bool, comptime fmt: []const u8, args: anytype) void {
    if (!quiet) std.debug.print(fmt, args);
}

/// 1-based line number of the byte at `index` (line of index 0 is 1).
fn countLinesUpTo(source: []const u8, index: usize) u32 {
    var line: u32 = 1;
    var i: usize = 0;
    const end = @min(index, source.len);
    while (i < end) : (i += 1) {
        if (source[i] == '\n') line += 1;
    }
    return line;
}

/// Shared compile path for IR and RAG: scan → parse → PageDb → `graph.validate`
/// → freeze when clean. Does **not** publish artifacts.
///
/// Call sites must use this (or `run` / `rag.run`, which call it) so both modes
/// share one graph-validation entry (`graph.validate`) and the same diagnostic
/// categories for invalid content.
fn dupeOpt(retain: std.mem.Allocator, value: ?[]const u8) !?[]const u8 {
    return if (value) |v| try retain.dupe(u8, v) else null;
}

/// Copy parser source views into the compile arena as canonical scan evidence.
/// This evidence covers every discovered file, including hard parse failures
/// that cannot enter the graph node list.
fn promoteSourcePage(
    retain: std.mem.Allocator,
    disc: page_mod.Page,
    doc: parser.ParsedDocument,
    parse_complete: bool,
) !source_model.Page {
    const key_src = doc.keyEventsSlice();
    var keys: []source_model.KeyEvent = &.{};
    if (key_src.len > 0) {
        const key_buf = try retain.alloc(source_model.KeyEvent, key_src.len);
        for (key_src, 0..) |event, i| {
            key_buf[i] = .{
                .key = try dupeOpt(retain, event.key),
                .normalized_key = try dupeOpt(retain, event.normalized_key),
                .recognized = event.recognized,
                .status = event.status,
                .line = event.line,
                .column = event.column,
            };
        }
        keys = key_buf;
    }

    const tags_src = doc.meta.tagsSlice();
    var tags: []const []const u8 = &.{};
    if (tags_src.len > 0) {
        const tag_buf = try retain.alloc([]const u8, tags_src.len);
        for (tags_src, 0..) |tag, i| tag_buf[i] = try retain.dupe(u8, tag);
        tags = tag_buf;
    }

    const relations_src = doc.meta.relationsSlice();
    var relations: []const page_mod.SemanticRelation = &.{};
    if (relations_src.len > 0) {
        const relation_buf = try retain.alloc(page_mod.SemanticRelation, relations_src.len);
        for (relations_src, 0..) |relation, i| {
            relation_buf[i] = .{
                .kind = .{ .value = try retain.dupe(u8, relation.kind.name()) },
                .target = try retain.dupe(u8, relation.target),
            };
        }
        relations = relation_buf;
    }

    const explicit_id = try dupeOpt(retain, doc.meta.id);
    return .{
        .id = if (explicit_id) |v| v else try retain.dupe(u8, disc.entity_id),
        .path_id = try retain.dupe(u8, disc.entity_id),
        .id_source = if (explicit_id != null) .frontmatter else .path,
        .source_path = try retain.dupe(u8, disc.source_path),
        .input_family = disc.kind,
        .parent = try dupeOpt(retain, doc.meta.parent),
        .relations = relations,
        .frontmatter = .{
            .present = doc.has_frontmatter,
            .complete = parse_complete,
            .keys = keys,
            .normalized = .{
                .id = explicit_id,
                .title = try dupeOpt(retain, doc.meta.title),
                .parent = try dupeOpt(retain, doc.meta.parent),
                .status = if (doc.meta.status) |status| status.name() else null,
                .tags = tags,
                .relations = relations,
                .published_at = try dupeOpt(retain, doc.meta.published_at),
                .summary = try dupeOpt(retain, doc.meta.summary),
                .servings = if (doc.meta.servings) |servings| .{
                    .count = servings.count,
                    .authored = try retain.dupe(u8, servings.authored),
                } else null,
            },
        },
    };
}

pub fn compile(io: Io, gpa: std.mem.Allocator, options: CompileOptions) !Result {
    if (options.retained_sources) |rs| rs.clear();

    var result: Result = .{
        .arena = std.heap.ArenaAllocator.init(gpa),
        .pages = .empty,
        .edges = .empty,
        .reverse_index = .empty,
        .diagnostics = .empty,
        .source_pages = .empty,
        .content_root = undefined,
        .input_format = options.input_format,
        .out_dir = undefined,
        .ok = false,
        .failure = .none,
    };
    errdefer result.deinit();
    errdefer if (options.timings) |t| t.stopAll();

    const retain = result.arena.allocator();
    result.content_root = try retain.dupe(u8, options.content_root);
    // Callers that publish IR set out_dir before publishArtifacts.
    result.out_dir = try retain.dupe(u8, "");

    logCompile(options.quiet, "boris: load  scanning {s}\n", .{options.content_root});

    // --- 1. Scan once -------------------------------------------------------
    var scan_list = page_mod.PageList.init(gpa, retain);
    defer scan_list.deinit();

    var dir_adapter: ?source_provider.Dir = null;
    defer if (dir_adapter) |*d| d.close();
    const sources = options.sources orelse blk: {
        dir_adapter = source_provider.Dir.open(io, options.content_root, options.input_format) catch |err| switch (err) {
            error.ContentDirMissing => {
                try result.diagnostics.append(gpa, .{
                    .severity = .error_,
                    .code = .EIO,
                    .message = try std.fmt.allocPrint(retain, "content root \"{s}\" not found or not a directory", .{options.content_root}),
                    .remediation = try retain.dupe(u8, "Create the content directory, pass --input=DIR, or run boris init for a starter site"),
                });
                result.failure = .io;
                diag.sortDiagnostics(result.diagnostics.items);
                return result;
            },
            else => {
                try result.diagnostics.append(gpa, .{
                    .severity = .error_,
                    .code = .EIO,
                    .message = try std.fmt.allocPrint(retain, "failed to open content root \"{s}\": {s}", .{ options.content_root, @errorName(err) }),
                    .remediation = try retain.dupe(u8, "Check that the content directory is readable"),
                });
                result.failure = .io;
                diag.sortDiagnostics(result.diagnostics.items);
                return result;
            },
        };
        break :blk source_provider.Provider{ .dir = &dir_adapter.? };
    };

    {
        if (options.timings) |t| t.start(.scan);
        defer if (options.timings) |t| t.stop(.scan);
        sources.scan(&scan_list) catch |err| switch (err) {
            error.ContentDirMissing => {
                try result.diagnostics.append(gpa, .{
                    .severity = .error_,
                    .code = .EIO,
                    .message = try std.fmt.allocPrint(retain, "content root \"{s}\" not found or not a directory", .{options.content_root}),
                    .remediation = try retain.dupe(u8, "Create the content directory, pass --input=DIR, or run boris init for a starter site"),
                });
                result.failure = .io;
                diag.sortDiagnostics(result.diagnostics.items);
                return result;
            },
            error.SymlinkRejected, error.SymlinkCycle => {
                try result.diagnostics.append(gpa, .{
                    .severity = .error_,
                    .code = .EIO,
                    .message = try std.fmt.allocPrint(retain, "content tree rejected symlink policy under \"{s}\": {s}", .{ options.content_root, @errorName(err) }),
                    .remediation = try retain.dupe(u8, "Remove symlinks under the content root (v0.1 does not follow them)"),
                });
                result.failure = .content;
                diag.sortDiagnostics(result.diagnostics.items);
                return result;
            },
            error.InvalidPath => {
                // The scanner records the offending walk path on the page list
                // (#851); name it so the author need not bisect the content tree.
                const message = if (scan_list.invalid_path) |p|
                    try std.fmt.allocPrint(retain, "{s}: not a valid page path", .{p})
                else
                    try retain.dupe(u8, "content path or entity id cannot be canonicalized");
                try result.diagnostics.append(gpa, .{
                    .severity = .error_,
                    .code = .EINVALIDPATH,
                    .message = message,
                    .remediation = try retain.dupe(u8, "Rename the file; page paths cannot contain spaces, '..', or absolute segments"),
                });
                result.failure = .content;
                diag.sortDiagnostics(result.diagnostics.items);
                return result;
            },
            error.InputFormatMismatch => {
                // Name the offending family so the fix (--cooklang / --textile)
                // is visible without trial and error (#744). The probe runs only
                // against a real content directory; injected memory sources keep
                // the requested-mode wording. The code follows the offending
                // family per docs/contracts/scanner.md.
                const offender: ?identity.ContentKind = if (dir_adapter) |*d|
                    scanner.probeForeignFamily(io, d.dir, options.input_format)
                else
                    null;
                const guidance = scanner.modeMismatchGuidance(options.input_format, offender);
                try result.diagnostics.append(gpa, .{
                    .severity = .error_,
                    .code = guidance.code,
                    .message = try retain.dupe(u8, guidance.message),
                    .remediation = try retain.dupe(u8, guidance.remediation),
                });
                result.failure = .content;
                diag.sortDiagnostics(result.diagnostics.items);
                return result;
            },
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try result.diagnostics.append(gpa, .{
                    .severity = .error_,
                    .code = .EIO,
                    .message = try std.fmt.allocPrint(retain, "discovery failed: {s}", .{@errorName(err)}),
                    .remediation = try retain.dupe(u8, "Check filesystem permissions and path spelling"),
                });
                result.failure = .io;
                diag.sortDiagnostics(result.diagnostics.items);
                return result;
            },
        };
    }
    logCompile(options.quiet, "boris: roll  parsing {d} page(s)\n", .{scan_list.len()});

    // --- 2–3. Read, parse, promote durable metadata only --------------------
    var db = page_mod.PageDb.init(gpa, retain);
    defer db.deinit();
    // Retain promoted page sources across `resolveDependencies`, and transfer
    // them (in frozen `result.pages` order) to `options.retained_sources` when
    // requested; otherwise release them before returning `Result`.
    const source_gpa = if (options.retained_sources) |rs| rs.gpa else gpa;
    var page_sources: std.ArrayList([]const u8) = .empty;
    defer {
        for (page_sources.items) |s| source_gpa.free(s);
        page_sources.deinit(source_gpa);
    }

    // Per-file scratch: freed after each promote unless handed to `page_sources`.
    if (options.timings) |t| t.start(.parse);
    for (scan_list.items()) |disc| {
        const source = sources.readPage(disc.source_path, source_gpa) catch |err| {
            try result.diagnostics.append(gpa, .{
                .severity = .error_,
                .code = .EIO,
                .message = try std.fmt.allocPrint(retain, "failed to read \"{s}\": {s}", .{ disc.source_path, @errorName(err) }),
                .remediation = try retain.dupe(u8, "Ensure the file is readable"),
                .source_path = disc.source_path,
                .line = 1,
                .column = 1,
            });
            // Per-file read failure is I/O (exit 3), not content validation (exit 1).
            result.failure = .io;
            continue;
        };
        if (options.timings) |t| t.bump(.page_reads, 1);
        var keep_source = false;
        defer if (!keep_source) source_gpa.free(source);

        const parsed = parser.parse(source);
        if (options.collect_source_model) {
            try result.source_pages.append(gpa, try promoteSourcePage(retain, disc, parsed.doc, parsed.diagnostic == null));
        }
        if (parsed.diagnostic) |pd| {
            try result.diagnostics.append(gpa, .{
                .severity = .error_,
                .code = diag.parserCategoryToCode(pd.category),
                .message = try retain.dupe(u8, pd.message),
                .remediation = try retain.dupe(u8, if (pd.remediation.len > 0) pd.remediation else "Fix the frontmatter or encoding for this file"),
                .source_path = disc.source_path,
                .line = pd.line,
                .column = pd.column,
            });
            // Skip durable page on hard parse failure.
            continue;
        }
        if (parsed.doc.unicode_warning) |uw| {
            try result.diagnostics.append(gpa, .{
                .severity = .warning,
                .code = .EUNICODE,
                .message = try retain.dupe(u8, uw.message),
                .remediation = try retain.dupe(u8, uw.remediation),
                .source_path = disc.source_path,
                .line = uw.line,
                .column = uw.column,
            });
        }

        // An explicit adapter converts only the already-frontmatter-split body.
        // The adapted Markdown then enters the same component/parser pipeline.
        // Scratch arena owns tokenizer arrays; only diagnostics are retained.
        var recipe: cooklang_seam.Recipe = .{};
        {
            var tok_arena = std.heap.ArenaAllocator.init(gpa);
            defer tok_arena.deinit();
            var body = parsed.doc.body;
            if (options.input_format == .textile) {
                const adapted = try textile.toMarkdown(body, tok_arena.allocator());
                if (adapted.diagnostic) |td| {
                    const body_line_base = countLinesUpTo(source, parsed.doc.body_offset);
                    try result.diagnostics.append(gpa, .{
                        .severity = .error_,
                        .code = .ETEXTILE,
                        .message = try retain.dupe(u8, td.message),
                        .remediation = try retain.dupe(u8, "Use only the bounded Textile compatibility subset"),
                        .source_path = disc.source_path,
                        .line = body_line_base + td.line - 1,
                        .column = td.column,
                    });
                    // Preserve metadata promotion so graph diagnostics remain
                    // available alongside the adapter error.
                    body = "";
                } else {
                    body = adapted.markdown;
                }
            } else if (options.input_format == .cook) {
                // Allocated from `retain`, not the scratch arena: the recipe is
                // promoted onto the page and has to outlive this block. That
                // retains the adapted Markdown for the whole build too, which is
                // the cost of keeping the adapter's one-allocation ownership
                // model rather than splitting its result across two allocators.
                const adapted = try cooklang_seam.toMarkdown(body, retain);
                if (adapted.diagnostic) |cd| {
                    const body_line_base = countLinesUpTo(source, parsed.doc.body_offset);
                    try result.diagnostics.append(gpa, .{
                        .severity = .error_,
                        .code = .ECOOKLANG,
                        .message = try retain.dupe(u8, cd.message),
                        .remediation = try retain.dupe(u8, "Use only the bounded Cooklang subset"),
                        .source_path = disc.source_path,
                        .line = body_line_base + cd.line - 1,
                        .column = cd.column,
                    });
                    body = "";
                } else {
                    // Oliver's structural warnings (unclosed `{`, `(`, `[-`,
                    // frontmatter fence) degrade to literal text; they reach
                    // the author as warnings, not failures.
                    for (adapted.warnings) |w| {
                        const body_line_base = countLinesUpTo(source, parsed.doc.body_offset);
                        try result.diagnostics.append(gpa, .{
                            .severity = .warning,
                            .code = .ECOOKLANG,
                            .message = try retain.dupe(u8, w.message),
                            .remediation = try retain.dupe(u8, "Fix or remove the malformed Cooklang syntax"),
                            .source_path = disc.source_path,
                            .line = body_line_base + w.line - 1,
                            .column = w.column,
                        });
                    }
                    body = adapted.markdown;
                    recipe = adapted.recipe;
                }
            }
            const tok = aside.tokenizeBody(body, tok_arena.allocator()) catch |err| switch (err) {
                error.InvalidUtf8 => {
                    // Frontmatter path already UTF-8-gated; treat as content error.
                    try result.diagnostics.append(gpa, .{
                        .severity = .error_,
                        .code = .EINVALIDUTF8,
                        .message = try retain.dupe(u8, "body is not valid UTF-8"),
                        .remediation = try retain.dupe(u8, "Re-encode the file as UTF-8"),
                        .source_path = disc.source_path,
                        .line = 1,
                        .column = 1,
                    });
                    continue;
                },
                error.OutOfMemory => return error.OutOfMemory,
            };
            if (tok.hasErrors()) {
                // Map body-relative lines to full-source lines via body_offset.
                const body_line_base = countLinesUpTo(source, parsed.doc.body_offset);
                for (tok.diagnostics) |cd| {
                    const full_line = body_line_base + cd.line - 1;
                    const msg = if (cd.name.len > 0)
                        try std.fmt.allocPrint(retain, "{s}: {s}", .{ cd.name, cd.message })
                    else
                        try retain.dupe(u8, cd.message);
                    try result.diagnostics.append(gpa, .{
                        .severity = .error_,
                        .code = .ECOMPONENT,
                        .message = msg,
                        .remediation = try retain.dupe(u8, "Use only <Aside kind=\"…\" id=\"…\"> with allowlisted kind/id, outside fenced code"),
                        .source_path = disc.source_path,
                        .line = full_line,
                        .column = cd.column,
                    });
                }
                // Still promote so graph diagnostics can run; compile fails overall.
            }
        }

        // Resolve final entity id: frontmatter id: override or path-derived.
        const final_id: []const u8 = if (parsed.doc.meta.id) |override| override else disc.entity_id;

        // Promote copies all durable strings into retain before source free.
        try db.promote(disc, final_id, parsed.doc.meta.id != null, parsed.doc.meta, parsed.doc.body_offset, recipe);
        try page_sources.append(source_gpa, source);
        keep_source = true;
    }
    if (options.timings) |t| t.stop(.parse);

    // --- 4. Build provisional graph nodes from PageDb -----------------------
    try result.pages.ensureTotalCapacity(gpa, db.len());
    for (db.items()) |p| {
        try result.pages.append(gpa, .{
            .id = p.entity_id,
            .source_path = p.source_path,
            .id_explicit = p.id_explicit,
            .title = p.title,
            .parent = p.parent,
            .parent_line = p.parent_line,
            .relations_line = p.relations_line,
            .status = statusName(p.status),
            .published_at = p.published_at,
            .summary = p.summary,
            .servings = p.servings,
            .tags = p.tags,
            .body_offset = p.body_offset,
            .role = if (p.parent != null) .satellite else .trunk,
            .semantic_relations = p.relations,
            .recipe = p.recipe,
        });
    }

    // --- 5. Validate page identity/topology, then direct dependencies -------
    logCompile(options.quiet, "boris: ignite validating graph\n", .{});
    if (options.timings) |t| t.start(.graph_validate);
    try graph_mod.validate(gpa, retain, result.pages.items, &result.diagnostics);
    diag.sortDiagnostics(result.diagnostics.items);

    var err_count = diag.countErrors(result.diagnostics.items);
    if (err_count == 0) {
        try graph_mod.validateSemanticRelations(gpa, retain, result.pages.items, &result.diagnostics);
        diag.sortDiagnostics(result.diagnostics.items);
        err_count = diag.countErrors(result.diagnostics.items);
    }
    if (options.timings) |t| t.stop(.graph_validate);
    if (err_count == 0) {
        if (options.timings) |t| t.start(.dependency_resolve);
        try resolveDependencies(gpa, retain, sources, options.input_format, page_sources.items, options.timings, &result);
        diag.sortDiagnostics(result.diagnostics.items);
        err_count = diag.countErrors(result.diagnostics.items);
        if (options.timings) |t| t.stop(.dependency_resolve);
    }
    result.ok = err_count == 0;
    if (!result.ok) {
        // Preserve .io if a per-file read already failed; otherwise content/graph.
        if (result.failure != .io) {
            result.failure = .content;
        }
        result.graph_frozen = false;
        logCompile(options.quiet, "boris: content validation failed ({d} error(s))\n", .{err_count});
        return result;
    }

    // Capture pre-freeze id -> source mapping before `graph_mod.freeze` sorts
    // `result.pages.items` by entity id in place. Validation succeeded above,
    // so every entity id is unique.
    var source_by_id: std.StringHashMapUnmanaged([]const u8) = .empty;
    defer source_by_id.deinit(gpa);
    if (options.retained_sources != null) {
        try source_by_id.ensureTotalCapacity(gpa, @intCast(result.pages.items.len));
        for (result.pages.items, page_sources.items) |page, src| {
            source_by_id.putAssumeCapacityNoClobber(page.id, src);
        }
    }

    // --- 6. Freeze only after clean validation ------------------------------
    // TODO: wire layout_path when CompileOptions gains one; layouts not on IR options yet.
    const frozen = try graph_mod.freeze(gpa, result.pages.items, null);
    defer gpa.free(frozen.edges);
    try freezeDependencyIndex(gpa, &result);
    result.graph_frozen = frozen.frozen;

    if (options.retained_sources) |rs| {
        try rs.items.ensureTotalCapacity(source_gpa, result.pages.items.len);
        for (result.pages.items) |page| {
            rs.items.appendAssumeCapacity(source_by_id.get(page.id).?);
        }
        // Ownership of every source slice moved to `rs.items`; clear
        // `page_sources` so its defer only releases the temporary slice header.
        page_sources.clearRetainingCapacity();
    }
    return result;
}

/// Full IR pipeline. Validates the whole graph before publishing artifacts.
/// Graph-dependent IR is published only when validation succeeds.
pub fn run(io: Io, gpa: std.mem.Allocator, options: Options) !Result {
    if (options.sink == null) {
        try target_mod.validateExportPath(io, gpa, options.content_root, options.out_dir);
    }

    var result = try compile(io, gpa, .{
        .content_root = options.content_root,
        .quiet = options.quiet,
        .input_format = options.input_format,
        .timings = options.timings,
        .sources = options.sources,
    });
    errdefer result.deinit();

    const retain = result.arena.allocator();
    result.out_dir = try retain.dupe(u8, options.out_dir);

    if (result.ok) {
        log(options, "boris: ignite emitting IR → {s}\n", .{options.out_dir});
    }
    try publishArtifacts(io, gpa, &result, options.sink);
    if (result.ok) {
        log(options, "boris: reset done ({d} page(s))\n", .{result.pages.items.len});
    }
    return result;
}

/// Print diagnostics to stderr (text form). Does not change artifacts.
///
/// `quiet` (`--quiet`) drops warnings and info, which are chatter. Errors are
/// always printed: a nonzero exit must explain itself even when the caller
/// asked for silence. Suppressed entirely where diagnostic text is suppressed
/// (`--watch-json`, unit-test binaries; see `diag.text_suppressed`).
pub fn printDiagnostics(gpa: std.mem.Allocator, diags: []const diag.Diagnostic, quiet: bool) !void {
    if (diag.text_suppressed.load(.unordered)) return;
    for (diags) |d| {
        if (quiet and d.severity != .error_) continue;
        const line = try diag.formatText(d, gpa);
        defer gpa.free(line);
        std.debug.print("{s}\n", .{line});
    }
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

fn expectCode(result: *const Result, code: diag.Code) !void {
    for (result.diagnostics.items) |d| {
        if (d.code == code) return;
    }
    return error.TestExpectedDiagnostic;
}

fn hasCode(diags: []const diag.Diagnostic, code: diag.Code) bool {
    for (diags) |d| {
        if (d.code == code) return true;
    }
    return false;
}

fn outRel(gpa: std.mem.Allocator, tmp: *std.testing.TmpDir, name: []const u8) ![]u8 {
    return try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/{s}", .{ tmp.sub_path, name });
}

fn fileExists(io: Io, dir_path: []const u8, name: []const u8) bool {
    const cwd = Io.Dir.cwd();
    var dir = cwd.openDir(io, dir_path, .{}) catch return false;
    defer dir.close(io);
    _ = dir.statFile(io, name, .{}) catch return false;
    return true;
}

fn readOutFile(io: Io, gpa: std.mem.Allocator, dir_path: []const u8, name: []const u8) ![]u8 {
    const cwd = Io.Dir.cwd();
    var dir = try cwd.openDir(io, dir_path, .{});
    defer dir.close(io);
    return try readFileAlloc(io, dir, name, gpa);
}

test "compileBundle-shaped memory provider needs no content directory" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const files = [_]source_provider.File{
        .{ .path = "index.md", .bytes = "---\ntitle: Home\nstatus: published\n---\n# Home\n\n{{include includes/tip.md}}\n" },
        .{ .path = "includes/tip.md", .bytes = "a tip\n" },
    };
    var mem = try source_provider.Memory.init(gpa, &files, .markdown);
    defer mem.deinit();
    var result = try compile(io, gpa, .{
        .content_root = "memory://bundle",
        .quiet = true,
        .sources = .{ .memory = &mem },
    });
    defer result.deinit();
    try std.testing.expect(result.ok);
    try std.testing.expectEqual(@as(usize, 1), result.pages.items.len);
    try std.testing.expectEqualStrings("index", result.pages.items[0].id);
}

test "memory source plus memory sink publishes IR without a host directory" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const files = [_]source_provider.File{
        .{ .path = "index.md", .bytes = "---\ntitle: Home\nstatus: published\n---\n# Home\n" },
    };
    var mem = try source_provider.Memory.init(gpa, &files, .markdown);
    defer mem.deinit();
    var sink = artifact_sink.Memory.init(gpa);
    defer sink.deinit();
    var result = try run(io, gpa, .{
        .content_root = "memory://bundle",
        .out_dir = "",
        .quiet = true,
        .sources = .{ .memory = &mem },
        .sink = .{ .memory = &sink },
    });
    defer result.deinit();
    try std.testing.expect(result.ok);
    try std.testing.expect(result.published_graph_ir);
    try std.testing.expect(sink.get("manifest.json") != null);
    try std.testing.expect(sink.get("graph.json") != null);
    try std.testing.expect(sink.get("completion.json") != null);
    try std.testing.expect(sink.get("build-report.json") != null);
}

test "memory sink failure emits build-report only" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const files = [_]source_provider.File{
        .{ .path = "orphan.md", .bytes = "---\ntitle: Orphan\nparent: missing\n---\n# Orphan\n" },
    };
    var mem = try source_provider.Memory.init(gpa, &files, .markdown);
    defer mem.deinit();
    var sink = artifact_sink.Memory.init(gpa);
    defer sink.deinit();
    var result = try run(io, gpa, .{
        .content_root = "memory://bundle",
        .out_dir = "",
        .quiet = true,
        .sources = .{ .memory = &mem },
        .sink = .{ .memory = &sink },
    });
    defer result.deinit();
    try std.testing.expect(!result.ok);
    try std.testing.expect(!result.published_graph_ir);
    try std.testing.expect(sink.get("build-report.json") != null);
    try std.testing.expect(sink.get("manifest.json") == null);
    try std.testing.expect(sink.get("graph.json") == null);
}

test "e2e valid fixture builds three JSON artifacts" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "valid-out");
    defer gpa.free(out);

    var result = try run(io, gpa, .{
        .content_root = "docs/contracts/fixtures/valid/content",
        .out_dir = out,
        .quiet = true,
    });
    defer result.deinit();

    try std.testing.expect(result.ok);
    try std.testing.expect(result.graph_frozen);
    try std.testing.expect(result.published_graph_ir);
    try std.testing.expectEqual(@as(usize, 3), result.pages.items.len);

    try std.testing.expect(fileExists(io, out, "manifest.json"));
    try std.testing.expect(fileExists(io, out, "graph.json"));
    try std.testing.expect(fileExists(io, out, "build-report.json"));

    // Sorted by id after freeze: guides/intro, guides/intro-tips, index
    try std.testing.expectEqualStrings("guides/intro", result.pages.items[0].id);
    try std.testing.expect(result.pages.items[0].role == .trunk);
    try std.testing.expectEqualStrings("guides/intro-tips", result.pages.items[1].id);
    try std.testing.expect(result.pages.items[1].role == .satellite);
    try std.testing.expectEqualStrings("guides/intro", result.pages.items[1].parent.?);
    try std.testing.expect(result.pages.items[1].parent_index.? == 0);

    // Parse generated JSON with Zig's JSON parser.
    const man_bytes = try readOutFile(io, gpa, out, "manifest.json");
    defer gpa.free(man_bytes);
    var man_parsed = try std.json.parseFromSlice(std.json.Value, gpa, man_bytes, .{});
    defer man_parsed.deinit();
    try std.testing.expectEqualStrings(schema_version, man_parsed.value.object.get("schemaVersion").?.string);
    try std.testing.expectEqualStrings(compiler_id, man_parsed.value.object.get("compiler").?.string);
    try std.testing.expectEqual(@as(i64, 3), man_parsed.value.object.get("pageCount").?.integer);

    const graph_bytes = try readOutFile(io, gpa, out, "graph.json");
    defer gpa.free(graph_bytes);
    var graph_parsed = try std.json.parseFromSlice(std.json.Value, gpa, graph_bytes, .{});
    defer graph_parsed.deinit();
    try std.testing.expect(graph_parsed.value.object.get("frozen").?.bool);
    try std.testing.expectEqual(@as(usize, 3), graph_parsed.value.object.get("nodes").?.array.items.len);
    try std.testing.expectEqual(@as(usize, 1), graph_parsed.value.object.get("edges").?.array.items.len);

    // Deterministic node order by id.
    const nodes = graph_parsed.value.object.get("nodes").?.array.items;
    try std.testing.expectEqualStrings("guides/intro", nodes[0].object.get("id").?.string);
    try std.testing.expectEqualStrings("guides/intro-tips", nodes[1].object.get("id").?.string);
    try std.testing.expectEqualStrings("index", nodes[2].object.get("id").?.string);

    // Graph-aware nav (from frozen parent_index only).
    const nav = graph_parsed.value.object.get("nav").?.array.items;
    try std.testing.expectEqual(@as(usize, 3), nav.len);
    // guides/intro (trunk): breadcrumb [0], children [1], siblings []
    try std.testing.expectEqualStrings("guides/intro", nav[0].object.get("id").?.string);
    try std.testing.expectEqual(@as(usize, 1), nav[0].object.get("breadcrumb").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 0), nav[0].object.get("breadcrumb").?.array.items[0].integer);
    try std.testing.expectEqual(@as(usize, 1), nav[0].object.get("children").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 1), nav[0].object.get("children").?.array.items[0].integer);
    try std.testing.expectEqual(@as(usize, 0), nav[0].object.get("siblings").?.array.items.len);
    // guides/intro-tips (satellite): breadcrumb [0,1], children [], siblings []
    try std.testing.expectEqualStrings("guides/intro-tips", nav[1].object.get("id").?.string);
    try std.testing.expectEqual(@as(usize, 2), nav[1].object.get("breadcrumb").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 0), nav[1].object.get("breadcrumb").?.array.items[0].integer);
    try std.testing.expectEqual(@as(i64, 1), nav[1].object.get("breadcrumb").?.array.items[1].integer);
    try std.testing.expectEqual(@as(usize, 0), nav[1].object.get("children").?.array.items.len);
    try std.testing.expectEqual(@as(usize, 0), nav[1].object.get("siblings").?.array.items.len);
    // index (lonely trunk)
    try std.testing.expectEqualStrings("index", nav[2].object.get("id").?.string);
    try std.testing.expectEqual(@as(usize, 1), nav[2].object.get("breadcrumb").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 2), nav[2].object.get("breadcrumb").?.array.items[0].integer);
    try std.testing.expectEqual(@as(usize, 0), nav[2].object.get("children").?.array.items.len);

    // Root key order: schemaVersion, frozen, nodes, edges, reverseIndex, nav
    const k_schema = std.mem.indexOf(u8, graph_bytes, "\"schemaVersion\"").?;
    const k_frozen = std.mem.indexOf(u8, graph_bytes, "\"frozen\"").?;
    const k_nodes = std.mem.indexOf(u8, graph_bytes, "\"nodes\"").?;
    const k_edges = std.mem.indexOf(u8, graph_bytes, "\"edges\"").?;
    const k_reverse = std.mem.indexOf(u8, graph_bytes, "\"reverseIndex\"").?;
    const k_nav = std.mem.indexOf(u8, graph_bytes, "\"nav\"").?;
    try std.testing.expect(k_schema < k_frozen and k_frozen < k_nodes and k_nodes < k_edges and k_edges < k_reverse and k_reverse < k_nav);

    // No absolute paths in outputs.
    try std.testing.expect(std.mem.indexOf(u8, man_bytes, "/Users/") == null);
    try std.testing.expect(std.mem.indexOf(u8, man_bytes, "/tmp/") == null);
    try std.testing.expect(std.mem.indexOf(u8, graph_bytes, "/Users/") == null);
    try std.testing.expect(std.mem.indexOf(u8, graph_bytes, ".boris-stage") == null);
}

test "Textile mode preserves graph identity and fails closed" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var valid = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/textile-compatibility/content",
        .quiet = true,
        .input_format = .textile,
    });
    defer valid.deinit();
    try std.testing.expect(valid.ok);
    try std.testing.expect(valid.graph_frozen);
    try std.testing.expectEqual(@as(usize, 2), valid.pages.items.len);
    try std.testing.expectEqualStrings("guides/intro", valid.pages.items[0].id);
    try std.testing.expectEqualStrings("index", valid.pages.items[0].parent.?);
    try std.testing.expectEqualStrings("guides/intro.textile", valid.pages.items[0].source_path);
    try std.testing.expectEqualStrings("index", valid.pages.items[1].id);

    var malformed = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/textile-compatibility/invalid/content",
        .quiet = true,
        .input_format = .textile,
    });
    defer malformed.deinit();
    try std.testing.expect(!malformed.ok);
    try std.testing.expect(!malformed.graph_frozen);
    var saw_textile = false;
    var saw_table_declaration = false;
    for (malformed.diagnostics.items) |d| if (d.code == .ETEXTILE) {
        saw_textile = true;
        if (std.mem.eql(u8, d.source_path, "table.textile")) {
            saw_table_declaration = true;
            try std.testing.expectEqual(@as(u32, 4), d.line.?);
            try std.testing.expectEqual(@as(u32, 1), d.column.?);
        }
    };
    try std.testing.expect(saw_textile);
    try std.testing.expect(saw_table_declaration);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "textile-table-reject");
    defer gpa.free(out);
    var rejected = try run(io, gpa, .{
        .content_root = "docs/contracts/fixtures/textile-compatibility/invalid/content",
        .out_dir = out,
        .quiet = true,
        .input_format = .textile,
    });
    defer rejected.deinit();
    try std.testing.expect(!rejected.ok);
    try std.testing.expect(!rejected.graph_frozen);
    try std.testing.expect(!rejected.published_graph_ir);
    try std.testing.expect(!fileExists(io, out, "manifest.json"));
    try std.testing.expect(!fileExists(io, out, "graph.json"));
    try std.testing.expect(fileExists(io, out, "build-report.json"));

    var mixed = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/textile-compatibility/mixed/content",
        .quiet = true,
        .input_format = .textile,
    });
    defer mixed.deinit();
    try std.testing.expect(!mixed.ok);
    try std.testing.expectEqual(diag.Code.ETEXTILE, mixed.diagnostics.items[0].code);
}

test "Cooklang mode extracts recipes, links them, and fails closed" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var valid = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/cooklang-compatibility/content",
        .quiet = true,
        .input_format = .cook,
    });
    defer valid.deinit();
    try std.testing.expect(valid.ok);
    try std.testing.expect(valid.graph_frozen);
    try std.testing.expectEqual(@as(usize, 3), valid.pages.items.len);

    // Nodes are id-sorted after freeze: carbonara, index, sauces/pepper-oil.
    const carbonara = valid.pages.items[0];
    try std.testing.expectEqualStrings("carbonara", carbonara.id);
    try std.testing.expectEqualStrings("carbonara.cook", carbonara.source_path);
    try std.testing.expectEqual(@as(u32, 2), carbonara.servings.?.count);

    // The structured recipe is the point of the format; prose alone would make
    // an ingredient unqueryable.
    try std.testing.expectEqual(@as(usize, 7), carbonara.recipe.ingredients.len);
    try std.testing.expectEqualStrings("spaghetti", carbonara.recipe.ingredients[0].name);
    try std.testing.expectEqualStrings("400", carbonara.recipe.ingredients[0].quantity.amount);
    try std.testing.expectEqualStrings("g", carbonara.recipe.ingredients[0].quantity.unit);
    try std.testing.expectEqualStrings("cut into strips", carbonara.recipe.ingredients[4].preparation);
    try std.testing.expectEqual(@as(usize, 3), carbonara.recipe.cookware.len);
    try std.testing.expectEqualStrings("large pot", carbonara.recipe.cookware[0].name);
    try std.testing.expectEqual(@as(usize, 2), carbonara.recipe.timers.len);
    try std.testing.expectEqualStrings("pasta", carbonara.recipe.timers[1].name);

    // A Markdown page in the same tree has no recipe, and says so.
    try std.testing.expectEqualStrings("index", valid.pages.items[1].id);
    try std.testing.expect(valid.pages.items[1].recipe.isEmpty());

    // `@./sauces/pepper-oil` must be a validated graph edge, not dead prose:
    // that is what makes a recipe reference break the build when it rots.
    const last = valid.pages.items[2];
    try std.testing.expectEqualStrings("sauces/pepper-oil", last.id);
    try std.testing.expectEqualStrings("sauces/pepper-oil", carbonara.recipe.ingredients[6].recipe_ref);
    var saw_reference_edge = false;
    for (valid.edges.items) |e| {
        if (std.mem.eql(u8, e.kind, "reference") and
            std.mem.eql(u8, e.from.value, "carbonara") and
            std.mem.eql(u8, e.to.value, "sauces/pepper-oil")) saw_reference_edge = true;
    }
    try std.testing.expect(saw_reference_edge);

    // A recipe corpus publishes IR 0.4; a corpus without one is untouched.
    const graph_bytes = try renderGraph(gpa, &valid);
    defer gpa.free(graph_bytes);
    try std.testing.expect(std.mem.indexOf(u8, graph_bytes, "\"schemaVersion\": \"0.4.0\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, graph_bytes, "\"recipeRef\": \"sauces/pepper-oil\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, graph_bytes, "\"recipe\": null") != null);

    var malformed = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/cooklang-compatibility/invalid/content",
        .quiet = true,
        .input_format = .cook,
    });
    defer malformed.deinit();
    try std.testing.expect(!malformed.ok);
    try std.testing.expect(!malformed.graph_frozen);
    var saw_cooklang = false;
    for (malformed.diagnostics.items) |d| if (d.code == .ECOOKLANG) {
        saw_cooklang = true;
    };
    try std.testing.expect(saw_cooklang);

    // A mixed tree is refused, and the diagnostic names Cooklang rather than
    // sending the author looking for Textile files that do not exist.
    var mixed = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/cooklang-compatibility/mixed/content",
        .quiet = true,
        .input_format = .cook,
    });
    defer mixed.deinit();
    try std.testing.expect(!mixed.ok);
    try std.testing.expectEqual(diag.Code.ECOOKLANG, mixed.diagnostics.items[0].code);

    // Default (Markdown) mode over a .cook-only tree must blame Cooklang and
    // name --cooklang — not send the author hunting for Textile files (#744).
    var unflagged_cook = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/cooklang-compatibility/content",
        .quiet = true,
    });
    defer unflagged_cook.deinit();
    try std.testing.expect(!unflagged_cook.ok);
    try std.testing.expectEqual(diag.Code.ECOOKLANG, unflagged_cook.diagnostics.items[0].code);
    try std.testing.expect(std.mem.indexOf(
        u8,
        unflagged_cook.diagnostics.items[0].remediation,
        "--cooklang",
    ) != null);
}

test "a corpus without recipes keeps its existing IR version" {
    // The conditional bump is the whole reason adding Cooklang is not a
    // breaking IR change; a regression here reshapes every consumer's graph.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var result = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/textile-compatibility/content",
        .quiet = true,
        .input_format = .textile,
    });
    defer result.deinit();
    try std.testing.expect(result.ok);
    const graph_bytes = try renderGraph(gpa, &result);
    defer gpa.free(graph_bytes);
    try std.testing.expect(std.mem.indexOf(u8, graph_bytes, "\"schemaVersion\": \"0.2.0\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, graph_bytes, "\"recipe\"") == null);
}

test "F8 graph-native fixture matches full graph golden" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "graph-native");
    defer gpa.free(out);

    var result = try run(io, gpa, .{
        .content_root = "docs/contracts/fixtures/graph-native-dependencies/content",
        .out_dir = out,
        .quiet = true,
    });
    defer result.deinit();
    try std.testing.expect(result.ok and result.graph_frozen);
    try std.testing.expectEqual(@as(usize, 5), result.edges.items.len);
    try std.testing.expectEqual(@as(usize, 4), result.reverse_index.items.len);

    const actual = try readOutFile(io, gpa, out, "graph.json");
    defer gpa.free(actual);
    const expected = try readFileAlloc(
        io,
        Io.Dir.cwd(),
        "docs/contracts/fixtures/graph-native-dependencies/expected/graph.json",
        gpa,
    );
    defer gpa.free(expected);
    try std.testing.expectEqualStrings(expected, actual);

    // Keep the reverse-index projection pinned independently of the surrounding
    // graph golden so an implementation-only reordering cannot hide here.
    const reverse_key = "\"reverseIndex\": ";
    const actual_reverse_start = (std.mem.indexOf(u8, actual, reverse_key) orelse return error.MissingReverseIndex) + reverse_key.len;
    const expected_reverse_start = (std.mem.indexOf(u8, expected, reverse_key) orelse return error.MissingReverseIndex) + reverse_key.len;
    const reverse_end_marker = ",\n  \"nav\":";
    const actual_reverse_end = std.mem.indexOfPos(u8, actual, actual_reverse_start, reverse_end_marker) orelse return error.MissingReverseIndex;
    const expected_reverse_end = std.mem.indexOfPos(u8, expected, expected_reverse_start, reverse_end_marker) orelse return error.MissingReverseIndex;
    try std.testing.expectEqualSlices(
        u8,
        expected[expected_reverse_start..expected_reverse_end],
        actual[actual_reverse_start..actual_reverse_end],
    );
}

test "incremental dependency index records ordinary Markdown links separately" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const content = try outRel(gpa, &tmp, "content");
    defer gpa.free(content);
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, content);
    var dir = try cwd.openDir(io, content, .{});
    defer dir.close(io);
    try dir.createDirPath(io, "includes");
    try dir.writeFile(io, .{ .sub_path = "includes/start.md", .data = "[fragment](other.md)\n\n~~~\n" });
    try dir.writeFile(io, .{ .sub_path = "index.md", .data = "{{include includes/start.md}}[literal](other.md)\n~~~\n[Guide](guide.md)\n" });
    try dir.writeFile(io, .{ .sub_path = "guide.md", .data = "# Guide\n" });
    try dir.writeFile(io, .{ .sub_path = "other.md", .data = "# Other\n" });

    var index = dependency.DependencyIndex.init(gpa);
    defer index.deinit();
    const nodes = [_]graph_mod.Node{
        .{ .id = "guide", .source_path = "guide.md" },
        .{ .id = "index", .source_path = "index.md" },
        .{ .id = "other", .source_path = "other.md" },
    };
    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    var materials: std.ArrayList([]const u8) = .empty;
    defer materials.deinit(gpa);
    try populateDependencyIndexWithOptions(io, gpa, retain_arena.allocator(), content, &nodes, &index, .{ .html_link_materials = &materials });
    try std.testing.expect(std.mem.indexOf(u8, materials.items[1], "guide.md") != null);
    try std.testing.expect(std.mem.indexOf(u8, materials.items[1], "other.md") == null);
    const deps = index.forward.get("index") orelse return error.TestUnexpectedResult;
    var found = false;
    for (deps.items) |dep| {
        if (dep.kind != .html_link) continue;
        try std.testing.expectEqualStrings("guide", dep.path);
        found = true;
    }
    try std.testing.expect(found);
}

test "include and wiki failures prevent dependency graph freeze and publication" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const content = try outRel(gpa, &tmp, "content");
    defer gpa.free(content);
    const out = try outRel(gpa, &tmp, "out");
    defer gpa.free(out);

    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, content);
    var dir = try cwd.openDir(io, content, .{});
    defer dir.close(io);
    try dir.writeFile(io, .{
        .sub_path = "index.md",
        .data = "{{include includes/missing.md}}\nSee [[missing/page]].\n",
    });

    var result = try run(io, gpa, .{
        .content_root = content,
        .out_dir = out,
        .quiet = true,
    });
    defer result.deinit();
    try std.testing.expect(!result.ok);
    try std.testing.expect(!result.graph_frozen);
    try std.testing.expect(!result.published_graph_ir);
    try expectCode(&result, .EINCLUDEMISSING);
    try expectCode(&result, .EREFERENCEMISSING);
    try std.testing.expect(!fileExists(io, out, "manifest.json"));
    try std.testing.expect(!fileExists(io, out, "graph.json"));
    try std.testing.expect(fileExists(io, out, "build-report.json"));
}

test "Feature 9 IR: wiki fragment still emits page reference edge only" {
    // IR does not validate heading membership (no renderer); fragment syntax must not
    // break edge projection and must not invent a new edge kind.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const content = try outRel(gpa, &tmp, "content");
    defer gpa.free(content);
    const out = try outRel(gpa, &tmp, "out");
    defer gpa.free(out);

    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, content);
    {
        const guides_rel = try std.fmt.allocPrint(gpa, "{s}/guides", .{content});
        defer gpa.free(guides_rel);
        try cwd.createDirPath(io, guides_rel);
    }
    var dir = try cwd.openDir(io, content, .{});
    defer dir.close(io);
    try dir.writeFile(io, .{
        .sub_path = "index.md",
        .data =
        \\---
        \\title: Home
        \\---
        \\
        \\# Home
        \\
        \\See [[x(y#sec|section]] and [[x(y]].
        \\
        ,
    });
    try dir.writeFile(io, .{
        .sub_path = "guides/t.md",
        .data =
        \\---
        \\id: x(y
        \\title: T
        \\parent: index
        \\---
        \\
        \\# T
        \\
        \\## Sec
        \\
        ,
    });

    var result = try run(io, gpa, .{
        .content_root = content,
        .out_dir = out,
        .quiet = true,
    });
    defer result.deinit();
    try std.testing.expect(result.ok);
    try std.testing.expect(result.published_graph_ir);

    // Exactly one reference edge page:index → page:x(y (fragment ignored for identity).
    var ref_count: usize = 0;
    for (result.edges.items) |e| {
        if (!std.mem.eql(u8, e.kind, "reference")) continue;
        ref_count += 1;
        try std.testing.expect(e.from.type == .page);
        try std.testing.expectEqualStrings("index", e.from.value);
        try std.testing.expect(e.to.type == .page);
        try std.testing.expectEqualStrings("x(y", e.to.value);
    }
    try std.testing.expectEqual(@as(usize, 1), ref_count);
}

test "wiki-link target index: dense complete digraph resolves deterministically" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const content = try outRel(gpa, &tmp, "content");
    defer gpa.free(content);
    const out_a = try outRel(gpa, &tmp, "out-a");
    defer gpa.free(out_a);
    const out_b = try outRel(gpa, &tmp, "out-b");
    defer gpa.free(out_b);

    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, content);
    var dir = try cwd.openDir(io, content, .{});
    defer dir.close(io);

    const page_count: usize = 24;
    for (0..page_count) |i| {
        var id_buf: [32]u8 = undefined;
        const id = try std.fmt.bufPrint(&id_buf, "page-{d:0>3}", .{i});
        var path_buf: [64]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buf, "page-{d:0>3}.md", .{i});

        var body: std.ArrayList(u8) = .empty;
        defer body.deinit(gpa);
        try body.appendSlice(gpa, "---\nid: ");
        try body.appendSlice(gpa, id);
        try body.appendSlice(gpa, "\ntitle: Page ");
        try body.appendSlice(gpa, id);
        try body.appendSlice(gpa, "\n---\n\n# Page\n\n");
        var target_buf: [32]u8 = undefined;
        for (0..page_count) |j| {
            if (i == j) continue;
            const target = try std.fmt.bufPrint(&target_buf, "page-{d:0>3}", .{j});
            try body.appendSlice(gpa, "- [[");
            try body.appendSlice(gpa, target);
            try body.appendSlice(gpa, "]]\n");
        }
        try dir.writeFile(io, .{ .sub_path = path, .data = body.items });
    }

    var ra = try run(io, gpa, .{
        .content_root = content,
        .out_dir = out_a,
        .quiet = true,
    });
    defer ra.deinit();
    var rb = try run(io, gpa, .{
        .content_root = content,
        .out_dir = out_b,
        .quiet = true,
    });
    defer rb.deinit();

    try std.testing.expect(ra.ok and rb.ok);
    try std.testing.expect(ra.graph_frozen and ra.published_graph_ir);
    for (ra.diagnostics.items) |d| {
        try std.testing.expect(d.code != .EREFERENCEMISSING);
    }

    var ref_edges: usize = 0;
    for (ra.edges.items) |e| {
        if (std.mem.eql(u8, e.kind, "reference")) ref_edges += 1;
    }
    try std.testing.expectEqual(page_count * (page_count - 1), ref_edges);
    try std.testing.expectEqual(page_count, ra.reverse_index.items.len);

    const graph_a = try readOutFile(io, gpa, out_a, "graph.json");
    defer gpa.free(graph_a);
    const graph_b = try readOutFile(io, gpa, out_b, "graph.json");
    defer gpa.free(graph_b);
    try std.testing.expectEqualStrings(graph_a, graph_b);
}

test "wiki-link target index: missing targets preserve diagnostic order and hints" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const files = [_]source_provider.File{
        .{
            .path = "guides/intro.md",
            .bytes = "---\ntitle: Intro\n---\n\n# Intro\n",
        },
        .{
            .path = "a.md",
            .bytes = "---\ntitle: A\n---\nSee [[guides/intro]] and [[no-such-page]].\nAlso [[guides/intr]].\n",
        },
        .{
            .path = "b.md",
            .bytes = "---\ntitle: B\n---\n{{include includes/frag.md}}\nBroken [[guides/intrx]] then [[guides/intry]].\n",
        },
        .{
            .path = "includes/frag.md",
            .bytes = "Include ref [[guides/intrz]].\n",
        },
    };
    var mem = try source_provider.Memory.init(gpa, &files, .markdown);
    defer mem.deinit();

    var result = try compile(io, gpa, .{
        .content_root = "memory://missing-wiki",
        .quiet = true,
        .sources = .{ .memory = &mem },
    });
    defer result.deinit();

    try std.testing.expect(!result.ok);
    try std.testing.expect(!result.graph_frozen);
    try std.testing.expectEqual(@as(usize, 5), result.diagnostics.items.len);

    const Expected = struct {
        path: []const u8,
        line: u32,
        column: u32,
        id: []const u8,
        expect_hint: bool,
    };
    const expected = [_]Expected{
        .{ .path = "a.md", .line = 4, .column = 26, .id = "no-such-page", .expect_hint = false },
        .{ .path = "a.md", .line = 5, .column = 6, .id = "guides/intr", .expect_hint = true },
        .{ .path = "b.md", .line = 5, .column = 8, .id = "guides/intrx", .expect_hint = true },
        .{ .path = "b.md", .line = 5, .column = 30, .id = "guides/intry", .expect_hint = true },
        .{ .path = "includes/frag.md", .line = 1, .column = 13, .id = "guides/intrz", .expect_hint = true },
    };

    for (expected, result.diagnostics.items) |exp, got| {
        try std.testing.expectEqual(diag.Code.EREFERENCEMISSING, got.code);
        try std.testing.expectEqualStrings(exp.path, got.source_path);
        try std.testing.expectEqual(exp.line, got.line.?);
        try std.testing.expectEqual(exp.column, got.column.?);
        try std.testing.expectEqualStrings(exp.id, got.id);
        const has_hint = std.mem.indexOf(u8, got.message, "(did you mean \"guides/intro\"?)") != null;
        try std.testing.expectEqual(exp.expect_hint, has_hint);
    }
}

test "wiki-link target index: duplicate ids preserve first-wins membership and diagnostic order" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const first_id = try gpa.dupe(u8, "shared");
    defer gpa.free(first_id);
    const second_id = try gpa.dupe(u8, "shared");
    defer gpa.free(second_id);

    const dup_nodes = [_]PageEntry{
        .{ .id = first_id, .source_path = "a.md" },
        .{ .id = second_id, .source_path = "b.md" },
        .{ .id = "index", .source_path = "index.md" },
    };

    var page_index = try PageIndex.build(gpa, &dup_nodes);
    defer page_index.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), page_index.map.count());
    try std.testing.expect(page_index.contains("shared"));
    try std.testing.expect(page_index.contains("index"));
    try std.testing.expect(!page_index.contains("missing"));
    try std.testing.expectEqual(first_id.ptr, page_index.map.getKey("shared").?.ptr);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const content = try outRel(gpa, &tmp, "dup-dep-content");
    defer gpa.free(content);
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, content);
    var dir = try cwd.openDir(io, content, .{});
    defer dir.close(io);
    try dir.writeFile(io, .{ .sub_path = "a.md", .data = "# A\n" });
    try dir.writeFile(io, .{ .sub_path = "b.md", .data = "# B\n" });
    try dir.writeFile(io, .{ .sub_path = "index.md", .data = "See [[shared]] and [[shared]].\n" });

    var dep_index = dependency.DependencyIndex.init(gpa);
    defer dep_index.deinit();
    var retain_arena = std.heap.ArenaAllocator.init(gpa);
    defer retain_arena.deinit();
    try populateDependencyIndex(io, gpa, retain_arena.allocator(), content, &dup_nodes, true, &dep_index, null);

    const deps = dep_index.forward.get("index") orelse return error.TestUnexpectedResult;
    var ref_to_shared: usize = 0;
    for (deps.items) |dep| {
        if (dep.kind == .reference and std.mem.eql(u8, dep.path, "shared")) ref_to_shared += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), ref_to_shared);

    try dir.writeFile(io, .{ .sub_path = "index.md", .data = "See [[sharex]] and [[shared]] and [[sharez]].\n" });
    const prev_suppressed = diag.text_suppressed.swap(true, .acq_rel);
    defer _ = diag.text_suppressed.swap(prev_suppressed, .acq_rel);
    var collector = diag.Collector.init(gpa, io);
    defer collector.deinit();
    var err_index = dependency.DependencyIndex.init(gpa);
    defer err_index.deinit();
    try std.testing.expectError(
        error.ReferenceFailed,
        populateDependencyIndex(io, gpa, retain_arena.allocator(), content, &dup_nodes, true, &err_index, &collector),
    );
    try std.testing.expectEqual(@as(usize, 2), collector.list.items.len);
    try std.testing.expectEqualStrings("sharex", collector.list.items[0].id);
    try std.testing.expectEqual(@as(u32, 5), collector.list.items[0].column.?);
    try std.testing.expect(std.mem.indexOf(u8, collector.list.items[0].message, "(did you mean \"shared\"?)") != null);
    try std.testing.expectEqualStrings("sharez", collector.list.items[1].id);
    try std.testing.expectEqual(@as(u32, 35), collector.list.items[1].column.?);
    try std.testing.expect(std.mem.indexOf(u8, collector.list.items[1].message, "(did you mean \"shared\"?)") != null);

    const files = [_]source_provider.File{
        .{ .path = "alpha.md", .bytes = "---\nid: shared\ntitle: Alpha\n---\n# Alpha\n" },
        .{ .path = "beta.md", .bytes = "---\nid: shared\ntitle: Beta\n---\n# Beta\n" },
        .{ .path = "index.md", .bytes = "---\ntitle: Home\n---\nSee [[shared]].\n" },
    };
    var mem = try source_provider.Memory.init(gpa, &files, .markdown);
    defer mem.deinit();
    var compiled = try compile(io, gpa, .{
        .content_root = "memory://dup-wiki",
        .quiet = true,
        .sources = .{ .memory = &mem },
    });
    defer compiled.deinit();
    try std.testing.expect(!compiled.ok);
    try std.testing.expect(!compiled.graph_frozen);
    try std.testing.expectEqual(@as(usize, 1), compiled.diagnostics.items.len);
    try std.testing.expectEqual(diag.Code.EDUPLICATEID, compiled.diagnostics.items[0].code);
    try std.testing.expectEqualStrings("beta.md", compiled.diagnostics.items[0].source_path);
    try std.testing.expect(std.mem.indexOf(u8, compiled.diagnostics.items[0].message, "alpha.md") != null);
}

test "duplicate id fails and does not publish graph-dependent IR" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "dup-out");
    defer gpa.free(out);

    // Seed a prior "successful" artifact set that must be cleared on failure.
    try Io.Dir.cwd().createDirPath(io, out);
    {
        var d = try Io.Dir.cwd().openDir(io, out, .{});
        defer d.close(io);
        try d.writeFile(io, .{ .sub_path = "manifest.json", .data = "{\"stale\":true}\n" });
        try d.writeFile(io, .{ .sub_path = "graph.json", .data = "{\"frozen\":true}\n" });
    }

    var result = try run(io, gpa, .{
        .content_root = "docs/contracts/fixtures/duplicate-ids/content",
        .out_dir = out,
        .quiet = true,
    });
    defer result.deinit();

    try std.testing.expect(!result.ok);
    try std.testing.expect(!result.graph_frozen);
    try std.testing.expect(!result.published_graph_ir);
    try expectCode(&result, .EDUPLICATEID);

    try std.testing.expect(!fileExists(io, out, "manifest.json"));
    try std.testing.expect(!fileExists(io, out, "graph.json"));
    try std.testing.expect(fileExists(io, out, "build-report.json"));

    const report = try readOutFile(io, gpa, out, "build-report.json");
    defer gpa.free(report);
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, report, .{});
    defer parsed.deinit();
    try std.testing.expect(!parsed.value.object.get("ok").?.bool);
}

test "invalid graph fixtures emit stable categories" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const Case = struct {
        root: []const u8,
        code: diag.Code,
    };
    const dir_cases = [_]Case{
        .{ .root = "docs/contracts/fixtures/missing-parent/content", .code = .EPARENTMISSING },
        .{ .root = "docs/contracts/fixtures/self-parent/content", .code = .EPARENTSELF },
        .{ .root = "docs/contracts/fixtures/cycles/content", .code = .EPARENTCYCLE },
        .{ .root = "docs/contracts/fixtures/longer-cycle/content", .code = .EPARENTCYCLE },
        .{ .root = "docs/contracts/fixtures/case-id-collision/content", .code = .EINVALIDPATH },
        .{ .root = "docs/contracts/fixtures/unicode-id-collision/content", .code = .EINVALIDPATH },
        .{ .root = "fixtures/content/invalid/duplicate-id", .code = .EDUPLICATEID },
        .{ .root = "fixtures/content/invalid/cycle", .code = .EPARENTCYCLE },
    };

    for (dir_cases, 0..) |c, i| {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/inv-{d}", .{ tmp.sub_path, i });
        defer gpa.free(out);

        var result = try run(io, gpa, .{
            .content_root = c.root,
            .out_dir = out,
            .quiet = true,
        });
        defer result.deinit();

        try std.testing.expect(!result.ok);
        try std.testing.expect(!result.published_graph_ir);
        try expectCode(&result, c.code);
        try std.testing.expect(!fileExists(io, out, "manifest.json"));
        try std.testing.expect(!fileExists(io, out, "graph.json"));
    }
}

test "determinism: two builds produce byte-identical IR" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out_a = try outRel(gpa, &tmp, "det-a");
    defer gpa.free(out_a);
    const out_b = try outRel(gpa, &tmp, "det-b");
    defer gpa.free(out_b);

    // Same content_root string; distinct out dirs.
    const content = "docs/contracts/fixtures/valid/content";

    var ra = try run(io, gpa, .{ .content_root = content, .out_dir = out_a, .quiet = true });
    defer ra.deinit();
    var rb = try run(io, gpa, .{ .content_root = content, .out_dir = out_b, .quiet = true });
    defer rb.deinit();

    try std.testing.expect(ra.ok and rb.ok);

    const names = [_][]const u8{ "manifest.json", "graph.json" };
    for (names) |name| {
        const a = try readOutFile(io, gpa, out_a, name);
        defer gpa.free(a);
        const b = try readOutFile(io, gpa, out_b, name);
        defer gpa.free(b);
        try std.testing.expectEqualStrings(a, b);
    }

    // build-report differs only in outDir when paths differ — compare with same outDir via renderer.
    const rep_a = try renderBuildReport(gpa, &ra);
    defer gpa.free(rep_a);
    // Force same outDir for comparison of non-path identity: re-render rb with swapped out.
    const saved = rb.out_dir;
    rb.out_dir = ra.out_dir;
    const rep_b = try renderBuildReport(gpa, &rb);
    rb.out_dir = saved;
    defer gpa.free(rep_b);
    try std.testing.expectEqualStrings(rep_a, rep_b);
}

test "render twice is byte-identical (no ambient entropy)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "render-twice");
    defer gpa.free(out);

    var result = try run(io, gpa, .{
        .content_root = "docs/contracts/fixtures/valid/content",
        .out_dir = out,
        .quiet = true,
    });
    defer result.deinit();
    try std.testing.expect(result.ok);

    const g1 = try renderGraph(gpa, &result);
    defer gpa.free(g1);
    const g2 = try renderGraph(gpa, &result);
    defer gpa.free(g2);
    try std.testing.expectEqualStrings(g1, g2);

    const m1 = try renderManifest(gpa, &result);
    defer gpa.free(m1);
    const m2 = try renderManifest(gpa, &result);
    defer gpa.free(m2);
    try std.testing.expectEqualStrings(m1, m2);
}

test "fixtures/content/valid builds and orders by id" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "fix-valid");
    defer gpa.free(out);

    var result = try run(io, gpa, .{
        .content_root = "fixtures/content/valid",
        .out_dir = out,
        .quiet = true,
    });
    defer result.deinit();
    try std.testing.expect(result.ok);
    // empty-no-fm, four-level hierarchy, nested/deep/page, satellite-child,
    // trunk-root (id home)
    try std.testing.expectEqual(@as(usize, 8), result.pages.items.len);
    // Sorted by id: empty-no-fm, hierarchy great-grandchild/leaf/mid/trunk,
    // home, nested/deep/page, satellite-child.
    try std.testing.expectEqualStrings("empty-no-fm", result.pages.items[0].id);
    try std.testing.expectEqualStrings("hierarchy-great-grandchild", result.pages.items[1].id);
    try std.testing.expect(result.pages.items[1].role == .satellite);
    try std.testing.expectEqualStrings("hierarchy-leaf", result.pages.items[2].id);
    try std.testing.expect(result.pages.items[2].role == .satellite);
    try std.testing.expectEqualStrings("hierarchy-mid", result.pages.items[3].id);
    try std.testing.expect(result.pages.items[3].role == .satellite);
    try std.testing.expectEqualStrings("hierarchy-trunk", result.pages.items[4].id);
    try std.testing.expect(result.pages.items[4].role == .trunk);
    try std.testing.expectEqualStrings("home", result.pages.items[5].id);
    try std.testing.expectEqualStrings("nested/deep/page", result.pages.items[6].id);
    try std.testing.expectEqualStrings("satellite-child", result.pages.items[7].id);
    try std.testing.expect(result.pages.items[7].role == .satellite);

    // Every parent_index is the immediate parent after the id-sorted freeze.
    try std.testing.expectEqualStrings("hierarchy-leaf", result.pages.items[1].parent.?);
    try std.testing.expectEqualStrings("hierarchy-mid", result.pages.items[2].parent.?);
    try std.testing.expectEqualStrings("hierarchy-trunk", result.pages.items[3].parent.?);
    try std.testing.expectEqual(@as(u32, 2), result.pages.items[1].parent_index.?);
    try std.testing.expectEqual(@as(u32, 3), result.pages.items[2].parent_index.?);
    try std.testing.expectEqual(@as(u32, 4), result.pages.items[3].parent_index.?);

    const expected_parent_edges = [_]struct { from: []const u8, to: []const u8 }{
        .{ .from = "hierarchy-great-grandchild", .to = "hierarchy-leaf" },
        .{ .from = "hierarchy-leaf", .to = "hierarchy-mid" },
        .{ .from = "hierarchy-mid", .to = "hierarchy-trunk" },
    };
    for (expected_parent_edges) |expected| {
        var found = false;
        for (result.edges.items) |edge| {
            if (std.mem.eql(u8, edge.kind, "parent") and
                std.mem.eql(u8, edge.from.value, expected.from) and
                std.mem.eql(u8, edge.to.value, expected.to))
            {
                found = true;
                break;
            }
        }
        try std.testing.expect(found);
    }
}

test "promoted metadata survives source buffer free (via PageDb unit + pipeline)" {
    // Covered primarily by page.zig PageDb.promote test; pipeline re-uses promote.
    // Here: run valid content and assert title strings are still readable after run.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "promote-live");
    defer gpa.free(out);

    var result = try run(io, gpa, .{
        .content_root = "docs/contracts/fixtures/valid/content",
        .out_dir = out,
        .quiet = true,
    });
    defer result.deinit();
    try std.testing.expect(result.ok);
    try std.testing.expectEqualStrings("Introduction", result.pages.items[0].title.?);
    try std.testing.expectEqualStrings("Intro Tips", result.pages.items[1].title.?);
    try std.testing.expectEqualStrings("Home", result.pages.items[2].title.?);
}

test "parser error fixtures map to EFRONTMATTER / EINVALIDPATH" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const cases = [_]struct { root: []const u8, code: diag.Code }{
        .{ .root = "docs/contracts/fixtures/invalid-status/content", .code = .EFRONTMATTER },
        .{ .root = "docs/contracts/fixtures/invalid-tags/content", .code = .EFRONTMATTER },
        .{ .root = "docs/contracts/fixtures/invalid-tags-trailing-comma/content", .code = .EFRONTMATTER },
        .{ .root = "docs/contracts/fixtures/invalid-id/content", .code = .EINVALIDPATH },
        .{ .root = "docs/contracts/fixtures/unsupported-syntax/content", .code = .EFRONTMATTER },
        .{ .root = "docs/contracts/fixtures/duplicate-key/content", .code = .EFRONTMATTER },
        .{ .root = "docs/contracts/fixtures/malformed-frontmatter/content", .code = .EFRONTMATTER },
    };

    for (cases, 0..) |c, i| {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/parse-{d}", .{ tmp.sub_path, i });
        defer gpa.free(out);
        var result = try run(io, gpa, .{ .content_root = c.root, .out_dir = out, .quiet = true });
        defer result.deinit();
        try std.testing.expect(!result.ok);
        try expectCode(&result, c.code);
        try std.testing.expect(!result.published_graph_ir);
    }
}

test "missing content root is EIO and does not publish graph IR" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "noroot");
    defer gpa.free(out);

    var result = try run(io, gpa, .{
        .content_root = "docs/contracts/fixtures/__no_such_root__",
        .out_dir = out,
        .quiet = true,
    });
    defer result.deinit();
    try std.testing.expect(!result.ok);
    try std.testing.expect(result.failure == .io);
    try expectCode(&result, .EIO);
    try std.testing.expect(!fileExists(io, out, "manifest.json"));
    try std.testing.expect(!fileExists(io, out, "graph.json"));
}

test "per-file read failure remains EIO with I/O failure classification" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDir(io, "content", .default_dir);
    var content = try tmp.dir.openDir(io, "content", .{ .iterate = true });
    defer content.close(io);
    try content.writeFile(io, .{ .sub_path = "unreadable.md", .data = "# unreadable\n" });
    try content.setFilePermissions(io, "unreadable.md", @fromBackingInt(@intCast(0)), .{});
    defer content.setFilePermissions(io, "unreadable.md", .default_file, .{}) catch {};

    // Privileged test processes may still read mode-000 files; in that
    // environment this filesystem regression cannot be exercised reliably.
    if (content.openFile(io, "unreadable.md", .{})) |file| {
        file.close(io);
        return error.SkipZigTest;
    } else |_| {}

    const root = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/content", .{tmp.sub_path});
    defer gpa.free(root);
    var result = try compile(io, gpa, .{ .content_root = root, .quiet = true });
    defer result.deinit();

    try std.testing.expect(!result.ok);
    try std.testing.expectEqual(FailureKind.io, result.failure);
    try expectCode(&result, .EIO);
}

test "golden expected IR shape for valid fixture" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "golden");
    defer gpa.free(out);

    var result = try run(io, gpa, .{
        .content_root = "docs/contracts/fixtures/valid/content",
        .out_dir = out,
        .quiet = true,
    });
    defer result.deinit();
    try std.testing.expect(result.ok);

    const man = try renderManifest(gpa, &result);
    defer gpa.free(man);
    // Field presence / order markers (stable key order).
    const man_keys = [_][]const u8{
        "\"schemaVersion\"", "\"compiler\"", "\"contentRoot\"", "\"pageCount\"", "\"pages\"",
    };
    var pos: usize = 0;
    for (man_keys) |k| {
        const found = std.mem.indexOfPos(u8, man, pos, k) orelse return error.MissingKey;
        pos = found + k.len;
    }

    const graph = try renderGraph(gpa, &result);
    defer gpa.free(graph);
    try std.testing.expect(std.mem.indexOf(u8, graph, "\"frozen\": true") != null);
    try std.testing.expect(std.mem.indexOf(u8, graph, "\"bodyOffset\": 67") != null);
    try std.testing.expect(std.mem.indexOf(u8, graph, "\"bodyOffset\": 81") != null);
    try std.testing.expect(std.mem.indexOf(u8, graph, "\"bodyOffset\": 51") != null);
    try std.testing.expect(std.mem.indexOf(u8, graph, "\"tags\": [\"guide\", \"intro\"]") != null);
}

test "compile with a --timings recorder records core phases and counters" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "timings-out");
    defer gpa.free(out);

    var recorder = timings.Recorder.init(io);
    var result = try run(io, gpa, .{
        .content_root = "docs/contracts/fixtures/valid/content",
        .out_dir = out,
        .quiet = true,
        .timings = &recorder,
    });
    defer result.deinit();
    try std.testing.expect(result.ok);

    // Core compiler phases ran on the IR path; HTML-only phases did not.
    try std.testing.expect(recorder.phase_ns[@backingInt(timings.Phase.scan)] > 0);
    try std.testing.expect(recorder.phase_ns[@backingInt(timings.Phase.parse)] > 0);
    try std.testing.expect(recorder.phase_ns[@backingInt(timings.Phase.graph_validate)] > 0);
    try std.testing.expect(recorder.phase_ns[@backingInt(timings.Phase.dependency_resolve)] > 0);
    try std.testing.expect(recorder.phase_ns[@backingInt(timings.Phase.render)] == 0);
    try std.testing.expectEqual(@as(u64, 3), recorder.counters[@backingInt(timings.Counter.page_reads)]);

    // The report is well-formed JSON with only recorded phases.
    const report = try recorder.renderJson(gpa, "ir");
    defer gpa.free(report);
    try std.testing.expect(std.mem.indexOf(u8, report, "\"format\": \"boris-timings\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, report, "\"scan\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, report, "\"render\"") == null);
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, report, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("boris-timings", parsed.value.object.get("format").?.string);
}

test "timings: IR phases do not overlap or absorb later work" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try outRel(gpa, &tmp, "timings-ir-scope");
    defer gpa.free(out);

    var recorder = timings.Recorder.init(io);
    var result = try run(io, gpa, .{
        .content_root = "docs/contracts/fixtures/valid/content",
        .out_dir = out,
        .quiet = true,
        .timings = &recorder,
    });
    defer result.deinit();
    const total_ns = recorder.totalNs();
    try std.testing.expect(result.ok);

    // Every phase is a disjoint sub-interval of the same monotonic clock span,
    // so descheduling inflates phases and total together and can never create
    // an active-phase overlap or push the sum above total_ns. Pairwise phase
    // ordering is intentionally not asserted on this tiny 3-page IR fixture.
    try std.testing.expectEqual(@as(u64, 0), recorder.overlap_count);
    try std.testing.expect(recorder.first_overlap == null);
    try std.testing.expectEqual(@as(usize, 0), recorder.activePhaseCount());
    try std.testing.expect(recorder.sumPhaseNs() <= total_ns);

    for ([_]timings.Phase{ .scan, .parse, .graph_validate, .dependency_resolve }) |phase| {
        try std.testing.expect(recorder.ever_started[@backingInt(phase)]);
    }
    for ([_]timings.Phase{ .fingerprint, .dependency_expand, .render }) |phase| {
        try std.testing.expect(!recorder.ever_started[@backingInt(phase)]);
        try std.testing.expectEqual(@as(u64, 0), recorder.phaseNs(phase));
    }

    // Early scan errors close the active timer rather than leaving it running.
    var err_rec = timings.Recorder.init(io);
    var bad = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/valid/content",
        .input_format = .cook,
        .quiet = true,
        .timings = &err_rec,
    });
    defer bad.deinit();
    const err_total = err_rec.totalNs();
    try std.testing.expect(!bad.ok);
    try std.testing.expect(err_rec.ever_started[@backingInt(timings.Phase.scan)]);
    try std.testing.expectEqual(@as(u64, 0), err_rec.overlap_count);
    try std.testing.expectEqual(@as(usize, 0), err_rec.activePhaseCount());
    try std.testing.expect(err_rec.sumPhaseNs() <= err_total);
}

test "source model render exposes canonical identity, edges, and provenance" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var result = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/semantic-relations/content",
        .quiet = true,
        .collect_source_model = true,
    });
    defer result.deinit();
    try std.testing.expect(result.ok);

    const bytes = try source_model.render(gpa, &result, .{
        .boris_version = boris_version,
        .compiler_id = compiler_id,
        .vcs_revision = "test-rev",
    });
    defer gpa.free(bytes);
    const repeat = try source_model.render(gpa, &result, .{
        .boris_version = boris_version,
        .compiler_id = compiler_id,
        .vcs_revision = "test-rev",
    });
    defer gpa.free(repeat);
    try std.testing.expectEqualStrings(bytes, repeat);

    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"format\": \"boris-source-model\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"schemaVersion\": \"1.0.0\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"compiler\": \"boris/2026.12.2\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"vcsRevision\": \"test-rev\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"id\": \"guides/cache-v1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"inputFamily\": \"md\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"type\": \"semantic\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"relation\": \"supersedes\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"type\": \"include\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"type\": \"reference\"") != null);

    var hierarchy = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/valid/content",
        .quiet = true,
        .collect_source_model = true,
    });
    defer hierarchy.deinit();
    try std.testing.expect(hierarchy.ok);
    const parent_bytes = try source_model.render(gpa, &hierarchy, .{
        .boris_version = boris_version,
        .compiler_id = compiler_id,
        .vcs_revision = "",
    });
    defer gpa.free(parent_bytes);
    try std.testing.expect(std.mem.indexOf(u8, parent_bytes, "\"parent\": \"guides/intro\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, parent_bytes, "\"type\": \"parent\"") != null);
}

test "source model render preserves malformed-source key evidence and partial metadata" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var result = try compile(io, gpa, .{
        .content_root = "docs/contracts/fixtures/source-model-invalid/content",
        .quiet = true,
        .collect_source_model = true,
    });
    defer result.deinit();
    try std.testing.expect(!result.ok);
    try std.testing.expectEqual(@as(usize, 2), result.source_pages.items.len);
    try std.testing.expectEqual(@as(usize, 1), result.pages.items.len);

    const bytes = try source_model.render(gpa, &result, .{
        .boris_version = boris_version,
        .compiler_id = compiler_id,
        .vcs_revision = "",
    });
    defer gpa.free(bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"ok\": false") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"graphFrozen\": false") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"id\": \"custom/bad\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"pathId\": \"guides/bad\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"idSource\": \"frontmatter\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"complete\": false") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"key\": \"yield\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"normalizedKey\": \"servings\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"status\": \"accepted\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"key\": \"mystery\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"recognized\": false") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"status\": \"unknown\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"servings\": {\"count\": 15, \"authored\": \"15 cups worth\"}") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"code\": \"EFRONTMATTER\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"sourcePath\": \"guides/bad.md\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"line\": 5") != null);
}

test "populateDependencyIndexWithOptions reuses preloaded sources and counts fallback reads" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const content = try outRel(gpa, &tmp, "content");
    defer gpa.free(content);
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, content);
    var dir = try cwd.openDir(io, content, .{});
    defer dir.close(io);
    try dir.createDirPath(io, "includes");

    const index_src = "---\ntitle: Home\n---\n[Guide](guide.md) [[custom/guide]]\n{{include includes/frag.md}}\n";
    const guide_src = "---\nid: custom/guide\ntitle: Guide\nparent: index\n---\n# Guide\n";
    try dir.writeFile(io, .{ .sub_path = "includes/frag.md", .data = "Included body.\n" });

    const index_body_offset = parser.parse(index_src).doc.body_offset;
    const guide_body_offset = parser.parse(guide_src).doc.body_offset;
    const nodes = [_]graph_mod.Node{
        .{ .id = "custom/guide", .source_path = "guide.md", .parent = "index", .body_offset = guide_body_offset },
        .{ .id = "index", .source_path = "index.md", .body_offset = index_body_offset },
    };
    const preloaded = [_][]const u8{ guide_src, index_src };

    // Preloaded path succeeds even before page files exist on disk, proving no
    // page disk reads occur and `page_reads` stays zero.
    var preloaded_index = dependency.DependencyIndex.init(gpa);
    defer preloaded_index.deinit();
    var preloaded_arena = std.heap.ArenaAllocator.init(gpa);
    defer preloaded_arena.deinit();
    var preloaded_rec = timings.Recorder.init(io);
    try populateDependencyIndexWithOptions(io, gpa, preloaded_arena.allocator(), content, &nodes, &preloaded_index, .{
        .quiet = true,
        .preloaded_sources = &preloaded,
        .recorder = &preloaded_rec,
    });
    try std.testing.expectEqual(@as(u64, 0), preloaded_rec.counters[@backingInt(timings.Counter.page_reads)]);

    // Standalone fallback reads every page from disk and bumps `page_reads`.
    try dir.writeFile(io, .{ .sub_path = "index.md", .data = index_src });
    try dir.writeFile(io, .{ .sub_path = "guide.md", .data = guide_src });

    var fallback_index = dependency.DependencyIndex.init(gpa);
    defer fallback_index.deinit();
    var fallback_arena = std.heap.ArenaAllocator.init(gpa);
    defer fallback_arena.deinit();
    var fallback_rec = timings.Recorder.init(io);
    try populateDependencyIndexWithOptions(io, gpa, fallback_arena.allocator(), content, &nodes, &fallback_index, .{
        .quiet = true,
        .recorder = &fallback_rec,
    });
    try std.testing.expectEqual(@as(u64, 2), fallback_rec.counters[@backingInt(timings.Counter.page_reads)]);

    // Preloaded and fallback dependency indexes record identical edges.
    for ([_][]const u8{ "index", "custom/guide" }) |from_id| {
        const pre_deps = preloaded_index.forward.get(from_id) orelse return error.TestUnexpectedResult;
        const fb_deps = fallback_index.forward.get(from_id) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(fb_deps.items.len, pre_deps.items.len);
        for (fb_deps.items, pre_deps.items) |fb_dep, pre_dep| {
            try std.testing.expectEqual(fb_dep.kind, pre_dep.kind);
            try std.testing.expectEqualStrings(fb_dep.path, pre_dep.path);
        }
    }
}

test "IR compile counts page reads on parse and UTF-8 failures and resolveDependencies counts fallback reads" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    // 1. Parse failure + UTF-8 body failure + valid page: all 3 reads counted.
    {
        const files = [_]source_provider.File{
            .{ .path = "bad-frontmatter.md", .bytes = "---\nunknown_key: oops\n---\n# Bad\n" },
            .{ .path = "bad-utf8.md", .bytes = "---\ntitle: Bad UTF-8\n---\n\xff\xfe\n" },
            .{ .path = "good.md", .bytes = "---\ntitle: Good\n---\n# Good\n" },
        };
        var mem = try source_provider.Memory.init(gpa, &files, .markdown);
        defer mem.deinit();
        var recorder = timings.Recorder.init(io);
        var result = try compile(io, gpa, .{
            .content_root = "memory://bundle",
            .quiet = true,
            .timings = &recorder,
            .sources = .{ .memory = &mem },
        });
        defer result.deinit();
        try std.testing.expect(!result.ok);
        try std.testing.expectEqual(@as(u64, 3), recorder.counters[@backingInt(timings.Counter.page_reads)]);
    }

    // 2. resolveDependencies fallback path counts reads; preloaded path reads zero pages.
    {
        const index_src = "---\ntitle: Home\n---\nSee [[guide]].\n{{include includes/tip.md}}\n";
        const guide_src = "---\ntitle: Guide\n---\n# Guide\n";
        const include_only = [_]source_provider.File{
            .{ .path = "includes/tip.md", .bytes = "Tip [[guide]].\n" },
        };
        var inc_mem = try source_provider.Memory.init(gpa, &include_only, .markdown);
        defer inc_mem.deinit();

        var pre_res: Result = .{
            .arena = std.heap.ArenaAllocator.init(gpa),
            .pages = .empty,
            .edges = .empty,
            .reverse_index = .empty,
            .diagnostics = .empty,
            .source_pages = .empty,
            .content_root = "",
            .input_format = .markdown,
            .out_dir = "",
            .ok = true,
        };
        defer pre_res.deinit();
        try pre_res.pages.append(gpa, .{ .id = "guide", .source_path = "guide.md", .body_offset = parser.parse(guide_src).doc.body_offset });
        try pre_res.pages.append(gpa, .{ .id = "index", .source_path = "index.md", .body_offset = parser.parse(index_src).doc.body_offset });

        const preloaded = [_][]const u8{ guide_src, index_src };
        var pre_rec = timings.Recorder.init(io);
        try resolveDependencies(gpa, pre_res.arena.allocator(), .{ .memory = &inc_mem }, .markdown, &preloaded, &pre_rec, &pre_res);
        try std.testing.expectEqual(@as(usize, 0), pre_res.errorCount());
        try std.testing.expectEqual(@as(u64, 0), pre_rec.counters[@backingInt(timings.Counter.page_reads)]);
        try std.testing.expectEqual(@as(usize, 3), pre_res.edges.items.len);

        const full_files = [_]source_provider.File{
            .{ .path = "guide.md", .bytes = guide_src },
            .{ .path = "index.md", .bytes = index_src },
            .{ .path = "includes/tip.md", .bytes = "Tip [[guide]].\n" },
        };
        var full_mem = try source_provider.Memory.init(gpa, &full_files, .markdown);
        defer full_mem.deinit();

        var fb_res: Result = .{
            .arena = std.heap.ArenaAllocator.init(gpa),
            .pages = .empty,
            .edges = .empty,
            .reverse_index = .empty,
            .diagnostics = .empty,
            .source_pages = .empty,
            .content_root = "",
            .input_format = .markdown,
            .out_dir = "",
            .ok = true,
        };
        defer fb_res.deinit();
        try fb_res.pages.append(gpa, .{ .id = "guide", .source_path = "guide.md", .body_offset = parser.parse(guide_src).doc.body_offset });
        try fb_res.pages.append(gpa, .{ .id = "index", .source_path = "index.md", .body_offset = parser.parse(index_src).doc.body_offset });

        var fb_rec = timings.Recorder.init(io);
        try resolveDependencies(gpa, fb_res.arena.allocator(), .{ .memory = &full_mem }, .markdown, null, &fb_rec, &fb_res);
        try std.testing.expectEqual(@as(usize, 0), fb_res.errorCount());
        try std.testing.expectEqual(@as(u64, 2), fb_rec.counters[@backingInt(timings.Counter.page_reads)]);
        try std.testing.expectEqual(pre_res.edges.items.len, fb_res.edges.items.len);
    }
}

test "RetainedSources aligns with frozen pages across id overrides and clears on failure" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const a_src = "---\nid: z-last\ntitle: Last\n---\nBody for z-last.\n";
    const m_src = "---\nid: a-first\ntitle: First\n---\nBody for a-first.\n";
    const z_src = "---\nid: m-mid\ntitle: Mid\nparent: a-first\n---\nBody for m-mid.\n";
    const files = [_]source_provider.File{
        .{ .path = "a.md", .bytes = a_src },
        .{ .path = "m.md", .bytes = m_src },
        .{ .path = "z.md", .bytes = z_src },
    };
    var mem = try source_provider.Memory.init(gpa, &files, .markdown);
    defer mem.deinit();

    var retained = RetainedSources.init(gpa);
    defer retained.deinit();
    var rec = timings.Recorder.init(io);
    var result = try compile(io, gpa, .{
        .content_root = "memory://id-order",
        .quiet = true,
        .timings = &rec,
        .sources = .{ .memory = &mem },
        .retained_sources = &retained,
    });
    defer result.deinit();

    try std.testing.expect(result.ok);
    try std.testing.expectEqual(@as(u64, 3), rec.counters[@backingInt(timings.Counter.page_reads)]);
    try std.testing.expectEqual(@as(usize, 3), result.pages.items.len);
    try std.testing.expectEqual(@as(usize, 3), retained.slice().len);

    // Frozen order is by entity id (`a-first`, `m-mid`, `z-last`), which inverts
    // scan order (`a.md`, `m.md`, `z.md`). Retained sources must follow frozen order.
    try std.testing.expectEqualStrings("a-first", result.pages.items[0].id);
    try std.testing.expectEqual(@as(u32, 0), result.pages.items[0].index);
    try std.testing.expectEqualStrings(m_src, retained.slice()[0]);

    try std.testing.expectEqualStrings("m-mid", result.pages.items[1].id);
    try std.testing.expectEqual(@as(u32, 1), result.pages.items[1].index);
    try std.testing.expectEqualStrings(z_src, retained.slice()[1]);

    try std.testing.expectEqualStrings("z-last", result.pages.items[2].id);
    try std.testing.expectEqual(@as(u32, 2), result.pages.items[2].index);
    try std.testing.expectEqualStrings(a_src, retained.slice()[2]);

    // Reusing `retained` on a failing compile clears prior buffers and leaves it empty.
    const bad_files = [_]source_provider.File{
        .{ .path = "bad.md", .bytes = "---\nunknown_key: nope\n---\n# Bad\n" },
    };
    var bad_mem = try source_provider.Memory.init(gpa, &bad_files, .markdown);
    defer bad_mem.deinit();
    var bad_rec = timings.Recorder.init(io);
    var bad_result = try compile(io, gpa, .{
        .content_root = "memory://bad",
        .quiet = true,
        .timings = &bad_rec,
        .sources = .{ .memory = &bad_mem },
        .retained_sources = &retained,
    });
    defer bad_result.deinit();
    try std.testing.expect(!bad_result.ok);
    try std.testing.expectEqual(@as(u64, 1), bad_rec.counters[@backingInt(timings.Counter.page_reads)]);
    try std.testing.expectEqual(@as(usize, 0), retained.slice().len);
}
