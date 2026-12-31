//! The part of the program that runs `castor fmt`. alondra decides the layout, and this file reads and writes the files.
const std = @import("std");
const alondra = @import("alondra");
const castor = @import("castor");
const source_files = @import("io").source_files;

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
    /// The width of the standard error.
    stderr_columns: usize,
    /// Changes nothing.
    is_check: bool,
    /// Gets the new text of one file at a time. Its size is the largest file that castor reads, because castor must be able
    /// to read its own result.
    formatted: *[castor.limits.source_bytes_max]u8,

    /// Formats a file, or each `.star` file in a folder and its subfolders. Returns whether each file is right now.
    pub fn format_path(formatter: Formatter, path: []const u8) !bool {
        const stat = Io.Dir.cwd().statFile(formatter.io, path, .{}) catch |err| return refuse("read", path, err);
        return if (stat.kind == .directory) formatter.format_folder(path) else formatter.format_file(path);
    }

    /// Formats the files in the order of their paths, so that each computer gives the same output.
    fn format_folder(formatter: Formatter, path: []const u8) !bool {
        var arena: std.heap.ArenaAllocator = .init(formatter.gpa);
        defer arena.deinit();
        const paths = formatter.find_files(arena.allocator(), path) catch |err| return refuse("read", path, err);
        std.mem.sort([]const u8, paths, {}, is_before);
        var is_right = true;
        for (paths) |file_path| {
            if (!try formatter.format_file(file_path)) is_right = false;
        }
        return is_right;
    }

    /// Skips each symbolic link, because it can name a file outside the folder, and each hidden folder, such as `.git`.
    fn find_files(formatter: Formatter, arena: Allocator, path: []const u8) ![][]const u8 {
        var folder = try Io.Dir.cwd().openDir(formatter.io, path, .{ .iterate = true });
        defer folder.close(formatter.io);
        var walker = try folder.walkSelectively(formatter.gpa);
        defer walker.deinit();
        var paths: std.ArrayList([]const u8) = .empty;
        while (try walker.next(formatter.io)) |entry| {
            if (entry.kind == .directory and entry.basename[0] != '.') try walker.enter(formatter.io, entry);
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".star")) continue;
            if (paths.items.len == castor.limits.folder_files_max) return error.TooManyFiles;
            try paths.append(arena, try Io.Dir.path.join(arena, &.{ path, entry.path }));
        }
        return paths.items;
    }

    fn format_file(formatter: Formatter, path: []const u8) !bool {
        const limit: Io.Limit = .limited(castor.limits.source_bytes_max + 1);
        const source = Io.Dir.cwd().readFileAlloc(formatter.io, path, formatter.gpa, limit) catch |err| return refuse("read", path, err);
        defer formatter.gpa.free(source);
        var writer: Io.Writer = .fixed(formatter.formatted);
        // The limit of steps is for each file.
        formatter.evaluator.reset();
        formatter.evaluator.format_source(path, source, &writer) catch |err| switch (err) {
            error.WriteFailed => return refuse("format", path, error.ResultTooLong),
            error.Failed => {
                var arena: std.heap.ArenaAllocator = .init(formatter.gpa);
                defer arena.deinit();
                const report: castor.FailureReport = .{ .failure = &formatter.evaluator.failure, .sources = &.{source} };
                try report.write(arena.allocator(), .{ .terminal = formatter.stderr }, formatter.stderr_columns);
                // `refuse` writes without this buffer, and the messages must stay in order.
                try formatter.stderr.writer.flush();
                return false;
            },
        };
        if (std.mem.eql(u8, source, writer.buffered())) return true;
        if (!formatter.is_check) rewrite(formatter.io, path, source, writer.buffered()) catch |err| return refuse("write", path, err);
        try formatter.output.print("{f}\n", .{castor.VisibleText{ .text = path }});
        return !formatter.is_check;
    }
};

fn is_before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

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
