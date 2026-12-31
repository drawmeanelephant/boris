const std = @import("std");
const parser = @import("parser.zig");
const Allocator = std.mem.Allocator;

pub const Unit = struct {
    path: []const u8,
    file: parser.ParsedFile,
};

pub const Inspection = struct {
    failed: bool,
    output: []const u8,
};

const SyntaxDiag = struct {
    code: []const u8,
    start: usize,
    end: usize,
};

const Failure = struct {
    code: []const u8,
    path: []const u8,
    start: usize,
    end: usize,
};

const Span = struct {
    path: []const u8,
    start: usize,
    end: usize,
};

const Origin = struct {
    span: Span,
    include_chain: []const Span,
};

const ProvenanceEntry = struct {
    pointer: []const u8,
    origins: []const Origin,
};

const Provenance = struct {
    page: []const u8,
    entries: []const ProvenanceEntry,
};

const GraphNode = struct {
    kind: []const u8,
    id: []const u8,
};

const GraphEdge = struct {
    from: GraphNode,
    relation: []const u8,
    to: GraphNode,
    at: Span,
    include_chain: []const Span,
};

const Site = struct {
    unit: usize,
    index: usize,
    chain: []const Span,
};

const Expanded = struct {
    blocks: []const Site,
    edges: []const GraphEdge,
    failure: ?Failure,
};

const Inline = union(enum) {
    text: []const u8,
    endnote_ref: struct {
        number: u64,
        occurrence: u64,
    },
};

const BlockKind = enum { heading, paragraph, pony };

const Block = struct {
    kind: BlockKind,
    level: u64 = 0,
    id: []const u8 = "",
    children: []const Inline = &.{},
};

const BodyFootnote = struct {
    number: u64,
    id: []const u8,
    children: []const Inline,
    occurrences: u64,
};

const Body = struct {
    page: []const u8,
    blocks: []const Block,
    endnotes: []const BodyFootnote,
};

const LowerNote = struct {
    id: []const u8,
    number: u64 = 0,
    occurrences: u64 = 0,
    text: []const u8 = "",
    defined: bool = false,
    unit: usize,
    index: usize,
};

const Lowered = struct {
    body: Body,
    failure: ?Failure,
};

const Buffer = struct {
    allocator: Allocator,
    data: std.ArrayList(u8) = .empty,

    fn add(self: *Buffer, bytes: []const u8) !void {
        try self.data.appendSlice(self.allocator, bytes);
    }

    fn byte(self: *Buffer, value: u8) !void {
        try self.data.append(self.allocator, value);
    }

    fn number(self: *Buffer, value: u64) !void {
        if (value == 0) {
            try self.byte('0');
            return;
        }
        var digits: [24]u8 = undefined;
        var pos: usize = digits.len;
        var current = value;
        while (current > 0) {
            pos -= 1;
            digits[pos] = @intCast('0' + (current % 10));
            current /= 10;
        }
        try self.add(digits[pos..]);
    }

    fn quote(self: *Buffer, value: []const u8) !void {
        const hex = "0123456789abcdef";
        try self.byte('"');
        for (value) |byte_value| {
            if (byte_value == '"') {
                try self.add("\\\"");
            } else if (byte_value == '\\') {
                try self.add("\\\\");
            } else if (byte_value < 32) {
                try self.add("\\u00");
                try self.byte(hex[@as(usize, byte_value >> 4)]);
                try self.byte(hex[@as(usize, byte_value & 15)]);
            } else {
                try self.byte(byte_value);
            }
        }
        try self.byte('"');
    }

    fn finish(self: *Buffer) ![]u8 {
        return self.allocator.dupe(u8, self.data.items);
    }
};

fn syntax(code: []const u8, start: usize, end: usize) SyntaxDiag {
    return .{ .code = code, .start = start, .end = end };
}

fn rootIs(file: *const parser.ParsedFile, kind: parser.RootKind) bool {
    return if (file.tree.root) |root| root == kind else false;
}

fn node(file: *const parser.ParsedFile, index: usize) *const parser.SyntaxNode {
    return &file.tree.nodes[index];
}

fn word(file: *const parser.ParsedFile, index: usize) []const u8 {
    const n = file.tree.nodes[index];
    return file.source[n.token_start..n.token_end];
}

fn fieldName(file: *const parser.ParsedFile, n: *const parser.SyntaxNode) []const u8 {
    return file.source[n.field_start..n.field_end];
}

fn field(file: *const parser.ParsedFile, record: usize, name: []const u8) usize {
    var i = record + 1;
    while (i < file.tree.nodes[record].next) {
        const n = file.tree.nodes[i];
        if (n.has_field and std.mem.eql(u8, fieldName(file, &n), name)) return i;
        i = n.next;
    }
    return 0;
}

fn decoded(file: *const parser.ParsedFile, index: usize) []const u8 {
    return file.tree.nodes[index].decoded;
}

fn at(unit: *const Unit, index: usize) Span {
    const n = unit.file.tree.nodes[index];
    return .{ .path = unit.path, .start = n.token_start, .end = n.end };
}

fn spanValid(path: []const u8, start: usize, end: usize) bool {
    if (start > end or path.len == 0 or path[0] == '/') return false;
    if (std.mem.indexOfScalar(u8, path, '\\') != null) return false;
    if (end > 4294967295) return false;
    if (std.mem.indexOfScalar(u8, path, '?') != null) return false;
    if (std.mem.indexOfScalar(u8, path, '#') != null) return false;
    for (path) |byte| {
        if (byte < 32 or byte == 127) return false;
    }
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

fn includePathValid(path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, "includes/")) return false;
    if (!std.mem.endsWith(u8, path, ".bmark")) return false;
    if (std.mem.indexOfScalar(u8, path, '\\') != null) return false;
    if (std.mem.indexOfScalar(u8, path, '?') != null) return false;
    if (std.mem.indexOfScalar(u8, path, '#') != null) return false;
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    for (path) |byte| {
        if (byte < 32 or byte == 127) return false;
    }
    return true;
}

fn nonblank(value: []const u8) bool {
    for (value) |byte| {
        if (byte != 32 and (byte < 9 or byte > 13)) return true;
    }
    return false;
}

fn metadataIdValid(value: []const u8) bool {
    var need_word = true;
    for (value) |byte| {
        if ((byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9')) {
            need_word = false;
        } else if (!need_word and (byte == '-' or byte == '/')) {
            need_word = true;
        } else {
            return false;
        }
    }
    return !need_word;
}

fn recordIdValid(value: []const u8) bool {
    if (value.len == 0 or value.len > 64) return false;
    if (value[0] < 'a' or value[0] > 'z') return false;
    for (value) |byte| {
        if (!((byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or byte == '-')) return false;
    }
    return true;
}

fn plainValid(value: []const u8) bool {
    for (value) |byte| {
        if (byte == '\n' or byte == '\r' or byte == '\\' or byte == '`' or
            byte == '*' or byte == '_' or byte == '[' or byte == ']' or
            byte == '<' or byte == '>' or byte == '&' or byte == '!')
        {
            return false;
        }
    }
    return true;
}

fn metadataError(allocator: Allocator, file: *const parser.ParsedFile) !?SyntaxDiag {
    if (file.tree.error_diag) |err| return syntax(err.code, err.start, err.end);
    const nodes = file.tree.nodes;
    const root = nodes[0];
    var i: usize = 1;
    while (i < root.next) {
        const n = &nodes[i];
        if (n.kind == .array) {
            var count: usize = 0;
            var j: usize = i + 1;
            while (j < n.next) : (j = nodes[j].next) count += 1;
            if (count > 4096) return syntax("ELIMIT", n.token_start, n.end);
        }
        i = n.next;
    }

    var seen: std.ArrayList([]const u8) = .empty;
    i = 1;
    while (i < root.next) {
        const n = &nodes[i];
        if (n.has_field) {
            const name = fieldName(file, n);
            const known = std.mem.eql(u8, name, "needs") or std.mem.eql(u8, name, "body") or
                (rootIs(file, .document) and (std.mem.eql(u8, name, "id") or
                    std.mem.eql(u8, name, "title") or std.mem.eql(u8, name, "summary") or
                    std.mem.eql(u8, name, "tags") or std.mem.eql(u8, name, "sources")));
            if (!known) return syntax("ETYPE", n.field_start, n.field_end);
            for (seen.items) |previous| {
                if (std.mem.eql(u8, previous, name)) return syntax("ETYPE", n.field_start, n.field_end);
            }
            try seen.append(allocator, name);
            const scalar = std.mem.eql(u8, name, "id") or std.mem.eql(u8, name, "title") or std.mem.eql(u8, name, "summary");
            if ((scalar and n.kind != .string) or (!scalar and n.kind != .array)) {
                return syntax("ETYPE", n.token_start, n.end);
            }
            if ((std.mem.eql(u8, name, "id") and !metadataIdValid(n.decoded)) or
                (std.mem.eql(u8, name, "title") and !nonblank(n.decoded)))
            {
                return syntax("ETYPE", n.token_start, n.end);
            }
            if (!scalar) {
                var tags: std.ArrayList([]const u8) = .empty;
                var j: usize = i + 1;
                while (j < n.next) {
                    const item = &nodes[j];
                    const strings = std.mem.eql(u8, name, "tags") or std.mem.eql(u8, name, "needs");
                    if ((strings and item.kind != .string) or (!strings and item.kind != .record)) {
                        return syntax("ETYPE", item.token_start, item.end);
                    }
                    if (std.mem.eql(u8, name, "tags")) {
                        if (!nonblank(item.decoded)) return syntax("ETYPE", item.token_start, item.end);
                        for (tags.items) |previous_tag| {
                            if (std.mem.eql(u8, previous_tag, item.decoded)) {
                                return syntax("ETYPE", item.token_start, item.end);
                            }
                        }
                        try tags.append(allocator, item.decoded);
                    }
                    if (std.mem.eql(u8, name, "sources") and !std.mem.eql(u8, word(file, j), "Source")) {
                        return syntax("ETYPE", item.token_start, item.end);
                    }
                    j = item.next;
                }
            }
        }
        i = n.next;
    }

    var has_id = false;
    var has_title = false;
    var has_needs = false;
    var has_body = false;
    for (seen.items) |name| {
        if (std.mem.eql(u8, name, "id")) has_id = true;
        if (std.mem.eql(u8, name, "title")) has_title = true;
        if (std.mem.eql(u8, name, "needs")) has_needs = true;
        if (std.mem.eql(u8, name, "body")) has_body = true;
    }
    if (!has_needs or !has_body or (rootIs(file, .document) and (!has_id or !has_title))) {
        return syntax("ETYPE", root.token_start, root.end);
    }
    return null;
}

fn recordError(allocator: Allocator, file: *const parser.ParsedFile, index: usize, name: []const u8) !?SyntaxDiag {
    const nodes = file.tree.nodes;
    const n = nodes[index];
    if (n.kind != .record or !std.mem.eql(u8, word(file, index), name)) {
        return syntax("ETYPE", n.token_start, n.end);
    }
    var seen: std.ArrayList([]const u8) = .empty;
    var i = index + 1;
    while (i < n.next) {
        const child = &nodes[i];
        if (child.has_field) {
            const key = fieldName(file, child);
            const known = (std.mem.eql(u8, name, "Heading") and
                (std.mem.eql(u8, key, "level") or std.mem.eql(u8, key, "id") or std.mem.eql(u8, key, "text"))) or
                (std.mem.eql(u8, name, "Paragraph") and std.mem.eql(u8, key, "content")) or
                (std.mem.eql(u8, name, "Text") and std.mem.eql(u8, key, "text")) or
                (std.mem.eql(u8, name, "Note") and std.mem.eql(u8, key, "id")) or
                (std.mem.eql(u8, name, "Footnote") and (std.mem.eql(u8, key, "id") or std.mem.eql(u8, key, "text"))) or
                (std.mem.eql(u8, name, "Include") and std.mem.eql(u8, key, "path")) or
                (std.mem.eql(u8, name, "Source") and (std.mem.eql(u8, key, "id") or
                    std.mem.eql(u8, key, "title") or std.mem.eql(u8, key, "author") or std.mem.eql(u8, key, "url")));
            if (!known) return syntax("ETYPE", child.field_start, child.field_end);
            for (seen.items) |prior| {
                if (std.mem.eql(u8, prior, key)) return syntax("ETYPE", child.field_start, child.field_end);
            }
            try seen.append(allocator, key);
            const expected: parser.NodeKind = if (std.mem.eql(u8, key, "level"))
                .integer
            else if (std.mem.eql(u8, key, "content"))
                .array
            else
                .string;
            if (child.kind != expected) return syntax("ETYPE", child.token_start, child.end);
            if (std.mem.eql(u8, key, "id") and !recordIdValid(child.decoded)) {
                return syntax("ETYPE", child.token_start, child.end);
            }
            if ((std.mem.eql(u8, key, "title") or std.mem.eql(u8, key, "author") or
                std.mem.eql(u8, key, "url") or std.mem.eql(u8, key, "path")) and !nonblank(child.decoded))
            {
                return syntax("ETYPE", child.token_start, child.end);
            }
            if (std.mem.eql(u8, name, "Footnote") and std.mem.eql(u8, key, "text") and !plainValid(child.decoded)) {
                return syntax("ETYPE", child.token_start, child.end);
            }
            if (std.mem.eql(u8, key, "level")) {
                const level = word(file, i);
                if (!(std.mem.eql(u8, level, "1") or std.mem.eql(u8, level, "2") or
                    std.mem.eql(u8, level, "3") or std.mem.eql(u8, level, "4") or
                    std.mem.eql(u8, level, "5") or std.mem.eql(u8, level, "6")))
                {
                    return syntax("ETYPE", child.token_start, child.end);
                }
            }
            if (std.mem.eql(u8, key, "content")) {
                if (i + 1 == child.next) return syntax("ETYPE", child.token_start, child.end);
                var j = i + 1;
                var count: usize = 0;
                while (j < child.next) {
                    count += 1;
                    const item = &nodes[j];
                    if (item.kind != .record) return syntax("ETYPE", item.token_start, item.end);
                    const inline_name = word(file, j);
                    if (!std.mem.eql(u8, inline_name, "Text") and !std.mem.eql(u8, inline_name, "Note")) {
                        return syntax("ETYPE", item.token_start, item.end);
                    }
                    if (try recordError(allocator, file, j, inline_name)) |err| return err;
                    j = item.next;
                }
                if (count > 4096) return syntax("ELIMIT", child.token_start, child.end);
            }
        }
        i = child.next;
    }
    const required: usize = if (std.mem.eql(u8, name, "Heading"))
        3
    else if (std.mem.eql(u8, name, "Footnote"))
        2
    else if (std.mem.eql(u8, name, "Source"))
        4
    else if (std.mem.eql(u8, name, "Pony"))
        0
    else
        1;
    if (seen.items.len != required) return syntax("ETYPE", n.token_start, n.end);
    return null;
}

fn recordsError(allocator: Allocator, file: *const parser.ParsedFile) !?SyntaxDiag {
    if (try metadataError(allocator, file)) |err| return err;
    const nodes = file.tree.nodes;
    const body = field(file, 0, "body");
    var i = body + 1;
    var ponies: usize = 0;
    while (i < nodes[body].next) {
        const n = &nodes[i];
        const name = word(file, i);
        if (!std.mem.eql(u8, name, "Heading") and !std.mem.eql(u8, name, "Paragraph") and
            !std.mem.eql(u8, name, "Footnote") and !std.mem.eql(u8, name, "Include") and
            !std.mem.eql(u8, name, "Pony"))
        {
            return syntax("ETYPE", n.token_start, n.end);
        }
        if (std.mem.eql(u8, name, "Pony")) {
            ponies += 1;
            if (rootIs(file, .fragment) or ponies > 1) return syntax("ETYPE", n.token_start, n.end);
        }
        if (try recordError(allocator, file, i, name)) |err| return err;
        i = n.next;
    }
    const sources = field(file, 0, "sources");
    if (sources != 0) {
        i = sources + 1;
        while (i < nodes[sources].next) {
            if (try recordError(allocator, file, i, "Source")) |err| return err;
            i = nodes[i].next;
        }
    }
    return null;
}

const ExpandState = struct {
    allocator: Allocator,
    units: []const Unit,
    blocks: std.ArrayList(Site) = .empty,
    edges: std.ArrayList(GraphEdge) = .empty,
    failure: ?Failure = null,
};

fn expandFail(state: *ExpandState, unit_index: usize, index: usize, code: []const u8) bool {
    const unit = &state.units[unit_index];
    const n = unit.file.tree.nodes[index];
    state.failure = .{
        .code = code,
        .path = unit.path,
        .start = n.token_start,
        .end = n.end,
    };
    return false;
}

fn walkExpand(
    state: *ExpandState,
    current: usize,
    chain: []const Span,
    stack: []const usize,
) !bool {
    const unit = &state.units[current];
    const body = field(&unit.file, 0, "body");
    var i = body + 1;
    while (i < unit.file.tree.nodes[body].next) {
        if (state.blocks.items.len + state.edges.items.len >= 65536) {
            return expandFail(state, current, i, "ELIMIT");
        }
        if (std.mem.eql(u8, word(&unit.file, i), "Include")) {
            const path_index = field(&unit.file, i, "path");
            const path = decoded(&unit.file, path_index);
            if (!includePathValid(path)) return expandFail(state, current, path_index, "EPATH");
            var target: usize = state.units.len;
            var j: usize = 1;
            while (j < state.units.len) : (j += 1) {
                if (std.mem.eql(u8, state.units[j].path, path)) {
                    target = j;
                    break;
                }
            }
            if (target == state.units.len) return expandFail(state, current, path_index, "EINCLUDE");
            for (stack) |active| {
                if (active == target) return expandFail(state, current, i, "EINCLUDE");
            }
            if (chain.len >= 32) return expandFail(state, current, i, "EINCLUDE");
            const site_span = at(unit, i);
            const owner: GraphNode = if (current == 0)
                .{
                    .kind = "page",
                    .id = decoded(&state.units[0].file, field(&state.units[0].file, 0, "id")),
                }
            else
                .{ .kind = "include_file", .id = unit.path };
            const chain_copy = try state.allocator.dupe(Span, chain);
            try state.edges.append(state.allocator, .{
                .from = owner,
                .relation = "includes",
                .to = .{ .kind = "include_file", .id = path },
                .at = site_span,
                .include_chain = chain_copy,
            });
            const next_chain = try state.allocator.alloc(Span, chain.len + 1);
            @memcpy(next_chain[0..chain.len], chain);
            next_chain[chain.len] = site_span;
            const next_stack = try state.allocator.alloc(usize, stack.len + 1);
            @memcpy(next_stack[0..stack.len], stack);
            next_stack[stack.len] = target;
            if (!try walkExpand(state, target, next_chain, next_stack)) return false;
        } else {
            try state.blocks.append(state.allocator, .{
                .unit = current,
                .index = i,
                .chain = try state.allocator.dupe(Span, chain),
            });
        }
        i = unit.file.tree.nodes[i].next;
    }
    return true;
}

fn expand(allocator: Allocator, units: []const Unit) !Expanded {
    var state: ExpandState = .{ .allocator = allocator, .units = units };
    if (units.len == 0) {
        return .{ .blocks = &.{}, .edges = &.{}, .failure = null };
    }
    const initial_stack = [_]usize{0};
    const initial_chain = [_]Span{};
    if (!try walkExpand(&state, 0, &initial_chain, &initial_stack)) {
        return .{ .blocks = &.{}, .edges = &.{}, .failure = state.failure };
    }
    var u: usize = 0;
    while (u < units.len) : (u += 1) {
        const unit = &units[u];
        var targets: std.ArrayList([]const u8) = .empty;
        if (u == 0) {
            for (state.edges.items) |edge| try targets.append(allocator, edge.to.id);
        } else {
            const body = field(&unit.file, 0, "body");
            var block = body + 1;
            while (block < unit.file.tree.nodes[body].next) {
                if (std.mem.eql(u8, word(&unit.file, block), "Include")) {
                    const path_index = field(&unit.file, block, "path");
                    const path = decoded(&unit.file, path_index);
                    if (!includePathValid(path)) {
                        _ = expandFail(&state, u, path_index, "EPATH");
                        return .{ .blocks = &.{}, .edges = &.{}, .failure = state.failure };
                    }
                    try targets.append(allocator, path);
                }
                block = unit.file.tree.nodes[block].next;
            }
        }
        const needs = field(&unit.file, 0, "needs");
        var previous: ?[]const u8 = null;
        var i = needs + 1;
        while (i < unit.file.tree.nodes[needs].next) {
            const value = decoded(&unit.file, i);
            if (!std.mem.startsWith(u8, value, "include:")) {
                _ = expandFail(&state, u, i, "ENEED");
                return .{ .blocks = &.{}, .edges = &.{}, .failure = state.failure };
            }
            if (previous != null and !(std.mem.order(u8, previous.?, value) == .lt)) {
                _ = expandFail(&state, u, i, "ENEED");
                return .{ .blocks = &.{}, .edges = &.{}, .failure = state.failure };
            }
            var found = false;
            for (targets.items) |target| {
                if (std.mem.eql(u8, value[8..], target)) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                _ = expandFail(&state, u, i, "ENEED");
                return .{ .blocks = &.{}, .edges = &.{}, .failure = state.failure };
            }
            previous = value;
            i = unit.file.tree.nodes[i].next;
        }
        for (targets.items) |target| {
            var found = false;
            i = needs + 1;
            while (i < unit.file.tree.nodes[needs].next) {
                const value = decoded(&unit.file, i);
                if (std.mem.eql(u8, value[8..], target)) {
                    found = true;
                    break;
                }
                i = unit.file.tree.nodes[i].next;
            }
            if (!found) {
                _ = expandFail(&state, u, needs, "ENEED");
                return .{ .blocks = &.{}, .edges = &.{}, .failure = state.failure };
            }
        }
    }
    return .{
        .blocks = try allocator.dupe(Site, state.blocks.items),
        .edges = try allocator.dupe(GraphEdge, state.edges.items),
        .failure = null,
    };
}

fn normalizeInlines(allocator: Allocator, children: []const Inline) ![]const Inline {
    var out: std.ArrayList(Inline) = .empty;
    var pending: std.ArrayList(u8) = .empty;
    for (children) |child| {
        switch (child) {
            .text => |value| try pending.appendSlice(allocator, value),
            .endnote_ref => {
                if (pending.items.len > 0) {
                    const text = try allocator.dupe(u8, pending.items);
                    pending = .empty;
                    try out.append(allocator, .{ .text = text });
                }
                try out.append(allocator, child);
            },
        }
    }
    if (pending.items.len > 0) {
        const text = try allocator.dupe(u8, pending.items);
        try out.append(allocator, .{ .text = text });
    }
    return allocator.dupe(Inline, out.items);
}

fn lowerFail(unit: *const Unit, index: usize, code: []const u8) Failure {
    const n = unit.file.tree.nodes[index];
    return .{ .code = code, .path = unit.path, .start = n.token_start, .end = n.end };
}

fn lower(allocator: Allocator, units: []const Unit, sites: []const Site) !Lowered {
    const root = &units[0];
    const page = decoded(&root.file, field(&root.file, 0, "id"));
    const title = decoded(&root.file, field(&root.file, 0, "title"));
    var blocks: std.ArrayList(Block) = .empty;
    var notes: std.ArrayList(LowerNote) = .empty;
    var ids: std.ArrayList([]const u8) = .empty;
    var heading: u64 = 0;
    var pony = false;
    const placeholder: Body = .{ .page = "", .blocks = &.{}, .endnotes = &.{} };

    for (sites) |site| {
        const unit = &units[site.unit];
        const file = &unit.file;
        const name = word(file, site.index);
        if (std.mem.eql(u8, name, "Heading")) {
            const li = field(file, site.index, "level");
            const ii = field(file, site.index, "id");
            const ti = field(file, site.index, "text");
            const digits = word(file, li);
            const level: u64 = @intCast(digits[0] - '0');
            const id = decoded(file, ii);
            const text = decoded(file, ti);
            if (heading == 0 and level != 1) return .{ .body = placeholder, .failure = lowerFail(unit, li, "EHEADING") };
            if (heading == 0 and !std.mem.eql(u8, text, title)) {
                return .{ .body = placeholder, .failure = lowerFail(unit, ti, "EHEADING") };
            }
            if (level < 1 or level > 6 or (heading > 0 and (level == 1 or level > heading + 1))) {
                return .{ .body = placeholder, .failure = lowerFail(unit, li, "EHEADING") };
            }
            if (!recordIdValid(id)) return .{ .body = placeholder, .failure = lowerFail(unit, ii, "EHEADING") };
            for (ids.items) |previous| {
                if (std.mem.eql(u8, previous, id)) {
                    return .{ .body = placeholder, .failure = lowerFail(unit, ii, "EHEADING") };
                }
            }
            try ids.append(allocator, id);
            heading = level;
            const raw = [_]Inline{.{ .text = text }};
            const children = try normalizeInlines(allocator, &raw);
            try blocks.append(allocator, .{ .kind = .heading, .level = level, .id = id, .children = children });
        } else if (std.mem.eql(u8, name, "Paragraph")) {
            const content = field(file, site.index, "content");
            var raw: std.ArrayList(Inline) = .empty;
            var i = content + 1;
            while (i < file.tree.nodes[content].next) {
                const inline_name = word(file, i);
                if (std.mem.eql(u8, inline_name, "Text")) {
                    const ti = field(file, i, "text");
                    try raw.append(allocator, .{ .text = decoded(file, ti) });
                } else if (std.mem.eql(u8, inline_name, "Note")) {
                    const ii = field(file, i, "id");
                    const id = decoded(file, ii);
                    if (!recordIdValid(id)) return .{ .body = placeholder, .failure = lowerFail(unit, ii, "ENOTE") };
                    var note_index: usize = 0;
                    while (note_index < notes.items.len and !std.mem.eql(u8, notes.items[note_index].id, id)) {
                        note_index += 1;
                    }
                    if (note_index == notes.items.len) {
                        try notes.append(allocator, .{ .id = id, .unit = site.unit, .index = ii });
                    }
                    if (notes.items[note_index].number == 0) {
                        var count: u64 = 0;
                        for (notes.items) |note| {
                            if (note.number > 0) count += 1;
                        }
                        notes.items[note_index].number = count + 1;
                    }
                    notes.items[note_index].occurrences += 1;
                    try raw.append(allocator, .{ .endnote_ref = .{
                        .number = notes.items[note_index].number,
                        .occurrence = notes.items[note_index].occurrences,
                    } });
                }
                i = file.tree.nodes[i].next;
            }
            const children = try normalizeInlines(allocator, raw.items);
            try blocks.append(allocator, .{ .kind = .paragraph, .children = children });
        } else if (std.mem.eql(u8, name, "Footnote")) {
            const ii = field(file, site.index, "id");
            const ti = field(file, site.index, "text");
            const id = decoded(file, ii);
            if (!recordIdValid(id)) return .{ .body = placeholder, .failure = lowerFail(unit, ii, "ENOTE") };
            var note_index: usize = 0;
            while (note_index < notes.items.len and !std.mem.eql(u8, notes.items[note_index].id, id)) {
                note_index += 1;
            }
            if (note_index == notes.items.len) {
                try notes.append(allocator, .{ .id = id, .unit = site.unit, .index = ii });
            }
            if (notes.items[note_index].defined) {
                return .{ .body = placeholder, .failure = lowerFail(unit, ii, "ENOTE") };
            }
            notes.items[note_index].defined = true;
            notes.items[note_index].text = decoded(file, ti);
        } else if (std.mem.eql(u8, name, "Pony")) {
            if (pony) return .{ .body = placeholder, .failure = lowerFail(unit, site.index, "ECOMPONENT") };
            pony = true;
            try blocks.append(allocator, .{ .kind = .pony });
        }
    }
    if (heading == 0) {
        const body_index = field(&root.file, 0, "body");
        return .{ .body = placeholder, .failure = lowerFail(root, body_index, "EHEADING") };
    }
    for (notes.items) |note| {
        if (!note.defined or note.occurrences == 0) {
            return .{ .body = placeholder, .failure = lowerFail(&units[note.unit], note.index, "ENOTE") };
        }
        var fn_buf: Buffer = .{ .allocator = allocator };
        try fn_buf.add("fn-");
        try fn_buf.number(note.number);
        const generated = try fn_buf.finish();
        for (ids.items) |id| {
            if (std.mem.eql(u8, id, generated)) {
                return .{ .body = placeholder, .failure = lowerFail(&units[note.unit], note.index, "EHEADING") };
            }
        }
        var occurrence: u64 = 1;
        while (occurrence <= note.occurrences) : (occurrence += 1) {
            var ref_buf: Buffer = .{ .allocator = allocator };
            try ref_buf.add("fnref-");
            try ref_buf.number(note.number);
            try ref_buf.byte('-');
            try ref_buf.number(occurrence);
            const reference = try ref_buf.finish();
            for (ids.items) |id| {
                if (std.mem.eql(u8, id, reference)) {
                    return .{ .body = placeholder, .failure = lowerFail(&units[note.unit], note.index, "EHEADING") };
                }
            }
        }
    }
    var endnotes: std.ArrayList(BodyFootnote) = .empty;
    var number: u64 = 1;
    while (number <= notes.items.len) : (number += 1) {
        for (notes.items) |note| {
            if (note.number == number) {
                const raw = [_]Inline{.{ .text = note.text }};
                const children = try normalizeInlines(allocator, &raw);
                try endnotes.append(allocator, .{
                    .number = number,
                    .id = note.id,
                    .children = children,
                    .occurrences = note.occurrences,
                });
            }
        }
    }
    return .{
        .body = .{
            .page = page,
            .blocks = try allocator.dupe(Block, blocks.items),
            .endnotes = try allocator.dupe(BodyFootnote, endnotes.items),
        },
        .failure = null,
    };
}

fn lowerMessage(
    allocator: Allocator,
    units: []const Unit,
    sites: []const Site,
    failure: Failure,
) ![]const u8 {
    if (std.mem.eql(u8, failure.code, "ENOTE")) return "invalid footnote definition or reference";
    if (!std.mem.eql(u8, failure.code, "EHEADING")) return "invalid structured block";
    for (sites) |site| {
        const unit = &units[site.unit];
        if (std.mem.eql(u8, word(&unit.file, site.index), "Heading")) {
            const text_index = field(&unit.file, site.index, "text");
            const text_node = unit.file.tree.nodes[text_index];
            if (std.mem.eql(u8, unit.path, failure.path) and
                text_node.token_start == failure.start and text_node.end == failure.end)
            {
                return "first heading text must equal the document title";
            }
            break;
        }
    }
    _ = allocator;
    return "invalid heading order or identifier";
}

fn origin(unit: *const Unit, index: usize, chain: []const Span) Origin {
    return .{ .span = at(unit, index), .include_chain = chain };
}

fn pointerChild(allocator: Allocator, parent: []const u8, token: []const u8) ![]const u8 {
    var buf: Buffer = .{ .allocator = allocator };
    try buf.add(parent);
    try buf.byte('/');
    for (token) |byte| {
        if (byte == '~') {
            try buf.add("~0");
        } else if (byte == '/') {
            try buf.add("~1");
        } else {
            try buf.byte(byte);
        }
    }
    return buf.finish();
}

fn indexPointer(allocator: Allocator, parent: []const u8, index: u64) ![]const u8 {
    var buf: Buffer = .{ .allocator = allocator };
    try buf.add(parent);
    try buf.byte('/');
    try buf.number(index);
    return buf.finish();
}

fn addEntry(entries: *std.ArrayList(ProvenanceEntry), allocator: Allocator, pointer: []const u8, origins: []const Origin) !void {
    try entries.append(allocator, .{ .pointer = pointer, .origins = origins });
}

fn addNode(entries: *std.ArrayList(ProvenanceEntry), allocator: Allocator, pointer: []const u8, origins: []const Origin) !void {
    try addEntry(entries, allocator, pointer, origins);
    try addEntry(entries, allocator, try pointerChild(allocator, pointer, "kind"), origins);
}

fn oneOrigin(allocator: Allocator, value: Origin) ![]const Origin {
    const slice = try allocator.alloc(Origin, 1);
    slice[0] = value;
    return slice;
}

fn addInlines(
    allocator: Allocator,
    entries: *std.ArrayList(ProvenanceEntry),
    unit: *const Unit,
    site: Site,
    pointer: []const u8,
) !void {
    const content = field(&unit.file, site.index, "content");
    var i = content + 1;
    var child: u64 = 0;
    var nodes: std.ArrayList(Origin) = .empty;
    var values: std.ArrayList(Origin) = .empty;
    while (i < unit.file.tree.nodes[content].next) {
        const name = word(&unit.file, i);
        if (std.mem.eql(u8, name, "Text")) {
            const value_index = field(&unit.file, i, "text");
            if (unit.file.tree.nodes[value_index].decoded.len > 0) {
                try nodes.append(allocator, origin(unit, i, site.chain));
                try values.append(allocator, origin(unit, value_index, site.chain));
            }
        } else {
            if (nodes.items.len > 0) {
                const child_pointer = try indexPointer(allocator, pointer, child);
                const node_origins = try allocator.dupe(Origin, nodes.items);
                const value_origins = try allocator.dupe(Origin, values.items);
                nodes = .empty;
                values = .empty;
                try addNode(entries, allocator, child_pointer, node_origins);
                try addEntry(entries, allocator, try pointerChild(allocator, child_pointer, "text"), value_origins);
                child += 1;
            }
            const child_pointer = try indexPointer(allocator, pointer, child);
            const origins = try oneOrigin(allocator, origin(unit, i, site.chain));
            try addNode(entries, allocator, child_pointer, origins);
            try addEntry(entries, allocator, try pointerChild(allocator, child_pointer, "number"), origins);
            try addEntry(entries, allocator, try pointerChild(allocator, child_pointer, "occurrence"), origins);
            child += 1;
        }
        i = unit.file.tree.nodes[i].next;
    }
    if (nodes.items.len > 0) {
        const child_pointer = try indexPointer(allocator, pointer, child);
        const node_origins = try allocator.dupe(Origin, nodes.items);
        const value_origins = try allocator.dupe(Origin, values.items);
        try addNode(entries, allocator, child_pointer, node_origins);
        try addEntry(entries, allocator, try pointerChild(allocator, child_pointer, "text"), value_origins);
    }
}

fn entryLess(_: void, a: ProvenanceEntry, b: ProvenanceEntry) bool {
    return std.mem.order(u8, a.pointer, b.pointer) == .lt;
}

fn buildOrigins(
    allocator: Allocator,
    units: []const Unit,
    sites: []const Site,
    body: Body,
) !Provenance {
    var entries: std.ArrayList(ProvenanceEntry) = .empty;
    const root = &units[0];
    const document_origins = try oneOrigin(allocator, origin(root, 0, &.{}));
    try addEntry(&entries, allocator, "", document_origins);
    try addEntry(&entries, allocator, "/format", document_origins);
    const id_index = field(&root.file, 0, "id");
    try addEntry(&entries, allocator, "/page", try oneOrigin(allocator, origin(root, id_index, &.{})));

    var block: u64 = 0;
    for (sites) |site| {
        const unit = &units[site.unit];
        const name = word(&unit.file, site.index);
        if (!std.mem.eql(u8, name, "Footnote")) {
            const block_pointer = try indexPointer(allocator, "/blocks", block);
            const block_origins = try oneOrigin(allocator, origin(unit, site.index, site.chain));
            try addNode(&entries, allocator, block_pointer, block_origins);
            if (std.mem.eql(u8, name, "Heading")) {
                const text_index = field(&unit.file, site.index, "text");
                const text_origins = try oneOrigin(allocator, origin(unit, text_index, site.chain));
                const child_pointer = try indexPointer(
                    allocator,
                    try pointerChild(allocator, block_pointer, "children"),
                    0,
                );
                if (unit.file.tree.nodes[text_index].decoded.len > 0) {
                    try addNode(&entries, allocator, child_pointer, text_origins);
                    try addEntry(&entries, allocator, try pointerChild(allocator, child_pointer, "text"), text_origins);
                }
                const id_pointer = try pointerChild(allocator, block_pointer, "id");
                const id_origins = try oneOrigin(allocator, origin(unit, field(&unit.file, site.index, "id"), site.chain));
                try addEntry(&entries, allocator, id_pointer, id_origins);
                const level_pointer = try pointerChild(allocator, block_pointer, "level");
                const level_origins = try oneOrigin(allocator, origin(unit, field(&unit.file, site.index, "level"), site.chain));
                try addEntry(&entries, allocator, level_pointer, level_origins);
            } else if (std.mem.eql(u8, name, "Paragraph")) {
                try addInlines(
                    allocator,
                    &entries,
                    unit,
                    site,
                    try pointerChild(allocator, block_pointer, "children"),
                );
            }
            block += 1;
        }
    }

    for (body.endnotes, 0..) |note, n| {
        for (sites) |site| {
            const unit = &units[site.unit];
            if (std.mem.eql(u8, word(&unit.file, site.index), "Footnote") and
                std.mem.eql(u8, decoded(&unit.file, field(&unit.file, site.index, "id")), note.id))
            {
                const note_pointer = try indexPointer(allocator, "/endnotes", @intCast(n));
                const note_origins = try oneOrigin(allocator, origin(unit, site.index, site.chain));
                try addNode(&entries, allocator, note_pointer, note_origins);
                try addEntry(
                    &entries,
                    allocator,
                    try pointerChild(allocator, note_pointer, "id"),
                    try oneOrigin(allocator, origin(unit, field(&unit.file, site.index, "id"), site.chain)),
                );
                try addEntry(&entries, allocator, try pointerChild(allocator, note_pointer, "number"), note_origins);
                try addEntry(&entries, allocator, try pointerChild(allocator, note_pointer, "occurrences"), note_origins);
                if (note.children.len > 0) {
                    const text_origins = try oneOrigin(
                        allocator,
                        origin(unit, field(&unit.file, site.index, "text"), site.chain),
                    );
                    const child_pointer = try indexPointer(
                        allocator,
                        try pointerChild(allocator, note_pointer, "children"),
                        0,
                    );
                    try addNode(&entries, allocator, child_pointer, text_origins);
                    try addEntry(&entries, allocator, try pointerChild(allocator, child_pointer, "text"), text_origins);
                }
            }
        }
    }

    const sorted = try allocator.dupe(ProvenanceEntry, entries.items);
    std.mem.sort(ProvenanceEntry, sorted, {}, entryLess);
    return .{ .page = body.page, .entries = sorted };
}

fn nodeCmp(a: GraphNode, b: GraphNode) std.math.Order {
    const kind_order = std.mem.order(u8, a.kind, b.kind);
    if (kind_order != .eq) return kind_order;
    return std.mem.order(u8, a.id, b.id);
}

fn spanCmp(a: Span, b: Span) std.math.Order {
    const path_order = std.mem.order(u8, a.path, b.path);
    if (path_order != .eq) return path_order;
    if (a.start < b.start) return .lt;
    if (a.start > b.start) return .gt;
    if (a.end < b.end) return .lt;
    if (a.end > b.end) return .gt;
    return .eq;
}

fn edgeCmp(a: GraphEdge, b: GraphEdge) std.math.Order {
    var order_value = nodeCmp(a.from, b.from);
    if (order_value != .eq) return order_value;
    order_value = std.mem.order(u8, a.relation, b.relation);
    if (order_value != .eq) return order_value;
    order_value = nodeCmp(a.to, b.to);
    if (order_value != .eq) return order_value;
    order_value = spanCmp(a.at, b.at);
    if (order_value != .eq) return order_value;
    const n = @min(a.include_chain.len, b.include_chain.len);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        order_value = spanCmp(a.include_chain[i], b.include_chain[i]);
        if (order_value != .eq) return order_value;
    }
    if (a.include_chain.len < b.include_chain.len) return .lt;
    if (a.include_chain.len > b.include_chain.len) return .gt;
    return .eq;
}

fn nodeLess(_: void, a: GraphNode, b: GraphNode) bool {
    return nodeCmp(a, b) == .lt;
}

fn edgeLess(_: void, a: GraphEdge, b: GraphEdge) bool {
    return edgeCmp(a, b) == .lt;
}

fn writeSpan(out: *Buffer, span: Span) !void {
    try out.add("{\"end\":");
    try out.number(span.end);
    try out.add(",\"path\":");
    try out.quote(span.path);
    try out.add(",\"start\":");
    try out.number(span.start);
    try out.byte('}');
}

fn writeNode(out: *Buffer, gnode: GraphNode) !void {
    try out.add("{\"id\":");
    try out.quote(gnode.id);
    try out.add(",\"kind\":");
    try out.quote(gnode.kind);
    try out.byte('}');
}

fn writeInline(out: *Buffer, item: Inline) !void {
    switch (item) {
        .text => |value| {
            try out.add("{\"kind\":\"text\",\"text\":");
            try out.quote(value);
            try out.byte('}');
        },
        .endnote_ref => |ref| {
            try out.add("{\"kind\":\"endnote_ref\",\"number\":");
            try out.number(ref.number);
            try out.add(",\"occurrence\":");
            try out.number(ref.occurrence);
            try out.byte('}');
        },
    }
}

fn writeInlines(out: *Buffer, children: []const Inline) !void {
    try out.byte('[');
    var first = true;
    for (children) |child| {
        if (!first) try out.byte(',');
        first = false;
        try writeInline(out, child);
    }
    try out.byte(']');
}

fn writeBlock(out: *Buffer, block: Block) !void {
    switch (block.kind) {
        .heading => {
            try out.add("{\"children\":");
            try writeInlines(out, block.children);
            try out.add(",\"id\":");
            try out.quote(block.id);
            try out.add(",\"kind\":\"heading\",\"level\":");
            try out.number(block.level);
            try out.byte('}');
        },
        .paragraph => {
            try out.add("{\"children\":");
            try writeInlines(out, block.children);
            try out.add(",\"kind\":\"paragraph\"}");
        },
        .pony => try out.add("{\"kind\":\"pony\"}"),
    }
}

fn writeBodyJson(out: *Buffer, body: Body) !void {
    try out.add("{\"blocks\":[");
    for (body.blocks, 0..) |block, i| {
        if (i > 0) try out.byte(',');
        try writeBlock(out, block);
    }
    try out.add("],\"endnotes\":[");
    for (body.endnotes, 0..) |note, i| {
        if (i > 0) try out.byte(',');
        try out.add("{\"children\":");
        try writeInlines(out, note.children);
        try out.add(",\"id\":");
        try out.quote(note.id);
        try out.add(",\"kind\":\"footnote\",\"number\":");
        try out.number(note.number);
        try out.add(",\"occurrences\":");
        try out.number(note.occurrences);
        try out.byte('}');
    }
    try out.add("],\"format\":\"bloodmark-body/1\",\"page\":");
    try out.quote(body.page);
    try out.add("}\n");
}

fn writeProvenanceJson(out: *Buffer, provenance: Provenance) !void {
    try out.add("{\"entries\":[");
    for (provenance.entries, 0..) |entry, i| {
        if (i > 0) try out.byte(',');
        try out.add("{\"origins\":[");
        for (entry.origins, 0..) |orig, j| {
            if (j > 0) try out.byte(',');
            try out.add("{\"include_chain\":[");
            for (orig.include_chain, 0..) |span, k| {
                if (k > 0) try out.byte(',');
                try writeSpan(out, span);
            }
            try out.add("],\"span\":");
            try writeSpan(out, orig.span);
            try out.byte('}');
        }
        try out.add("],\"pointer\":");
        try out.quote(entry.pointer);
        try out.byte('}');
    }
    try out.add("],\"format\":\"bloodmark-provenance/1\",\"page\":");
    try out.quote(provenance.page);
    try out.add("}\n");
}

fn writeDependenciesJson(
    allocator: Allocator,
    out: *Buffer,
    nodes: []const GraphNode,
    edges: []const GraphEdge,
) !void {
    const sorted_nodes = try allocator.dupe(GraphNode, nodes);
    std.mem.sort(GraphNode, sorted_nodes, {}, nodeLess);
    const sorted_edges = try allocator.dupe(GraphEdge, edges);
    std.mem.sort(GraphEdge, sorted_edges, {}, edgeLess);
    try out.add("{\"edges\":[");
    for (sorted_edges, 0..) |edge, i| {
        if (i > 0) try out.byte(',');
        try out.add("{\"at\":");
        try writeSpan(out, edge.at);
        try out.add(",\"from\":");
        try writeNode(out, edge.from);
        try out.add(",\"include_chain\":[");
        for (edge.include_chain, 0..) |span, k| {
            if (k > 0) try out.byte(',');
            try writeSpan(out, span);
        }
        try out.add("],\"relation\":");
        try out.quote(edge.relation);
        try out.add(",\"to\":");
        try writeNode(out, edge.to);
        try out.byte('}');
    }
    try out.add("],\"format\":\"bloodmark-dependencies/1\",\"nodes\":[");
    var first = true;
    var previous: ?GraphNode = null;
    for (sorted_nodes) |gnode| {
        const duplicate = if (previous) |prior| nodeCmp(prior, gnode) == .eq else false;
        if (!duplicate) {
            if (!first) try out.byte(',');
            first = false;
            try writeNode(out, gnode);
            previous = gnode;
        }
    }
    try out.add("]}\n");
}

fn writeSourcesJson(out: *Buffer) !void {
    try out.add("{\"format\":\"bloodmark-sources/1\",\"sources\":[]}\n");
}

fn htmlEscape(out: *Buffer, value: []const u8, attribute: bool) !void {
    for (value) |byte| {
        if (byte == '&') {
            try out.add("&amp;");
        } else if (byte == '<') {
            try out.add("&lt;");
        } else if (byte == '>') {
            try out.add("&gt;");
        } else if (attribute and byte == '"') {
            try out.add("&quot;");
        } else {
            try out.byte(byte);
        }
    }
}

fn htmlInline(out: *Buffer, children: []const Inline) !void {
    for (children) |child| {
        switch (child) {
            .text => |value| try htmlEscape(out, value, false),
            .endnote_ref => |ref| {
                try out.add("<sup id=\"fnref-");
                try out.number(ref.number);
                try out.byte('-');
                try out.number(ref.occurrence);
                try out.add("\"><a href=\"#fn-");
                try out.number(ref.number);
                try out.add("\">");
                try out.number(ref.number);
                try out.add("</a></sup>");
            },
        }
    }
}

fn htmlFootnote(out: *Buffer, note: BodyFootnote) !void {
    try out.add("<li id=\"fn-");
    try out.number(note.number);
    try out.add("\">");
    try htmlInline(out, note.children);
    var occurrence: u64 = 1;
    while (occurrence <= note.occurrences) : (occurrence += 1) {
        try out.add(" <a href=\"#fnref-");
        try out.number(note.number);
        try out.byte('-');
        try out.number(occurrence);
        try out.add("\" aria-label=\"Back to reference ");
        try out.number(note.number);
        try out.byte('.');
        try out.number(occurrence);
        try out.add("\">↩</a>");
    }
    try out.add("</li>\n");
}

fn buildHtml(allocator: Allocator, body: Body) ![]u8 {
    var out: Buffer = .{ .allocator = allocator };
    var has_pony = false;
    for (body.blocks) |block| {
        switch (block.kind) {
            .heading => {
                try out.add("<h");
                try out.number(block.level);
                try out.add(" id=\"");
                try htmlEscape(&out, block.id, true);
                try out.add("\">");
                try htmlInline(&out, block.children);
                try out.add("</h");
                try out.number(block.level);
                try out.add(">\n");
            },
            .paragraph => {
                try out.add("<p>");
                try htmlInline(&out, block.children);
                try out.add("</p>\n");
            },
            .pony => has_pony = true,
        }
    }
    if (body.endnotes.len > 0) {
        try out.add("<section class=\"endnotes\"><ol>\n");
        for (body.endnotes) |note| try htmlFootnote(&out, note);
        try out.add("</ol></section>\n");
    }
    if (has_pony) {
        try out.add("<footer class=\"pony\">🐎 This page has been checked by a very small horse.</footer>\n");
    }
    return out.finish();
}

fn reject(allocator: Allocator, path: []const u8, err: SyntaxDiag, message: []const u8) !Inspection {
    var out: Buffer = .{ .allocator = allocator };
    try out.add("[{\"code\":");
    try out.quote(err.code);
    try out.add(",\"path\":");
    try out.quote(path);
    try out.add(",\"start\":");
    try out.number(err.start);
    try out.add(",\"end\":");
    try out.number(err.end);
    try out.add(",\"message\":");
    try out.quote(message);
    try out.add("}]\n");
    return .{ .failed = true, .output = try out.finish() };
}

pub fn inspect(allocator: Allocator, units: []const Unit) !Inspection {
    if (units.len == 0) {
        return reject(allocator, "", syntax("EPATH", 0, 0), "missing document");
    }
    for (units) |unit| {
        if (unit.file.tree.error_diag) |err| {
            return reject(allocator, unit.path, syntax(err.code, err.start, err.end), "invalid Blood Mark syntax");
        }
    }
    for (units, 0..) |*unit, i| {
        const fragment = i != 0;
        const root_node = unit.file.tree.nodes[0];
        if (!std.mem.endsWith(u8, unit.path, ".bmark") or
            (std.mem.startsWith(u8, unit.path, "includes/") != fragment) or
            (rootIs(&unit.file, .fragment) != fragment) or
            !spanValid(unit.path, root_node.token_start, root_node.end))
        {
            return reject(
                allocator,
                unit.path,
                syntax("EINCLUDE", root_node.token_start, root_node.end),
                "invalid document or fragment location",
            );
        }
        if (try recordsError(allocator, &unit.file)) |err| {
            return reject(allocator, unit.path, err, "invalid or unsupported structured record");
        }
    }
    const page = &units[0];
    const sources = field(&page.file, 0, "sources");
    if (sources != 0 and page.file.tree.nodes[sources].next > sources + 1) {
        const sources_node = page.file.tree.nodes[sources];
        return reject(
            allocator,
            page.path,
            syntax("ECITATION", sources_node.token_start, sources_node.end),
            "bibliography resolution is not supported by this profile",
        );
    }
    const expanded = try expand(allocator, units);
    if (expanded.failure) |err| {
        const message = if (std.mem.eql(u8, err.code, "ENEED"))
            "declared needs do not match includes"
        else
            "invalid fragment expansion";
        return reject(allocator, err.path, syntax(err.code, err.start, err.end), message);
    }
    const lowered = try lower(allocator, units, expanded.blocks);
    if (lowered.failure) |err| {
        const message = try lowerMessage(allocator, units, expanded.blocks, err);
        return reject(allocator, err.path, syntax(err.code, err.start, err.end), message);
    }
    const origins = try buildOrigins(allocator, units, expanded.blocks, lowered.body);
    var nodes_list: std.ArrayList(GraphNode) = .empty;
    try nodes_list.append(allocator, .{ .kind = "page", .id = lowered.body.page });
    for (expanded.edges) |edge| try nodes_list.append(allocator, edge.to);

    var out: Buffer = .{ .allocator = allocator };
    try writeBodyJson(&out, lowered.body);
    try writeProvenanceJson(&out, origins);
    try writeDependenciesJson(allocator, &out, nodes_list.items, expanded.edges);
    try writeSourcesJson(&out);
    const html = try buildHtml(allocator, lowered.body);
    try out.quote(html);
    try out.add("\n");
    return .{ .failed = false, .output = try out.finish() };
}
