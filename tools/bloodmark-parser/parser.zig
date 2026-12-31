const std = @import("std");
const Allocator = std.mem.Allocator;

pub const max_input_bytes: usize = 8_388_608;
pub const max_string_bytes: usize = 1_048_576;
pub const max_depth: usize = 128;

pub const Diagnostic = struct {
    code: []const u8,
    start: usize,
    end: usize,
};

pub const RootKind = enum {
    document,
    fragment,

    pub fn literal(self: RootKind) []const u8 {
        return switch (self) {
            .document => "DOCUMENT",
            .fragment => "FRAGMENT",
        };
    }

    pub fn typeName(self: RootKind) []const u8 {
        return switch (self) {
            .document => "Document",
            .fragment => "Fragment",
        };
    }
};

pub const NodeKind = enum { record, array, string, integer, boolean };

pub const Field = struct {
    name_start: usize,
    name_end: usize,
    value: *Node,
};

pub const Node = struct {
    kind: NodeKind,
    span_start: usize,
    span_end: usize,
    name_start: usize = 0,
    name_end: usize = 0,
    fields: []Field = &.{},
    items: []*Node = &.{},
};

pub const Tree = struct {
    root: RootKind,
    value: *Node,
};

pub const Result = union(enum) {
    diagnostic: Diagnostic,
    tree: Tree,
};

const TokenKind = enum {
    ident,
    integer,
    string,
    colon,
    equal,
    open_record,
    close_record,
    open_array,
    close_array,
    comma,
    eof,
};

const Token = struct {
    kind: TokenKind,
    start: usize,
    end: usize,
};

const LexResult = union(enum) {
    tokens: []Token,
    diagnostic: Diagnostic,
};

const ParseError = error{ OutOfMemory, Failed };

fn diag(code: []const u8, start: usize, end: usize) Diagnostic {
    return .{ .code = code, .start = start, .end = end };
}

fn diagnosticResult(code: []const u8, start: usize, end: usize) !Result {
    return .{ .diagnostic = diag(code, start, end) };
}

fn isContinuation(b: u8) bool {
    return b >= 0x80 and b <= 0xBF;
}

/// Returns the first byte offset of the first ill-formed UTF-8 sequence, or
/// null when the whole input is valid UTF-8.
fn firstInvalidUtf8(input: []const u8) ?usize {
    var i: usize = 0;
    while (i < input.len) {
        const b = input[i];
        if (b < 0x80) {
            i += 1;
            continue;
        }
        if (b >= 0xC2 and b <= 0xDF) {
            if (i + 1 >= input.len or !isContinuation(input[i + 1])) return i;
            i += 2;
            continue;
        }
        if (b >= 0xE0 and b <= 0xEF) {
            if (i + 1 >= input.len) return i;
            const b1 = input[i + 1];
            if (b == 0xE0) {
                if (b1 < 0xA0 or b1 > 0xBF) return i;
            } else if (b == 0xED) {
                if (b1 < 0x80 or b1 > 0x9F) return i;
            } else if (!isContinuation(b1)) {
                return i;
            }
            if (i + 2 >= input.len or !isContinuation(input[i + 2])) return i;
            i += 3;
            continue;
        }
        if (b >= 0xF0 and b <= 0xF4) {
            if (i + 1 >= input.len) return i;
            const b1 = input[i + 1];
            if (b == 0xF0) {
                if (b1 < 0x90 or b1 > 0xBF) return i;
            } else if (b == 0xF4) {
                if (b1 < 0x80 or b1 > 0x8F) return i;
            } else if (!isContinuation(b1)) {
                return i;
            }
            if (i + 2 >= input.len or !isContinuation(input[i + 2])) return i;
            if (i + 3 >= input.len or !isContinuation(input[i + 3])) return i;
            i += 4;
            continue;
        }
        return i;
    }
    return null;
}

fn isAlpha(c: u8) bool {
    return (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or c == '_';
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn scalarWidth(lead: u8) usize {
    if (lead < 0x80) return 1;
    if (lead < 0xE0) return 2;
    if (lead < 0xF0) return 3;
    return 4;
}

fn punctuation(c: u8) ?TokenKind {
    return switch (c) {
        ':' => .colon,
        '=' => .equal,
        '{' => .open_record,
        '}' => .close_record,
        '[' => .open_array,
        ']' => .close_array,
        ',' => .comma,
        else => null,
    };
}

const StringScan = struct {
    end: usize,
    diagnostic: ?Diagnostic,
};

fn scanString(source: []const u8, start: usize) StringScan {
    const n = source.len;
    var i: usize = start + 1;
    var decoded: usize = 0;
    var too_big = false;
    while (true) {
        if (i >= n) return .{ .end = n, .diagnostic = diag("ELEX", start, n) };
        const c = source[i];
        if (c == '"') {
            if (too_big) return .{ .end = i + 1, .diagnostic = diag("ELIMIT", start, i + 1) };
            return .{ .end = i + 1, .diagnostic = null };
        }
        if (c == 0 or c == '$' or c == '\n' or c == '\r') {
            return .{ .end = i + 1, .diagnostic = diag("ELEX", i, i + 1) };
        }
        if (c == '\\') {
            if (i + 1 >= n) return .{ .end = n, .diagnostic = diag("ELEX", start, n) };
            const e = source[i + 1];
            if (e == '\\' or e == '"' or e == 'n' or e == 'r' or e == 't') {
                decoded += 1;
                if (decoded > max_string_bytes) too_big = true;
                i += 2;
                continue;
            }
            if (e == 'u' and i + 6 <= n and source[i + 2] == '{' and
                source[i + 3] == '2' and source[i + 4] == '4' and source[i + 5] == '}')
            {
                decoded += 1;
                if (decoded > max_string_bytes) too_big = true;
                i += 6;
                continue;
            }
            var bad_end: usize = undefined;
            if (e == 'u') {
                var j = i + 2;
                while (j < n and source[j] != '}' and source[j] != '"') j += 1;
                if (j < n and source[j] == '}') {
                    bad_end = j + 1;
                } else if (j > i + 2) {
                    bad_end = j;
                } else {
                    bad_end = i + 2;
                }
            } else if (e < 128) {
                bad_end = i + 2;
            } else if (e < 224) {
                bad_end = i + 3;
            } else if (e < 240) {
                bad_end = i + 4;
            } else {
                bad_end = i + 5;
            }
            return .{ .end = bad_end, .diagnostic = diag("ELEX", i, bad_end) };
        }
        const width = scalarWidth(c);
        decoded += width;
        if (decoded > max_string_bytes) too_big = true;
        i += width;
    }
}

fn lex(allocator: Allocator, source: []const u8) !LexResult {
    var tokens: std.ArrayList(Token) = .empty;
    const n = source.len;
    var i: usize = 0;
    while (i < n) {
        const start = i;
        const c = source[i];
        if (c == ' ' or c == '\t' or c == '\n') {
            i += 1;
            continue;
        }
        if (c == '\r') {
            if (i + 1 < n and source[i + 1] == '\n') {
                i += 2;
                continue;
            }
            return .{ .diagnostic = diag("ELEX", i, i + 1) };
        }
        if (c == '/' and i + 1 < n and source[i + 1] == '/') {
            i += 2;
            while (i < n and source[i] != '\n' and source[i] != '\r') i += 1;
            continue;
        }
        if (isAlpha(c)) {
            i += 1;
            while (i < n and (isAlpha(source[i]) or isDigit(source[i]))) i += 1;
            try tokens.append(allocator, .{ .kind = .ident, .start = start, .end = i });
            continue;
        }
        if (isDigit(c)) {
            i += 1;
            while (i < n and (isAlpha(source[i]) or isDigit(source[i]))) i += 1;
            var invalid = c == '0' and i - start > 1;
            var value: u64 = 0;
            var overflow = false;
            var j = start;
            while (j < i) : (j += 1) {
                const d = source[j];
                if (!isDigit(d)) {
                    invalid = true;
                } else if (!overflow) {
                    value = value * 10 + (d - '0');
                    if (value > 4294967295) overflow = true;
                }
            }
            if (invalid) return .{ .diagnostic = diag("ELEX", start, i) };
            if (overflow) return .{ .diagnostic = diag("ELIMIT", start, i) };
            try tokens.append(allocator, .{ .kind = .integer, .start = start, .end = i });
            continue;
        }
        if (c == '"') {
            const scan = scanString(source, start);
            if (scan.diagnostic) |d| return .{ .diagnostic = d };
            i = scan.end;
            try tokens.append(allocator, .{ .kind = .string, .start = start, .end = i });
            continue;
        }
        if (punctuation(c)) |kind| {
            i += 1;
            try tokens.append(allocator, .{ .kind = kind, .start = start, .end = i });
            continue;
        }
        return .{ .diagnostic = diag("ELEX", start, start + scalarWidth(c)) };
    }
    try tokens.append(allocator, .{ .kind = .eof, .start = n, .end = n });
    return .{ .tokens = try tokens.toOwnedSlice(allocator) };
}

const Parser = struct {
    allocator: Allocator,
    source: []const u8,
    tokens: []Token,
    at: usize = 0,
    diagnostic: ?Diagnostic = null,

    fn current(self: *const Parser) Token {
        return self.tokens[self.at];
    }

    fn advance(self: *Parser) void {
        if (self.at + 1 < self.tokens.len) self.at += 1;
    }

    fn text(self: *const Parser, token: Token) []const u8 {
        return self.source[token.start..token.end];
    }

    fn fail(self: *Parser, code: []const u8, token: Token) ParseError {
        self.diagnostic = diag(code, token.start, token.end);
        return error.Failed;
    }

    fn expectKind(self: *Parser, kind: TokenKind) ParseError!Token {
        const token = self.current();
        if (token.kind != kind) return self.fail("ESYNTAX", token);
        self.advance();
        return token;
    }

    fn expectWord(self: *Parser, word: []const u8) ParseError!Token {
        const token = self.current();
        if (token.kind != .ident or !std.mem.eql(u8, self.text(token), word)) {
            return self.fail("ESYNTAX", token);
        }
        self.advance();
        return token;
    }

    fn isIdentifier(self: *const Parser, token: Token) bool {
        if (token.kind != .ident) return false;
        const word = self.text(token);
        return !std.mem.eql(u8, word, "const") and
            !std.mem.eql(u8, word, "true") and
            !std.mem.eql(u8, word, "false");
    }

    fn parseValue(self: *Parser, depth: usize) ParseError!*Node {
        const token = self.current();
        switch (token.kind) {
            .string => {
                self.advance();
                return self.newNode(.{
                    .kind = .string,
                    .span_start = token.start,
                    .span_end = token.end,
                });
            },
            .integer => {
                self.advance();
                return self.newNode(.{
                    .kind = .integer,
                    .span_start = token.start,
                    .span_end = token.end,
                });
            },
            .open_array => return self.parseArray(token, depth),
            .ident => {
                const word = self.text(token);
                if (std.mem.eql(u8, word, "true") or std.mem.eql(u8, word, "false")) {
                    self.advance();
                    return self.newNode(.{
                        .kind = .boolean,
                        .span_start = token.start,
                        .span_end = token.end,
                    });
                }
                if (std.mem.eql(u8, word, "const")) return self.fail("ESYNTAX", token);
                return self.parseRecord(token, depth);
            },
            else => return self.fail("ESYNTAX", token),
        }
    }

    fn parseRecord(self: *Parser, name_token: Token, depth: usize) ParseError!*Node {
        if (depth >= max_depth) return self.fail("ELIMIT", name_token);
        self.advance();
        _ = try self.expectKind(.open_record);
        var fields: std.ArrayList(Field) = .empty;
        if (self.current().kind == .close_record) {
            const close = self.current();
            self.advance();
            return self.newNode(.{
                .kind = .record,
                .span_start = name_token.start,
                .span_end = close.end,
                .name_start = name_token.start,
                .name_end = name_token.end,
            });
        }
        while (true) {
            const field_token = self.current();
            if (!self.isIdentifier(field_token)) return self.fail("ESYNTAX", field_token);
            self.advance();
            _ = try self.expectKind(.colon);
            const value = try self.parseValue(depth + 1);
            try fields.append(self.allocator, .{
                .name_start = field_token.start,
                .name_end = field_token.end,
                .value = value,
            });
            const separator = self.current();
            if (separator.kind != .comma) break;
            self.advance();
            if (self.current().kind == .close_record) break;
        }
        const close = self.current();
        if (close.kind != .close_record) return self.fail("ESYNTAX", close);
        self.advance();
        return self.newNode(.{
            .kind = .record,
            .span_start = name_token.start,
            .span_end = close.end,
            .name_start = name_token.start,
            .name_end = name_token.end,
            .fields = try fields.toOwnedSlice(self.allocator),
        });
    }

    fn parseArray(self: *Parser, open_token: Token, depth: usize) ParseError!*Node {
        if (depth >= max_depth) return self.fail("ELIMIT", open_token);
        self.advance();
        var items: std.ArrayList(*Node) = .empty;
        if (self.current().kind == .close_array) {
            const close = self.current();
            self.advance();
            return self.newNode(.{
                .kind = .array,
                .span_start = open_token.start,
                .span_end = close.end,
            });
        }
        while (true) {
            const item = try self.parseValue(depth + 1);
            try items.append(self.allocator, item);
            const separator = self.current();
            if (separator.kind != .comma) break;
            self.advance();
            if (self.current().kind == .close_array) break;
        }
        const close = self.current();
        if (close.kind != .close_array) return self.fail("ESYNTAX", close);
        self.advance();
        return self.newNode(.{
            .kind = .array,
            .span_start = open_token.start,
            .span_end = close.end,
            .items = try items.toOwnedSlice(self.allocator),
        });
    }

    fn newNode(self: *Parser, node: Node) ParseError!*Node {
        const ptr = try self.allocator.create(Node);
        ptr.* = node;
        return ptr;
    }

    fn parseRoot(self: *Parser) ParseError!Tree {
        _ = try self.expectWord("const");
        const root_token = self.current();
        if (root_token.kind != .ident) return self.fail("ESYNTAX", root_token);
        const root_word = self.text(root_token);
        var root: RootKind = undefined;
        if (std.mem.eql(u8, root_word, "DOCUMENT")) {
            root = .document;
        } else if (std.mem.eql(u8, root_word, "FRAGMENT")) {
            root = .fragment;
        } else {
            return self.fail("ESYNTAX", root_token);
        }
        self.advance();
        _ = try self.expectKind(.colon);
        _ = try self.expectWord(root.typeName());
        _ = try self.expectKind(.equal);
        const value_token = self.current();
        if (value_token.kind != .ident or
            !std.mem.eql(u8, self.text(value_token), root.typeName()))
        {
            return self.fail("ESYNTAX", value_token);
        }
        const value = try self.parseRecord(value_token, 0);
        const end = self.current();
        if (end.kind != .eof) return self.fail("ESYNTAX", end);
        return .{ .root = root, .value = value };
    }
};

pub fn parse(allocator: Allocator, input: []const u8) !Result {
    if (input.len > max_input_bytes) {
        return diagnosticResult("ELIMIT", 0, input.len);
    }
    if (input.len >= 3 and input[0] == 0xEF and input[1] == 0xBB and input[2] == 0xBF) {
        return diagnosticResult("EUTF8", 0, 3);
    }
    if (firstInvalidUtf8(input)) |at| {
        return diagnosticResult("EUTF8", at, at + 1);
    }
    const lexed = try lex(allocator, input);
    switch (lexed) {
        .diagnostic => |d| return .{ .diagnostic = d },
        .tokens => |tokens| {
            var parser: Parser = .{
                .allocator = allocator,
                .source = input,
                .tokens = tokens,
            };
            const tree = parser.parseRoot() catch |err| switch (err) {
                error.Failed => return .{ .diagnostic = parser.diagnostic.? },
                error.OutOfMemory => return error.OutOfMemory,
            };
            return .{ .tree = tree };
        },
    }
}

const JsonWriter = struct {
    allocator: Allocator,
    out: *std.ArrayList(u8),
    source: []const u8,

    fn raw(self: *JsonWriter, bytes: []const u8) !void {
        try self.out.appendSlice(self.allocator, bytes);
    }

    fn byte(self: *JsonWriter, c: u8) !void {
        try self.out.append(self.allocator, c);
    }

    fn uint(self: *JsonWriter, value: u64) !void {
        var buffer: [20]u8 = undefined;
        var at = buffer.len;
        var v = value;
        if (v == 0) {
            try self.byte('0');
            return;
        }
        while (v > 0) {
            at -= 1;
            buffer[at] = @intCast('0' + (v % 10));
            v /= 10;
        }
        try self.raw(buffer[at..]);
    }

    fn span(self: *JsonWriter, start: usize, end: usize) !void {
        try self.byte('[');
        try self.uint(start);
        try self.byte(',');
        try self.uint(end);
        try self.byte(']');
    }

    fn escapedByte(self: *JsonWriter, c: u8) !void {
        if (c == '"') {
            try self.raw("\\\"");
        } else if (c == '\\') {
            try self.raw("\\\\");
        } else if (c < 0x20) {
            const hex = "0123456789abcdef";
            try self.raw("\\u00");
            try self.byte(hex[c >> 4]);
            try self.byte(hex[c & 0x0F]);
        } else {
            try self.byte(c);
        }
    }

    fn jsonString(self: *JsonWriter, bytes: []const u8) !void {
        try self.byte('"');
        for (bytes) |c| try self.escapedByte(c);
        try self.byte('"');
    }

    fn decodedString(self: *JsonWriter, token_start: usize, token_end: usize) !void {
        const source = self.source;
        try self.byte('"');
        var i: usize = token_start + 1;
        const end = token_end - 1;
        while (i < end) {
            const c = source[i];
            if (c != '\\') {
                if (c < 0x80) {
                    try self.escapedByte(c);
                    i += 1;
                } else {
                    const width = scalarWidth(c);
                    var k: usize = 0;
                    while (k < width) : (k += 1) try self.byte(source[i + k]);
                    i += width;
                }
            } else {
                const e = source[i + 1];
                if (e == '\\') {
                    try self.escapedByte('\\');
                    i += 2;
                } else if (e == '"') {
                    try self.escapedByte('"');
                    i += 2;
                } else if (e == 'n') {
                    try self.escapedByte('\n');
                    i += 2;
                } else if (e == 'r') {
                    try self.escapedByte('\r');
                    i += 2;
                } else if (e == 't') {
                    try self.escapedByte('\t');
                    i += 2;
                } else {
                    try self.escapedByte('$');
                    i += 6;
                }
            }
        }
        try self.byte('"');
    }

    fn stringMap(self: *JsonWriter, token_start: usize, token_end: usize) !void {
        const source = self.source;
        var first = true;
        var i: usize = token_start + 1;
        const end = token_end - 1;
        while (i < end) {
            const c = source[i];
            if (c != '\\') {
                if (c < 0x80) {
                    if (!first) try self.byte(',');
                    first = false;
                    try self.span(i, i + 1);
                    i += 1;
                } else {
                    const width = scalarWidth(c);
                    var k: usize = 0;
                    while (k < width) : (k += 1) {
                        if (!first) try self.byte(',');
                        first = false;
                        try self.span(i, i + width);
                    }
                    i += width;
                }
            } else {
                const e = source[i + 1];
                const escape_len: usize = if (e == 'u') 6 else 2;
                if (!first) try self.byte(',');
                first = false;
                try self.span(i, i + escape_len);
                i += escape_len;
            }
        }
    }

    fn node(self: *JsonWriter, value: *const Node) !void {
        try self.raw("{\"kind\":\"");
        try self.raw(switch (value.kind) {
            .record => "record",
            .array => "array",
            .string => "string",
            .integer => "integer",
            .boolean => "boolean",
        });
        try self.byte('"');
        if (value.kind == .record) {
            try self.raw(",\"name\":");
            try self.jsonString(self.source[value.name_start..value.name_end]);
        }
        try self.raw(",\"span\":");
        try self.span(value.span_start, value.span_end);
        switch (value.kind) {
            .record => {
                try self.raw(",\"fields\":[");
                for (value.fields, 0..) |field, index| {
                    if (index > 0) try self.byte(',');
                    try self.raw("{\"name\":");
                    try self.jsonString(self.source[field.name_start..field.name_end]);
                    try self.raw(",\"name_span\":");
                    try self.span(field.name_start, field.name_end);
                    try self.raw(",\"value\":");
                    try self.node(field.value);
                    try self.byte('}');
                }
                try self.byte(']');
            },
            .array => {
                try self.raw(",\"items\":[");
                for (value.items, 0..) |item, index| {
                    if (index > 0) try self.byte(',');
                    try self.node(item);
                }
                try self.byte(']');
            },
            .string => {
                try self.raw(",\"value\":");
                try self.decodedString(value.span_start, value.span_end);
                try self.raw(",\"map\":[");
                try self.stringMap(value.span_start, value.span_end);
                try self.byte(']');
            },
            .integer, .boolean => {
                try self.raw(",\"value\":");
                try self.raw(self.source[value.span_start..value.span_end]);
            },
        }
        try self.byte('}');
    }
};

pub fn writeResult(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    source: []const u8,
    result: Result,
) !void {
    var writer: JsonWriter = .{ .allocator = allocator, .out = out, .source = source };
    switch (result) {
        .diagnostic => |d| {
            try writer.raw("{\"code\":");
            try writer.jsonString(d.code);
            try writer.raw(",\"start\":");
            try writer.uint(d.start);
            try writer.raw(",\"end\":");
            try writer.uint(d.end);
            try writer.byte('}');
        },
        .tree => |tree| {
            try writer.raw("{\"root\":");
            try writer.jsonString(tree.root.literal());
            try writer.raw(",\"value\":");
            try writer.node(tree.value);
            try writer.byte('}');
        },
    }
    try writer.byte('\n');
}

pub fn writeOversizeDiagnostic(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    length: usize,
) !void {
    return writeResult(allocator, out, &.{}, .{ .diagnostic = diag("ELIMIT", 0, length) });
}

test "rejects BOM and bad UTF-8 spans" {
    const allocator = std.testing.allocator;
    const bom = try parse(allocator, "\xEF\xBB\xBF");
    try std.testing.expectEqualStrings("EUTF8", bom.diagnostic.code);
    try std.testing.expectEqual(@as(usize, 0), bom.diagnostic.start);
    try std.testing.expectEqual(@as(usize, 3), bom.diagnostic.end);

    const truncated = try parse(allocator, "\xE2\x82");
    try std.testing.expectEqualStrings("EUTF8", truncated.diagnostic.code);
    try std.testing.expectEqual(@as(usize, 0), truncated.diagnostic.start);
    try std.testing.expectEqual(@as(usize, 1), truncated.diagnostic.end);
}
