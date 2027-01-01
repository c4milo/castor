//! Reads one secret from the standard input. A terminal does not show it.
const std = @import("std");
const castor = @import("castor");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const posix = std.posix;

const limit: Io.Limit = .limited(castor.limits.secret_file_bytes_max + 1);

/// Reads the whole standard input, without one line break at its end. On a terminal, it asks for one line, for the value at
/// `names`.
pub fn read(io: Io, arena: Allocator, names: []const u8) ![]const u8 {
    const stdin = Io.File.stdin();
    var buffer: [4096]u8 = undefined;
    var reader = stdin.readerStreaming(io, &buffer);
    const is_terminal = try stdin.isTty(io);
    const text = read_text(&reader.interface, arena, if (is_terminal) names else null) catch |err| return if (err == error.ReadFailed) reader.err.? else err;
    const without_end = std.mem.cutSuffix(u8, text, "\n") orelse return text;
    return std.mem.cutSuffix(u8, without_end, "\r") orelse without_end;
}

/// `names` is null when the standard input is no terminal.
fn read_text(reader: *Io.Reader, arena: Allocator, names: ?[]const u8) ![]const u8 {
    const shown: castor.VisibleText = .{ .text = names orelse return reader.allocRemaining(arena, limit) };
    // Before castor asks, because the terminal would show what somebody types at once.
    try hide_input();
    defer {
        show_input();
        std.debug.print("\n", .{});
    }
    std.debug.print("Value of {f} (one line, {d} bytes at most): ", .{ shown, castor.limits.secret_line_bytes_max });
    var line: Io.Writer.Allocating = .init(arena);
    _ = try reader.streamDelimiterLimit(&line.writer, '\n', limit);
    // The rest of a text with several lines would go to the shell, which runs each line.
    if (try skip_input()) return error.SeveralLines;
    if (line.written().len > castor.limits.secret_line_bytes_max) return error.LongLine;
    return line.written();
}

/// Drops what the person pasted after the first line. Returns whether there was something.
fn skip_input() !bool {
    // A terminal keeps a line without Enter at its end until it stops reading line by line.
    var without_lines = try posix.tcgetattr(posix.STDIN_FILENO);
    without_lines.lflag.ICANON = false;
    without_lines.cc[@intFromEnum(posix.V.MIN)] = 0;
    without_lines.cc[@intFromEnum(posix.V.TIME)] = 0;
    try posix.tcsetattr(posix.STDIN_FILENO, .NOW, without_lines);
    const pause_milliseconds = 100;
    var has_input = false;
    var stdin = [_]posix.pollfd{.{ .fd = posix.STDIN_FILENO, .events = posix.POLL.IN, .revents = 0 }};
    while (try posix.poll(&stdin, pause_milliseconds) > 0) {
        var dropped: [4096]u8 = undefined;
        defer std.crypto.secureZero(u8, &dropped);
        if (try posix.read(posix.STDIN_FILENO, &dropped) == 0) break;
        has_input = true;
    }
    return has_input;
}

/// The settings of the terminal before `hide_input`. A signal handler can use only a global variable.
var settings: posix.termios = undefined;

fn hide_input() !void {
    settings = try posix.tcgetattr(posix.STDIN_FILENO);
    // Without this, the terminal of a person who presses Ctrl-C shows no input after castor ends.
    for ([_]posix.SIG{ .INT, .QUIT, .TERM, .HUP }) |signal| posix.sigaction(signal, &.{ .handler = .{ .handler = leave }, .mask = posix.sigemptyset(), .flags = 0 }, null);
    // After Ctrl-Z, the shell would get a terminal that shows no input.
    posix.sigaction(.TSTP, &.{ .handler = .{ .handler = posix.SIG.IGN }, .mask = posix.sigemptyset(), .flags = 0 }, null);
    var hidden = settings;
    hidden.lflag.ECHO = false;
    try posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, hidden);
}

fn show_input() void {
    posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, settings) catch {};
}

fn leave(signal: posix.SIG) callconv(.c) void {
    show_input();
    // The status that a shell gives to a program that a signal ended.
    std.process.exit(@intCast(128 + @intFromEnum(signal)));
}
