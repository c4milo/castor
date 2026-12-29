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
        return files.folder.readFileAlloc(files.io, path, files.arena, .limited(castor.limits.source_bytes_max));
    }

    pub fn loader(files: *SourceFiles) alondra.Loader {
        return .{ .context = files, .find = find };
    }

    fn find(context: ?*anyopaque, path: []const u8) ?[]const u8 {
        const files: *const SourceFiles = @ptrCast(@alignCast(context.?));
        if (!is_inside(path)) return null;
        return files.read(path) catch |err| {
            // The caller only says that there is no such module.
            if (err != error.FileNotFound) std.debug.print("castor: cannot read {f}: {t}\n", .{ castor.VisibleText{ .text = path }, err });
            return null;
        };
    }
};

/// Whether the path stays in the folder, and is the only way to write that path. alondra runs a file once for each
/// name, and a second run would declare its resources again.
fn is_inside(path: []const u8) bool {
    if (std.mem.findAny(u8, path, "\\:") != null) return false;
    for (path) |byte| {
        if (std.ascii.isControl(byte)) return false;
    }
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

test "a path stays in the folder" {
    for ([_][]const u8{ "network.star", "cells/network.star", "a..b.star" }) |path| try std.testing.expect(is_inside(path));
    for ([_][]const u8{ "", "/etc/passwd", "../network.star", "cells/../network.star", "./network.star", "cells//network.star", "C:network.star", "a\\b", "a\x1b[8m.star", "a\x00.star" }) |path| try std.testing.expect(!is_inside(path));
}
