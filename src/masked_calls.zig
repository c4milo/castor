//! Finds each call of `mask` in a file, and hides the strings and the comments inside it before castor prints lines of the
//! file. The rest of the line stays readable.
const std = @import("std");
const alondra = @import("alondra");
const hidden_strings = @import("hidden_strings.zig");
const source_tokens = @import("source_tokens.zig");
const has_wrong_quote = @import("wrong_quotes.zig").has_wrong_quote;

const Token = source_tokens.Token;
const Tokens = source_tokens.Tokens;

const function = "mask";
/// The calls with a wrong quote that castor looks into. After them, it hides the rest of the file, so that a file with many
/// takes little time.
const broken_calls_max = 32;

/// `hidden` is a copy of `source`.
///
/// Two searches find the calls. The one by tokens is exact, but only when the syntax is correct. `Calls` also finds a call
/// after a wrong quote.
///
/// With `is_quote_lost`, a string of several lines has no start or no end. The end of a call can then be a part of its
/// text, so everything after the first call is hidden.
pub fn hide_masked_calls(source: []const u8, hidden: []u8, is_quote_lost: bool) void {
    var tokens: CallTokens = .{ .tokens = .{ .source = source } };
    while (tokens.next()) |token| {
        if (tokens.is_in_call()) hide_text_of(token, source, hidden);
    }
    var calls: Calls = .{ .source = source, .broken_left = if (is_quote_lost) 0 else broken_calls_max };
    while (calls.next()) |call| call.hide(source, hidden);
}

/// The text between the parentheses of the call that has the offset, or null outside each call. The last parenthesis is a part
/// of the call. The syntax of the file is correct before the offset. Without that parenthesis, the text ends with the file.
pub fn text_at(source: []const u8, offset: usize) ?alondra.Range {
    var tokens: CallTokens = .{ .tokens = .{ .source = source } };
    var is_at_offset = false;
    var was_in_call = false;
    while (tokens.next()) |token| : (was_in_call = tokens.is_in_call()) {
        is_at_offset = is_at_offset or token.end > offset;
        if (!is_at_offset or tokens.is_in_call()) continue;
        return if (was_in_call) .{ .start = @intCast(tokens.text_start), .end = @intCast(token.start) } else null;
    }
    return if (is_at_offset) .{ .start = @intCast(tokens.text_start), .end = @intCast(source.len) } else null;
}

/// The tokens of a file, with the call of `mask` that each one is in.
const CallTokens = struct {
    tokens: Tokens,
    /// The number of open brackets.
    depth: usize = 0,
    /// The depth inside the outermost call that is open.
    call_depth: ?usize = null,
    /// The offset after the parenthesis of that call.
    text_start: usize = 0,
    follows_name: bool = false,

    fn is_in_call(calls: *const CallTokens) bool {
        return calls.call_depth != null;
    }

    fn next(calls: *CallTokens) ?Token {
        const token = calls.tokens.next() orelse return null;
        switch (token.kind) {
            .open => {
                calls.depth += 1;
                if (calls.follows_name and !calls.is_in_call()) {
                    calls.call_depth = calls.depth;
                    calls.text_start = token.end;
                }
            },
            .close => {
                if (calls.call_depth == calls.depth) calls.call_depth = null;
                calls.depth -|= 1;
            },
            // These can be between the name and the parenthesis.
            .comment, .newline => return token,
            else => {},
        }
        calls.follows_name = token.is_name(calls.tokens.source, function);
        return token;
    }
};

fn hide_text_of(token: Token, source: []const u8, hidden: []u8) void {
    if (token.kind != .string and token.kind != .comment) return;
    hidden_strings.hide_token(source[token.start..token.end], hidden[token.start..token.end]);
}

/// The search looks at the text and not at tokens, because a quote too many before a call makes it look like a part of a
/// string. So it also finds a call in a comment or in a string.
const Calls = struct {
    source: []const u8,
    position: usize = 0,
    /// The broken calls that castor still looks into.
    broken_left: usize,

    fn next(calls: *Calls) ?Call {
        const start = find_start(calls.source, calls.position) orelse return null;
        // A comment between the name and the parenthesis is so rare that castor hides the rest of the file.
        const is_known = calls.broken_left > 0 and calls.source[start] == '(';
        const call: Call = if (is_known) .find(calls.source, start) else .to_end(calls.source, start);
        if (call.is_broken) calls.broken_left -|= 1;
        // The start of a broken call can be a part of a string, and a real call can come before its end.
        calls.position = if (call.is_broken and call.end < calls.source.len) start + 1 else call.end;
        return call;
    }
};

/// The offset of the parenthesis of the next call, or of a comment after the name.
fn find_start(source: []const u8, start: usize) ?usize {
    var position = start;
    while (std.mem.findPos(u8, source, position, function)) |name_start| {
        position = name_start + function.len;
        if (name_start > 0 and is_name_byte(source[name_start - 1])) continue;
        const next = std.mem.findNonePos(u8, source, position, " \t\r\n\\") orelse return null;
        if (source[next] == '(' or source[next] == '#') return next;
    }
    return null;
}

const Call = struct {
    /// The offset of its parenthesis.
    start: usize,
    /// The offset after its last parenthesis. For a broken call, that after the last byte that can be a part of the text.
    end: usize,
    /// Whether a quote is missing or left over, so that castor cannot tell which part is the text.
    is_broken: bool,

    fn to_end(source: []const u8, start: usize) Call {
        return .{ .start = start, .end = source.len, .is_broken = true };
    }

    fn find(source: []const u8, start: usize) Call {
        var tokens: Tokens = .{ .source = source, .position = start };
        var depth: usize = 0;
        var is_broken = false;
        var previous: ?Token = null;
        const end = while (tokens.next()) |token| : (previous = token) {
            if (has_wrong_quote(source, previous, token)) is_broken = true;
            if (token.kind == .open) depth += 1;
            if (token.kind == .close) depth -= 1;
            if (depth == 0) break token.end;
        } else return .to_end(source, start);
        if (!is_broken and !has_wrong_quote_after(source, end)) return .{ .start = start, .end = end, .is_broken = false };
        return .{ .start = start, .end = std.mem.findScalarPos(u8, source, end, '\n') orelse source.len, .is_broken = true };
    }

    /// Whether the rest of the line shows that a quote is missing in the call before it, as in `mask(a)b")`.
    ///
    /// It stops at the next call, so that a file with many calls takes little time. A string with a call in it then counts
    /// as wrong, and castor hides more than necessary.
    fn has_wrong_quote_after(source: []const u8, end: usize) bool {
        const rest = source[0 .. find_start(source, end) orelse source.len];
        var tokens: Tokens = .{ .source = rest, .position = end };
        var previous: ?Token = null;
        while (tokens.next()) |token| : (previous = token) {
            if (token.kind == .newline) return false;
            if (has_wrong_quote(rest, previous, token)) return true;
        }
        return false;
    }

    fn hide(call: Call, source: []const u8, hidden: []u8) void {
        if (call.is_broken) return hidden_strings.hide_text(hidden[call.start + 1 .. call.end]);
        var tokens: Tokens = .{ .source = source[0..call.end], .position = call.start };
        while (tokens.next()) |token| hide_text_of(token, source, hidden);
    }
};

fn is_name_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or !std.ascii.isAscii(byte);
}

fn expect_hidden(source: []const u8, expected: []const u8) !void {
    const hidden = try std.testing.allocator.dupe(u8, source);
    defer std.testing.allocator.free(hidden);
    hide_masked_calls(source, hidden, false);
    try std.testing.expectEqualStrings(expected, hidden);
}

test "the strings and the comments in a call of mask" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "f(a = mask(\"b1\"), c = \"d\")", "f(a = mask(\"**\"), c = \"d\")" },
        .{ "mask (text = 'b1' + g('c', d))", "mask (text = '**' + g('*', d))" },
        .{ "mask(\n  \"\"\"b\n(c\"\"\", # d1\n)\ne = \"f\"", "mask(\n  \"\"\"*\n**\"\"\", #***\n)\ne = \"f\"" },
        .{ "mask(mask('a1'), 'b')", "mask(mask('**'), '*')" },
        .{ "# a = mask('b1')\nc = 'd'", "# a = mask('**')\nc = 'd'" },
        .{ "mask(a) + 'b'", "mask(a) + 'b'" },
        .{ "unmask('a')\nmasks('a')\nmask = 'a'\nx['mask']('a')", "unmask('a')\nmasks('a')\nmask = 'a'\nx['mask']('a')" },
        .{ "mask", "mask" },
        .{ "(mask # b1\n('c'))", "(mask # **\n******" },
        .{ "mask \\\n('a')", "mask \\\n('*')" },
        .{ "[mask('a'), 'b'], mask('c')", "[mask('*'), 'b'], mask('*')" },
    }) |case| try expect_hidden(case[0], case[1]);
}

test "a call of mask with a quote too many or too few" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "mask(\"it\"s b1\")\nc = \"d\"", "mask(***** ****\n* * ***" },
        .{ "f(mask(\"a\"b1\"),\n)\nc = 'd'", "f(mask(********\n*\nc = 'd'" },
        .{ "mask(a)b1\")\nc = \"d\"", "mask(******\nc = \"d\"" },
        .{ "[mask(a)b1\"), mask(\"c\")]\nd = 'e'", "[mask(******* **********\nd = 'e'" },
        .{ "mask('a1\n", "mask(***\n" },
        .{ "x = \"a\" b\" + mask(\"c1\")", "x = \"a\" b\" + mask(\"**\")" },
        .{ "x = \"\"\"a\ny = mask(\"\"\"b1\nc\"\"\")", "x = \"\"\"a\ny = mask(\"\"\"**\n*\"\"\")" },
    }) |case| try expect_hidden(case[0], case[1]);
}

test "a call after a broken one on the same line" {
    for ([_][]const u8{
        // The first call is a part of a string.
        "['mask(b), c', mask('''\nd7''' + 1)]\ne",
        // The comment has a quote.
        "[mask('a' # it's\n), mask('''\nb7''' + 1)]\nc",
        "['mask(', mask('''\nb7''')]",
        // The quotes of the next strings look right from inside this one.
        "[\"\"\"\nmask( b\n\"\"\", mask(\"\"\"#a\nb7\"\"\").c]",
    }) |source| {
        const hidden = try std.testing.allocator.dupe(u8, source);
        defer std.testing.allocator.free(hidden);
        hide_masked_calls(source, hidden, false);
        try std.testing.expectEqual(null, std.mem.findScalar(u8, hidden, '7'));
    }
}

test "the text of the call at an offset" {
    const Case = struct { []const u8, ?[]const u8 };
    for ([_]Case{
        .{ "mask(a) + 7", null },
        .{ "7 + mask(a)", null },
        .{ "b + mask(a, 7 (c)) + d", "a, 7 (c)" },
        .{ "mask(a) + mask(b 7) + c", "b 7" },
        .{ "mask(mask(7), a)", "mask(7), a" },
        .{ "mask(a 7\nb", "a 7\nb" },
        // The parentheses are a part of the call.
        .{ "mask(a=]7", null },
    }) |case| {
        const source, const expected = case;
        const text = text_at(source, std.mem.findScalar(u8, source, '7').?);
        if (expected) |known| try std.testing.expectEqualStrings(known, text.?.text(source)) else try std.testing.expectEqual(null, text);
    }
}

test "whether an offset is in a call" {
    // The string has the start of a call, and only the tokens show that it is none.
    const source = "x = 'mask(' + mask(b + 'c') + d\ne = mask(f)";
    for ([_]struct { u8, bool }{ .{ 'x', false }, .{ 'b', true }, .{ 'c', true }, .{ 'd', false }, .{ 'e', false }, .{ 'f', true } }) |case| {
        const name, const expected = case;
        try std.testing.expectEqual(expected, text_at(source, std.mem.findScalar(u8, source, name).?) != null);
    }
}

test "the end of a call can be a part of its text when three quotes are missing" {
    const source = "a = 'b'\nc = mask(\"\"#!/bin/sh\ncase d in e) f1\n\"\"\")";
    var hidden = source.*;
    hide_masked_calls(source, &hidden, true);
    try std.testing.expectEqualStrings("a = 'b'\nc = mask(***********\n**** * ** ** **\n****", &hidden);
}

test "many calls of mask take little time" {
    inline for (.{ "mask(", "mask(a) ", "mask('", "mask(a) # ", "mask # ", "mask(a) \"\"\"", "mask(a\"b\") ", "mask((((\"a\"b" }) |text| {
        const source = text ** 100_000;
        const hidden = try std.testing.allocator.dupe(u8, source);
        defer std.testing.allocator.free(hidden);
        hide_masked_calls(source, hidden, false);
    }
}
