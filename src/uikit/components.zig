//! The parts that the commands share. Each one is a struct with what it shows, and `write` puts it on a canvas.
const std = @import("std");
const Canvas = @import("canvas.zig").Canvas;
const visible_text = @import("visible_text.zig");
const VisibleText = visible_text.VisibleText;

const Error = std.Io.Terminal.SetColorError;

/// What a block is about, or what a value refers to: `aws_vpc "web"`.
pub const Title = struct {
    kind: []const u8,
    /// Null when the kind has no names.
    name: ?[]const u8,
    is_reference: bool = false,

    pub fn columns_of(title: Title) usize {
        const name = title.name orelse return title.kind.len;
        return title.kind.len + 1 + "\"\"".len + visible_text.columns_of(name);
    }

    pub fn write(title: Title, canvas: Canvas) Error!void {
        try canvas.write(if (title.is_reference) .kind_reference else .kind, title.kind);
        const name = title.name orelse return;
        try canvas.write(.plain, " ");
        try canvas.write_quoted(if (title.is_reference) .plain else .name, name);
    }
};

/// Where a file declares something, as a comment of the file: `# web.star:7`.
pub const Position = struct {
    file: []const u8,
    line: usize,

    pub fn write(position: Position, canvas: Canvas) Error!void {
        try canvas.print(.quiet, "# {f}:{d}", .{ VisibleText{ .text = position.file }, position.line });
    }
};

/// The name of a value, and its equals sign. The keys of one block have the same `columns`, so that their values line up.
pub const Key = struct {
    name: []const u8,
    columns: usize,

    /// The columns of ` = `.
    pub const separator_columns = 3;

    pub fn write(key: Key, canvas: Canvas) Error!void {
        try canvas.write(.plain, key.name);
        try canvas.terminal.writer.splatByteAll(' ', key.columns - key.name.len);
        try canvas.write(.quiet, " = ");
    }
};

/// A number of things: `1 image`, `2 images`.
pub const Count = struct {
    count: usize,
    /// The word for one of them. It takes an `s` for the others.
    noun: []const u8,

    fn write(count: Count, canvas: Canvas) Error!void {
        try canvas.print(.name, "{d}", .{count.count});
        try canvas.print(.plain, " {s}{s}", .{ count.noun, if (count.count == 1) "" else "s" });
    }
};

/// The last line of a command that found no mistake: `10 resources and 1 image`. A check mark says that the files declare
/// something, and all of it is right.
pub const Summary = struct {
    counts: []const Count,

    pub fn write(summary: Summary, canvas: Canvas) Error!void {
        if (canvas.has_colors() and summary.has_things()) try canvas.write(.success, "✓ ");
        for (summary.counts, 0..) |count, index| {
            if (index > 0) try canvas.write(.plain, if (index + 1 == summary.counts.len) " and " else ", ");
            try count.write(canvas);
        }
        try canvas.end_line();
    }

    fn has_things(summary: Summary) bool {
        for (summary.counts) |count| {
            if (count.count > 0) return true;
        }
        return false;
    }
};

test "a summary has a mark only with colors" {
    var buffer: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const summary: Summary = .{ .counts = &.{ .{ .count = 2, .noun = "resource" }, .{ .count = 1, .noun = "image" } } };
    try summary.write(.plain(&writer));
    try std.testing.expectEqualStrings("2 resources and 1 image\n", writer.buffered());
    writer = .fixed(&buffer);
    try summary.write(.{ .terminal = .{ .writer = &writer, .mode = .escape_codes } });
    try std.testing.expectEqualStrings("\x1b[32m✓ \x1b[0m\x1b[1m2\x1b[0m resources and \x1b[1m1\x1b[0m image\n", writer.buffered());
}

test "a summary of nothing has no mark" {
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const summary: Summary = .{ .counts = &.{.{ .count = 0, .noun = "resource" }} };
    try summary.write(.{ .terminal = .{ .writer = &writer, .mode = .escape_codes } });
    try std.testing.expectEqualStrings("\x1b[1m0\x1b[0m resources\n", writer.buffered());
}
