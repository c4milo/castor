//! Sends requests to an emulator of AWS on this computer, and reads the answers. castor does not send them to AWS yet.
const std = @import("std");
const aws = @import("aws");
const aws_pacer = @import("aws_pacer.zig");
const castor = @import("castor");
const stdx = @import("stdx");
const has_secret = @import("secret_filter.zig").has_secret;
const LocalEndpoint = @import("aws_endpoint.zig").LocalEndpoint;
const Pacer = aws_pacer.Pacer;
const WipingAllocator = @import("wiping_allocator.zig").WipingAllocator;

const Allocator = std.mem.Allocator;
const Credentials = aws.Credentials;
const Io = std.Io;
const limits = castor.limits;

/// It must not move after `init`.
pub const Transport = struct {
    http: std.http.Client,
    pacer: Pacer,
    /// The memory of `http`, whose buffers can have a session token.
    wiping: WipingAllocator,
    endpoint: LocalEndpoint,
    crypto: stdx.crypto.Context,
    /// Holds the body of a request.
    request_body: []u8,
    /// Holds the body of the response.
    response_body: []u8,
    /// The body of the last answer. It is in `response_body`.
    last_body: []const u8 = "",

    pub fn init(transport: *Transport, gpa: Allocator, io: Io, endpoint: LocalEndpoint, crypto: stdx.crypto.Context) Allocator.Error!void {
        const request_body = try gpa.alloc(u8, limits.request_body_bytes);
        errdefer gpa.free(request_body);
        const response_body = try gpa.alloc(u8, limits.response_body_bytes);
        errdefer gpa.free(response_body);
        transport.* = .{
            .wiping = .{ .child = gpa },
            .http = .{ .allocator = transport.wiping.allocator(), .io = io },
            .endpoint = endpoint,
            .crypto = crypto,
            .request_body = request_body,
            .response_body = response_body,
            .pacer = try .init(gpa, io),
        };
    }

    pub fn deinit(transport: *Transport, gpa: Allocator) void {
        transport.http.deinit();
        transport.pacer.deinit(gpa);
        transport.wipe();
        gpa.free(transport.request_body);
        gpa.free(transport.response_body);
        transport.* = undefined;
    }

    /// Clears the bodies after a request that gives credentials.
    pub fn wipe(transport: *Transport) void {
        std.crypto.secureZero(u8, transport.request_body);
        std.crypto.secureZero(u8, transport.response_body);
    }

    pub fn now(transport: *const Transport) i64 {
        return Io.Clock.real.now(transport.http.io).toSeconds();
    }

    /// Sends a signed request, and keeps the texts and the lists of its answer in `answer`. It waits for the limits of AWS, and
    /// signs each attempt again.
    pub fn send(transport: *Transport, credentials: *const Credentials, place: aws_pacer.Place, operation: anytype, answer: []u8) anyerror!aws.Answer(@TypeOf(operation)) {
        const Attempt = struct {
            transport: *Transport,
            credentials: *const Credentials,
            region: []const u8,
            operation: @TypeOf(operation),
            answer: []u8,

            pub fn send(attempt: @This()) anyerror!aws.Answer(@TypeOf(operation)) {
                return attempt.transport.send_once(attempt.credentials, attempt.region, attempt.operation, attempt.answer);
            }
        };
        return transport.pacer.send(place, @TypeOf(operation), Attempt{ .transport = transport, .credentials = credentials, .region = place.region, .operation = operation, .answer = answer });
    }

    fn send_once(transport: *Transport, credentials: *const Credentials, region: []const u8, operation: anytype, answer: []u8) !aws.Answer(@TypeOf(operation)) {
        const service = @TypeOf(operation).service;
        var host: aws.endpoint.HostBuffer = undefined;
        var request: aws.Request = undefined;
        try request.sign(transport.request_body, &.{
            .host = transport.endpoint.authority,
            .region = (try aws.endpoint.resolve(&host, service, region)).signing_region,
            .service = service.endpoint_prefix,
            .access_key_id = credentials.access_key_id,
            .secret_access_key = credentials.secret_access_key,
            .session_token = credentials.session_token,
            .crypto = transport.crypto,
        }, @intCast(transport.now()), operation);
        var headers: [headers_max]std.http.Header = undefined;
        const signed = request.headers().headers;
        for (signed, headers[0..signed.len]) |field, *header| header.* = .{ .name = field.name, .value = field.value };
        const response = try transport.fetch(headers[0..signed.len], request.body);
        return without_credentials(@TypeOf(operation), try response.read(@TypeOf(operation), transport.crypto.features, answer), &secrets_of(credentials));
    }

    /// Exchanges the token of an identity provider for the credentials of a role. No key signs this request.
    pub fn send_web_identity(transport: *Transport, operation: aws.sts.AssumeRoleWithWebIdentity, answer: []u8) anyerror!aws.Answer(aws.sts.AssumeRoleWithWebIdentity) {
        const Attempt = struct {
            transport: *Transport,
            operation: aws.sts.AssumeRoleWithWebIdentity,
            answer: []u8,

            pub fn send(attempt: @This()) anyerror!aws.Answer(aws.sts.AssumeRoleWithWebIdentity) {
                return attempt.transport.send_web_identity_once(attempt.operation, attempt.answer);
            }
        };
        return transport.pacer.send(.{ .region = "" }, aws.sts.AssumeRoleWithWebIdentity, Attempt{ .transport = transport, .operation = operation, .answer = answer });
    }

    fn send_web_identity_once(transport: *Transport, operation: aws.sts.AssumeRoleWithWebIdentity, answer: []u8) !aws.Answer(aws.sts.AssumeRoleWithWebIdentity) {
        const body = try aws.write_unsigned(transport.request_body, operation);
        const response = try transport.fetch(&.{.{ .name = "content-type", .value = aws.query_content_type }}, body);
        const read = try response.read(aws.sts.AssumeRoleWithWebIdentity, transport.crypto.features, answer);
        return without_credentials(aws.sts.AssumeRoleWithWebIdentity, read, &.{operation.web_identity_token});
    }

    fn fetch(transport: *Transport, headers: []const std.http.Header, body: []const u8) !aws.Response {
        var sent = try transport.http.request(.POST, transport.endpoint.uri, .{
            // The signature covers the host and the type of the body.
            .headers = .{ .host = .{ .override = transport.endpoint.authority }, .content_type = .omit, .accept_encoding = .omit },
            // Zig 0.16 takes `privileged_headers` too, but does not send them.
            .extra_headers = headers,
            // Another host must not get the session token, and `extra_headers` go to each host of a redirect.
            .redirect_behavior = .unhandled,
        });
        defer sent.deinit();
        // castor asks for no compression. Zig 0.16 panics on a compressed body that is not complete.
        sent.accept_encoding = @splat(false);
        sent.accept_encoding[@intFromEnum(std.http.ContentEncoding.identity)] = true;
        sent.transfer_encoding = .{ .content_length = body.len };
        var payload = try sent.sendBodyUnflushed(&.{});
        try payload.writer.writeAll(body);
        try payload.end();
        try sent.connection.?.flush();
        var response = try sent.receiveHead(&.{});
        const status = @intFromEnum(response.head.status);
        var transfer_buffer: [64]u8 = undefined;
        var received: Io.Writer = .fixed(transport.response_body);
        _ = response.reader(&transfer_buffer).streamRemaining(&received) catch |err| switch (err) {
            error.ReadFailed => return response.bodyErr() orelse error.ReadFailed,
            error.WriteFailed => return error.AnswerTooLong,
        };
        transport.last_body = received.buffered();
        return .{ .status = status, .body = transport.last_body };
    }
};

/// The type of the body, the date, the token and the signature.
const headers_max = 4;

/// What no output of castor may have.
pub fn secrets_of(credentials: *const Credentials) [3][]const u8 {
    return .{ credentials.session_token, credentials.secret_access_key, credentials.access_key_id };
}

const hidden_text = "a text that castor does not print, because it has a credential";

/// Hides a text of the service that has a part of the credentials. A message about a wrong signature can repeat the
/// headers of the request, and one of them is the session token.
fn without_credentials(comptime Operation: type, answer: aws.Answer(Operation), secrets: []const []const u8) aws.Answer(Operation) {
    var shown = switch (answer) {
        .output => return answer,
        .service_error => |service_error| service_error,
    };
    inline for (.{ "code", "message" }) |field| {
        if (has_secret(@field(shown, field), secrets)) @field(shown, field) = hidden_text;
    }
    return .{ .service_error = shown };
}
