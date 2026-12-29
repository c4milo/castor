//! What a path in a configuration must be. Each file then has one path only.
const std = @import("std");

/// Whether the path goes down from a folder, with no empty part, no `.` and no `..`.
pub fn is_relative(path: []const u8) bool {
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

/// The same for a path from the root folder.
pub fn is_absolute(path: []const u8) bool {
    return path.len > 0 and path[0] == '/' and is_relative(path[1..]);
}

test "a path has one form" {
    for ([_][]const u8{ "network.star", "cells/network.star", "a..b.star" }) |path| try std.testing.expect(is_relative(path));
    for ([_][]const u8{ "", "/etc/passwd", "../network.star", "cells/../network.star", "./network.star", "cells//network.star" }) |path| try std.testing.expect(!is_relative(path));
    for ([_][]const u8{ "", "/", "bin/web", "/bin/", "/bin/../web" }) |path| try std.testing.expect(!is_absolute(path));
    try std.testing.expect(is_absolute("/bin/web"));
}
