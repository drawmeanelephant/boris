//! F9 theme root helpers: asset inventory, collision checks, target-owned copy,
//! and orphan asset scrub (F9.2).
//!
//! A theme owns trusted layout files, optional `footer.html`, and opaque bytes
//! under `assets/`. Boris copies those assets into each target output; it never
//! fetches remote stylesheets. Path grammar matches the closed template plan in
//! `assemble.zig` (ASCII-only under `assets/`, no `..`, no symlinks).

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const assemble = @import("assemble.zig");
const diag = @import("diag.zig");
const unicode_caseless = @import("unicode_caseless.zig");
const output_cleanup = @import("output_cleanup.zig");

pub const ThemeError = error{
    ThemeRootMissing,
    ThemeSymlink,
    AssetNotFound,
    AssetSymlink,
    AssetPathEscape,
    AssetCollision,
    InvalidThemePath,
    /// A walked theme asset file name contains a literal backslash (#870).
    AssetBackslashName,
    FooterSymlink,
    /// `footer.html` failed the same UTF-8 gate as layout files (F9.2 parity / #62).
    FooterInvalidUtf8,
} || assemble.LayoutError || std.mem.Allocator.Error;

/// Derive theme root from a layout path when it ends with `…/layouts/<file>.html`.
///
/// - `experimental-theme/layouts/main.html` → `experimental-theme`
/// - `layouts/main.html` (legacy repo layout) → `null` (no managed theme assets)
/// - bare `main.html` → `null`
///
/// Returned slice is a view into `layout_path` (or a static `"."` is never used).
pub fn themeRootFromLayoutPath(layout_path: []const u8) ?[]const u8 {
    if (layout_path.len == 0) return null;
    // Normalize only for matching; do not allocate.
    const layouts_marker = "/layouts/";
    if (std.mem.indexOf(u8, layout_path, layouts_marker)) |idx| {
        // Require a file name after layouts/ (no trailing slash alone).
        const after = layout_path[idx + layouts_marker.len ..];
        if (after.len == 0 or std.mem.indexOfScalar(u8, after, '/') != null) return null;
        if (idx == 0) return null; // "/layouts/x" absolute-ish
        return layout_path[0..idx];
    }
    // Leading `layouts/file` without parent → legacy default, no theme root.
    if (std.mem.startsWith(u8, layout_path, "layouts/")) {
        const after = layout_path["layouts/".len..];
        if (after.len > 0 and std.mem.indexOfScalar(u8, after, '/') == null) {
            return null;
        }
    }
    return null;
}

/// True when `path` is a single relative theme root segment list without escape.
pub fn validateThemeRootPath(path: []const u8) !void {
    if (path.len == 0) return error.InvalidThemePath;
    if (path[0] == '/' or path[0] == '\\') return error.InvalidThemePath;
    if (path.len >= 2 and path[1] == ':') return error.InvalidThemePath;
    var start: usize = 0;
    while (start <= path.len) {
        const slash = std.mem.indexOfScalarPos(u8, path, start, '/') orelse path.len;
        const seg = path[start..slash];
        if (seg.len == 0) return error.InvalidThemePath;
        if (std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return error.InvalidThemePath;
        if (slash >= path.len) break;
        start = slash + 1;
    }
}

/// One inventoried theme asset (theme-relative path under `assets/`).
pub const AssetEntry = struct {
    /// Theme-relative path with `/` separators (e.g. `assets/css/docs.css`).
    rel_path: []const u8,
    /// File bytes (owned by ThemeBundle gpa).
    bytes: []u8,
};

/// Loaded theme materials for one target plan.
pub const ThemeBundle = struct {
    gpa: std.mem.Allocator,
    /// Theme root path as passed (not owned), or empty when no theme.
    theme_root: []const u8 = "",
    /// Optional footer fragment bytes (owned); empty when absent.
    footer_bytes: []u8 = &.{},
    /// Sorted asset inventory (owned paths + bytes).
    assets: []AssetEntry = &.{},

    pub fn deinit(self: *ThemeBundle) void {
        if (self.footer_bytes.len > 0) self.gpa.free(self.footer_bytes);
        for (self.assets) |a| {
            self.gpa.free(a.rel_path);
            self.gpa.free(a.bytes);
        }
        if (self.assets.len > 0) self.gpa.free(self.assets);
        self.* = undefined;
    }

    pub fn footer(self: *const ThemeBundle) []const u8 {
        return self.footer_bytes;
    }

    /// Bytes for a theme-relative asset path, or null when not inventoried.
    pub fn assetBytes(self: *const ThemeBundle, rel_path: []const u8) ?[]const u8 {
        for (self.assets) |a| {
            if (std.mem.eql(u8, a.rel_path, rel_path)) return a.bytes;
        }
        return null;
    }
};

fn readFileAlloc(io: Io, dir: Io.Dir, path: []const u8, gpa: std.mem.Allocator) ![]u8 {
    var file = try dir.openFile(io, path, .{});
    defer file.close(io);
    var reader = file.reader(io, &.{});
    return try reader.interface.allocRemaining(gpa, .unlimited);
}

fn rejectIfSymlink(io: Io, dir: Io.Dir, rel: []const u8) !void {
    const st = dir.statFile(io, rel, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => |e| return e,
    };
    if (st.kind == .sym_link) return error.ThemeSymlink;
}

/// Load optional footer + full `assets/` tree for `theme_root`.
/// When `theme_root` is empty, returns an empty bundle (legacy layouts).
/// Located EASSET for a walked theme asset whose file name contains a
/// literal backslash (#870): the normalized inventory path would name a
/// file that does not exist on disk, so the entry is rejected naming the
/// actual file instead of failing later with a bare FileNotFound.
fn emitBackslashNameDiagnostic(gpa: std.mem.Allocator, theme_root: []const u8, entry_path: []const u8, sink: ?*diag.Collector) void {
    const located = std.fmt.allocPrint(gpa, "{s}/assets/{s}", .{ theme_root, entry_path }) catch return;
    defer gpa.free(located);
    const message = std.fmt.allocPrint(gpa, "theme asset file name contains a backslash: {s}", .{located}) catch return;
    defer gpa.free(message);
    const d = diag.Diagnostic{
        .severity = .error_,
        .code = .EASSET,
        .message = message,
        .remediation = "Rename the asset: theme-relative paths reject backslashes",
        .source_path = located,
        .line = 1,
        .column = 1,
    };
    if (sink) |collector| collector.append(d);
    diag.printText(d, gpa);
}

pub fn loadThemeBundle(
    io: Io,
    gpa: std.mem.Allocator,
    cwd: Io.Dir,
    theme_root: []const u8,
    sink: ?*diag.Collector,
) !ThemeBundle {
    var bundle: ThemeBundle = .{ .gpa = gpa, .theme_root = theme_root };
    errdefer bundle.deinit();

    if (theme_root.len == 0) {
        return bundle;
    }

    try validateThemeRootPath(theme_root);
    try rejectIfSymlink(io, cwd, theme_root);

    // Footer (optional)
    const footer_rel = try std.fmt.allocPrint(gpa, "{s}/footer.html", .{theme_root});
    defer gpa.free(footer_rel);
    if (cwd.statFile(io, footer_rel, .{ .follow_symlinks = false })) |st| {
        if (st.kind == .sym_link) return error.FooterSymlink;
        if (st.kind == .file) {
            const bytes = try readFileAlloc(io, cwd, footer_rel, gpa);
            errdefer gpa.free(bytes);
            // Parity with layout UTF-8 gate: footer is injected into every page's
            // {{footer}} slot; invalid sequences must fail at load, not pollute dist/.
            if (bytes.len > 0 and !std.unicode.utf8ValidateSlice(bytes)) {
                return error.FooterInvalidUtf8;
            }
            bundle.footer_bytes = bytes;
        }
    } else |_| {}

    // Assets directory (optional when layout has no asset-url; still inventory if present)
    const assets_root = try std.fmt.allocPrint(gpa, "{s}/assets", .{theme_root});
    defer gpa.free(assets_root);

    if (cwd.statFile(io, assets_root, .{ .follow_symlinks = false })) |st| {
        if (st.kind == .sym_link) return error.AssetSymlink;
        if (st.kind != .directory) return error.InvalidThemePath;

        var assets_dir = try cwd.openDir(io, assets_root, .{ .iterate = true });
        defer assets_dir.close(io);

        var list: std.ArrayList(AssetEntry) = .empty;
        errdefer {
            for (list.items) |a| {
                gpa.free(a.rel_path);
                gpa.free(a.bytes);
            }
            list.deinit(gpa);
        }

        var walker = try assets_dir.walkSelectively(gpa);
        defer walker.deinit();

        while (try walker.next(io)) |entry| {
            if (entry.kind == .directory) {
                try walker.enter(io, entry);
                continue;
            }
            if (entry.kind == .sym_link) return error.AssetSymlink;
            if (entry.kind != .file) continue;

            // Reject a literal backslash in a file name before the separator
            // normalization below (#870). Windows cannot produce one: '\\' is
            // the walk's own path separator there, normalized just after.
            if (comptime builtin.os.tag != .windows) {
                if (std.mem.indexOfScalar(u8, entry.path, '\\') != null) {
                    emitBackslashNameDiagnostic(gpa, theme_root, entry.path, sink);
                    return error.AssetBackslashName;
                }
            }

            // entry.path is relative to assets/; prefix with assets/
            const rel = try std.fmt.allocPrint(gpa, "assets/{s}", .{entry.path});
            errdefer gpa.free(rel);
            // Normalize the host walk's separators to '/' (Windows emits '\\').
            for (rel) |*c| {
                if (c.* == '\\') c.* = '/';
            }
            try assemble.validateAssetUrlPath(rel);

            // Reject symlink along progressive path under theme root
            const full_under_theme = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ theme_root, rel });
            defer gpa.free(full_under_theme);
            try rejectSymlinkAlongRel(io, cwd, full_under_theme);

            const bytes = try readFileAlloc(io, cwd, full_under_theme, gpa);
            errdefer gpa.free(bytes);
            try list.append(gpa, .{ .rel_path = rel, .bytes = bytes });
        }

        std.mem.sort(AssetEntry, list.items, {}, struct {
            fn less(_: void, a: AssetEntry, b: AssetEntry) bool {
                return std.mem.order(u8, a.rel_path, b.rel_path) == .lt;
            }
        }.less);
        if (list.items.len > 1) {
            const paths = try gpa.alloc([]const u8, list.items.len);
            defer gpa.free(paths);
            for (list.items, 0..) |asset, i| paths[i] = asset.rel_path;
            switch (try unicode_caseless.findPortablePathSetViolation(gpa, paths)) {
                .none => {},
                else => return error.AssetCollision,
            }
        }

        bundle.assets = try list.toOwnedSlice(gpa);
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => |e| return e,
    }

    return bundle;
}

fn rejectSymlinkAlongRel(io: Io, cwd: Io.Dir, rel_path: []const u8) !void {
    var start: usize = 0;
    while (start < rel_path.len) {
        if (rel_path[start] == '/') {
            start += 1;
            continue;
        }
        const slash = std.mem.indexOfScalarPos(u8, rel_path, start, '/') orelse rel_path.len;
        const progressive = rel_path[0..slash];
        if (progressive.len > 0) {
            if (cwd.statFile(io, progressive, .{ .follow_symlinks = false })) |st| {
                if (st.kind == .sym_link) return error.AssetSymlink;
            } else |_| {}
        }
        if (slash >= rel_path.len) break;
        start = slash + 1;
    }
}

fn appendLenPrefixed(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, bytes: []const u8) !void {
    var len_buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &len_buf, bytes.len, .little);
    try buf.appendSlice(gpa, &len_buf);
    try buf.appendSlice(gpa, bytes);
}

/// Fingerprint material for pages that use footer and/or asset-url slots.
/// Unreferenced inventory changes do not dirty HTML. Empty result when neither
/// footer nor referenced assets are requested (preserves legacy digests).
pub fn referencedAssetMaterial(
    gpa: std.mem.Allocator,
    bundle: *const ThemeBundle,
    referenced_paths: []const []const u8,
    include_footer: bool,
) ![]u8 {
    if (!include_footer and referenced_paths.len == 0) return try gpa.dupe(u8, "");

    // Unique + sort referenced paths
    var list: std.ArrayList([]const u8) = .empty;
    defer list.deinit(gpa);
    for (referenced_paths) |p| {
        var found = false;
        for (list.items) |e| {
            if (std.mem.eql(u8, e, p)) {
                found = true;
                break;
            }
        }
        if (!found) try list.append(gpa, p);
    }
    std.mem.sort([]const u8, list.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(gpa);
    if (include_footer) {
        try appendLenPrefixed(&buf, gpa, bundle.footer_bytes);
    }
    for (list.items) |p| {
        const bytes = bundle.assetBytes(p) orelse return error.AssetNotFound;
        try appendLenPrefixed(&buf, gpa, p);
        try appendLenPrefixed(&buf, gpa, bytes);
    }
    return try buf.toOwnedSlice(gpa);
}

/// Ensure every layout-referenced asset path exists in the bundle.
pub fn requireReferencedAssets(bundle: *const ThemeBundle, referenced_paths: []const []const u8) !void {
    for (referenced_paths) |p| {
        try assemble.validateAssetUrlPath(p);
        if (bundle.assetBytes(p) == null) return error.AssetNotFound;
    }
}

fn overlapsAny(key: []const u8, owned_keys: []const []u8) bool {
    for (owned_keys) |owned| {
        if (unicode_caseless.pathKeysOverlap(key, owned)) return true;
    }
    return false;
}

/// Fail when any page output path overlaps a theme asset path under portable
/// filesystem folding, including segment-wise file-vs-directory overlap.
pub fn checkAssetPageCollisions(
    gpa: std.mem.Allocator,
    assets: []const AssetEntry,
    page_output_paths: []const []const u8,
) !void {
    const page_keys = try unicode_caseless.allocPortablePathKeys(gpa, page_output_paths);
    defer unicode_caseless.freePortablePathKeys(gpa, page_keys);
    for (assets) |asset| {
        const key = try unicode_caseless.allocPortablePathKey(gpa, asset.rel_path);
        const overlaps = overlapsAny(key, page_keys);
        gpa.free(key);
        if (overlaps) return error.AssetCollision;
    }
}

/// Copy inventoried assets into `out_dir` preserving theme-relative paths.
/// Deterministic order (already sorted). Overwrites existing files in place.
pub fn copyAssetsToOutput(
    io: Io,
    out_dir: Io.Dir,
    assets: []const AssetEntry,
) !void {
    var last_parent: []const u8 = "";
    for (assets) |a| {
        if (std.fs.path.dirname(a.rel_path)) |parent| {
            if (parent.len > 0 and !std.mem.eql(u8, parent, last_parent)) {
                try out_dir.createDirPath(io, parent);
                last_parent = parent;
            }
        }
        try out_dir.writeFile(io, .{ .sub_path = a.rel_path, .data = a.bytes });
    }
}

/// Remove published theme assets under `out_dir/assets/` that are no longer in
/// the live inventory (delete or rename). Call only when the target owns a
/// managed theme root; legacy `layouts/…` builds must not scrub `assets/`.
///
/// `page_outputs` is the live set of page `output_path`s for this build: a
/// content page whose entity id is namespaced under `assets/` publishes into
/// this same subtree and must never be treated as an orphan theme asset.
///
/// Empty parent directories under `assets/` are removed best-effort. Ordinary
/// deletion errors are swallowed so a prior successful HTML publish is not
/// rolled back by a cleanup hiccup; an unsafe symlinked parent fails loudly.
pub fn scrubOrphanThemeAssets(
    io: Io,
    out_dir: Io.Dir,
    gpa: std.mem.Allocator,
    live_assets: []const AssetEntry,
    page_outputs: *const std.StringHashMapUnmanaged(void),
    victim_selection: *output_cleanup.CleanupVictimSelection,
) !void {
    scrubOrphanThemeAssetsInner(io, out_dir, gpa, live_assets, page_outputs, victim_selection) catch |err| switch (err) {
        error.TargetOutputSymlink => return err,
        else => {},
    };
}

fn scrubOrphanThemeAssetsInner(
    io: Io,
    out_dir: Io.Dir,
    gpa: std.mem.Allocator,
    live_assets: []const AssetEntry,
    page_outputs: *const std.StringHashMapUnmanaged(void),
    victim_selection: *output_cleanup.CleanupVictimSelection,
) !void {
    const root_stat = out_dir.statFile(io, "assets", .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => |e| return e,
    };
    if (root_stat.kind != .directory) return error.TargetOutputSymlink;
    var assets_dir = out_dir.openDir(io, "assets", .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        error.NotDir, error.SymLinkLoop => return error.TargetOutputSymlink,
        else => |e| return e,
    };
    defer assets_dir.close(io);

    var live: std.StringHashMapUnmanaged(void) = .empty;
    defer live.deinit(gpa);
    try live.ensureTotalCapacity(gpa, @intCast(live_assets.len));
    for (live_assets) |a| {
        try live.put(gpa, a.rel_path, {});
    }

    // Collect orphan paths first (walker invalidates if we delete mid-walk).
    var orphans: std.ArrayList([]u8) = .empty;
    defer {
        for (orphans.items) |p| gpa.free(p);
        orphans.deinit(gpa);
    }
    var directories: std.ArrayList([]u8) = .empty;
    defer {
        for (directories.items) |p| gpa.free(p);
        directories.deinit(gpa);
    }

    var walker = try assets_dir.walkSelectively(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        // entry.path is relative to assets/; theme-relative is assets/<path>.
        const rel = try std.fmt.allocPrint(gpa, "assets/{s}", .{entry.path});
        // Normalize separators if the host walk emits backslashes.
        for (rel) |*c| {
            if (c.* == '\\') c.* = '/';
        }
        if (entry.kind == .directory) {
            try directories.append(gpa, rel);
            try walker.enter(io, entry);
            continue;
        }
        if (entry.kind != .file and entry.kind != .sym_link) {
            gpa.free(rel);
            continue;
        }
        if (live.contains(rel)) {
            gpa.free(rel);
            continue;
        }
        // A content page can legitimately publish under `assets/` (entity id
        // namespaced there); it is a live page output, not an orphan asset.
        if (page_outputs.contains(rel)) {
            gpa.free(rel);
            continue;
        }
        if (!try victim_selection.mayDeleteScanCandidate(io, gpa, out_dir, rel)) {
            gpa.free(rel);
            continue;
        }
        try orphans.append(gpa, rel);
    }

    for (orphans.items) |rel| {
        output_cleanup.deleteFileConfined(io, out_dir, rel) catch |err| switch (err) {
            error.TargetOutputSymlink => return err,
            else => {},
        };
        // Best-effort prune empty parents under assets/ (not the root itself).
        var parent_opt = std.fs.path.dirname(rel);
        while (parent_opt) |parent| {
            if (parent.len == 0 or std.mem.eql(u8, parent, "assets")) break;
            output_cleanup.deleteDirConfined(io, out_dir, parent) catch |err| switch (err) {
                error.TargetOutputSymlink => return err,
                else => break,
            };
            parent_opt = std.fs.path.dirname(parent);
        }
    }

    std.mem.sort([]u8, directories.items, {}, struct {
        fn lessThan(_: void, a: []u8, b: []u8) bool {
            return a.len > b.len;
        }
    }.lessThan);
    for (directories.items) |rel| {
        output_cleanup.deleteDirConfined(io, out_dir, rel) catch |err| switch (err) {
            error.TargetOutputSymlink => return err,
            else => continue,
        };
    }
    output_cleanup.deleteDirConfined(io, out_dir, "assets") catch |err| switch (err) {
        error.TargetOutputSymlink => return err,
        else => {},
    };
}

// =============================================================================
// Tests
// =============================================================================

fn scrubOrphanThemeAssetsForTest(
    io: Io,
    out_dir: Io.Dir,
    gpa: std.mem.Allocator,
    live_assets: []const AssetEntry,
    page_outputs: *const std.StringHashMapUnmanaged(void),
) !void {
    var current_paths: std.ArrayList([]const u8) = .empty;
    defer current_paths.deinit(gpa);
    try current_paths.ensureTotalCapacity(gpa, @intCast(live_assets.len + page_outputs.count()));
    for (live_assets) |asset| current_paths.appendAssumeCapacity(asset.rel_path);
    var page_it = page_outputs.keyIterator();
    while (page_it.next()) |path| current_paths.appendAssumeCapacity(path.*);
    var current_outputs = output_cleanup.CurrentOutputs.init(current_paths.items);
    defer current_outputs.deinit(gpa);
    var victim_selection = output_cleanup.CleanupVictimSelection.init(null, &current_outputs);
    defer victim_selection.deinit(gpa);
    try scrubOrphanThemeAssets(io, out_dir, gpa, live_assets, page_outputs, &victim_selection);
}

test "themeRootFromLayoutPath derives parent of layouts/" {
    try std.testing.expectEqualStrings(
        "experimental-theme",
        themeRootFromLayoutPath("experimental-theme/layouts/main.html").?,
    );
    try std.testing.expectEqualStrings(
        "themes/docs",
        themeRootFromLayoutPath("themes/docs/layouts/home.html").?,
    );
    try std.testing.expect(themeRootFromLayoutPath("layouts/main.html") == null);
    try std.testing.expect(themeRootFromLayoutPath("main.html") == null);
    try std.testing.expect(themeRootFromLayoutPath("layouts/nested/main.html") == null);
}

test "validateAssetUrlPath rejects escapes and non-ASCII" {
    try assemble.validateAssetUrlPath("assets/css/docs.css");
    try std.testing.expectError(error.InvalidAssetUrl, assemble.validateAssetUrlPath("../assets/x.css"));
    try std.testing.expectError(error.InvalidAssetUrl, assemble.validateAssetUrlPath("assets/../x.css"));
    try std.testing.expectError(error.InvalidAssetUrl, assemble.validateAssetUrlPath("assets/foo bar.css"));
    try std.testing.expectError(error.InvalidAssetUrl, assemble.validateAssetUrlPath("assets/caf\xc3\xa9.css"));
}

test "loadThemeBundle rejects a backslash asset file name naming the file (#870)" {
    // Windows cannot store a literal '\\' in a file name: the fixture the
    // scenario needs cannot exist there.
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-theme-backslash", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const assets_css = try std.fmt.allocPrint(gpa, "{s}/theme/assets/css", .{work});
    defer gpa.free(assets_css);
    try cwd.createDirPath(io, assets_css);
    // A real file whose name contains a literal backslash (POSIX allows it).
    const weird = try std.fmt.allocPrint(gpa, "{s}/weird\\name.css", .{assets_css});
    defer gpa.free(weird);
    try cwd.writeFile(io, .{ .sub_path = weird, .data = "body{}" });

    const theme_root = try std.fmt.allocPrint(gpa, "{s}/theme", .{work});
    defer gpa.free(theme_root);

    try std.testing.expectError(error.AssetBackslashName, loadThemeBundle(io, gpa, cwd, theme_root, null));
}

test "loadThemeBundle and copy with collision detection" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-theme-copy", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const assets_css = try std.fmt.allocPrint(gpa, "{s}/theme/assets/css", .{work});
    defer gpa.free(assets_css);
    try cwd.createDirPath(io, assets_css);

    const css_path = try std.fmt.allocPrint(gpa, "{s}/docs.css", .{assets_css});
    defer gpa.free(css_path);
    try cwd.writeFile(io, .{ .sub_path = css_path, .data = "body{color:red}" });

    const footer_path = try std.fmt.allocPrint(gpa, "{s}/theme/footer.html", .{work});
    defer gpa.free(footer_path);
    try cwd.writeFile(io, .{ .sub_path = footer_path, .data = "<p>foot</p>" });

    const theme_root = try std.fmt.allocPrint(gpa, "{s}/theme", .{work});
    defer gpa.free(theme_root);

    var bundle = try loadThemeBundle(io, gpa, cwd, theme_root, null);
    defer bundle.deinit();

    try std.testing.expectEqualStrings("<p>foot</p>", bundle.footer());
    try std.testing.expectEqual(@as(usize, 1), bundle.assets.len);
    try std.testing.expectEqualStrings("assets/css/docs.css", bundle.assets[0].rel_path);
    try std.testing.expectEqualStrings("body{color:red}", bundle.assets[0].bytes);

    try requireReferencedAssets(&bundle, &.{"assets/css/docs.css"});
    try std.testing.expectError(error.AssetNotFound, requireReferencedAssets(&bundle, &.{"assets/missing.css"}));

    try checkAssetPageCollisions(gpa, bundle.assets, &.{"index.html"});
    try std.testing.expectError(
        error.AssetCollision,
        checkAssetPageCollisions(gpa, bundle.assets, &.{"assets/css/docs.css"}),
    );
    try std.testing.expectError(
        error.AssetCollision,
        checkAssetPageCollisions(gpa, bundle.assets, &.{"ASSETS/CSS/DOCS.CSS"}),
    );
    try std.testing.expectError(
        error.AssetCollision,
        checkAssetPageCollisions(gpa, bundle.assets, &.{"assets/css/docs.css/index.html"}),
    );

    const out_rel = try std.fmt.allocPrint(gpa, "{s}/out", .{work});
    defer gpa.free(out_rel);
    try cwd.createDirPath(io, out_rel);
    var out_dir = try cwd.openDir(io, out_rel, .{});
    defer out_dir.close(io);
    try copyAssetsToOutput(io, out_dir, bundle.assets);

    const copied = try readFileAlloc(io, out_dir, "assets/css/docs.css", gpa);
    defer gpa.free(copied);
    try std.testing.expectEqualStrings("body{color:red}", copied);

    const mat = try referencedAssetMaterial(gpa, &bundle, &.{"assets/css/docs.css"}, true);
    defer gpa.free(mat);
    try std.testing.expect(mat.len > 0);

    const empty_mat = try referencedAssetMaterial(gpa, &bundle, &.{}, false);
    defer gpa.free(empty_mat);
    try std.testing.expectEqual(@as(usize, 0), empty_mat.len);
}

test "empty theme root yields empty bundle" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();
    var bundle = try loadThemeBundle(io, gpa, cwd, "", null);
    defer bundle.deinit();
    try std.testing.expectEqual(@as(usize, 0), bundle.assets.len);
    try std.testing.expectEqual(@as(usize, 0), bundle.footer().len);
}

test "loadThemeBundle rejects invalid UTF-8 in footer.html" {
    // #62: footer must share the layout UTF-8 gate so every page does not
    // publish malformed HTML through {{footer}}.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-footer-utf8", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const theme_root = try std.fmt.allocPrint(gpa, "{s}/theme", .{work});
    defer gpa.free(theme_root);
    try cwd.createDirPath(io, theme_root);

    // Lone continuation byte — invalid UTF-8.
    const bad_footer = try std.fmt.allocPrint(gpa, "{s}/footer.html", .{theme_root});
    defer gpa.free(bad_footer);
    try cwd.writeFile(io, .{ .sub_path = bad_footer, .data = "ok\xc3" });

    try std.testing.expectError(error.FooterInvalidUtf8, loadThemeBundle(io, gpa, cwd, theme_root, null));

    // Valid UTF-8 still loads.
    try cwd.writeFile(io, .{ .sub_path = bad_footer, .data = "<p>café</p>" });
    var bundle = try loadThemeBundle(io, gpa, cwd, theme_root, null);
    defer bundle.deinit();
    try std.testing.expectEqualStrings("<p>café</p>", bundle.footer());
}

test "scrubOrphanThemeAssets removes deleted and renamed assets" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-theme-orphan", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const out_rel = try std.fmt.allocPrint(gpa, "{s}/out", .{work});
    defer gpa.free(out_rel);
    try cwd.createDirPath(io, out_rel);
    var out_dir = try cwd.openDir(io, out_rel, .{ .iterate = true });
    defer out_dir.close(io);

    // Seed published tree with two assets (prior build).
    try out_dir.createDirPath(io, "assets/css");
    try out_dir.writeFile(io, .{ .sub_path = "assets/css/old.css", .data = "old" });
    try out_dir.writeFile(io, .{ .sub_path = "assets/css/keep.css", .data = "keep" });
    try out_dir.createDirPath(io, "assets/fonts");
    try out_dir.writeFile(io, .{ .sub_path = "assets/fonts/gone.woff", .data = "font" });

    // Live inventory: keep.css remains; old.css renamed away; fonts gone.
    const keep_path = try gpa.dupe(u8, "assets/css/keep.css");
    defer gpa.free(keep_path);
    const keep_bytes = try gpa.dupe(u8, "keep");
    defer gpa.free(keep_bytes);
    const live = [_]AssetEntry{.{ .rel_path = keep_path, .bytes = keep_bytes }};

    // No content pages published under assets/ in this build.
    var no_pages: std.StringHashMapUnmanaged(void) = .empty;
    defer no_pages.deinit(gpa);

    try scrubOrphanThemeAssetsForTest(io, out_dir, gpa, &live, &no_pages);

    try out_dir.access(io, "assets/css/keep.css", .{});
    try std.testing.expectError(error.FileNotFound, out_dir.access(io, "assets/css/old.css", .{}));
    try std.testing.expectError(error.FileNotFound, out_dir.access(io, "assets/fonts/gone.woff", .{}));

    // Empty inventory removes the (now-empty) assets/ tree.
    try scrubOrphanThemeAssetsForTest(io, out_dir, gpa, &.{}, &no_pages);
    try std.testing.expectError(error.FileNotFound, out_dir.access(io, "assets", .{}));
}

test "scrubOrphanThemeAssets preserves page outputs published under assets/" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-theme-scrub-pageout", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const out_rel = try std.fmt.allocPrint(gpa, "{s}/out", .{work});
    defer gpa.free(out_rel);
    try cwd.createDirPath(io, out_rel);
    var out_dir = try cwd.openDir(io, out_rel, .{ .iterate = true });
    defer out_dir.close(io);

    // A theme asset and a content page that legitimately publishes under assets/.
    try out_dir.createDirPath(io, "assets/css");
    try out_dir.writeFile(io, .{ .sub_path = "assets/css/theme.css", .data = "css" });
    try out_dir.writeFile(io, .{ .sub_path = "assets/css/docs.html", .data = "<page>" });

    const theme_css = try gpa.dupe(u8, "assets/css/theme.css");
    defer gpa.free(theme_css);
    const css_bytes = try gpa.dupe(u8, "css");
    defer gpa.free(css_bytes);
    const live = [_]AssetEntry{.{ .rel_path = theme_css, .bytes = css_bytes }};

    // The build's live page-output set carries the assets/-namespaced page.
    var page_outputs: std.StringHashMapUnmanaged(void) = .empty;
    defer page_outputs.deinit(gpa);
    try page_outputs.put(gpa, "assets/css/docs.html", {});

    try scrubOrphanThemeAssetsForTest(io, out_dir, gpa, &live, &page_outputs);

    // Theme asset kept; page output NOT scrubbed as a false orphan.
    try out_dir.access(io, "assets/css/theme.css", .{});
    try out_dir.access(io, "assets/css/docs.html", .{});

    // Worst variant: an empty theme inventory must not wipe the page output.
    try scrubOrphanThemeAssetsForTest(io, out_dir, gpa, &.{}, &page_outputs);
    try out_dir.access(io, "assets/css/docs.html", .{});
}

test "scrubOrphanThemeAssets rejects a symlinked assets root and preserves the outside victim" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const victim_bytes = "Victim\n";
    try tmp.dir.createDirPath(io, "outside");
    try tmp.dir.writeFile(io, .{ .sub_path = "outside/victim.css", .data = victim_bytes });
    tmp.dir.symLink(io, "outside", "assets", .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    var no_pages: std.StringHashMapUnmanaged(void) = .empty;
    defer no_pages.deinit(gpa);
    try std.testing.expectError(
        error.TargetOutputSymlink,
        scrubOrphanThemeAssetsForTest(io, tmp.dir, gpa, &.{}, &no_pages),
    );
    const victim_after = try tmp.dir.readFileAlloc(io, "outside/victim.css", gpa, .unlimited);
    defer gpa.free(victim_after);
    try std.testing.expectEqualStrings(victim_bytes, victim_after);
}

test "scrubOrphanThemeAssets removes a nested symlink without following it" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const victim_bytes = "Victim\n";
    try tmp.dir.createDirPath(io, "assets");
    try tmp.dir.createDirPath(io, "outside");
    try tmp.dir.writeFile(io, .{ .sub_path = "outside/victim.css", .data = victim_bytes });
    tmp.dir.symLink(io, "../outside", "assets/link", .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    var no_pages: std.StringHashMapUnmanaged(void) = .empty;
    defer no_pages.deinit(gpa);
    try scrubOrphanThemeAssetsForTest(io, tmp.dir, gpa, &.{}, &no_pages);

    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "assets", .{}));
    const victim_after = try tmp.dir.readFileAlloc(io, "outside/victim.css", gpa, .unlimited);
    defer gpa.free(victim_after);
    try std.testing.expectEqualStrings(victim_bytes, victim_after);
}

test "loadThemeBundle rejects asset file symlink when host allows" {
    if (@import("builtin").os.tag == .windows) return;

    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = Io.Dir.cwd();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/boris-theme-symlink", .{tmp.sub_path});
    defer gpa.free(work);
    try cwd.createDirPath(io, work);

    const css_dir = try std.fmt.allocPrint(gpa, "{s}/theme/assets/css", .{work});
    defer gpa.free(css_dir);
    try cwd.createDirPath(io, css_dir);

    const real = try std.fmt.allocPrint(gpa, "{s}/real.css", .{css_dir});
    defer gpa.free(real);
    try cwd.writeFile(io, .{ .sub_path = real, .data = "body{}" });

    var theme_assets = try cwd.openDir(io, css_dir, .{});
    defer theme_assets.close(io);
    theme_assets.symLink(io, "real.css", "docs.css", .{}) catch |err| switch (err) {
        error.AccessDenied, error.PermissionDenied => return,
        else => return err,
    };

    const theme_root = try std.fmt.allocPrint(gpa, "{s}/theme", .{work});
    defer gpa.free(theme_root);
    try std.testing.expectError(error.AssetSymlink, loadThemeBundle(io, gpa, cwd, theme_root, null));
}
