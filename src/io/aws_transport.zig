//! Sends requests to an emulator of AWS on this computer, and reads the answers. castor does not send them to AWS yet.
const std = @import("std");
const aws = @import("aws");
const Anchor = @import("root_certificates.zig").Anchor;
const aws_pacer = @import("aws_pacer.zig");
const castor = @import("castor");
const stdx = @import("stdx");
const http_client = @import("http_client.zig");
const HttpClient = http_client.HttpClient;
const has_secret = @import("secret_filter.zig").has_secret;
const LocalEndpoint = @import("aws_endpoint.zig").LocalEndpoint;
const Network = @import("network.zig").Network;
const Pacer = aws_pacer.Pacer;

const Allocator = std.mem.Allocator;
const Credentials = aws.Credentials;
const Io = std.Io;
const limits = castor.limits;

/// It must not move after `init`.
pub const Transport = struct {
    network: *Network,
    http: HttpClient,
    pacer: Pacer,
    endpoint: LocalEndpoint,
    crypto: stdx.crypto.Context,
    /// Holds the body of a request.
    request_body: []u8,
    /// Holds the body of the response.
    response_body: []u8,
    /// The body of the last answer. It is in `response_body`.
    last_body: []const u8 = "",

    /// `roots` are for an endpoint with TLS, and must live as long as the transport.
    pub fn init(transport: *Transport, gpa: Allocator, io: Io, endpoint: LocalEndpoint, roots: []const Anchor, crypto: stdx.crypto.Context) Allocator.Error!void {
        const request_body = try gpa.alloc(u8, limits.request_body_bytes);
        errdefer gpa.free(request_body);
        const response_body = try gpa.alloc(u8, limits.response_body_bytes);
        errdefer gpa.free(response_body);
        const network: *Network = try .create(gpa, io);
        errdefer network.destroy(gpa);
        transport.* = .{
            .network = network,
            .http = undefined,
            .endpoint = endpoint,
            .crypto = crypto,
            .request_body = request_body,
            .response_body = response_body,
            .pacer = try .init(gpa, io),
        };
        transport.http.init(io, network, .{
            .host = .{ .addresses = endpoint.addresses },
            .port = endpoint.port,
            .authority = endpoint.authority,
            .trust = if (endpoint.is_tls) .{ .web_pki = .{ .anchors = roots, .server_name = LocalEndpoint.tls_host } } else null,
        }, crypto);
    }

    pub fn deinit(transport: *Transport, gpa: Allocator) void {
        transport.pacer.deinit(gpa);
        transport.wipe();
        transport.network.destroy(gpa);
        gpa.free(transport.request_body);
        gpa.free(transport.response_body);
        transport.* = undefined;
    }

    /// Clears the bodies after a request that gives credentials, and closes the connection, whose buffers have them too.
    pub fn wipe(transport: *Transport) void {
        transport.http.close();
        std.crypto.secureZero(u8, transport.request_body);
        std.crypto.secureZero(u8, transport.response_body);
    }

    pub fn now(transport: *const Transport) i64 {
        return Io.Clock.real.now(transport.http.io).toSeconds();
    }

    /// Sends a signed request, and keeps the texts and the lists of its answer in `answer`. It waits for the limits of AWS, and
    /// signs each attempt again.
    pub fn send(transport: *Transport, credentials: *const Credentials, place: aws_pacer.Place, operation: anytype, answer: []u8) anyerror!aws.Answer(@TypeOf(operation)) {
        return transport.pacer.send(place, @TypeOf(operation), sign_and_send, .{ transport, credentials, place.region.?, operation, answer });
    }

    fn sign_and_send(transport: *Transport, credentials: *const Credentials, region: []const u8, operation: anytype, answer: []u8) !aws.Answer(@TypeOf(operation)) {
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
        const response = try transport.fetch(.{ .method = request.method(), .path = request.target(), .headers = request.headers().headers, .body = request.body });
        return without_credentials(@TypeOf(operation), try response.read(@TypeOf(operation), transport.crypto.features, answer), &secrets_of(credentials));
    }

    /// Exchanges the token of an identity provider for the credentials of a role. No key signs this request.
    pub fn send_web_identity(transport: *Transport, operation: aws.sts.AssumeRoleWithWebIdentity, answer: []u8) anyerror!aws.Answer(aws.sts.AssumeRoleWithWebIdentity) {
        return transport.pacer.send(.{}, aws.sts.AssumeRoleWithWebIdentity, send_unsigned_web_identity, .{ transport, operation, answer });
    }

    fn send_unsigned_web_identity(transport: *Transport, operation: aws.sts.AssumeRoleWithWebIdentity, answer: []u8) !aws.Answer(aws.sts.AssumeRoleWithWebIdentity) {
        const body = try aws.write_unsigned(transport.request_body, operation);
        const response = try transport.fetch(.{ .headers = &.{.{ .name = "content-type", .value = aws.query_content_type }}, .body = body });
        const read = try response.read(aws.sts.AssumeRoleWithWebIdentity, transport.crypto.features, answer);
        return without_credentials(aws.sts.AssumeRoleWithWebIdentity, read, &.{operation.web_identity_token});
    }

    fn fetch(transport: *Transport, request: http_client.Request) !aws.Response {
        const answer = try transport.http.send(request, transport.response_body);
        transport.last_body = answer.body;
        return .{ .status = answer.status, .body = answer.body, .error_type = answer.headers.get("x-amzn-errortype") orelse "" };
    }
};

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
        @field(shown, field) = without_secrets(@field(shown, field), secrets);
    }
    return .{ .service_error = shown };
}

/// The text, or a note in its place when the text has a part of a secret.
pub fn without_secrets(text: []const u8, secrets: []const []const u8) []const u8 {
    return if (has_secret(text, secrets)) hidden_text else text;
}
