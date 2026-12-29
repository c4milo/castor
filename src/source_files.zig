//! Reads the files of a configuration. A file loads another one by its path from the folder of the first file.
const std = @import("std");
const alondra = @import("alondra");
const castor = @import("castor");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const SourceFiles = struct {
    io: Io,
    /// Keeps each source until the program ends.
    arena: Allocator,
    folder: Io.Dir,

    pub const ReadError = Io.Dir.ReadFileAllocError;

    pub fn read(files: *const SourceFiles, path: []const u8) ReadError![]const u8 {
        return files.folder.readFileAlloc(files.io, path, files.arena, .limited(castor.limits.source_bytes_max + 1));
    }

    pub fn loader(files: *SourceFiles) alondra.Loader {
        return .{ .context = files, .find = find };
    }

    /// Returns null when castor cannot load the file. alondra then says only that there is no such module, so this prints
    /// the reason.
    fn find(context: ?*anyopaque, path: []const u8) ?[]const u8 {
        const files: *const SourceFiles = @ptrCast(@alignCast(context.?));
        if (!is_inside(path)) return refuse(path, "a path starts at the folder of the first file, and has no empty part, no \".\" and no \"..\"");
        const is_real = files.is_real_path(path) catch |err| return refuse(path, reason(err));
        if (!is_real) return refuse(path, "a symbolic link is on the path");
        return files.read(path) catch |err| refuse(path, reason(err));
    }

    /// Whether no part of the path is a symbolic link, which could lead out of the folder.
    fn is_real_path(files: *const SourceFiles, path: []const u8) !bool {
        const folder = try files.folder.realPathFileAlloc(files.io, ".", files.arena);
        const file = try files.folder.realPathFileAlloc(files.io, path, files.arena);
        const expected = try std.fs.path.join(files.arena, &.{ folder, path });
        return std.mem.eql(u8, file, expected);
    }
};

fn refuse(path: []const u8, why: []const u8) ?[]const u8 {
    std.debug.print("castor: cannot load {f}: {s}\n", .{ castor.VisibleText{ .text = path }, why });
    return null;
}

/// The words for the error of a file.
pub fn reason(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "there is no such file",
        error.AccessDenied => "the system does not allow it",
        error.IsDir => "it is a folder",
        error.StreamTooLong => std.fmt.comptimePrint("it has more than {d} bytes", .{castor.limits.source_bytes_max}),
        else => @errorName(err),
    };
}

/// Whether the path stays in the folder, and is the only way to write that path. alondra runs a file once for each
/// name, and a second run would declare its resources again.
fn is_inside(path: []const u8) bool {
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

test "a path stays in the folder" {
    for ([_][]const u8{ "network.star", "cells/network.star", "a..b.star" }) |path| try std.testing.expect(is_inside(path));
    for ([_][]const u8{ "", "/etc/passwd", "../network.star", "cells/../network.star", "./network.star", "cells//network.star" }) |path| try std.testing.expect(!is_inside(path));
}

test "a path has no symbolic link" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try temporary.dir.writeFile(io, .{ .sub_path = "a.star", .data = "" });
    try temporary.dir.symLink(io, "a.star", "link.star", .{});
    try temporary.dir.symLink(io, ".", "folder", .{});
    const files: SourceFiles = .{ .io = io, .arena = arena.allocator(), .folder = temporary.dir };
    try std.testing.expect(try files.is_real_path("a.star"));
    for ([_][]const u8{ "link.star", "folder/a.star" }) |path| try std.testing.expect(!try files.is_real_path(path));
}
