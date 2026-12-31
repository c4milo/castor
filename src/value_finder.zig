//! Finds the place of a wrong value in a file. alondra gives the place of a call. This file goes from there through the
//! arguments, the lists, the dicts and the records that the file writes out.
//!
//! It stops at the first part that the file computes, such as with a variable or a loop. That part has the wrong value in it,
//! so it is a right place too.
const std = @import("std");
const source_tokens = @import("source_tokens.zig");

const Token = source_tokens.Token;
const Tokens = source_tokens.Tokens;

/// The module of castor that has records.
const record_module = "cloud_init";

/// One step from a value to a part of it.
pub const Step = union(enum) {
    /// An argument of a call, also of one that makes a record.
    argument: []const u8,
    key: []const u8,
    index: usize,
};

pub const Range = struct {
    start: usize,
    end: usize,

    fn text(range: Range, source: []const u8) []const u8 {
        return source[range.start..range.end];
    }
};

/// The value at the end of `steps`, from the call whose parenthesis opens at `call`, or the smallest part of the call that
/// has it. `value` is the text that is wrong, when the caller knows it. Null means that the call itself is the best place.
pub fn find_value(source: []const u8, call: usize, steps: []const Step, value: ?[]const u8) ?Range {
    if (steps.len == 0) return null;
    const arguments = group_at(source, call) orelse return null;
    var found = find_item(source, arguments, steps[0]) orelse return null;
    for (steps[1..]) |step| {
        const group = switch (step) {
            .argument => record_arguments(source, found.value),
            .key, .index => whole_group(source, without_parentheses(source, found.value)),
        } orelse return mark(source, found);
        found = find_item(source, group, step) orelse return mark(source, found);
    }
    const wanted = value orelse return mark(source, found);
    if (single_string(source, found.value)) |string| {
        const content = string.string_content(source) orelse return found.value;
        // Another text than the wrong one means that the steps led to another place.
        return if (std.mem.eql(u8, content, wanted)) found.value else null;
    }
    return find_only_string(source, found.value, wanted) orelse mark(source, found);
}

/// The text of the argument `name` of a call, when the file writes it out.
pub fn find_name(source: []const u8, call: usize) ?[]const u8 {
    const item = find_item(source, group_at(source, call) orelse return null, .{ .argument = "name" }) orelse return null;
    return (single_string(source, item.value) orelse return null).string_content(source);
}

/// The first argument of the `load` around `offset`, which is the name of the file.
pub fn find_loaded_file(source: []const u8, offset: usize) ?Range {
    const arguments = group_at(source, find_call(source, offset, "load") orelse return null) orelse return null;
    return (find_item(source, arguments, .{ .index = 0 }) orelse return null).value;
}

/// The parenthesis of the innermost call of `function` around `offset`, or the one at `offset`. Of a name with dots, such as
/// `aws.data.vpc`, this finds the last part, because a file can keep `aws.data` in a variable.
pub fn find_call(source: []const u8, offset: usize, function: []const u8) ?usize {
    var tokens: Tokens = .{ .source = source };
    var previous: ?Token = null;
    var call: ?usize = null;
    const name = function[if (std.mem.findScalarLast(u8, function, '.')) |dot| dot + 1 else 0..];
    while (tokens.next()) |token| : (previous = token) {
        if (token.start > offset) break;
        const before = previous orelse continue;
        if (token.kind != .open or !before.is_name(source, name)) continue;
        const group = group_at(source, token.start) orelse continue;
        if (group.end > offset) call = token.start;
    }
    return call;
}

/// What the carets mark: the whole value when it is on one line, or else its name, or its first word.
fn mark(source: []const u8, found: Item) Range {
    if (std.mem.findScalar(u8, found.value.text(source), '\n') == null) return found.value;
    if (found.name) |name| return name;
    var tokens: Tokens = .{ .source = source, .position = found.value.start };
    const first = tokens.next().?;
    return .{ .start = first.start, .end = if (first.kind == .name) first.end else first.start + 1 };
}

fn single_string(source: []const u8, range: Range) ?Token {
    var tokens: Tokens = .{ .source = source, .position = range.start };
    const token = tokens.next() orelse return null;
    return if (token.kind == .string and token.end == range.end) token else null;
}

/// The one string with this text that is a part of the written-out value, or null when none or more than one is.
fn find_only_string(source: []const u8, range: Range, wanted: []const u8) ?Range {
    var search: StringSearch = .{ .source = source, .wanted = wanted };
    search.look_in(range);
    return if (search.count == 1) search.found else null;
}

/// Looks in lists, dicts and records. A string in another expression, such as in a condition, is not the value.
const StringSearch = struct {
    source: []const u8,
    wanted: []const u8,
    found: Range = undefined,
    count: usize = 0,

    fn look_in(search: *StringSearch, range: Range) void {
        if (single_string(search.source, range)) |string| {
            if (!has_text(string, search.source, search.wanted)) return;
            search.found = range;
            search.count += 1;
            return;
        }
        const group = whole_group(search.source, range) orelse record_arguments(search.source, range) orelse return;
        var items: Items = .{ .source = search.source, .position = group.start + 1, .end = group.end - 1 };
        while (items.next()) |item| {
            if (item.is_loop) return;
            if (item.separator == .colon) search.look_in(item.name.?);
            search.look_in(item.value);
        }
    }
};

/// The group of brackets that opens at `start`, with its brackets.
fn group_at(source: []const u8, start: usize) ?Range {
    var tokens: Tokens = .{ .source = source, .position = start };
    var depth: usize = 0;
    while (tokens.next()) |token| {
        switch (token.kind) {
            .open => depth += 1,
            .close => depth -|= 1,
            else => {},
        }
        if (depth == 0) return if (token.kind == .close) .{ .start = start, .end = token.end } else null;
    }
    return null;
}

/// The group when it is all of the expression, and not a part of one such as `[a] + b`.
fn whole_group(source: []const u8, expression: Range) ?Range {
    const group = group_at(source, expression.start) orelse return null;
    return if (group.end == expression.end) group else null;
}

/// The expression in parentheses that make no tuple, such as `[a]` of `([a])`.
fn without_parentheses(source: []const u8, expression: Range) Range {
    var inner = expression;
    while (source[inner.start] == '(') {
        const group = whole_group(source, inner) orelse break;
        var items: Items = .{ .source = source, .position = group.start + 1, .end = group.end - 1 };
        const item = items.next() orelse break;
        var rest: Tokens = .{ .source = source[0..group.end], .position = item.value.end };
        while (rest.next()) |token| {
            if (token.kind == .comma) return inner;
        }
        inner = item.value;
    }
    return inner;
}

/// The arguments of a record such as `Statement(...)` or `cloud_init.User(...)`. A function of the file can have other
/// parameters than the record that it returns, so the name must be one of castor's, and the file must not give it another
/// meaning.
fn record_arguments(source: []const u8, expression: Range) ?Range {
    var tokens: Tokens = .{ .source = source, .position = expression.start };
    var name = tokens.next() orelse return null;
    if (name.is_name(source, record_module)) {
        if (defines(source, record_module, '.')) return null;
        const dot = tokens.next() orelse return null;
        if (!std.mem.eql(u8, dot.text(source), ".")) return null;
        name = tokens.next() orelse return null;
    } else if (defines(source, name.text(source), '(')) return null;
    if (name.kind != .name or !std.ascii.isUpper(source[name.start])) return null;
    return whole_group(source, .{ .start = name.end, .end = expression.end });
}

/// Whether the file can give this name a meaning of its own: it has the name in another place than before `follower`, after
/// `def`, or in a string, as `load` does.
fn defines(source: []const u8, name: []const u8, follower: u8) bool {
    var tokens: Tokens = .{ .source = source };
    var previous: ?Token = null;
    while (tokens.next()) |token| : (previous = token) {
        if (token.kind == .string and has_text(token, source, name)) return true;
        if (!token.is_name(source, name)) continue;
        const is_use = token.end < source.len and source[token.end] == follower;
        const is_definition = if (previous) |before| before.is_name(source, "def") else false;
        if (!is_use or is_definition) return true;
    }
    return false;
}

fn has_text(string: Token, source: []const u8, text: []const u8) bool {
    return std.mem.eql(u8, string.string_content(source) orelse return false, text);
}

const Item = struct {
    value: Range,
    /// The name of an argument, or the key of an entry.
    name: ?Range = null,
};

/// The part of a group that the step names. Null when the group has none, or when a loop makes its elements.
fn find_item(source: []const u8, group: Range, step: Step) ?Item {
    var items: Items = .{ .source = source, .position = group.start + 1, .end = group.end - 1 };
    var found: ?Item = null;
    var index: usize = 0;
    while (items.next()) |item| : (index += 1) {
        if (item.is_loop) return null;
        const is_wanted = switch (step) {
            .index => |wanted| index == wanted and item.name == null,
            .argument => |wanted| item.name != null and item.separator == .equals and std.mem.eql(u8, item.name.?.text(source), wanted),
            .key => |wanted| item.name != null and item.separator == .colon and has_content(source, item.name.?, wanted),
        };
        if (is_wanted) found = .{ .value = item.value, .name = item.name };
    }
    return found;
}

fn has_content(source: []const u8, key: Range, wanted: []const u8) bool {
    return has_text(single_string(source, key) orelse return false, source, wanted);
}

/// The parts of a group that commas separate.
const Items = struct {
    source: []const u8,
    position: usize,
    end: usize,

    const Part = struct {
        /// Empty until its first token.
        value: Range = .{ .start = 0, .end = 0 },
        name: ?Range = null,
        separator: Token.Kind = .other,
        is_loop: bool = false,

        /// Adds a token that is not in brackets inside the part.
        fn add_outer(part: *Part, source: []const u8, token: Token) void {
            const is_separator = token.kind == .equals or token.kind == .colon;
            if (is_separator and part.name == null and part.value.end > 0) {
                // A copy, because the new part must not overwrite what it reads.
                const name = part.value;
                part.* = .{ .name = name, .separator = token.kind };
                return;
            }
            if (token.is_name(source, "for")) part.is_loop = true;
            part.add(token);
        }

        fn add(part: *Part, token: Token) void {
            if (part.value.end == 0) part.value.start = token.start;
            part.value.end = token.end;
        }
    };

    fn next(items: *Items) ?Part {
        var tokens: Tokens = .{ .source = items.source, .position = items.position };
        var part: Part = .{};
        var depth: usize = 0;
        while (tokens.next()) |token| {
            if (token.start >= items.end or (token.kind == .comma and depth == 0)) break;
            switch (token.kind) {
                .newline, .comment => continue,
                .open => depth += 1,
                .close => depth -= 1,
                else => if (depth == 0) {
                    part.add_outer(items.source, token);
                    continue;
                },
            }
            part.add(token);
        }
        items.position = @min(tokens.position, items.end);
        return if (part.value.end == 0) null else part;
    }
};

fn expect_place(source: []const u8, steps: []const Step, value: ?[]const u8, expected: ?[]const u8) !void {
    const found = find_value(source, std.mem.find(u8, source, "(").?, steps, value);
    if (expected) |text| try std.testing.expectEqualStrings(text, (found orelse return error.TestValueNotFound).text(source)) else try std.testing.expectEqual(null, found);
}

test "a value that the file writes out" {
    const source =
        \\aws_iam_role(
        \\    name = "a", # a, b = "c"
        \\    size = -5,
        \\    zones = ["a", 'b'],
        \\    policy = [
        \\        Statement(actions = ["x"]),
        \\        Statement(
        \\            conditions = {"StringLike": {"aud": ["y"], "sub": ["repo:*"]}},
        \\        ),
        \\    ],
        \\)
    ;
    const second = [_]Step{ .{ .argument = "policy" }, .{ .index = 1 } };
    try expect_place(source, &.{.{ .argument = "name" }}, "a", "\"a\"");
    try expect_place(source, &.{.{ .argument = "name" }}, null, "\"a\"");
    try expect_place(source, &.{.{ .argument = "size" }}, null, "-5");
    try expect_place(source, &.{ .{ .argument = "zones" }, .{ .index = 1 } }, "b", "'b'");
    try expect_place(source, &.{.{ .argument = "zones" }}, null, "[\"a\", 'b']");
    try expect_place(source, &.{.{ .argument = "policy" }}, null, "policy");
    try expect_place(source, &second, null, "Statement");
    try expect_place(source, &(second ++ [_]Step{.{ .argument = "conditions" }}), "repo:*", "\"repo:*\"");
    try expect_place(source, &(second ++ [_]Step{ .{ .argument = "conditions" }, .{ .key = "StringLike" }, .{ .key = "aud" } }), null, "[\"y\"]");
    try std.testing.expectEqualStrings("a", find_name(source, 12).?);
}

test "a value that the file computes" {
    const policy = [_]Step{ .{ .argument = "p" }, .{ .index = 0 }, .{ .argument = "a" } };
    const a: Step = .{ .argument = "a" };
    try expect_place("f(a = b)", &.{a}, null, "b");
    try expect_place("f(a = b)", &.{a}, "c", "b");
    try expect_place("f(a = \"b\" + \"c\")", &.{a}, "bc", "\"b\" + \"c\"");
    try expect_place("f(a = [\"b\"] + c)", &.{ a, .{ .index = 0 } }, null, "[\"b\"] + c");
    try expect_place("f(a = [b for c in d])", &.{ a, .{ .index = 0 } }, "x", "[b for c in d]");
    try expect_place("f(a = {\n\"b\": c})", &.{a}, "x", "a");
    try expect_place("f(p = b)", &policy, null, "b");
    // An escape can stand for the wrong text.
    try expect_place("f(a = \"\\x62\")", &.{a}, "b", "\"\\x62\"");
    // A string that is not the value.
    try expect_place("f(a = \"c\" if d != \"b\" else d)", &.{a}, "b", "\"c\" if d != \"b\" else d");
    try expect_place("f(a = d[\"b\"])", &.{a}, "b", "d[\"b\"]");
    try expect_place("f(a = [d[\"b\"], g(\"b\")])", &.{a}, "b", "[d[\"b\"], g(\"b\")]");
    // A text that is there twice.
    try expect_place("f(a = [\"b\", \"b\"])", &.{a}, "b", "[\"b\", \"b\"]");
    // The function can give its argument to another field, so its call is the place.
    try expect_place("f(p = [g(a = 1)])", &policy, null, "g(a = 1)");
    try expect_place("f(p = [G(a = 1)])", &policy, null, "1");
    try expect_place("f(p = [G(a = 1)])\ndef G(a): pass", &policy, null, "G(a = 1)");
    try expect_place("f(p = [G(a = 1)])\nload(\"x\", \"G\")", &policy, null, "G(a = 1)");
    try expect_place("f(p = [G(a = 1)])\nG = h", &policy, null, "G(a = 1)");
}

test "a call without the value" {
    const a: Step = .{ .argument = "a" };
    try expect_place("f(a = \"b\")", &.{a}, "c", null);
    try expect_place("f(b = 1)", &.{a}, null, null);
    try expect_place("f(**a)", &.{a}, null, null);
    try expect_place("f(a = 1", &.{a}, null, null);
}

test "the call around an offset" {
    const source = "f(a = f(b = 1), c = 2)";
    try std.testing.expectEqual(7, find_call(source, 12, "f"));
    try std.testing.expectEqual(1, find_call(source, 20, "f"));
    try std.testing.expectEqual(7, find_call(source, 7, "f"));
    try std.testing.expectEqual(null, find_call(source, 12, "g"));
    const load = "load(\"a.star\", \"b\")";
    try std.testing.expectEqualStrings("\"a.star\"", find_loaded_file(load, 15).?.text(load));
}
