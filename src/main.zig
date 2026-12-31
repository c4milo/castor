//! The program `castor`.
const std = @import("std");
const aws_client = @import("io").aws_client;
const alondra = @import("alondra");
const castor = @import("castor");
const format_files = @import("cli/format_files.zig");
const image_layout = @import("io").image_layout;
const source_files = @import("io").source_files;
const stdx = @import("stdx");

const Io = std.Io;
const LayerFiles = @import("io").LayerFiles;

const usage =
    \\castor formats Starlark files, shows the AWS resources that a file declares, builds its OCI
    \\images, and compares the resources with those of an AWS emulator.
    \\
    \\Usage:
    \\  castor show <file>             Check the file, and print each resource and image that it declares
    \\  castor build <file> <folder>   Write each image that the file declares into the folder
    \\  castor compare <file>          Print what differs between the file and an AWS emulator
    \\  castor fmt [--check] <path>... Format each file, or each .star file in a folder. With --check, only list them
    \\  castor help                    Print this text
    \\
    \\castor does not call AWS yet. For compare, start an emulator on this computer, and set
    \\AWS_ENDPOINT_URL to its URL, such as http://127.0.0.1:4566, and AWS_SHARED_CREDENTIALS_FILE to a
    \\file with temporary credentials. Set AWS_PROFILE to use a profile other than default.
    \\
;

/// The status of the program when the command line is wrong. A wrong file gives 1.
const usage_status = 2;

pub fn main(init: std.process.Init) !u8 {
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(init.io, &buffer);
    return run(init, &stdout.interface) catch |err| if (err == error.WriteFailed) refuse_output(&stdout) else err;
}

/// Runs the command, and returns the status of the program.
fn run(init: std.process.Init, output: *Io.Writer) !u8 {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    if (asks_for_help(arguments[1..])) {
        try output.writeAll(usage);
        try output.flush();
        return 0;
    }
    const is_done = if (arguments.len > 1 and std.mem.eql(u8, arguments[1], "fmt")) blk: {
        const paths = parse_format(arguments[2..]) orelse return show_usage();
        break :blk try format(init, paths, output);
    } else try run_file(init, parse_command(arguments[1..]) orelse return show_usage(), output);
    try output.flush();
    return if (is_done) 0 else 1;
}

fn show_usage() u8 {
    std.debug.print("\n{s}", .{usage});
    return usage_status;
}

const check_option = "--check";

/// The arguments of `castor fmt`, or null after it has printed what is wrong with them.
fn parse_format(arguments: []const [:0]const u8) ?[]const [:0]const u8 {
    var paths_len: usize = 0;
    for (arguments) |argument| {
        if (std.mem.eql(u8, argument, check_option)) continue;
        if (std.mem.startsWith(u8, argument, "-")) return refuse_format("Unknown option: ", argument);
        paths_len += 1;
    }
    return if (paths_len > 0) arguments else refuse_format("fmt needs a file or a folder", "");
}

fn refuse_format(first: []const u8, second: []const u8) ?[]const [:0]const u8 {
    _ = refuse_usage(first, second);
    return null;
}

/// Formats each path, and returns whether each file is right.
fn format(init: std.process.Init, arguments: []const [:0]const u8, output: *Io.Writer) !bool {
    var is_check = false;
    for (arguments) |argument| {
        if (std.mem.eql(u8, argument, check_option)) is_check = true;
    }
    var evaluator: alondra.Evaluator = undefined;
    try evaluator.init(init.gpa, .{ .heap_bytes = castor.limits.heap_bytes });
    defer evaluator.deinit(init.gpa);
    const formatted = try init.arena.allocator().create([castor.limits.source_bytes_max]u8);
    var buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(init.io, &buffer);
    const formatter: format_files.Formatter = .{
        .io = init.io,
        .gpa = init.gpa,
        .evaluator = &evaluator,
        .output = output,
        .stderr = .{ .writer = &stderr.interface, .mode = try find_mode(init, .stderr()) },
        .is_check = is_check,
        .formatted = formatted,
    };
    var is_right = true;
    for (arguments) |argument| {
        if (std.mem.eql(u8, argument, check_option)) continue;
        if (!try formatter.format_path(argument)) is_right = false;
    }
    return is_right;
}

const Command = struct {
    /// The Starlark file.
    path: []const u8,
    action: Action,

    const Action = union(enum) {
        show,
        compare,
        /// Where to write the images.
        build: []const u8,
    };
};

fn parse_command(arguments: []const []const u8) ?Command {
    if (arguments.len == 0) return refuse_usage("No command", "");
    const action = std.meta.stringToEnum(std.meta.Tag(Command.Action), arguments[0]) orelse return refuse_usage("Unknown command: ", arguments[0]);
    for (arguments[1..]) |argument| {
        if (std.mem.startsWith(u8, argument, "-")) return refuse_usage("Unknown option: ", argument);
    }
    if (arguments.len < 2) return refuse_usage(arguments[0], " needs a file");
    const is_build = action == .build;
    if (is_build and arguments.len < 3) return refuse_usage("build needs a folder to write the images into", "");
    const expected: usize = if (is_build) 3 else 2;
    if (arguments.len > expected) return refuse_usage("Unexpected argument: ", arguments[expected]);
    return .{ .path = arguments[1], .action = switch (action) {
        .show => .show,
        .compare => .compare,
        .build => .{ .build = arguments[2] },
    } };
}

fn refuse_usage(first: []const u8, second: []const u8) ?Command {
    std.debug.print("castor: {s}{f}\n", .{ first, castor.VisibleText{ .text = second } });
    return null;
}

/// Reports that the output is not complete. A reader such as `head` ends early on purpose, and gets no message.
fn refuse_output(stdout: *const Io.File.Writer) u8 {
    const err = stdout.err orelse error.WriteFailed;
    if (err != error.BrokenPipe) std.debug.print("castor: cannot write the output: {s}\n", .{source_files.reason(err)});
    return 1;
}

fn asks_for_help(arguments: []const []const u8) bool {
    if (arguments.len > 0 and std.mem.eql(u8, arguments[0], "help")) return true;
    for (arguments) |argument| {
        if (std.mem.eql(u8, argument, "--help") or std.mem.eql(u8, argument, "-h")) return true;
    }
    return false;
}

/// Runs the file, and then does what the command says, or prints what is wrong. Returns whether all of it was right.
fn run_file(init: std.process.Init, command: Command, output: *Io.Writer) !bool {
    const folder_path = std.fs.path.dirname(command.path) orelse ".";
    const file_name = std.fs.path.basename(command.path);
    var folder = Io.Dir.cwd().openDir(init.io, folder_path, .{}) catch |err| return refuse_file(command.path, err);
    defer folder.close(init.io);
    const arena = init.arena.allocator();
    var files: source_files.SourceFiles = .{ .io = init.io, .arena = arena, .folder = folder, .folder_path = folder_path };
    const source = files.read(file_name) catch |err| return refuse_file(command.path, err);
    const random: std.Random.IoSource = .{ .io = init.io };
    var layers: LayerFiles = .{ .sources = &files, .crypto = stdx.crypto.init(.detect(), random.interface()) };

    var configuration: castor.Configuration = undefined;
    try configuration.init(init.gpa, .{ .loader = files.loader(), .file_reader = layers.reader(), .printer = .{ .write = print } });
    defer configuration.deinit(init.gpa);
    configuration.run(file_name, source) catch {
        try write_failure(init, &configuration);
        return false;
    };
    switch (command.action) {
        .show => try castor.show(&configuration, .{ .writer = output, .mode = try find_mode(init, .stdout()) }),
        .compare => return compare(init, &configuration, layers.crypto, output),
        .build => |path| {
            const images = configuration.images.entries.items;
            if (images.len > 0) return build_images(&layers, images, path, output);
            std.debug.print("castor: {f} declares no image. Declare one with oci_image\n", .{castor.VisibleText{ .text = command.path }});
            return false;
        },
    }
    return true;
}

/// Compares the resources with those of the emulator, and prints what differs. Returns whether castor could compare them.
fn compare(init: std.process.Init, configuration: *const castor.Configuration, crypto: stdx.crypto.Context, output: *Io.Writer) !bool {
    const options = aws_client.AwsClient.Options.from_environment(init.environ_map, crypto) catch |err| return refuse_comparison(aws_client.reason(err));
    if (configuration.resources.accounts.items.len > 1) return refuse_comparison("the files name more than one account, and castor can compare only one");
    var client: aws_client.AwsClient = undefined;
    try client.init(init.gpa, init.io, options);
    defer client.deinit(init.gpa);
    var comparison: castor.Comparison = try .init(init.gpa);
    defer comparison.deinit(init.gpa);
    comparison.run(&configuration.resources, &client) catch |err| {
        if (comparison.same_name) |same_name| return refuse_same_name(init.io, configuration, same_name);
        if (err != error.ServiceError) return refuse_comparison(aws_client.reason(err));
        const answer = client.service_error;
        std.debug.print("castor: cannot compare: the emulator answered with the status {d}", .{answer.status});
        // A proxy, or moto for a wrong signature, answers without an error in the form of EC2.
        if (answer.code.len > 0) std.debug.print(" and {f}: {f}", .{ castor.VisibleText{ .text = answer.code }, castor.VisibleText{ .text = answer.message } });
        std.debug.print("\n", .{});
        return false;
    };
    try castor.show_comparison(configuration, &comparison, output);
    return true;
}

fn refuse_comparison(reason: []const u8) bool {
    std.debug.print("castor: cannot compare: {s}\n", .{reason});
    return false;
}

fn refuse_same_name(io: Io, configuration: *const castor.Configuration, same_name: castor.Comparison.SameName) !bool {
    var buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(io, &buffer);
    try stderr.interface.writeAll("castor: cannot compare: ");
    try castor.show_same_name(configuration, same_name, &stderr.interface);
    try stderr.interface.flush();
    return false;
}

/// Writes each image into a folder with its name, and prints its digest and that folder.
fn build_images(layers: *LayerFiles, images: []const castor.Image, path: []const u8, output: *Io.Writer) !bool {
    for (images) |*image| {
        const image_path = try std.fs.path.join(layers.sources.arena, &.{ path, image.declaration.name });
        build_image(layers, image, path) catch |err| {
            refuse_image(layers, image_path, err);
            return false;
        };
        try output.print("{s}  {f}\n", .{ image.digest.text(), castor.VisibleText{ .text = image_path } });
    }
    return true;
}

fn build_image(layers: *LayerFiles, image: *const castor.Image, path: []const u8) !void {
    const io = layers.sources.io;
    // This path comes from the command line, so a symbolic link in it is the choice of the person.
    var images = try Io.Dir.cwd().createDirPathOpen(io, path, .{});
    defer images.close(io);
    var folder = try image_layout.open_folder(io, images, image.declaration.name);
    defer folder.close(io);
    try image_layout.write(layers, image, folder);
}

fn refuse_image(layers: *const LayerFiles, path: []const u8, err: anyerror) void {
    if (err == error.Refused) {
        const refusal = layers.refusal;
        return std.debug.print("castor: cannot read {f}: {s}\n", .{ castor.VisibleText{ .text = refusal.path }, refusal.reason });
    }
    std.debug.print("castor: cannot write {f}: {s}\n", .{ castor.VisibleText{ .text = path }, source_files.reason(err) });
}

fn refuse_file(path: []const u8, err: anyerror) bool {
    std.debug.print("castor: cannot read {f}: {s}\n", .{ castor.VisibleText{ .text = path }, source_files.reason(err) });
    return false;
}

fn write_failure(init: std.process.Init, configuration: *const castor.Configuration) !void {
    var buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(init.io, &buffer);
    try configuration.evaluator.failure.render(.{ .writer = &stderr.interface, .mode = try find_mode(init, .stderr()) });
    try stderr.interface.flush();
}

/// Whether what castor writes to the file has colors. An empty variable counts as one that is not set.
fn find_mode(init: std.process.Init, file: Io.File) !Io.Terminal.Mode {
    const force = init.environ_map.get("CLICOLOR_FORCE") orelse "";
    const is_forced = force.len > 0 and !std.mem.eql(u8, force, "0");
    const no_color = init.environ_map.get("NO_COLOR") orelse "";
    // The terminal of an editor, for example, can show no colors.
    const is_dumb = std.mem.eql(u8, init.environ_map.get("TERM") orelse "", "dumb");
    return .detect(init.io, file, no_color.len > 0 or (is_dumb and !is_forced), is_forced);
}

/// What a file prints goes to the standard error, so that the standard output has only what the command writes.
fn print(_: ?*anyopaque, line: []const u8) void {
    std.debug.print("{f}\n", .{castor.VisibleText{ .text = line, .context = .printed }});
}

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
}
