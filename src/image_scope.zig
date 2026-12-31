//! Where a check of an image fails, for dique.
const std = @import("std");
const alondra = @import("alondra");
const limits = @import("limits.zig");
const Element = @import("resources/scope.zig").Scope.Element;
const Mistake = @import("mistake.zig").Mistake;
const split_help = @import("message_parts.zig").split_help;

pub const Scope = struct {
    evaluator: *alondra.Evaluator,
    /// The name of the function that the file calls. Each message starts with it.
    function: []const u8,
    /// What the check that fails knows about the mistake.
    mistake: *Mistake,
    element: ?Element = null,

    pub const Error = alondra.Error;
    pub const list_elements_max = limits.list_elements_max;

    pub fn at(scope: Scope, element: Element) Scope {
        return .{ .evaluator = scope.evaluator, .function = scope.function, .mistake = scope.mistake, .element = element };
    }

    pub fn fail(scope: Scope, comptime format: []const u8, arguments: anytype) Error {
        scope.mistake.keep_reason(scope.function, 0, format, arguments);
        return scope.evaluator.fail("{s}: " ++ format, .{scope.function} ++ arguments);
    }

    /// A null name means the element itself.
    pub fn refuse(scope: Scope, name: ?[]const u8, comptime format: []const u8, arguments: anytype) Error {
        const element: Element = scope.element orelse .{ .list = name.? };
        element.add_steps(scope.mistake);
        scope.mistake.keep_reason(scope.function, std.fmt.count("{f}", .{element}), format, arguments);
        return scope.evaluator.fail("{s}: for parameter {f}: " ++ format, .{ scope.function, element } ++ arguments);
    }

    /// Refuses a file of this computer that castor cannot read. The reason has no value of the file.
    pub fn refuse_file(scope: Scope, name: []const u8, path: []const u8, reason: []const u8) Error {
        keep_file(scope.mistake, path, reason);
        return scope.refuse(name, "{s}: {s}", .{ path, reason });
    }

    pub fn refuse_duplicate(scope: Scope, trace: *const alondra.StackTrace) Error {
        const position = trace.call(0).position;
        scope.mistake.headline.print("The {s} at {s}:{d}:{d} has the same name", .{ scope.function, position.file, position.line, position.column });
        return scope.fail("{s}:{d}:{d} already declares one with the same name", .{ position.file, position.line, position.column });
    }

    /// `castor build` writes the ISO image `web` to `web.iso`, and the disk image `web` to `web.img`, so no OCI image can have
    /// that name.
    pub fn refuse_same_file(scope: Scope, name: []const u8, extension: []const u8, trace: *const alondra.StackTrace) Error {
        const position = trace.call(0).position;
        return scope.refuse("name", "castor build writes {s}{s} for this and for what {s}:{d}:{d} declares. Choose another name", .{ name, extension, position.file, position.line, position.column });
    }
};

/// Gives a mistake the headline and the help for a file of this computer that castor cannot read.
pub fn keep_file(mistake: *Mistake, path: []const u8, reason: []const u8) void {
    const problem, const next = split_help(reason);
    if (std.mem.startsWith(u8, problem, "write ")) {
        // This reason says only how to repair the mistake.
        mistake.headline.print("castor cannot use the path {s}", .{path});
        mistake.help.print("W{s}", .{problem[1..]});
        return;
    }
    mistake.headline.print("{s}: {s}", .{ path, problem });
    if (next) |help| mistake.help.print("{s}", .{help});
}
