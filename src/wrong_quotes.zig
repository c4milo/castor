//! Finds a quote that is missing or left over. There, a part of a string is outside the quotes.
const std = @import("std");
const source_tokens = @import("source_tokens.zig");

const Token = source_tokens.Token;

/// Quotes that a text editor can write, and that Starlark does not have.
const curly_quotes = [_][]const u8{ "\u{2018}", "\u{2019}", "\u{201c}", "\u{201d}" };
/// The words of Starlark that can be beside a string.
const keywords = [_][]const u8{ "and", "elif", "else", "for", "if", "in", "not", "or", "return" };

/// Whether a quote is missing or left over at the token. `previous` is the token before it.
pub fn has_wrong_quote(source: []const u8, previous: ?Token, token: Token) bool {
    if (token.is_unclosed or is_stray(source, token)) return true;
    return if (previous) |before| touches(source, before, token) else false;
}

/// Whether the token is a character that Starlark does not have outside a string, or a comment with a quote. That one can be
/// the end of a string without its first quote, as in `password = a#b"`.
fn is_stray(source: []const u8, token: Token) bool {
    const text = token.text(source);
    if (token.kind == .comment) return std.mem.findAny(u8, text, "\"'") != null;
    if (token.kind == .name) {
        for (curly_quotes) |quote| {
            if (std.mem.find(u8, text, quote) != null) return true;
        }
    }
    if (token.kind != .other) return false;
    if (std.mem.eql(u8, text, "!=")) return is_beside_sign(source, token);
    if (token.starts_number(source)) return !is_number(text);
    return std.mem.findNone(u8, text, "+-*/%&|^<>=~.;") != null;
}

/// Whether another sign touches the token, as in `!==`. No operator of Starlark has these characters, but a password can.
fn is_beside_sign(source: []const u8, token: Token) bool {
    const signs = "+-*/%&|^<>=!~";
    if (token.start > 0 and std.mem.findScalar(u8, signs, source[token.start - 1]) != null) return true;
    return token.end < source.len and std.mem.findScalar(u8, signs, source[token.end]) != null;
}

/// Whether a string has another string or a word beside it, without an operator between them, or a number has a word directly
/// after it, as in `0x1_b`.
fn touches(source: []const u8, before: Token, token: Token) bool {
    if (before.starts_number(source) and token.kind == .name and token.start == before.end) return true;
    if (before.kind != .string and token.kind != .string) return false;
    return is_operand(source, before) and is_operand(source, token);
}

fn is_operand(source: []const u8, token: Token) bool {
    return switch (token.kind) {
        .string => true,
        .name => for (keywords) |word| {
            if (token.is_name(source, word)) break false;
        } else true,
        .other => token.starts_number(source),
        else => false,
    };
}

/// Whether a token that starts as a number does is one.
fn is_number(text: []const u8) bool {
    if (std.fmt.parseInt(u128, text, 0)) |_| return true else |_| {}
    return if (std.fmt.parseFloat(f64, text)) |_| true else |_| false;
}
