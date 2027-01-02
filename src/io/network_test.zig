//! Tests name lookups with a local DNS server.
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

/// The answer of the DNS server for one record type.
const Records = struct {
    /// The code of the answer (RFC 1035, section 4.1.1).
    response_code: u4 = 0,
    /// The bytes of each address.
    addresses: []const []const u8 = &.{},
};

const nxdomain: Records = .{ .response_code = 3 };
const servfail: Records = .{ .response_code = 2 };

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
    const record_type = std.mem.readInt(u16, question[type_at..][0..2], .big);
    const records = if (record_type == type_a) ipv4 else ipv6;
    try writer.writeAll(question[0..2]);
    // A response of a server that offers recursion, with one question.
    try writer.writeAll(&.{ 0x81, 0x80 | @as(u8, records.response_code), 0, 1 });
    try writer.writeInt(u16, @intCast(records.addresses.len), .big);
    try writer.writeAll(&.{ 0, 0, 0, 0 });
    try writer.writeAll(question[header_bytes .. type_at + 4]);
    for (records.addresses) |address| {
        // A pointer to the name of the question, the type, the class IN, and 60 seconds.
        try writer.writeAll(&.{ 0xc0, header_bytes });
        try writer.writeInt(u16, record_type, .big);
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
        fixture.network.resolver.settings = .{ .config = config, .hosts = cocuyo.hosts.parse("192.0.2.7 bmc.example\n2001:db8::7 bmc.example\n", &fixture.hosts) };
        if (records) |both| fixture.served = try io.concurrent(serve, .{ io, &fixture.socket, both[0], both[1] });
    }

    fn deinit(fixture: *Fixture) void {
        fixture.network.destroy(testing.allocator);
        if (fixture.served) |*served| served.cancel(testing.io) catch {};
        fixture.socket.close(testing.io);
    }

    fn expect(fixture: *Fixture, name: []const u8, expected: []const []const u8) !void {
        const resolved = try fixture.network.resolve(name, &fixture.memory);
        try testing.expectEqual(expected.len, resolved.len);
        for (expected, resolved) |bytes, address| try testing.expectEqual(Address.init(bytes, 0), address);
    }
};

const ipv4_first = &.{ 192, 0, 2, 1 };
const ipv4_second = &.{ 192, 0, 2, 2 };
const ipv6_first = "\x20\x01\x0d\xb8" ++ "\x00" ** 11 ++ "\x01";

test "IPv4 addresses come before IPv6 addresses" {
    var fixture: Fixture = undefined;
    try fixture.init(.{ .{ .addresses = &.{ ipv4_first, ipv4_second } }, .{ .addresses = &.{ipv6_first} } });
    defer fixture.deinit();
    // The second lookup uses the same resolver.
    for (0..2) |_| try fixture.expect("server.example", &.{ ipv4_first, ipv4_second, ipv6_first });
}

test "the number of addresses has a limit" {
    var fixture: Fixture = undefined;
    const count = castor.limits.http_addresses_per_family_max;
    try fixture.init(.{ .{ .addresses = &@as([count + 1][]const u8, @splat(ipv4_first)) }, .{} });
    defer fixture.deinit();
    try fixture.expect("server.example", &@as([count][]const u8, @splat(ipv4_first)));
}

test "a name can have only IPv4 or only IPv6 addresses" {
    for ([_]Records{ .{}, servfail }) |other| {
        for ([_][2]Records{ .{ .{ .addresses = &.{ipv4_first} }, other }, .{ other, .{ .addresses = &.{ipv6_first} } } }, [_][]const u8{ ipv4_first, ipv6_first }) |records, expected| {
            var fixture: Fixture = undefined;
            try fixture.init(records);
            defer fixture.deinit();
            try fixture.expect("server.example", &.{expected});
        }
    }
}

test "a name without an address and a failed DNS server are different errors" {
    for ([_]struct { network_module.LookupError, [2]Records }{
        .{ error.NameNotFound, .{ nxdomain, nxdomain } },
        .{ error.NameNotFound, .{ .{}, .{} } },
        .{ error.NameServerFailed, .{ servfail, servfail } },
        .{ error.NameServerFailed, .{ .{}, servfail } },
    }) |case| {
        var fixture: Fixture = undefined;
        try fixture.init(case[1]);
        defer fixture.deinit();
        try testing.expectError(case[0], fixture.network.resolve("server.example", &fixture.memory));
    }
}

test "a lookup has a time limit, and the next lookup works" {
    var fixture: Fixture = undefined;
    try fixture.init(null);
    defer fixture.deinit();
    fixture.network.lookup_seconds_max = 1;
    const started = Io.Clock.awake.now(testing.io);
    try testing.expectError(error.NameServerFailed, fixture.network.resolve("server.example", &fixture.memory));
    try testing.expect(started.durationTo(Io.Clock.awake.now(testing.io)).toSeconds() < 4);
    fixture.served = try testing.io.concurrent(serve, .{ testing.io, &fixture.socket, Records{ .addresses = &.{ipv4_first} }, Records{} });
    try fixture.expect("server.example", &.{ipv4_first});
}

test "a name in the hosts file needs no DNS server" {
    var fixture: Fixture = undefined;
    try fixture.init(null);
    defer fixture.deinit();
    try fixture.expect("bmc.example", &.{ &.{ 192, 0, 2, 7 }, "\x20\x01\x0d\xb8" ++ "\x00" ** 11 ++ "\x07" });
}

test "a name with a label of 64 characters is not found" {
    var fixture: Fixture = undefined;
    try fixture.init(null);
    defer fixture.deinit();
    try testing.expectError(error.NameNotFound, fixture.network.resolve("a" ** 64 ++ ".example", &fixture.memory));
}

test "a pause before a lookup does not reduce its time limit" {
    var fixture: Fixture = undefined;
    try fixture.init(.{ .{ .addresses = &.{ipv4_first} }, .{} });
    defer fixture.deinit();
    fixture.network.lookup_seconds_max = 1;
    try fixture.expect("server.example", &.{ipv4_first});
    // The clock of the reactor does not run in the pause.
    try testing.io.sleep(.fromMilliseconds(1100), .awake);
    try fixture.expect("server.example", &.{ipv4_first});
}

test "castor skips a DNS server whose socket cannot open, and a lookup works after one with no server" {
    var fixture: Fixture = undefined;
    try fixture.init(.{ .{ .addresses = &.{ipv4_first} }, .{} });
    defer fixture.deinit();
    const config = &fixture.network.resolver.settings.?.config;
    // This server needs a socket with an address that this computer does not have.
    const unusable_server: cocuyo.Server = .{ .endpoint = .{ .address = cocuyo.Address.parse("::1").?, .port = 53 } };
    config.servers = &.{unusable_server};
    config.local_address = cocuyo.Address.parse("2001:db8::1").?;
    try testing.expectError(error.NoResources, fixture.network.resolve("server.example", &fixture.memory));
    // The hosts file needs no socket.
    try testing.expectEqual(2, (try fixture.network.resolve("bmc.example", &fixture.memory)).len);
    config.servers = &.{ unusable_server, fixture.servers[0] };
    try fixture.expect("server.example", &.{ipv4_first});
}
