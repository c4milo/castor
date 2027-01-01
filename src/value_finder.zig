//! Finds a text in the part of a file that alondra says is wrong. alondra follows the path that a check gives, and that path
//! can end at a list or a dict with the wrong text somewhere inside it.
const std = @import("std");
const alondra = @import("alondra");
const source_tokens = @import("source_tokens.zig");

const Range = alondra.Range;
const Token = source_tokens.Token;
const Tokens = source_tokens.Tokens;

/// The one string with this text that is a value in the range, or null when none or more than one is.
pub fn find_text(source: []const u8, range: Range, wanted: []const u8) ?Range {
    var values: Strings = .{ .tokens = .{ .source = source[0..range.end], .position = range.start } };
    var found: ?Range = null;
    while (values.next()) |string| {
        if (!std.mem.eql(u8, string.string_content(source) orelse continue, wanted)) continue;
        if (found != null) return null;
        found = range_of(string);
    }
    return found;
}

/// The strings that are whole values in lists, dicts and records. A string in another expression, such as in a condition or in
/// the call of a function, is not the value.
const Strings = struct {
    tokens: Tokens,
    previous: ?Token = null,

    fn next(strings: *Strings) ?Token {
        while (strings.next_token()) |token| {
            const before = strings.previous;
            strings.previous = token;
            if (token.kind == .open and strings.is_computed(before, token)) strings.skip_group();
            if (token.kind == .string and is_edge(before) and is_edge(strings.peek())) return token;
        }
        return null;
    }

    fn next_token(strings: *Strings) ?Token {
        while (strings.tokens.next()) |token| {
            if (token.kind != .newline and token.kind != .comment) return token;
        }
        return null;
    }

    fn peek(strings: *const Strings) ?Token {
        var rest = strings.*;
        return rest.next_token();
    }

    /// Whether the bracket is one of a call or of an index. The name of a record starts with a capital letter.
    fn is_computed(strings: *const Strings, previous: ?Token, bracket: Token) bool {
        const before = previous orelse return false;
        const source = strings.tokens.source;
        return switch (before.kind) {
            .name => source[bracket.start] != '(' or !std.ascii.isUpper(source[before.start]),
            .string, .close => true,
            else => false,
        };
    }

    fn skip_group(strings: *Strings) void {
        var depth: usize = 1;
        while (depth > 0) {
            const token = strings.next_token() orelse return;
            if (token.kind == .open) depth += 1;
            if (token.kind == .close) depth -= 1;
            strings.previous = token;
        }
    }

    /// Whether a value can start after the token, or end before it. Null is an end of the range.
    fn is_edge(token: ?Token) bool {
        return switch ((token orelse return true).kind) {
            .open, .close, .comma, .colon, .equals => true,
            else => false,
        };
    }
};

/// The call whose parenthesis opens at `start`, from the parenthesis to the one that closes it.
pub fn call_at(source: []const u8, start: u32) Range {
    var tokens: Tokens = .{ .source = source, .position = start };
    var depth: usize = 0;
    while (tokens.next()) |token| {
        if (token.kind == .open) depth += 1;
        if (token.kind == .close) depth -|= 1;
        if (depth == 0) break;
    }
    return .{ .start = start, .end = @intCast(tokens.position) };
}

/// The text of the argument `name` of a call, when the file writes it out.
pub fn find_name(source: []const u8, call: Range) ?[]const u8 {
    const value = find_argument(source, call, "name") orelse return null;
    var tokens: Tokens = .{ .source = source, .position = value.start };
    const first = tokens.next().?;
    return if (first.kind == .string and first.end == value.end) first.string_content(source) else null;
}

/// The value that a call writes for the argument at the start of a path such as `ingress[0].cidr_ip`. Null when the argument has
/// no name there, as with `**`.
pub fn find_argument(source: []const u8, call: Range, path: []const u8) ?Range {
    const name = path[0 .. std.mem.findAny(u8, path, ".[") orelse path.len];
    var tokens: Tokens = .{ .source = source[0..call.end], .position = call.start };
    var depth: usize = 0;
    while (tokens.next()) |token| {
        if (token.kind == .open) depth += 1;
        if (token.kind == .close) depth -|= 1;
        if (depth != 1 or !token.is_name(source, name)) continue;
        // The next token can be a bracket, which the loop must count.
        var after = tokens;
        const equals = after.next() orelse return null;
        if (equals.kind == .equals) return value_after(after);
    }
    return null;
}

/// The value from the next token to the comma or the bracket after it.
fn value_after(equals: Tokens) ?Range {
    var tokens = equals;
    var value: ?Range = null;
    var depth: usize = 0;
    while (tokens.next()) |token| {
        if (depth == 0 and (token.kind == .comma or token.kind == .close)) break;
        if (token.kind == .newline or token.kind == .comment) continue;
        if (token.kind == .open) depth += 1;
        if (token.kind == .close) depth -= 1;
        const start = if (value) |known| known.start else range_of(token).start;
        value = .{ .start = start, .end = range_of(token).end };
    }
    return value;
}

/// The name of the file in the last `load` before the offset. alondra gives the place of a name that the file loads.
pub fn find_loaded_file(source: []const u8, offset: u32) ?Range {
    var tokens: Tokens = .{ .source = source };
    var before: [2]?Token = .{ null, null };
    var file: ?Token = null;
    while (tokens.next()) |token| {
        if (token.start > offset) break;
        if (token.kind == .newline or token.kind == .comment) continue;
        const is_load = if (before[0]) |name| name.is_name(source, "load") and before[1].?.kind == .open else false;
        if (is_load and token.kind == .string) file = token;
        before = .{ before[1], token };
    }
    return if (file) |known| range_of(known) else null;
}

/// What the carets mark: the whole value when it is on one line, or else its name in the call, or its first word.
pub fn mark(source: []const u8, call: ?Range, value: Range) Range {
    if (std.mem.findScalar(u8, value.text(source), '\n') == null) return value;
    if (call) |known| if (find_name_before(source, known, value)) |name| return name;
    var tokens: Tokens = .{ .source = source, .position = value.start };
    const first = tokens.next().?;
    return .{ .start = value.start, .end = if (first.kind == .name) @intCast(first.end) else value.start + 1 };
}

/// The name of an argument, or the key of an entry, directly before its value.
fn find_name_before(source: []const u8, call: Range, value: Range) ?Range {
    var tokens: Tokens = .{ .source = source[0..value.start], .position = call.start };
    var name: ?Token = null;
    var last: ?Token = null;
    while (tokens.next()) |token| {
        if (token.kind == .newline or token.kind == .comment) continue;
        name = last;
        last = token;
    }
    const separator = last orelse return null;
    return if (separator.kind == .equals or separator.kind == .colon) range_of(name orelse return null) else null;
}

/// The name of the function in a call whose parenthesis opens at `call`, or the parenthesis when no name is before it.
pub fn name_before(source: []const u8, call: u32) Range {
    const end = std.mem.trimEnd(u8, source[0..call], " \t").len;
    var start = end;
    while (start > 0 and (std.ascii.isAlphanumeric(source[start - 1]) or source[start - 1] == '_')) start -= 1;
    return if (start == end) .{ .start = call, .end = call + 1 } else .{ .start = @intCast(start), .end = @intCast(end) };
}

fn range_of(token: Token) Range {
    return .{ .start = @intCast(token.start), .end = @intCast(token.end) };
}

fn whole(source: []const u8) Range {
    return .{ .start = 0, .end = @intCast(source.len) };
}

test "a text in a value that the file writes out" {
    for ([_][]const u8{
        "\"b\"",                                "[\"a\", \"b\"]",         "{\"k\": {\"a\": [\"x\"], \"c\": [\"b\"]}}",
        "[G(a = \"b\"), c.H(\"x\")]",           "[\n  \"b\", # \"b\"\n]", "{\"b\": c}",
        "[d[\"b\"], g(\"b\", [\"b\"]), \"b\"]",
    }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        try std.testing.expectEqualStrings("\"b\"", find_text(source, whole(source), "b").?.text(source));
    }
    for ([_][]const u8{
        // The file computes the value.
        "b",              "\"b\" + \"c\"",      "\"c\" if d != \"b\" else d", "d[\"b\"]", "[g(\"b\")]", "\"\\x62\"",
        // The text is there twice.
        "[\"b\", \"b\"]", "[\"b\" for c in d]",
    }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        try std.testing.expectEqual(null, find_text(source, whole(source), "b"));
    }
}

test "what the carets mark of a value" {
    const source = "f(a = [\n1], b = 5, c = [G(\n2)], d = {\"e\": [\n3]})";
    for ([_]struct { []const u8, []const u8 }{
        .{ "[\n1]", "a" },
        .{ "5", "5" },
        .{ "G(\n2)", "G" },
        .{ "[\n3]", "\"e\"" },
    }) |case| {
        const value, const expected = case;
        const start: u32 = @intCast(std.mem.find(u8, source, value).?);
        const marked = mark(source, whole(source), .{ .start = start, .end = start + @as(u32, @intCast(value.len)) });
        try std.testing.expectEqualStrings(expected, marked.text(source));
    }
}

test "the file of a load" {
    const source = "load(\"a\", \"b\")\nload(\n  # c\n  \"d\", e = \"f\")";
    for ([_]struct { []const u8, []const u8 }{ .{ "\"b\"", "\"a\"" }, .{ "\"d\"", "\"d\"" }, .{ "\"f\"", "\"d\"" } }) |case| {
        const at, const expected = case;
        const offset: u32 = @intCast(std.mem.find(u8, source, at).?);
        try std.testing.expectEqualStrings(expected, find_loaded_file(source, offset).?.text(source));
    }
}

test "the name of a resource" {
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "f(a = G(name = \"b\"), name = \"c\")", "c" },
        .{ "f(name = \"c\" + d)", null },
        .{ "f(name = c)", null },
        .{ "f(a = name[0], name = \"c\")", "c" },
        .{ "f(a = 1)", null },
        .{ "f(\n  name = # d\n    \"c\"\n)", "c" },
    }) |case| {
        const source, const expected = case;
        const name = find_name(source, whole(source));
        if (expected) |text| try std.testing.expectEqualStrings(text, name.?) else try std.testing.expectEqual(null, name);
    }
}

test "the value of an argument" {
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "f(id = \"a\", b = 1)", "\"a\"" },
        .{ "f(b = G(id = 1), id = {\"c\": [1, 2]} | d)", "{\"c\": [1, 2]} | d" },
        .{ "f(id[0], id =\n  # c\n  e + 1 # f\n)", "e + 1" },
        .{ "f(id = ", null },
        .{ "f(**{\"id\": 1})", null },
        .{ "f(a) + g(id = 1)", null },
    }) |case| {
        const source, const expected = case;
        const value = find_argument(source, call_at(source, 1), "id");
        if (expected) |text| try std.testing.expectEqualStrings(text, value.?.text(source)) else try std.testing.expectEqual(null, value);
    }
}
