//! Tests the HTTP client with servers on this computer: one that sends the bytes of a list, and the TLS server of colibri.
const std = @import("std");
const cocuyo = @import("cocuyo");
const colibri = @import("colibri");
const http_client = @import("http_client.zig");
const Network = @import("network.zig").Network;
const stdx = @import("stdx");

const Address = http_client.Address;
const HttpClient = http_client.HttpClient;
const Io = std.Io;
const testing = std.testing;
const tls = colibri.tls;

const ipv4 = http_client.loopback_ipv4;
const ipv6 = http_client.loopback_ipv6;
const secret = "example-session-token";
const post: http_client.Request = .{ .headers = &.{.{ .name = "x-token", .value = secret }}, .body = "question" };

const random: std.Random.IoSource = .{ .io = testing.io };

fn crypto_context() stdx.crypto.Context {
    return stdx.crypto.init(.detect(), random.interface());
}

/// What the server does with one connection.
const Connection = struct {
    /// One for each request.
    answers: []const []const u8,
    /// The server waits for the end of the connection, and does not close it itself.
    stays_open: bool = false,
};

/// What the client sent.
const Seen = struct {
    requests: usize = 0,
    last: [4096]u8 = undefined,
    last_len: usize = 0,
};

/// Whether `bytes` are all of the request `post`, or all of a ClientHello.
fn is_whole(bytes: []const u8) bool {
    const record_header_bytes = 5;
    if (!std.mem.startsWith(u8, bytes, "\x16\x03")) return std.mem.find(u8, bytes, post.body) != null;
    return bytes.len >= record_header_bytes and bytes.len >= record_header_bytes + std.mem.readInt(u16, bytes[3..5], .big);
}

fn serve(io: Io, server: *Io.net.Server, connections: []const Connection, seen: *Seen) !void {
    for (connections) |connection| {
        var stream = try server.accept(io);
        defer stream.close(io);
        var read_buffer: [8192]u8 = undefined;
        var reader = stream.reader(io, &read_buffer);
        var writer = stream.writer(io, &.{});
        for (connection.answers) |answer| {
            while (!is_whole(reader.interface.buffered())) try reader.interface.fillMore();
            const bytes = reader.interface.buffered();
            @memcpy(seen.last[0..bytes.len], bytes);
            seen.last_len = bytes.len;
            reader.interface.tossBuffered();
            seen.requests += 1;
            try writer.interface.writeAll(answer);
        }
        if (connection.stays_open) _ = reader.interface.discardRemaining() catch {};
    }
}

/// It must not move after `init`.
const Fixture = struct {
    server: Io.net.Server,
    served: Io.Future(@typeInfo(@TypeOf(serve)).@"fn".return_type.?),
    seen: Seen = .{},
    network: *Network,
    http: HttpClient,
    memory: [64]u8 = undefined,

    fn init(fixture: *Fixture, connections: []const Connection, options: struct { addresses: []const Address = &.{ipv4}, trust: ?http_client.Trust = null, allow_classical_key_exchange: bool = false }) !void {
        const io = testing.io;
        var address: Io.net.IpAddress = try .parse("127.0.0.1", 0);
        fixture.* = .{ .server = try address.listen(io, .{}), .served = undefined, .network = undefined, .http = undefined };
        errdefer fixture.server.deinit(io);
        fixture.network = try .create(testing.allocator, io);
        errdefer fixture.network.destroy(testing.allocator);
        fixture.http.init(io, fixture.network, .{ .host = .{ .addresses = options.addresses }, .port = fixture.server.socket.address.getPort(), .authority = "localhost", .trust = options.trust, .allow_classical_key_exchange = options.allow_classical_key_exchange, .read_seconds_max = 1 }, crypto_context());
        fixture.served = try io.concurrent(serve, .{ io, &fixture.server, connections, &fixture.seen });
    }

    fn deinit(fixture: *Fixture) void {
        fixture.http.close();
        fixture.network.destroy(testing.allocator);
        fixture.served.cancel(testing.io) catch {};
        fixture.server.deinit(testing.io);
    }

    fn send(fixture: *Fixture) http_client.Error!http_client.Answer {
        return fixture.http.send(post, &fixture.memory);
    }
};

const hello = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello";

test "the client keeps a connection for the next request" {
    var fixture: Fixture = undefined;
    try fixture.init(&.{.{ .answers = &.{ hello, "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\n\r\n" } }}, .{});
    defer fixture.deinit();
    const answer = try fixture.send();
    try testing.expectEqual(200, answer.status);
    try testing.expectEqualStrings("hello", answer.body);
    try testing.expectEqual(503, (try fixture.send()).status);
}

test "an answer is whole when the server closes the connection right after it" {
    for ([_][]const u8{ hello, "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nhello" }) |bytes| {
        var fixture: Fixture = undefined;
        try fixture.init(&.{ .{ .answers = &.{bytes} }, .{ .answers = &.{bytes} } }, .{});
        defer fixture.deinit();
        for (0..2) |_| {
            // The client may see only after the next request that the server closed the connection.
            const answer = fixture.send() catch |err| if (err == error.ConnectionClosed) try fixture.send() else return err;
            try testing.expectEqualStrings("hello", answer.body);
        }
    }
}

test "the client tries each address of a server" {
    var fixture: Fixture = undefined;
    try fixture.init(&.{.{ .answers = &.{hello} }}, .{ .addresses = &.{ ipv6, ipv4 } });
    defer fixture.deinit();
    try testing.expectEqualStrings("hello", (try fixture.send()).body);
}

test "an answer that castor cannot take is an error" {
    for ([_]struct { http_client.Error, Connection }{
        .{ error.ConnectionClosed, .{ .answers = &.{""} } },
        .{ error.ConnectionClosed, .{ .answers = &.{"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nhello"} } },
        .{ error.Timeout, .{ .answers = &.{"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nhello"}, .stays_open = true } },
        .{ error.AnswerTooLong, .{ .answers = &.{"HTTP/1.1 200 OK\r\nContent-Length: 65\r\n\r\n"}, .stays_open = true } },
        .{ error.InvalidHttp, .{ .answers = &.{"HTTP/1.1 200 OK\r\nContent-Length: x\r\n\r\n"}, .stays_open = true } },
        .{ error.CompressedAnswer, .{ .answers = &.{"HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 1\r\n\r\n\x1f"}, .stays_open = true } },
    }) |case| {
        var fixture: Fixture = undefined;
        try fixture.init(&.{case[1]}, .{});
        defer fixture.deinit();
        try testing.expectError(case[0], fixture.send());
        // castor sent the request once. `aws_pacer.zig` decides about the next attempt.
        try testing.expectEqual(1, fixture.seen.requests);
        try testing.expect(!fixture.http.is_open);
    }
}

test "a header that is too long is an error, and castor sends nothing" {
    var fixture: Fixture = undefined;
    try fixture.init(&.{.{ .answers = &.{hello} }}, .{});
    defer fixture.deinit();
    const long: [8193]u8 = @splat('a');
    try testing.expectError(error.InvalidRequest, fixture.http.send(.{ .headers = &.{.{ .name = "x-token", .value = &long }}, .body = post.body }, &fixture.memory));
    try testing.expectEqual(0, fixture.seen.requests);
}

test "a server with no address that answers is an error" {
    var fixture: Fixture = undefined;
    try fixture.init(&.{}, .{ .addresses = &.{ ipv6, ipv6 } });
    defer fixture.deinit();
    try testing.expectError(error.NotConnected, fixture.send());
}

test "no secret stays in the memory of a closed client" {
    var fixture: Fixture = undefined;
    try fixture.init(&.{.{ .answers = &.{hello}, .stays_open = true }}, .{});
    defer fixture.deinit();
    _ = try fixture.send();
    const memory = std.mem.asBytes(&fixture.http);
    try testing.expect(std.mem.find(u8, memory, secret) != null);
    fixture.http.close();
    try testing.expectEqual(null, std.mem.find(u8, memory, secret));
}

const Roots = struct {
    der: [1024]u8 = undefined,
    space: [1]tls.Anchor = undefined,

    fn read(roots: *Roots, text: []const u8) ![]const tls.Anchor {
        return tls.pem.anchors(text, &roots.der, &roots.space);
    }

    /// Trusts a server that has a certificate for `localhost` from the authority in `text`.
    fn trust_localhost(roots: *Roots, text: []const u8) !http_client.Trust {
        return .{ .web_pki = .{ .anchors = try roots.read(text), .server_name = "localhost" } };
    }
};

/// The data of an extension in a TLS record that holds a ClientHello (RFC 8446, section 4.1.2).
fn extension_of(record: []const u8, wanted: u16) ![]const u8 {
    // The headers of the record and of the message, the version, and the random number.
    var reader: Io.Reader = .fixed(record[5 + 4 + 2 + 32 ..]);
    _ = try reader.take(try reader.takeByte()); // The session ID.
    _ = try reader.take(try reader.takeInt(u16, .big)); // The cipher suites.
    _ = try reader.take(try reader.takeByte()); // The compression methods.
    _ = try reader.takeInt(u16, .big);
    while (true) {
        const name = try reader.takeInt(u16, .big);
        const data = try reader.take(try reader.takeInt(u16, .big));
        if (name == wanted) return data;
    }
}

test "over TLS, the client offers only TLS 1.3 and the post-quantum key exchange" {
    var roots: Roots = .{};
    var fixture: Fixture = undefined;
    try fixture.init(&.{.{ .answers = &.{""} }}, .{ .trust = try roots.trust_localhost(@embedFile("test_tls/root.pem")) });
    defer fixture.deinit();
    // The server closes the connection in the handshake.
    try testing.expectError(error.HandshakeClosed, fixture.send());
    const record = fixture.seen.last[0..fixture.seen.last_len];
    const supported_versions = 43;
    const supported_groups = 10;
    const key_share = 51;
    const x25519_mlkem768 = "\x11\xec";
    try testing.expectEqualStrings("\x02\x03\x04", try extension_of(record, supported_versions));
    try testing.expectEqualStrings("\x00\x02" ++ x25519_mlkem768, try extension_of(record, supported_groups));
    const shares = try extension_of(record, key_share);
    try testing.expectEqualStrings(x25519_mlkem768, shares[2..4]);
    // The first share fills the list, so there is no other one.
    try testing.expectEqual(shares.len, 6 + std.mem.readInt(u16, shares[4..6], .big));
}

test "with the exception, the client still offers only TLS 1.3, and the post-quantum key exchange first" {
    var fixture: Fixture = undefined;
    try fixture.init(&.{.{ .answers = &.{""} }}, .{ .trust = .{ .pins = .{ .pins = &.{@splat(0)} } }, .allow_classical_key_exchange = true });
    defer fixture.deinit();
    try testing.expectError(error.HandshakeClosed, fixture.send());
    const record = fixture.seen.last[0..fixture.seen.last_len];
    try testing.expectEqualStrings("\x02\x03\x04", try extension_of(record, 43));
    // X25519MLKEM768, X25519 and P-256.
    try testing.expectEqualStrings("\x00\x06\x11\xec\x00\x1d\x00\x17", try extension_of(record, 10));
}

test "the client tries the next address when a server closes the connection during the handshake" {
    var roots: Roots = .{};
    var fixture: Fixture = undefined;
    const closes: Connection = .{ .answers = &.{""} };
    try fixture.init(&.{ closes, closes }, .{ .addresses = &.{ ipv4, ipv4 }, .trust = try roots.trust_localhost(@embedFile("test_tls/root.pem")) });
    defer fixture.deinit();
    try testing.expectError(error.HandshakeClosed, fixture.send());
    try testing.expectEqual(2, fixture.seen.requests);
}

test "a refused connection does not hide the handshake error of another address" {
    var roots: Roots = .{};
    var fixture: Fixture = undefined;
    // The server has no IPv6 address.
    try fixture.init(&.{.{ .answers = &.{""} }}, .{ .addresses = &.{ ipv4, http_client.loopback_ipv6 }, .trust = try roots.trust_localhost(@embedFile("test_tls/root.pem")) });
    defer fixture.deinit();
    try testing.expectError(error.HandshakeClosed, fixture.send());
}

test "the handshake has a time limit" {
    var roots: Roots = .{};
    var fixture: Fixture = undefined;
    try fixture.init(&.{.{ .answers = &.{}, .stays_open = true }}, .{ .trust = try roots.trust_localhost(@embedFile("test_tls/root.pem")) });
    defer fixture.deinit();
    fixture.http.server.handshake_seconds_max = 1;
    try testing.expectError(error.HandshakeTimeout, fixture.send());
}

test "the client resolves the name again after an error" {
    var roots: Roots = .{};
    var fixture: Fixture = undefined;
    try fixture.init(&.{.{ .answers = &.{""} }}, .{ .trust = try roots.trust_localhost(@embedFile("test_tls/root.pem")) });
    defer fixture.deinit();
    fixture.http.server.host = .{ .name = "server.example" };
    var hosts: cocuyo.hosts.Storage = .{};
    var resolv_conf: cocuyo.resolv_conf.Storage = .{};
    const settings = &fixture.network.resolver.settings;
    settings.* = .{ .config = cocuyo.resolv_conf.parse("", &resolv_conf), .hosts = cocuyo.hosts.parse("127.0.0.1 server.example\n", &hosts) };
    try testing.expectError(error.HandshakeClosed, fixture.send());
    // The server has no IPv6 address.
    settings.*.?.hosts = cocuyo.hosts.parse("::1 server.example\n", &hosts);
    try testing.expectError(error.NotConnected, fixture.send());
}

test "the client reports the alert of a server that refuses the handshake" {
    // handshake_failure, protocol_version, and a number that has no name.
    for ([_]u8{ 40, 70, 200 }) |description| {
        var roots: Roots = .{};
        var fixture: Fixture = undefined;
        try fixture.init(&.{.{ .answers = &.{&.{ 0x15, 3, 3, 0, 2, 2, description }}, .stays_open = true }}, .{ .trust = try roots.trust_localhost(@embedFile("test_tls/root.pem")) });
        defer fixture.deinit();
        try testing.expectError(error.TlsRefused, fixture.send());
        try testing.expectEqual(description, @intFromEnum(fixture.http.alert.?.description));
        try testing.expectEqual(.peer, fixture.http.alert.?.origin);
    }
}

const TlsServer = struct {
    const Engine = colibri.Server(.{ .tcp_connections = 1, .quic_connections = 1 });
    const App = struct {};
    const Router = colibri.server.Router(App, .{
        .error_handler = on_error,
        .routes = .{.{ .post, "/", answer }},
    }, .{ .requests = 1, .response_buffer_bytes = 256, .request_body_bytes = 256, .request_header_bytes = 0 });

    engine: Engine,
    router: Router,
    app: App = .{},
    tls_memory: [colibri.server.Config.tls_buffer_len(1)]u8,
    thread: std.Thread,

    fn start(server: *TlsServer, certificate: []const u8) !void {
        server.router.init();
        const crypto = crypto_context();
        try server.engine.init(&.{
            .host = "127.0.0.1",
            .port = 0,
            .identity = .{ .chain = certificate, .key = @embedFile("test_tls/key.pem") },
            .crypto = crypto,
            .unix_seconds = @intCast(Io.Clock.real.now(testing.io).toSeconds()),
            .engine = .{ .tls_buffer = &server.tls_memory, .cpu_features = crypto.features },
        }, &server.router, &server.app);
        errdefer server.engine.deinit();
        server.thread = try .spawn(.{}, run, .{server});
    }

    fn stop(server: *TlsServer) void {
        server.engine.shutdown();
        server.thread.join();
        server.engine.deinit();
    }

    fn run(server: *TlsServer) void {
        server.engine.run() catch |err| std.debug.panic("the server failed: {t}", .{err});
    }

    fn answer(_: *App, _: *colibri.server.RequestContext, _: *const colibri.server.Request, response: *colibri.server.Response) !void {
        try response.body().writeAll("hello");
        try response.end();
    }

    fn on_error(_: *App, _: *colibri.server.RequestContext, _: *const colibri.server.Request, _: anyerror, response: *colibri.server.Response) void {
        response.status = .internal_server_error;
    }
};

/// The explicit alignment is necessary: in a Debug build for x86-64, Zig 0.16 aligns this variable to 16 bytes without it.
var tls_server: TlsServer align(@alignOf(TlsServer)) = undefined;

/// Sends two requests to a server with `certificate`.
fn send_over_tls(http: *HttpClient, certificate: []const u8, root: []const u8, server_name: []const u8) !void {
    try tls_server.start(certificate);
    defer tls_server.stop();
    var roots: Roots = .{};
    const network: *Network = try .create(testing.allocator, testing.io);
    defer network.destroy(testing.allocator);
    var hosts: cocuyo.hosts.Storage = .{};
    var resolv_conf: cocuyo.resolv_conf.Storage = .{};
    network.resolver.settings = .{ .config = cocuyo.resolv_conf.parse("", &resolv_conf), .hosts = cocuyo.hosts.parse("127.0.0.1 server.example\n", &hosts) };
    http.init(testing.io, network, .{ .host = .{ .name = "server.example" }, .port = tls_server.engine.port(), .authority = "localhost", .trust = .{ .web_pki = .{ .anchors = try roots.read(root), .server_name = server_name } } }, crypto_context());
    defer http.close();
    var memory: [64]u8 = undefined;
    for (0..2) |_| try testing.expectEqualStrings("hello", (try http.send(post, &memory)).body);
}

test "the client sends requests to a server with a certificate that it trusts" {
    var http: HttpClient = undefined;
    try send_over_tls(&http, @embedFile("test_tls/server.pem"), @embedFile("test_tls/root.pem"), "localhost");
}

test "an error of a second connection says whether the server received the request" {
    var http: HttpClient = undefined;
    var roots: Roots = .{};
    var memory: [64]u8 = undefined;
    const network: *Network = try .create(testing.allocator, testing.io);
    defer network.destroy(testing.allocator);
    for ([_]http_client.Error{ error.NotConnected, error.HandshakeClosed }) |expected| {
        try tls_server.start(@embedFile("test_tls/server.pem"));
        const port = tls_server.engine.port();
        {
            defer tls_server.stop();
            http.init(testing.io, network, .{ .host = .{ .addresses = &.{ipv4} }, .port = port, .authority = "localhost", .trust = try roots.trust_localhost(@embedFile("test_tls/root.pem")) }, crypto_context());
            errdefer http.close();
            _ = try http.send(post, &memory);
        }
        defer http.close();
        // The client reads the end of the first connection.
        for (0..3) |_| try network.tick(50 * std.time.ns_per_ms);
        if (expected == error.NotConnected) {
            try testing.expectError(expected, http.send(post, &memory));
            continue;
        }
        var address: Io.net.IpAddress = try .parse("127.0.0.1", port);
        var listener = try address.listen(testing.io, .{ .reuse_address = true });
        defer listener.deinit(testing.io);
        var seen: Seen = .{};
        var served = try testing.io.concurrent(serve, .{ testing.io, &listener, &.{.{ .answers = &.{""} }}, &seen });
        defer served.cancel(testing.io) catch {};
        try testing.expectError(expected, http.send(post, &memory));
        try testing.expectEqual(1, seen.requests);
    }
}

test "the client refuses a wrong name, an expired certificate and a root that is unknown, expired or not a CA" {
    const server = @embedFile("test_tls/server.pem");
    const root = @embedFile("test_tls/root.pem");
    for ([_]struct { colibri.tls_provider.Alert, []const u8, []const u8, []const u8 }{
        .{ .bad_certificate, server, root, "example.com" },
        .{ .certificate_expired, @embedFile("test_tls/expired.pem"), root, "localhost" },
        .{ .certificate_expired, server, @embedFile("test_tls/expired_root.pem"), "localhost" },
        .{ .unsupported_certificate, server, @embedFile("test_tls/not_ca_root.pem"), "localhost" },
        .{ .unsupported_certificate, server, @embedFile("test_tls/no_key_usage_root.pem"), "localhost" },
        .{ .unsupported_certificate, server, @embedFile("test_tls/not_critical_root.pem"), "localhost" },
        .{ .bad_certificate, server, @embedFile("test_tls/version_1_root.pem"), "localhost" },
        .{ .unknown_ca, server, @embedFile("test_tls/other_root.pem"), "localhost" },
    }) |case| {
        var http: HttpClient = undefined;
        try testing.expectError(error.TlsRefused, send_over_tls(&http, case[1], case[2], case[3]));
        try testing.expectEqual(case[0], http.alert.?.description);
        try testing.expectEqual(.local, http.alert.?.origin);
    }
}
