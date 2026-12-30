//! The part of the program that runs `castor fmt`. alondra decides the layout, and this file reads and writes the files.
const std = @import("std");
const alondra = @import("alondra");
const castor = @import("castor");
const source_files = @import("source_files.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const Formatter = struct {
    io: Io,
    gpa: Allocator,
    evaluator: *alondra.Evaluator,
    /// Gets the path of each file that changes, or that must change.
    output: *Io.Writer,
    /// Gets each mistake in a file.
    stderr: Io.Terminal,
    /// Changes nothing.
    is_check: bool,

    /// Formats a file, or each `.star` file in a folder and its subfolders. Returns whether each file is right now.
    pub fn format_path(formatter: Formatter, path: []const u8) !bool {
        const stat = Io.Dir.cwd().statFile(formatter.io, path, .{}) catch |err| return refuse("read", path, err);
        return if (stat.kind == .directory) formatter.format_folder(path) else formatter.format_file(path);
    }

    /// Skips each symbolic link, because it can name a file outside the folder, and each hidden folder, such as `.git`.
    fn format_folder(formatter: Formatter, path: []const u8) !bool {
        var folder = Io.Dir.cwd().openDir(formatter.io, path, .{ .iterate = true }) catch |err| return refuse("read", path, err);
        defer folder.close(formatter.io);
        var walker = try folder.walkSelectively(formatter.gpa);
        defer walker.deinit();
        var is_right = true;
        while (walker.next(formatter.io) catch |err| return refuse("read", path, err)) |entry| {
            if (entry.kind == .directory and entry.basename[0] != '.') {
                walker.enter(formatter.io, entry) catch |err| return refuse("read", path, err);
            }
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".star")) continue;
            const file_path = try Io.Dir.path.join(formatter.gpa, &.{ path, entry.path });
            defer formatter.gpa.free(file_path);
            if (!try formatter.format_file(file_path)) is_right = false;
        }
        return is_right;
    }

    fn format_file(formatter: Formatter, path: []const u8) !bool {
        const limit: Io.Limit = .limited(castor.limits.source_bytes_max + 1);
        const source = Io.Dir.cwd().readFileAlloc(formatter.io, path, formatter.gpa, limit) catch |err| return refuse("read", path, err);
        defer formatter.gpa.free(source);
        var formatted: Io.Writer.Allocating = .init(formatter.gpa);
        defer formatted.deinit();
        // The limit of steps is for each file.
        formatter.evaluator.reset();
        formatter.evaluator.format_source(path, source, &formatted.writer) catch |err| switch (err) {
            error.WriteFailed => return error.OutOfMemory,
            error.Failed => {
                try formatter.evaluator.failure.render(formatter.stderr);
                return false;
            },
        };
        if (std.mem.eql(u8, source, formatted.written())) return true;
        if (!formatter.is_check) rewrite(formatter.io, path, source, formatted.written()) catch |err| return refuse("write", path, err);
        try formatter.output.print("{f}\n", .{castor.VisibleText{ .text = path }});
        return !formatter.is_check;
    }
};

fn refuse(action: []const u8, path: []const u8, err: anyerror) !bool {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    std.debug.print("castor: cannot {s} {f}: {s}\n", .{ action, castor.VisibleText{ .text = path }, source_files.reason(err) });
    return false;
}

/// Writes into the file itself and not into a new one, so that its owner, its permissions and its links stay. When a write
/// fails, such as on a full disk, it tries to write the source back.
fn rewrite(io: Io, path: []const u8, source: []const u8, formatted: []const u8) !void {
    const file = try Io.Dir.cwd().openFile(io, path, .{ .mode = .write_only });
    defer file.close(io);
    errdefer write_content(io, file, source) catch {};
    try write_content(io, file, formatted);
}

fn write_content(io: Io, file: Io.File, content: []const u8) !void {
    try file.writePositionalAll(io, content, 0);
    try file.setLength(io, content.len);
}
