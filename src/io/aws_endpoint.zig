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

    pub const Error = error{NotLocalEndpoint};

    const scheme = "http://";
    const ipv4 = http_client.loopback_ipv4;
    const ipv6 = http_client.loopback_ipv6;
    const local_hosts = [_]struct { []const u8, []const Address }{
        .{ "127.0.0.1", &.{ipv4} },
        .{ "[::1]", &.{ipv6} },
        .{ "localhost", &.{ ipv4, ipv6 } },
    };

    /// Takes a URL such as `http://127.0.0.1:5000`. It refuses every host but this computer, because the connection has no TLS.
    pub fn parse(text: []const u8) Error!LocalEndpoint {
        const rest = std.mem.cutPrefix(u8, text, scheme) orelse return error.NotLocalEndpoint;
        const authority = std.mem.cutSuffix(u8, rest, "/") orelse rest;
        if (std.mem.findAny(u8, authority, "/?#@%") != null) return error.NotLocalEndpoint;
        const uri = std.Uri.parse(text) catch return error.NotLocalEndpoint;
        for (local_hosts) |local| {
            const port = std.mem.cutPrefix(u8, authority, local[0]) orelse continue;
            if (port.len > 0 and port[0] != ':') continue;
            return .{ .addresses = local[1], .port = uri.port orelse 80, .authority = authority, .url = text };
        }
        return error.NotLocalEndpoint;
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

test "only this computer is a local endpoint" {
    for ([_][]const u8{ "http://127.0.0.1:5000", "http://127.0.0.1:5000/", "http://localhost:4566", "http://[::1]:5000", "http://localhost" }) |text| {
        const endpoint: LocalEndpoint = try .parse(text);
        try std.testing.expect(std.mem.startsWith(u8, text["http://".len..], endpoint.authority));
        try std.testing.expect(!std.mem.endsWith(u8, endpoint.authority, "/"));
    }
    for ([_][]const u8{
        "",                                  "127.0.0.1:5000",          "https://127.0.0.1:5000",       "http://",
        "http://ec2.amazonaws.com",          "http://10.0.0.7:5000",    "http://127.0.0.1.example.com", "http://127.0.0.1:x",
        "http://127.0.0.1@example.com:5000", "http://127.0.0.1:5000/a", "http://127.0.0.1:5000?a",      "http://127.0.0.1:99999",
        "http://[::1]x:5000",
    }) |text| try std.testing.expectError(error.NotLocalEndpoint, LocalEndpoint.parse(text));
}
