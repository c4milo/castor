//! Splits a text into lines that fit into a width.
const std = @import("std");
const columns_in = @import("visible_text.zig").columns_in;

/// Gives the lines of a text. A line ends at a space, and at each line end of the text. A word that is longer than a line
/// stays whole, so that a person can copy it.
pub const TextLines = struct {
    /// What `next` has not given yet, or null at the end.
    rest: ?[]const u8,
    columns: usize,

    pub fn next(lines: *TextLines) ?[]const u8 {
        const text = lines.rest orelse return null;
        const line_end = std.mem.findScalar(u8, text, '\n') orelse text.len;
        const length = fitting_length(text[0..line_end], lines.columns);
        lines.rest = if (length == text.len) null else text[length + 1 ..];
        return text[0..length];
    }
};

/// The bytes of the words that fit, of which there is at least one.
fn fitting_length(line: []const u8, columns: usize) usize {
    var fitting: ?usize = null;
    var used: usize = 0;
    var start: usize = 0;
    while (std.mem.findScalarPos(u8, line, start, ' ')) |space| {
        used += columns_in(line[start..space], .line);
        if (used > columns) return fitting orelse space;
        fitting = space;
        // The space takes a column when a word follows it.
        used += 1;
        start = space + 1;
    }
    used += columns_in(line[start..], .line);
    return if (used > columns) fitting orelse line.len else line.len;
}

test "the lines of a text" {
    const Case = struct { []const u8, []const []const u8 };
    for ([_]Case{
        .{ "", &.{""} },
        .{ "one two", &.{"one two"} },
        .{ "one two three", &.{ "one two", "three" } },
        .{ "a\n\nb c", &.{ "a", "", "b c" } },
        .{ "much-too-long a", &.{ "much-too-long", "a" } },
        .{ "a much-too-long", &.{ "a", "much-too-long" } },
        // A letter takes one column, and not one for each byte.
        .{ "ééé ééé é", &.{ "ééé ééé", "é" } },
    }) |case| {
        const text, const expected = case;
        var lines: TextLines = .{ .rest = text, .columns = 7 };
        for (expected) |line| try std.testing.expectEqualStrings(line, lines.next().?);
        try std.testing.expectEqual(null, lines.next());
    }
}
