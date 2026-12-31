//! Shows what is wrong in a file: a short headline, the lines of the file, and how to repair them.
const std = @import("std");
const canvas_module = @import("canvas.zig");
const SourceExcerpt = @import("source_excerpt.zig").SourceExcerpt;
const TextLines = @import("text_lines.zig").TextLines;
const Title = @import("components.zig").Title;
const visible_text = @import("visible_text.zig");
const VisibleText = visible_text.VisibleText;

const Canvas = canvas_module.Canvas;
const Error = std.Io.Terminal.SetColorError;
const Style = canvas_module.Style;

/// A place in a file, as `file:line:column`, which many terminals make a link.
pub const Place = struct {
    file: []const u8,
    /// Zero for the whole file.
    line: usize = 0,
    column: usize = 0,

    fn columns_of(place: Place) usize {
        const name = visible_text.columns_in(place.file, .line);
        return if (place.line == 0) name else name + std.fmt.count(":{d}:{d}", .{ place.line, place.column });
    }

    fn write(place: Place, canvas: Canvas) Error!void {
        if (place.line == 0) return canvas.print(.place, "{f}", .{VisibleText{ .text = place.file }});
        try canvas.print(.place, "{f}:{d}:{d}", .{ VisibleText{ .text = place.file }, place.line, place.column });
    }
};

/// A function that had not returned, and the place that called it.
pub const Call = struct { function: []const u8, place: Place };

pub const ErrorMessage = struct {
    /// What is wrong. It can have several lines, and the first one is the headline.
    text: []const u8,
    place: ?Place = null,
    /// What the file declares there.
    title: ?Title = null,
    excerpt: ?SourceExcerpt = null,
    /// The path to the wrong value, such as `policy[0].conditions`.
    value_path: ?[]const u8 = null,
    /// How to repair it.
    help: ?[]const u8 = null,
    /// The innermost one is the first.
    calls: []const Call = &.{},

    /// Writes an empty line and then the message. `columns` is the width of the terminal.
    pub fn write(message: ErrorMessage, canvas: Canvas, columns: usize) Error!void {
        try canvas.end_line();
        try message.write_text(canvas, columns);
        if (message.place) |place| {
            try canvas.end_line();
            try write_indent(canvas);
            try place.write(canvas);
            if (message.title) |title| {
                // A title that does not fit goes to the next line.
                const width = Canvas.indent_columns + place.columns_of() + 2 + title.columns_of();
                if (width > columns) {
                    try canvas.end_line();
                    try write_indent(canvas);
                } else try canvas.write(.plain, "  ");
                try title.write(canvas);
            }
            try canvas.end_line();
        }
        if (message.excerpt) |excerpt| {
            try canvas.end_line();
            try excerpt.write(canvas, columns);
        }
        if (message.value_path != null or message.help != null) try canvas.end_line();
        if (message.value_path) |path| try write_detail(canvas, columns, "in", path);
        if (message.help) |help| try write_detail(canvas, columns, "help", help);
        if (message.calls.len > 0) try canvas.end_line();
        for (message.calls) |call| {
            try write_indent(canvas);
            try canvas.print(.plain, "{f}", .{VisibleText{ .text = call.function }});
            try canvas.write(.quiet, " called at ");
            try call.place.write(canvas);
            try canvas.end_line();
        }
    }

    fn write_text(message: ErrorMessage, canvas: Canvas, columns: usize) Error!void {
        const headline_end = std.mem.findScalar(u8, message.text, '\n') orelse message.text.len;
        try canvas.write(.failure, "  ✗ ");
        try write_lines(canvas, .failure, columns, message.text[0..headline_end]);
        if (headline_end == message.text.len) return;
        try write_indent(canvas);
        try write_lines(canvas, .plain, columns, message.text[headline_end + 1 ..]);
    }
};

/// Writes a label and its text. The texts of all the labels start at the same column.
fn write_detail(canvas: Canvas, columns: usize, label: []const u8, text: []const u8) Error!void {
    try write_indent(canvas);
    try canvas.write(.label, label);
    try canvas.terminal.writer.splatByteAll(' ', detail_columns - Canvas.indent_columns - label.len);
    try write_lines_at(canvas, .plain, columns, detail_columns, text);
}

const detail_columns = Canvas.indent_columns + 6;

fn write_lines(canvas: Canvas, style: Style, columns: usize, text: []const u8) Error!void {
    try write_lines_at(canvas, style, columns, Canvas.indent_columns, text);
}

/// Writes the lines of a text. The cursor is at `indent` already, and each other line starts there.
fn write_lines_at(canvas: Canvas, style: Style, columns: usize, indent: usize, text: []const u8) Error!void {
    var lines: TextLines = .{ .rest = text, .columns = columns -| indent };
    var is_first = true;
    while (lines.next()) |line| {
        if (!is_first) try canvas.terminal.writer.splatByteAll(' ', indent);
        is_first = false;
        try canvas.print(style, "{f}", .{VisibleText{ .text = line }});
        try canvas.end_line();
    }
}

fn write_indent(canvas: Canvas) Error!void {
    try canvas.terminal.writer.splatByteAll(' ', Canvas.indent_columns);
}

const example: ErrorMessage = .{
    .text = "Any repository can use this role",
    .place = .{ .file = "a.star", .line = 2, .column = 9 },
    .title = .{ .kind = "aws_iam_role", .name = "web" },
    .excerpt = .{ .first_line = 1, .lines = &.{ "f(", "    a = \"*\"" }, .marked_start = 8, .marked_length = 3, .note = "it is open" },
    .value_path = "policy[0].a",
    .help = "Write the name of the owner:\nrepo:octo-org/*",
};

fn expect_message(message: ErrorMessage, mode: std.Io.Terminal.Mode, columns: usize, expected: []const u8) !void {
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try message.write(.{ .terminal = .{ .writer = &writer, .mode = mode } }, columns);
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

test "a message without colors" {
    try expect_message(example, .no_color, 80,
        \\
        \\  ✗ Any repository can use this role
        \\
        \\    a.star:2:9  aws_iam_role "web"
        \\
        \\    1 │ f(
        \\    2 │     a = "*"
        \\      │         ^^^ it is open
        \\
        \\    in    policy[0].a
        \\    help  Write the name of the owner:
        \\          repo:octo-org/*
        \\
    );
}

test "a message with colors has the same words" {
    try expect_message(example, .escape_codes, 80, "\n" ++
        "\x1b[1m\x1b[31m  ✗ \x1b[0m\x1b[1m\x1b[31mAny repository can use this role\x1b[0m\n\n" ++
        "    \x1b[36ma.star:2:9\x1b[0m  \x1b[1m\x1b[35maws_iam_role\x1b[0m \x1b[1m\"web\"\x1b[0m\n\n" ++
        "    \x1b[2m1\x1b[0m\x1b[2m │ \x1b[0mf(\n" ++
        "    \x1b[2m2\x1b[0m\x1b[2m │ \x1b[0m    a = \"*\"\n" ++
        "     \x1b[2m │ \x1b[0m        \x1b[1m\x1b[31m^^^\x1b[0m \x1b[1m\x1b[31mit is open\x1b[0m\n\n" ++
        "    \x1b[1min\x1b[0m    policy[0].a\n" ++
        "    \x1b[1mhelp\x1b[0m  Write the name of the owner:\n          repo:octo-org/*\n");
}

test "a message in a narrow terminal" {
    try expect_message(example, .no_color, 29,
        \\
        \\  ✗ Any repository can use
        \\    this role
        \\
        \\    a.star:2:9
        \\    aws_iam_role "web"
        \\
        \\    1 │ f(
        \\    2 │     a = "*"
        \\      │         ^^^
        \\      │ it is open
        \\
        \\    in    policy[0].a
        \\    help  Write the name of
        \\          the owner:
        \\          repo:octo-org/*
        \\
    );
}

test "a message without a place, and one with calls" {
    try expect_message(.{ .text = "The heap is full" }, .no_color, 80, "\n  ✗ The heap is full\n");
    try expect_message(.{ .text = "no\nmore \x1b[2J", .place = .{ .file = "a.star" }, .calls = &.{.{ .function = "g", .place = .{ .file = "b.star", .line = 1, .column = 2 } }} }, .no_color, 80,
        \\
        \\  ✗ no
        \\    more \x1b[2J
        \\
        \\    a.star
        \\
        \\    g called at b.star:1:2
        \\
    );
}
