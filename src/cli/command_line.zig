//! The arguments of the commands that run a file.
const std = @import("std");
const apply_disks = @import("apply_disks.zig");
const build_images = @import("build_images.zig");
const castor = @import("castor");
const kernel_cache = @import("io").kernel_cache;
const standard_input = @import("arguments_file.zig").standard_input;

pub const Command = struct {
    /// The Starlark file.
    path: []const u8,
    kind: Kind,
    /// The JSON file with the arguments of `main`, or null to call no function.
    arguments_path: ?[]const u8,
    /// Whether to print JSON Lines and not text.
    is_json: bool,

    pub const Kind = union(enum) {
        show,
        identity,
        build: build_images.Options,
        apply: Apply,
        run: Run,
    };
};

pub const Apply = struct {
    /// Whether to print the changes and make none.
    is_dry_run: bool,
    /// The value of `--root`.
    root_path: ?[]const u8,
    /// The options to build the disks that castor sends to AWS.
    disks: apply_disks.Options,
};

/// Something that castor does once with a host. It is no part of what the files declare.
pub const Run = struct {
    /// The name of the host in the files.
    host: []const u8,
    action: Action,
    /// Whether to restart the host without asking its operating system to stop.
    is_forced: bool,

    pub const Action = enum { boot_iso };
};

const json_option = "--json";
const arguments_option = "--arguments";
const key_option = @import("signing.zig").key_option;
const container_option = "--container-program";
const dry_run_option = "--dry-run";
const force_option = "--force";
const root_option = "--root";

/// The options and the paths of a command, in any order.
const CommandLine = struct {
    kind: std.meta.Tag(Command.Kind),
    /// The file, and then the folder of `build`, or the host and the action of `run`.
    words: [3][]const u8 = undefined,
    words_len: usize = 0,
    arguments_path: ?[]const u8 = null,
    key_path: ?[]const u8 = null,
    root_path: ?[]const u8 = null,
    container_program: ?kernel_cache.ContainerProgram = null,
    is_json: bool = false,
    is_dry_run: bool = false,
    is_forced: bool = false,

    fn words_max(line: *const CommandLine) usize {
        return switch (line.kind) {
            .show, .apply, .identity => 1,
            .build => 2,
            .run => 3,
        };
    }

    /// `castor apply` builds the disks that it sends to AWS.
    fn builds_images(line: *const CommandLine) bool {
        return line.kind == .build or line.kind == .apply;
    }

    /// Takes the first argument, and also its value when it is an option with one. Returns how many it took, or an error
    /// after it has printed what is wrong.
    fn take(line: *CommandLine, arguments: []const []const u8) error{Usage}!usize {
        const argument = arguments[0];
        if (std.mem.eql(u8, argument, arguments_option)) return line.take_arguments_path(arguments[1..]);
        if (line.kind == .apply and std.mem.eql(u8, argument, root_option)) return line.take_root_path(arguments[1..]);
        if (line.builds_images() and std.mem.eql(u8, argument, key_option)) return line.take_key_path(arguments[1..]);
        if (line.builds_images() and std.mem.eql(u8, argument, container_option)) return line.take_container_program(arguments[1..]);
        if (line.flag(argument)) |is_set| {
            is_set.* = true;
            return 1;
        }
        if (line.kind == .apply and std.mem.startsWith(u8, argument, dry_run_option ++ "=")) return refuse_usage("--dry-run takes no value", "");
        if (std.mem.startsWith(u8, argument, "-")) {
            // The text after the name can be a key, as in --secure-boot-key=<text>.
            return refuse_usage("Unknown option: ", argument[0 .. std.mem.findScalar(u8, argument, '=') orelse argument.len]);
        }
        if (line.words_len == line.words_max()) return refuse_usage("Unexpected argument: ", argument);
        line.words[line.words_len] = argument;
        line.words_len += 1;
        return 1;
    }

    /// The option without a value that has this name, if the command has it.
    fn flag(line: *CommandLine, name: []const u8) ?*bool {
        if (line.kind != .build and std.mem.eql(u8, name, json_option)) return &line.is_json;
        if (line.kind == .apply and std.mem.eql(u8, name, dry_run_option)) return &line.is_dry_run;
        if (line.kind == .run and std.mem.eql(u8, name, force_option)) return &line.is_forced;
        return null;
    }

    fn take_arguments_path(line: *CommandLine, rest: []const []const u8) error{Usage}!usize {
        if (line.arguments_path != null) return refuse_usage("Give --arguments only once", "");
        const is_path = rest.len > 0 and (!std.mem.startsWith(u8, rest[0], "-") or std.mem.eql(u8, rest[0], standard_input));
        if (!is_path) return refuse_usage("--arguments needs a JSON file, or - for the standard input", "");
        line.arguments_path = rest[0];
        return 2;
    }

    fn take_root_path(line: *CommandLine, rest: []const []const u8) error{Usage}!usize {
        if (line.root_path != null) return refuse_usage("Give --root only once", "");
        if (rest.len == 0 or std.mem.startsWith(u8, rest[0], "-")) return refuse_usage("--root needs a folder", "");
        line.root_path = rest[0];
        return 2;
    }

    fn take_key_path(line: *CommandLine, rest: []const []const u8) error{Usage}!usize {
        if (line.key_path != null) return refuse_usage("Give --secure-boot-key only once", "");
        if (rest.len == 0 or std.mem.startsWith(u8, rest[0], "-")) return refuse_usage("--secure-boot-key needs the file of a private key", "");
        line.key_path = rest[0];
        return 2;
    }

    fn take_container_program(line: *CommandLine, rest: []const []const u8) error{Usage}!usize {
        if (line.container_program != null) return refuse_usage("Give --container-program only once", "");
        if (rest.len == 0 or std.mem.startsWith(u8, rest[0], "-")) return refuse_usage("--container-program needs docker or podman", "");
        line.container_program = std.meta.stringToEnum(kernel_cache.ContainerProgram, rest[0]) orelse return refuse_usage("--container-program takes docker or podman, and not ", rest[0]);
        return 2;
    }

    fn check_words(line: *const CommandLine) error{Usage}!void {
        if (line.words_len == 0) return refuse_usage(@tagName(line.kind), " needs a file");
        if (line.words_len == line.words_max()) return;
        return if (line.kind == .build) refuse_usage("build needs a folder to write the images into", "") else refuse_usage("run needs the name of a host and an action, such as boot_iso", "");
    }

    fn run_options(line: *const CommandLine) error{Usage}!Run {
        const action = std.meta.stringToEnum(Run.Action, line.words[2]) orelse return refuse_usage("Unknown action: ", line.words[2]);
        return .{ .host = line.words[1], .action = action, .is_forced = line.is_forced };
    }
};

/// The command, or an error after it has printed what is wrong.
pub fn parse(arguments: []const []const u8) error{Usage}!Command {
    if (arguments.len == 0) return refuse_usage("No command", "");
    const kind = std.meta.stringToEnum(std.meta.Tag(Command.Kind), arguments[0]) orelse return refuse_usage("Unknown command: ", arguments[0]);
    var line: CommandLine = .{ .kind = kind };
    var index: usize = 1;
    while (index < arguments.len) index += try line.take(arguments[index..]);
    try line.check_words();
    return .{ .path = line.words[0], .is_json = line.is_json, .arguments_path = line.arguments_path, .kind = switch (kind) {
        .show => .show,
        .identity => .identity,
        .build => .{ .build = .{ .folder = line.words[1], .key = line.key_path, .container_program = line.container_program } },
        .apply => .{ .apply = .{ .is_dry_run = line.is_dry_run, .root_path = line.root_path, .disks = .{ .key = line.key_path, .container_program = line.container_program } } },
        .run => .{ .run = try line.run_options() },
    } };
}

pub fn refuse_usage(first: []const u8, second: []const u8) error{Usage} {
    std.debug.print("castor: {s}{f}\n", .{ first, castor.VisibleText{ .text = second } });
    return error.Usage;
}
