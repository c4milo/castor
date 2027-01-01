//! Refuses the text of a PEM file in an argument. A person can give the text of a private key by mistake, where a name or the
//! path of the key belongs, and then no message and no output may show it.
const std = @import("std");
const has_pem_text = @import("secret_names.zig").has_pem_text;

const problem = "it has the text of a PEM file";
pub const name_reason = problem ++ ". Give a name such as web-server";
pub const path_reason = problem ++ ". Give the path of the file";

/// What castor prints in place of a message with the text of a PEM file.
pub const hidden_message = "A value has the text of a PEM file, and castor does not print it";

/// The arguments with the path of a file on this computer.
const path_names = [_][]const u8{ "file", "files", "rootfs", "uefi_data" };

/// Fails when the text is that of a PEM file. `name` is the argument or the field, or null for an element of a list.
/// `description` says what a valid text is, if the rule of the argument has such words.
pub fn refuse(scope: anytype, name: ?[]const u8, text: []const u8, comptime description: ?[]const u8) @TypeOf(scope).Error!void {
    if (!has_pem_text(text)) return;
    if (std.mem.eql(u8, name orelse "", "name")) return scope.refuse(name, name_reason, .{});
    for (path_names) |path_name| {
        if (std.mem.eql(u8, name orelse "", path_name)) return scope.refuse(name, path_reason, .{});
    }
    return scope.refuse(name, if (description) |valid| problem ++ ". Give " ++ valid else problem, .{});
}
