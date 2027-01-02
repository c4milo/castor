//! Shows how a total divides into parts, such as the results of a comparison.
const std = @import("std");
const Canvas = @import("canvas.zig").Canvas;
const Style = @import("canvas.zig").Style;

const Error = std.Io.Terminal.SetColorError;

/// Each part and its count: `~ 2 different, = 9 unchanged`. With colors, a bar above them shows the share of each part.
pub const Shares = struct {
    /// At least one, and only one for a success. No count is zero.
    parts: []const Part,
    /// The width of the bar.
    columns: usize,
    /// Whether the only part is what a person hopes for. With colors, it then has a check mark in place of its own mark.
    is_success: bool = false,

    pub const Part = struct {
        count: usize,
        /// A character that stands for the part in the lines above the bar.
        mark: []const u8,
        words: []const u8,
        style: Style,
        /// Some of the part that a person must know about: `4 to change (1 stops the instance)`.
        note: ?struct { count: usize, words: []const u8 } = null,
        /// Whether its share of the bar has gaps, so that it differs from another part with the same style.
        is_dashed: bool = false,

        fn write(part: Part, canvas: Canvas, mark: []const u8) Error!void {
            try canvas.write(part.style, mark);
            try canvas.write(.plain, " ");
            try canvas.print(.name, "{d}", .{part.count});
            try canvas.print(.plain, " {s}", .{part.words});
            if (part.note) |note| try canvas.print(part.style, " ({d} {s})", .{ note.count, note.words });
        }

        fn columns_of(part: Part) Error!usize {
            var buffer: [16]u8 = undefined;
            var counter: std.Io.Writer.Discarding = .init(&buffer);
            // A mark has one column, and can have more bytes.
            try part.write(.plain(&counter.writer), "-");
            return @intCast(counter.fullCount());
        }
    };

    const gap = "   ";

    pub fn write(shares: Shares, canvas: Canvas) Error!void {
        if (canvas.has_colors()) {
            try shares.write_bar(canvas);
            try shares.write_counts(canvas);
        } else for (shares.parts, 0..) |part, index| {
            if (index > 0) try canvas.write(.plain, ", ");
            try part.write(canvas, part.mark);
        }
        try canvas.end_line();
    }

    /// A count that does not fit goes to the next line.
    fn write_counts(shares: Shares, canvas: Canvas) Error!void {
        var column: usize = 0;
        for (shares.parts, 0..) |part, index| {
            const columns = try part.columns_of();
            const fits = column + gap.len + columns <= shares.columns;
            if (index > 0) try canvas.write(.plain, if (fits) gap else "\n");
            column = columns + if (fits and index > 0) column + gap.len else 0;
            try part.write(canvas, if (shares.is_success) "✓" else part.mark);
        }
    }

    /// Each part has at least one column, so that a person sees a small one beside a large one.
    fn write_bar(shares: Shares, canvas: Canvas) Error!void {
        var total: usize = 0;
        for (shares.parts) |part| total += part.count;
        const spare_columns = shares.columns -| shares.parts.len;
        var count: usize = 0;
        for (shares.parts) |part| {
            const start = columns_before(spare_columns, count, total);
            count += part.count;
            const columns = 1 + columns_before(spare_columns, count, total) - start;
            for (0..columns) |_| try canvas.write(part.style, if (part.is_dashed) "╌" else "━");
        }
        try canvas.end_line();
    }

    /// The differences of this value add up to `columns`, so the bar always has its full width.
    fn columns_before(columns: usize, count: usize, total: usize) usize {
        return @intCast(@as(u128, columns) * count / total);
    }
};

fn count_bar(shares: Shares) !usize {
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try shares.write_bar(.plain(&writer));
    return std.unicode.utf8CountCodepoints(std.mem.trimEnd(u8, writer.buffered(), "\n"));
}

test "the bar has its full width, and each part has a column" {
    const parts = [_]Shares.Part{
        .{ .count = 1, .mark = "+", .words = "missing", .style = .warning },
        .{ .count = 4095, .mark = "=", .words = "unchanged", .style = .quiet },
        .{ .count = 1, .mark = "~", .words = "different", .style = .failure },
    };
    for ([_]usize{ 3, 10, 80 }) |columns| try std.testing.expectEqual(columns, try count_bar(.{ .parts = &parts, .columns = columns }));
    try std.testing.expectEqual(3, try count_bar(.{ .parts = &parts, .columns = 1 }));
}

test "the bar comes only with colors" {
    var buffer: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const parts = [_]Shares.Part{ .{ .count = 1, .mark = "+", .words = "missing", .style = .warning }, .{ .count = 3, .mark = "=", .words = "unchanged", .style = .quiet } };
    const shares: Shares = .{ .parts = &parts, .columns = 4 };
    try shares.write(.plain(&writer));
    try std.testing.expectEqualStrings("+ 1 missing, = 3 unchanged\n", writer.buffered());
    writer = .fixed(&buffer);
    try shares.write(.{ .terminal = .{ .writer = &writer, .mode = .escape_codes } });
    try std.testing.expectStringEndsWith(writer.buffered(), "\n\x1b[33m+\x1b[0m \x1b[1m1\x1b[0m missing\n\x1b[2m=\x1b[0m \x1b[1m3\x1b[0m unchanged\n");
}

test "a part that does not fit goes to the next line" {
    var buffer: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const parts = [_]Shares.Part{
        .{ .count = 2, .mark = "~", .words = "to change", .style = .plain, .note = .{ .count = 1, .words = "stops the instance" } },
        .{ .count = 3, .mark = "·", .words = "not compared", .style = .plain, .is_dashed = true },
    };
    // The first part has 30 columns, and the second one 16.
    try (Shares{ .parts = &parts, .columns = 48 }).write(.{ .terminal = .{ .writer = &writer, .mode = .escape_codes } });
    try std.testing.expectStringEndsWith(writer.buffered(), "╌\n~ \x1b[1m2\x1b[0m to change (1 stops the instance)\n· \x1b[1m3\x1b[0m not compared\n");
}
