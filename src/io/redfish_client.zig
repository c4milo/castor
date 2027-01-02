//! Sends the requests of a Redfish session to a BMC with HTTPS, or to a program on this computer, such as an emulator.
const std = @import("std");
const castor = @import("castor");
const http_client = @import("http_client.zig");
const Network = @import("network.zig").Network;
const redfish = @import("redfish");
const stdx = @import("stdx");

const Address = http_client.Address;
const Allocator = std.mem.Allocator;
const Answer = http_client.Answer;
const Header = http_client.Header;
const HttpClient = http_client.HttpClient;
const Io = std.Io;
const Request = redfish.message.Request;
const Response = redfish.message.Response;
const limits = castor.limits;

/// It must not move after `init`.
pub const RedfishClient = struct {
    network: *Network,
    http: HttpClient,
    /// `http` has a slice of them.
    addresses: [addresses_max]Address,
    /// Holds the body and the headers of the last answer.
    answer: []u8,

    pub const Options = struct {
        /// The one of a `redfish.service`. It must live as long as the client.
        url: []const u8,
        /// The keys that the BMC can have. castor uses them only for HTTPS. They must live as long as the client.
        pins: []const http_client.Pin,
        allow_classical_key_exchange: bool,
    };

    pub fn init(client: *RedfishClient, gpa: Allocator, io: Io, options: Options, crypto: stdx.crypto.Context) (Allocator.Error || error{NoNameLookup})!void {
        // The check of the `redfish.service` passed.
        const url = castor.parse_redfish_url(options.url) catch unreachable;
        client.addresses, const addresses_len = try addresses_of(url.host);
        client.answer = try gpa.alloc(u8, limits.redfish_answer_bytes);
        errdefer gpa.free(client.answer);
        client.network = try .create(gpa, io);
        client.http.init(io, client.network, .{
            .host = .{ .addresses = client.addresses[0..addresses_len] },
            .port = url.port,
            .authority = authority_of(options.url),
            .trust = if (url.scheme == .https) .{ .pins = .{ .pins = options.pins } } else null,
            .allow_classical_key_exchange = options.allow_classical_key_exchange,
            .read_seconds_max = limits.redfish_read_seconds_max,
        }, crypto);
    }

    pub fn deinit(client: *RedfishClient, gpa: Allocator) void {
        client.http.close();
        client.network.destroy(gpa);
        // The answer to a login has a token.
        std.crypto.secureZero(u8, client.answer);
        gpa.free(client.answer);
        client.* = undefined;
    }

    pub fn interface(client: *RedfishClient) redfish.message.Client {
        return .{ .context = client, .send = send, .wait = wait };
    }

    fn wait(context: *anyopaque, milliseconds: u32) anyerror!void {
        const client: *RedfishClient = @ptrCast(@alignCast(context));
        try client.http.io.sleep(.fromMilliseconds(milliseconds), .awake);
    }

    fn send(context: *anyopaque, request: *const Request) anyerror!Response {
        const client: *RedfishClient = @ptrCast(@alignCast(context));
        // A BMC can close a connection that waits. A change on it would then fail, and castor could not know whether it happened.
        defer client.http.close();
        // The longest user name and password that fit in the memory of the header.
        var authorization: [authorization_bytes_max]u8 = undefined;
        defer std.crypto.secureZero(u8, &authorization);
        var headers: Headers = .{};
        try headers.add_authentication(request.authentication, &authorization);
        if (request.if_match) |etag| try headers.add("if-match", etag);
        if (request.body.len > 0) try headers.add("content-type", "application/json");
        const answer = try client.http.send(.{
            .method = @tagName(request.method),
            .path = request.path,
            .headers = headers.fields[0..headers.len],
            .body = request.body,
        }, client.answer);
        return client.keep(answer);
    }

    /// Copies the headers behind the body, because those of `answer` end with the connection.
    fn keep(client: *RedfishClient, answer: Answer) error{AnswerTooLong}!Response {
        var rest: Io.Writer = .fixed(client.answer[answer.body.len..]);
        var response: Response = .{ .status = answer.status, .body = answer.body };
        inline for (.{ .{ "location", "location" }, .{ "x-auth-token", "token" }, .{ "etag", "etag" } }) |pair| {
            if (answer.headers.get(pair[0])) |value| {
                const start = rest.end;
                rest.writeAll(value) catch return error.AnswerTooLong;
                @field(response, pair[1]) = rest.buffered()[start..];
            }
        }
        return response;
    }
};

/// `localhost` has an IPv4 address and an IPv6 address.
const addresses_max = 2;

/// This function looks up no name, so that `localhost` cannot be another computer.
pub fn addresses_of(host: []const u8) error{NoNameLookup}!struct { [addresses_max]Address, usize } {
    if (std.mem.eql(u8, host, "localhost")) return .{ .{ http_client.loopback_ipv4, http_client.loopback_ipv6 }, 2 };
    const is_ipv6 = host[0] == '[';
    const text = if (is_ipv6) host[1 .. host.len - 1] else host;
    const parsed = Io.net.IpAddress.parse(text, 0) catch return error.NoNameLookup;
    const address: Address = switch (parsed) {
        .ip4 => |ip4| .init(&ip4.bytes, 0),
        .ip6 => |ip6| .init(&ip6.bytes, 0),
    };
    return .{ .{ address, undefined }, 1 };
}

/// The host, and the port if the URL has one.
fn authority_of(url: []const u8) []const u8 {
    _, const rest = std.mem.cut(u8, url, "://").?;
    return std.mem.cutSuffix(u8, rest, "/") orelse rest;
}

/// The token or the login, the ETag, and the type of the body.
const headers_max = 3;

const Headers = struct {
    fields: [headers_max]Header = undefined,
    len: usize = 0,

    fn add(headers: *Headers, name: []const u8, value: []const u8) error{InvalidAnswer}!void {
        // A token or an ETag of a BMC. A line end in it would start another header.
        for (value) |byte| if (!std.ascii.isPrint(byte)) return error.InvalidAnswer;
        headers.fields[headers.len] = .{ .name = name, .value = value };
        headers.len += 1;
    }

    fn add_authentication(headers: *Headers, authentication: redfish.message.Authentication, buffer: *[authorization_bytes_max]u8) error{ LoginTooLong, InvalidAnswer }!void {
        switch (authentication) {
            .none => {},
            .token => |token| try headers.add("x-auth-token", token),
            .basic => |login| try headers.add("authorization", try write_basic(login, buffer)),
        }
    }
};

const basic_scheme = "Basic ";
const login_bytes_max = 2048;
const authorization_bytes_max = basic_scheme.len + std.base64.standard.Encoder.calcSize(login_bytes_max);

/// RFC 7617, section 2.
fn write_basic(login: redfish.message.Credentials, buffer: *[authorization_bytes_max]u8) error{LoginTooLong}![]const u8 {
    var text: [login_bytes_max]u8 = undefined;
    defer std.crypto.secureZero(u8, &text);
    const plain = std.fmt.bufPrint(&text, "{s}:{s}", .{ login.username, login.password }) catch return error.LoginTooLong;
    @memcpy(buffer[0..basic_scheme.len], basic_scheme);
    return buffer[0 .. basic_scheme.len + std.base64.standard.Encoder.encode(buffer[basic_scheme.len..], plain).len];
}

test "the login of RFC 7617, section 2" {
    var buffer: [authorization_bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings("Basic QWxhZGRpbjpvcGVuIHNlc2FtZQ==", try write_basic(.{ .username = "Aladdin", .password = "open sesame" }, &buffer));
    try std.testing.expectError(error.LoginTooLong, write_basic(.{ .username = "Aladdin", .password = "a" ** login_bytes_max }, &buffer));
}

test "a line end in an ETag starts no other header" {
    var headers: Headers = .{};
    try std.testing.expectError(error.InvalidAnswer, headers.add("if-match", "\"5\"\nX-Other: a"));
}

const random: std.Random.IoSource = .{ .io = std.testing.io };

/// Accepts one connection, sends `bytes`, and waits for the end of the connection.
fn answer_once(io: Io, server: *Io.net.Server, bytes: []const u8, seen: *[1024]u8) !usize {
    var stream = try server.accept(io);
    defer stream.close(io);
    var read_buffer: [1024]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    while (std.mem.find(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
    const head = reader.interface.buffered();
    @memcpy(seen[0..head.len], head);
    reader.interface.tossBuffered();
    var writer = stream.writer(io, &.{});
    try writer.interface.writeAll(bytes);
    _ = reader.interface.discardRemaining() catch {};
    return head.len;
}

test "a request and its answer" {
    const io = std.testing.io;
    var address: Io.net.IpAddress = try .parse("127.0.0.1", 0);
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    var url: [64]u8 = undefined;
    var client: RedfishClient = undefined;
    try client.init(std.testing.allocator, io, .{ .url = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}", .{server.socket.address.getPort()}), .pins = &.{}, .allow_classical_key_exchange = false }, stdx.crypto.init(.detect(), random.interface()));
    defer client.deinit(std.testing.allocator);
    var seen: [1024]u8 = undefined;
    var served = try io.concurrent(answer_once, .{ io, &server, "HTTP/1.1 201 Created\r\nLocation: /redfish/v1/a\r\nX-Auth-Token: b\r\nETag: \"c\"\r\nContent-Length: 2\r\n\r\n{}", &seen });
    defer _ = served.cancel(io) catch {};
    const interface = client.interface();
    const response = try interface.send(interface.context, &.{ .method = .PATCH, .path = "/redfish/v1/d?e=1", .authentication = .{ .token = "f" }, .body = "{}", .if_match = "\"g\"" });
    try std.testing.expectEqual(201, response.status);
    try std.testing.expectEqualStrings("{}", response.body);
    try std.testing.expectEqualStrings("/redfish/v1/a", response.location.?);
    try std.testing.expectEqualStrings("b", response.token.?);
    try std.testing.expectEqualStrings("\"c\"", response.etag.?);
    // The client closed the connection, so the server is done.
    const head = seen[0..try served.await(io)];
    try std.testing.expect(std.mem.startsWith(u8, head, "PATCH /redfish/v1/d?e=1 HTTP/1.1\r\n"));
    for ([_][]const u8{ "x-auth-token: f\r\n", "if-match: \"g\"\r\n", "content-type: application/json\r\n" }) |line| {
        try std.testing.expect(std.ascii.findIgnoreCase(head, line) != null);
    }
}

test "a BMC that never answers" {
    const io = std.testing.io;
    var address: Io.net.IpAddress = try .parse("127.0.0.1", 0);
    // The system accepts the connection, and nobody reads from it.
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    var url: [64]u8 = undefined;
    var client: RedfishClient = undefined;
    try client.init(std.testing.allocator, io, .{ .url = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}", .{server.socket.address.getPort()}), .pins = &.{}, .allow_classical_key_exchange = false }, stdx.crypto.init(.detect(), random.interface()));
    defer client.deinit(std.testing.allocator);
    client.http.server.read_seconds_max = 1;
    const interface = client.interface();
    try std.testing.expectError(error.Timeout, interface.send(interface.context, &.{ .method = .GET, .path = "/redfish/v1/" }));
}

test "the addresses of a BMC" {
    for ([_]struct { []const u8, []const []const u8 }{
        .{ "192.0.2.10", &.{&.{ 192, 0, 2, 10 }} },
        .{ "[2001:db8::10]", &.{"\x20\x01\x0d\xb8" ++ "\x00" ** 11 ++ "\x10"} },
        .{ "localhost", &.{ &.{ 127, 0, 0, 1 }, "\x00" ** 15 ++ "\x01" } },
    }) |case| {
        const addresses, const len = try addresses_of(case[0]);
        try std.testing.expectEqual(case[1].len, len);
        for (case[1], addresses[0..len]) |bytes, address| try std.testing.expectEqual(Address.init(bytes, 0), address);
    }
    try std.testing.expectError(error.NoNameLookup, addresses_of("web-1.example.com"));
}

test "the host header has the port of the URL" {
    for ([_]struct { []const u8, []const u8 }{
        .{ "https://192.0.2.10", "192.0.2.10" },
        .{ "https://192.0.2.10/", "192.0.2.10" },
        .{ "https://[2001:db8::10]:8443/", "[2001:db8::10]:8443" },
    }) |case| try std.testing.expectEqualStrings(case[1], authority_of(case[0]));
}
