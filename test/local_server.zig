//! The part that the fake servers of the command tests share.
const std = @import("std");

const Io = std.Io;

/// Listens on a free port of this computer, and writes its number to the file.
pub fn listen(io: Io, arena: std.mem.Allocator, port_file: []const u8) !Io.net.Server {
    var address: Io.net.IpAddress = try .parse("127.0.0.1", 0);
    var server = try address.listen(io, .{});
    errdefer server.deinit(io);
    try write_port(io, arena, port_file, server.socket.address.getPort());
    return server;
}

pub fn write_port(io: Io, arena: std.mem.Allocator, port_file: []const u8, port: u16) !void {
    // The rename makes the file appear with its content.
    const temporary = try std.fmt.allocPrint(arena, "{s}.new", .{port_file});
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = temporary, .data = try std.fmt.allocPrint(arena, "{d}", .{port}) });
    try Io.Dir.cwd().rename(temporary, Io.Dir.cwd(), port_file, io);
}
