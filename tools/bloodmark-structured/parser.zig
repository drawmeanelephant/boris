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

    pub fn typeName(self: RootKind) []const u8 {
        return switch (self) {
            .document => "Document",
            .fragment => "Fragment",
        };
    }
};

pub const NodeKind = enum { record, array, string, integer, boolean };

pub const SyntaxNode = struct {
    kind: NodeKind,
    token_start: usize,
    token_end: usize,
    end: usize,
    next: usize,
    has_field: bool = false,
    field_start: usize = 0,
    field_end: usize = 0,
    decoded: []const u8 = "",
};

pub const SyntaxTree = struct {
    root: ?RootKind,
    nodes: []const SyntaxNode,
    error_diag: ?Diagnostic,
};

pub const ParsedFile = struct {
    source: []const u8,
    tree: SyntaxTree,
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

fn failedFile(source: []const u8, d: Diagnostic) ParsedFile {
    return .{ .source = source, .tree = .{ .root = null, .nodes = &.{}, .error_diag = d } };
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

fn decodeString(allocator: Allocator, source: []const u8, start: usize, end: usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i = start + 1;
    while (i + 1 < end) {
        const c = source[i];
        if (c != '\\') {
            try out.append(allocator, c);
            i += 1;
        } else {
            const e = source[i + 1];
            if (e == '\\') {
                try out.append(allocator, '\\');
            } else if (e == '"') {
                try out.append(allocator, '"');
            } else if (e == 'n') {
                try out.append(allocator, '\n');
            } else if (e == 'r') {
                try out.append(allocator, '\r');
            } else if (e == 't') {
                try out.append(allocator, '\t');
            } else {
                try out.append(allocator, '$');
            }
            i += if (e == 'u') 6 else 2;
        }
    }
    if (out.items.len == 0) return &.{};
    return out.toOwnedSlice(allocator);
}

const Parser = struct {
    allocator: Allocator,
    source: []const u8,
    tokens: []Token,
    at: usize = 0,
    nodes: std.ArrayList(SyntaxNode) = .empty,
    root: ?RootKind = null,
    diagnostic: ?Diagnostic = null,

    fn current(self: *const Parser) Token {
        return self.tokens[self.at];
    }

    fn advance(self: *Parser) void {
        if (self.at + 1 < self.tokens.len) self.at += 1;
    }

    fn fail(self: *Parser, code: []const u8) ParseError {
        const token = self.current();
        self.diagnostic = diag(code, token.start, token.end);
        return error.Failed;
    }

    fn take(self: *Parser, kind: TokenKind) ParseError!void {
        if (self.current().kind != kind) return self.fail("ESYNTAX");
        self.advance();
    }

    fn expectWord(self: *Parser, word: []const u8) ParseError!void {
        const token = self.current();
        if (token.kind != .ident or !std.mem.eql(u8, self.source[token.start..token.end], word)) {
            return self.fail("ESYNTAX");
        }
        self.advance();
    }

    fn isIdentifier(self: *const Parser, token: Token) bool {
        if (token.kind != .ident) return false;
        const word = self.source[token.start..token.end];
        return !std.mem.eql(u8, word, "const") and
            !std.mem.eql(u8, word, "true") and
            !std.mem.eql(u8, word, "false");
    }

    fn parseValue(self: *Parser, depth: usize, field: ?Token) ParseError!void {
        const token = self.current();
        const text = if (token.kind == .ident) self.source[token.start..token.end] else "";
        const container = token.kind == .open_array or
            (token.kind == .ident and
                !std.mem.eql(u8, text, "true") and
                !std.mem.eql(u8, text, "false") and
                !std.mem.eql(u8, text, "const"));
        if (container) {
            if (depth >= max_depth) return self.fail("ELIMIT");
            const record = token.kind == .ident;
            const index = self.nodes.items.len;
            const kind: NodeKind = if (record) .record else .array;
            try self.nodes.append(self.allocator, .{
                .kind = kind,
                .token_start = token.start,
                .token_end = token.end,
                .end = token.end,
                .next = index + 1,
                .has_field = field != null,
                .field_start = if (field) |f| f.start else 0,
                .field_end = if (field) |f| f.end else 0,
            });
            self.advance();
            if (record) try self.take(.open_record);
            const close: TokenKind = if (record) .close_record else .close_array;
            if (self.current().kind != close) {
                while (true) {
                    var child_field: ?Token = null;
                    if (record) {
                        const name = self.current();
                        if (!self.isIdentifier(name)) return self.fail("ESYNTAX");
                        self.advance();
                        try self.take(.colon);
                        child_field = name;
                    }
                    try self.parseValue(depth + 1, child_field);
                    if (self.current().kind != .comma) break;
                    self.advance();
                    if (self.current().kind == close) break;
                }
            }
            const end = self.current().end;
            try self.take(close);
            self.nodes.items[index].end = end;
            self.nodes.items[index].next = self.nodes.items.len;
            return;
        }
        var kind: NodeKind = undefined;
        if (token.kind == .string) {
            kind = .string;
        } else if (token.kind == .integer) {
            kind = .integer;
        } else if (token.kind == .ident and
            (std.mem.eql(u8, text, "true") or std.mem.eql(u8, text, "false")))
        {
            kind = .boolean;
        } else {
            return self.fail("ESYNTAX");
        }
        const decoded: []const u8 = if (token.kind == .string)
            try decodeString(self.allocator, self.source, token.start, token.end)
        else
            "";
        const next = self.nodes.items.len + 1;
        try self.nodes.append(self.allocator, .{
            .kind = kind,
            .token_start = token.start,
            .token_end = token.end,
            .end = token.end,
            .next = next,
            .has_field = field != null,
            .field_start = if (field) |f| f.start else 0,
            .field_end = if (field) |f| f.end else 0,
            .decoded = decoded,
        });
        self.advance();
    }

    fn parseRoot(self: *Parser) ParseError!void {
        try self.expectWord("const");
        const name = self.current();
        const text = if (name.kind == .ident) self.source[name.start..name.end] else "";
        if (std.mem.eql(u8, text, "DOCUMENT") or std.mem.eql(u8, text, "FRAGMENT")) {
            const root: RootKind = if (std.mem.eql(u8, text, "DOCUMENT")) .document else .fragment;
            self.root = root;
            self.advance();
            try self.take(.colon);
            try self.expectWord(root.typeName());
            try self.take(.equal);
            const value = self.current();
            const value_text = if (value.kind == .ident) self.source[value.start..value.end] else "";
            if (value.kind != .ident or !std.mem.eql(u8, value_text, root.typeName())) {
                return self.fail("ESYNTAX");
            }
            try self.parseValue(0, null);
            try self.take(.eof);
        } else {
            return self.fail("ESYNTAX");
        }
    }
};

pub fn parseFile(allocator: Allocator, input: []const u8) !ParsedFile {
    if (input.len > max_input_bytes) return failedFile(input, diag("ELIMIT", 0, input.len));
    if (input.len >= 3 and input[0] == 0xEF and input[1] == 0xBB and input[2] == 0xBF) {
        return failedFile(input, diag("EUTF8", 0, 3));
    }
    if (firstInvalidUtf8(input)) |at| return failedFile(input, diag("EUTF8", at, at + 1));
    const lexed = try lex(allocator, input);
    switch (lexed) {
        .diagnostic => |d| return failedFile(input, d),
        .tokens => |tokens| {
            var parser: Parser = .{
                .allocator = allocator,
                .source = input,
                .tokens = tokens,
            };
            parser.parseRoot() catch |err| switch (err) {
                error.Failed => return failedFile(input, parser.diagnostic.?),
                error.OutOfMemory => return error.OutOfMemory,
            };
            return .{
                .source = input,
                .tree = .{
                    .root = parser.root,
                    .nodes = try parser.nodes.toOwnedSlice(allocator),
                    .error_diag = null,
                },
            };
        },
    }
}

test "parses a document into flat preorder nodes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const source = "const DOCUMENT: Document = Document {x: \"a\\nb\"}";
    const parsed = try parseFile(allocator, source);
    try std.testing.expect(parsed.tree.error_diag == null);
    try std.testing.expectEqual(RootKind.document, parsed.tree.root.?);
    const nodes = parsed.tree.nodes;
    try std.testing.expectEqual(@as(usize, 2), nodes.len);
    try std.testing.expectEqual(NodeKind.record, nodes[0].kind);
    try std.testing.expectEqual(@as(usize, 27), nodes[0].token_start);
    try std.testing.expectEqual(source.len, nodes[0].end);
    try std.testing.expectEqual(@as(usize, 2), nodes[0].next);
    try std.testing.expectEqual(NodeKind.string, nodes[1].kind);
    try std.testing.expect(nodes[1].has_field);
    try std.testing.expectEqualStrings("a\nb", nodes[1].decoded);
    try std.testing.expectEqual(@as(usize, 46), nodes[1].end);
}
