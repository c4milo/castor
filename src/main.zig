//! The program `castor`.
const std = @import("std");
const castor = @import("castor");
const source_files = @import("source_files.zig");

const Io = std.Io;

const usage =
    \\castor shows the AWS resources that a Starlark file declares.
    \\
    \\Usage:
    \\  castor show <file>   Check the file, and print each resource that it declares
    \\  castor help          Print this text
    \\
    \\castor does not call AWS yet.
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
    if (arguments.len == 2 and is_help(arguments[1])) {
        try output.writeAll(usage);
        try output.flush();
        return 0;
    }
    if (arguments.len != 3 or !std.mem.eql(u8, arguments[1], "show")) {
        std.debug.print("{s}", .{usage});
        return usage_status;
    }
    const is_valid = try show(init, arguments[2], output);
    try output.flush();
    return if (is_valid) 0 else 1;
}

/// Reports that the output is not complete. A reader such as `head` ends early on purpose, and gets no message.
fn refuse_output(stdout: *const Io.File.Writer) u8 {
    const err = stdout.err orelse error.WriteFailed;
    if (err != error.BrokenPipe) std.debug.print("castor: cannot write the output: {t}\n", .{err});
    return 1;
}

fn is_help(argument: []const u8) bool {
    for ([_][]const u8{ "help", "--help", "-h" }) |known| {
        if (std.mem.eql(u8, argument, known)) return true;
    }
    return false;
}

/// Prints the resources of the file, or what is wrong with it. Returns whether the file is right.
fn show(init: std.process.Init, path: []const u8, output: *Io.Writer) !bool {
    const folder_path = std.fs.path.dirname(path) orelse ".";
    const file_name = std.fs.path.basename(path);
    var folder = Io.Dir.cwd().openDir(init.io, folder_path, .{}) catch |err| return refuse_file(path, err);
    defer folder.close(init.io);
    var files: source_files.SourceFiles = .{ .io = init.io, .arena = init.arena.allocator(), .folder = folder };
    const source = files.read(file_name) catch |err| return refuse_file(path, err);

    var configuration: castor.Configuration = undefined;
    try configuration.init(init.gpa, .{ .loader = files.loader(), .printer = .{ .write = print } });
    defer configuration.deinit(init.gpa);
    configuration.run(file_name, source) catch {
        try write_failure(init, &configuration);
        return false;
    };
    try castor.show(&configuration.resources, output);
    return true;
}

fn refuse_file(path: []const u8, err: anyerror) bool {
    std.debug.print("castor: cannot read {f}: {s}\n", .{ castor.VisibleText{ .text = path }, source_files.reason(err) });
    return false;
}

fn write_failure(init: std.process.Init, configuration: *const castor.Configuration) !void {
    var buffer: [4096]u8 = undefined;
    const file = Io.File.stderr();
    var stderr = file.writerStreaming(init.io, &buffer);
    const mode = try Io.Terminal.Mode.detect(init.io, file, init.environ_map.contains("NO_COLOR"), init.environ_map.contains("CLICOLOR_FORCE"));
    try configuration.evaluator.failure.render(.{ .writer = &stderr.interface, .mode = mode });
    try stderr.interface.flush();
}

/// What a file prints goes to the standard error, so that the standard output has the resources alone.
fn print(_: ?*anyopaque, line: []const u8) void {
    std.debug.print("{f}\n", .{castor.VisibleText{ .text = line, .context = .printed }});
}

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
    _ = source_files;
}
