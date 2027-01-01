//! Serves an AWS identity and one VPC over HTTP on this computer, for redfish_test.sh. It has no other resource, and checks no signature.
//! Usage: fake_ec2 <file for the port>
const std = @import("std");
const local_server = @import("local_server.zig");

const Io = std.Io;

const vpcs = "<vpcSet><item><vpcId>vpc-0123456789abcdef0</vpcId><ownerId>111122223333</ownerId><cidrBlock>10.0.0.0/16</cidrBlock><state>available</state>" ++
    "<tagSet><item><key>team</key><value>network</value></item></tagSet></item></vpcSet>";

/// castor checks that the credentials belong to the account of the file before it reads anything else.
const identity = "<GetCallerIdentityResult><Arn>arn:aws:sts::111122223333:assumed-role/castor/castor</Arn><UserId>a</UserId>" ++
    "<Account>111122223333</Account></GetCallerIdentityResult>";

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    var server = try local_server.listen(init.io, arena, arguments[1]);
    defer server.deinit(init.io);
    while (true) {
        var stream = try server.accept(init.io);
        defer stream.close(init.io);
        answer(init.io, arena, &stream) catch |err| std.debug.print("fake_ec2: {t}\n", .{err});
    }
}

fn answer(io: Io, arena: std.mem.Allocator, stream: *Io.net.Stream) !void {
    var read_buffer: [8192]u8 = undefined;
    var write_buffer: [4096]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    var writer = stream.writer(io, &write_buffer);
    var http: std.http.Server = .init(&reader.interface, &writer.interface);
    var request = try http.receiveHead();
    const len = request.head.content_length orelse return error.NoLength;
    var body_buffer: [1024]u8 = undefined;
    const body = try (try request.readerExpectContinue(&body_buffer)).readAlloc(arena, @intCast(len));
    // The body starts with the action, and the root element of the answer has its name.
    const action = std.mem.cutScalar(u8, std.mem.cutPrefix(u8, body, "Action=") orelse return error.NoAction, '&') orelse return error.NoAction;
    try request.respond(try std.fmt.allocPrint(arena, "<{s}Response>{s}</{s}Response>", .{ action[0], content_of(action[0], body), action[0] }), .{ .keep_alive = false });
}

fn content_of(action: []const u8, body: []const u8) []const u8 {
    if (std.mem.eql(u8, action, "GetCallerIdentity")) return identity;
    // castor also asks for the VPCs that it manages, and this one is not among them.
    const has_vpc = std.mem.eql(u8, action, "DescribeVpcs") and std.mem.find(u8, body, "=network") != null;
    return if (has_vpc) vpcs else "";
}
