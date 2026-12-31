//! Finds how many columns castor can fill.
const std = @import("std");

const Io = std.Io;

/// For a file, a pipe, or a terminal that does not say its width.
const default_columns = 80;
/// A longer line is hard to read.
const columns_max = 100;

/// The columns of the terminal behind a file.
pub fn find(io: Io, file: Io.File) usize {
    var size: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
    const result = (io.operate(.{ .device_io_control = .{
        .file = file,
        .code = std.posix.T.IOCGWINSZ,
        .arg = &size,
    } }) catch return default_columns).device_io_control;
    return if (result < 0) default_columns else limit(size.col);
}

/// Zero is for a terminal that does not say its width.
fn limit(columns: u16) usize {
    return if (columns == 0) default_columns else @min(columns, columns_max);
}

test "the width that castor fills" {
    for ([_][2]u16{ .{ 0, 80 }, .{ 1, 1 }, .{ 99, 99 }, .{ 101, 100 } }) |case| try std.testing.expectEqual(case[1], limit(case[0]));
}
