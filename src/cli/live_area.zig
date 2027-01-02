//! The last lines of a terminal, which castor draws again and again. What castor prints above them stays.
const std = @import("std");
const castor = @import("castor");

const Writer = std.Io.Writer;

pub const LiveArea = struct {
    writer: *Writer,
    /// The columns of each line of the last drawing.
    widths: [lines_max]usize = undefined,
    lines: usize = 0,

    /// The resources that run at once, an empty line, the bar, the counts, and a line after Ctrl-C.
    pub const lines_max = castor.limits.concurrent_creates_max + 4;

    /// Removes the last drawing. The cursor is then where it started. In a terminal that got narrower, the old lines can take more rows.
    pub fn clear(area: *LiveArea, columns: usize) Writer.Error!void {
        var rows: usize = 0;
        for (area.widths[0..area.lines]) |width| rows += @max(1, std.math.divCeil(usize, width, columns) catch unreachable);
        area.lines = 0;
        if (rows > 0) try area.writer.print("\x1b[{d}F", .{rows});
        // It also removes what the handler of Ctrl-C wrote.
        try area.writer.writeAll("\r\x1b[J");
    }

    /// Writes the lines of `text`, which each end with a line end. It cuts a line that is too long, because a wrapped one would take two
    /// rows. The terminal wraps nothing either, in case a character takes two columns.
    pub fn draw(area: *LiveArea, text: []const u8, columns: usize) Writer.Error!void {
        if (text.len == 0) return;
        try area.writer.writeAll("\x1b[?7l");
        var lines = std.mem.splitScalar(u8, std.mem.cutSuffix(u8, text, "\n") orelse text, '\n');
        while (lines.next()) |line| {
            area.widths[area.lines] = try write_cut(area.writer, line, columns);
            area.lines += 1;
            try area.writer.writeByte('\n');
        }
        try area.writer.writeAll("\x1b[?7h");
    }
};

/// Writes a line with `columns` characters at most, and returns how many it has. The last one is `…` when the line is longer. The
/// sequences for colors take no column, and stay after the cut too.
fn write_cut(writer: *Writer, line: []const u8, columns: usize) Writer.Error!usize {
    const is_cut = count_columns(line) > columns;
    var written: usize = 0;
    var parts: Parts = .{ .rest = line };
    while (parts.next()) |part| {
        if (part[0] == escape) {
            try writer.writeAll(part);
            continue;
        }
        if (written == columns) continue;
        written += 1;
        try writer.writeAll(if (is_cut and written == columns) "…" else part);
    }
    return written;
}

fn count_columns(line: []const u8) usize {
    var columns: usize = 0;
    var parts: Parts = .{ .rest = line };
    while (parts.next()) |part| columns += @intFromBool(part[0] != escape);
    return columns;
}

const escape = '\x1b';

/// The characters of a line, and the sequences for colors, such as `ESC [ 3 1 m`.
const Parts = struct {
    rest: []const u8,

    fn next(parts: *Parts) ?[]const u8 {
        if (parts.rest.len == 0) return null;
        const length = if (parts.rest[0] == escape)
            (std.mem.findScalar(u8, parts.rest, 'm') orelse parts.rest.len - 1) + 1
        else
            @min(parts.rest.len, std.unicode.utf8ByteSequenceLength(parts.rest[0]) catch 1);
        defer parts.rest = parts.rest[length..];
        return parts.rest[0..length];
    }
};

const testing = std.testing;

test "castor goes back over each row of the last drawing" {
    var buffer: [256]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    var area: LiveArea = .{ .writer = &writer };
    try area.clear(80);
    try testing.expectEqualStrings("\r\x1b[J", writer.buffered());
    writer.end = 0;
    try area.draw("\n\x1b[31mabcdef\x1b[0m\n", 80);
    try testing.expectEqualStrings("\x1b[?7l\n\x1b[31mabcdef\x1b[0m\n\x1b[?7h", writer.buffered());
    writer.end = 0;
    // The line of six columns takes two rows in a terminal with four.
    try area.clear(4);
    try testing.expectEqualStrings("\x1b[3F\r\x1b[J", writer.buffered());
    writer.end = 0;
    try area.clear(4);
    try testing.expectEqualStrings("\r\x1b[J", writer.buffered());
}

test "a line that is too long ends with a sign" {
    for ([_]struct { []const u8, usize, []const u8 }{
        .{ "abcdef", 6, "abcdef" },
        .{ "abcdef", 4, "abc…" },
        .{ "\x1b[31m✓ bcd\x1b[0m", 3, "\x1b[31m✓ …\x1b[0m" },
        .{ "", 4, "" },
    }) |case| {
        var buffer: [64]u8 = undefined;
        var writer: Writer = .fixed(&buffer);
        try testing.expectEqual(count_columns(case[2]), try write_cut(&writer, case[0], case[1]));
        try testing.expectEqualStrings(case[2], writer.buffered());
    }
}
