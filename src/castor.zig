//! castor: reads Starlark files that declare the resources of a cloud account.
//!
//! This is the library under the program of `main.zig`. It does no I/O.
const std = @import("std");

pub const Configuration = @import("configuration.zig").Configuration;
pub const limits = @import("limits.zig");
/// Writes what the files declare, for a person to read.
pub const show = @import("show.zig").show;
pub const VisibleText = @import("show.zig").VisibleText;

test {
    std.testing.refAllDecls(@This());
}
