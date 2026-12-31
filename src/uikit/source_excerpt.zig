//! Shows lines of a file, with carets under the part that is wrong.
const std = @import("std");
const canvas_module = @import("canvas.zig");
const TextLines = @import("text_lines.zig").TextLines;
const visible_text = @import("visible_text.zig");

const Canvas = canvas_module.Canvas;
const Error = std.Io.Terminal.SetColorError;
const VisibleText = visible_text.VisibleText;

const tab_columns = 4;
const cut_mark = "…";

pub const SourceExcerpt = struct {
    /// The line before the first one of `lines` has the number `first_line - 1`.
    first_line: usize,
    /// The carets are under the last one.
    lines: []const []const u8,
    /// The bytes of the last line before the wrong part, and those of the part.
    marked_start: usize,
    marked_length: usize,
    /// What is wrong with the part, beside the carets.
    note: ?[]const u8 = null,

    /// `columns` is the width of the terminal.
    pub fn write(excerpt: SourceExcerpt, canvas: Canvas, columns: usize) Error!void {
        const last_line = excerpt.first_line + excerpt.lines.len - 1;
        const gutter: Gutter = .{ .digits = std.fmt.count("{d}", .{last_line}) };
        const width = @max(columns -| gutter.columns(), columns_min);
        for (excerpt.lines[0 .. excerpt.lines.len - 1], excerpt.first_line..) |line, number| {
            try gutter.write(canvas, number);
            const shown = keep_start(line, width);
            try write_source(canvas, .plain, shown);
            if (shown.len < line.len) try canvas.write(.quiet, cut_mark);
            try canvas.end_line();
        }
        try gutter.write(canvas, last_line);
        try excerpt.write_marked_line(canvas, gutter, width);
    }

    fn write_marked_line(excerpt: SourceExcerpt, canvas: Canvas, gutter: Gutter, width: usize) Error!void {
        const line = excerpt.lines[excerpt.lines.len - 1];
        const start = @min(excerpt.marked_start, line.len);
        const end = @min(start + excerpt.marked_length, line.len);
        const is_long = columns_of(line) > width;
        // A long line keeps the start of the wrong part, and as much as fits before and after it.
        const before_width = @max(width / 2, width -| columns_of(line[start..])) - 1;
        const before = if (is_long) keep_end(line[0..start], before_width) else line[0..start];
        const indent = columns_of(before) + @intFromBool(before.len < start);
        const marked = if (is_long) keep_start(line[start..end], width - indent) else line[start..end];
        const carets = @max(columns_of(marked), 1);
        const rest = line[start + marked.len ..];
        const after = if (is_long) keep_start(rest, width -| (indent + carets)) else rest;

        if (before.len < start) try canvas.write(.quiet, cut_mark);
        try write_source(canvas, .plain, before);
        try write_source(canvas, .plain, marked);
        try write_source(canvas, .plain, after);
        if (after.len < rest.len) try canvas.write(.quiet, cut_mark);
        try canvas.end_line();

        try gutter.write(canvas, null);
        try canvas.terminal.writer.splatByteAll(' ', indent);
        try canvas.print(.failure, "{s}", .{repeated_carets[0..@min(carets, repeated_carets.len)]});
        try excerpt.write_note(canvas, gutter, indent, carets, width);
    }

    /// Writes the note beside the carets, or below them when it does not fit there.
    fn write_note(excerpt: SourceExcerpt, canvas: Canvas, gutter: Gutter, indent: usize, carets: usize, width: usize) Error!void {
        const note = excerpt.note orelse return canvas.end_line();
        if (indent + carets + 1 + visible_text.columns_in(note, .line) <= width) {
            try canvas.write(.plain, " ");
            try canvas.print(.failure, "{f}", .{VisibleText{ .text = note }});
            return canvas.end_line();
        }
        try canvas.end_line();
        // Under the carets, unless too few columns are left there.
        const start = if (width -| indent >= note_columns_min) indent else 0;
        var lines: TextLines = .{ .rest = note, .columns = width - start };
        while (lines.next()) |line| {
            try gutter.write(canvas, null);
            try canvas.terminal.writer.splatByteAll(' ', start);
            try canvas.print(.failure, "{f}", .{VisibleText{ .text = line }});
            try canvas.end_line();
        }
    }
};

/// The columns that the source has at least, also in a terminal that is too narrow for them.
const columns_min = 20;
/// The columns that a note needs below the carets.
const note_columns_min = 30;
const repeated_carets: [1000]u8 = @splat('^');

/// The numbers of the lines, and a vertical line.
const Gutter = struct {
    /// The digits of the largest number.
    digits: usize,

    const separator = " │ ";

    fn columns(gutter: Gutter) usize {
        return Canvas.indent_columns + gutter.digits + separator.len - 2;
    }

    /// A null number leaves its columns empty.
    fn write(gutter: Gutter, canvas: Canvas, number: ?usize) Error!void {
        const digits = if (number) |known| std.fmt.count("{d}", .{known}) else 0;
        try canvas.terminal.writer.splatByteAll(' ', Canvas.indent_columns + gutter.digits - digits);
        if (number) |known| try canvas.print(.quiet, "{d}", .{known});
        try canvas.write(.quiet, separator);
    }
};

/// Writes a part of a line. A tab becomes spaces, so that the carets are below the right character in each terminal.
fn write_source(canvas: Canvas, style: canvas_module.Style, text: []const u8) Error!void {
    var parts = std.mem.splitScalar(u8, text, '\t');
    try canvas.print(style, "{f}", .{VisibleText{ .text = parts.first() }});
    while (parts.next()) |part| {
        try canvas.terminal.writer.splatByteAll(' ', tab_columns);
        try canvas.print(style, "{f}", .{VisibleText{ .text = part }});
    }
}

/// The columns that `write_source` fills. A wide character, such as a Chinese one, counts as one.
fn columns_of(text: []const u8) usize {
    var columns: usize = 0;
    var rest = text;
    while (rest.len > 0) rest = rest[take_character(rest, &columns)..];
    return columns;
}

/// Adds the columns of the first character, and returns its bytes.
fn take_character(text: []const u8, columns: *usize) usize {
    const length = visible_text.character_length(text);
    columns.* += if (text[0] == '\t') tab_columns else visible_text.columns_in(text[0..length], .line);
    return length;
}

/// The start of the text, up to the characters that fit. One column stays free for the mark of the cut.
fn keep_start(text: []const u8, width: usize) []const u8 {
    if (columns_of(text) <= width) return text;
    var columns: usize = 1;
    var end: usize = 0;
    while (end < text.len) {
        const length = take_character(text[end..], &columns);
        if (columns > width) break;
        end += length;
    }
    return text[0..end];
}

/// The end of the text, from the first character that fits.
fn keep_end(text: []const u8, width: usize) []const u8 {
    const total = columns_of(text);
    var dropped: usize = 0;
    var start: usize = 0;
    while (total - dropped > width) start += take_character(text[start..], &dropped);
    return text[start..];
}

fn expect_excerpt(excerpt: SourceExcerpt, columns: usize, expected: []const u8) !void {
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try excerpt.write(.plain(&writer), columns);
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

test "the numbers of the lines have the same width" {
    try expect_excerpt(.{ .first_line = 9, .lines = &.{ "f(", "    a = 1" }, .marked_start = 8, .marked_length = 1 }, 80,
        \\     9 │ f(
        \\    10 │     a = 1
        \\       │         ^
        \\
    );
}

test "a note that does not fit goes below the carets" {
    const excerpt: SourceExcerpt = .{ .first_line = 1, .lines = &.{"    a = 1"}, .marked_start = 8, .marked_length = 1, .note = "it is a number and not a text of the file" };
    try expect_excerpt(excerpt, 59,
        \\    1 │     a = 1
        \\      │         ^ it is a number and not a text of the file
        \\
    );
    try expect_excerpt(excerpt, 58,
        \\    1 │     a = 1
        \\      │         ^
        \\      │         it is a number and not a text of the file
        \\
    );
    // Too few columns are left under the carets.
    try expect_excerpt(excerpt, 40,
        \\    1 │     a = 1
        \\      │         ^
        \\      │ it is a number and not a text of
        \\      │ the file
        \\
    );
}

test "a long line keeps the wrong part" {
    const line = "a" ** 50 ++ "\"bad\"" ++ "c" ** 50;
    try expect_excerpt(.{ .first_line = 1, .lines = &.{ line, line }, .marked_start = 50, .marked_length = 5 }, 40, "    1 │ " ++ "a" ** 31 ++ "…\n    2 │ …" ++ "a" ** 15 ++ "\"bad\"" ++ "c" ** 10 ++ "…\n      │ " ++ " " ** 16 ++ "^^^^^\n");
    // The wrong part is itself too long.
    const long = "a = \"" ++ "b" ** 100 ++ "\"";
    try expect_excerpt(.{ .first_line = 1, .lines = &.{long}, .marked_start = 4, .marked_length = 102 }, 40, "    1 │ a = \"" ++ "b" ** 26 ++ "…\n      │     " ++ "^" ** 27 ++ "\n");
}

test "the carets are below characters that take other columns" {
    try expect_excerpt(.{ .first_line = 1, .lines = &.{"\té\x1b = 1"}, .marked_start = 7, .marked_length = 1 }, 80, "    1 │     é\\x1b = 1\n      │ " ++ " " ** 12 ++ "^\n");
}

test "the end of a line has a caret" {
    try expect_excerpt(.{ .first_line = 1, .lines = &.{"f("}, .marked_start = 2, .marked_length = 0 }, 80,
        \\    1 │ f(
        \\      │   ^
        \\
    );
}
