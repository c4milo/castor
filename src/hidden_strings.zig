//! Hides the secrets in the lines of a file that castor prints beside a mistake. These are the text that the file gives to
//! `mask`, and a plain text in the place of a `Secret`. Each other text in a file is public, and castor never guesses.
const std = @import("std");
const has_lost_quote = @import("long_quotes.zig").has_lost_quote;
const masked_calls = @import("masked_calls.zig");
const secret_arguments = @import("secret_arguments.zig");
const source_tokens = @import("source_tokens.zig");

const Allocator = std.mem.Allocator;
const Token = source_tokens.Token;

/// Copies of the files, without the text in each call of `mask` and in each argument for a `Secret`. Each place in a file stays
/// the same.
pub fn hide_in_sources(arena: Allocator, sources: []const []const u8) Allocator.Error![]const []u8 {
    const hidden = try arena.alloc([]u8, sources.len);
    for (hidden, sources) |*copy, source| {
        copy.* = try arena.dupe(u8, source);
        masked_calls.hide_masked_calls(source, copy.*, has_lost_quote(source));
        secret_arguments.hide_in_calls(source, copy.*);
    }
    return hidden;
}

/// The offset of a line in the source that it is a part of, or null for another source.
pub fn offset_in(source: []const u8, line: []const u8) ?usize {
    const offset = std.math.sub(usize, @intFromPtr(line.ptr), @intFromPtr(source.ptr)) catch return null;
    return if (offset + line.len <= source.len) offset else null;
}

/// Hides a string, a number or a comment, and nothing for another token.
pub fn hide_literal(token: Token, source: []const u8, hidden: []u8) void {
    const copy = hidden[token.start..token.end];
    if (token.kind == .string or token.kind == .comment) hide_token(token.text(source), copy);
    if (token.starts_number(source)) hide_text(copy);
}

pub fn hide_text(hidden: []u8) void {
    for (hidden) |*byte| {
        if (std.mem.findScalar(u8, " \t\r\n", byte.*) == null) byte.* = '*';
    }
}

/// Keeps the quotes, the number sign and the line ends.
pub fn hide_token(text: []const u8, hidden: []u8) void {
    const quote = std.mem.findAny(u8, text, "\"'#").?;
    const mark = text[quote];
    const start = std.mem.findNonePos(u8, text, quote, &.{mark}) orelse return;
    const end = if (mark == '#') text.len else std.mem.trimEnd(u8, text, &.{mark}).len;
    for (hidden[start..end]) |*byte| {
        if (byte.* != '\n' and byte.* != '\r') byte.* = '*';
    }
}

test "only the text in a call of mask is hidden" {
    const gpa = std.testing.allocator;
    const hidden = try hide_in_sources(gpa, &.{ "password = \"a\" # b", "x = mask(\"a\")\napi_key = \"b\"" });
    defer gpa.free(hidden);
    defer for (hidden) |copy| gpa.free(copy);
    try std.testing.expectEqualStrings("password = \"a\" # b", hidden[0]);
    try std.testing.expectEqualStrings("x = mask(\"*\")\napi_key = \"b\"", hidden[1]);
}
