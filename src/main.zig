//! The program `castor`.
const std = @import("std");
const aws_client = @import("io").aws_client;
const alondra = @import("alondra");
const castor = @import("castor");
const adopt_command = @import("cli/adopt_command.zig");
const FileRun = @import("cli/file_run.zig").FileRun;
const standard_input = @import("cli/arguments_file.zig").standard_input;
const build_images = @import("cli/build_images.zig");
const format_files = @import("cli/format_files.zig");
const source_files = @import("io").source_files;
const stdx = @import("stdx");

const Io = std.Io;
const LayerFiles = @import("io").LayerFiles;
const secret_commands = @import("cli/secret_commands.zig");
const SecretFiles = @import("io").SecretFiles;
const Reporter = @import("cli/reporter.zig").Reporter;

const terminal_width = @import("cli/terminal_width.zig");

/// Leaves the TLS of Zig out of the program, because it also accepts a key exchange that is not post-quantum.
pub const std_options: std.Options = .{ .http_disable_tls = true };

const usage =
    \\castor formats Starlark files, shows the resources of AWS and CoreWeave that a file declares,
    \\builds its OCI images, ISO images and disk images, and compares the resources of AWS with those of an
    \\emulator. It also prints the code for resources that exist, so that castor can manage them.
    \\
    \\Usage:
    \\  castor show [--json] <file>    Check the file, and print each resource and image that it declares
    \\  castor build [--secure-boot-key <key file>] <file> <folder>
    \\                                 Write each image that the file declares into the folder. An ISO image, and a
    \\                                 disk image with a certificate, need the private key of the certificate, a
    \\                                 PEM file
    \\  castor apply --dry-run [--json] <file>
    \\                                 Print what castor would create, change or replace in an AWS emulator, and
    \\                                 in which order. It changes nothing.
    \\                                 castor cannot change a resource yet, so apply needs this option
    \\  castor adopt [--json] <filter>...
    \\                                 Print the code that declares the network resources that the filter finds in an
    \\                                 AWS emulator. What castor leaves out goes to the standard error
    \\  castor fmt [--check] <path>... Format each file, or each .star file in a folder. With --check, only list them
    \\  castor secrets help            Print how to write the encrypted files that encrypted_secret reads
    \\  castor help                    Print this text
    \\
    \\show, build and apply also take --arguments <values.json>. castor then calls the function main of the file,
    \\with the members of the JSON object in values.json as its arguments. For the standard input, write - as the path.
    \\
    \\With --json, show, apply and adopt print JSON Lines: one JSON object on each line, for a program to read.
    \\
    \\adopt needs at least one of these filters. Each can repeat, but only one of --vpc, --id and --tag can be in a
    \\command. Without --region, castor searches each region that the account has enabled:
    \\  --region <region>              The resources in this region
    \\  --vpc <ID>                     This VPC, and what is in it
    \\  --id <ID>                      This resource
    \\  --tag <key>=<value>            The resources with this tag. With several, a resource needs all
    \\adopt also takes --account <ID>, which says which account is yours when the resources belong to several, and
    \\--account-name <name>, the name of the account in the code.
    \\
    \\castor does not call AWS yet. For apply and adopt, start an emulator on this computer, and set
    \\AWS_ENDPOINT_URL to its URL, such as http://127.0.0.1:4566, and AWS_SHARED_CREDENTIALS_FILE to a
    \\file with temporary credentials. Set AWS_PROFILE to use a profile other than default.
    \\adopt asks the region in AWS_REGION, or us-east-1, for the regions of the account.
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
    const arguments = (try init.minimal.args.toSlice(init.arena.allocator()))[1..];
    const is_secrets = arguments.len > 0 and std.mem.eql(u8, arguments[0], "secrets");
    const status = if (is_secrets) try run_secrets(init, arguments[1..], output) else try run_with_usage(init, arguments, output);
    try output.flush();
    return status;
}

/// Runs a command that the text of `usage` describes. `castor secrets` has its own text.
fn run_with_usage(init: std.process.Init, arguments: []const [:0]const u8, output: *Io.Writer) !u8 {
    if (asks_for_help(arguments)) {
        try output.writeAll(usage);
        return 0;
    }
    check_pem_text(arguments) catch return show_usage();
    const is_done = run_command(init, arguments, output) catch |err| return if (err == error.Usage) show_usage() else err;
    return if (is_done) 0 else 1;
}

/// Runs the command that `arguments` starts with. Returns whether all of it was right.
fn run_command(init: std.process.Init, arguments: []const []const u8, output: *Io.Writer) !bool {
    const name = if (arguments.len > 0) arguments[0] else "";
    if (std.mem.eql(u8, name, "fmt")) return format(init, try parse_format(arguments[1..]), output);
    if (std.mem.eql(u8, name, "adopt")) return adopt(init, arguments[1..], output);
    return run_file(init, try parse_command(arguments), output);
}

fn adopt(init: std.process.Init, texts: []const []const u8, output: *Io.Writer) !bool {
    var arguments: adopt_command.Arguments = .{};
    arguments.parse(texts) catch return refuse_usage(arguments.mistake[0], arguments.mistake[1]);
    return adopt_command.run(init, &arguments, try reporter_of(init, output, if (arguments.is_json) "." else null, .adopt));
}

/// Refuses the text of a private key in place of its path, because the other messages show the arguments.
fn check_pem_text(arguments: []const []const u8) error{Usage}!void {
    for (arguments) |argument| {
        if (castor.has_pem_text(argument)) return refuse_usage("An argument has the text of a PEM file. Give the path of the file", "");
    }
}

fn run_secrets(init: std.process.Init, arguments: []const [:0]const u8, output: *Io.Writer) !u8 {
    if (asks_for_help(arguments)) {
        try output.writeAll(secret_commands.usage);
        return 0;
    }
    var io = init.io;
    const crypto = stdx.crypto.init(.detect(), .init(&io, fill_with_entropy));
    const commands: secret_commands.SecretCommands = .{ .io = init.io, .arena = init.arena.allocator(), .environment = init.environ_map, .crypto = &crypto };
    return commands.run(arguments);
}

/// Gives the random bytes of the operating system alone. A key is secret for years, so castor stops when there are none.
fn fill_with_entropy(io: *Io, bytes: []u8) void {
    io.randomSecure(bytes) catch |err| {
        std.debug.print("castor: the operating system gave no random numbers: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}

fn show_usage() u8 {
    std.debug.print("\n{s}", .{usage});
    return usage_status;
}

const check_option = "--check";
const json_option = "--json";
const dry_run_option = "--dry-run";
const arguments_option = "--arguments";
const key_option = build_images.key_option;

/// The arguments of `castor fmt`, or an error after it has printed what is wrong with them.
fn parse_format(arguments: []const []const u8) error{Usage}![]const []const u8 {
    var paths_len: usize = 0;
    for (arguments) |argument| {
        if (std.mem.eql(u8, argument, check_option)) continue;
        if (std.mem.startsWith(u8, argument, "-")) return refuse_usage("Unknown option: ", argument);
        paths_len += 1;
    }
    return if (paths_len > 0) arguments else refuse_usage("fmt needs a file or a folder", "");
}

/// Formats each path, and returns whether each file is right.
fn format(init: std.process.Init, arguments: []const []const u8, output: *Io.Writer) !bool {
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
        build: build_images.Options,
    };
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
    if (action == .apply and !line.is_dry_run) return refuse_usage("apply cannot change a resource yet. Give --dry-run to print what it would do", "");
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

/// `json_folder_path` is the folder of the first file for JSON Lines, or null for text.
fn reporter_of(init: std.process.Init, output: *Io.Writer, json_folder_path: ?[]const u8, command: @FieldType(Reporter, "command")) !Reporter {
    return .{
        .io = init.io,
        .gpa = init.gpa,
        .output = .{ .writer = output, .mode = try find_mode(init, .stdout()) },
        .stderr_mode = try find_mode(init, .stderr()),
        .stderr_columns = terminal_width.find(init.io, .stderr()),
        .json = if (json_folder_path) |path| .{ .writer = output, .folder_path = path } else null,
        .command = command,
    };
}

/// Runs the file, and then does what the command says, or prints what is wrong. Returns whether all of it was right.
fn run_file(init: std.process.Init, command: Command, output: *Io.Writer) !bool {
    const folder_path = std.fs.path.dirname(command.path) orelse ".";
    const file_name = std.fs.path.basename(command.path);
    const reporter = try reporter_of(init, output, if (command.is_json) folder_path else null, .apply);
    var folder = Io.Dir.cwd().openDir(init.io, folder_path, .{}) catch |err| return reporter.refuse_file(command.path, source_files.reason(err));
    defer folder.close(init.io);
    const arena = init.arena.allocator();
    var files: source_files.SourceFiles = .{ .io = init.io, .arena = arena, .folder = folder, .folder_path = folder_path };
    const source = files.read_source(file_name) catch |err| return reporter.refuse_file(command.path, source_files.reason(err));
    const random: std.Random.IoSource = .{ .io = init.io };
    var layers: LayerFiles = .{ .sources = &files, .crypto = stdx.crypto.init(.detect(), random.interface()) };
    var secrets: SecretFiles = .{ .sources = &files };

    var configuration: castor.Configuration = undefined;
    var file_run: FileRun = .{
        .file_name = file_name,
        .source = source,
        .configuration = &configuration,
        .files = &files,
        .reporter = reporter,
        .arguments_path = command.arguments_path,
        .arguments = .{ .arena = arena, .evaluator = &configuration.evaluator },
    };
    try configuration.init(init.gpa, .{ .loader = files.loader(), .file_reader = layers.reader(), .secret_reader = secrets.reader(), .printer = .{ .context = &file_run, .write = FileRun.print } });
    defer configuration.deinit(init.gpa);
    if (!try file_run.run()) return false;
    // Without this, the output of a run that lost the option looks complete.
    const skips_main = command.arguments_path == null and configuration.defines_main and declares_nothing(&configuration);
    if (skips_main) std.debug.print("castor: {f} declares nothing. It has a function main, which castor calls only with --arguments <values.json>\n", .{castor.VisibleText{ .text = command.path }});
    switch (command.action) {
        .show => try reporter.show(&configuration),
        .apply => return compare(init, &file_run, layers.crypto, reporter),
        .build => |options| {
            if (configuration.images.entries.items.len > 0) return build_images.build(.{ .gpa = init.gpa, .layers = &layers, .options = options, .output = output }, &configuration);
            if (!skips_main) std.debug.print("castor: {f} declares no image. Declare one with oci_image\n", .{castor.VisibleText{ .text = command.path }});
            return false;
        },
    }
    return true;
}

fn declares_nothing(configuration: *const castor.Configuration) bool {
    return configuration.resources.entries.items.len == 0 and configuration.images.entries.items.len == 0;
}

/// Compares the resources with those of the emulator, and prints what castor would do. Returns whether castor could compare them.
fn compare(init: std.process.Init, file_run: *FileRun, crypto: stdx.crypto.Context, reporter: Reporter) !bool {
    const configuration = file_run.configuration;
    var comparison: castor.Comparison = try .init(init.gpa);
    defer comparison.deinit(init.gpa);
    const resources = &configuration.resources;
    // Such resources are all of another provider than AWS, so no emulator is necessary.
    if (resources.providers.aws.accounts.items.len == 0 and resources.entries.items.len > 0) {
        comparison.skip(resources);
        try reporter.show_comparison(configuration, &comparison);
        return true;
    }
    const options = aws_client.AwsClient.Options.from_environment(init.environ_map, crypto) catch |err| return reporter.refuse_command(aws_client.reason(err));
    if (resources.providers.aws.accounts.items.len > 1) return reporter.refuse_command("the files name more than one account, and castor can compare only one");
    var client: aws_client.AwsClient = undefined;
    try client.init(init.gpa, init.io, options);
    defer client.deinit(init.gpa);
    // The second run points into it.
    var reader: castor.DataSourceReader = try .init(init.gpa);
    defer reader.deinit(init.gpa);
    if (resources.providers.aws.data_sources.items.len > 0 and !try read_data_sources(file_run, &reader, &client)) return false;
    comparison.run(resources, &client) catch |err| {
        if (comparison.same_name) |same_name| return reporter.refuse_same_name(configuration, same_name);
        if (comparison.refused_adoption) |refused| return reporter.refuse_adoption(configuration, refused);
        if (err != error.ServiceError) return reporter.refuse_command(aws_client.reason(err));
        return reporter.refuse_answer(client.service_error);
    };
    try reporter.show_comparison(configuration, &comparison);
    return true;
}

/// Reads the data sources of the files, and runs the files again with them. Returns whether all of it was right.
fn read_data_sources(file_run: *FileRun, reader: *castor.DataSourceReader, client: *aws_client.AwsClient) !bool {
    const reporter = file_run.reporter;
    reader.read(&file_run.configuration.resources, client) catch |err| {
        if (err != error.ServiceError) return reporter.refuse_command(aws_client.reason(err));
        return reporter.refuse_answer(client.service_error);
    };
    if (reader.problems.items.len > 0) return reporter.refuse_data_sources(file_run.configuration, reader, file_run.files);
    return file_run.run_again(reader);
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

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
    _ = adopt_command;
    _ = @import("cli/arguments_file.zig");
    _ = @import("cli/terminal_width.zig");
}
