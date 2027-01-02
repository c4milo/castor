//! Ctrl-C, and a terminal that closes. The first signal tells castor to stop, and the next Ctrl-C ends it at once.
const std = @import("std");

var is_interrupted: std.atomic.Value(bool) = .init(false);
/// What the handler writes at once, because castor can wait for the answer of AWS for some time before it stops.
pub var text: []const u8 = "";

fn interrupt(_: std.posix.SIG) callconv(.c) void {
    is_interrupted.store(true, .monotonic);
    // After each signal, the next Ctrl-C ends castor.
    std.posix.sigaction(.INT, &.{ .handler = .{ .handler = std.posix.SIG.DFL }, .mask = std.posix.sigemptyset(), .flags = 0 }, null);
    _ = std.posix.system.write(std.posix.STDERR_FILENO, text.ptr, text.len);
}

/// From now on, a signal only sets a flag.
pub fn handle() void {
    const mask = std.posix.sigemptyset();
    for ([_]std.posix.SIG{ .INT, .TERM }) |signal| {
        std.posix.sigaction(signal, &.{ .handler = .{ .handler = interrupt }, .mask = mask, .flags = std.posix.SA.RESETHAND }, null);
    }
    // `nohup` ignores it, so that castor goes on without the terminal.
    var old: std.posix.Sigaction = undefined;
    std.posix.sigaction(.HUP, null, &old);
    if (old.handler.handler == std.posix.SIG.IGN) return;
    // The shell and the system can both send it when a terminal closes, so the second one must not end castor.
    std.posix.sigaction(.HUP, &.{ .handler = .{ .handler = interrupt }, .mask = mask, .flags = 0 }, null);
}

pub fn came() bool {
    return is_interrupted.load(.monotonic);
}
