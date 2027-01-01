//! Tests the lookup of names with a DNS server on this computer.
const std = @import("std");
const castor = @import("castor");
const cocuyo = @import("cocuyo");
const colibri = @import("colibri");
const network_module = @import("network.zig");

const Address = colibri.client.Address;
const Io = std.Io;
const Network = network_module.Network;
const testing = std.testing;

const type_a = 1;
const type_aaaa = 28;

/// What the DNS server says about one family.
const Records = struct {
    /// The code of the answer (RFC 1035, section 4.1.1).
    code: u4 = 0,
    /// The bytes of each address.
    addresses: []const []const u8 = &.{},
};

const no_such_name: Records = .{ .code = 3 };
const failed: Records = .{ .code = 2 };

/// Answers each question, until the test cancels it.
fn serve(io: Io, socket: *const Io.net.Socket, ipv4: Records, ipv6: Records) !void {
    while (true) {
        var question: [512]u8 = undefined;
        const message = try socket.receive(io, &question);
        var answer: [512]u8 = undefined;
        var writer: Io.Writer = .fixed(&answer);
        try write_answer(&writer, message.data, ipv4, ipv6);
        try socket.send(io, &message.from, writer.buffered());
    }
}

fn write_answer(writer: *Io.Writer, question: []const u8, ipv4: Records, ipv6: Records) !void {
    const header_bytes = 12;
    // The name ends with an empty label. The type and the class come after it.
    const type_at = std.mem.findScalarPos(u8, question, header_bytes, 0).? + 1;
    const kind = std.mem.readInt(u16, question[type_at..][0..2], .big);
    const records = if (kind == type_a) ipv4 else ipv6;
    try writer.writeAll(question[0..2]);
    // A response of a server that offers recursion, with one question.
    try writer.writeAll(&.{ 0x81, 0x80 | @as(u8, records.code), 0, 1 });
    try writer.writeInt(u16, @intCast(records.addresses.len), .big);
    try writer.writeAll(&.{ 0, 0, 0, 0 });
    try writer.writeAll(question[header_bytes .. type_at + 4]);
    for (records.addresses) |address| {
        // A pointer to the name of the question, the type, the class IN, and 60 seconds.
        try writer.writeAll(&.{ 0xc0, header_bytes });
        try writer.writeInt(u16, kind, .big);
        try writer.writeAll(&.{ 0, 1, 0, 0, 0, 60 });
        try writer.writeInt(u16, @intCast(address.len), .big);
        try writer.writeAll(address);
    }
}

/// It must not move after `init`.
const Fixture = struct {
    socket: Io.net.Socket,
    served: ?Io.Future(@typeInfo(@TypeOf(serve)).@"fn".return_type.?),
    network: *Network,
    hosts: cocuyo.hosts.Storage = .{},
    resolv_conf: cocuyo.resolv_conf.Storage = .{},
    servers: [1]cocuyo.Server = undefined,
    memory: [Network.addresses_max]Address = undefined,

    /// With null, the DNS server never answers.
    fn init(fixture: *Fixture, records: ?[2]Records) !void {
        const io = testing.io;
        const address: Io.net.IpAddress = try .parse("127.0.0.1", 0);
        fixture.* = .{ .socket = try address.bind(io, .{ .mode = .dgram }), .served = null, .network = undefined };
        errdefer fixture.socket.close(io);
        fixture.network = try .create(testing.allocator, io);
        errdefer fixture.network.destroy(testing.allocator);
        fixture.servers[0] = .{ .endpoint = .{ .address = cocuyo.Address.parse("127.0.0.1").?, .port = fixture.socket.address.getPort() } };
        var config = cocuyo.resolv_conf.parse("", &fixture.resolv_conf);
        config.servers = &fixture.servers;
        fixture.network.lookup.settings = .{ .config = config, .hosts = cocuyo.hosts.parse("192.0.2.7 bmc.example\n2001:db8::7 bmc.example\n", &fixture.hosts) };
        if (records) |both| fixture.served = try io.concurrent(serve, .{ io, &fixture.socket, both[0], both[1] });
    }

    fn deinit(fixture: *Fixture) void {
        fixture.network.destroy(testing.allocator);
        if (fixture.served) |*served| served.cancel(testing.io) catch {};
        fixture.socket.close(testing.io);
    }

    fn expect(fixture: *Fixture, name: []const u8, expected: []const []const u8) !void {
        const found = try fixture.network.find(name, &fixture.memory);
        try testing.expectEqual(expected.len, found.len);
        for (expected, found) |bytes, address| try testing.expectEqual(Address.init(bytes, 0), address);
    }
};

const one = &.{ 192, 0, 2, 1 };
const two = &.{ 192, 0, 2, 2 };
const ipv6_one = "\x20\x01\x0d\xb8" ++ "\x00" ** 11 ++ "\x01";

test "a name has its IPv4 addresses first, and then its IPv6 addresses" {
    var fixture: Fixture = undefined;
    try fixture.init(.{ .{ .addresses = &.{ one, two } }, .{ .addresses = &.{ipv6_one} } });
    defer fixture.deinit();
    // The second lookup uses the same resolver.
    for (0..2) |_| try fixture.expect("server.example", &.{ one, two, ipv6_one });
}

test "castor tries a limited number of addresses" {
    var fixture: Fixture = undefined;
    const count = castor.limits.http_addresses_per_family_max;
    try fixture.init(.{ .{ .addresses = &@as([count + 1][]const u8, @splat(one)) }, .{} });
    defer fixture.deinit();
    try fixture.expect("server.example", &@as([count][]const u8, @splat(one)));
}

test "one family is enough" {
    for ([_]Records{ .{}, failed }) |other| {
        for ([_][2]Records{ .{ .{ .addresses = &.{one} }, other }, .{ other, .{ .addresses = &.{ipv6_one} } } }, [_][]const u8{ one, ipv6_one }) |records, expected| {
            var fixture: Fixture = undefined;
            try fixture.init(records);
            defer fixture.deinit();
            try fixture.expect("server.example", &.{expected});
        }
    }
}

test "a name without an address, and a DNS server that fails" {
    for ([_]struct { network_module.LookupError, [2]Records }{
        .{ error.NameNotFound, .{ no_such_name, no_such_name } },
        .{ error.NameNotFound, .{ .{}, .{} } },
        .{ error.NameServerFailed, .{ failed, failed } },
        .{ error.NameServerFailed, .{ .{}, failed } },
    }) |case| {
        var fixture: Fixture = undefined;
        try fixture.init(case[1]);
        defer fixture.deinit();
        try testing.expectError(case[0], fixture.network.find("server.example", &fixture.memory));
    }
}

test "castor stops a lookup that takes too long, and the next one works" {
    var fixture: Fixture = undefined;
    try fixture.init(null);
    defer fixture.deinit();
    fixture.network.lookup_seconds_max = 1;
    const started = Io.Clock.awake.now(testing.io);
    try testing.expectError(error.NameServerFailed, fixture.network.find("server.example", &fixture.memory));
    try testing.expect(started.durationTo(Io.Clock.awake.now(testing.io)).toSeconds() < 4);
    fixture.served = try testing.io.concurrent(serve, .{ testing.io, &fixture.socket, Records{ .addresses = &.{one} }, Records{} });
    try fixture.expect("server.example", &.{one});
}

test "a name of the hosts file needs no DNS server" {
    var fixture: Fixture = undefined;
    try fixture.init(null);
    defer fixture.deinit();
    try fixture.expect("bmc.example", &.{ &.{ 192, 0, 2, 7 }, "\x20\x01\x0d\xb8" ++ "\x00" ** 11 ++ "\x07" });
}

test "a text that is no name" {
    var fixture: Fixture = undefined;
    try fixture.init(null);
    defer fixture.deinit();
    try testing.expectError(error.NameNotFound, fixture.network.find("a" ** 64 ++ ".example", &fixture.memory));
}

test "a lookup after a pause has its whole time" {
    var fixture: Fixture = undefined;
    try fixture.init(.{ .{ .addresses = &.{one} }, .{} });
    defer fixture.deinit();
    fixture.network.lookup_seconds_max = 1;
    try fixture.expect("server.example", &.{one});
    // The clock of the reactor does not run in the pause.
    try testing.io.sleep(.fromMilliseconds(1100), .awake);
    try fixture.expect("server.example", &.{one});
}

test "castor can look up a name after it had no socket for one of the DNS servers" {
    var fixture: Fixture = undefined;
    try fixture.init(.{ .{ .addresses = &.{one} }, .{} });
    defer fixture.deinit();
    const config = &fixture.network.lookup.settings.?.config;
    // The second server needs a socket with an address that this computer does not have.
    config.servers = &.{ fixture.servers[0], .{ .endpoint = .{ .address = cocuyo.Address.parse("::1").?, .port = 53 } } };
    config.local_address = cocuyo.Address.parse("2001:db8::1").?;
    try testing.expectError(error.NoResources, fixture.network.find("server.example", &fixture.memory));
    // The hosts file needs no socket.
    try testing.expectEqual(2, (try fixture.network.find("bmc.example", &fixture.memory)).len);
    config.servers = &fixture.servers;
    config.local_address = null;
    try fixture.expect("server.example", &.{one});
}

test "castor can look up a name after it left a lookup" {
    var fixture: Fixture = undefined;
    try fixture.init(.{ .{ .addresses = &.{one} }, .{} });
    defer fixture.deinit();
    try fixture.expect("server.example", &.{one});
    const question = (try fixture.network.lookup.find_in_files(testing.io, "server.example")).?;
    try fixture.network.lookup.ask(&question);
    fixture.network.lookup.abandon();
    try fixture.expect("server.example", &.{one});
}
