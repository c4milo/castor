//! The program `castor`.
const std = @import("std");
const aws_client = @import("io").aws_client;
const alondra = @import("alondra");
const castor = @import("castor");
const ArgumentsFile = @import("cli/arguments_file.zig").ArgumentsFile;
const standard_input = @import("cli/arguments_file.zig").standard_input;
const format_files = @import("cli/format_files.zig");
const image_layout = @import("io").image_layout;
const iso_file = @import("io").iso_file;
const source_files = @import("io").source_files;
const stdx = @import("stdx");

const Io = std.Io;
const LayerFiles = @import("io").LayerFiles;
const Reporter = @import("cli/reporter.zig").Reporter;

const terminal_width = @import("cli/terminal_width.zig");

/// Leaves the TLS of Zig out of the program, because it also accepts a key exchange that is not post-quantum.
pub const std_options: std.Options = .{ .http_disable_tls = true };

const usage =
    \\castor formats Starlark files, shows the resources of AWS and CoreWeave that a file declares,
    \\builds its OCI images and ISO images, and compares the resources of AWS with those of an emulator.
    \\
    \\Usage:
    \\  castor show [--json] <file>    Check the file, and print each resource and image that it declares
    \\  castor build [--secure-boot-key <key file>] <file> <folder>
    \\                                 Write each image that the file declares into the folder. An ISO image
    \\                                 needs the private key of its certificate, a PEM file
    \\  castor apply --dry-run [--json] <file>
    \\                                 Print what differs between the file and an AWS emulator, and change nothing.
    \\                                 castor cannot change a resource yet, so apply needs this option
    \\  castor fmt [--check] <path>... Format each file, or each .star file in a folder. With --check, only list them
    \\  castor help                    Print this text
    \\
    \\show, build and apply also take --arguments <values.json>. castor then calls the function main of the file,
    \\with the members of the JSON object in values.json as its arguments. For the standard input, write - as the path.
    \\
    \\With --json, show and apply print JSON Lines: one JSON object on each line, for a program to read.
    \\
    \\castor does not call AWS yet. For apply, start an emulator on this computer, and set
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
    check_pem_text(arguments[1..]) catch return show_usage();
    const is_done = if (arguments.len > 1 and std.mem.eql(u8, arguments[1], "fmt")) blk: {
        const paths = parse_format(arguments[2..]) catch return show_usage();
        break :blk try format(init, paths, output);
    } else try run_file(init, parse_command(arguments[1..]) catch return show_usage(), output);
    try output.flush();
    return if (is_done) 0 else 1;
}

/// Refuses the text of a private key in place of its path, because the other messages show the arguments.
fn check_pem_text(arguments: []const []const u8) error{Usage}!void {
    for (arguments) |argument| {
        if (castor.has_pem_text(argument)) return refuse_usage("An argument has the text of a PEM file. Give the path of the file", "");
    }
}

fn show_usage() u8 {
    std.debug.print("\n{s}", .{usage});
    return usage_status;
}

const check_option = "--check";
const json_option = "--json";
const dry_run_option = "--dry-run";
const arguments_option = "--arguments";
const key_option = "--secure-boot-key";

/// The arguments of `castor fmt`, or an error after it has printed what is wrong with them.
fn parse_format(arguments: []const [:0]const u8) error{Usage}![]const [:0]const u8 {
    var paths_len: usize = 0;
    for (arguments) |argument| {
        if (std.mem.eql(u8, argument, check_option)) continue;
        if (std.mem.startsWith(u8, argument, "-")) return refuse_usage("Unknown option: ", argument);
        paths_len += 1;
    }
    return if (paths_len > 0) arguments else refuse_usage("fmt needs a file or a folder", "");
}

/// Formats each path, and returns whether each file is right.
fn format(init: std.process.Init, arguments: []const [:0]const u8, output: *Io.Writer) !bool {
    var is_check = false;
    for (arguments) |argument| {
        if (std.mem.eql(u8, argument, check_option)) is_check = true;
    }
    var evaluator: alondra.Evaluator = undefined;
    try evaluator.init(init.gpa, .{ .heap_bytes = castor.limits.heap_bytes, .steps_max = castor.limits.steps_max });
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
        .stderr_columns = terminal_width.find(init.io, .stderr()),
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
    /// The JSON file with the arguments of `main`, or null to call no function.
    arguments_path: ?[]const u8,
    /// Whether to print JSON Lines and not text.
    is_json: bool,

    const Action = union(enum) {
        show,
        /// Only a dry run, because castor cannot change a resource yet.
        apply,
        build: Build,
    };
};

const Build = struct {
    /// Where to write the images.
    folder: []const u8,
    /// The private key that signs the ISO images, or null.
    key: ?[]const u8,
};

/// The options and the paths of `show`, `build` and `apply`, in any order.
const CommandLine = struct {
    action: std.meta.Tag(Command.Action),
    paths: [2][]const u8 = undefined,
    paths_len: usize = 0,
    arguments_path: ?[]const u8 = null,
    key_path: ?[]const u8 = null,
    is_json: bool = false,
    is_dry_run: bool = false,

    fn paths_max(line: *const CommandLine) usize {
        return if (line.action == .build) 2 else 1;
    }

    /// Takes the first argument, and also its value when it is an option with one. Returns how many it took, or an error
    /// after it has printed what is wrong.
    fn take(line: *CommandLine, arguments: []const []const u8) error{Usage}!usize {
        const argument = arguments[0];
        if (std.mem.eql(u8, argument, arguments_option)) return line.take_arguments_path(arguments[1..]);
        if (line.action == .build and std.mem.eql(u8, argument, key_option)) return line.take_key_path(arguments[1..]);
        if (line.action != .build and std.mem.eql(u8, argument, json_option)) {
            line.is_json = true;
            return 1;
        }
        if (line.action == .apply and std.mem.eql(u8, argument, dry_run_option)) {
            line.is_dry_run = true;
            return 1;
        }
        if (line.action == .apply and std.mem.startsWith(u8, argument, dry_run_option ++ "=")) return refuse_usage("--dry-run takes no value", "");
        if (std.mem.startsWith(u8, argument, "-")) {
            // The text after the name can be a key, as in --secure-boot-key=<text>.
            return refuse_usage("Unknown option: ", argument[0 .. std.mem.findScalar(u8, argument, '=') orelse argument.len]);
        }
        if (line.paths_len == line.paths_max()) return refuse_usage("Unexpected argument: ", argument);
        line.paths[line.paths_len] = argument;
        line.paths_len += 1;
        return 1;
    }

    fn take_arguments_path(line: *CommandLine, rest: []const []const u8) error{Usage}!usize {
        if (line.arguments_path != null) return refuse_usage("Give --arguments only once", "");
        const is_path = rest.len > 0 and (!std.mem.startsWith(u8, rest[0], "-") or std.mem.eql(u8, rest[0], standard_input));
        if (!is_path) return refuse_usage("--arguments needs a JSON file, or - for the standard input", "");
        line.arguments_path = rest[0];
        return 2;
    }

    fn take_key_path(line: *CommandLine, rest: []const []const u8) error{Usage}!usize {
        if (line.key_path != null) return refuse_usage("Give --secure-boot-key only once", "");
        if (rest.len == 0 or std.mem.startsWith(u8, rest[0], "-")) return refuse_usage("--secure-boot-key needs the file of a private key", "");
        line.key_path = rest[0];
        return 2;
    }
};

fn parse_command(arguments: []const []const u8) error{Usage}!Command {
    if (arguments.len == 0) return refuse_usage("No command", "");
    const action = std.meta.stringToEnum(std.meta.Tag(Command.Action), arguments[0]) orelse return refuse_usage("Unknown command: ", arguments[0]);
    var line: CommandLine = .{ .action = action };
    var index: usize = 1;
    while (index < arguments.len) index += try line.take(arguments[index..]);
    if (action == .apply and !line.is_dry_run) return refuse_usage("apply cannot change a resource yet. Give --dry-run to print what differs", "");
    if (line.paths_len == 0) return refuse_usage(arguments[0], " needs a file");
    if (line.paths_len < line.paths_max()) return refuse_usage("build needs a folder to write the images into", "");
    return .{ .path = line.paths[0], .is_json = line.is_json, .arguments_path = line.arguments_path, .action = switch (action) {
        .show => .show,
        .apply => .apply,
        .build => .{ .build = .{ .folder = line.paths[1], .key = line.key_path } },
    } };
}

fn refuse_usage(first: []const u8, second: []const u8) error{Usage} {
    std.debug.print("castor: {s}{f}\n", .{ first, castor.VisibleText{ .text = second } });
    return error.Usage;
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
    const reporter: Reporter = .{
        .io = init.io,
        .gpa = init.gpa,
        .output = .{ .writer = output, .mode = try find_mode(init, .stdout()) },
        .stderr_mode = try find_mode(init, .stderr()),
        .stderr_columns = terminal_width.find(init.io, .stderr()),
        .json = if (command.is_json) .{ .writer = output, .folder_path = folder_path } else null,
    };
    var folder = Io.Dir.cwd().openDir(init.io, folder_path, .{}) catch |err| return reporter.refuse_file(command.path, source_files.reason(err));
    defer folder.close(init.io);
    const arena = init.arena.allocator();
    var files: source_files.SourceFiles = .{ .io = init.io, .arena = arena, .folder = folder, .folder_path = folder_path };
    const source = files.read_source(file_name) catch |err| return reporter.refuse_file(command.path, source_files.reason(err));
    const random: std.Random.IoSource = .{ .io = init.io };
    var layers: LayerFiles = .{ .sources = &files, .crypto = stdx.crypto.init(.detect(), random.interface()) };

    var configuration: castor.Configuration = undefined;
    try configuration.init(init.gpa, .{ .loader = files.loader(), .file_reader = layers.reader(), .printer = .{ .write = print } });
    defer configuration.deinit(init.gpa);
    if (!try run_source(init, command, source, &configuration, &files, reporter)) return false;
    // Without this, the output of a run that lost the option looks complete.
    const skips_main = command.arguments_path == null and configuration.defines_main and declares_nothing(&configuration);
    if (skips_main) std.debug.print("castor: {f} declares nothing. It has a function main, which castor calls only with --arguments <values.json>\n", .{castor.VisibleText{ .text = command.path }});
    switch (command.action) {
        .show => try reporter.show(&configuration),
        .apply => return compare(init, &configuration, layers.crypto, reporter),
        .build => |options| {
            if (configuration.images.entries.items.len > 0) return build(init.gpa, &layers, &configuration, options, output);
            if (!skips_main) std.debug.print("castor: {f} declares no image. Declare one with oci_image\n", .{visible(command.path)});
            return false;
        },
    }
    return true;
}

fn declares_nothing(configuration: *const castor.Configuration) bool {
    return configuration.resources.entries.items.len == 0 and configuration.images.entries.items.len == 0;
}

/// Runs the source of the file, and calls `main` when the command has arguments for it. Returns whether all of it was right.
fn run_source(init: std.process.Init, command: Command, source: []const u8, configuration: *castor.Configuration, files: *source_files.SourceFiles, reporter: Reporter) !bool {
    const file_name = std.fs.path.basename(command.path);
    const path = command.arguments_path orelse {
        configuration.run(file_name, source) catch return reporter.refuse_configuration(configuration, files);
        return true;
    };
    var file: ArgumentsFile = .{ .arena = files.arena, .evaluator = &configuration.evaluator };
    const arguments = file.read(init.io, path) catch |err| switch (err) {
        error.Refused => return reporter.refuse_file(path, file.reason),
        error.OutOfMemory => return err,
    };
    configuration.call(file_name, source, "main", arguments) catch return reporter.refuse_configuration(configuration, files);
    return true;
}

/// Compares the resources with those of the emulator, and prints what differs. Returns whether castor could compare them.
fn compare(init: std.process.Init, configuration: *const castor.Configuration, crypto: stdx.crypto.Context, reporter: Reporter) !bool {
    var comparison: castor.Comparison = try .init(init.gpa);
    defer comparison.deinit(init.gpa);
    const resources = &configuration.resources;
    // Such resources are all of another provider than AWS, so no emulator is necessary.
    if (resources.providers.aws.accounts.items.len == 0 and resources.entries.items.len > 0) {
        comparison.skip(resources);
        try reporter.show_comparison(configuration, &comparison);
        return true;
    }
    const options = aws_client.AwsClient.Options.from_environment(init.environ_map, crypto) catch |err| return reporter.refuse_comparison(aws_client.reason(err));
    if (resources.providers.aws.accounts.items.len > 1) return reporter.refuse_comparison("the files name more than one account, and castor can compare only one");
    var client: aws_client.AwsClient = undefined;
    try client.init(init.gpa, init.io, options);
    defer client.deinit(init.gpa);
    comparison.run(resources, &client) catch |err| {
        if (comparison.same_name) |same_name| return reporter.refuse_same_name(configuration, same_name);
        if (err != error.ServiceError) return reporter.refuse_comparison(aws_client.reason(err));
        return reporter.refuse_answer(client.service_error);
    };
    try reporter.show_comparison(configuration, &comparison);
    return true;
}

/// Checks the key before the first write, because a build with a wrong key would leave only some of the images.
fn build(gpa: std.mem.Allocator, layers: *LayerFiles, configuration: *const castor.Configuration, options: Build, output: *Io.Writer) !bool {
    const images = configuration.images.entries.items;
    const isos = configuration.isos.entries.items;
    if (isos.len == 0) {
        if (options.key == null) return build_images(layers, images, options.folder, output);
        std.debug.print("castor: the file declares no ISO image, so leave out {s}\n", .{key_option});
        return false;
    }
    const key_path = options.key orelse {
        std.debug.print("castor: {f}.iso needs the private key of the certificate {f}. Give its path with {s} <key file>\n", .{ visible(isos[0].declaration.name), visible(layers.sources.shown_path(isos[0].declaration.certificate)), key_option });
        return false;
    };
    const arena = layers.sources.arena;
    const key_memory = try arena.alloc(u8, castor.limits.source_bytes_max);
    defer std.crypto.secureZero(u8, key_memory);
    const key_text = Io.Dir.cwd().readFile(layers.sources.io, key_path, key_memory) catch |err| return refuse_key(key_path, source_files.reason(err));
    // The certificates have the same key, so each ISO image uses this one.
    var key: iso_file.PrivateKey = undefined;
    defer key.wipe();
    const builds = try arena.alloc(iso_file.IsoBuild, isos.len);
    for (builds, isos) |*one, *iso| {
        one.* = iso_file.IsoBuild.init(layers, iso, key_text, &key) catch |err| return refuse_iso_key(layers, iso, key_path, err);
    }
    if (!try build_images(layers, images, options.folder, output)) return false;
    return build_isos(gpa, layers, builds, options.folder, output);
}

fn visible(text: []const u8) castor.VisibleText {
    return .{ .text = text };
}

fn refuse_key(path: []const u8, reason: []const u8) bool {
    std.debug.print("castor: cannot sign with {f}: {s}\n", .{ visible(path), reason });
    return false;
}

fn refuse_iso_key(layers: *const LayerFiles, iso: *const castor.Iso, path: []const u8, err: anyerror) bool {
    const certificate = visible(layers.sources.shown_path(iso.declaration.certificate));
    switch (err) {
        error.InvalidKey => return refuse_key(path, "it has no complete PRIVATE KEY block in PEM form. To convert an RSA key, run openssl pkey -in <key file> -out <new file>"),
        error.EncryptedKey => return refuse_key(path, "a password protects it, and castor cannot ask for one"),
        error.OtherKey => std.debug.print("castor: cannot sign {f}.iso with {f}: it is not the RSA private key of the certificate {f}\n", .{ visible(iso.declaration.name), visible(path), certificate }),
        else => std.debug.print("castor: cannot sign {f}.iso: the certificate {f} changed during the build\n", .{ visible(iso.declaration.name), certificate }),
    }
    return false;
}

/// Writes each ISO image as a file with its name, and prints the digest of the file.
fn build_isos(gpa: std.mem.Allocator, layers: *LayerFiles, builds: []const iso_file.IsoBuild, path: []const u8, output: *Io.Writer) !bool {
    const io = layers.sources.io;
    var folder = try Io.Dir.cwd().openDir(io, path, .{});
    defer folder.close(io);
    for (builds) |one| {
        const name = try std.mem.concat(layers.sources.arena, u8, &.{ one.iso.declaration.name, ".iso" });
        const file_path = try std.fs.path.join(layers.sources.arena, &.{ path, name });
        const digest = one.write(gpa, layers, folder, name) catch |err| {
            refuse_image(layers, file_path, err);
            return false;
        };
        try show_image(output, &digest.text(), file_path);
    }
    return true;
}

/// Shows the image at once, because a large one takes some time.
fn show_image(output: *Io.Writer, digest: []const u8, path: []const u8) !void {
    try output.print("{s}  {f}\n", .{ digest, visible(path) });
    try output.flush();
}

/// Writes each image into a folder with its name, and prints its digest and that folder.
fn build_images(layers: *LayerFiles, images: []const castor.Image, path: []const u8, output: *Io.Writer) !bool {
    for (images) |*image| {
        const image_path = try std.fs.path.join(layers.sources.arena, &.{ path, image.declaration.name });
        build_image(layers, image, path) catch |err| {
            refuse_image(layers, image_path, err);
            return false;
        };
        try show_image(output, &image.digest.text(), image_path);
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
        return std.debug.print("castor: cannot read {f}: {s}\n", .{ visible(refusal.path), refusal.reason });
    }
    std.debug.print("castor: cannot write {f}: {s}\n", .{ visible(path), source_files.reason(err) });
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
    _ = @import("cli/arguments_file.zig");
    _ = @import("cli/terminal_width.zig");
}
