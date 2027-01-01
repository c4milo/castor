//! Runs a program on a new terminal, as a person does, and types a text as soon as the program asks for it.
//! Usage: terminal <text> <program> <argument>... In the text, `\n` is the Enter key.
//! It prints what the terminal showed, and returns the status of the program.
const std = @import("std");

const Io = std.Io;
const posix = std.posix;

extern "c" fn posix_openpt(flags: c_int) c_int;
extern "c" fn grantpt(terminal: c_int) c_int;
extern "c" fn unlockpt(terminal: c_int) c_int;
extern "c" fn ptsname(terminal: c_int) ?[*:0]const u8;
extern "c" fn alarm(seconds: c_uint) c_uint;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const arguments = (try init.minimal.args.toSlice(arena))[1..];
    // A program that waits for more input must fail the test.
    _ = alarm(20);
    const number = posix_openpt(@bitCast(posix.O{ .ACCMODE = .RDWR, .NOCTTY = true }));
    if (number < 0 or grantpt(number) != 0 or unlockpt(number) != 0) return error.NoTerminal;
    const terminal: Io.File = .{ .handle = number, .flags = .{ .nonblocking = false } };
    const path = std.mem.span(ptsname(number) orelse return error.NoTerminal);
    const other_end = try Io.Dir.openFileAbsolute(init.io, path, .{ .mode = .read_write });
    var child = try std.process.spawn(init.io, .{ .argv = arguments[1..], .stdin = .{ .file = other_end }, .stdout = .{ .file = other_end }, .stderr = .{ .file = other_end } });
    other_end.close(init.io);

    var shown: std.ArrayList(u8) = .empty;
    var is_typed = false;
    while (true) {
        var buffer: [4096]u8 = undefined;
        // Linux gives an error when the program has closed the terminal.
        const len = posix.read(number, &buffer) catch break;
        if (len == 0) break;
        try shown.appendSlice(arena, buffer[0..len]);
        if (is_typed or std.mem.find(u8, shown.items, "): ") == null) continue;
        try terminal.writeStreamingAll(init.io, try std.mem.replaceOwned(u8, arena, arguments[0], "\\n", "\n"));
        is_typed = true;
    }
    try Io.File.stdout().writeStreamingAll(init.io, shown.items);
    const term = try child.wait(init.io);
    return if (term == .exited) term.exited else error.ProgramStopped;
}
