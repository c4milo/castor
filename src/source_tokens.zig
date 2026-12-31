//! Splits a Starlark file into tokens, so that castor can find a value in it. alondra has checked the syntax of a file that
//! runs. A file with a mistake in its syntax gives tokens too, and never an error.
const std = @import("std");

pub const Token = struct {
    kind: Kind,
    /// The offsets of its first byte and of the byte after it.
    start: usize,
    end: usize,

    pub const Kind = enum { name, string, comment, newline, open, close, comma, colon, equals, other };

    pub fn text(token: Token, source: []const u8) []const u8 {
        return source[token.start..token.end];
    }

    pub fn is_name(token: Token, source: []const u8, name: []const u8) bool {
        return token.kind == .name and std.mem.eql(u8, token.text(source), name);
    }

    /// What is between the quotes of a string, or null when the string has an escape. A raw string has none.
    pub fn string_content(token: Token, source: []const u8) ?[]const u8 {
        const whole = token.text(source);
        const quote_start = std.mem.findAny(u8, whole, "\"'").?;
        const quoted = whole[quote_start..];
        const quote_length: usize = if (is_long_quote(quoted)) 3 else 1;
        if (quoted.len < 2 * quote_length) return null;
        const content = quoted[quote_length .. quoted.len - quote_length];
        const is_raw = std.mem.findAny(u8, whole[0..quote_start], "rR") != null;
        return if (is_raw or std.mem.findScalar(u8, content, '\\') == null) content else null;
    }
};

/// Gives the tokens from `position` on. The first one must not start inside a string or a comment.
pub const Tokens = struct {
    source: []const u8,
    position: usize = 0,

    pub fn next(tokens: *Tokens) ?Token {
        tokens.skip_spaces();
        const start = tokens.position;
        if (start == tokens.source.len) return null;
        const rest = tokens.source[start..];
        const kind: Token.Kind, const length: usize = switch (rest[0]) {
            '\n' => .{ .newline, 1 },
            '#' => .{ .comment, std.mem.findScalar(u8, rest, '\n') orelse rest.len },
            '"', '\'' => .{ .string, string_length(rest) },
            '(', '[', '{' => .{ .open, 1 },
            ')', ']', '}' => .{ .close, 1 },
            ',' => .{ .comma, 1 },
            ':' => .{ .colon, 1 },
            else => scan_word_or_operator(rest),
        };
        tokens.position = start + length;
        return .{ .kind = kind, .start = start, .end = tokens.position };
    }

    /// A line that ends with a backslash goes on in the next one, so that line end is a space.
    fn skip_spaces(tokens: *Tokens) void {
        while (tokens.position < tokens.source.len) {
            const rest = tokens.source[tokens.position..];
            const length: usize = switch (rest[0]) {
                ' ', '\t', '\r' => 1,
                '\\' => if (std.mem.startsWith(u8, rest, "\\\n")) 2 else if (std.mem.startsWith(u8, rest, "\\\r\n")) 3 else return,
                else => return,
            };
            tokens.position += length;
        }
    }
};

fn scan_word_or_operator(text: []const u8) struct { Token.Kind, usize } {
    const word = word_length(text);
    if (word > 0) {
        if (is_string_prefix(text, word)) return .{ .string, word + string_length(text[word..]) };
        return .{ if (std.ascii.isDigit(text[0])) .other else .name, word };
    }
    const operator = std.mem.findNone(u8, text, "+-*/%&|^<>=!~") orelse text.len;
    if (operator == 1 and text[0] == '=') return .{ .equals, 1 };
    return .{ .other, @max(operator, 1) };
}

fn word_length(text: []const u8) usize {
    for (text, 0..) |byte, index| {
        if (!is_word_byte(byte)) return index;
    }
    return text.len;
}

/// Whether the word is the letters before a quote, as in `r"a"`.
fn is_string_prefix(text: []const u8, word: usize) bool {
    if (word > 2 or word == text.len or std.mem.findNone(u8, text[0..word], "rRbB") != null) return false;
    return text[word] == '"' or text[word] == '\'';
}

fn is_word_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or !std.ascii.isAscii(byte);
}

fn is_long_quote(text: []const u8) bool {
    return text.len >= 3 and text[1] == text[0] and text[2] == text[0];
}

/// The bytes of the string at the start of the text. A string without its last quote ends with its line, or with the file when
/// it has three quotes.
fn string_length(text: []const u8) usize {
    const is_long = is_long_quote(text);
    const quote = text[0..if (is_long) 3 else 1];
    var at = quote.len;
    while (at < text.len) : (at += 1) {
        if (text[at] == '\\') {
            at += 1;
        } else if (std.mem.startsWith(u8, text[at..], quote)) {
            return at + quote.len;
        } else if (text[at] == '\n' and !is_long) return at;
    }
    return text.len;
}

/// Whether a word that starts with a digit is a number.
pub fn is_number(text: []const u8) bool {
    if (std.fmt.parseInt(u128, text, 0)) |_| return true else |_| {}
    // The sign of an exponent is a token of its own, as in `1e+5`.
    const mantissa = if (std.ascii.endsWithIgnoreCase(text, "e")) text[0 .. text.len - 1] else text;
    return if (std.fmt.parseFloat(f64, mantissa)) |_| true else |_| false;
}

test "the tokens of a file" {
    const source = "f(a = r'\\'', \"\"\"b\n\"c\"\"\"): # d\n\\\n  1.5 == \"e\n]";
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
        .{ .other, "1" },
        .{ .other, "." },
        .{ .other, "5" },
        .{ .other, "==" },
        // Without its last quote, a string ends with its line.
        .{ .string, "\"e" },
        .{ .newline, "\n" },
        .{ .close, "]" },
    };
    var tokens: Tokens = .{ .source = source };
    for (expected) |token| {
        const found = tokens.next().?;
        try std.testing.expectEqual(token[0], found.kind);
        try std.testing.expectEqualStrings(token[1], found.text(source));
    }
    try std.testing.expectEqual(null, tokens.next());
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
    }) |case| {
        const source, const expected = case;
        var tokens: Tokens = .{ .source = source };
        const content = tokens.next().?.string_content(source);
        if (expected) |text| try std.testing.expectEqualStrings(text, content.?) else try std.testing.expectEqual(null, content);
    }
}
