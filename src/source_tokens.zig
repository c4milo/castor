//! The tokens of a Starlark file, in the few kinds that the search for a value or a secret needs. alondra splits the file. A
//! file with a mistake in its syntax gives tokens too, and never an error.
const std = @import("std");
const alondra = @import("alondra");

pub const Token = struct {
    kind: Kind,
    /// The offsets of its first byte and of the byte after it.
    start: usize,
    end: usize,
    /// Whether it is a string without its last quote.
    is_unclosed: bool = false,

    pub const Kind = enum { name, string, comment, newline, open, close, comma, colon, equals, other };

    pub fn text(token: Token, source: []const u8) []const u8 {
        return source[token.start..token.end];
    }

    pub fn is_name(token: Token, source: []const u8, name: []const u8) bool {
        return token.kind == .name and std.mem.eql(u8, token.text(source), name);
    }

    /// Whether the token starts as a number does, as `5`, `.5` and `5a`.
    pub fn starts_number(token: Token, source: []const u8) bool {
        if (token.kind != .other) return false;
        const digits = std.mem.cutPrefix(u8, token.text(source), ".") orelse token.text(source);
        return digits.len > 0 and std.ascii.isDigit(digits[0]);
    }

    /// What is between the quotes of a string, or null when the string has an escape or no last quote. A raw string has no
    /// escape.
    pub fn string_content(token: Token, source: []const u8) ?[]const u8 {
        if (token.is_unclosed) return null;
        const whole = token.text(source);
        const quote_start = std.mem.findAny(u8, whole, "\"'").?;
        const quoted = whole[quote_start..];
        const quote_length: usize = if (is_long_quote(quoted)) 3 else 1;
        const content = quoted[quote_length .. quoted.len - quote_length];
        const is_raw = std.mem.findScalar(u8, whole[0..quote_start], 'r') != null;
        return if (is_raw or std.mem.findScalar(u8, content, '\\') == null) content else null;
    }
};

/// Gives the tokens from `position` on. The first one must not start inside a string or a comment.
pub const Tokens = struct {
    source: []const u8,
    position: usize = 0,

    pub fn next(tokens: *Tokens) ?Token {
        var tokenizer: alondra.Tokenizer = .init(tokens.source);
        tokenizer.at = @intCast(tokens.position);
        var token = tokenizer.next() orelse {
            tokens.position = tokens.source.len;
            return null;
        };
        if (token.kind == .invalid) token.end = end_before_name(token, tokens.source);
        tokens.position = token.end;
        return .{ .kind = kind_of(token, tokens.source), .start = token.start, .end = token.end, .is_unclosed = token.kind == .unterminated_string };
    }
};

/// The most levels of brackets that `has_matching_brackets` follows.
const bracket_depth_max = 64;

/// Whether each bracket has its other one, of the same kind. Returns false for more levels than castor follows.
pub fn has_matching_brackets(start: Tokens) bool {
    var tokens = start;
    var closing: [bracket_depth_max]u8 = undefined;
    var depth: usize = 0;
    while (tokens.next()) |token| switch (token.kind) {
        .open => {
            if (depth == closing.len) return false;
            closing[depth] = switch (tokens.source[token.start]) {
                '(' => ')',
                '[' => ']',
                else => '}',
            };
            depth += 1;
        },
        .close => {
            if (depth == 0 or closing[depth - 1] != tokens.source[token.start]) return false;
            depth -= 1;
        },
        else => {},
    };
    return depth == 0;
}

fn kind_of(token: alondra.Token, source: []const u8) Token.Kind {
    return switch (token.kind) {
        .identifier => .name,
        .string, .bytes, .unterminated_string => .string,
        .comment => .comment,
        .newline => .newline,
        .left_parenthesis, .left_bracket, .left_brace => .open,
        .right_parenthesis, .right_bracket, .right_brace => .close,
        .comma => .comma,
        .colon => .colon,
        .equal => .equals,
        // A keyword, a word that Starlark keeps for later, or a word with a character that is no letter.
        else => if (is_name_start(source[token.start])) .name else .other,
    };
}

/// The end of an invalid token, or the start of the name in it, as in `1.password` and `1e+password`. The name can be that of
/// a secret.
fn end_before_name(token: alondra.Token, source: []const u8) u32 {
    const sign = std.mem.findAny(u8, token.text(source), ".+-") orelse return token.end;
    for (source[token.start + sign .. token.end], token.start + sign..) |byte, offset| {
        if (is_name_start(byte)) return @intCast(offset);
    }
    return token.end;
}

fn is_name_start(byte: u8) bool {
    return std.ascii.isAlphabetic(byte) or byte == '_' or !std.ascii.isAscii(byte);
}

fn is_long_quote(text: []const u8) bool {
    return text.len >= 3 and text[1] == text[0] and text[2] == text[0];
}

/// Whether a token that starts as a number does is one.
pub fn is_number(text: []const u8) bool {
    if (std.fmt.parseInt(u128, text, 0)) |_| return true else |_| {}
    return if (std.fmt.parseFloat(f64, text)) |_| true else |_| false;
}

test "the tokens of a file" {
    const source = "f(a = r'\\'', \"\"\"b\n\"c\"\"\"): # d\n\\\n  1.5 == \"e\n] 1.f 5g if 1e+h";
    const expected = [_]struct { Token.Kind, []const u8 }{
        .{ .name, "f" },
        .{ .open, "(" },
        .{ .name, "a" },
        .{ .equals, "=" },
        // The backslash keeps the quote in the string, also in a raw one.
        .{ .string, "r'\\''" },
        .{ .comma, "," },
        .{ .string, "\"\"\"b\n\"c\"\"\"" },
        .{ .close, ")" },
        .{ .colon, ":" },
        .{ .comment, "# d" },
        .{ .newline, "\n" },
        // The next line starts with a backslash and goes on.
        .{ .other, "1.5" },
        .{ .other, "==" },
        // Without its last quote, a string ends with its line.
        .{ .string, "\"e" },
        .{ .newline, "\n" },
        .{ .close, "]" },
        .{ .other, "1." },
        .{ .name, "f" },
        .{ .other, "5g" },
        .{ .name, "if" },
        .{ .other, "1e+" },
        .{ .name, "h" },
    };
    var tokens: Tokens = .{ .source = source };
    for (expected) |token| {
        const found = tokens.next().?;
        try std.testing.expectEqual(token[0], found.kind);
        try std.testing.expectEqualStrings(token[1], found.text(source));
    }
    try std.testing.expectEqual(null, tokens.next());
}

test "the brackets of a text" {
    for ([_][]const u8{ "", "f(a[b], {\"(\": ()}) # ]", "(" ** 64 ++ ")" ** 64 }) |source| try std.testing.expect(has_matching_brackets(.{ .source = source }));
    for ([_][]const u8{ "(", ")", "(]", "([)]", "())", "(" ** 65 ++ ")" ** 65 }) |source| try std.testing.expect(!has_matching_brackets(.{ .source = source }));
}

test "the content of a string" {
    const Case = struct { []const u8, ?[]const u8 };
    for ([_]Case{
        .{ "'a'", "a" },
        .{ "b\"a\"", "a" },
        .{ "\"\"\"a\"\"\"", "a" },
        .{ "''", "" },
        .{ "'a\\n'", null },
        .{ "r'a\\n'", "a\\n" },
        // A string without its last quote.
        .{ "'", null },
        .{ "\"\"\"a", null },
        .{ "r'a\\'", null },
    }) |case| {
        const source, const expected = case;
        var tokens: Tokens = .{ .source = source };
        const content = tokens.next().?.string_content(source);
        if (expected) |text| try std.testing.expectEqualStrings(text, content.?) else try std.testing.expectEqual(null, content);
    }
}
