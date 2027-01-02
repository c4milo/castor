//! Where the emulator of AWS is.
const std = @import("std");
const http_client = @import("http_client.zig");

const Address = http_client.Address;

/// The slices are those of the text.
pub const LocalEndpoint = struct {
    /// castor does not look up the host of the emulator, so that `localhost` cannot be another computer.
    addresses: []const Address,
    port: u16,
    /// The host and the port, as the request signs and sends them.
    authority: []const u8,
    /// For a message. It has no password, because `parse` refuses one.
    url: []const u8,
    is_tls: bool,

    pub const Error = error{
        NotLocalEndpoint,
        /// An `https` URL needs a host name, because castor compares the certificate with a name and not with an IP address.
        HttpsWithIpAddress,
    };

    /// The one host that a certificate can name.
    pub const tls_host = "localhost";

    const ipv4 = http_client.loopback_ipv4;
    const ipv6 = http_client.loopback_ipv6;
    const local_hosts = [_]struct { []const u8, []const Address }{
        .{ "127.0.0.1", &.{ipv4} },
        .{ "[::1]", &.{ipv6} },
        .{ tls_host, &.{ ipv4, ipv6 } },
    };

    /// Takes a URL such as `http://127.0.0.1:5000` or `https://localhost:5000`. It refuses every host but this computer, because
    /// castor does not call AWS yet.
    pub fn parse(text: []const u8) Error!LocalEndpoint {
        const after_https = std.mem.cutPrefix(u8, text, "https://");
        const is_tls = after_https != null;
        const rest = after_https orelse std.mem.cutPrefix(u8, text, "http://") orelse return error.NotLocalEndpoint;
        const authority = std.mem.cutSuffix(u8, rest, "/") orelse rest;
        if (std.mem.findAny(u8, authority, "/?#@%") != null) return error.NotLocalEndpoint;
        const uri = std.Uri.parse(text) catch return error.NotLocalEndpoint;
        for (local_hosts) |local| {
            const port = std.mem.cutPrefix(u8, authority, local[0]) orelse continue;
            if (port.len > 0 and port[0] != ':') continue;
            if (is_tls and !std.mem.eql(u8, local[0], tls_host)) return error.HttpsWithIpAddress;
            return .{ .addresses = local[1], .port = uri.port orelse default_port(is_tls), .authority = authority, .url = text, .is_tls = is_tls };
        }
        return error.NotLocalEndpoint;
    }

    fn default_port(is_tls: bool) u16 {
        return if (is_tls) 443 else 80;
    }
};

test "each name of this computer has its addresses" {
    const endpoint: LocalEndpoint = try .parse("http://[::1]:5000");
    try std.testing.expectEqual(1, endpoint.addresses.len);
    try std.testing.expectEqual(16, endpoint.addresses[0].len);
    try std.testing.expectEqualStrings("[::1]:5000", endpoint.authority);
    try std.testing.expectEqual(5000, endpoint.port);
    const named: LocalEndpoint = try .parse("http://localhost");
    try std.testing.expectEqual(2, named.addresses.len);
    try std.testing.expectEqual(80, named.port);
}

test "an emulator with TLS has the name localhost" {
    const endpoint: LocalEndpoint = try .parse("https://localhost:5000/");
    try std.testing.expect(endpoint.is_tls);
    try std.testing.expectEqual(5000, endpoint.port);
    try std.testing.expectEqualStrings("localhost:5000", endpoint.authority);
    try std.testing.expectEqual(443, (try LocalEndpoint.parse("https://localhost")).port);
    try std.testing.expect(!(try LocalEndpoint.parse("http://localhost")).is_tls);
    for ([_][]const u8{ "https://127.0.0.1:5000", "https://[::1]:5000" }) |text| try std.testing.expectError(error.HttpsWithIpAddress, LocalEndpoint.parse(text));
    for ([_][]const u8{ "https://localhost.example.com", "https://localhost@example.com", "https://localhost:x" }) |text| try std.testing.expectError(error.NotLocalEndpoint, LocalEndpoint.parse(text));
}

test "only this computer is a local endpoint" {
    for ([_][]const u8{ "http://127.0.0.1:5000", "http://127.0.0.1:5000/", "http://localhost:4566", "http://[::1]:5000", "http://localhost" }) |text| {
        const endpoint: LocalEndpoint = try .parse(text);
        try std.testing.expect(std.mem.startsWith(u8, text["http://".len..], endpoint.authority));
        try std.testing.expect(!std.mem.endsWith(u8, endpoint.authority, "/"));
    }
    for ([_][]const u8{
        "",                                  "127.0.0.1:5000",          "https://ec2.amazonaws.com",    "http://",
        "http://ec2.amazonaws.com",          "http://10.0.0.7:5000",    "http://127.0.0.1.example.com", "http://127.0.0.1:x",
        "http://127.0.0.1@example.com:5000", "http://127.0.0.1:5000/a", "http://127.0.0.1:5000?a",      "http://127.0.0.1:99999",
        "http://[::1]x:5000",
    }) |text| try std.testing.expectError(error.NotLocalEndpoint, LocalEndpoint.parse(text));
}
