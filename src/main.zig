//! Boris — product CLI entry (HTML default + IR + optional RAG).
//!
//! Typed flag parsing + exit-code model. Default mode builds an HTML site
//! under `dist/` (Oliver + Whiteboard + layout splice). IR mode (`--out` /
//! `--no-rag`) runs the content compiler pipeline (scan → parse → PageDb →
//! graph validate → deterministic JSON IR). RAG mode reuses `pipeline.compile`
//! + exports a deterministic corpus.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const cli = @import("cli.zig");
const diagnostic = @import("diagnostic.zig");
const diag = @import("diag.zig");
const html_report = @import("html_report.zig");
const pipeline = @import("pipeline.zig");
const rag = @import("rag.zig");
const context = @import("context.zig");
const llms = @import("llms.zig");
const rss = @import("rss.zig");
const rss_date = @import("rss_date.zig");
const compile = @import("compile.zig");
const target = @import("target.zig");
const layout_select = @import("layout_select.zig");
const theme_mod = @import("theme.zig");
const watch = @import("watch.zig");
const intelligence = @import("intelligence.zig");
const publication_checks = @import("publication_checks.zig");
const publication_touches = @import("publication_touches.zig");
const proof_verify = @import("proof_verify.zig");
const json_out = @import("json_out.zig");
const publication_profile = @import("publication_profile.zig");
const publication_plan = @import("publication_plan.zig");
const nostr_plan = @import("nostr_plan.zig");
const nostr_sign = @import("nostr_sign.zig");
const nostr_publish = @import("nostr_publish.zig");
const nostr_auth = @import("nostr_auth.zig");
const nostr_auth_ipc = @import("nostr_auth_ipc.zig");
const nostr_auth_session = @import("nostr_auth_session.zig");
const init_mod = @import("init.zig");
const timings = @import("timings.zig");
const identity = @import("identity.zig");
const standard_site = @import("standard_site.zig");
const standard_site_emit = @import("standard_site_emit.zig");
const nostr_emit = @import("nostr_emit.zig");
const standard_site_reconcile = @import("standard_site_reconcile.zig");
const standard_site_publish = @import("standard_site_publish.zig");
const html_body = @import("html_body.zig");
const atproto_authorization = @import("atproto_authorization.zig");
const atproto_dns_std = @import("atproto_dns_std.zig");
const atproto_handle = @import("atproto_handle.zig");
const atproto_identity = @import("atproto_identity.zig");
const atproto_password = @import("atproto_password.zig");
const atproto_transport = @import("atproto_transport.zig");
const atproto_transport_std = @import("atproto_transport_std.zig");
const atproto_interactive_std = @import("atproto_interactive_std.zig");
const atproto_session_std = @import("atproto_session_std.zig");
const standard_site_smoke = @import("standard_site_smoke.zig");
const recipe_scale = @import("recipe_scale.zig");
const recipe_scale_view = @import("recipe_scale_view.zig");
const graph_render = @import("graph_render.zig");
const source_model = @import("source_model.zig");
const main_profile_loader = @import("main_profile_loader.zig");
const main_dispatch = @import("main_dispatch.zig");
const build_info_options = @import("build_info");

/// Build provenance (#776): the VCS revision this binary was compiled from,
/// or "" when the build could not detect one. Opaque token; never alters the
/// compiler id, exit codes, or artifact schemas.
pub const vcs_revision = build_info_options.vcs_revision;

/// One-line JSON provenance document for `--build-info` (#776). Deterministic
/// for a given binary: fixed key order, no timestamps or host facts beyond
/// the baked revision token.
pub fn renderBuildInfoJson(gpa: std.mem.Allocator) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"format\": ");
    try json_out.writeString(&out, gpa, "boris-build-info");
    try out.appendSlice(gpa, ", \"schemaVersion\": ");
    try json_out.writeString(&out, gpa, "1");
    try out.appendSlice(gpa, ", \"version\": ");
    try json_out.writeString(&out, gpa, pipeline.compiler_id);
    try out.appendSlice(gpa, ", \"vcsRevision\": ");
    try json_out.writeString(&out, gpa, vcs_revision);
    try out.appendSlice(gpa, "}\n");
    return out.toOwnedSlice(gpa);
}

pub const ExitCode = diagnostic.ExitCode;
pub const Options = cli.Options;
pub const Mode = cli.Mode;
pub const parseOptions = cli.parseOptions;

/// Error-path prose printer. Identical to `std.debug.print` in the CLI, but
/// silent when diagnostic text is suppressed (`--watch-json`, unit-test
/// binaries). Exit-code mapping tests assert on returned codes and
/// collector/report data, not on this channel; suppressing it keeps expected
/// negative-path prose off the build runner's captured stderr (#768).
fn errPrint(comptime fmt: []const u8, args: anytype) void {
    if (diag.text_suppressed.load(.unordered)) return;
    std.debug.print(fmt, args);
}

const default_out = ".boris";
const default_rag = "rag";
const default_html = "dist";
const default_layout = "themes/boris/layouts/main.html";

/// Production runner: help text + IR / RAG / HTML pipelines.
const ProdRunner = struct {
    gpa: std.mem.Allocator,
    io: Io,
    /// Process environment map (for HOME-based session roots).
    environ: *std.process.Environ.Map,

    pub fn printHelp(_: *const @This()) void {
        cli.printUsage();
    }

    /// Print the compiler version to stdout. Errors are swallowed: the
    /// version is informational and must never change the exit code.
    pub fn printVersion(self: *const @This()) void {
        const bytes = pipeline.compiler_id ++ "\n";
        var stdout_buffer: [128]u8 = undefined;
        var stdout_writer = std.Io.File.stdout().writer(self.io, &stdout_buffer);
        stdout_writer.interface.writeAll(bytes) catch return;
        stdout_writer.interface.flush() catch {};
    }

    /// One-line machine-readable provenance document on stdout (#776). The
    /// base compiler id is unchanged (`--version` keeps its exact contract);
    /// this additive query is what distinguishes two builds of the same
    /// version. Errors are swallowed: informational output never changes the
    /// exit code.
    pub fn printBuildInfo(self: *const @This()) void {
        const bytes = renderBuildInfoJson(self.gpa) catch return;
        defer self.gpa.free(bytes);
        var stdout_buffer: [512]u8 = undefined;
        var stdout_writer = std.Io.File.stdout().writer(self.io, &stdout_buffer);
        stdout_writer.interface.writeAll(bytes) catch return;
        stdout_writer.interface.flush() catch {};
    }

    pub fn reportUsage(_: *const @This(), err: cli.ParseError, bad_arg: ?[]const u8, detail: *const cli.ParseErrorDetail) void {
        // The exit-2 path stays short (#777): the self-attributing cause line
        // (#761/#764) plus one synopsis line. Full option detail is opt-in via
        // `--help`, so scripts and CI logs keep the cause visible instead of
        // burying it under ~180 lines of help text. `standard-site` keeps its
        // contracted subcommand-family list (docs/contracts/cli.md).
        cli.printParseErrorDetail(err, bad_arg, detail);
        switch (err) {
            error.MissingStandardSiteSubcommand,
            error.UnknownStandardSiteSubcommand,
            error.MissingStandardSiteProfile,
            error.MissingStandardSiteIdentity,
            error.ConflictingStandardSiteFlags,
            => cli.printStandardSiteUsage(),
            else => std.debug.print("usage: boris <command> [options] (run boris --help for the full option list)\n", .{}),
        }
    }

    pub fn run(self: *const @This(), opts: Options) ExitCode {
        return runPipelineWithReport(self.io, self.gpa, opts, self.environ);
    }
};

/// Map path validation errors (collisions, escapes, symlinks, empty dirs) to usage (exit code 2).
/// The diagnostic prints unconditionally: `--quiet` silences progress and
/// success output, never the reason for a nonzero exit.
fn mapPathError(err: anyerror) ?ExitCode {
    switch (err) {
        error.EmptyTargetDirectory,
        error.TargetOutputCollision,
        error.TargetOutputSymlink,
        error.WorkspaceEscape,
        => {
            errPrint("error: invalid target configuration: {s}\n", .{@errorName(err)});
            return .usage;
        },
        else => return null,
    }
}

/// Map pipeline result to process exit code.
///
/// - validation / content errors → 1
/// - usage errors are handled before this (exit 2)
/// - I/O / system errors → 3
///
/// Runs without printing the `--timings` report: tests call this so the
/// machine-readable JSON never touches the process stdout (which is the test
/// runner's protocol channel under `zig build test`). The CLI entry point
/// uses `runPipelineWithReport` for the identical behavior plus the report.
pub fn runPipeline(io: Io, gpa: std.mem.Allocator, opts: Options) ExitCode {
    return runPipelineTimed(io, gpa, opts, false, null).code;
}

/// CLI entry point: like `runPipeline`, but also emits the `--timings` JSON
/// report to stdout after the run finishes.
pub fn runPipelineWithReport(io: Io, gpa: std.mem.Allocator, opts: Options, environ: *std.process.Environ.Map) ExitCode {
    return runPipelineTimed(io, gpa, opts, true, environ).code;
}

fn handlePlan(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runPublicationPlan(io, gpa, opts, recorder);
}
fn handleStandardSitePublish(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    return runStandardSitePublish(io, gpa, opts, environ.?);
}
fn handleStandardSitePlan(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    _ = environ;
    return runStandardSitePlan(io, gpa, opts);
}
fn handleStandardSiteRecords(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    _ = environ;
    return runStandardSiteRecords(io, gpa, opts);
}
fn handleStandardSiteVerify(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    _ = environ;
    return runStandardSiteVerify(io, gpa, opts);
}
fn handleStandardSiteLogin(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    return runStandardSiteLogin(io, gpa, opts, environ.?);
}
fn handleStandardSiteSessions(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    return runStandardSiteSessions(io, gpa, opts, environ.?);
}
fn handleStandardSiteLogout(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    return runStandardSiteLogout(io, gpa, opts, environ.?);
}
fn handleStandardSiteSmoke(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    return runStandardSiteSmoke(io, gpa, opts, environ.?);
}
fn handleNostrPlan(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runNostrPlan(io, gpa, opts, recorder);
}
fn handleNostrSign(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    _ = environ;
    return runNostrSign(io, gpa, opts);
}
fn handleNostrPublish(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    _ = environ;
    return runNostrPublish(io, gpa, opts);
}
fn handleInit(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    _ = environ;
    return runInit(io, gpa, opts);
}
fn handleRecipeScale(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    _ = environ;
    return runRecipeScale(io, gpa, opts);
}
fn handleGraph(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runGraph(io, gpa, opts, recorder);
}
fn handleScan(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runScan(io, gpa, opts, recorder);
}
fn handleProofVerify(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    _ = environ;
    return proof_verify.run(io, gpa, opts);
}
fn handleValidate(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    if (opts.profile_path != null) return runHtmlProfile(io, gpa, opts, recorder);
    return runValidate(io, gpa, opts, recorder);
}
fn handleValidateWatch(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = recorder;
    _ = environ;
    return runValidateWatch(io, gpa, opts);
}
fn handleIntelligence(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runIntelligence(io, gpa, opts, recorder);
}
fn handleRag(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runRag(io, gpa, opts, recorder);
}
fn handleContext(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runContext(io, gpa, opts, recorder);
}
fn handleLlms(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runLlms(io, gpa, opts, recorder);
}
fn handleRss(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runRss(io, gpa, opts, recorder);
}
fn handleHtml(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runHtml(io, gpa, opts, recorder);
}
fn handleIr(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder, environ: ?*std.process.Environ.Map) ExitCode {
    _ = environ;
    return runPipelineIr(io, gpa, opts, recorder);
}

fn runPipelineTimed(io: Io, gpa: std.mem.Allocator, opts: Options, print_report: bool, environ: ?*std.process.Environ.Map) struct { code: ExitCode } {
    var recorder: ?timings.Recorder = null;
    if (opts.timings) recorder = timings.Recorder.init(io);
    const recorder_ptr: ?*timings.Recorder = if (recorder) |*r| r else null;
    defer {
        if (recorder) |*r| {
            r.stopAll();
            if (print_report) {
                const label = main_dispatch.commandLabel(opts);
                printTimingsReport(io, gpa, r, label) catch {};
            }
        }
    }

    const handlers = main_dispatch.Handlers{
        .plan = handlePlan,
        .standard_site_publish = handleStandardSitePublish,
        .standard_site_plan = handleStandardSitePlan,
        .standard_site_records = handleStandardSiteRecords,
        .standard_site_verify = handleStandardSiteVerify,
        .standard_site_login = handleStandardSiteLogin,
        .standard_site_sessions = handleStandardSiteSessions,
        .standard_site_logout = handleStandardSiteLogout,
        .standard_site_smoke = handleStandardSiteSmoke,
        .nostr_plan = handleNostrPlan,
        .nostr_sign = handleNostrSign,
        .nostr_publish = handleNostrPublish,
        .init = handleInit,
        .recipe_scale = handleRecipeScale,
        .graph = handleGraph,
        .scan = handleScan,
        .proof_verify = handleProofVerify,
        .validate = handleValidate,
        .validate_watch = handleValidateWatch,
        .intelligence = handleIntelligence,
        .rag = handleRag,
        .context = handleContext,
        .llms = handleLlms,
        .rss = handleRss,
        .html = handleHtml,
        .ir = handleIr,
    };
    const code = main_dispatch.dispatchCommand(io, gpa, opts, recorder_ptr, environ, handlers);
    return .{ .code = code };
}

fn runPipelineIr(io: Io, gpa: std.mem.Allocator, opts: Options, recorder_ptr: ?*timings.Recorder) ExitCode {
    const out_dir = opts.out_dir orelse default_out;

    var result = pipeline.run(io, gpa, .{
        .content_root = opts.input_dir,
        .out_dir = out_dir,
        .quiet = opts.quiet,
        .input_format = opts.input_format,
        .timings = recorder_ptr,
    }) catch |err| {
        if (mapPathError(err)) |code| return code;
        errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer result.deinit();

    if (result.diagnostics.items.len > 0) {
        pipeline.printDiagnostics(gpa, result.diagnostics.items, opts.quiet) catch {
            return .io_error;
        };
    }

    if (result.ok) {
        if (!opts.quiet) {
            std.debug.print("ok: wrote IR under {s} ({d} page(s))\n", .{ out_dir, result.pages.items.len });
        }
        return .success;
    }

    return switch (result.failure) {
        .io => .io_error,
        .content, .none => .content_error,
    };
}

/// Write the `--timings` JSON report to stdout. Errors are swallowed: the
/// report is observational and must never change the exit code or artifacts.
fn printTimingsReport(io: Io, gpa: std.mem.Allocator, recorder: *const timings.Recorder, label: []const u8) !void {
    const bytes = try recorder.renderJson(gpa, label);
    defer gpa.free(bytes);
    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    try stdout_writer.interface.writeAll(bytes);
    try stdout_writer.interface.flush();
}

/// Read, normalize, validate, and declare one explicitly selected profile.
/// This path intentionally stops before content discovery or any publisher.
/// Materialize a deterministic starter site into `opts.init_dir` (default ".").
fn findRecipeScalePage(result: *const pipeline.Result, page_id: []const u8) ?*const pipeline.PageEntry {
    for (result.pages.items) |*page| {
        if (std.mem.eql(u8, page.id, page_id)) return page;
    }
    return null;
}

/// Derived Cooklang scale view. Compiles the selected tree, scales one page,
/// and writes JSON to stdout (and `--out` when given). Never rewrites `.cook`
/// or `graph.json`.
pub fn runRecipeScale(io: Io, gpa: std.mem.Allocator, opts: Options) ExitCode {
    const page_id = opts.recipe_scale_id orelse return .usage;

    var result = pipeline.compile(io, gpa, .{
        .content_root = opts.input_dir,
        .quiet = true,
        .input_format = opts.input_format,
    }) catch |err| {
        errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer result.deinit();

    if (!result.ok) {
        pipeline.printDiagnostics(gpa, result.diagnostics.items, opts.quiet) catch return .io_error;
        return switch (result.failure) {
            .io => .io_error,
            .content, .none => .content_error,
        };
    }

    const page = findRecipeScalePage(&result, page_id) orelse {
        errPrint("error: recipe page not found: {s}\n", .{page_id});
        return .content_error;
    };

    var servings_view: ?recipe_scale_view.ServingsScale = null;
    const factor = if (opts.recipe_scale_factor) |factor_text|
        recipe_scale.parseFactor(factor_text) catch return .usage
    else blk: {
        const target_count = recipe_scale.parseServingsTarget(opts.recipe_scale_servings orelse return .usage) catch return .usage;
        const current = if (page.servings) |s| s.count else 1;
        const authored = if (page.servings) |s| s.authored else null;
        servings_view = .{ .current = current, .target = target_count, .authored = authored };
        break :blk recipe_scale.factorFromServings(current, target_count) catch return .usage;
    };

    // #781: the scaled view records the binary's baked vcs revision.
    const bytes = recipe_scale_view.renderFromCompile(gpa, &result, page_id, factor, servings_view, vcs_revision) catch |err| switch (err) {
        error.PageNotFound => {
            errPrint("error: recipe page not found: {s}\n", .{page_id});
            return .content_error;
        },
        error.AmountOverflow => {
            errPrint("error: scaled amount overflow for {s}\n", .{page_id});
            return .content_error;
        },
        else => {
            errPrint("error: unable to render scaled view: {s}\n", .{@errorName(err)});
            return .io_error;
        },
    };
    defer gpa.free(bytes);

    if (opts.recipe_scale_out) |path| {
        Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes }) catch |err| {
            errPrint("error: failed to write scaled view {s}: {s}\n", .{ path, @errorName(err) });
            return .io_error;
        };
    }

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    stdout_writer.interface.writeAll(bytes) catch |err| {
        errPrint("error: unable to write scaled view: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    stdout_writer.interface.flush() catch |err| {
        errPrint("error: unable to flush scaled view: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    return .success;
}

/// Read-only graph render: compile the selected tree, project the frozen graph
/// into Mermaid or Graphviz DOT, and write the document to `--out` or stdout.
/// Never writes dist/, .boris/, RAG, context, RSS, or a cache.
pub fn runGraph(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    var result = pipeline.compile(io, gpa, .{
        .content_root = opts.input_dir,
        .quiet = true,
        .input_format = opts.input_format,
        .timings = recorder,
    }) catch |err| {
        errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer result.deinit();

    if (!result.ok) {
        pipeline.printDiagnostics(gpa, result.diagnostics.items, opts.quiet) catch return .io_error;
        return switch (result.failure) {
            .io => .io_error,
            .content, .none => .content_error,
        };
    }

    const format: graph_render.Format = switch (opts.graph_format) {
        .mermaid => .mermaid,
        .dot => .dot,
    };
    const bytes = graph_render.render(gpa, result.pages.items, result.edges.items, format) catch |err| {
        errPrint("error: unable to render graph: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer gpa.free(bytes);

    if (opts.graph_out) |path| {
        Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes }) catch |err| {
            errPrint("error: failed to write graph render {s}: {s}\n", .{ path, @errorName(err) });
            return .io_error;
        };
        return .success;
    }

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    stdout_writer.interface.writeAll(bytes) catch |err| {
        errPrint("error: unable to write graph render: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    stdout_writer.interface.flush() catch |err| {
        errPrint("error: unable to flush graph render: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    return .success;
}

/// Read-only canonical source-model projection. Unlike publication IR, the
/// JSON document is emitted even when validation fails so callers can inspect
/// partial parser evidence and the exact diagnostics without cloning grammar.
/// The command still exits nonzero for invalid content and never writes files.
pub fn runScan(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    var result = pipeline.compile(io, gpa, .{
        .content_root = opts.input_dir,
        .quiet = true,
        .input_format = opts.input_format,
        .timings = recorder,
        .collect_source_model = true,
    }) catch |err| {
        errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer result.deinit();

    const bytes = source_model.render(gpa, &result, .{
        .boris_version = pipeline.boris_version,
        .compiler_id = pipeline.compiler_id,
        .vcs_revision = vcs_revision,
    }) catch |err| {
        errPrint("error: unable to render source model: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer gpa.free(bytes);

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    stdout_writer.interface.writeAll(bytes) catch |err| {
        errPrint("error: unable to write source model: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    stdout_writer.interface.flush() catch |err| {
        errPrint("error: unable to flush source model: {s}\n", .{@errorName(err)});
        return .io_error;
    };

    if (!result.ok) {
        pipeline.printDiagnostics(gpa, result.diagnostics.items, opts.quiet) catch return .io_error;
        return switch (result.failure) {
            .io => .io_error,
            .content, .none => .content_error,
        };
    }
    return .success;
}

pub fn runInit(io: Io, gpa: std.mem.Allocator, opts: Options) ExitCode {
    return @fromBackingInt(@intCast(init_mod.run(io, gpa, opts)));
}

pub fn runPublicationPlan(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    _ = recorder;
    const profile_path = opts.profile_path orelse return .usage;
    const profile_input_format: ?publication_profile.InputFormat = if (opts.profile_input_format_override) |format| switch (format) {
        .markdown => .markdown,
        .textile => .textile,
        .cook => .cook,
    } else null;
    var request: publication_profile.PublicationRequest = undefined;
    const code = main_profile_loader.loadProfileRequest(gpa, io, profile_path, .{
        .input = opts.profile_input_override,
        .input_format = profile_input_format,
        .html_output = opts.profile_html_output_override,
        .jobs = opts.jobs,
        .incremental = opts.incremental,
        .quiet = opts.quiet,
    }, &request);
    if (code != .success) return code;
    defer request.deinit(gpa);

    const bytes = publication_plan.render(gpa, &request.plan) catch |err| {
        errPrint("error: unable to render publication plan: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer gpa.free(bytes);

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    stdout_writer.interface.writeAll(bytes) catch |err| {
        errPrint("error: unable to write publication plan: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    stdout_writer.interface.flush() catch |err| {
        errPrint("error: unable to flush publication plan: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    return .success;
}

/// Offline Nostr NIP-23 publication plan.
///
/// Shares the profile-reading boundary with `runPublicationPlan`, then compiles
/// the corpus — the one difference that matters, and the reason this is its own
/// command: `plan` declares configuration, while `nostr plan` must know what
/// the content actually says. It still opens no socket and reads no key.
pub fn runNostrPlan(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    const profile_path = opts.profile_path orelse return .usage;
    const profile_input_format: ?publication_profile.InputFormat = if (opts.profile_input_format_override) |format| switch (format) {
        .markdown => .markdown,
        .textile => .textile,
        .cook => .cook,
    } else null;
    var request: publication_profile.PublicationRequest = undefined;
    const load_code = main_profile_loader.loadProfileRequest(gpa, io, profile_path, .{
        .input = opts.profile_input_override,
        .input_format = profile_input_format,
        .quiet = opts.quiet,
    }, &request);
    if (load_code != .success) return load_code;
    defer request.deinit(gpa);

    const config = request.plan.nostr orelse {
        errPrint("error: profile declares no nostr section\n", .{});
        return .usage;
    };
    if (!config.enabled) {
        errPrint("error: nostr publication is disabled in this profile (set nostr.enabled)\n", .{});
        return .usage;
    }
    const publication = request.plan.publication orelse {
        // validatePlan already refuses this pairing; keep the runner honest
        // rather than unwrapping a null on a future profile path.
        errPrint("error: nostr publication requires a publication location\n", .{});
        return .usage;
    };

    var result = nostr_plan.run(io, gpa, .{
        .content_root = request.plan.input,
        .input_format = switch (request.plan.input_format) {
            .markdown => .markdown,
            .textile => .textile,
            .cook => .cook,
        },
        .quiet = opts.quiet,
        .location = &publication.github_pages,
        .pubkey = config.pubkey,
        .articles = config.articles,
        .relays = config.relays,
        .auth_relays = config.auth_relays,
        .timeout_ms = config.timeout_ms,
        .retries = config.retries,
        .timings = recorder,
    }) catch |err| switch (err) {
        error.InvalidPubkey, error.InvalidNostrConfig, error.AbsolutePath => {
            errPrint("error: invalid nostr configuration: {s}\n", .{@errorName(err)});
            return .usage;
        },
        else => {
            if (mapPathError(err)) |code| return code;
            errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
            return .io_error;
        },
    };
    defer result.deinit();

    if (result.compile.diagnostics.items.len > 0) {
        pipeline.printDiagnostics(gpa, result.compile.diagnostics.items, opts.quiet) catch return .io_error;
    }
    const bytes = result.plan orelse return switch (result.compile.failure) {
        .io => .io_error,
        .content, .none => .content_error,
    };

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    stdout_writer.interface.writeAll(bytes) catch |err| {
        errPrint("error: unable to write nostr publication plan: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    stdout_writer.interface.flush() catch |err| {
        errPrint("error: unable to flush nostr publication plan: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    return .success;
}

fn reportPublicationPlanConfigError(err: anyerror) ExitCode {
    return main_profile_loader.reportPublicationPlanConfigError(err);
}

/// Maximum committed Standard.site plan artifact bytes (the plan embeds
/// metadata, never payloads; 16 MiB is far beyond any projected site).
const max_standard_site_plan_bytes: usize = 16 * 1024 * 1024;

/// Deterministic exit classification for the one-shot publish command:
/// usage (2), content (1), network/system (3), denial (4), timeout (5),
/// compatibility (6), partial publication (7), verification (8).
fn classifyPublishError(err: anyerror) ExitCode {
    return switch (err) {
        // Binding / security failures: zero writes, evidence never emitted.
        error.PlanDrift,
        error.PlanDigestMismatch,
        error.SessionDidMismatch,
        error.SessionPdsMismatch,
        error.PdsOriginMismatch,
        error.CollectionMismatch,
        error.RkeyMismatch,
        error.PruneWithoutAuthority,
        error.CallbackMalformed,
        error.StateMismatch,
        error.InvalidIssuer,
        => .verification,
        error.AuthorizationDenied => .denial,
        error.Timeout => .timeout,
        // Persistent-session layer: nothing was published; the operator
        // re-authorizes with `standard-site login`.
        error.NoSession,
        error.SessionRevoked,
        error.RefreshAmbiguous,
        error.SessionAuthorityChanged,
        error.HomeUnavailable,
        error.InvalidSessionWire,
        error.InvalidKeySeed,
        error.StoreCorrupt,
        error.WrongDocumentType,
        error.StoreExists,
        error.StoreFull,
        error.StoreIo,
        error.StoreLocked,
        error.StoreNotFound,
        error.StorePermissionDenied,
        error.StoreUnexpected,
        => .session,
        // Localhost-client / grant compatibility.
        error.InvalidClientId,
        error.InvalidLoopbackRedirect,
        error.InvalidGrant,
        error.InvalidScope,
        error.InvalidTokenResponse,
        error.InvalidParResponse,
        error.OAuthRequestFailed,
        error.DpopNonceMissing,
        error.DpopNonceRepeated,
        error.InvalidContentType,
        => .compatibility,
        // Everything else is a network, system, or host failure.
        else => .io_error,
    };
}

fn reportPublishError(err: anyerror) ExitCode {
    const code = classifyPublishError(err);
    const message: []const u8 = switch (err) {
        error.PdsOriginMismatch => "profile pds does not match the discovered PDS — copy the origin login printed, not https://bsky.social; nothing was published",
        else => switch (code) {
            .verification => "verification failed; nothing was published (binding or plan mismatch)",
            .denial => "authorization was denied in the browser; nothing was published",
            .timeout => "timed out waiting for the authorization callback",
            .compatibility => "authorization server rejected the localhost client or grant",
            .partial_publication => "some records failed; the evidence records exactly what landed",
            .session => "session layer failure: no stored session, revoked/ambiguous refresh, or authority change — run `boris standard-site login --did <DID>`",
            else => @errorName(err),
        },
    };
    errPrint("error: standard-site publish: {s}\n", .{message});
    return code;
}

/// Report a persistent-session failure (login/sessions/logout/publish session
/// acquisition) with a human explanation and exit code 9. Secrets are never
/// part of the message.
fn reportSessionError(err: anyerror) ExitCode {
    const message: []const u8 = switch (err) {
        error.HomeUnavailable => "unable to locate a session root: set HOME or pass --session-root",
        error.NoSession => "no session is stored for this DID",
        error.SessionRevoked => "the stored session was revoked; run `boris standard-site login --did <DID>`",
        error.RefreshAmbiguous => "session refresh was interrupted and may have rotated; the stored session was removed — run `boris standard-site login --did <DID>`",
        error.SessionAuthorityChanged => "the stored session's authority no longer matches fresh discovery; run `boris standard-site login --did <DID>`",
        error.InvalidSessionWire, error.InvalidKeySeed, error.StoreCorrupt => "the stored session document is corrupt; run `boris standard-site logout --did <DID>` then log in again",
        error.WrongDocumentType => "the stored session document is the other credential type; run `boris standard-site logout --did <DID>` then log in again",
        error.StorePermissionDenied => "the session store is not readable/writable; check permissions on the session root",
        error.StoreLocked => "the session store is locked by another process",
        else => @errorName(err),
    };
    errPrint("error: standard-site session: {s}\n", .{message});
    return .session;
}

/// Resolve the persistent session root from `--session-root` or HOME.
fn resolveSessionRoot(gpa: std.mem.Allocator, environ: *std.process.Environ.Map, opts: Options) atproto_session_std.Error![]u8 {
    return atproto_session_std.Sessions.userRoot(gpa, environ.*, opts.session_root);
}

/// Provides the session for a publish/smoke run. The persistent store wins:
/// a stored session — OAuth first (the primary path), then app-password — is
/// loaded and refreshed without the browser. Only when no session exists does
/// the provider run the interactive one-shot OAuth flow, and it immediately
/// persists the result so future publishes skip the browser.
const SessionProvider = struct {
    sessions: *atproto_session_std.Sessions,
    proof_source: atproto_interactive_std.NativeProofSource,
    quiet: bool,

    fn provide(
        ctx: *anyopaque,
        allocator: std.mem.Allocator,
        io: std.Io,
        client: atproto_transport.Client,
        account: atproto_identity.DiscoveredAccount,
    ) standard_site_publish.Error!standard_site_publish.AcquiredSession {
        const self: *SessionProvider = @ptrCast(@alignCast(ctx));
        const now_seconds = standard_site_publish.wallClockSeconds(io);
        if (now_seconds < 0) return error.InvalidWallClock;
        const now: u64 = @intCast(now_seconds);

        // OAuth is the default and primary path.
        if (self.sessions.acquire(account.did.slice(), client, self.proof_source.source(), now)) |session| {
            return .{ .oauth = session };
        } else |err| switch (err) {
            // Nothing stored, or the stored document is the app-password
            // sibling. Genuine corruption fails closed and must not open
            // the browser or overwrite the file.
            error.NoSession, error.WrongDocumentType => {},
            else => return err,
        }

        // A stored app-password session (never a fallback inside the OAuth
        // flow; a distinct, separately-stored credential).
        if (self.sessions.acquirePassword(account.did.slice(), client, now)) |session| {
            return .{ .app_password = session };
        } else |err| switch (err) {
            error.NoSession => {}, // fall through to the interactive flow
            else => return err,
        }

        var session = try atproto_interactive_std.authorize(allocator, io, client, account);
        session.markObtained(now);
        errdefer session.deinit();
        try self.sessions.storeNew(account.did.slice(), &session);
        if (!self.quiet) {
            std.debug.print("standard-site: saved a persistent session for {s}; future publishes will not open the browser\n", .{account.did.slice()});
        }
        return .{ .oauth = session };
    }
};

/// `boris standard-site login --did DID [--session-root PATH]`
///
/// Resolve the DID, run the interactive one-shot OAuth flow in the browser,
/// and persist the DPoP-bound session (tokens and key seed, 0600, atomic
/// replace) under the user-scoped session root. Never prints token material.
pub fn runStandardSiteLogin(io: Io, gpa: std.mem.Allocator, opts: Options, environ: *std.process.Environ.Map) ExitCode {
    if (opts.app_password) return runStandardSiteLoginAppPassword(io, gpa, opts, environ);
    const did_text = opts.session_did orelse return .usage;
    const root = resolveSessionRoot(gpa, environ, opts) catch |err| return reportSessionError(err);
    defer gpa.free(root);
    const transport_std = atproto_transport_std.StdTransport.create(gpa, io) catch |err| {
        errPrint("error: unable to start the ATProto transport: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer transport_std.destroy();

    const account = atproto_identity.discover(gpa, transport_std.client(), did_text) catch |err| {
        errPrint("error: unable to resolve identity {s}: {s}\n", .{ did_text, @errorName(err) });
        return .io_error;
    };
    var session = atproto_interactive_std.authorize(gpa, io, transport_std.client(), account) catch |err| {
        return reportPublishError(err);
    };
    defer session.deinit();
    const now_seconds = standard_site_publish.wallClockSeconds(io);
    if (now_seconds < 0) return reportSessionError(error.InvalidWallClock);
    session.markObtained(@intCast(now_seconds));

    var sessions = atproto_session_std.Sessions.open(gpa, io, root) catch |err| return reportSessionError(err);
    defer sessions.deinit();
    sessions.storeNew(account.did.slice(), &session) catch |err| return reportSessionError(err);
    if (!opts.quiet) {
        std.debug.print("standard-site: signed in {s} (PDS {s}); session stored securely\n", .{ account.did.slice(), account.pds_origin.slice() });
    }
    return .success;
}

/// Upper bound on an app password read from stdin. ATProto app passwords are
/// short (`xxxx-xxxx-xxxx-xxxx`); the bound exists only to fail closed on a
/// hostile or accidental oversized input.
const max_app_password_bytes = 1024;

/// `boris standard-site login --app-password (--did DID | --handle HANDLE)`
///
/// Resolve the identity to a DID + PDS origin, disclose the broad write access
/// this path grants, read the app password from stdin (never argv/env/profile),
/// authenticate with `com.atproto.server.createSession`, and persist the
/// Bearer session under the shared store root. The credential and both JWTs
/// never appear in diagnostics, logs, evidence, or the human summary.
pub fn runStandardSiteLoginAppPassword(io: Io, gpa: std.mem.Allocator, opts: Options, environ: *std.process.Environ.Map) ExitCode {
    const transport_std = atproto_transport_std.StdTransport.create(gpa, io) catch |err| {
        errPrint("error: unable to start the ATProto transport: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer transport_std.destroy();

    var did: atproto_identity.Did = undefined;
    var pds_origin: atproto_identity.Origin = undefined;
    resolveAppPasswordIdentity(gpa, io, opts, transport_std.client(), &did, &pds_origin) catch |err| {
        return reportAppPasswordLoginError(err);
    };

    // Disclosed before prompting, and never suppressed: this is the security
    // boundary the operator opts into, not progress chatter.
    std.debug.print("standard-site: --app-password grants broad account write access to {s} on {s} (not just the Standard.site scope). Revoke it under App Passwords in your provider's account settings.\n", .{ did.slice(), pds_origin.slice() });

    const app_password = readAppPasswordFromStdin(gpa, io) catch |err| {
        return reportAppPasswordLoginError(err);
    };
    defer {
        std.crypto.secureZero(u8, app_password);
        gpa.free(app_password);
    }

    var session = atproto_password.createSession(gpa, transport_std.client(), pds_origin, did, app_password) catch |err| {
        return reportAppPasswordLoginError(err);
    };
    defer session.deinit();
    const now_seconds = standard_site_publish.wallClockSeconds(io);
    if (now_seconds < 0) return reportSessionError(error.InvalidWallClock);
    session.markObtained(@intCast(now_seconds));

    const root = resolveSessionRoot(gpa, environ, opts) catch |err| return reportSessionError(err);
    defer gpa.free(root);
    var sessions = atproto_session_std.Sessions.open(gpa, io, root) catch |err| return reportSessionError(err);
    defer sessions.deinit();
    sessions.storeNewPassword(did.slice(), &session) catch |err| return reportSessionError(err);
    if (!opts.quiet) {
        std.debug.print("standard-site: signed in {s} (PDS {s}) with an app password; session stored securely\n", .{ did.slice(), pds_origin.slice() });
    }
    return .success;
}

/// Resolve a user-supplied handle through DNS/HTTPS and require the DID
/// document's `alsoKnownAs` backlink. Stops at the DID document so the
/// app-password path never depends on OAuth authorization-server metadata.
fn resolveVerifiedHandleDocument(
    gpa: std.mem.Allocator,
    io: Io,
    client: atproto_transport.Client,
    handle_text: []const u8,
) !atproto_identity.DidDocument {
    var dns = atproto_dns_std.StdDns.init(io) catch |err| return err;
    const resolved = try atproto_handle.resolve(gpa, dns.client(), client, handle_text);
    const document = try atproto_identity.resolveDidDocument(gpa, client, resolved.did);
    try atproto_identity.requireHandleBacklink(document, resolved.handle);
    return document;
}

/// Resolve the login identity (`--did` or `--handle`) to a DID + PDS origin.
/// The app-password path deliberately stops at the DID document — it never
/// requires the OAuth authorization-server metadata that the interactive flow
/// needs. A handle still requires the bidirectional `alsoKnownAs` backlink.
fn resolveAppPasswordIdentity(
    gpa: std.mem.Allocator,
    io: Io,
    opts: Options,
    client: atproto_transport.Client,
    did: *atproto_identity.Did,
    pds_origin: *atproto_identity.Origin,
) !void {
    if (opts.session_did) |text| {
        did.* = try atproto_identity.Did.parse(text);
        const document = try atproto_identity.resolveDidDocument(gpa, client, did.*);
        pds_origin.* = document.pds_origin;
        return;
    }
    const handle_text = opts.session_handle orelse return error.InvalidDid;
    const document = try resolveVerifiedHandleDocument(gpa, io, client, handle_text);
    did.* = document.did;
    pds_origin.* = document.pds_origin;
}

/// Resolve `--did` or `--handle` to an owned DID string for smoke (and any
/// other command that accepts either identity form). Handle resolution
/// requires the same `alsoKnownAs` backlink as app-password login.
fn resolveConfiguredDid(
    gpa: std.mem.Allocator,
    io: Io,
    opts: Options,
    client: atproto_transport.Client,
) ![]u8 {
    if (opts.session_did) |text| {
        const did = try atproto_identity.Did.parse(text);
        return gpa.dupe(u8, did.slice());
    }
    const handle_text = opts.session_handle orelse return error.InvalidDid;
    const document = try resolveVerifiedHandleDocument(gpa, io, client, handle_text);
    return gpa.dupe(u8, document.did.slice());
}

/// Disable terminal echo on the controlling stdin while a secret is typed,
/// restoring the original attributes afterwards (including on error paths).
/// Best-effort and strictly scoped to interactive terminals: when stdin is
/// not a TTY (e.g. a piped secret file) or the platform has no termios
/// support, the guard is inactive and reading proceeds unchanged. A hard
/// SIGINT mid-prompt is left to the shell's job-control reset, as with most
/// CLI tools.
const EchoGuard = struct {
    active: bool = false,
    original: std.posix.termios = undefined,

    fn init() EchoGuard {
        // The ATProto transport already restricts this command to macOS and
        // Linux; those are also the targets with usable termios here.
        if (comptime builtin.os.tag != .macos and builtin.os.tag != .linux) return .{};
        const original = std.posix.tcgetattr(std.posix.STDIN_FILENO) catch return .{};
        var muted = original;
        muted.lflag.ECHO = false;
        std.posix.tcsetattr(std.posix.STDIN_FILENO, .NOW, muted) catch return .{};
        return .{ .active = true, .original = original };
    }

    fn deinit(self: *EchoGuard) void {
        // Same platform scope as init: no termios outside macOS/Linux.
        if (comptime builtin.os.tag != .macos and builtin.os.tag != .linux) return;
        if (!self.active) return;
        std.posix.tcsetattr(std.posix.STDIN_FILENO, .NOW, self.original) catch {};
        self.active = false;
    }
};

/// Read the app password from stdin: one line on an interactive terminal
/// (echo suppressed), or up to EOF on a pipe/file. The first newline (or end
/// of stream) ends the credential, and empty input is rejected. The caller
/// zeroes and frees the returned slice.
fn readAppPasswordFromStdin(gpa: std.mem.Allocator, io: Io) ![]u8 {
    var echo = EchoGuard.init();
    defer echo.deinit();
    if (echo.active) std.debug.print("Password: ", .{});

    var buffer: [max_app_password_bytes]u8 = undefined;
    var reader = std.Io.File.stdin().reader(io, &buffer);
    defer std.crypto.secureZero(u8, &buffer);
    return readAppPasswordLine(gpa, &reader.interface);
}

/// Extract one credential from `reader`, up to (but excluding) the first
/// newline or end of stream, rejecting empty input. A trailing carriage
/// return is trimmed so both Unix and legacy CRLF terminals work. The
/// returned slice is owned; the caller zeroes and frees it.
fn readAppPasswordLine(gpa: std.mem.Allocator, reader: *std.Io.Reader) ![]u8 {
    const raw = reader.takeDelimiterExclusive('\n') catch |err| switch (err) {
        error.EndOfStream => return error.EmptyPassword,
        error.StreamTooLong => return error.ResponseTooLarge,
        else => return err,
    };
    var end = raw.len;
    if (end > 0 and raw[end - 1] == '\r') end -= 1;
    if (end == 0) return error.EmptyPassword;
    return gpa.dupe(u8, raw[0..end]);
}

/// Map an app-password login failure to a coarse exit code and a human,
/// secret-free message.
fn reportAppPasswordLoginError(err: anyerror) ExitCode {
    const code: ExitCode = switch (err) {
        error.EmptyPassword => .usage,
        error.AuthenticationFailed => .denial,
        error.Timeout => .timeout,
        error.InvalidDid, error.InvalidHandle, error.HandleMismatch, error.UnsupportedDidMethod => .usage,
        error.InvalidJwt, error.InvalidResponse, error.InvalidStatus, error.InvalidContentType, error.SubjectDidMismatch => .compatibility,
        error.SessionRevoked, error.InvalidSessionWire, error.StoreCorrupt, error.WrongDocumentType, error.StoreExists, error.StoreFull, error.StoreIo, error.StoreLocked, error.StoreNotFound, error.StorePermissionDenied, error.StoreUnexpected, error.HomeUnavailable => .session,
        else => .io_error,
    };
    const message: []const u8 = switch (err) {
        error.EmptyPassword => "password cannot be empty; nothing was stored",
        error.HandleMismatch => "the DID document does not name this handle in alsoKnownAs; nothing was stored",
        else => switch (code) {
            .denial => "the PDS rejected the app password or identifier; nothing was stored",
            .compatibility => "the PDS returned an unexpected response; nothing was stored",
            .session => "unable to persist the app-password session; check the session root",
            .usage => "invalid AT Protocol identity for --app-password login",
            else => @errorName(err),
        },
    };
    errPrint("error: standard-site login --app-password: {s}\n", .{message});
    return code;
}

/// `boris standard-site sessions [--session-root PATH]`
///
/// List stored sessions as `did flavor pds` (one line per DID). Flavor is
/// the closed token `oauth` or `app-password`. No secret material is
/// ever rendered.
pub fn runStandardSiteSessions(io: Io, gpa: std.mem.Allocator, opts: Options, environ: *std.process.Environ.Map) ExitCode {
    const root = resolveSessionRoot(gpa, environ, opts) catch |err| return reportSessionError(err);
    defer gpa.free(root);
    var sessions = atproto_session_std.Sessions.open(gpa, io, root) catch |err| return reportSessionError(err);
    defer sessions.deinit();
    const listed = sessions.listEntries() catch |err| return reportSessionError(err);
    defer sessions.deinitListEntries(listed);

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    for (listed) |entry| {
        stdout_writer.interface.print("{s} {s} {s}\n", .{ entry.did, entry.flavor.label(), entry.pds_origin }) catch return .io_error;
    }
    stdout_writer.interface.flush() catch {};
    if (!opts.quiet) {
        std.debug.print("standard-site: {d} stored session{s}\n", .{ listed.len, if (listed.len == 1) "" else "s" });
    }
    return .success;
}

/// `boris standard-site logout (--did DID | --handle HANDLE) [--session-root PATH]`
///
/// Securely erase the stored session for the DID. This only removes the local
/// credential; it never revokes the authorization server session. `--handle`
/// is resolved the same way login resolves it; an unresolvable handle fails
/// closed.
pub fn runStandardSiteLogout(io: Io, gpa: std.mem.Allocator, opts: Options, environ: *std.process.Environ.Map) ExitCode {
    const root = resolveSessionRoot(gpa, environ, opts) catch |err| return reportSessionError(err);
    defer gpa.free(root);

    var owned_did: ?[]u8 = null;
    defer if (owned_did) |bytes| gpa.free(bytes);
    const did_text = if (opts.session_did) |text| text else blk: {
        const transport_std = atproto_transport_std.StdTransport.create(gpa, io) catch |err| {
            errPrint("error: unable to start the ATProto transport: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        defer transport_std.destroy();
        const resolved = resolveConfiguredDid(gpa, io, opts, transport_std.client()) catch |err| {
            errPrint("error: standard-site logout: unable to resolve handle: {s}\n", .{@errorName(err)});
            return .usage;
        };
        owned_did = resolved;
        break :blk resolved;
    };

    var sessions = atproto_session_std.Sessions.open(gpa, io, root) catch |err| return reportSessionError(err);
    defer sessions.deinit();
    const removed = sessions.remove(did_text) catch |err| return reportSessionError(err);
    if (!opts.quiet) {
        if (removed) {
            std.debug.print("standard-site: removed the stored session for {s}\n", .{did_text});
        } else {
            std.debug.print("standard-site: no stored session for {s}\n", .{did_text});
        }
    }
    return .success;
}

/// Map a smoke command's thrown error to an exit code. The session and OAuth
/// surfaces reuse the publish classifier; the smoke-specific precondition and
/// configuration failures map to verification or usage.
fn classifySmokeError(err: anyerror) ExitCode {
    return switch (err) {
        error.NamespaceCollision => .verification,
        error.InvalidNamespace, error.InvalidSiteUrl, error.InvalidIndexerOrigin => .usage,
        else => classifyPublishError(err),
    };
}

/// Map a completed smoke result to an exit code. The result JSON carries the
/// per-phase detail; the exit code is a coarse signal for scripts.
fn smokeResultExitCode(result: *const standard_site_smoke.SmokeResult) ExitCode {
    if (result.overall_passed) return .success;
    if (result.cleanup_status == .failed) return .partial_publication;
    if (result.publication.status == .failed or result.document.status == .failed) return .partial_publication;
    return .verification;
}

/// `boris standard-site smoke --did DID [--namespace NAME] [--surface-url URL]
/// [--indexer URL] [--out PATH] [--session-root PATH]`
///
/// Manual, opt-in live interoperability gate: resolve the test identity,
/// obtain a session (stored then interactive), create a uniquely namespaced
/// publication + document pair, read both back and verify identity, value, and
/// CID, optionally check the served verification surface and observe an
/// indexer (non-normative), then delete exactly the two created rkeys. The
/// result is machine-readable (`boris-live-smoke-result`). The live path is
/// reachable only through this explicit command; no test or CI step invokes
/// it, and the ordinary offline matrix stays authoritative.
pub fn runStandardSiteSmoke(io: Io, gpa: std.mem.Allocator, opts: Options, environ: *std.process.Environ.Map) ExitCode {
    const session_root = resolveSessionRoot(gpa, environ, opts) catch |err| return reportSessionError(err);
    defer gpa.free(session_root);
    const transport_std = atproto_transport_std.StdTransport.create(gpa, io) catch |err| {
        errPrint("error: unable to start the ATProto transport: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer transport_std.destroy();
    const did_owned = resolveConfiguredDid(gpa, io, opts, transport_std.client()) catch |err| {
        errPrint("error: standard-site smoke: unable to resolve identity: {s}\n", .{@errorName(err)});
        return .usage;
    };
    defer gpa.free(did_owned);
    const did_text = did_owned;
    var sessions = atproto_session_std.Sessions.open(gpa, io, session_root) catch |err| return reportSessionError(err);
    defer sessions.deinit();
    const stored = sessions.hasDocument(did_text) catch |err| return reportSessionError(err);
    if (!stored) {
        if (opts.session_handle) |handle| {
            errPrint("error: standard-site smoke: no stored session — run `boris standard-site login --app-password --handle {s}` first\n", .{handle});
        } else {
            errPrint("error: standard-site smoke: no stored session — run `boris standard-site login --app-password --did {s}` first\n", .{did_text});
        }
        return .session;
    }
    var session_provider = SessionProvider{
        .sessions = &sessions,
        .proof_source = .{ .io = io },
        .quiet = opts.quiet,
    };
    const runtime: standard_site_smoke.Runtime = .{
        .io = io,
        .client = transport_std.client(),
        .proofs = session_provider.proof_source.source(),
        .session_ctx = &session_provider,
        .session_fn = SessionProvider.provide,
        .now_fn = standard_site_publish.wallClockSeconds,
    };
    const config: standard_site_smoke.Config = .{
        .did = did_text,
        .namespace = opts.smoke_namespace,
        .site_url = opts.smoke_surface_url,
        .indexer_origin = opts.smoke_indexer_origin,
        .boris_pin = pipeline.compiler_id,
        .oliver_pin = standard_site_publish.oliver_pin,
    };

    var result = standard_site_smoke.smoke(gpa, &runtime, &config) catch |err| {
        const code = classifySmokeError(err);
        errPrint("error: standard-site smoke: {s}\n", .{@errorName(err)});
        return code;
    };
    defer result.deinit(gpa);

    const rendered = standard_site_smoke.renderResult(gpa, &result) catch |err| {
        errPrint("error: unable to render the smoke result: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer gpa.free(rendered);

    if (opts.smoke_out) |out_path| {
        Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = rendered }) catch |err| {
            errPrint("error: unable to write the smoke result: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    } else {
        var stdout_buffer: [4096]u8 = undefined;
        var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
        stdout_writer.interface.writeAll(rendered) catch |err| {
            errPrint("error: unable to write the smoke result: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        stdout_writer.interface.flush() catch |err| {
            errPrint("error: unable to flush the smoke result: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    }

    if (!opts.quiet) {
        const summary = standard_site_smoke.renderHumanSummary(gpa, &result) catch |err| {
            errPrint("error: unable to render the smoke summary: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        defer gpa.free(summary);
        std.debug.print("{s}", .{summary});
    }

    return smokeResultExitCode(&result);
}

/// Owned result of the shared offline projection: the parsed profile (which
/// owns the Standard.site target config) plus the deterministic record
/// projection. `targetConfig()` re-derives the pointer into the owned request.
const StandardSiteProjection = struct {
    request: publication_profile.PublicationRequest,
    projection: standard_site.Projection,

    fn targetConfig(self: *StandardSiteProjection) *standard_site.TargetConfig {
        return &self.request.plan.publication.?.standard_site;
    }

    fn deinit(self: *StandardSiteProjection, gpa: std.mem.Allocator) void {
        self.projection.deinit(gpa);
        self.request.deinit(gpa);
    }
};

/// Shared post-projection step: compute the verification surfaces and take
/// ownership; the caller frees them with `deinitVerificationSurfaces`.
fn buildStandardSiteSurfaces(
    gpa: std.mem.Allocator,
    target_config: *standard_site.TargetConfig,
    projection: *const standard_site.Projection,
    out: *standard_site.VerificationSurfaces,
) ExitCode {
    out.* = standard_site.verificationSurfaces(gpa, target_config, projection) catch |err| {
        errPrint("error: unable to compute verification surfaces: {s}\n", .{@errorName(err)});
        return .content_error;
    };
    return .success;
}

/// HTML-build verification bundle. Pointers in `vctx` alias `proj`/`surfaces`
/// and are valid only while this struct lives.
const HtmlVerification = struct {
    proj: StandardSiteProjection,
    surfaces: standard_site.VerificationSurfaces,
    vctx: standard_site_emit.VerificationContext,

    fn deinit(self: *HtmlVerification, gpa: std.mem.Allocator) void {
        deinitVerificationSurfaces(gpa, &self.surfaces);
        self.proj.deinit(gpa);
    }
};

/// Owns the publication profile so the Nostr head config's slices stay alive
/// for the HTML compile.
const HtmlNostr = struct {
    request: publication_profile.PublicationRequest,
    config: nostr_emit.HeadConfig,

    fn deinit(self: *HtmlNostr, gpa: std.mem.Allocator) void {
        self.request.deinit(gpa);
    }
};

const HtmlProfileMismatch = struct {
    field: []const u8,
    target_name: ?[]const u8 = null,
};

fn sameProfilePath(gpa: std.mem.Allocator, cwd: []const u8, workspace: []const u8, declared: []const u8, selected: []const u8) !bool {
    const planned = try std.fs.path.resolve(gpa, &.{ workspace, declared });
    defer gpa.free(planned);
    const actual = try std.fs.path.resolve(gpa, &.{ cwd, selected });
    defer gpa.free(actual);
    return std.mem.eql(u8, planned, actual);
}

/// Explicit HTML selectors keep `--profile` as a metadata opt-in rather than
/// profile execution. Refuse a build whose profile describes work that the
/// compiler would otherwise silently replace with CLI defaults. Matching
/// CLI declarations keep the existing Standard.site and Nostr opt-ins alive.
fn htmlProfileMismatch(
    gpa: std.mem.Allocator,
    io: Io,
    request: *const publication_profile.PublicationRequest,
    opts: Options,
) !?HtmlProfileMismatch {
    const plan = &request.plan;
    if (plan.ir != null) return .{ .field = "editions.ir" };
    if (plan.rag != null) return .{ .field = "editions.rag" };
    if (plan.context != null) return .{ .field = "editions.context" };

    const cwd = try std.process.currentPathAlloc(io, gpa);
    defer gpa.free(cwd);
    if (!try sameProfilePath(gpa, cwd, request.workspace.root, plan.input, opts.input_dir))
        return .{ .field = "input" };
    if (plan.input_format != switch (opts.input_format) {
        .markdown => publication_profile.InputFormat.markdown,
        .textile => publication_profile.InputFormat.textile,
        .cook => publication_profile.InputFormat.cook,
    }) return .{ .field = "input_format" };

    const selected = opts.targets.items;
    if (plan.targets.len != 1 or selected.len != 1)
        return .{ .field = "targets" };
    for (plan.targets, selected) |declared, cli_target| {
        const name = declared.name;
        if (!std.mem.eql(u8, name, cli_target.name))
            return .{ .field = "name", .target_name = name };
        if (!try sameProfilePath(gpa, cwd, request.workspace.root, declared.output, cli_target.output_dir))
            return .{ .field = "output", .target_name = name };

        const cli_layout = target.effectiveLayout(cli_target, opts.html_layout);
        const profile_layout = if (declared.theme) |theme_root|
            try std.fmt.allocPrint(gpa, "{s}/layouts/main.html", .{theme_root})
        else
            try gpa.dupe(u8, declared.layout orelse "themes/boris/layouts/main.html");
        defer gpa.free(profile_layout);
        if (!try sameProfilePath(gpa, cwd, request.workspace.root, profile_layout, cli_layout))
            return .{ .field = if (declared.theme != null) "theme" else "layout", .target_name = name };
        if (declared.layout_rules.len != cli_target.layout_rules.len)
            return .{ .field = "layout_rules", .target_name = name };
        for (declared.layout_rules, cli_target.layout_rules) |rule, selected_rule| {
            if (!rule.selectorBytesEqual(selected_rule) or
                !try sameProfilePath(gpa, cwd, request.workspace.root, rule.layout_path, selected_rule.layout_path))
                return .{ .field = "layout_rules", .target_name = name };
        }
        if (declared.static) |static| {
            const selected_static = opts.static_dir orelse return .{ .field = "static", .target_name = name };
            if (!try sameProfilePath(gpa, cwd, request.workspace.root, static.dir, selected_static))
                return .{ .field = "static", .target_name = name };
        } else if (opts.static_dir != null) return .{ .field = "static", .target_name = name };
        if (declared.sitemap) |sitemap| {
            if (opts.sitemap_path == null or
                !std.mem.eql(u8, opts.sitemap_path.?, sitemap.path) or
                opts.site_url == null or plan.site == null or plan.site.?.url == null)
                return .{ .field = "sitemap", .target_name = name };
            const selected_url = try rss.normalizedSiteUrl(gpa, opts.site_url.?);
            defer gpa.free(selected_url);
            if (!std.mem.eql(u8, selected_url, plan.site.?.url.?))
                return .{ .field = "sitemap", .target_name = name };
        } else if (opts.sitemap_path != null) return .{ .field = "sitemap", .target_name = name };
        if (declared.rss != null) return .{ .field = "rss", .target_name = name };
        if (declared.head != null) return .{ .field = "head (requires profile-driven HTML)", .target_name = name };
        if (declared.html_profile != null) return .{ .field = "html_profile (requires profile-driven HTML)", .target_name = name };
        if (declared.llms != null) return .{ .field = "llms", .target_name = name };
    }
    if (opts.publication_location) |location| {
        const configured_location = if (plan.publication) |publication| switch (publication) {
            .github_pages => |pages| pages.base_url,
            .standard_site => |site| site.location.base_url,
        } else return .{ .field = "publication" };
        if (!std.mem.eql(u8, location.base_url, configured_location))
            return .{ .field = "publication" };
    }
    if (plan.publication == null or
        (plan.publication.? != .standard_site and
            (plan.nostr == null or !plan.nostr.?.enabled)))
        return .{ .field = "Standard.site or enabled Nostr metadata" };
    return null;
}

/// When `--profile` names a Standard.site target, build the offline
/// projection and surfaces so the HTML compile can emit verification
/// artifacts. A missing profile, or a GitHub Pages profile, is a no-op.
fn loadHtmlVerification(
    io: Io,
    gpa: std.mem.Allocator,
    opts: Options,
    out: *?HtmlVerification,
) ExitCode {
    const profile_path = opts.profile_path orelse return .success;
    var request: publication_profile.PublicationRequest = undefined;
    const load_code = main_profile_loader.loadProfileRequest(gpa, io, profile_path, .{
        .jobs = opts.jobs,
        .incremental = opts.incremental,
        .quiet = opts.quiet,
    }, &request);
    if (load_code != .success) return load_code;
    defer request.deinit(gpa);

    const mismatch = if (opts.profile_driven_html) null else htmlProfileMismatch(gpa, io, &request, opts) catch |err| {
        std.debug.print("error: unable to compare --profile with HTML options: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    if (mismatch) |field| {
        if (field.target_name) |name| {
            std.debug.print(
                "error: --profile HTML target '{s}' declares {s} that conflicts with the selected configuration. Explicit HTML selectors control this build.\n",
                .{ name, field.field },
            );
        } else {
            std.debug.print(
                "error: --profile conflicts with the selected configuration on {s}. Explicit HTML selectors control this build.\n",
                .{field.field},
            );
        }
        if (htmlProfileBuildRefusal(&request.plan) == null) {
            std.debug.print("  Try: {f}\n", .{cli.ProfileCommand{
                .executable = opts.executable,
                .verb = .build,
                .profile_path = profile_path,
            }});
        }
        return .usage;
    }

    const publication = request.plan.publication orelse return .success;
    switch (publication) {
        .standard_site => {},
        .github_pages => return .success,
    }

    var proj: StandardSiteProjection = undefined;
    const proj_code = buildStandardSiteProjection(io, gpa, opts, &proj);
    if (proj_code != .success) return proj_code;
    var surfaces: standard_site.VerificationSurfaces = undefined;
    const surf_code = buildStandardSiteSurfaces(gpa, proj.targetConfig(), &proj.projection, &surfaces);
    if (surf_code != .success) {
        proj.deinit(gpa);
        return surf_code;
    }
    out.* = .{
        .proj = proj,
        .surfaces = surfaces,
        .vctx = undefined,
    };
    if (out.*) |*bundle| {
        bundle.vctx = .{
            .surfaces = &bundle.surfaces,
            .projection = &bundle.proj.projection,
        };
    }
    return .success;
}

/// When `--profile` names an enabled `nostr` section, keep the parsed
/// profile so HTML compile can emit `nostr:naddr` alternate links. A
/// missing profile, or a disabled/absent section, is a no-op.
fn loadHtmlNostr(
    io: Io,
    gpa: std.mem.Allocator,
    opts: Options,
    out: *?HtmlNostr,
) ExitCode {
    const profile_path = opts.profile_path orelse return .success;
    var request: publication_profile.PublicationRequest = undefined;
    const code = main_profile_loader.loadProfileRequest(gpa, io, profile_path, .{
        .jobs = opts.jobs,
        .incremental = opts.incremental,
        .quiet = opts.quiet,
    }, &request);
    if (code != .success) return code;

    const nostr_cfg = request.plan.nostr orelse {
        request.deinit(gpa);
        return .success;
    };
    if (!nostr_cfg.enabled) {
        request.deinit(gpa);
        return .success;
    }

    out.* = .{
        .request = request,
        .config = .{
            .pubkey = nostr_cfg.pubkey,
            .articles = nostr_cfg.articles,
            .relays = nostr_cfg.relays,
        },
    };
    return .success;
}

fn deinitVerificationSurfaces(gpa: std.mem.Allocator, surfaces: *standard_site.VerificationSurfaces) void {
    gpa.free(surfaces.well_known.content);
    if (surfaces.well_known.project_path) |path| gpa.free(path);
    gpa.free(surfaces.well_known.required_public_url);
    for (surfaces.document_links) |link| {
        gpa.free(link.page);
        gpa.free(link.href);
    }
    gpa.free(surfaces.document_links);
}

/// Shared offline prefix for the `standard-site` plan/records/publish commands:
/// read and validate the profile, compile the content tree, and build the
/// deterministic record projection (including the per-page plain-text
/// `textContent` projection). Ownership of `request` and `projection` transfers
/// to `out` on success; every failure prints its diagnostic and returns the
/// matching exit code.
fn buildStandardSiteProjection(io: Io, gpa: std.mem.Allocator, opts: Options, out: *StandardSiteProjection) ExitCode {
    const profile_path = opts.profile_path orelse return .usage;
    var request: publication_profile.PublicationRequest = undefined;
    const load_code = main_profile_loader.loadProfileRequest(gpa, io, profile_path, .{
        .jobs = opts.jobs,
        .incremental = opts.incremental,
        .quiet = opts.quiet,
    }, &request);
    if (load_code != .success) return load_code;
    var transferred = false;
    defer if (!transferred) request.deinit(gpa);

    const target_config = switch (request.plan.publication orelse return reportPublicationPlanConfigError(error.InvalidPublication)) {
        .standard_site => |*config| config,
        .github_pages => {
            errPrint("error: profile targets github-pages; standard-site commands require a standard-site profile\n", .{});
            return .usage;
        },
    };

    // Resolve the profile-relative content root and compile the page set with
    // full validation (duplicate ids, topology, encoding) before any output.
    const content_root = std.fs.path.resolve(gpa, &.{ request.workspace.root, request.plan.input }) catch |err| {
        errPrint("error: unable to resolve content root: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer gpa.free(content_root);

    const input_format: identity.InputFormat = switch (request.plan.input_format) {
        .markdown => identity.InputFormat.markdown,
        .textile => identity.InputFormat.textile,
        .cook => identity.InputFormat.cook,
    };
    var retained_sources = pipeline.RetainedSources.init(gpa);
    defer retained_sources.deinit();
    var result = pipeline.compile(io, gpa, .{
        .content_root = content_root,
        .quiet = opts.quiet,
        .input_format = input_format,
        .retained_sources = &retained_sources,
    }) catch |err| {
        errPrint("error: unable to compile content: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer result.deinit();

    if (!result.ok) {
        pipeline.printDiagnostics(gpa, result.diagnostics.items, opts.quiet) catch {
            return .io_error;
        };
        return switch (result.failure) {
            .io => .io_error,
            .content, .none => .content_error,
        };
    }
    const preloaded_sources = retained_sources.slice();
    std.debug.assert(preloaded_sources.len == result.pages.items.len);

    // Map the compiled page set onto the projection input shape. Output paths
    // are derived from the final entity ids exactly as the scanner does, so
    // the plan's `path` claims match the committed site.
    var input_arena = std.heap.ArenaAllocator.init(gpa);
    defer input_arena.deinit();
    const arena = input_arena.allocator();
    var content_dir = Io.Dir.cwd().openDir(io, content_root, .{}) catch |err| {
        errPrint("error: unable to open the content root for the plain-text projection: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer content_dir.close(io);
    var page_inputs: std.ArrayList(standard_site.PageInput) = .empty;
    defer page_inputs.deinit(gpa);
    for (result.pages.items, 0..) |node, page_idx| {
        const output_path = identity.safeOutputRelativePath(arena, node.id) catch |err| {
            errPrint("error: unable to derive page output path: {s}\n", .{@errorName(err)});
            return .content_error;
        };
        // Deterministic semantic plain-text projection (#480). Populate the
        // record's `textContent` only when it renders cleanly and stays within
        // the record bound; otherwise omit it — never substitute raw source or
        // rendered HTML for the projection.
        const text_content: ?[]const u8 = blk: {
            const source = preloaded_sources[page_idx];
            const text = html_body.renderSourcePlainText(io, gpa, content_dir, &input_arena, source, node.source_path, output_path, .{
                .input_format = input_format,
                .nodes = result.pages.items,
            }) catch break :blk null;
            if (text.len == 0 or text.len > standard_site.max_text_content_bytes) break :blk null;
            break :blk text;
        };
        page_inputs.append(gpa, .{
            .entity_id = node.id,
            .output_path = output_path,
            .title = node.title,
            .status = standardSiteStatus(node.status),
            .published_at = node.published_at,
            .summary = node.summary,
            .tags = node.tags,
            .text_content = text_content,
        }) catch |err| {
            errPrint("error: unable to build page projection: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    }

    var projection = standard_site.project(gpa, .{
        .config = target_config,
        .site_title = if (request.plan.site) |site| site.title else null,
        .pages = page_inputs.items,
    }) catch |err| {
        errPrint("error: unable to project the Standard.site plan: {s}\n", .{@errorName(err)});
        return .content_error;
    };
    defer if (!transferred) projection.deinit(gpa);

    out.* = .{ .request = request, .projection = projection };
    transferred = true;
    return .success;
}

/// `boris standard-site plan --profile PATH [--out PATH]`
///
/// Pure-offline projection: read and validate the profile, compile the content
/// tree, render the deterministic Standard.site plan (publication + document
/// records, `textContent`, exclusions, and verification surfaces), and write it
/// to `--out` or stdout. No discovery, OAuth, transport, or mutation — this is
/// the "inspect exactly what publish will do" surface, and it never reaches the
/// network code path shared with `publish`.
pub fn runStandardSitePlan(io: Io, gpa: std.mem.Allocator, opts: Options) ExitCode {
    var proj: StandardSiteProjection = undefined;
    const code = buildStandardSiteProjection(io, gpa, opts, &proj);
    if (code != .success) return code;
    defer proj.deinit(gpa);
    const target_config = proj.targetConfig();
    const projection = &proj.projection;

    var surfaces: standard_site.VerificationSurfaces = undefined;
    const surf_code = buildStandardSiteSurfaces(gpa, target_config, projection, &surfaces);
    if (surf_code != .success) return surf_code;
    defer deinitVerificationSurfaces(gpa, &surfaces);

    const plan = standard_site.renderPlan(gpa, target_config, projection, &surfaces) catch |err| {
        errPrint("error: unable to render the Standard.site plan: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer gpa.free(plan);

    if (opts.plan_out) |out_path| {
        Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = plan }) catch |err| {
            errPrint("error: unable to write the Standard.site plan: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    } else {
        var stdout_buffer: [4096]u8 = undefined;
        var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
        stdout_writer.interface.writeAll(plan) catch |err| {
            errPrint("error: unable to write the Standard.site plan: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        stdout_writer.interface.flush() catch |err| {
            errPrint("error: unable to flush the Standard.site plan: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    }
    return .success;
}

/// `boris standard-site records --profile PATH [--out PATH]`
///
/// Pure-offline record dump: run the same compile + projection pipeline as
/// `plan`/`publish`, then render the full canonical record payloads (the
/// publication plus every eligible document, including each document's complete
/// `textContent`) for byte-level review. No discovery, OAuth, transport, or
/// mutation — the bytes are exactly what `publish` would PUT.
pub fn runStandardSiteRecords(io: Io, gpa: std.mem.Allocator, opts: Options) ExitCode {
    var proj: StandardSiteProjection = undefined;
    const code = buildStandardSiteProjection(io, gpa, opts, &proj);
    if (code != .success) return code;
    defer proj.deinit(gpa);
    const projection = &proj.projection;

    const records = standard_site.renderRecords(gpa, projection) catch |err| {
        errPrint("error: unable to render the Standard.site records: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer gpa.free(records);

    if (opts.records_out) |out_path| {
        Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = records }) catch |err| {
            errPrint("error: unable to write the Standard.site records: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    } else {
        var stdout_buffer: [4096]u8 = undefined;
        var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
        stdout_writer.interface.writeAll(records) catch |err| {
            errPrint("error: unable to write the Standard.site records: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        stdout_writer.interface.flush() catch |err| {
            errPrint("error: unable to flush the Standard.site records: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    }
    return .success;
}

/// `boris standard-site verify --profile PATH [--dist DIR] [--out PATH]`
///
/// Pure-offline post-build cross-check: render the projection + verification
/// surfaces, then compare the already-emitted artifacts in the built output
/// directory — each eligible page's document head link and the well-known file
/// (or its base-path sideband) — against them byte-for-byte. Any missing or
/// mismatched surface is a verification failure (exit 8) with zero writes and
/// zero network.
pub fn runStandardSiteVerify(io: Io, gpa: std.mem.Allocator, opts: Options) ExitCode {
    var proj: StandardSiteProjection = undefined;
    const code = buildStandardSiteProjection(io, gpa, opts, &proj);
    if (code != .success) return code;
    defer proj.deinit(gpa);
    const target_config = proj.targetConfig();
    const projection = &proj.projection;

    var surfaces: standard_site.VerificationSurfaces = undefined;
    const surf_code = buildStandardSiteSurfaces(gpa, target_config, projection, &surfaces);
    if (surf_code != .success) return surf_code;
    defer deinitVerificationSurfaces(gpa, &surfaces);

    var dist_dir = Io.Dir.cwd().openDir(io, opts.verify_dist, .{}) catch |err| {
        errPrint("error: unable to open the built output directory `{s}` for verification: {s}\n", .{ opts.verify_dist, @errorName(err) });
        return .io_error;
    };
    defer dist_dir.close(io);

    // Well-known (root site) or sideband (base-path) byte cross-check.
    const w = &surfaces.well_known;
    const checked_path: []const u8 = if (w.emittable) w.project_path.? else standard_site_emit.sideband_output_path;
    var well_known_status: standard_site_emit.VerifyWellKnownStatus = .missing;
    {
        const actual = dist_dir.readFileAlloc(io, checked_path, gpa, .unlimited) catch |err| switch (err) {
            error.FileNotFound => null,
            else => {
                errPrint("error: unable to read the well-known surface for verification: {s}\n", .{@errorName(err)});
                return .io_error;
            },
        };
        defer if (actual) |bytes| gpa.free(bytes);
        well_known_status = standard_site_emit.checkWellKnown(w.content, actual);
    }
    var overall_passed = well_known_status == .match;

    // Per-document head-link cross-check against the emitted HTML.
    var doc_results: std.ArrayList(standard_site_emit.VerifyDocumentResult) = .empty;
    defer doc_results.deinit(gpa);
    for (projection.documents) |document| {
        const output_path = document.path[1..]; // strip the leading '/'
        var status: standard_site_emit.VerifyDocumentStatus = .missing;
        {
            const html = dist_dir.readFileAlloc(io, output_path, gpa, .unlimited) catch |err| switch (err) {
                error.FileNotFound => null,
                else => {
                    errPrint("error: unable to read the built page `{s}` for verification: {s}\n", .{ output_path, @errorName(err) });
                    return .io_error;
                },
            };
            defer if (html) |bytes| gpa.free(bytes);
            if (html) |bytes| status = standard_site_emit.checkDocument(document.at_uri, bytes);
        }
        if (status != .verified) overall_passed = false;
        doc_results.append(gpa, .{
            .entity_id = document.entity_id,
            .at_uri = document.at_uri,
            .status = status,
        }) catch |err| {
            errPrint("error: unable to build the verification result: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    }

    const result_bytes = standard_site_emit.renderVerify(gpa, .{
        .status = well_known_status,
        .checked_path = checked_path,
        .required_public_url = w.required_public_url,
    }, doc_results.items) catch |err| {
        errPrint("error: unable to render the verification result: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer gpa.free(result_bytes);

    if (opts.verify_out) |out_path| {
        Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = result_bytes }) catch |err| {
            errPrint("error: unable to write the verification result: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    } else {
        var stdout_buffer: [4096]u8 = undefined;
        var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
        stdout_writer.interface.writeAll(result_bytes) catch |err| {
            errPrint("error: unable to write the verification result: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        stdout_writer.interface.flush() catch |err| {
            errPrint("error: unable to flush the verification result: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    }

    if (!overall_passed) {
        errPrint("error: standard-site verify: the built output does not match the projection (see the result artifact)\n", .{});
        return .verification;
    }
    return .success;
}

/// `boris standard-site publish --profile PATH [--plan PATH] [--out PATH] [--prune]`
///
/// One-shot publish: read and validate the profile, compile the content tree,
/// render the deterministic Standard.site plan, verify the committed plan
/// (when given) byte-for-byte, then discover → authorize → reconcile with the
/// in-memory session. Evidence goes to `--out` or stdout; the human summary
/// goes to stderr; the exit code classifies usage, content, network/system,
/// denial, timeout, compatibility, partial-publication, and verification
/// failures. No build/validate/watch/plan path ever reaches this network code.
pub fn runStandardSitePublish(io: Io, gpa: std.mem.Allocator, opts: Options, environ: *std.process.Environ.Map) ExitCode {
    var proj: StandardSiteProjection = undefined;
    const code = buildStandardSiteProjection(io, gpa, opts, &proj);
    if (code != .success) return code;
    defer proj.deinit(gpa);
    const target_config = proj.targetConfig();
    const projection = &proj.projection;

    var surfaces: standard_site.VerificationSurfaces = undefined;
    const surf_code = buildStandardSiteSurfaces(gpa, target_config, projection, &surfaces);
    if (surf_code != .success) return surf_code;
    defer deinitVerificationSurfaces(gpa, &surfaces);

    const rendered_plan = standard_site.renderPlan(gpa, target_config, projection, &surfaces) catch |err| {
        errPrint("error: unable to render the Standard.site plan: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer gpa.free(rendered_plan);

    // Committed-plan gate: when `--plan` is given, the committed artifact must
    // match the freshly rendered plan byte-for-byte before any network.
    var plan_bytes: []const u8 = rendered_plan;
    var plan_digest: [64]u8 = standard_site_reconcile.sha256HexLower(rendered_plan);
    if (opts.plan_path) |plan_path| {
        const committed = Io.Dir.cwd().readFileAlloc(io, plan_path, gpa, .limited(max_standard_site_plan_bytes + 1)) catch |err| {
            errPrint("error: unable to read the committed Standard.site plan: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        defer gpa.free(committed);
        standard_site_publish.validatePlanMatches(rendered_plan, committed) catch {
            errPrint("error: standard-site publish: committed plan does not match the freshly rendered plan (PlanDrift); re-render and review before publishing\n", .{});
            return .verification;
        };
        plan_bytes = committed;
        plan_digest = standard_site_reconcile.sha256HexLower(committed);
    }

    // Host capabilities: bounded HTTPS transport, native DPoP proofs, the
    // persistent session store, and the wall clock. The session provider
    // reuses a stored session (refreshing when needed) and only opens the
    // browser when no stored session exists.
    const transport_std = atproto_transport_std.StdTransport.create(gpa, io) catch |err| {
        errPrint("error: unable to start the ATProto transport: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer transport_std.destroy();
    const session_root = resolveSessionRoot(gpa, environ, opts) catch |err| return reportSessionError(err);
    defer gpa.free(session_root);
    var sessions = atproto_session_std.Sessions.open(gpa, io, session_root) catch |err| return reportSessionError(err);
    defer sessions.deinit();
    var session_provider = SessionProvider{
        .sessions = &sessions,
        .proof_source = .{ .io = io },
        .quiet = opts.quiet,
    };
    const runtime: standard_site_publish.Runtime = .{
        .io = io,
        .client = transport_std.client(),
        .proofs = session_provider.proof_source.source(),
        .session_ctx = &session_provider,
        .session_fn = SessionProvider.provide,
        .now_fn = standard_site_publish.wallClockSeconds,
    };

    const prune = opts.publish_prune and target_config.prune;
    const bindings = standard_site_reconcile.Bindings{
        .source_commit = opts.source_commit orelse "unknown",
        .boris_pin = pipeline.compiler_id,
        .oliver_pin = standard_site_publish.oliver_pin,
    };

    var evidence = standard_site_publish.publish(
        gpa,
        &runtime,
        target_config,
        projection,
        plan_bytes,
        plan_digest,
        prune,
        bindings,
    ) catch |err| {
        return reportPublishError(err);
    };
    defer evidence.deinit(gpa);

    const evidence_bytes = standard_site_reconcile.renderEvidence(gpa, &evidence) catch |err| {
        errPrint("error: unable to render publish evidence: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer gpa.free(evidence_bytes);

    if (opts.publish_out) |out_path| {
        Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = evidence_bytes }) catch |err| {
            errPrint("error: unable to write publish evidence: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    } else {
        var stdout_buffer: [4096]u8 = undefined;
        var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
        stdout_writer.interface.writeAll(evidence_bytes) catch |err| {
            errPrint("error: unable to write publish evidence: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        stdout_writer.interface.flush() catch |err| {
            errPrint("error: unable to flush publish evidence: {s}\n", .{@errorName(err)});
            return .io_error;
        };
    }

    if (!opts.quiet) {
        const summary = standard_site_publish.renderHumanSummary(gpa, &evidence) catch |err| {
            errPrint("error: unable to render the publish summary: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        defer gpa.free(summary);
        std.debug.print("{s}", .{summary});
    }

    if (!evidence.overall_passed) {
        errPrint("error: standard-site publish: some records failed; the evidence records exactly what landed\n", .{});
        return .partial_publication;
    }
    return .success;
}

fn standardSiteStatus(text: ?[]const u8) standard_site.Status {
    if (text) |value| {
        if (std.mem.eql(u8, value, "published")) return .published;
        if (std.mem.eql(u8, value, "archived")) return .archived;
        if (std.mem.eql(u8, value, "draft")) return .draft;
    }
    return .none;
}

/// Offline Nostr NIP-23 signing: `boris nostr sign`.
///
/// Reads the plan artifact, reads the secret key exactly once from stdin
/// (64 hex digits or a NIP-19 `nsec`), signs every article, and writes the
/// signed-event bundle to `--out` or stdout. It opens no socket, contacts no
/// relay, and never publishes. The secret never enters argv, the profile, the
/// environment, diagnostics, or any artifact.
pub fn runNostrSign(io: Io, gpa: std.mem.Allocator, opts: Options) ExitCode {
    if (opts.nostr_auth_session) {
        const code = nostr_auth_session.supervise(io, gpa, opts.nostr_plan_path.?, opts.nostr_bundle_path.?, opts.nostr_report_out) catch |err| {
            // No raw signer/parser error text or key input crosses output.
            const reason: []const u8 = switch (@as(anyerror, err)) {
                error.LaunchFailed => "launch-failed",
                error.ChannelLost => "signer-unavailable",
                error.SessionInvalid => "session-invalid",
                error.Malformed => "malformed",
                error.CustodyUnavailable => "custody-unavailable",
                error.Timeout => "session-timeout",
                error.InvalidKey, error.IdentityMismatch => "identity-refused",
                else => "session-refused",
            };
            errPrint("error: Nostr authentication session refused ({s})\n", .{reason});
            return switch (@as(anyerror, err)) {
                error.InvalidKey, error.IdentityMismatch => .content_error,
                error.InvalidAuth, error.UnsupportedPlatform, error.InvalidPlanSchema, error.InvalidBundle => .usage,
                else => .io_error,
            };
        };
        return @fromBackingInt(@intCast(code));
    }
    const plan_path = opts.nostr_plan_path orelse return .usage;
    const plan_bytes = Io.Dir.cwd().readFileAlloc(
        io,
        plan_path,
        gpa,
        .limited(nostr_sign.max_plan_bytes + 1),
    ) catch |err| switch (err) {
        error.StreamTooLong => {
            errPrint("error: plan artifact exceeds the {d}-byte bound\n", .{nostr_sign.max_plan_bytes});
            return .usage;
        },
        else => {
            errPrint("error: unable to read the plan artifact: {s}\n", .{@errorName(err)});
            return .io_error;
        },
    };
    defer gpa.free(plan_bytes);

    var prior_owned: ?[]u8 = null;
    defer if (prior_owned) |prior| gpa.free(prior);
    if (opts.nostr_prior_path) |prior_path| {
        prior_owned = Io.Dir.cwd().readFileAlloc(
            io,
            prior_path,
            gpa,
            .limited(nostr_sign.max_plan_bytes + 1),
        ) catch |err| switch (err) {
            error.StreamTooLong => {
                errPrint("error: prior signed bundle exceeds the {d}-byte bound\n", .{nostr_sign.max_plan_bytes});
                return .usage;
            },
            else => {
                errPrint("error: unable to read the prior signed bundle: {s}\n", .{@errorName(err)});
                return .io_error;
            },
        };
    }

    // The secret key is read once from stdin, bounded, and zeroed best-effort
    // after use. The trim accepts surrounding whitespace; an empty line is a
    // refusal, never a silent empty key.
    var stdin_buffer: [nostr_sign.max_secret_bytes + 2]u8 = undefined;
    defer std.crypto.secureZero(u8, &stdin_buffer);
    var stdin_reader = std.Io.File.stdin().reader(io, &stdin_buffer);
    const raw_key = stdin_reader.interface.takeDelimiter('\n') catch |err| switch (err) {
        error.StreamTooLong => {
            errPrint("error: secret key on stdin exceeds the {d}-byte bound\n", .{nostr_sign.max_secret_bytes});
            return .usage;
        },
        error.ReadFailed => {
            errPrint("error: unable to read the secret key from stdin\n", .{});
            return .io_error;
        },
    };
    const key = std.mem.trim(u8, raw_key orelse "", " \t\r\n");
    if (key.len == 0) {
        errPrint("error: empty secret key on stdin (pipe hex or nsec; never argv, profile, or environment)\n", .{});
        return .usage;
    }

    var result = nostr_sign.run(io, gpa, .{
        .plan = plan_bytes,
        .key = key,
        .created_at = opts.nostr_created_at,
        .prior = prior_owned,
    }) catch |err| {
        errPrint("error: signing failed: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer result.deinit();

    if (result.diagnostics.items.len > 0) {
        pipeline.printDiagnostics(gpa, result.diagnostics.items, opts.quiet) catch return .io_error;
    }

    const bundle = result.bundle orelse return .content_error;

    if (opts.nostr_out_path) |out_path| {
        Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = bundle }) catch |err| {
            errPrint("error: unable to write the signed-event bundle: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        if (!opts.quiet) {
            std.debug.print("ok: wrote signed-event bundle to {s}\n", .{out_path});
        }
        return .success;
    }

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    stdout_writer.interface.writeAll(bundle) catch |err| {
        errPrint("error: unable to write the signed-event bundle: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    stdout_writer.interface.flush() catch |err| {
        errPrint("error: unable to flush the signed-event bundle: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    if (!opts.quiet) {
        std.debug.print("ok: wrote signed-event bundle to stdout\n", .{});
    }
    return .success;
}

/// Online Nostr publication: `boris nostr publish --plan PLAN --bundle BUNDLE`.
///
/// Reads the plan artifact and its signed-event bundle, verifies the bundle
/// against the plan (digest, expected pubkey, event ids, signatures — nothing
/// is sent before verification), then sends the exact signed events to each
/// configured relay over RFC-6455 WebSocket. Every relay interaction is
/// bounded and produces per-relay evidence; the run always reaches a
/// complete/partial/failed/incomplete verdict, and the canonical report is
/// written to `--out` or stdout. The secret never enters this command.
pub fn runNostrPublish(io: Io, gpa: std.mem.Allocator, opts: Options) ExitCode {
    const plan_path = opts.nostr_plan_path orelse return .usage;
    const bundle_path = opts.nostr_bundle_path orelse return .usage;

    const plan_bytes = Io.Dir.cwd().readFileAlloc(
        io,
        plan_path,
        gpa,
        .limited(nostr_sign.max_plan_bytes + 1),
    ) catch |err| switch (err) {
        error.StreamTooLong => {
            errPrint("error: plan artifact exceeds the {d}-byte bound\n", .{nostr_sign.max_plan_bytes});
            return .usage;
        },
        else => {
            errPrint("error: unable to read the plan artifact: {s}\n", .{@errorName(err)});
            return .io_error;
        },
    };
    defer gpa.free(plan_bytes);

    const bundle_bytes = Io.Dir.cwd().readFileAlloc(
        io,
        bundle_path,
        gpa,
        .limited(nostr_sign.max_plan_bytes + 1),
    ) catch |err| switch (err) {
        error.StreamTooLong => {
            errPrint("error: signed bundle exceeds the {d}-byte bound\n", .{nostr_sign.max_plan_bytes});
            return .usage;
        },
        else => {
            errPrint("error: unable to read the signed bundle: {s}\n", .{@errorName(err)});
            return .io_error;
        },
    };
    defer gpa.free(bundle_bytes);

    var channel: ?nostr_auth_ipc.Channel = null;
    if (opts.nostr_auth_pipes) {
        if (comptime !nostr_auth_ipc.supported) {
            errPrint("error: private auth descriptors are unsupported on this platform\n", .{});
            return .usage;
        }
        channel = nostr_auth_ipc.Channel.init(io, 3, 4) catch {
            errPrint("error: invalid private auth descriptors\n", .{});
            return .usage;
        };
        var arena_state = std.heap.ArenaAllocator.init(gpa);
        defer arena_state.deinit();
        const plan = nostr_publish.preflight(gpa, arena_state.allocator(), plan_bytes, bundle_bytes) catch {
            errPrint("error: private auth preflight refused\n", .{});
            return .usage;
        };
        const declaration = plan.delivery.auth orelse return .usage;
        var plan_digest: [64]u8 = undefined;
        var bundle_digest: [64]u8 = undefined;
        @import("nostr.zig").digestHex(plan_bytes, &plan_digest);
        @import("nostr.zig").digestHex(bundle_bytes, &bundle_digest);
        nostr_auth_session.childBegin(&channel.?, gpa, .{ .plan_digest = &plan_digest, .bundle_digest = &bundle_digest, .nips_revision = nostr_auth.revision, .pubkey = plan.author.expected_pubkey, .relays = declaration.relays, .timeout_ms = plan.delivery.timeout_ms }) catch {
            errPrint("error: private auth handshake refused\n", .{});
            return .io_error;
        };
    }
    var result = runNostrPublishGuarded(io, gpa, .{
        .plan = plan_bytes,
        .bundle = bundle_bytes,
        .auth_channel = if (channel) |*c| c else null,
    }) catch |err| {
        errPrint("error: publishing failed: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer result.deinit();
    if (channel) |*c| {
        c.send(gpa, nostr_auth.Finish{}, nostr_auth.Deadline.after(io, nostr_auth.teardown_ms)) catch return .io_error;
    }

    if (result.diagnostics.items.len > 0) {
        pipeline.printDiagnostics(gpa, result.diagnostics.items, opts.quiet) catch return .io_error;
    }

    const report = result.report orelse return if (result.usage_refusal) .usage else .content_error;

    if (opts.nostr_out_path) |out_path| {
        Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = report }) catch |err| {
            errPrint("error: unable to write the publish report: {s}\n", .{@errorName(err)});
            return .io_error;
        };
        if (!opts.quiet) {
            const label: []const u8 = if (result.classification) |c| c.jsonName() else "?";
            std.debug.print("ok: wrote publish report ({s}) to {s}\n", .{ label, out_path });
        }
        return .success;
    }

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    stdout_writer.interface.writeAll(report) catch |err| {
        errPrint("error: unable to write the publish report: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    stdout_writer.interface.flush() catch |err| {
        errPrint("error: unable to flush the publish report: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    if (!opts.quiet) {
        const label: []const u8 = if (result.classification) |c| c.jsonName() else "?";
        std.debug.print("ok: wrote publish report ({s}) to stdout\n", .{label});
    }
    return .success;
}

fn runNostrPublishGuarded(io: Io, gpa: std.mem.Allocator, options: nostr_publish.Options) !nostr_publish.Result {
    const channel = options.auth_channel orelse return nostr_publish.run(io, gpa, options);
    const U = union(enum) { publish: anyerror!nostr_publish.Result, lost: anyerror!void };
    var slots: [2]U = undefined;
    var select: Io.Select(U) = .init(io, &slots);
    defer while (select.cancel()) |pending| {
        if (pending == .publish) {
            if (pending.publish) |value| {
                var cleanup = value;
                cleanup.deinit();
            } else |_| {}
        }
    };
    try select.concurrent(.publish, nostr_publish.run, .{ io, gpa, options });
    try select.concurrent(.lost, nostr_auth_ipc.Channel.monitor, .{channel});
    const result = try select.await();
    return switch (result) {
        .publish => |value| value,
        .lost => error.ChannelLost,
    };
}
/// Deterministic provenance-rich AI context export (same compile + graph validation as IR/RAG).
pub fn runContext(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    const context_dir = opts.context_dir orelse "context";

    var result = context.run(io, gpa, .{
        .content_root = opts.input_dir,
        .out_dir = context_dir,
        .quiet = opts.quiet,
        .input_format = opts.input_format,
        .scope = opts.scope,
        .split_size = opts.split_size,
        .timings = recorder,
    }) catch |err| switch (err) {
        error.EmptyTargetDirectory,
        error.TargetOutputCollision,
        error.TargetOutputSymlink,
        error.WorkspaceEscape,
        => {
            errPrint("error: invalid target configuration: {s}\n", .{@errorName(err)});
            return .usage;
        },
        error.InvalidScope, error.OversizedBlock => {
            errPrint("error: export projection failed: {s}\n", .{@errorName(err)});
            return .content_error;
        },
        else => {
            errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
            return .io_error;
        },
    };
    defer result.deinit();

    if (result.compile.diagnostics.items.len > 0) {
        pipeline.printDiagnostics(gpa, result.compile.diagnostics.items, opts.quiet) catch {
            return .io_error;
        };
    }

    if (result.ok()) {
        if (!opts.quiet) {
            // The full validated graph count (may exceed the selected page
            // set under `--scope`); the bundle log labels the selected count
            // (#406).
            std.debug.print("ok: wrote context bundle under {s} ({d} graph page(s))\n", .{ context_dir, result.compile.pages.items.len });
        }
        return .success;
    }

    return switch (result.compile.failure) {
        .io => .io_error,
        .content, .none => .content_error,
    };
}

/// Deterministic community `llms.txt` export using the shared validated graph.
pub fn runLlms(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    const out_path = opts.llms_path orelse "llms.txt";
    var result = llms.run(io, gpa, .{
        .content_root = opts.input_dir,
        .out_path = out_path,
        .quiet = opts.quiet,
        .input_format = opts.input_format,
        .publication_location = if (opts.publication_location) |*location| location else null,
        .timings = recorder,
    }) catch |err| {
        if (mapPathError(err)) |code| return code;
        errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer result.deinit();
    if (result.compile.diagnostics.items.len > 0) {
        pipeline.printDiagnostics(gpa, result.compile.diagnostics.items, opts.quiet) catch return .io_error;
    }
    if (result.ok()) {
        if (!opts.quiet) std.debug.print("ok: wrote llms.txt under {s} ({d} page(s))\n", .{ out_path, result.compile.pages.items.len });
        return .success;
    }
    return switch (result.compile.failure) {
        .io => .io_error,
        .content, .none => .content_error,
    };
}

/// Deterministic RSS 2.0 export using the shared validated graph.
pub fn runRss(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    const out_path = opts.rss_path orelse "rss.xml";
    var result = rss.run(io, gpa, .{
        .content_root = opts.input_dir,
        .out_path = out_path,
        .site_url = opts.site_url orelse return .usage,
        .title = opts.rss_title orelse return .usage,
        .description = opts.rss_description orelse return .usage,
        .limit = opts.rss_limit,
        .quiet = opts.quiet,
        .input_format = opts.input_format,
        .publication_location = if (opts.publication_location) |*location| location else null,
        .timings = recorder,
    }) catch |err| {
        if (mapPathError(err)) |code| return code;
        switch (err) {
            error.InvalidSiteUrl, error.InvalidLimit, error.AbsolutePath => {
                errPrint("error: invalid RSS configuration: {s}\n", .{@errorName(err)});
                return .usage;
            },
            error.PublicationLocationMismatch => {
                errPrint("error: RSS publication URL does not match the declared Pages location\n", .{});
                return .content_error;
            },
            error.InvalidXml => {
                errPrint("error: RSS projection validation failed: {s}\n", .{@errorName(err)});
                return .content_error;
            },
            else => {
                errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
                return .io_error;
            },
        }
    };
    defer result.deinit();
    if (result.compile.diagnostics.items.len > 0) {
        pipeline.printDiagnostics(gpa, result.compile.diagnostics.items, opts.quiet) catch return .io_error;
    }
    if (result.ok()) {
        if (!opts.quiet) std.debug.print("ok: wrote RSS 2.0 feed to {s} ({d} page(s))\n", .{ out_path, result.compile.pages.items.len });
        return .success;
    }
    return switch (result.compile.failure) {
        .io => .io_error,
        .content, .none => .content_error,
    };
}

/// Read-only graph analysis. This intentionally calls pipeline.compile rather
/// than pipeline.run, so no IR/RAG/HTML artifacts or cache manifests publish.
pub fn runIntelligence(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    var result = pipeline.compile(io, gpa, .{
        .content_root = opts.input_dir,
        .quiet = true,
        .input_format = opts.input_format,
        .timings = recorder,
    }) catch |err| {
        errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer result.deinit();

    if (!result.ok) {
        pipeline.printDiagnostics(gpa, result.diagnostics.items, opts.quiet) catch return .io_error;
        return switch (result.failure) {
            .io => .io_error,
            .content, .none => .content_error,
        };
    }

    var pages: std.ArrayList(intelligence.Page) = .empty;
    defer pages.deinit(gpa);
    pages.ensureTotalCapacity(gpa, result.pages.items.len) catch return .io_error;
    for (result.pages.items) |page| {
        pages.appendAssumeCapacity(.{
            .id = page.id,
            .parent = page.parent,
            .source_path = page.source_path,
            .status = page.status,
            .published_at = page.published_at,
        });
    }

    var edges: std.ArrayList(intelligence.Edge) = .empty;
    defer edges.deinit(gpa);
    edges.ensureTotalCapacity(gpa, result.edges.items.len) catch return .io_error;
    for (result.edges.items) |edge| {
        edges.appendAssumeCapacity(.{
            .from = .{ .type = @fromBackingInt(@intCast(@backingInt(edge.from.type))), .value = edge.from.value },
            .to = .{ .type = @fromBackingInt(@intCast(@backingInt(edge.to.type))), .value = edge.to.value },
            .kind = edge.kind,
        });
    }

    var requested: ?intelligence.Endpoint = null;
    if (opts.command == .impact) {
        const id = opts.impact_id orelse return .usage;
        var found = false;
        for (pages.items) |page| {
            if (std.mem.eql(u8, page.id, id)) {
                found = true;
                break;
            }
        }
        if (found) {
            requested = .{ .type = .page, .value = id };
        } else {
            // Source endpoints are not page records, but they are part of
            // the frozen dependency graph and are valid impact roots.
            for (result.edges.items) |edge| {
                const matches_source =
                    (edge.from.type == .source and std.mem.eql(u8, edge.from.value, id)) or
                    (edge.to.type == .source and std.mem.eql(u8, edge.to.value, id));
                if (matches_source) {
                    found = true;
                    break;
                }
            }
        }
        if (!found) {
            errPrint("error: impact target not found: {s}\n", .{id});
            return .usage;
        }
        if (requested == null) requested = .{ .type = .source, .value = id };
    }

    const freshness: ?intelligence.FreshnessPolicy = if (opts.command == .check and opts.as_of != null and opts.max_age_days != null)
        .{ .as_of = opts.as_of.?, .max_age_days = opts.max_age_days.? }
    else
        null;

    var report = intelligence.analyze(gpa, pages.items, edges.items, .{
        .impact = requested,
        .freshness = freshness,
    }) catch |err| {
        errPrint("error: analysis failed: {s}\n", .{@errorName(err)});
        return .io_error;
    };
    defer report.deinit();

    const rendered = if (opts.analysis_format == .json)
        renderAnalysisJson(gpa, opts, result.pages.items, result.edges.items, &report) catch return .io_error
    else
        renderAnalysisHuman(gpa, opts, result.pages.items, &report) catch return .io_error;
    defer gpa.free(rendered);

    if (opts.analysis_report) |path| {
        Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = rendered }) catch |err| {
            errPrint("error: failed to write report {s}: {s}\n", .{ path, @errorName(err) });
            return .io_error;
        };
    } else {
        std.debug.print("{s}", .{rendered});
    }

    // `check` is CI-useful by default: findings are informational unless a
    // check-only `--fail-on-*` flag opts into treating its finding class as a
    // content failure (#1023). The report bytes never depend on policy.
    if (opts.command == .check and checkPolicyFailed(opts, report.findings.items)) {
        return .content_error;
    }
    return .success;
}

/// Map each opted-in `--fail-on-*` flag to its finding class; absent flags
/// leave every finding informational.
fn checkPolicyFailed(opts: Options, findings: []const intelligence.Finding) bool {
    for (findings) |finding| {
        const fatal = switch (finding.code) {
            .unreferenced_page => opts.fail_on_unreferenced,
            .unlinked_page => opts.fail_on_unlinked,
            .flat_graph => opts.fail_on_flat_graph,
            .zero_includes => opts.fail_on_zero_includes,
            .zero_relations => opts.fail_on_zero_relations,
            .draft_page => opts.fail_on_draft,
            .stale_page => opts.fail_on_stale,
            .fan_in_hotspot => false,
        };
        if (fatal) return true;
    }
    return false;
}

const HtmlProfileBuildRefusal = struct {
    declaration: []const u8,
    target_name: ?[]const u8 = null,
};

/// The declaration checks shared by profile-driven builds and selector
/// recovery hints. Watch and input overrides add their own constraints.
fn htmlProfileBuildRefusal(plan: *const publication_profile.PublicationPlan) ?HtmlProfileBuildRefusal {
    const editions_hint = ". This HTML coordinator executes only the declared HTML targets";
    if (plan.ir != null) return .{ .declaration = "editions.ir" ++ editions_hint };
    if (plan.rag != null) return .{ .declaration = "editions.rag" ++ editions_hint };
    if (plan.context != null) return .{ .declaration = "editions.context" ++ editions_hint };

    if (plan.targets.len == 0) return .{ .declaration = "no HTML targets" };
    if (plan.targets.len > 1) {
        for (plan.targets) |t| {
            if (t.sitemap != null or t.static != null)
                return .{ .declaration = "sitemap or static on a multi-target site. These settings currently require a single HTML target" };
        }
    }
    for (plan.targets) |t| {
        if (t.rss != null and (t.head == null or !t.head.?.value.enabled or plan.targets.len != 1))
            return .{
                .target_name = t.name,
                .declaration = "rss. Single-target RSS requires the head declaration with enabled=true (docs/contracts/head-metadata.md)",
            };
        if (t.llms != null)
            return .{ .target_name = t.name, .declaration = "llms. This HTML coordinator cannot execute llms exports" };
    }
    if (plan.publication != null and plan.targets.len > 1)
        return .{ .declaration = "publication on a multi-target site. Publication metadata currently requires a single HTML target" };

    for (plan.targets) |t| {
        if (t.sitemap != null and (plan.site == null or plan.site.?.url == null))
            return .{ .target_name = t.name, .declaration = "sitemap without site.url" };
    }
    return null;
}

/// Map normalized profile intent onto the existing HTML coordinator. Reject
/// unsupported entries before any target is written; validation uses the same
/// mapping and stops at the canonical zero-write prepublication boundary.
fn runHtmlProfile(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    var request: publication_profile.PublicationRequest = undefined;
    const load_code = main_profile_loader.loadProfileRequest(gpa, io, opts.profile_path.?, .{
        .input = opts.profile_input_override,
        .input_format = if (opts.profile_input_format_override) |format| switch (format) {
            .markdown => .markdown,
            .textile => .textile,
            .cook => .cook,
        } else null,
        .quiet = opts.quiet,
    }, &request);
    if (load_code != .success) return load_code;
    defer request.deinit(gpa);
    const plan = &request.plan;

    if (htmlProfileBuildRefusal(plan)) |refusal| {
        if (refusal.target_name) |name| {
            errPrint("error: --profile target '{s}' declares {s}\n", .{ name, refusal.declaration });
        } else {
            errPrint("error: --profile declares {s}\n", .{refusal.declaration});
        }
        return .usage;
    }
    if (plan.publication) |publication| {
        if (publication == .standard_site and opts.watch) {
            errPrint("error: --profile declares standard-site publication; watch cannot refresh its verification projection (use build --profile)\n", .{});
            return .usage;
        }
        if (publication == .standard_site and
            (opts.profile_input_override != null or opts.profile_input_format_override != null))
        {
            errPrint("error: --profile standard-site verification does not support input or input_format overrides\n", .{});
            return .usage;
        }
    }
    // Resolve filesystem roots against the selected workspace. Layouts retain
    // their strict relative grammar and are opened through the workspace dir.
    const workspace = request.workspace.root;
    var config_arena = std.heap.ArenaAllocator.init(gpa);
    defer config_arena.deinit();
    const config = config_arena.allocator();
    var specs: std.ArrayList(target.TargetSpec) = .empty;
    for (plan.targets) |*declared| {
        const output = std.fs.path.resolve(config, &.{ workspace, declared.output }) catch return .io_error;
        const profile_layout: []const u8 = if (declared.theme) |theme_root|
            std.fmt.allocPrint(config, "{s}/layouts/main.html", .{theme_root}) catch return .io_error
        else
            (declared.layout orelse "themes/boris/layouts/main.html");
        specs.append(config, .{
            .name = declared.name,
            .output_dir = output,
            .layout_path = profile_layout,
            .layout_rules = declared.layout_rules,
            .html_profile = declared.html_profile,
            .head = if (declared.head) |*head| &head.value else null,
            .feed = if (declared.rss) |feed| .{
                .path = feed.path,
                .title = plan.site.?.title.?,
                .description = plan.site.?.description.?,
                .limit = feed.limit,
            } else null,
        }) catch return .io_error;
    }

    // Single-target sitemap/static/site metadata map through; multi-target
    // profiles already refused them above.
    var sitemap_path: ?[]const u8 = null;
    var static_dir: ?[]const u8 = null;
    var site_url: ?[]const u8 = null;
    if (plan.targets.len == 1) {
        const declared = plan.targets[0];
        if (declared.sitemap) |s| {
            // Profile sitemap paths are target-relative — the same semantics
            // as the CLI flag's output-root-relative path — so the declared
            // value passes through verbatim (never workspace-joined; the
            // sitemap path grammar rejects absolute paths).
            sitemap_path = s.path;
        }
        if (declared.static) |s| {
            static_dir = std.fs.path.resolve(config, &.{ workspace, s.dir }) catch return .io_error;
        }
    }
    if (sitemap_path != null) if (plan.site) |site| {
        site_url = site.url;
    };

    const content_root = std.fs.path.resolve(config, &.{ workspace, plan.input }) catch |err| {
        errPrint("error: unable to resolve content root: {s}\n", .{@errorName(err)});
        return .io_error;
    };

    var effective = opts;
    effective.profile_driven_html = true;
    effective.profile_workspace_root = workspace;
    effective.input_dir = content_root;
    effective.input_format = switch (plan.input_format) {
        .markdown => .markdown,
        .textile => .textile,
        .cook => .cook,
    };
    effective.targets = .{ .items = specs.items, .capacity = specs.capacity, .pointer_stability = .{} };
    effective.html_dir = profile_report_out_dir(specs.items);
    effective.html_layout = target.effectiveLayout(specs.items[0], default_layout);
    effective.sitemap_path = sitemap_path;
    effective.static_dir = static_dir;
    effective.site_url = site_url;
    if (plan.publication) |publication| {
        effective.publication_location = switch (publication) {
            .github_pages => |location| location,
            .standard_site => |site| .{
                .base_url = site.location.base_url,
                .origin = site.location.origin,
                .base_path = site.location.base_path,
                .site_kind = .custom_domain,
            },
        };
    }
    if (opts.command == .validate) {
        effective.incremental = false;
        effective.jobs = 1;
    }
    return runHtml(io, gpa, effective, recorder);
}

/// Report metadata names the would-be output root: the profile's first
/// declared target output (the slice is sorted by name) when present.
fn profile_report_out_dir(targets: []const target.TargetSpec) []const u8 {
    return if (targets.len > 0) targets[0].output_dir else default_html;
}

pub fn runValidate(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    const layout_path = opts.html_layout;
    const out_dir = opts.html_dir orelse default_html;

    var report_collector: ?diag.Collector = null;
    if (opts.report_path != null) report_collector = diag.Collector.init(gpa, io);
    defer if (report_collector) |*c| c.deinit();
    const collector_ptr: ?*diag.Collector = if (report_collector) |*c| c else null;

    compile.validateHtmlSiteMulti(io, gpa, opts.targets.items, .{
        .content_root = opts.input_dir,
        .layout_path = layout_path,
        .quiet = opts.quiet,
        .input_format = opts.input_format,
        .sitemap_path = opts.sitemap_path,
        .static_dir = opts.static_dir,
        .site_url = opts.site_url,
        .publication_location = if (opts.publication_location) |*location| location else null,
        .allow_markdown_literals = opts.allow_markdown_links,
        .timings = recorder,
        .diagnostics = collector_ptr,
    }) catch |err| {
        const code = mapHtmlError(err, opts.input_dir);
        appendEscapedDiagnostic(collector_ptr, err, code);
        writeHtmlReport(io, gpa, opts, collector_ptr, false, out_dir, false);
        return code;
    };

    if (!opts.quiet) {
        std.debug.print("ok: validation passed for {d} target(s)\n", .{opts.targets.items.len});
    }
    writeHtmlReport(io, gpa, opts, collector_ptr, true, out_dir, false);
    return .success;
}

/// Append one diagnostic for a compile error that escaped as a bare exit-code
/// mapping (usage / I/O classes), so the machine-readable report still
/// explains the nonzero exit even when the failing phase had no structured
/// diagnostic of its own. Skipped when the collector already holds an error
/// diagnostic: a phase that emitted its own structured error (parse, graph,
/// layout) must not be shadowed by, or duplicated with, the generic fallback
/// (#829).
fn appendEscapedDiagnostic(collector: ?*diag.Collector, err: anyerror, code: ExitCode) void {
    if (collector) |c| {
        if (diag.countErrors(c.list.items) > 0) return;
        c.append(.{
            .severity = .error_,
            .code = if (code == .usage) .EUSAGE else .EIO,
            .message = @errorName(err),
            .remediation = if (code == .usage)
                "Check the command line (run boris --help for the full option list)"
            else
                "Check that the input and output paths exist and are accessible",
        });
    }
}

/// Write the HTML-path diagnostics report (`--report PATH`) deterministically
/// on success and failure. Never changes the exit code or stderr text.
///
/// `include_proof` gates the proofPack mirror (#741): only a run that just
/// committed target evidence may attribute verdicts to itself. Validate never
/// publishes, and failed builds must not inherit `_boris/proof/` left in the
/// output directory by an earlier successful run.
fn writeHtmlReport(
    io: Io,
    gpa: std.mem.Allocator,
    opts: Options,
    collector: ?*diag.Collector,
    ok: bool,
    out_dir: []const u8,
    include_proof: bool,
) void {
    const path = opts.report_path orelse return;
    const c = collector orelse return;
    diag.sortDiagnostics(c.list.items);
    // Mirror publication-check verdicts into the report when this run
    // committed target evidence (#741). Any read/parse failure simply omits
    // the section; the arena frees everything after rendering.
    var proof_arena = std.heap.ArenaAllocator.init(gpa);
    defer proof_arena.deinit();
    const proof = if (include_proof) readProofSection(io, proof_arena.allocator(), out_dir) else null;
    const rendered = html_report.renderHtmlReportVcs(gpa, pipeline.compiler_id, vcs_revision, .{
        .ok = ok,
        .content_root = opts.input_dir,
        .out_dir = out_dir,
        .diagnostics = c.list.items,
        .proof = proof,
    }) catch return;
    defer gpa.free(rendered);
    Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = rendered }) catch |err| {
        errPrint("error: failed to write report {s}: {s}\n", .{ path, @errorName(err) });
    };
}

/// Read `<out_dir>/_boris/proof/checks.json` and mirror its per-check
/// verdicts for the `--report` proofPack section (#741). All allocations go
/// to the caller-owned arena; any structural surprise yields null so the
/// report stays valid without the section.
fn readProofSection(io: Io, arena: std.mem.Allocator, out_dir: []const u8) ?html_report.ProofSection {
    const path = std.fmt.allocPrint(arena, "{s}/{s}", .{ out_dir, publication_checks.output_path }) catch return null;
    const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(4 * 1024 * 1024)) catch return null;
    var parsed = std.json.parseFromSlice(std.json.Value, arena, bytes, .{}) catch return null;
    if (parsed.value != .object) return null;
    const checks_val = parsed.value.object.get("checks") orelse return null;
    if (checks_val != .array) return null;
    const items = checks_val.array.items;
    const checks = arena.alloc(html_report.ProofCheck, items.len) catch return null;
    var count: usize = 0;
    for (items) |item| {
        if (item != .object) return null;
        const id = item.object.get("id") orelse return null;
        const status = item.object.get("status") orelse return null;
        if (id != .string or status != .string) return null;
        checks[count] = .{ .id = id.string, .status = status.string };
        count += 1;
    }
    return .{
        .path = publication_checks.output_path,
        .checks = checks[0..count],
    };
}

fn renderAnalysisHuman(
    gpa: std.mem.Allocator,
    opts: Options,
    pages: []const pipeline.PageEntry,
    report: *const intelligence.Report,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try appendFmt(&out, gpa, "Documentation Intelligence ({s})\n", .{@tagName(opts.command)});
    try appendFmt(&out, gpa, "pages: {d} (roots {d}, satellites {d})\n", .{ report.summary.pages, report.summary.roots, report.summary.satellites });
    try appendFmt(&out, gpa, "source endpoints: {d}\n", .{report.summary.source_endpoints});
    const ec = report.summary.edge_counts;
    try appendFmt(&out, gpa, "edge counts (incoming/outgoing): pages parent {d}/{d}, include {d}/{d}, reference {d}/{d}; sources parent {d}/{d}, include {d}/{d}, reference {d}/{d}\n", .{
        ec.incoming.pages.parent,      ec.outgoing.pages.parent,
        ec.incoming.pages.include,     ec.outgoing.pages.include,
        ec.incoming.pages.reference,   ec.outgoing.pages.reference,
        ec.incoming.sources.parent,    ec.outgoing.sources.parent,
        ec.incoming.sources.include,   ec.outgoing.sources.include,
        ec.incoming.sources.reference, ec.outgoing.sources.reference,
    });
    try appendFmt(&out, gpa, "unreferenced pages: {d}\nhotspots: {d}\n", .{ report.summary.unreferenced_pages, report.summary.hotspots });
    if (opts.command == .impact) {
        try appendFmt(&out, gpa, "impact ({s}):\n", .{opts.impact_id.?});
        for (report.impact.items) |endpoint| try appendFmt(&out, gpa, "  {s}: {s}\n", .{ @tagName(endpoint.type), endpoint.value });
    }
    if (report.findings.items.len > 0) {
        try out.appendSlice(gpa, "findings:\n");
        for (report.findings.items) |finding| {
            try appendFmt(&out, gpa, "  {s}: {s}", .{ @tagName(finding.code), finding.endpoint.value });
            if (finding.count > 0) try appendFmt(&out, gpa, " ({d})", .{finding.count});
            try out.append(gpa, '\n');
        }
    }
    _ = pages;
    return out.toOwnedSlice(gpa);
}

fn appendFmt(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !void {
    const rendered = try std.fmt.allocPrint(gpa, fmt, args);
    defer gpa.free(rendered);
    try buf.appendSlice(gpa, rendered);
}

const BufferWriter = struct {
    buf: *std.ArrayList(u8),
    gpa: std.mem.Allocator,

    pub fn writeAll(self: *@This(), bytes: []const u8) !void {
        try self.buf.appendSlice(self.gpa, bytes);
    }
};

fn renderAnalysisJson(
    gpa: std.mem.Allocator,
    opts: Options,
    pages: []const pipeline.PageEntry,
    edges: []const pipeline.DependencyEdge,
    report: *const intelligence.Report,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var w = BufferWriter{ .buf = &out, .gpa = gpa };
    try w.writeAll("{\n  \"format\": \"boris-documentation-intelligence\",\n  \"schemaVersion\": \"0.2.0\",\n  \"compiler\": ");
    try json_out.writeString(&out, gpa, pipeline.compiler_id);
    try w.writeAll(",\n  \"input\": ");
    try json_out.writeString(&out, gpa, opts.input_dir);
    try w.writeAll(",\n  \"summary\": {\n    \"pages\": ");
    try json_out.writeUsize(&out, gpa, report.summary.pages);
    try w.writeAll(",\n    \"roots\": ");
    try json_out.writeUsize(&out, gpa, report.summary.roots);
    try w.writeAll(",\n    \"satellites\": ");
    try json_out.writeUsize(&out, gpa, report.summary.satellites);
    try w.writeAll(",\n    \"sourceEndpoints\": ");
    try json_out.writeUsize(&out, gpa, report.summary.source_endpoints);
    try w.writeAll(",\n    \"edgeCounts\": {\n      \"incoming\": {\n        \"pages\": {\"parent\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.incoming.pages.parent);
    try w.writeAll(", \"include\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.incoming.pages.include);
    try w.writeAll(", \"reference\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.incoming.pages.reference);
    try w.writeAll("},\n        \"sources\": {\"parent\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.incoming.sources.parent);
    try w.writeAll(", \"include\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.incoming.sources.include);
    try w.writeAll(", \"reference\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.incoming.sources.reference);
    try w.writeAll("}\n      },\n      \"outgoing\": {\n        \"pages\": {\"parent\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.outgoing.pages.parent);
    try w.writeAll(", \"include\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.outgoing.pages.include);
    try w.writeAll(", \"reference\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.outgoing.pages.reference);
    try w.writeAll("},\n        \"sources\": {\"parent\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.outgoing.sources.parent);
    try w.writeAll(", \"include\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.outgoing.sources.include);
    try w.writeAll(", \"reference\": ");
    try json_out.writeUsize(&out, gpa, report.summary.edge_counts.outgoing.sources.reference);
    try w.writeAll("}\n      }\n    }");
    try w.writeAll(",\n    \"unreferencedPages\": ");
    try json_out.writeUsize(&out, gpa, report.summary.unreferenced_pages);
    try w.writeAll(",\n    \"hotspots\": ");
    try json_out.writeUsize(&out, gpa, report.summary.hotspots);
    try w.writeAll("\n  },\n  \"nodes\": [");
    for (pages, 0..) |page, i| {
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{\"type\":\"page\",\"id\":");
        try json_out.writeString(&out, gpa, page.id);
        try w.writeAll(",\"sourcePath\":");
        try json_out.writeString(&out, gpa, page.source_path);
        try w.writeAll(",\"parent\":");
        if (page.parent) |parent| try json_out.writeString(&out, gpa, parent) else try json_out.writeNull(&out, gpa);
        try w.writeAll("}");
    }
    try w.writeAll("],\n  \"edges\": [");
    for (edges, 0..) |edge, i| {
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{\"from\":{\"type\":");
        try json_out.writeString(&out, gpa, @tagName(edge.from.type));
        try w.writeAll(",\"value\":");
        try json_out.writeString(&out, gpa, edge.from.value);
        try w.writeAll("},\"to\":{\"type\":");
        try json_out.writeString(&out, gpa, @tagName(edge.to.type));
        try w.writeAll(",\"value\":");
        try json_out.writeString(&out, gpa, edge.to.value);
        try w.writeAll("},\"kind\":");
        try json_out.writeString(&out, gpa, edge.kind);
        try w.writeAll("}");
    }
    try w.writeAll("],\n  \"sourceLocations\": [");
    for (pages, 0..) |page, i| {
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{\"type\":\"page\",\"value\":");
        try json_out.writeString(&out, gpa, page.id);
        try w.writeAll(",\"sourcePath\":");
        try json_out.writeString(&out, gpa, page.source_path);
        try w.writeAll(",\"line\":1,\"column\":1}");
    }
    try w.writeAll("],\n  \"pages\": [");
    for (pages, 0..) |page, i| {
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{\"id\":");
        try json_out.writeString(&out, gpa, page.id);
        try w.writeAll(",\"parent\":");
        if (page.parent) |parent| try json_out.writeString(&out, gpa, parent) else try json_out.writeNull(&out, gpa);
        try w.writeAll("}");
    }
    try w.writeAll("],\n  \"sources\": [");
    var source_names: std.ArrayList([]const u8) = .empty;
    defer source_names.deinit(gpa);
    for (edges) |edge| {
        if (edge.to.type != .source) continue;
        var exists = false;
        for (source_names.items) |name| {
            if (std.mem.eql(u8, name, edge.to.value)) {
                exists = true;
                break;
            }
        }
        if (!exists) try source_names.append(gpa, edge.to.value);
    }
    std.mem.sort([]const u8, source_names.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);
    for (source_names.items, 0..) |source, i| {
        if (i > 0) try w.writeAll(",");
        try json_out.writeString(&out, gpa, source);
    }
    try w.writeAll("],\n  \"findings\": [");
    for (report.findings.items, 0..) |finding, i| {
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{\"code\":");
        try json_out.writeString(&out, gpa, @tagName(finding.code));
        try w.writeAll(",\"type\":");
        try json_out.writeString(&out, gpa, @tagName(finding.endpoint.type));
        try w.writeAll(",\"value\":");
        try json_out.writeString(&out, gpa, finding.endpoint.value);
        try w.writeAll(",\"count\":");
        try json_out.writeUsize(&out, gpa, finding.count);
        try w.writeAll(",\"sourcePath\":");
        var finding_source: ?[]const u8 = null;
        if (finding.endpoint.type == .page) {
            for (pages) |page| {
                if (std.mem.eql(u8, page.id, finding.endpoint.value)) {
                    finding_source = page.source_path;
                    break;
                }
            }
        }
        if (finding_source) |source| try json_out.writeString(&out, gpa, source) else try json_out.writeNull(&out, gpa);
        try w.writeAll(",\"line\":");
        if (finding_source != null) try json_out.writeUsize(&out, gpa, 1) else try json_out.writeNull(&out, gpa);
        try w.writeAll(",\"column\":");
        if (finding_source != null) try json_out.writeUsize(&out, gpa, 1) else try json_out.writeNull(&out, gpa);
        try w.writeAll("}");
    }
    try w.writeAll("],\n  \"impact\": ");
    if (opts.command == .impact) {
        try w.writeAll("[");
        for (report.impact.items, 0..) |endpoint, i| {
            if (i > 0) try w.writeAll(",");
            try w.writeAll("{\"type\":");
            try json_out.writeString(&out, gpa, @tagName(endpoint.type));
            try w.writeAll(",\"value\":");
            try json_out.writeString(&out, gpa, endpoint.value);
            try w.writeAll("}");
        }
        try w.writeAll("]");
    } else try json_out.writeNull(&out, gpa);
    try w.writeAll(",\n  \"diagnostics\": []\n}\n");
    return out.toOwnedSlice(gpa);
}

/// Optional deterministic RAG export (same compile + graph.validate as IR).
pub fn runRag(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    const rag_dir = opts.rag_dir orelse default_rag;

    var result = rag.run(io, gpa, .{
        .content_root = opts.input_dir,
        .out_dir = rag_dir,
        .system_docs_dir = "docs/rag/system",
        .quiet = opts.quiet,
        .input_format = opts.input_format,
        .scope = opts.scope,
        .split_size = opts.split_size,
        .bundles_only = opts.bundles_only,
        .complete = opts.complete,
        // #781: the complete-corpus catalog meta records the binary's baked
        // vcs revision.
        .vcs_revision = vcs_revision,
        .timings = recorder,
    }) catch |err| switch (err) {
        error.EmptyTargetDirectory,
        error.TargetOutputCollision,
        error.TargetOutputSymlink,
        error.WorkspaceEscape,
        => {
            errPrint("error: invalid target configuration: {s}\n", .{@errorName(err)});
            return .usage;
        },
        error.InvalidScope, error.OversizedBlock, error.SeparatorCollision => {
            errPrint("error: export projection failed: {s}\n", .{@errorName(err)});
            return .content_error;
        },
        else => {
            errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
            return .io_error;
        },
    };
    defer result.deinit();

    if (result.diagnostics().len > 0) {
        pipeline.printDiagnostics(gpa, result.diagnostics(), opts.quiet) catch {
            return .io_error;
        };
    }

    if (result.ok()) {
        if (!opts.quiet) {
            if (result.stats.complete) {
                std.debug.print("ok: wrote complete RAG corpus under {s} ({d} page(s), {d} catalog entries)\n", .{ rag_dir, result.stats.content_pages, result.stats.catalog_entries });
            } else {
                std.debug.print(
                    \\ok: wrote RAG working context under {s}
                    \\  Selected pages: {d} / {d}
                    \\  Structural context: {d} parent page(s), {d} semantic neighbor(s)
                    \\  System context: {d} seed(s)
                    \\  Upload files ({d}):
                    \\
                , .{
                    rag_dir,
                    result.stats.selected_pages,
                    result.stats.graph_pages,
                    result.stats.structural_parent_count,
                    result.stats.semantic_neighbor_count,
                    result.stats.system_docs,
                    result.stats.pack_count,
                });
                for (result.stats.pack_paths) |pack_path| {
                    std.debug.print("    {s}\n", .{pack_path});
                }
                std.debug.print(
                    \\  Approximate upload bytes: {d}
                    \\  Approximate tokens: {d}
                    \\  Non-upload sidecar: manifest.json ({d} file)
                    \\
                    \\
                , .{
                    result.stats.approximate_bytes,
                    result.stats.approximate_tokens,
                    result.stats.sidecar_count,
                });
            }
        }
        return .success;
    }

    return switch (result.compile.failure) {
        .io => .io_error,
        .content, .none => .content_error,
    };
}

/// HTML site render via the Oliver-backed seam + whiteboard arena (default CLI path).
/// Add the watch roots shared by the HTML publish daemon and the zero-write
/// validation daemon (`validate --watch`, #647): the content root plus every
/// unique layout parent (global `--html-layout` and per-target overrides and
/// rules), with theme roots watched whole so footer and asset edits produce
/// events (#59).
fn addWatchRoots(io: Io, gpa: std.mem.Allocator, opts: Options, watcher: *watch.PollingWatcher) !void {
    const layout_path = opts.html_layout;
    try watcher.addRoot(opts.input_dir);

    // Static passthrough directory (#804): watch it whole so edits produce
    // rebuild events; only when it exists (a missing dir is reported by the
    // compile itself with the full fail-loud diagnostic).
    if (opts.static_dir) |static_dir| {
        if (Io.Dir.cwd().statFile(io, static_dir, .{})) |_| {
            if (!std.mem.eql(u8, static_dir, opts.input_dir)) {
                try watcher.addRoot(static_dir);
            }
        } else |_| {}
    }

    // Watch unique layout parent directories (global + per-target overrides).
    var layout_roots: std.StringHashMapUnmanaged(void) = .empty;
    defer layout_roots.deinit(gpa);
    const add_layout_root = struct {
        fn go(w: *watch.PollingWatcher, map: *std.StringHashMapUnmanaged(void), gpa_: std.mem.Allocator, layout: []const u8, input_dir: []const u8, workspace: ?[]const u8) !void {
            const resolved = if (workspace) |root| try std.fs.path.resolve(gpa_, &.{ root, layout }) else null;
            defer if (resolved) |path| gpa_.free(path);
            const lp = resolved orelse layout;
            // A managed theme root owns `layouts/`, optional `footer.html` and
            // `assets/`. Watch the whole root, not just the layout's parent:
            // footer and referenced asset bytes are page-fingerprint inputs
            // (F9.1), so edits under `<theme>/assets/` must produce events or
            // `--watch` serves stale output (#59). scanFiles is recursive, so
            // this also covers `layouts/`; a missing dir scans to nothing.
            if (theme_mod.themeRootFromLayoutPath(lp)) |theme_root| {
                if (std.mem.eql(u8, theme_root, input_dir)) return; // content root covers it
                const t_gop = try map.getOrPut(gpa_, theme_root);
                if (!t_gop.found_existing) {
                    try w.addRoot(theme_root);
                }
                return;
            }
            // Bare filename (no dirname) — watch the file via its parent only when
            // that parent is not the whole cwd (which would scan .git/dist every poll).
            // Prefer not adding "." when content is already watched under input_dir.
            const dir = std.fs.path.dirname(lp) orelse {
                // Layout sits at repo root as a bare name: do not addRoot(".") —
                // the layout file is still picked up if it lives under a watched root;
                // otherwise watch only that single path's parent when it equals input_dir.
                if (std.mem.eql(u8, input_dir, ".") or std.mem.eql(u8, input_dir, "./")) {
                    return; // content root already covers cwd
                }
                return; // skip cwd-wide layout root (issue #18)
            };
            // Skip layout parent if it is already covered by content root.
            if (std.mem.eql(u8, dir, input_dir)) return;
            const gop = try map.getOrPut(gpa_, dir);
            if (!gop.found_existing) {
                try w.addRoot(dir);
            }
        }
    }.go;
    try add_layout_root(watcher, &layout_roots, gpa, layout_path, opts.input_dir, opts.profile_workspace_root);
    for (opts.targets.items) |t| {
        if (t.layout_path) |lp| {
            try add_layout_root(watcher, &layout_roots, gpa, lp, opts.input_dir, opts.profile_workspace_root);
        }
        for (t.layout_rules) |rule| {
            try add_layout_root(watcher, &layout_roots, gpa, rule.layout_path, opts.input_dir, opts.profile_workspace_root);
        }
    }
}

/// `validate --watch` (#647): the zero-write validation daemon. Reuses the
/// watch coordinator with the validate action — the same debounce/coalescing,
/// ignore rules, and signal handlers — but every cycle runs the one-shot
/// `validate` preflight instead of an HTML publish. Writes nothing except the
/// optional `--report` file; exits 0 on SIGINT/SIGTERM.
fn runValidateWatch(io: Io, gpa: std.mem.Allocator, opts: Options) ExitCode {
    var watcher = watch.PollingWatcher.init(gpa, io);
    defer watcher.deinit();

    addWatchRoots(io, gpa, opts, &watcher) catch |err| {
        return mapWatchHtmlError(opts, err);
    };

    var coord = watch.WatchCoordinator.init(gpa, io, opts, watcher.watcher(), vcs_revision) catch |err| {
        return mapWatchHtmlError(opts, err);
    };
    defer coord.deinit();

    coord.run() catch |err| {
        return mapWatchHtmlError(opts, err);
    };
    return .success;
}

pub fn runHtml(io: Io, gpa: std.mem.Allocator, opts: Options, recorder: ?*timings.Recorder) ExitCode {
    if (opts.profile_driven_html and opts.profile_workspace_root == null)
        return runHtmlProfile(io, gpa, opts, recorder);
    const html_dir = opts.html_dir orelse default_html;

    const layout_path = opts.html_layout;

    var html_verification: ?HtmlVerification = null;
    defer if (html_verification) |*bundle| bundle.deinit(gpa);
    const verify_code = loadHtmlVerification(io, gpa, opts, &html_verification);
    if (verify_code != .success) return verify_code;
    const verification: ?*const standard_site_emit.VerificationContext = if (html_verification) |*bundle| &bundle.vctx else null;

    var html_nostr: ?HtmlNostr = null;
    defer if (html_nostr) |*bundle| bundle.deinit(gpa);
    const nostr_code = loadHtmlNostr(io, gpa, opts, &html_nostr);
    if (nostr_code != .success) return nostr_code;
    const nostr_head: ?*const nostr_emit.HeadConfig = if (html_nostr) |*bundle| &bundle.config else null;

    if (opts.watch) {
        var watcher = watch.PollingWatcher.init(gpa, io);
        defer watcher.deinit();

        addWatchRoots(io, gpa, opts, &watcher) catch |err| {
            return mapWatchHtmlError(opts, err);
        };

        var coord = watch.WatchCoordinator.init(gpa, io, opts, watcher.watcher(), vcs_revision) catch |err| {
            return mapWatchHtmlError(opts, err);
        };
        defer coord.deinit();
        coord.recorder = recorder;
        coord.nostr_head = nostr_head;

        coord.run() catch |err| {
            return mapWatchHtmlError(opts, err);
        };

        return .success;
    }

    var report_collector: ?diag.Collector = null;
    if (opts.report_path != null) report_collector = diag.Collector.init(gpa, io);
    defer if (report_collector) |*c| c.deinit();
    const collector_ptr: ?*diag.Collector = if (report_collector) |*c| c else null;

    if (opts.targets.items.len > 0) {
        _ = compile.compileHtmlSiteMulti(io, gpa, opts.targets.items, .{
            .workspace_root = opts.profile_workspace_root,
            .validation_only = opts.command == .validate,
            .content_root = opts.input_dir,
            .layout_path = layout_path,
            .incremental = opts.incremental,
            .refresh_evidence = opts.refresh_evidence,
            .quiet = opts.quiet,
            .jobs = opts.jobs,
            .input_format = opts.input_format,
            .sitemap_path = opts.sitemap_path,
            .static_dir = opts.static_dir,
            .site_url = opts.site_url,
            .publication_location = if (opts.publication_location) |*location| location else null,
            .allow_markdown_literals = opts.allow_markdown_links,
            // #781: the Proof Pack pair records the binary's baked revision.
            .vcs_revision = vcs_revision,
            .timings = recorder,
            .diagnostics = collector_ptr,
            .standard_site_verification = verification,
            .nostr_head = nostr_head,
        }) catch |err| {
            const code = mapHtmlError(err, opts.input_dir);
            appendEscapedDiagnostic(collector_ptr, err, code);
            writeHtmlReport(io, gpa, opts, collector_ptr, false, html_dir, false);
            return code;
        };

        if (!opts.quiet) {
            // Canonical order + effective paths (parse already sorts by name).
            std.debug.print("ok: {s} for {d} target(s):\n", .{
                if (opts.command == .validate) "validation passed" else "wrote HTML",
                opts.targets.items.len,
            });
            target.printTargetConfigLines(opts.targets.items, layout_path);
            // Publication-check verdict per target (#840): committed evidence
            // read back as a best-effort chrome line.
            for (if (opts.command == .validate) &.{} else opts.targets.items) |spec| {
                if (publication_touches.checksVerdictLine(gpa, io, spec.name, spec.output_dir)) |line| {
                    defer gpa.free(line);
                    std.debug.print("  {s}\n", .{line});
                }
            }
        }
    } else {
        const stats = compile.compileHtmlSite(io, gpa, .{
            .content_root = opts.input_dir,
            .dist_dir = html_dir,
            .layout_path = layout_path,
            .incremental = opts.incremental,
            .refresh_evidence = opts.refresh_evidence,
            .quiet = opts.quiet,
            .jobs = opts.jobs,
            .input_format = opts.input_format,
            .sitemap_path = opts.sitemap_path,
            .static_dir = opts.static_dir,
            .site_url = opts.site_url,
            .publication_location = if (opts.publication_location) |*location| location else null,
            .allow_markdown_literals = opts.allow_markdown_links,
            // #781: the Proof Pack pair records the binary's baked revision.
            .vcs_revision = vcs_revision,
            .timings = recorder,
            .diagnostics = collector_ptr,
            .standard_site_verification = verification,
            .nostr_head = nostr_head,
        }) catch |err| {
            const code = mapHtmlError(err, opts.input_dir);
            appendEscapedDiagnostic(collector_ptr, err, code);
            writeHtmlReport(io, gpa, opts, collector_ptr, false, html_dir, false);
            return code;
        };

        if (!opts.quiet) {
            std.debug.print("ok: wrote HTML under {s} ({d} page(s))\n", .{ html_dir, stats.pages_written });
        }
    }
    // Only a single-output build may read committed evidence at this exact
    // path: either zero targets (internal single-`--html-dir` invocation) or
    // exactly one target whose output directory IS the report directory from
    // this successful run. Multi-target runs publish _boris/proof/ under
    // each target directory, so an aggregate out_dir would hold foreign or
    // stale state (#741).
    const include_proof = opts.command != .validate and
        (opts.targets.items.len == 0 or
            (opts.targets.items.len == 1 and
                std.mem.eql(u8, opts.targets.items[0].output_dir, html_dir)));
    writeHtmlReport(io, gpa, opts, collector_ptr, true, html_dir, include_proof);
    return .success;
}

/// Map a watch-mode failure to an exit code. Under `--watch-json` the
/// coordinator already streamed the failure as a `build-failed`/`watch-error`
/// NDJSON event, so diagnostic text stays suppressed through the outer error
/// mapping: stderr remains exclusively NDJSON (docs/contracts/watch-mode.md).
fn mapWatchHtmlError(opts: Options, err: anyerror) ExitCode {
    const prior = diag.text_suppressed.load(.unordered);
    if (opts.watch_json) diag.text_suppressed.store(true, .unordered);
    defer diag.text_suppressed.store(prior, .unordered);
    return mapHtmlError(err, opts.input_dir);
}

/// Map HTML compile failures to process exit codes.
/// Target configuration / path isolation → 2; content/layout/component → 1;
/// missing content root and I/O → 3.
///
/// Every branch that explains a failure prints unconditionally. `--quiet`
/// suppresses progress and success output, never the reason for a nonzero
/// exit; branches that print nothing here do so because the compiler already
/// emitted a structured diagnostic, not because the caller asked for silence.
fn mapHtmlError(
    err: anyerror,
    input_root: []const u8,
) ExitCode {
    switch (err) {
        // Target configuration / path isolation — usage (exit 2), not I/O.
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
        // The compile layer emits the cause itself — prose when unsuppressed
        // plus a structured diagnostic for --report/--watch-json — for every
        // error in this set. Re-printing here doubled the message on ordinary
        // builds and appended non-JSON prose after build-failed on
        // --watch-json (#1035).
        => return .usage,
        // Graph/include/wiki/component failures (and multi-target wrap) already print
        // structured diagnostics on the HTML path; re-printing @errorName only doubles noise.
        error.GraphValidationFailed,
        error.IncludeFailed,
        error.ReferenceFailed,
        error.ComponentFailed,
        error.SitemapDuplicateUrl,
        error.SitemapUrlLimitExceeded,
        error.SitemapSizeLimitExceeded,
        error.PublicationLocationMismatch,
        // The content-asset path already emitted the structured EASSET diagnostic
        // for rejected active SVGs; re-printing only doubles noise.
        error.AssetUnsafeSvg,
        // The output link audit already emitted structured route diagnostics;
        // classify the invalid publication as a content failure.
        error.LinkAuditFailed,
        // Multi-target wrap can mix content and I/O; prefer content for graph/include
        // failures already printed, but treat pure layout load I/O as exit 3 via FileNotFound etc.
        error.MultiTargetCompilationFailed,
        => return .content_error,
        // The HTML loader already emitted the structured ETEXTILE / ECOOKLANG
        // diagnostic for the adapter refusals; the xhtml refusal's page-context
        // diagnostic is emitted at render time (#1122).
        error.TextileFailed,
        error.CooklangFailed,
        error.RawHtmlNotXmlWellFormed,
        error.InputFormatMismatch,
        => return .content_error,
        error.MultiTargetIoFailed => {
            errPrint("error: one or more HTML targets failed due to I/O or a system error\n", .{});
            return .io_error;
        },
        // Missing content root keeps the EIO exit class but names the probed
        // path, matching the IR pipeline's diagnostic wording, so a wrong-cwd
        // invocation reads as an invocation problem (#779).
        error.ContentDirMissing => {
            errPrint("error: content root \"{s}\" not found or not a directory\n", .{input_root});
            errPrint("remediation: create the content directory or pass --input=DIR\n", .{});
            return .io_error;
        },
        // The target commit is already visible when publication checks fail;
        // compile.zig emits the explicit "publication committed" diagnostic.
        error.PublicationChecksFailed => return .io_error,
        // The target, inventory, and checks report are already committed when
        // claims derivation fails; compile.zig emits the explicit "publication
        // committed" diagnostic for this evidence layer as well.
        error.PublicationClaimsFailed => return .io_error,
        error.PublicationTouchesFailed => return .io_error,
        // The target and all four evidence reports are already committed when
        // Proof Pack generation fails; compile.zig emits the explicit
        // "publication committed" diagnostic for this presentation layer.
        error.PublicationProofPackFailed => return .io_error,
        error.ParseFailed,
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
        error.ThemeRootMissing,
        error.InvalidThemePath,
        error.AssetBackslashName,
        error.ThemeSymlink,
        error.FooterSymlink,
        error.FooterInvalidUtf8,
        => {
            errPrint("error: content or layout failure: {s}\n", .{@errorName(err)});
            return .content_error;
        },
        else => {
            errPrint("error: I/O or system failure: {s}\n", .{@errorName(err)});
            return .io_error;
        },
    }
}

/// Pure dispatch used by tests (injectable runner; no process.Init required).
pub fn runArgs(args: []const []const u8) u8 {
    var runner: SilentRunner = .{};
    return cli.runArgs(args, &runner);
}

/// Zig 0.17 entry: main receives `std.process.Init` (gpa, arena, io, …).
pub fn main(init: std.process.Init) u8 {
    const cold = init.arena.allocator();

    const args_z = init.minimal.args.toSlice(cold) catch {
        errPrint("error: failed to read process arguments\n", .{});
        return ExitCode.io_error.int();
    };

    var args_list: std.ArrayList([]const u8) = .empty;
    defer args_list.deinit(cold);
    args_list.ensureTotalCapacity(cold, args_z.len) catch {
        errPrint("error: out of memory parsing arguments\n", .{});
        return ExitCode.io_error.int();
    };
    for (args_z) |a| {
        args_list.appendAssumeCapacity(a);
    }

    const runner: ProdRunner = .{
        .gpa = init.gpa,
        .io = init.io,
        .environ = init.environ_map,
    };
    return cli.runArgs(args_list.items, &runner);
}

// --- main-level exit-code mapping tests ------------------------------------

/// Silent runner for CLI-only tests: no help/version/usage/pipeline I/O.
const SilentRunner = struct {
    pipeline_calls: usize = 0,

    pub fn printVersion(self: *@This()) void {
        _ = self;
    }

    pub fn printHelp(self: *@This()) void {
        _ = self;
    }

    pub fn reportUsage(self: *@This(), err: cli.ParseError, bad_arg: ?[]const u8, detail: *const cli.ParseErrorDetail) void {
        _ = self;
        _ = @errorName(err);
        _ = bad_arg;
        _ = detail;
    }

    pub fn run(self: *@This(), opts: Options) ExitCode {
        _ = opts;
        self.pipeline_calls += 1;
        return .success;
    }
};

test "renderBuildInfoJson: closed shape, stable key order, base version" {
    // #776: the provenance document must never leak into the compiler id and
    // must keep a fixed key order for downstream consumers.
    const bytes = try renderBuildInfoJson(std.testing.allocator);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(std.mem.startsWith(u8, bytes, "{\"format\": \"boris-build-info\""));
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"version\": \"boris/2026.12.3\"") != null);
    const version_pos = std.mem.indexOf(u8, bytes, "\"version\"").?;
    const vcs_pos = std.mem.indexOf(u8, bytes, "\"vcsRevision\"").?;
    try std.testing.expect(version_pos < vcs_pos);
    // Ends with exactly one newline (one-line stdout document).
    try std.testing.expect(bytes[bytes.len - 1] == '\n');
    try std.testing.expect(bytes[bytes.len - 2] != '\n');
}

test "runArgs: documented exit code mapping" {
    var runner: SilentRunner = .{};

    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{ "boris", "--help" }, &runner));
    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{ "boris", "-h" }, &runner));
    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{ "boris", "--version" }, &runner));
    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{ "boris", "-V" }, &runner));
    try std.testing.expectEqual(@as(usize, 0), runner.pipeline_calls);

    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{"boris"}, &runner));
    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{ "boris", "--quiet" }, &runner));
    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{ "boris", "--no-rag" }, &runner));
    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{ "boris", "--rag" }, &runner));
    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{ "boris", "--rag-dir", "x" }, &runner));
    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{ "boris", "--html" }, &runner));
    try std.testing.expectEqual(@as(u8, 0), cli.runArgs(&.{ "boris", "--html-dir", "x" }, &runner));
    try std.testing.expect(runner.pipeline_calls >= 7);

    const before = runner.pipeline_calls;
    try std.testing.expectEqual(@as(u8, 2), cli.runArgs(&.{ "boris", "--rag", "--no-rag" }, &runner));
    try std.testing.expectEqual(@as(u8, 2), cli.runArgs(&.{ "boris", "--rag", "--out", "x" }, &runner));
    try std.testing.expectEqual(@as(u8, 2), cli.runArgs(&.{ "boris", "--no-rag", "--rag-dir", "x" }, &runner));
    try std.testing.expectEqual(@as(u8, 2), cli.runArgs(&.{ "boris", "--html", "--rag" }, &runner));
    try std.testing.expectEqual(@as(u8, 2), cli.runArgs(&.{ "boris", "--html", "--out", "x" }, &runner));
    try std.testing.expectEqual(@as(u8, 2), cli.runArgs(&.{ "boris", "--html-dir", "d", "--rag-dir", "r" }, &runner));
    try std.testing.expectEqual(@as(u8, 2), cli.runArgs(&.{ "boris", "--unknown" }, &runner));
    try std.testing.expectEqual(@as(u8, 2), cli.runArgs(&.{ "boris", "--input" }, &runner));
    try std.testing.expectEqual(@as(u8, 2), cli.runArgs(&.{ "boris", "positional" }, &runner));
    try std.testing.expectEqual(before, runner.pipeline_calls);
}

test "ExitCode contract surface" {
    try std.testing.expectEqual(@as(u8, 0), ExitCode.success.int());
    try std.testing.expectEqual(@as(u8, 1), ExitCode.content_error.int());
    try std.testing.expectEqual(@as(u8, 2), ExitCode.usage.int());
    try std.testing.expectEqual(@as(u8, 3), ExitCode.io_error.int());
    try std.testing.expectEqual(@as(u8, 4), ExitCode.denial.int());
    try std.testing.expectEqual(@as(u8, 5), ExitCode.timeout.int());
    try std.testing.expectEqual(@as(u8, 6), ExitCode.compatibility.int());
    try std.testing.expectEqual(@as(u8, 7), ExitCode.partial_publication.int());
    try std.testing.expectEqual(@as(u8, 8), ExitCode.verification.int());
    try std.testing.expectEqual(@as(u8, 9), ExitCode.session.int());
}

test "classifyPublishError: verification bindings fail closed with exit 8" {
    inline for (.{
        error.PlanDrift,
        error.PlanDigestMismatch,
        error.SessionDidMismatch,
        error.SessionPdsMismatch,
        error.PdsOriginMismatch,
        error.CollectionMismatch,
        error.RkeyMismatch,
        error.CallbackMalformed,
        error.StateMismatch,
        error.InvalidIssuer,
    }) |err| try std.testing.expectEqual(ExitCode.verification, classifyPublishError(err));
}

test "classifyPublishError: denial, timeout, and compatibility are explicit" {
    try std.testing.expectEqual(ExitCode.denial, classifyPublishError(error.AuthorizationDenied));
    try std.testing.expectEqual(ExitCode.timeout, classifyPublishError(error.Timeout));
    inline for (.{
        error.InvalidClientId,
        error.InvalidLoopbackRedirect,
        error.InvalidGrant,
        error.InvalidScope,
        error.InvalidTokenResponse,
        error.InvalidParResponse,
        error.OAuthRequestFailed,
        error.DpopNonceMissing,
        error.DpopNonceRepeated,
        error.InvalidContentType,
    }) |err| try std.testing.expectEqual(ExitCode.compatibility, classifyPublishError(err));
}

test "classifyPublishError: network and host failures exit 3" {
    inline for (.{
        error.ConnectFailed,
        error.DnsFailed,
        error.TlsFailed,
        error.RedirectRejected,
        error.ResponseTooLarge,
        error.UnsafeTarget,
        error.BrowserUnavailable,
        error.BindFailed,
        error.ProofUnavailable,
        error.OutOfMemory,
    }) |err| try std.testing.expectEqual(ExitCode.io_error, classifyPublishError(err));
}

test "standardSiteStatus maps the closed vocabulary" {
    try std.testing.expectEqual(standard_site.Status.published, standardSiteStatus("published"));
    try std.testing.expectEqual(standard_site.Status.archived, standardSiteStatus("archived"));
    try std.testing.expectEqual(standard_site.Status.draft, standardSiteStatus("draft"));
    try std.testing.expectEqual(standard_site.Status.none, standardSiteStatus("future-status"));
    try std.testing.expectEqual(standard_site.Status.none, standardSiteStatus(null));
}

test "mapHtmlError: multi-target I/O failure exits 3" {
    try std.testing.expectEqual(ExitCode.io_error, mapHtmlError(error.MultiTargetIoFailed, "content"));
}

test "mapHtmlError: missing content root exits 3 and names the probed path" {
    // #779: the diagnostic must carry the resolved input root so a wrong-cwd
    // invocation reads as an invocation problem, not an opaque I/O class.
    try std.testing.expectEqual(ExitCode.io_error, mapHtmlError(error.ContentDirMissing, "content"));
}

test "mapHtmlError: unsafe SVG content failure exits 1 without a generic wrapper" {
    // AssetUnsafeSvg already emitted the structured EASSET diagnostic from the
    // content-asset path; mapHtmlError must classify it as a content error
    // (exit 1) and must not print either generic wrapper line.
    try std.testing.expectEqual(ExitCode.content_error, mapHtmlError(error.AssetUnsafeSvg, "content"));
}

test "mapHtmlError: adapter and xhtml refusals are content failures (exit 1)" {
    // #1122: the load-time adapter refusals and the xhtml raw-HTML refusal
    // already emitted structured diagnostics with real loci; mapping them to
    // the generic I/O class misroutes them as environment failures.
    inline for (.{
        error.TextileFailed,
        error.CooklangFailed,
        error.RawHtmlNotXmlWellFormed,
    }) |err| try std.testing.expectEqual(ExitCode.content_error, mapHtmlError(err, "content"));
}

fn writeTreeFileMain(io: Io, root_rel: []const u8, rel: []const u8, data: []const u8) !void {
    const cwd = Io.Dir.cwd();
    const full = try std.fmt.allocPrint(std.heap.page_allocator, "{s}/{s}", .{ root_rel, rel });
    defer std.heap.page_allocator.free(full);
    if (std.fs.path.dirname(full)) |parent| try cwd.createDirPath(io, parent);
    try cwd.writeFile(io, .{ .sub_path = full, .data = data });
}

fn fileInode(io: Io, path: []const u8) !u64 {
    var file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const st = try file.stat(io);
    // stat's inode is signed on Windows, unsigned elsewhere.
    return @intCast(st.inode);
}

test "runHtml threads --refresh-evidence into the compile options (#728)" {
    // Guards the CLI → CompileOptions seam: with reuse active an unchanged
    // rebuild keeps the evidence file (same inode); `--refresh-evidence` must
    // re-derive it through the atomic transaction (new inode).
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/refresh-evidence-seam", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    try writeTreeFileMain(io, work, "themes/docs/layouts/main.html", "<html><body>{{content}}</body></html>");
    try writeTreeFileMain(io, work, "content/index.md", "# Home\n\nStable body.\n");

    const content = try std.fmt.allocPrint(gpa, "{s}/content", .{work});
    defer gpa.free(content);
    const layout = try std.fmt.allocPrint(gpa, "{s}/themes/docs/layouts/main.html", .{work});
    defer gpa.free(layout);
    const dist = try std.fmt.allocPrint(gpa, "{s}/dist", .{work});
    defer gpa.free(dist);

    const checks_path = try std.fmt.allocPrint(gpa, "{s}/_boris/proof/checks.json", .{dist});
    defer gpa.free(checks_path);

    const base: Options = .{
        .input_dir = content,
        .html_dir = dist,
        .html_layout = layout,
        .incremental = true,
        .quiet = true,
    };

    var opts = base;
    try std.testing.expectEqual(ExitCode.success, runHtml(io, gpa, opts, null));
    const first_inode = try fileInode(io, checks_path);

    // Unchanged rebuild: reuse must keep the committed evidence untouched.
    try std.testing.expectEqual(ExitCode.success, runHtml(io, gpa, opts, null));
    try std.testing.expectEqual(first_inode, try fileInode(io, checks_path));

    // --refresh-evidence must force a full re-derivation even though the
    // digest gate would have allowed reuse.
    opts.refresh_evidence = true;
    try std.testing.expectEqual(ExitCode.success, runHtml(io, gpa, opts, null));
    try std.testing.expect(first_inode != try fileInode(io, checks_path));
}

test "mapHtmlError: link-audit content failure exits 1" {
    try std.testing.expectEqual(ExitCode.content_error, mapHtmlError(error.LinkAuditFailed, "content"));
}

test "mapHtmlError: committed publication with stale checks evidence exits 3" {
    try std.testing.expectEqual(ExitCode.io_error, mapHtmlError(error.PublicationChecksFailed, "content"));
}

test "mapHtmlError: committed publication with stale claims evidence exits 3" {
    try std.testing.expectEqual(ExitCode.io_error, mapHtmlError(error.PublicationClaimsFailed, "content"));
}

test "mapHtmlError: committed publication with unrefreshed Touch Atlas exits 3" {
    try std.testing.expectEqual(ExitCode.io_error, mapHtmlError(error.PublicationTouchesFailed, "content"));
    try std.testing.expectEqual(ExitCode.io_error, mapHtmlError(error.PublicationProofPackFailed, "content"));
}

test "mapHtmlError: target configuration failures exit 2" {
    try std.testing.expectEqual(ExitCode.usage, mapHtmlError(error.TargetOutputCollision, "content"));
    try std.testing.expectEqual(ExitCode.usage, mapHtmlError(error.WorkspaceEscape, "content"));
    try std.testing.expectEqual(ExitCode.usage, mapHtmlError(error.DuplicateTargetName, "content"));
    try std.testing.expectEqual(ExitCode.usage, mapHtmlError(error.InvalidTargetName, "content"));
    try std.testing.expectEqual(ExitCode.usage, mapHtmlError(error.TargetOutputSymlink, "content"));
    try std.testing.expectEqual(ExitCode.usage, mapHtmlError(error.EmptyTargetDirectory, "content"));
    try std.testing.expectEqual(ExitCode.usage, mapHtmlError(error.NoTargetsSpecified, "content"));
}

test "runPipeline: valid fixture exits 0" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-valid", .{tmp.sub_path});
    defer gpa.free(out);

    const code = runPipeline(io, gpa, .{
        .mode = .ir,
        .input_dir = "docs/contracts/fixtures/valid/content",
        .out_dir = out,
        .rag_dir = null,
        .quiet = true,
    });
    try std.testing.expectEqual(ExitCode.success, code);
}

test "runPipeline: unreferenced check findings are report-only unless opted in" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const default_report = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/di-default.json", .{tmp.sub_path});
    defer gpa.free(default_report);
    const strict_report = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/di-strict.json", .{tmp.sub_path});
    defer gpa.free(strict_report);

    const base = Options{
        .command = .check,
        .input_dir = "docs/contracts/fixtures/documentation-intelligence/content",
        .analysis_format = .json,
        .analysis_report = default_report,
        .quiet = true,
    };
    try std.testing.expectEqual(ExitCode.success, runPipeline(io, gpa, base));

    var strict = base;
    strict.analysis_report = strict_report;
    strict.fail_on_unreferenced = true;
    try std.testing.expectEqual(ExitCode.content_error, runPipeline(io, gpa, strict));

    const cwd = Io.Dir.cwd();
    const default_bytes = try cwd.readFileAlloc(io, default_report, gpa, .unlimited);
    defer gpa.free(default_bytes);
    const strict_bytes = try cwd.readFileAlloc(io, strict_report, gpa, .unlimited);
    defer gpa.free(strict_bytes);
    try std.testing.expectEqualStrings(default_bytes, strict_bytes);
}

test "runPipeline: advisory check findings are exit 0 unless their flag opts in" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const cwd = Io.Dir.cwd();
    const flat_input = "docs/contracts/fixtures/documentation-intelligence/edge-cases/flat/content";

    const default_report = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/di-flat.json", .{tmp.sub_path});
    defer gpa.free(default_report);
    const base = Options{
        .command = .check,
        .input_dir = flat_input,
        .analysis_format = .json,
        .analysis_report = default_report,
        .quiet = true,
    };
    try std.testing.expectEqual(ExitCode.success, runPipeline(io, gpa, base));
    const default_bytes = try cwd.readFileAlloc(io, default_report, gpa, .unlimited);
    defer gpa.free(default_bytes);

    // Each --fail-on-* flag opts only its own class into exit 1; the flat
    // fixture emits every advisory class, so every flag fails with an
    // identical report.
    const policies = [_]struct { name: []const u8, apply: *const fn (*Options) void }{
        .{ .name = "unreferenced", .apply = struct {
            fn go(o: *Options) void {
                o.fail_on_unreferenced = true;
            }
        }.go },
        .{ .name = "unlinked", .apply = struct {
            fn go(o: *Options) void {
                o.fail_on_unlinked = true;
            }
        }.go },
        .{ .name = "flat-graph", .apply = struct {
            fn go(o: *Options) void {
                o.fail_on_flat_graph = true;
            }
        }.go },
        .{ .name = "zero-includes", .apply = struct {
            fn go(o: *Options) void {
                o.fail_on_zero_includes = true;
            }
        }.go },
        .{ .name = "zero-relations", .apply = struct {
            fn go(o: *Options) void {
                o.fail_on_zero_relations = true;
            }
        }.go },
    };
    for (policies) |policy| {
        const report_path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/di-flat-{s}.json", .{ tmp.sub_path, policy.name });
        defer gpa.free(report_path);
        var strict = base;
        strict.analysis_report = report_path;
        policy.apply(&strict);
        try std.testing.expectEqual(ExitCode.content_error, runPipeline(io, gpa, strict));
        const strict_bytes = try cwd.readFileAlloc(io, report_path, gpa, .unlimited);
        defer gpa.free(strict_bytes);
        try std.testing.expectEqualStrings(default_bytes, strict_bytes);
    }

    // The linked fixture emits none of the advisory classes, so opting into
    // all of them still exits 0 with the golden report.
    const linked_report = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/di-linked.json", .{tmp.sub_path});
    defer gpa.free(linked_report);
    const linked = Options{
        .command = .check,
        .input_dir = "docs/contracts/fixtures/documentation-intelligence/content",
        .analysis_format = .json,
        .analysis_report = linked_report,
        .quiet = true,
        .fail_on_unlinked = true,
        .fail_on_flat_graph = true,
        .fail_on_zero_includes = true,
        .fail_on_zero_relations = true,
        .fail_on_draft = true,
    };
    try std.testing.expectEqual(ExitCode.success, runPipeline(io, gpa, linked));
    const linked_bytes = try cwd.readFileAlloc(io, linked_report, gpa, .unlimited);
    defer gpa.free(linked_bytes);
    const golden = try cwd.readFileAlloc(io, "docs/contracts/fixtures/documentation-intelligence/expected/check.json", gpa, .unlimited);
    defer gpa.free(golden);
    try std.testing.expectEqualStrings(golden, linked_bytes);
}

test "runPipeline: draft_page advisory is exit 0 unless --fail-on-draft opts in (#1163)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const cwd = Io.Dir.cwd();
    const draft_input = "docs/contracts/fixtures/documentation-intelligence/edge-cases/draft/content";

    const cases = [_]struct {
        format: cli.AnalysisFormat,
        golden: []const u8,
        ext: []const u8,
    }{
        .{
            .format = .json,
            .golden = "docs/contracts/fixtures/documentation-intelligence/edge-cases/draft/expected/check.json",
            .ext = "json",
        },
        .{
            .format = .human,
            .golden = "docs/contracts/fixtures/documentation-intelligence/edge-cases/draft/expected/check.txt",
            .ext = "txt",
        },
    };

    for (cases) |case| {
        const default_report = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/di-draft.{s}", .{ tmp.sub_path, case.ext });
        defer gpa.free(default_report);
        const strict_report = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/di-draft-strict.{s}", .{ tmp.sub_path, case.ext });
        defer gpa.free(strict_report);

        const base = Options{
            .command = .check,
            .input_dir = draft_input,
            .analysis_format = case.format,
            .analysis_report = default_report,
            .quiet = true,
        };
        try std.testing.expectEqual(ExitCode.success, runPipeline(io, gpa, base));

        var strict = base;
        strict.analysis_report = strict_report;
        strict.fail_on_draft = true;
        try std.testing.expectEqual(ExitCode.content_error, runPipeline(io, gpa, strict));

        const default_bytes = try cwd.readFileAlloc(io, default_report, gpa, .unlimited);
        defer gpa.free(default_bytes);
        const strict_bytes = try cwd.readFileAlloc(io, strict_report, gpa, .unlimited);
        defer gpa.free(strict_bytes);
        const golden_bytes = try cwd.readFileAlloc(io, case.golden, gpa, .unlimited);
        defer gpa.free(golden_bytes);

        try std.testing.expectEqualStrings(golden_bytes, default_bytes);
        try std.testing.expectEqualStrings(default_bytes, strict_bytes);
    }
}

test "runPipeline: stale_page advisory is exit 0 unless --fail-on-stale opts in (#1163)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const cwd = Io.Dir.cwd();
    const stale_input = "docs/contracts/fixtures/documentation-intelligence/edge-cases/stale/content";
    const as_of = try rss_date.parseDate("2026-06-01");

    const cases = [_]struct {
        format: cli.AnalysisFormat,
        golden: []const u8,
        ext: []const u8,
    }{
        .{
            .format = .json,
            .golden = "docs/contracts/fixtures/documentation-intelligence/edge-cases/stale/expected/check.json",
            .ext = "json",
        },
        .{
            .format = .human,
            .golden = "docs/contracts/fixtures/documentation-intelligence/edge-cases/stale/expected/check.txt",
            .ext = "txt",
        },
    };

    for (cases) |case| {
        const default_report = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/di-stale.{s}", .{ tmp.sub_path, case.ext });
        defer gpa.free(default_report);
        const strict_report = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/di-stale-strict.{s}", .{ tmp.sub_path, case.ext });
        defer gpa.free(strict_report);
        const no_as_of_report = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/di-stale-no-as-of.{s}", .{ tmp.sub_path, case.ext });
        defer gpa.free(no_as_of_report);

        const base = Options{
            .command = .check,
            .input_dir = stale_input,
            .analysis_format = case.format,
            .analysis_report = default_report,
            .as_of = as_of,
            .max_age_days = 90,
            .quiet = true,
        };
        try std.testing.expectEqual(ExitCode.success, runPipeline(io, gpa, base));

        var strict = base;
        strict.analysis_report = strict_report;
        strict.fail_on_stale = true;
        try std.testing.expectEqual(ExitCode.content_error, runPipeline(io, gpa, strict));

        // Without --as-of / --max-age-days, stale_page is never emitted.
        var no_as_of = base;
        no_as_of.analysis_report = no_as_of_report;
        no_as_of.as_of = null;
        no_as_of.max_age_days = null;
        try std.testing.expectEqual(ExitCode.success, runPipeline(io, gpa, no_as_of));

        const default_bytes = try cwd.readFileAlloc(io, default_report, gpa, .unlimited);
        defer gpa.free(default_bytes);
        const strict_bytes = try cwd.readFileAlloc(io, strict_report, gpa, .unlimited);
        defer gpa.free(strict_bytes);
        const no_as_of_bytes = try cwd.readFileAlloc(io, no_as_of_report, gpa, .unlimited);
        defer gpa.free(no_as_of_bytes);
        const golden_bytes = try cwd.readFileAlloc(io, case.golden, gpa, .unlimited);
        defer gpa.free(golden_bytes);

        try std.testing.expectEqualStrings(golden_bytes, default_bytes);
        try std.testing.expectEqualStrings(default_bytes, strict_bytes);
        try std.testing.expect(std.mem.indexOf(u8, no_as_of_bytes, "stale_page") == null);
    }
}

test "runPipeline: graph renders pin the documentation-intelligence goldens" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const cwd = Io.Dir.cwd();

    const cases = [_]struct { format: cli.GraphFormat, expected: []const u8, name: []const u8 }{
        .{ .format = .mermaid, .expected = "docs/contracts/fixtures/documentation-intelligence/expected/graph.mmd", .name = "graph.mmd" },
        .{ .format = .dot, .expected = "docs/contracts/fixtures/documentation-intelligence/expected/graph.dot", .name = "graph.dot" },
    };
    for (cases) |case| {
        const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/{s}", .{ tmp.sub_path, case.name });
        defer gpa.free(out);
        const code = runPipeline(io, gpa, .{
            .command = .graph,
            .graph_format = case.format,
            .graph_out = out,
            .input_dir = "docs/contracts/fixtures/documentation-intelligence/content",
            .quiet = true,
        });
        try std.testing.expectEqual(ExitCode.success, code);
        const got = try cwd.readFileAlloc(io, out, gpa, .unlimited);
        defer gpa.free(got);
        const want = try cwd.readFileAlloc(io, case.expected, gpa, .unlimited);
        defer gpa.free(want);
        try std.testing.expectEqualStrings(want, got);
    }
}

test "runPipeline: duplicate-id exits 1" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-dup", .{tmp.sub_path});
    defer gpa.free(out);

    const code = runPipeline(io, gpa, .{
        .mode = .ir,
        .input_dir = "docs/contracts/fixtures/duplicate-ids/content",
        .out_dir = out,
        .rag_dir = null,
        .quiet = true,
    });
    try std.testing.expectEqual(ExitCode.content_error, code);
}

test "runPipeline: missing content root exits 3" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-noroot", .{tmp.sub_path});
    defer gpa.free(out);

    const code = runPipeline(io, gpa, .{
        .mode = .ir,
        .input_dir = "docs/contracts/fixtures/__no_such_root__",
        .out_dir = out,
        .rag_dir = null,
        .quiet = true,
    });
    try std.testing.expectEqual(ExitCode.io_error, code);
}

test "runPipeline: valid RAG fixture exits 0" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-rag", .{tmp.sub_path});
    defer gpa.free(out);

    const code = runPipeline(io, gpa, .{
        .mode = .rag,
        .input_dir = "fixtures/content/valid",
        .out_dir = null,
        .rag_dir = out,
        .quiet = true,
    });
    try std.testing.expectEqual(ExitCode.success, code);
}

test "runPipeline: RAG invalid graph exits 1" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-rag-bad", .{tmp.sub_path});
    defer gpa.free(out);

    const code = runPipeline(io, gpa, .{
        .mode = .rag,
        .input_dir = "docs/contracts/fixtures/duplicate-ids/content",
        .out_dir = null,
        .rag_dir = out,
        .quiet = true,
    });
    try std.testing.expectEqual(ExitCode.content_error, code);
}

test "runPipeline: HTML fixture exits 0" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-html", .{tmp.sub_path});
    defer gpa.free(out);

    // Uses the repo's managed Boris theme (default_layout) + HTML content fixture.
    const code = runPipeline(io, gpa, .{
        .mode = .html,
        .input_dir = "test/fixtures/html/content",
        .out_dir = null,
        .rag_dir = null,
        .html_dir = out,
        .quiet = true,
    });
    try std.testing.expectEqual(ExitCode.success, code);

    // Smoke-check that a page landed under the HTML output root.
    const cwd = Io.Dir.cwd();
    const index_path = try std.fmt.allocPrint(gpa, "{s}/index.html", .{out});
    defer gpa.free(index_path);
    var file = try cwd.openFile(io, index_path, .{});
    defer file.close(io);
}

test "runPipeline: single-output build mirrors proofPack into --report (#741)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-proof", .{tmp.sub_path});
    defer gpa.free(out);
    const rep = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/proof-report.json", .{tmp.sub_path});
    defer gpa.free(rep);

    const code = runPipeline(io, gpa, .{
        .mode = .html,
        .input_dir = "test/fixtures/html/content",
        .out_dir = null,
        .rag_dir = null,
        .html_dir = out,
        .report_path = rep,
        .quiet = true,
    });
    try std.testing.expectEqual(ExitCode.success, code);

    const cwd = Io.Dir.cwd();
    const bytes = try cwd.readFileAlloc(io, rep, gpa, .unlimited);
    defer gpa.free(bytes);
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, bytes, .{});
    defer parsed.deinit();
    // The report directory IS this run's evidence root → section present.
    const proof = parsed.value.object.get("proofPack") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(true, proof.object.get("allPassed").?.bool);
    try std.testing.expect(proof.object.get("checks").?.array.items.len > 0);
}

test "runPipeline: multi-target reports omit proofPack (#741)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const one = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/t-one", .{tmp.sub_path});
    defer gpa.free(one);
    const two = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/t-two", .{tmp.sub_path});
    defer gpa.free(two);
    const rep = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/multi-report.json", .{tmp.sub_path});
    defer gpa.free(rep);

    var targets: std.ArrayList(target.TargetSpec) = .empty;
    defer targets.deinit(gpa);
    try targets.append(gpa, .{ .name = "one", .output_dir = one });
    try targets.append(gpa, .{ .name = "two", .output_dir = two });

    const code = runPipeline(io, gpa, .{
        .mode = .html,
        .input_dir = "test/fixtures/html/content",
        .out_dir = null,
        .rag_dir = null,
        .targets = targets,
        .report_path = rep,
        .quiet = true,
    });
    try std.testing.expectEqual(ExitCode.success, code);

    const cwd = Io.Dir.cwd();
    const bytes = try cwd.readFileAlloc(io, rep, gpa, .unlimited);
    defer gpa.free(bytes);
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, bytes, .{});
    defer parsed.deinit();
    // Evidence lives under each target directory; the aggregate report must
    // not claim verdicts it did not derive.
    try std.testing.expect(parsed.value.object.get("proofPack") == null);
}

test "runPipeline: --timings leaves exit codes and artifacts unchanged" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-timings", .{tmp.sub_path});
    defer gpa.free(out);

    const code = runPipeline(io, gpa, .{
        .mode = .ir,
        .input_dir = "docs/contracts/fixtures/valid/content",
        .out_dir = out,
        .quiet = true,
        .timings = true,
    });
    // Same exit code as the non-timings run of the same fixture.
    try std.testing.expectEqual(ExitCode.success, code);

    // Published artifacts match the non-timings expectation.
    const cwd = Io.Dir.cwd();
    const manifest_path = try std.fmt.allocPrint(gpa, "{s}/manifest.json", .{out});
    defer gpa.free(manifest_path);
    const manifest_bytes = try cwd.readFileAlloc(io, manifest_path, gpa, .unlimited);
    defer gpa.free(manifest_bytes);
    try std.testing.expect(std.mem.indexOf(u8, manifest_bytes, "\"pageCount\": 3") != null);
}

test "CLI black-box --timings page_reads == N for --rag-dir, --rag --complete, --context-dir, and --llms-path" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const boris_bin = if (builtin.os.tag == .windows) "zig-out/bin/boris.exe" else "./zig-out/bin/boris";
    const fixture = "docs/contracts/fixtures/valid/content";
    const base = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-proj-reads", .{tmp.sub_path});
    defer gpa.free(base);
    try Io.Dir.cwd().createDirPath(io, base);

    const rag_dir = try std.fmt.allocPrint(gpa, "{s}/rag", .{base});
    defer gpa.free(rag_dir);
    const rag_complete_dir = try std.fmt.allocPrint(gpa, "{s}/rag-complete", .{base});
    defer gpa.free(rag_complete_dir);
    const context_dir = try std.fmt.allocPrint(gpa, "{s}/context", .{base});
    defer gpa.free(context_dir);
    const llms_path = try std.fmt.allocPrint(gpa, "{s}/llms.txt", .{base});
    defer gpa.free(llms_path);

    const Case = struct {
        mode: []const u8,
        argv: []const []const u8,
    };
    const cases = [_]Case{
        .{ .mode = "rag", .argv = &.{ boris_bin, "--input", fixture, "--rag-dir", rag_dir, "--timings", "--quiet" } },
        .{ .mode = "rag", .argv = &.{ boris_bin, "--input", fixture, "--rag", "--complete", "--rag-dir", rag_complete_dir, "--timings", "--quiet" } },
        .{ .mode = "context", .argv = &.{ boris_bin, "--input", fixture, "--context-dir", context_dir, "--timings", "--quiet" } },
        .{ .mode = "llms", .argv = &.{ boris_bin, "--input", fixture, "--llms-path", llms_path, "--timings", "--quiet" } },
    };

    const TimingsReport = struct {
        format: []const u8,
        mode: []const u8,
        counters: struct {
            page_reads: u64,
        },
    };

    for (cases) |c| {
        const res = try std.process.run(gpa, io, .{ .argv = c.argv });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, res.term);
        try std.testing.expectEqualStrings("", res.stderr);

        var parsed = try std.json.parseFromSlice(TimingsReport, gpa, res.stdout, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        try std.testing.expectEqualStrings("boris-timings", parsed.value.format);
        try std.testing.expectEqualStrings(c.mode, parsed.value.mode);
        try std.testing.expectEqual(@as(u64, 3), parsed.value.counters.page_reads);
    }

    // Verify expected projection outputs were actually emitted.
    const cwd = Io.Dir.cwd();
    const rag_pack = try std.fmt.allocPrint(gpa, "{s}/working-1.md", .{rag_dir});
    defer gpa.free(rag_pack);
    const rag_catalog = try std.fmt.allocPrint(gpa, "{s}/catalog.jsonl", .{rag_complete_dir});
    defer gpa.free(rag_catalog);
    const ctx_bundle = try std.fmt.allocPrint(gpa, "{s}/bundle.md", .{context_dir});
    defer gpa.free(ctx_bundle);
    for ([_][]const u8{ rag_pack, rag_catalog, ctx_bundle, llms_path }) |p| {
        const bytes = try cwd.readFileAlloc(io, p, gpa, .unlimited);
        defer gpa.free(bytes);
        try std.testing.expect(bytes.len > 0);
    }
}

test "runPipeline: HTML missing content root exits 3" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-html-noroot", .{tmp.sub_path});
    defer gpa.free(out);

    const code = runPipeline(io, gpa, .{
        .mode = .html,
        .input_dir = "docs/contracts/fixtures/__no_such_html_root__",
        .out_dir = null,
        .rag_dir = null,
        .html_dir = out,
        .quiet = true,
    });
    try std.testing.expectEqual(ExitCode.io_error, code);
}

test "runPipeline: multi-target HTML build success and validation exits" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const out_a = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-multi-a", .{tmp.sub_path});
    defer gpa.free(out_a);
    const out_b = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-multi-b", .{tmp.sub_path});
    defer gpa.free(out_b);

    var opts = Options{
        .mode = .html,
        .input_dir = "test/fixtures/html/content",
        .quiet = true,
    };
    try opts.targets.append(gpa, .{ .name = "t_b", .output_dir = out_b });
    try opts.targets.append(gpa, .{ .name = "t_a", .output_dir = out_a });
    defer opts.targets.deinit(gpa);

    const code = runPipeline(io, gpa, opts);
    try std.testing.expectEqual(ExitCode.success, code);

    // Verify index.html in both
    const cwd = Io.Dir.cwd();
    const path_a = try std.fmt.allocPrint(gpa, "{s}/index.html", .{out_a});
    defer gpa.free(path_a);
    const path_b = try std.fmt.allocPrint(gpa, "{s}/index.html", .{out_b});
    defer gpa.free(path_b);

    var file_a = try cwd.openFile(io, path_a, .{});
    file_a.close(io);
    var file_b = try cwd.openFile(io, path_b, .{});
    file_b.close(io);
}

test "runPipeline: multi-target path collision and content overlap exit 2" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const shared = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/cli-collide", .{tmp.sub_path});
    defer gpa.free(shared);

    // Equal output roots
    {
        var opts = Options{
            .mode = .html,
            .input_dir = "test/fixtures/html/content",
            .quiet = true,
        };
        try opts.targets.append(gpa, .{ .name = "a", .output_dir = shared });
        try opts.targets.append(gpa, .{ .name = "b", .output_dir = shared });
        defer opts.targets.deinit(gpa);
        try std.testing.expectEqual(ExitCode.usage, runPipeline(io, gpa, opts));
    }

    // Workspace escape
    {
        var opts = Options{
            .mode = .html,
            .input_dir = "test/fixtures/html/content",
            .quiet = true,
        };
        try opts.targets.append(gpa, .{ .name = "escaped", .output_dir = "../outside-boris-target" });
        defer opts.targets.deinit(gpa);
        try std.testing.expectEqual(ExitCode.usage, runPipeline(io, gpa, opts));
    }

    // Content root overlap
    {
        var opts = Options{
            .mode = .html,
            .input_dir = "test/fixtures/html/content",
            .quiet = true,
        };
        try opts.targets.append(gpa, .{ .name = "bad", .output_dir = "test/fixtures/html/content" });
        defer opts.targets.deinit(gpa);
        try std.testing.expectEqual(ExitCode.usage, runPipeline(io, gpa, opts));
    }
}

test "parseOptions: HTML mode defaults and exclusive dirs" {
    var o = try parseOptions(std.testing.allocator, &.{ "boris", "--html" });
    defer o.deinit(std.testing.allocator);
    try std.testing.expectEqual(Mode.html, o.mode);
    try std.testing.expectEqualStrings("dist", o.html_dir.?);
    try std.testing.expect(o.out_dir == null);
    try std.testing.expect(o.rag_dir == null);

    // Bare argv defaults to HTML (Feature 2).
    var bare = try parseOptions(std.testing.allocator, &.{"boris"});
    defer bare.deinit(std.testing.allocator);
    try std.testing.expectEqual(Mode.html, bare.mode);
    try std.testing.expectEqualStrings("dist", bare.html_dir.?);

    // Explicit --out selects IR (not HTML).
    var ir = try parseOptions(std.testing.allocator, &.{ "boris", "--out", ".boris" });
    defer ir.deinit(std.testing.allocator);
    try std.testing.expectEqual(Mode.ir, ir.mode);
    try std.testing.expectEqualStrings(".boris", ir.out_dir.?);
    try std.testing.expect(ir.html_dir == null);

    try std.testing.expectError(
        error.ConflictingFlags,
        parseOptions(std.testing.allocator, &.{ "boris", "--html", "--out", ".boris" }),
    );
    try std.testing.expectError(
        error.ConflictingFlags,
        parseOptions(std.testing.allocator, &.{ "boris", "--html-dir", "d", "--rag" }),
    );
}

test "readAppPasswordLine trims one trailing newline and returns an owned slice" {
    var reader = std.Io.Reader.fixed("hunter2-1234\n");
    const pw = try readAppPasswordLine(std.testing.allocator, &reader);
    defer std.testing.allocator.free(pw);
    defer std.crypto.secureZero(u8, pw);
    try std.testing.expectEqualStrings("hunter2-1234", pw);
}

test "readAppPasswordLine trims a trailing carriage return for CRLF terminals" {
    var reader = std.Io.Reader.fixed("hunter2\r\n");
    const pw = try readAppPasswordLine(std.testing.allocator, &reader);
    defer std.testing.allocator.free(pw);
    try std.testing.expectEqualStrings("hunter2", pw);
}

test "readAppPasswordLine treats end of stream as the end of the credential" {
    var reader = std.Io.Reader.fixed("hunter2");
    const pw = try readAppPasswordLine(std.testing.allocator, &reader);
    defer std.testing.allocator.free(pw);
    try std.testing.expectEqualStrings("hunter2", pw);
}

test "readAppPasswordLine rejects empty input whether blank or at end of stream" {
    var blank = std.Io.Reader.fixed("\n");
    try std.testing.expectError(error.EmptyPassword, readAppPasswordLine(std.testing.allocator, &blank));
    var empty = std.Io.Reader.fixed("");
    try std.testing.expectError(error.EmptyPassword, readAppPasswordLine(std.testing.allocator, &empty));
}

// Keep native suites reachable even when the CLI stops importing a module.
// The embed and artifact invariant suites run with their Wasm and hostile tests.
test {
    _ = @import("watch.zig");

    _ = @import("artifact_sink.zig");
    _ = @import("aside.zig");
    _ = @import("assemble.zig");
    _ = @import("cache.zig");
    _ = @import("compile.zig");
    _ = @import("content_asset.zig");
    _ = @import("cooklang_seam.zig");
    _ = @import("dependency.zig");
    _ = @import("encode.zig");
    _ = @import("graph.zig");
    _ = @import("include.zig");
    _ = @import("intelligence.zig");
    _ = @import("layout_select.zig");
    _ = @import("parser.zig");
    _ = @import("pipeline.zig");
    _ = @import("rag.zig");
    _ = @import("recipe_scale.zig");
    _ = @import("render.zig");
    _ = @import("scanner.zig");
    _ = @import("site_url.zig");
    _ = @import("sitemap.zig");
    _ = @import("source_provider.zig");
    _ = @import("structured_out.zig");
    _ = @import("svg_policy.zig");
    _ = @import("textile.zig");
    _ = @import("theme.zig");
    _ = @import("unicode_caseless.zig");
    _ = @import("unicode_policy.zig");
    _ = @import("wikilink.zig");

    _ = @import("artifact_inventory.zig");
    _ = @import("doctor.zig");
    _ = @import("github_pages.zig");
    _ = @import("publication_checks.zig");
    _ = @import("publication_claims.zig");
    _ = @import("publication_plan.zig");
    _ = @import("publication_profile.zig");
    _ = @import("publication_proof_pack.zig");
    _ = @import("publication_touches.zig");

    _ = @import("atproto_authorization.zig");
    _ = @import("atproto_browser_std.zig");
    _ = @import("atproto_dns_std.zig");
    _ = @import("atproto_handle.zig");
    _ = @import("atproto_identity.zig");
    _ = @import("atproto_interactive_std.zig");
    _ = @import("atproto_loopback_std.zig");
    _ = @import("atproto_oauth.zig");
    _ = @import("atproto_password.zig");
    _ = @import("atproto_transport_std.zig");
    _ = @import("atproto_xrpc.zig");
    _ = @import("standard_site.zig");
    _ = @import("standard_site_emit.zig");

    _ = @import("nostr.zig");
    _ = @import("nostr_emit.zig");
    _ = @import("nostr_keys.zig");
    _ = @import("nostr_plan.zig");
    _ = @import("nostr_publish.zig");
    _ = @import("nostr_sign.zig");
}
