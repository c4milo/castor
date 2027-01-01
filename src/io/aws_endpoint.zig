//! Where the emulator of AWS is.
const std = @import("std");

/// The slices are those of the text.
pub const LocalEndpoint = struct {
    /// Has the host in the form that std takes for an address, and not for a name to look up.
    uri: std.Uri,
    /// The host and the port, as the request signs and sends them.
    authority: []const u8,
    /// For a message. It has no password, because `parse` refuses one.
    url: []const u8,

    pub const Error = error{NotLocalEndpoint};

    const scheme = "http://";
    const local_hosts = [_][]const u8{ "127.0.0.1", "[::1]", "localhost" };

    /// Takes a URL such as `http://127.0.0.1:5000`. It refuses every host but this computer, because the connection has no TLS.
    pub fn parse(text: []const u8) Error!LocalEndpoint {
        const rest = std.mem.cutPrefix(u8, text, scheme) orelse return error.NotLocalEndpoint;
        const authority = std.mem.cutSuffix(u8, rest, "/") orelse rest;
        if (std.mem.findAny(u8, authority, "/?#@%") != null) return error.NotLocalEndpoint;
        var uri = std.Uri.parse(text) catch return error.NotLocalEndpoint;
        for (local_hosts) |local| {
            const port = std.mem.cutPrefix(u8, authority, local) orelse continue;
            if (port.len > 0 and port[0] != ':') continue;
            // Zig 0.16 asks a DNS server for the name `[::1]`, whose answer can be another computer.
            uri.host = .{ .raw = std.mem.trim(u8, local, "[]") };
            return .{ .uri = uri, .authority = authority, .url = text };
        }
        return error.NotLocalEndpoint;
    }
};

test "the client connects to an address, and not to a name in brackets" {
    const endpoint: LocalEndpoint = try .parse("http://[::1]:5000");
    try std.testing.expectEqualStrings("::1", endpoint.uri.host.?.raw);
    try std.testing.expectEqualStrings("[::1]:5000", endpoint.authority);
    try std.testing.expectEqual(5000, endpoint.uri.port.?);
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
