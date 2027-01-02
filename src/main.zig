//! The program `castor`.
const std = @import("std");
const alondra = @import("alondra");
const castor = @import("castor");
const adopt_command = @import("cli/adopt_command.zig");
const apply_command = @import("cli/apply_command.zig");
const aws_commands = @import("cli/aws_commands.zig");
const FileRun = @import("cli/file_run.zig").FileRun;
const build_images = @import("cli/build_images.zig");
const command_line = @import("cli/command_line.zig");
const Command = command_line.Command;
const format_files = @import("cli/format_files.zig");
const source_files = @import("io").source_files;
const stdx = @import("stdx");

const Io = std.Io;
const LayerFiles = @import("io").LayerFiles;
const secret_commands = @import("cli/secret_commands.zig");
const SecretFiles = @import("io").SecretFiles;
const RedfishCommands = @import("cli/redfish_commands.zig").RedfishCommands;
const refuse_usage = command_line.refuse_usage;
const Reporter = @import("cli/reporter.zig").Reporter;
const RootFolder = @import("io").RootFolder;

const terminal_width = @import("cli/terminal_width.zig");

/// Leaves the TLS of Zig out of the program, because it also accepts a key exchange that is not post-quantum.
pub const std_options: std.Options = .{ .http_disable_tls = true };

const usage =
    \\castor formats Starlark files, shows the resources of AWS, CoreWeave and Redfish that a file declares, and builds its
    \\OCI images, ISO images and disk images. It compares the resources of AWS with those of an emulator, and creates
    \\networks and AMIs there. It also attaches an ISO image to a host through the BMC, and boots the host from it. And it
    \\prints the code for resources that exist, so that castor can manage them.
    \\
    \\Usage:
    \\  castor show [--json] <file>    Check the file, and print each resource and image that it declares
    \\  castor build [--secure-boot-key <key file>] [--container-program <docker or podman>] <file> <folder>
    \\                                 Write each image that the file declares into the folder. An ISO image, and a
    \\                                 disk image with a certificate, need the private key of the certificate, a
    \\                                 PEM file. castor compiles a kernel of linux_kernel with Docker, or with
    \\                                 Podman when there is no Docker
    \\  castor apply [--dry-run] [--root <folder>] [--json] [--secure-boot-key <key file>]
    \\               [--container-program <docker or podman>] <file>
    \\                                 Create the VPCs, subnets, internet gateways, elastic IPs, NAT gateways, EBS
    \\                                 snapshots and AMIs that an AWS emulator does not have. castor builds the disk of
    \\                                 a new snapshot as castor build does, and sends it. It ignores --secure-boot-key
    \\                                 and --container-program when it has no disk to send. castor refuses a file that
    \\                                 needs another change in AWS, and then creates nothing. For a file without an account
    \\                                 of AWS, attach the ISO image of each redfish.virtual_media to its host. This
    \\                                 restarts no host.
    \\                                 With --dry-run, castor changes nothing. It prints what it would create, change or
    \\                                 replace in an AWS emulator and at the BMCs. The path of the file from the
    \\                                 root folder says which file declares a resource of AWS. Without --root, the root
    \\                                 folder is the nearest folder above the file with .git, or the current folder
    \\  castor run [--force] [--json] <file> <host> boot_iso
    \\                                 Restart the host now, and boot it once from the ISO image that castor apply
    \\                                 attached. The image can erase the disks of the host. With --force, do not stop
    \\                                 its operating system first. The host then loses data that it has not
    \\                                 written to its disks
    \\  castor adopt [--json] <filter>...
    \\                                 Print the code that declares the network resources that the filter finds in an
    \\                                 AWS emulator. What castor leaves out goes to the standard error
    \\  castor identity [--json] <file>
    \\                                 Check the credentials for each account and region of the file, and print the
    \\                                 AWS identity (ARN) that castor uses there
    \\  castor fmt [--check] <path>... Format each file, or each .star file in a folder. With --check, only list them
    \\  castor secrets help            Print how to write the encrypted files that encrypted_secret reads
    \\  castor help                    Print this text
    \\
    \\show, build, apply, run and identity also take --arguments <values.json>. castor then calls the function main of the
    \\file, with the members of the JSON object in values.json as its arguments. For the standard input, write - as the path.
    \\
    \\With --json, show, apply, run, adopt and identity print JSON Lines: one JSON object on each line, for a program to read.
    \\
    \\adopt needs at least one of these filters. Each can repeat, but only one of --vpc, --id and --tag can be in a
    \\command. Without --region, castor searches each region that the account has enabled:
    \\  --region <region>              The resources in this region
    \\  --vpc <ID>                     This VPC, and what is in it
    \\  --id <ID>                      This resource
    \\  --tag <key>=<value>            The resources with this tag. With several, a resource needs all
    \\adopt also takes --account <ID>, which makes castor stop when the credentials belong to another account, and
    \\--account-name <name>, the name of the account in the code. With --project <name>, the code names this project, as
    \\each file with resources must do once.
    \\
    \\castor connects to a BMC at an IP address. It needs the certificate of the BMC, in the file that certificate names.
    \\
    \\castor does not call AWS yet. For adopt, identity, and apply with resources of AWS, start an emulator on this
    \\computer, and set AWS_ENDPOINT_URL to its URL, such as http://127.0.0.1:4566. castor takes temporary credentials from
    \\the first of these that is set:
    \\  AWS_ACCESS_KEY_ID, with AWS_SECRET_ACCESS_KEY and AWS_SESSION_TOKEN
    \\  AWS_WEB_IDENTITY_TOKEN_FILE, with AWS_ROLE_ARN and AWS_ROLE_SESSION_NAME or castor
    \\  AWS_SHARED_CREDENTIALS_FILE and AWS_CONFIG_FILE, with the profile in AWS_PROFILE or default
    \\For an https URL, castor trusts the root certificates of this computer, or those of the PEM file in AWS_CA_BUNDLE.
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
    const is_done = run_command(init, arguments, output) catch |err| return if (err == error.Usage) show_usage() else err;
    return if (is_done) 0 else 1;
}

/// Runs the command that `arguments` starts with. Returns whether all of it was right.
fn run_command(init: std.process.Init, arguments: []const []const u8, output: *Io.Writer) !bool {
    const name = if (arguments.len > 0) arguments[0] else "";
    if (std.mem.eql(u8, name, "fmt")) return format(init, try parse_format(arguments[1..]), output);
    if (std.mem.eql(u8, name, "adopt")) return adopt(init, arguments[1..], output);
    return run_file(init, try command_line.parse(arguments), output);
}

fn adopt(init: std.process.Init, texts: []const []const u8, output: *Io.Writer) !bool {
    var arguments: adopt_command.Arguments = .{};
    arguments.parse(texts) catch return refuse_usage(arguments.mistake[0], arguments.mistake[1]);
    return adopt_command.run(init, &arguments, try reporter_of(init, output, if (arguments.is_json) "." else null, .adopt));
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
        .output_columns = if (try Io.File.stdout().isTty(init.io)) terminal_width.find(init.io, .stdout()) else null,
        .stderr_mode = try find_mode(init, .stderr()),
        .stderr_columns = terminal_width.find(init.io, .stderr()),
        .json = if (json_folder_path) |path| .{ .writer = output, .folder_path = path } else null,
        .command = command,
    };
}

fn reported_command(kind: Command.Kind) @FieldType(Reporter, "command") {
    return switch (kind) {
        .apply => |options| if (options.is_dry_run) .compare else .apply,
        .run => .run,
        // They print no message that names the command.
        .show, .build, .identity => .compare,
    };
}

/// Runs the file, and then does what the command says, or prints what is wrong. Returns whether all of it was right.
fn run_file(init: std.process.Init, command: Command, output: *Io.Writer) !bool {
    const folder_path = std.fs.path.dirname(command.path) orelse ".";
    const file_name = std.fs.path.basename(command.path);
    const reporter = try reporter_of(init, output, if (command.is_json) folder_path else null, reported_command(command.kind));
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
    const skips_main = warn_about_main(command, &configuration);
    var redfish = start_redfish(init, &configuration, &layers.crypto, &secrets, reporter);
    switch (command.kind) {
        .show => try reporter.show(&configuration),
        .apply => |options| {
            // The resources of Redfish need no account.
            if (!options.is_dry_run and configuration.resources.providers.aws.accounts.items.len == 0) return redfish.apply();
            return compare_or_apply(init, command.path, options, &file_run, &layers, &redfish);
        },
        .run => |options| return redfish.run(options),
        .identity => return aws_commands.identity(init, &configuration, layers.crypto, reporter),
        .build => |options| {
            if (configuration.images.entries.items.len > 0) return build_images.build(.{ .gpa = init.gpa, .layers = &layers, .environment = init.environ_map, .options = options, .output = output }, &configuration);
            if (!skips_main) std.debug.print("castor: {f} declares no image. Declare one with oci_image\n", .{castor.VisibleText{ .text = command.path }});
            return false;
        },
    }
    return true;
}

/// Warns when the file declares nothing because its `main` did not run. Without this, the output of a run that lost the option
/// looks complete. Returns whether it is so.
fn warn_about_main(command: Command, configuration: *const castor.Configuration) bool {
    const skips_main = command.arguments_path == null and configuration.defines_main and declares_nothing(configuration);
    if (skips_main) std.debug.print("castor: {f} declares nothing. It has a function main, which castor calls only with --arguments <values.json>\n", .{castor.VisibleText{ .text = command.path }});
    return skips_main;
}

fn declares_nothing(configuration: *const castor.Configuration) bool {
    return configuration.resources.entries.items.len == 0 and configuration.images.entries.items.len == 0;
}

fn start_redfish(init: std.process.Init, configuration: *const castor.Configuration, crypto: *const stdx.crypto.Context, secrets: *SecretFiles, reporter: Reporter) RedfishCommands {
    const arena = init.arena.allocator();
    return .{
        .configuration = configuration,
        .secrets = .{ .files = secrets, .keys = .{ .io = init.io, .arena = arena, .environment = init.environ_map }, .crypto = crypto },
        .trust = .{ .files = secrets.sources, .crypto = crypto, .arena = arena },
        .reporter = reporter,
        .arena = arena,
    };
}

/// Compares the resources with those of the emulator and of the BMCs, and prints what castor would do. Without `--dry-run`, castor
/// then creates those of AWS that are missing. Returns whether all of it was right.
fn compare_or_apply(init: std.process.Init, path: []const u8, options: command_line.Apply, file_run: *FileRun, layers: *LayerFiles, redfish: *RedfishCommands) !bool {
    const reporter = file_run.reporter;
    const root = try find_root(init, path, options.root_path, file_run) orelse return false;
    var comparison: castor.Comparison = try .init(init.gpa);
    defer comparison.deinit(init.gpa);
    // The second run of the files points into it, so it must live until the output is complete.
    var reader: castor.DataSourceReader = try .init(init.gpa);
    defer reader.deinit(init.gpa);
    const inputs: aws_commands.Inputs = .{ .init = init, .file_run = file_run, .root = root, .comparison = &comparison, .reader = &reader, .crypto = layers.crypto, .reporter = reporter };
    if (!options.is_dry_run) return apply_command.run(inputs, .{ .layers = layers, .options = options.disks });
    var requests: castor.request_limiter.RequestLimiter.Usage = .{};
    if (!try aws_commands.compare(inputs, &requests)) return false;
    if (!try redfish.compare(&comparison)) return false;
    try reporter.show_comparison(file_run.configuration, &comparison, requests);
    return true;
}

/// The root folder with the file in it, or null after castor has printed why there is none.
fn find_root(init: std.process.Init, path: []const u8, root_path: ?[]const u8, file_run: *const FileRun) !?RootFolder {
    const reporter = file_run.reporter;
    const options: RootFolder.Options = .{ .folder = file_run.files.folder, .file_name = file_run.file_name, .root = root_path, .current_folder = .cwd() };
    const root = RootFolder.find(init.io, init.arena.allocator(), options) catch |err| {
        _ = try reporter.refuse_file(root_path orelse path, source_files.reason(err));
        return null;
    };
    if (root.file_path != null) return root;
    const reason = try std.fmt.allocPrint(init.arena.allocator(), "it is not in the root folder {f}, {s}. Give --root a folder above the file", .{ castor.VisibleText{ .text = root.path }, root.origin.words() });
    _ = try reporter.refuse_file(path, reason);
    return null;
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
    _ = @import("cli/live_area.zig");
    _ = @import("cli/redfish_commands.zig");
    _ = @import("cli/terminal_width.zig");
}
