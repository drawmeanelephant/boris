//! Canonical source-model projection (`boris scan`).
//!
//! The renderer is pure and deterministic. Its input is populated by the
//! shared compiler pipeline; this module owns only the JSON shape.

const std = @import("std");
const page_mod = @import("page.zig");
const identity = @import("identity.zig");
const json_out = @import("json_out.zig");

pub const schema_version = "1.0.0";
pub const format_name = "boris-source-model";

pub const Provenance = struct {
    boris_version: []const u8,
    compiler_id: []const u8,
    vcs_revision: []const u8,
};

pub const IdSource = enum {
    path,
    frontmatter,

    pub fn name(self: IdSource) []const u8 {
        return @tagName(self);
    }
};

pub const KeyEvent = struct {
    key: ?[]const u8,
    normalized_key: ?[]const u8,
    recognized: bool,
    status: page_mod.FrontmatterKeyStatus,
    line: u32,
    column: u32,
};

pub const NormalizedFrontmatter = struct {
    id: ?[]const u8 = null,
    title: ?[]const u8 = null,
    parent: ?[]const u8 = null,
    status: ?[]const u8 = null,
    tags: []const []const u8 = &.{},
    relations: []const page_mod.SemanticRelation = &.{},
    published_at: ?[]const u8 = null,
    summary: ?[]const u8 = null,
    servings: ?page_mod.Servings = null,
};

pub const Frontmatter = struct {
    present: bool,
    complete: bool,
    keys: []const KeyEvent = &.{},
    normalized: NormalizedFrontmatter = .{},
};

pub const Page = struct {
    id: []const u8,
    path_id: []const u8,
    id_source: IdSource,
    source_path: []const u8,
    input_family: identity.ContentKind,
    parent: ?[]const u8 = null,
    relations: []const page_mod.SemanticRelation = &.{},
    frontmatter: Frontmatter,
};

fn writeOptionalString(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, s: ?[]const u8) !void {
    if (s) |v| try json_out.writeString(buf, gpa, v) else try json_out.writeNull(buf, gpa);
}

fn writeStringArray(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, values: []const []const u8) !void {
    try buf.append(gpa, '[');
    for (values, 0..) |value, i| {
        if (i > 0) try buf.appendSlice(gpa, ", ");
        try json_out.writeString(buf, gpa, value);
    }
    try buf.append(gpa, ']');
}

fn writeRelations(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, relations: []const page_mod.SemanticRelation) !void {
    try buf.append(gpa, '[');
    for (relations, 0..) |relation, i| {
        if (i > 0) try buf.appendSlice(gpa, ", ");
        try buf.appendSlice(gpa, "{\"kind\": ");
        try json_out.writeString(buf, gpa, relation.kind.name());
        try buf.appendSlice(gpa, ", \"target\": ");
        try json_out.writeString(buf, gpa, relation.target);
        try buf.append(gpa, '}');
    }
    try buf.append(gpa, ']');
}

fn writeEndpoint(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, endpoint_type: []const u8, value: []const u8, indent_level: usize) !void {
    try buf.appendSlice(gpa, "{\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"type\": ");
    try json_out.writeString(buf, gpa, endpoint_type);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"value\": ");
    try json_out.writeString(buf, gpa, value);
    try buf.append(gpa, '\n');
    try json_out.indent(buf, gpa, indent_level);
    try buf.append(gpa, '}');
}

const Endpoint = struct { type: []const u8, value: []const u8 };
const EdgeOut = struct {
    type: []const u8,
    from: Endpoint,
    to: Endpoint,
    relation: ?[]const u8 = null,
};

fn endpointLess(a: Endpoint, b: Endpoint) bool {
    const type_order = std.mem.order(u8, a.type, b.type);
    if (type_order != .eq) return type_order == .lt;
    return std.mem.order(u8, a.value, b.value) == .lt;
}

fn endpointEql(a: Endpoint, b: Endpoint) bool {
    return std.mem.eql(u8, a.type, b.type) and std.mem.eql(u8, a.value, b.value);
}

fn edgeLess(_: void, a: EdgeOut, b: EdgeOut) bool {
    const type_order = std.mem.order(u8, a.type, b.type);
    if (type_order != .eq) return type_order == .lt;
    if (!endpointEql(a.from, b.from)) return endpointLess(a.from, b.from);
    if (!endpointEql(a.to, b.to)) return endpointLess(a.to, b.to);
    const ar = a.relation orelse "";
    const br = b.relation orelse "";
    return std.mem.order(u8, ar, br) == .lt;
}

fn edgeEql(a: EdgeOut, b: EdgeOut) bool {
    const ar = a.relation orelse "";
    const br = b.relation orelse "";
    return std.mem.eql(u8, a.type, b.type) and endpointEql(a.from, b.from) and
        endpointEql(a.to, b.to) and std.mem.eql(u8, ar, br);
}

fn writeNormalizedFrontmatter(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, fm: NormalizedFrontmatter, indent_level: usize) !void {
    try buf.appendSlice(gpa, "{\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"id\": ");
    try writeOptionalString(buf, gpa, fm.id);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"title\": ");
    try writeOptionalString(buf, gpa, fm.title);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"parent\": ");
    try writeOptionalString(buf, gpa, fm.parent);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"status\": ");
    try writeOptionalString(buf, gpa, fm.status);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"tags\": ");
    try writeStringArray(buf, gpa, fm.tags);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"relations\": ");
    try writeRelations(buf, gpa, fm.relations);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"published_at\": ");
    try writeOptionalString(buf, gpa, fm.published_at);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"summary\": ");
    try writeOptionalString(buf, gpa, fm.summary);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, indent_level + 1);
    try buf.appendSlice(gpa, "\"servings\": ");
    if (fm.servings) |servings| {
        try buf.appendSlice(gpa, "{\"count\": ");
        try json_out.writeUsize(buf, gpa, servings.count);
        try buf.appendSlice(gpa, ", \"authored\": ");
        try json_out.writeString(buf, gpa, servings.authored);
        try buf.append(gpa, '}');
    } else {
        try json_out.writeNull(buf, gpa);
    }
    try buf.append(gpa, '\n');
    try json_out.indent(buf, gpa, indent_level);
    try buf.append(gpa, '}');
}

fn writeDiagnostic(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, d: anytype) !void {
    try json_out.indent(buf, gpa, 2);
    try buf.appendSlice(gpa, "{\n");
    try json_out.indent(buf, gpa, 3);
    try buf.appendSlice(gpa, "\"severity\": ");
    try json_out.writeString(buf, gpa, d.severity.jsonName());
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, 3);
    try buf.appendSlice(gpa, "\"code\": ");
    try json_out.writeString(buf, gpa, d.code.name());
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, 3);
    try buf.appendSlice(gpa, "\"message\": ");
    try json_out.writeString(buf, gpa, d.message);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, 3);
    try buf.appendSlice(gpa, "\"remediation\": ");
    try json_out.writeString(buf, gpa, d.remediation);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, 3);
    try buf.appendSlice(gpa, "\"sourcePath\": ");
    if (d.source_path.len == 0) try json_out.writeNull(buf, gpa) else try json_out.writeString(buf, gpa, d.source_path);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, 3);
    try buf.appendSlice(gpa, "\"line\": ");
    try json_out.writeOptionalU32(buf, gpa, d.line);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, 3);
    try buf.appendSlice(gpa, "\"column\": ");
    try json_out.writeOptionalU32(buf, gpa, d.column);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(buf, gpa, 3);
    try buf.appendSlice(gpa, "\"id\": ");
    if (d.id.len == 0) try json_out.writeNull(buf, gpa) else try json_out.writeString(buf, gpa, d.id);
    try buf.append(gpa, '\n');
    try json_out.indent(buf, gpa, 2);
    try buf.append(gpa, '}');
}

/// Render the canonical source model. `result` is the shared pipeline result;
/// strings are borrowed and the returned bytes are owned by the caller.
pub fn render(gpa: std.mem.Allocator, result: anytype, provenance: Provenance) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(gpa);

    var edges: std.ArrayList(EdgeOut) = .empty;
    defer edges.deinit(gpa);

    for (result.source_pages.items) |page| {
        if (page.parent) |parent| {
            try edges.append(gpa, .{
                .type = "parent",
                .from = .{ .type = "page", .value = page.id },
                .to = .{ .type = "page", .value = parent },
            });
        }
        for (page.relations) |relation| {
            try edges.append(gpa, .{
                .type = "semantic",
                .from = .{ .type = "page", .value = page.id },
                .to = .{ .type = "page", .value = relation.target },
                .relation = relation.kind.name(),
            });
        }
    }
    for (result.edges.items) |edge| {
        if (std.mem.eql(u8, edge.kind, "parent")) continue;
        try edges.append(gpa, .{
            .type = edge.kind,
            .from = .{ .type = edge.from.type.name(), .value = edge.from.value },
            .to = .{ .type = edge.to.type.name(), .value = edge.to.value },
        });
    }
    std.mem.sort(EdgeOut, edges.items, {}, edgeLess);
    var write_index: usize = 0;
    for (edges.items) |edge| {
        if (write_index == 0 or !edgeEql(edges.items[write_index - 1], edge)) {
            edges.items[write_index] = edge;
            write_index += 1;
        }
    }
    edges.items.len = write_index;

    try buf.appendSlice(gpa, "{\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"format\": ");
    try json_out.writeString(&buf, gpa, format_name);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"schemaVersion\": ");
    try json_out.writeString(&buf, gpa, schema_version);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"borisVersion\": ");
    try json_out.writeString(&buf, gpa, provenance.boris_version);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"compiler\": ");
    try json_out.writeString(&buf, gpa, provenance.compiler_id);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"vcsRevision\": ");
    try json_out.writeString(&buf, gpa, provenance.vcs_revision);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"contentRoot\": ");
    try json_out.writeString(&buf, gpa, result.content_root);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"inputFormat\": ");
    try json_out.writeString(&buf, gpa, @tagName(result.input_format));
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"ok\": ");
    try json_out.writeBool(&buf, gpa, result.ok);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"graphFrozen\": ");
    try json_out.writeBool(&buf, gpa, result.graph_frozen);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"pageCount\": ");
    try json_out.writeUsize(&buf, gpa, result.source_pages.items.len);
    try buf.appendSlice(gpa, ",\n");
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"errorCount\": ");
    try json_out.writeUsize(&buf, gpa, result.errorCount());
    try buf.appendSlice(gpa, ",\n");

    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"pages\": [\n");
    for (result.source_pages.items, 0..) |page, i| {
        try json_out.indent(&buf, gpa, 2);
        try buf.appendSlice(gpa, "{\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"id\": ");
        try json_out.writeString(&buf, gpa, page.id);
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"pathId\": ");
        try json_out.writeString(&buf, gpa, page.path_id);
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"idSource\": ");
        try json_out.writeString(&buf, gpa, page.id_source.name());
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"sourcePath\": ");
        try json_out.writeString(&buf, gpa, page.source_path);
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"inputFamily\": ");
        try json_out.writeString(&buf, gpa, @tagName(page.input_family));
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"parent\": ");
        try writeOptionalString(&buf, gpa, page.parent);
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"relations\": ");
        try writeRelations(&buf, gpa, page.relations);
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"frontmatter\": {\n");
        try json_out.indent(&buf, gpa, 4);
        try buf.appendSlice(gpa, "\"present\": ");
        try json_out.writeBool(&buf, gpa, page.frontmatter.present);
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 4);
        try buf.appendSlice(gpa, "\"complete\": ");
        try json_out.writeBool(&buf, gpa, page.frontmatter.complete);
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 4);
        try buf.appendSlice(gpa, "\"keys\": [\n");
        for (page.frontmatter.keys, 0..) |key, ki| {
            try json_out.indent(&buf, gpa, 5);
            try buf.appendSlice(gpa, "{\n");
            try json_out.indent(&buf, gpa, 6);
            try buf.appendSlice(gpa, "\"key\": ");
            try writeOptionalString(&buf, gpa, key.key);
            try buf.appendSlice(gpa, ",\n");
            try json_out.indent(&buf, gpa, 6);
            try buf.appendSlice(gpa, "\"normalizedKey\": ");
            try writeOptionalString(&buf, gpa, key.normalized_key);
            try buf.appendSlice(gpa, ",\n");
            try json_out.indent(&buf, gpa, 6);
            try buf.appendSlice(gpa, "\"recognized\": ");
            try json_out.writeBool(&buf, gpa, key.recognized);
            try buf.appendSlice(gpa, ",\n");
            try json_out.indent(&buf, gpa, 6);
            try buf.appendSlice(gpa, "\"status\": ");
            try json_out.writeString(&buf, gpa, key.status.name());
            try buf.appendSlice(gpa, ",\n");
            try json_out.indent(&buf, gpa, 6);
            try buf.appendSlice(gpa, "\"line\": ");
            try json_out.writeUsize(&buf, gpa, key.line);
            try buf.appendSlice(gpa, ",\n");
            try json_out.indent(&buf, gpa, 6);
            try buf.appendSlice(gpa, "\"column\": ");
            try json_out.writeUsize(&buf, gpa, key.column);
            try buf.append(gpa, '\n');
            try json_out.indent(&buf, gpa, 5);
            try buf.append(gpa, '}');
            if (ki + 1 < page.frontmatter.keys.len) try buf.append(gpa, ',');
            try buf.append(gpa, '\n');
        }
        try json_out.indent(&buf, gpa, 4);
        try buf.appendSlice(gpa, "],\n");
        try json_out.indent(&buf, gpa, 4);
        try buf.appendSlice(gpa, "\"normalized\": ");
        try writeNormalizedFrontmatter(&buf, gpa, page.frontmatter.normalized, 4);
        try buf.append(gpa, '\n');
        try json_out.indent(&buf, gpa, 3);
        try buf.append(gpa, '}');
        try buf.append(gpa, '\n');
        try json_out.indent(&buf, gpa, 2);
        try buf.append(gpa, '}');
        if (i + 1 < result.source_pages.items.len) try buf.append(gpa, ',');
        try buf.append(gpa, '\n');
    }
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "],\n");

    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"edges\": [\n");
    for (edges.items, 0..) |edge, i| {
        try json_out.indent(&buf, gpa, 2);
        try buf.appendSlice(gpa, "{\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"type\": ");
        try json_out.writeString(&buf, gpa, edge.type);
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"from\": ");
        try writeEndpoint(&buf, gpa, edge.from.type, edge.from.value, 3);
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"to\": ");
        try writeEndpoint(&buf, gpa, edge.to.type, edge.to.value, 3);
        try buf.appendSlice(gpa, ",\n");
        try json_out.indent(&buf, gpa, 3);
        try buf.appendSlice(gpa, "\"relation\": ");
        try writeOptionalString(&buf, gpa, edge.relation);
        try buf.append(gpa, '\n');
        try json_out.indent(&buf, gpa, 2);
        try buf.append(gpa, '}');
        if (i + 1 < edges.items.len) try buf.append(gpa, ',');
        try buf.append(gpa, '\n');
    }
    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "],\n");

    try json_out.indent(&buf, gpa, 1);
    try buf.appendSlice(gpa, "\"diagnostics\": ");
    if (result.diagnostics.items.len == 0) {
        try buf.appendSlice(gpa, "[]\n");
    } else {
        try buf.appendSlice(gpa, "[\n");
        for (result.diagnostics.items, 0..) |d, i| {
            try writeDiagnostic(&buf, gpa, d);
            if (i + 1 < result.diagnostics.items.len) try buf.append(gpa, ',');
            try buf.append(gpa, '\n');
        }
        try json_out.indent(&buf, gpa, 1);
        try buf.appendSlice(gpa, "]\n");
    }
    try buf.appendSlice(gpa, "}\n");
    return try buf.toOwnedSlice(gpa);
}
