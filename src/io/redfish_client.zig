//! Sends the requests of a Redfish session to a program on this computer, such as an emulator. castor has no HTTPS client yet,
//! so it cannot reach a real BMC.
const std = @import("std");
const castor = @import("castor");
const LocalEndpoint = @import("aws_endpoint.zig").LocalEndpoint;
const redfish = @import("redfish");
const WipingAllocator = @import("wiping_allocator.zig").WipingAllocator;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Request = redfish.message.Request;
const Response = redfish.message.Response;
const limits = castor.limits;

/// It must not move after `init`.
pub const RedfishClient = struct {
    http: std.http.Client,
    /// The memory of `http`, whose buffers can have a password or a token.
    wiping: WipingAllocator,
    endpoint: LocalEndpoint,
    /// Holds the head and the body of the last answer.
    answer: []u8,
    /// How long one request can take, with its answer.
    seconds_max: u32 = limits.redfish_request_seconds,

    /// `url` is the one of a `redfish_service`.
    pub fn init(client: *RedfishClient, gpa: Allocator, io: Io, url: []const u8) (Allocator.Error || error{NoHttps})!void {
        const endpoint = LocalEndpoint.parse(url) catch return error.NoHttps;
        client.* = .{
            .wiping = .{ .child = gpa },
            .http = .{ .allocator = client.wiping.allocator(), .io = io },
            .endpoint = endpoint,
            .answer = try gpa.alloc(u8, limits.redfish_answer_bytes),
        };
    }

    pub fn deinit(client: *RedfishClient, gpa: Allocator) void {
        client.http.deinit();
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
        // The longest user name and password that fit in the memory of the header.
        var authorization: [authorization_bytes_max]u8 = undefined;
        defer std.crypto.secureZero(u8, &authorization);
        var headers: Headers = .{};
        try headers.add_authentication(request.authentication, &authorization);
        if (request.if_match) |etag| try headers.add("If-Match", etag);
        return client.fetch_in_time(request, headers.fields[0..headers.len]);
    }

    /// Zig 0.16 has no time limit for a request, so a clock runs beside it. The one that ends first cancels the other.
    fn fetch_in_time(client: *RedfishClient, request: *const Request, headers: []const std.http.Header) !Response {
        const io = client.http.io;
        const First = union(enum) { answer: anyerror!Response, timeout: Io.Cancelable!void };
        var results: [2]First = undefined;
        var race: Io.Select(First) = .init(io, &results);
        defer race.cancelDiscard();
        try race.concurrent(.timeout, Io.sleep, .{ io, .fromSeconds(client.seconds_max), .awake });
        try race.concurrent(.answer, fetch, .{ client, request, headers });
        return switch (try race.await()) {
            .answer => |answer| answer,
            .timeout => error.Timeout,
        };
    }

    fn fetch(client: *RedfishClient, request: *const Request, headers: []const std.http.Header) anyerror!Response {
        var uri = client.endpoint.uri;
        uri.path, uri.query = split_query(request.path);
        const has_body = request.method == .POST or request.method == .PATCH;
        var sent = try client.http.request(request.method, uri, .{
            .headers = .{
                .host = .{ .override = client.endpoint.authority },
                .accept_encoding = .omit,
                .content_type = if (has_body) .{ .override = "application/json" } else .omit,
            },
            .extra_headers = headers,
            // Another host must not get the token, and `extra_headers` go to each host of a redirect.
            .redirect_behavior = .unhandled,
            // A request that changes something must not go out twice, and Zig sends it again when an old connection is closed.
            .keep_alive = false,
        });
        defer sent.deinit();
        // castor asks for no compression. Zig 0.16 panics on a compressed body that is not complete.
        sent.accept_encoding = @splat(false);
        sent.accept_encoding[@intFromEnum(std.http.ContentEncoding.identity)] = true;
        if (has_body) try send_body(&sent, request.body) else try sent.sendBodiless();
        var response = try sent.receiveHead(&.{});
        var answer: Io.Writer = .fixed(client.answer);
        var result: Response = .{ .status = @intFromEnum(response.head.status) };
        // The head is valid only until castor reads the body.
        var fields = response.head.iterateHeaders();
        while (fields.next()) |field| {
            const kept = field_of(&result, field.name) orelse continue;
            const start = answer.end;
            answer.writeAll(field.value) catch return error.AnswerTooLong;
            kept.* = answer.buffered()[start..];
        }
        const start = answer.end;
        var transfer_buffer: [64]u8 = undefined;
        _ = response.reader(&transfer_buffer).streamRemaining(&answer) catch |err| switch (err) {
            error.ReadFailed => return response.bodyErr() orelse error.ReadFailed,
            error.WriteFailed => return error.AnswerTooLong,
        };
        result.body = answer.buffered()[start..];
        return result;
    }
};

/// The token or the login, and the ETag.
const headers_max = 2;

const Headers = struct {
    fields: [headers_max]std.http.Header = undefined,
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
            .token => |token| try headers.add("X-Auth-Token", token),
            .basic => |login| try headers.add("Authorization", try write_basic(login, buffer)),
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

fn send_body(sent: *std.http.Client.Request, body: []const u8) !void {
    sent.transfer_encoding = .{ .content_length = body.len };
    var payload = try sent.sendBodyUnflushed(&.{});
    try payload.writer.writeAll(body);
    try payload.end();
    try sent.connection.?.flush();
}

/// A path of Redfish is already in the form of a URL. The next page of a collection has a query.
fn split_query(path: []const u8) struct { std.Uri.Component, ?std.Uri.Component } {
    const start, const query = std.mem.cutScalar(u8, path, '?') orelse return .{ .{ .percent_encoded = path }, null };
    return .{ .{ .percent_encoded = start }, .{ .percent_encoded = query } };
}

fn field_of(response: *Response, name: []const u8) ?*?[]const u8 {
    if (std.ascii.eqlIgnoreCase(name, "Location")) return &response.location;
    if (std.ascii.eqlIgnoreCase(name, "X-Auth-Token")) return &response.token;
    if (std.ascii.eqlIgnoreCase(name, "ETag")) return &response.etag;
    return null;
}

test "the login of RFC 7617, section 2" {
    var buffer: [authorization_bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings("Basic QWxhZGRpbjpvcGVuIHNlc2FtZQ==", try write_basic(.{ .username = "Aladdin", .password = "open sesame" }, &buffer));
    try std.testing.expectError(error.LoginTooLong, write_basic(.{ .username = "Aladdin", .password = "a" ** login_bytes_max }, &buffer));
}

test "a line end in an ETag starts no other header" {
    var headers: Headers = .{};
    try std.testing.expectError(error.InvalidAnswer, headers.add("If-Match", "\"5\"\nX-Other: a"));
}

test "a BMC that never answers" {
    const io = std.testing.io;
    var address: Io.net.IpAddress = try .parse("127.0.0.1", 0);
    // The system accepts the connection, and nobody reads from it.
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    var url: [64]u8 = undefined;
    var client: RedfishClient = undefined;
    try client.init(std.testing.allocator, io, try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}", .{server.socket.address.getPort()}));
    defer client.deinit(std.testing.allocator);
    client.seconds_max = 1;
    const interface = client.interface();
    try std.testing.expectError(error.Timeout, interface.send(interface.context, &.{ .method = .GET, .path = "/redfish/v1/" }));
}

test "castor reaches no BMC without HTTPS" {
    var client: RedfishClient = undefined;
    try std.testing.expectError(error.NoHttps, client.init(std.testing.allocator, std.testing.io, "https://192.0.2.10"));
}
