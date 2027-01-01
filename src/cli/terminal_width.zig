//! Finds how many columns and rows castor can fill.
const std = @import("std");

const Io = std.Io;

/// For a file, a pipe, or a terminal that does not say its width.
const default_columns = 80;
const default_rows = 24;
/// A longer line is hard to read.
const columns_max = 100;

/// The columns that castor fills in the terminal behind a file.
pub fn find(io: Io, file: Io.File) usize {
    return @min(find_size(io, file).columns, columns_max);
}

pub const Size = struct { columns: usize, rows: usize };

/// The whole terminal behind a file.
pub fn find_size(io: Io, file: Io.File) Size {
    var size: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
    const default: Size = .{ .columns = default_columns, .rows = default_rows };
    const result = (io.operate(.{ .device_io_control = .{
        .file = file,
        .code = std.posix.T.IOCGWINSZ,
        .arg = &size,
    } }) catch return default).device_io_control;
    if (result < 0) return default;
    return .{ .columns = if (size.col == 0) default_columns else size.col, .rows = if (size.row == 0) default_rows else size.row };
}
