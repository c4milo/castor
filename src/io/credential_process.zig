//! Runs the program of the setting `credential_process`, which prints temporary credentials.
const std = @import("std");
const aws = @import("aws");
const stdx = @import("stdx");

const CpuFeatures = stdx.platform.CpuFeatures;
const Io = std.Io;

pub const Error = aws.process_credentials.Error || aws.process_credentials.SplitError || error{
    /// castor could not start the program.
    ProcessNotStarted,
    /// The program ended with another status than 0.
    ProcessFailed,
    /// The program did not end in time.
    ProcessTimeout,
    /// The program printed more than `output_bytes_max`.
    ProcessOutputTooLong,
    Canceled,
};

/// How long a person has to sign in, when the program opens a browser.
pub const seconds_max = 60;
pub const output_bytes_max = aws.limits.credentials_file_bytes_max;
const arguments_max = 32;
/// The reader moves the output to more memory as it grows.
const memory_bytes = 8 * output_bytes_max;

/// The memory of one run. It can have the secret key, so the caller wipes it after the use.
pub const Memory = [memory_bytes]u8;

/// Runs `command`, which this changes, without a shell. The texts of the result are in `storage`. No error has a text of the
/// program, because the program can print a secret at the wrong place.
pub fn run(io: Io, command: []u8, seconds: u16, memory: *Memory, storage: []u8, features: CpuFeatures) Error!aws.process_credentials.Expiring {
    var arguments: [arguments_max][]const u8 = undefined;
    const argv = try aws.process_credentials.split_command(command, &arguments);
    var fixed: std.heap.FixedBufferAllocator = .init(memory);
    const output = try read_output(io, argv, .fromNow(io, .{ .raw = .fromSeconds(seconds), .clock = .awake }), fixed.allocator());
    return aws.process_credentials.parse(output, storage, features);
}

/// Returns what the program prints, after it ended with the status 0. `std.process.run` would wait without a limit for a program
/// that closes its output, or that ignores SIGTERM.
fn read_output(io: Io, argv: []const []const u8, deadline: Io.Clock.Timestamp, gpa: std.mem.Allocator) Error![]const u8 {
    var child = std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .pipe, .stderr = .ignore }) catch |err| return canceled_or(err, error.ProcessNotStarted);
    defer end(io, &child);
    var late_kill = io.concurrent(kill_at, .{ io, deadline, child.id.? }) catch return error.ProcessNotStarted;
    defer late_kill.cancel(io);

    var buffer: Io.File.MultiReader.Buffer(1) = undefined;
    var multi_reader: Io.File.MultiReader = undefined;
    multi_reader.init(gpa, io, buffer.toStreams(), &.{child.stdout.?});
    defer multi_reader.deinit();
    try read_to_end(&multi_reader, deadline);
    const term = child.wait(io) catch |err| return canceled_or(err, error.ProcessFailed);
    if (term == .exited and term.exited == 0) return multi_reader.toOwnedSlice(0) catch error.ProcessOutputTooLong;
    // `kill_at` ended it.
    const is_late = deadline.durationFromNow(io).raw.nanoseconds <= 0;
    return if (is_late) error.ProcessTimeout else error.ProcessFailed;
}

fn canceled_or(err: anyerror, other: Error) Error {
    return if (err == error.Canceled) error.Canceled else other;
}

fn read_to_end(multi_reader: *Io.File.MultiReader, deadline: Io.Clock.Timestamp) Error!void {
    while (multi_reader.fill(64, .{ .deadline = deadline })) |_| {
        if (multi_reader.reader(0).buffered().len > output_bytes_max) return error.ProcessOutputTooLong;
    } else |err| switch (err) {
        error.EndOfStream => {},
        error.Timeout => return error.ProcessTimeout,
        error.Canceled => return error.Canceled,
        error.ConcurrencyUnavailable => return error.ProcessFailed,
    }
    multi_reader.checkAnyError() catch |err| return switch (err) {
        error.Canceled => error.Canceled,
        error.OutOfMemory => error.ProcessOutputTooLong,
        else => error.ProcessFailed,
    };
}

/// Ends a program that castor did not wait for.
fn end(io: Io, child: *std.process.Child) void {
    kill(child.id orelse return);
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    _ = child.wait(io) catch {};
}

/// Ends the program at the deadline, so that the wait for its end has a limit too.
fn kill_at(io: Io, deadline: Io.Clock.Timestamp, id: std.process.Child.Id) void {
    const timeout: Io.Timeout = .{ .deadline = deadline };
    timeout.sleep(io) catch return;
    kill(id);
}

/// No program can ignore this signal. An error says that the program has ended.
fn kill(id: std.process.Child.Id) void {
    std.posix.kill(id, .KILL) catch {};
}

fn run_text(command: []const u8, storage: []u8) !aws.process_credentials.Expiring {
    const gpa = std.testing.allocator;
    const memory = try gpa.create(Memory);
    defer gpa.destroy(memory);
    const copy = try gpa.dupe(u8, command);
    defer gpa.free(copy);
    return run(std.testing.io, copy, 1, memory, storage, .detect());
}

test "the credentials come from what the program prints" {
    var storage: [512]u8 = undefined;
    const found = try run_text("/bin/echo '{\"Version\":1,\"AccessKeyId\":\"ASIAEXAMPLE\",\"SecretAccessKey\":\"example-secret\",\"SessionToken\":\"example-token\"}'", &storage);
    try std.testing.expectEqualStrings("ASIAEXAMPLE", found.credentials.access_key_id);
    try std.testing.expectEqualStrings("example-token", found.credentials.session_token);
}

test "a program that gives no credentials" {
    var storage: [512]u8 = undefined;
    try std.testing.expectError(error.ProcessFailed, run_text("/usr/bin/false", &storage));
    try std.testing.expectError(error.ProcessNotStarted, run_text("/none/there", &storage));
    try std.testing.expectError(error.InvalidProcessOutput, run_text("/bin/echo hello", &storage));
    // No shell reads the command.
    try std.testing.expectError(error.InvalidProcessOutput, run_text("/bin/echo $(true) ; true", &storage));
    try std.testing.expectError(error.ProcessOutputTooLong, run_text("/usr/bin/yes", &storage));
}

test "no program takes more time than the limit" {
    var storage: [512]u8 = undefined;
    for ([_][]const u8{
        "/bin/sleep 20",
        // Ignores the polite signal.
        "/bin/sh -c 'trap \"\" TERM; while :; do sleep 1; done'",
        // Closes its output, and continues.
        "/bin/sh -c 'exec >&- 2>&-; exec sleep 20'",
        // Ends, but leaves a program that keeps the output open.
        "/bin/sh -c 'sleep 5 &'",
    }) |command| {
        const start = Io.Clock.awake.now(std.testing.io);
        try std.testing.expectError(error.ProcessTimeout, run_text(command, &storage));
        try std.testing.expect(start.untilNow(std.testing.io, .awake).toSeconds() < 4);
    }
}
