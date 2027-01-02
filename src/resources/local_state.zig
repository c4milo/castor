//! `LocalState`: keeps the state of a project in a folder of this computer.
const std = @import("std");
const dique = @import("dique");
const path_module = @import("../path.zig");

pub const LocalState = struct {
    /// The folder, from the root folder.
    path: []const u8,

    pub const rules = .{
        .path = dique.Rule{ .format = .{ .is_valid = is_path, .description = "a path that goes down from the root folder, such as .castor" } },
    };
};

fn is_path(text: []const u8) bool {
    return path_module.is_relative(text) and std.mem.findScalar(u8, text, 0) == null;
}
