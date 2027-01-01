//! Where the parts write: a terminal, and what each style looks like in it.
const std = @import("std");
const visible_text = @import("visible_text.zig");

const Error = Terminal.SetColorError;
const Terminal = std.Io.Terminal;

/// The role of a text. The colors are the 16 colors of the terminal, so they follow its theme.
pub const Style = enum {
    plain,
    /// The kind of what a title names, such as `aws_vpc`.
    kind,
    /// The same, where a value names it.
    kind_reference,
    /// The name in a title.
    name,
    string,
    /// A number, a boolean or an empty list.
    literal,
    /// The name of a record, such as `Ingress`.
    record,
    /// What a reader can skip: punctuation, the vertical line, and where a file declares something.
    quiet,
    success,
    /// What a reader must look at, but is no mistake.
    warning,
    /// What a reader does not expect, and can leave as it is.
    notice,
    /// A value that another one replaces.
    removed,
    /// What is wrong, and the carets under it.
    failure,
    /// Where something is: a place in a file, or a region.
    place,
    /// The word before a detail of an error, such as `help`.
    label,

    fn colors(style: Style) []const Terminal.Color {
        return switch (style) {
            .plain => &.{},
            .kind => &.{ .bold, .magenta },
            .kind_reference => &.{.magenta},
            .name => &.{.bold},
            .string => &.{.green},
            .literal => &.{.yellow},
            .record => &.{.blue},
            .quiet => &.{.dim},
            .success => &.{.green},
            .warning => &.{.yellow},
            .notice => &.{.blue},
            .removed => &.{.red},
            .failure => &.{ .bold, .red },
            .place => &.{.cyan},
            .label => &.{.bold},
        };
    }
};

pub const Canvas = struct {
    terminal: Terminal,
    /// Whether a vertical line joins the lines of a block. A terminal without colors gets none.
    joins_lines: bool = true,
    /// The style of everything that the canvas gets, or null to keep the style of each part.
    only_style: ?Style = null,

    /// The columns of one level of indentation.
    pub const indent_columns = 4;

    /// A canvas without colors.
    pub fn plain(writer: *std.Io.Writer) Canvas {
        return .{ .terminal = .{ .writer = writer, .mode = .no_color } };
    }

    pub fn has_colors(canvas: Canvas) bool {
        return canvas.terminal.mode != .no_color;
    }

    /// A canvas that writes each part in one style.
    pub fn in_style(canvas: Canvas, style: Style) Canvas {
        var copy = canvas;
        copy.only_style = style;
        return copy;
    }

    /// Writes a text of the program. A text from a file needs `write_quoted`, or `print` with a `VisibleText`.
    pub fn write(canvas: Canvas, style: Style, text: []const u8) Error!void {
        try canvas.print(style, "{s}", .{text});
    }

    pub fn print(canvas: Canvas, part_style: Style, comptime format: []const u8, arguments: anytype) Error!void {
        const style = canvas.only_style orelse part_style;
        for (style.colors()) |color| try canvas.terminal.setColor(color);
        try canvas.terminal.writer.print(format, arguments);
        if (style != .plain) try canvas.terminal.setColor(.reset);
    }

    /// Writes a text from a file in quotes, and escapes what a terminal could obey.
    pub fn write_quoted(canvas: Canvas, style: Style, text: []const u8) Error!void {
        try canvas.print(style, "\"{f}\"", .{visible_text.VisibleText{ .text = text, .context = .quoted }});
    }

    /// Starts a line inside a block.
    pub fn start_line(canvas: Canvas, depth: usize) Error!void {
        std.debug.assert(depth > 0);
        const has_vertical_line = canvas.joins_lines and canvas.has_colors();
        if (has_vertical_line) try canvas.write(.quiet, "│");
        try canvas.terminal.writer.splatByteAll(' ', depth * indent_columns - @intFromBool(has_vertical_line));
    }

    pub fn end_line(canvas: Canvas) Error!void {
        try canvas.terminal.writer.writeByte('\n');
    }
};

test "a color ends after its text, and a text cannot start one" {
    var buffer: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const canvas: Canvas = .{ .terminal = .{ .writer = &writer, .mode = .escape_codes } };
    try canvas.write_quoted(.string, "a\x1b[31m");
    try canvas.write(.plain, "b");
    try std.testing.expectEqualStrings("\x1b[32m\"a\\x1b[31m\"\x1b[0mb", writer.buffered());
}

test "the vertical line takes a column of the indentation" {
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try Canvas.plain(&writer).start_line(2);
    try std.testing.expectEqualStrings("        ", writer.buffered());
    writer = .fixed(&buffer);
    const canvas: Canvas = .{ .terminal = .{ .writer = &writer, .mode = .escape_codes } };
    try canvas.start_line(2);
    try std.testing.expectEqualStrings("\x1b[2m│\x1b[0m       ", writer.buffered());
    writer = .fixed(&buffer);
    try canvas.in_style(.quiet).write(.failure, "a");
    try canvas.in_style(.plain).write(.failure, "b");
    try std.testing.expectEqualStrings("\x1b[2ma\x1b[0mb", writer.buffered());
}
