//! Finds a file where three quotes are missing. After such a mistake, the text of the next string looks like code.
const std = @import("std");
const source_tokens = @import("source_tokens.zig");

const Token = source_tokens.Token;
const Tokens = source_tokens.Tokens;

/// The characters of Starlark that can be before a string, and that seldom end a text.
const before_string = "=([{,:+%\\";
/// The characters that can be after a string.
const after_string = "\n,)]}.%+:[*|;=!<>\\";
/// The words of Starlark that can be after a string.
const words_after_string = [_][]const u8{ "and", "else", "for", "if", "in", "not", "or" };
/// The words of Starlark that can be before a string.
const words_before_string = [_][]const u8{ "and", "else", "if", "in", "not", "or", "return" };

/// The starts of the texts that cloud-init reads. In a file, only the first line can start with one, outside a string.
const script_starts = [_][]const u8{ "#!", "#cloud-config" };

/// Whether a string of several lines has no end, or its end looks like the start of the next string, or a script is outside
/// a string. castor does not count the quotes, because two mistakes give an even number.
pub fn has_lost_quote(source: []const u8) bool {
    if (has_half_comment(source)) return true;
    var tokens: Tokens = .{ .source = source };
    while (tokens.next()) |token| {
        if (token.kind == .comment and token.start > 0 and starts_script(token.text(source))) return true;
        if (token.kind != .string) continue;
        const content = content_of_long(token.text(source)) orelse continue;
        const text = content.text orelse return true;
        if (starts_string(text) or is_only_first_line(text) or !ends_value(source[token.end..])) return true;
    }
    return false;
}

/// Whether the first and the last line of a string are comments, and a line between them is not.
fn has_half_comment(source: []const u8) bool {
    var tokens: Tokens = .{ .source = source };
    var is_open = false;
    while (tokens.next()) |token| {
        if (token.kind == .newline) continue;
        if (token.kind != .comment) {
            if (is_open) return true;
            continue;
        }
        const comment = token.text(source);
        const last_quote = @max(std.mem.findLast(u8, comment, "\"\"\"") orelse 0, std.mem.findLast(u8, comment, "'''") orelse 0);
        // A number sign is at the start, so zero stands for a comment without such quotes.
        if (last_quote == 0) continue;
        const code = std.mem.trimEnd(u8, comment[0..last_quote], " \t");
        is_open = std.mem.findScalar(u8, "=([{", code[code.len - 1]) != null;
    }
    return false;
}

/// Whether the text has only the first line of a script, so that the quotes after it come too early.
fn is_only_first_line(text: []const u8) bool {
    return starts_script(text) and std.mem.findScalar(u8, text, '\n') == null and std.mem.find(u8, text, "\\n") == null;
}

fn starts_script(text: []const u8) bool {
    for (script_starts) |start| {
        if (std.mem.startsWith(u8, text, start)) return true;
    }
    return false;
}

/// What is between three quotes. The text is null without the last ones.
const LongContent = struct { text: ?[]const u8 };

/// Null for a string with other quotes.
fn content_of_long(string: []const u8) ?LongContent {
    const quoted = std.mem.trimStart(u8, string, "rRbB");
    const quote = for ([_][]const u8{ "\"\"\"", "'''" }) |quote| {
        if (std.mem.startsWith(u8, quoted, quote)) break quote;
    } else return null;
    if (quoted.len < 2 * quote.len or !std.mem.endsWith(u8, quoted, quote)) return .{ .text = null };
    return .{ .text = quoted[quote.len .. quoted.len - quote.len] };
}

/// Whether the quotes after this text can be the first ones of a string.
fn starts_string(text: []const u8) bool {
    // Only a string of several lines can hold the start of another statement.
    if (std.mem.findScalar(u8, text, '\n') == null) return false;
    for ([_][]const u8{ text, std.mem.trimEnd(u8, text, "rRbB"), without_last_comments(text) }) |start| {
        if (ends_before_string(start)) return true;
    }
    return false;
}

/// The text up to the comment of its last line, or of the line before when it has only a comment.
fn without_last_comments(text: []const u8) []const u8 {
    var end = text.len;
    while (end > 0) {
        const start = if (std.mem.findScalarLast(u8, text[0..end], '\n')) |newline| newline + 1 else 0;
        const line = text[start..end];
        const code = line[0 .. std.mem.findScalar(u8, line, '#') orelse line.len];
        if (std.mem.trim(u8, code, &std.ascii.whitespace).len > 0) return text[0 .. start + code.len];
        end = start -| 1;
    }
    return "";
}

fn ends_before_string(text: []const u8) bool {
    const trimmed = std.mem.trimEnd(u8, text, &std.ascii.whitespace);
    if (trimmed.len == 0) return false;
    if (std.mem.findScalar(u8, before_string, trimmed[trimmed.len - 1]) != null) return true;
    const word = trimmed[if (std.mem.findLastAny(u8, trimmed, " \t\r\n(")) |space| space + 1 else 0..];
    for (words_before_string) |other| {
        if (std.mem.eql(u8, word, other)) return true;
    }
    return false;
}

/// Whether the text after a string can follow it. A number sign directly after the quotes starts a script.
fn ends_value(rest: []const u8) bool {
    const next = std.mem.trimStart(u8, rest, " \t\r");
    if (next.len == 0) return true;
    if (next[0] == '#') return next.len < rest.len;
    if (std.mem.findScalar(u8, after_string, next[0]) != null) return true;
    const word = next[0 .. std.mem.findAny(u8, next, " \t\r\n(") orelse next.len];
    for (words_after_string) |other| {
        if (std.mem.eql(u8, word, other)) return true;
    }
    return false;
}

test "a file with a lost quote" {
    for ([_][]const u8{
        "a = \"\"\"b\nc",
        "a = \"\"\"b\nc = \"\"\"#!d\ne = 5\n",
        "a = '''b\nc = '''\nd\n",
        "a = \"\"\"b\nc = r\"\"\"\nd\n",
        "a = \"\"\"b\nf(\n    \"\"\"\nd\n\"\"\"",
        "a = \"\"\"b\nf( # c\n\"\"\"\nd\n",
        "a = \"\"\"b\nf(\n# c\n\"\"\"\nd\n",
        "a = \"\"\"b\nreturn \"\"\"\nd\n",
        "a = \"\"\"b\r\nc = \"\"\"\r\nd\r\n",
        "a = \"\"\"b\n\"\"\"C.\"\"\"\nd\n\"\"\"",
        "a = \"\"\"b\n\"\"\"#!c\nd",
        "a = #!b\nc\n\"\"\"\nd = #!b\nc\n\"\"\"",
        "a = \"\"\n#!b\nc\n\"\"",
        "a = #cloud-config\nb: c\n",
        "# a = \"\"\"#!b\nexport c\n# \"\"\",\n",
        "# a = \"\"\"\n# b\nexport c\n# \"\"\",\n",
        "a = \"\"\"#!b\"\"\"\nexport c\n",
    }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        try std.testing.expect(has_lost_quote(source));
    }
}

test "a file without a lost quote" {
    for ([_][]const u8{
        "a = \"b\" c",
        "\"\"\"A file.\"\"\"\na = b c",
        "a = \"\"\"=\"\"\"",
        "a = \"\"\"#!b\nserver\"\"\" # c",
        "f(\"\"\"\nb\n\"\"\", '''c\nd''')\na b",
        "a = \"\"\"\n#!b\n\"\"\"\nc d",
        "# Use \"\"\" for text.\na = 5",
        "# Put it between \"\"\" and \"\"\".\na = 5",
        "#!/usr/bin/castor\na = 5",
        "f(a = \"\"\"\nb\n\"\"\" if c else d, e = f(g h))",
        "a = \"\"\"\nb\n\"\"\" != c",
        "a = \"b\" if c else \"\"\"b\"\"\" if d else \"e\"",
        "f(a if b else \"\"\"b\nc\"\"\" else \"d\")",
        "# a = \"\"\"#!b\n# export c\n# \"\"\"\nd = 5",
        "# a = \"\"\"b\"\"\"\nc = 5",
        "a = \"\"\"#!b\\nc\"\"\"",
        "a = \"\"\"\nb %s\n\"\"\" % c\r\n",
    }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        try std.testing.expect(!has_lost_quote(source));
    }
}
