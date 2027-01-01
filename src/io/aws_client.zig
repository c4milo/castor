//! Sends the requests of a comparison to an emulator of AWS on this computer. castor does not send them to AWS yet.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const Credentials = aws.Credentials;
const Io = std.Io;
const limits = castor.limits;

/// Where the emulator is. The slices are those of the text.
pub const LocalEndpoint = struct {
    /// Has the host in the form that std takes for an address, and not for a name to look up.
    uri: std.Uri,
    /// The host and the port, as the request signs and sends them.
    authority: []const u8,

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
            return .{ .uri = uri, .authority = authority };
        }
        return error.NotLocalEndpoint;
    }
};

/// The client that `Comparison.run` takes. It must not move after `init`.
pub const AwsClient = struct {
    http: std.http.Client,
    options: Options,
    /// Holds the body of a request.
    request_body: []u8,
    /// Holds the body of the response.
    response_body: []u8,
    /// The body of the last answer. It is in `response_body`.
    last_body: []const u8 = "",
    /// What the service answered, after `error.ServiceError`. Its texts are in the memory of that answer.
    service_error: aws.ServiceError = .{ .status = 0 },

    pub const Options = struct {
        endpoint: LocalEndpoint,
        crypto: stdx.crypto.Context,
        /// The path of the shared credentials file, and the profile in it.
        credentials_path: []const u8,
        profile: []const u8,

        pub const Error = LocalEndpoint.Error || error{ NoEndpoint, NoCredentialsFile };

        pub fn from_environment(variables: *const std.process.Environ.Map, crypto: stdx.crypto.Context) Options.Error!Options {
            return .{
                .endpoint = try .parse(variables.get("AWS_ENDPOINT_URL") orelse return error.NoEndpoint),
                .crypto = crypto,
                // The default file of the AWS tools can have credentials of a real account, which an emulator must not get.
                .credentials_path = variables.get("AWS_SHARED_CREDENTIALS_FILE") orelse return error.NoCredentialsFile,
                .profile = variables.get("AWS_PROFILE") orelse "default",
            };
        }
    };

    pub fn init(client: *AwsClient, gpa: Allocator, io: Io, options: Options) Allocator.Error!void {
        const request_body = try gpa.alloc(u8, limits.request_body_bytes);
        errdefer gpa.free(request_body);
        client.* = .{
            .http = .{ .allocator = gpa, .io = io },
            .options = options,
            .request_body = request_body,
            .response_body = try gpa.alloc(u8, limits.response_body_bytes),
        };
    }

    pub fn deinit(client: *AwsClient, gpa: Allocator) void {
        client.http.deinit();
        gpa.free(client.request_body);
        gpa.free(client.response_body);
        client.* = undefined;
    }

    /// Sends one request, and keeps the texts and the lists of its output in `answer`. An emulator takes the account from the
    /// credentials, so this ignores the declared one. The caller must compare one account only.
    pub fn call(client: *AwsClient, _: anytype, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
        // Another program can renew the credentials during a long run, so castor reads them for each request.
        var file: [aws.limits.credentials_file_bytes_max + 1]u8 = undefined;
        defer std.crypto.secureZero(u8, &file);
        const text = Io.Dir.cwd().readFile(client.http.io, client.options.credentials_path, &file) catch return error.CredentialsUnreadable;
        const credentials: Credentials = try .parse(text, client.options.profile);
        const response = try client.send(&credentials, region, operation);
        client.last_body = response.body;
        return switch (try response.read(@TypeOf(operation), client.options.crypto.features, answer)) {
            .output => |output| output,
            .service_error => |service_error| {
                client.service_error = without_credentials(service_error, &credentials);
                return error.ServiceError;
            },
        };
    }

    /// Gives each element of the last answer that `known` does not have to `context.take`. See unknown_elements.zig of `src/aws/`.
    pub fn find_unknown(client: *const AwsClient, list: []const u8, known: []const aws.unknown_elements.KnownElement, context: anytype) !void {
        return aws.unknown_elements.find(client.last_body, list, known, client.options.crypto.features, context);
    }

    fn send(client: *AwsClient, credentials: *const Credentials, region: []const u8, operation: anytype) !aws.Response {
        const service = @TypeOf(operation).service;
        var host: aws.endpoint.HostBuffer = undefined;
        var request: aws.Request = undefined;
        try request.sign(client.request_body, &.{
            .host = client.options.endpoint.authority,
            .region = (try aws.endpoint.resolve(&host, service, region)).signing_region,
            .service = service.endpoint_prefix,
            .access_key_id = credentials.access_key_id,
            .secret_access_key = credentials.secret_access_key,
            .session_token = credentials.session_token,
            .crypto = client.options.crypto,
        }, @intCast(Io.Clock.real.now(client.http.io).toSeconds()), operation);
        return client.fetch(&request);
    }

    fn fetch(client: *AwsClient, request: *const aws.Request) !aws.Response {
        var headers: [headers_max]std.http.Header = undefined;
        const signed = request.headers().headers;
        for (signed, headers[0..signed.len]) |field, *header| header.* = .{ .name = field.name, .value = field.value };
        var sent = try client.http.request(.POST, client.options.endpoint.uri, .{
            // The signature covers the host and the type of the body.
            .headers = .{ .host = .{ .override = client.options.endpoint.authority }, .content_type = .omit, .accept_encoding = .omit },
            // Zig 0.16 takes `privileged_headers` too, but does not send them.
            .extra_headers = headers[0..signed.len],
            // Another host must not get the session token, and `extra_headers` go to each host of a redirect.
            .redirect_behavior = .unhandled,
        });
        defer sent.deinit();
        // castor asks for no compression. Zig 0.16 panics on a compressed body that is not complete.
        sent.accept_encoding = @splat(false);
        sent.accept_encoding[@intFromEnum(std.http.ContentEncoding.identity)] = true;
        sent.transfer_encoding = .{ .content_length = request.body.len };
        var payload = try sent.sendBodyUnflushed(&.{});
        try payload.writer.writeAll(request.body);
        try payload.end();
        try sent.connection.?.flush();
        var response = try sent.receiveHead(&.{});
        const status = @intFromEnum(response.head.status);
        var transfer_buffer: [64]u8 = undefined;
        var body: Io.Writer = .fixed(client.response_body);
        _ = response.reader(&transfer_buffer).streamRemaining(&body) catch |err| switch (err) {
            error.ReadFailed => return response.bodyErr() orelse error.ReadFailed,
            error.WriteFailed => return error.AnswerTooLong,
        };
        return .{ .status = status, .body = body.buffered() };
    }
};

/// Hides a text of the service that has a part of the credentials. A message about a wrong signature can repeat the
/// headers of the request, and one of them is the session token.
fn without_credentials(service_error: aws.ServiceError, credentials: *const Credentials) aws.ServiceError {
    var shown = service_error;
    inline for (.{ "code", "message" }) |field| {
        for ([_][]const u8{ credentials.session_token, credentials.secret_access_key, credentials.access_key_id }) |secret| {
            if (std.mem.find(u8, @field(shown, field), secret) != null) @field(shown, field) = "a text that castor does not print, because it has a credential";
        }
    }
    return shown;
}

/// The type of the body, the date, the token and the signature.
const headers_max = 4;

/// The words for an error of `Options.from_environment` or `Comparison.run`.
pub fn reason(err: anyerror) []const u8 {
    return switch (err) {
        error.NoEndpoint => "castor does not call AWS yet. Set AWS_ENDPOINT_URL to the URL of an emulator, such as http://127.0.0.1:4566",
        error.NotLocalEndpoint => "AWS_ENDPOINT_URL must be the http URL of an emulator on this computer, such as http://127.0.0.1:4566",
        error.NoCredentialsFile => "set AWS_SHARED_CREDENTIALS_FILE to a file with temporary credentials of the emulator",
        error.ConnectionRefused => "nothing listens on the address in AWS_ENDPOINT_URL",
        error.CredentialsUnreadable => "cannot read the file in AWS_SHARED_CREDENTIALS_FILE",
        error.CredentialsMissing => "the credentials file does not have the profile of AWS_PROFILE, or default without it, or the profile has no aws_access_key_id or no aws_secret_access_key",
        error.CredentialsNotTemporary => "the profile has no aws_session_token. castor takes only temporary credentials",
        error.CredentialsTooLong => std.fmt.comptimePrint("the credentials file has more than {d} bytes", .{aws.limits.credentials_file_bytes_max}),
        error.InvalidCredentials => "the credentials have a character that no key or token has",
        error.TooManyPages, error.TooManyResults, error.AnswerTooLong, error.NoSpaceLeft => "the answers are larger than castor's limits",
        error.IncompleteAnswer, error.MissingField => "an answer left out a value that AWS always gives",
        error.HttpHeadersInvalid, error.HttpConnectionClosing, error.HttpContentEncodingUnsupported => not_aws,
        else => if (is_unreadable_answer(err)) not_aws else @errorName(err),
    };
}

const not_aws = "the answer is not one that AWS gives. Check that AWS_ENDPOINT_URL is the URL of the emulator";

fn is_unreadable_answer(err: anyerror) bool {
    inline for (@typeInfo(aws.Response.Error).error_set.?) |member| {
        if (err == @field(anyerror, member.name)) return true;
    }
    return false;
}

test "an answer that castor cannot read has a reason for the person" {
    try std.testing.expectEqualStrings(not_aws, reason(error.Truncated));
    try std.testing.expectEqualStrings(not_aws, reason(error.InvalidAnswer));
    try std.testing.expectEqualStrings("the answers are larger than castor's limits", reason(error.NoSpaceLeft));
}

/// Answers one request on this computer, as an emulator does.
fn answer_once(io: Io, server: *Io.net.Server, status: std.http.Status, content_encoding: []const u8, body: []const u8) !void {
    var stream = try server.accept(io);
    defer stream.close(io);
    var read_buffer: [8192]u8 = undefined;
    var write_buffer: [1024]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    var writer = stream.writer(io, &write_buffer);
    var http: std.http.Server = .init(&reader.interface, &writer.interface);
    var request = try http.receiveHead();
    try request.respond(body, .{ .status = status, .keep_alive = false, .extra_headers = &.{.{ .name = "content-encoding", .value = content_encoding }} });
}

/// Sends a request to a server that gives this answer. The message of a service error is in `message`.
fn call_server(status: std.http.Status, content_encoding: []const u8, body: []const u8, message: *std.ArrayList(u8)) !void {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "credentials", .data = "[default]\naws_access_key_id = AKIDEXAMPLE\naws_secret_access_key = example-secret\naws_session_token = example-token\n" });
    const path = try temporary.dir.realPathFileAlloc(io, "credentials", gpa);
    defer gpa.free(path);
    var address: Io.net.IpAddress = try .parse("127.0.0.1", 0);
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    var url: [64]u8 = undefined;
    const endpoint: LocalEndpoint = try .parse(try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}", .{server.socket.address.getPort()}));
    var answered = try io.concurrent(answer_once, .{ io, &server, status, content_encoding, body });
    defer answered.await(io) catch {};
    const random: std.Random.IoSource = .{ .io = io };
    var client: AwsClient = undefined;
    try client.init(gpa, io, .{ .endpoint = endpoint, .crypto = stdx.crypto.init(.detect(), random.interface()), .credentials_path = path, .profile = "default" });
    defer client.deinit(gpa);
    var memory: [4096]u8 = undefined;
    _ = client.call(null, "us-east-1", aws.ec2.DescribeVpcs{}, &memory) catch |err| {
        if (err == error.ServiceError) try message.appendSlice(gpa, client.service_error.message);
        return err;
    };
}

fn service_error_body(comptime message: []const u8) []const u8 {
    return "<Response><Errors><Error><Code>SignatureDoesNotMatch</Code><Message>" ++ message ++ "</Message></Error></Errors><RequestID>r</RequestID></Response>";
}

test "castor does not print a message of the service that has a credential" {
    const gpa = std.testing.allocator;
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    try std.testing.expectError(error.ServiceError, call_server(.forbidden, "identity", service_error_body("the clock is wrong"), &message));
    try std.testing.expectEqualStrings("the clock is wrong", message.items);
    inline for (.{ "x-amz-security-token:example-token", "key example-secret", "Credential=AKIDEXAMPLE/20260101" }) |text| {
        message.clearRetainingCapacity();
        try std.testing.expectError(error.ServiceError, call_server(.forbidden, "identity", service_error_body(text), &message));
        try std.testing.expectEqualStrings("a text that castor does not print, because it has a credential", message.items);
    }
}

test "castor refuses a compressed answer" {
    var message: std.ArrayList(u8) = .empty;
    try std.testing.expectError(error.HttpContentEncodingUnsupported, call_server(.ok, "gzip", "\x1f\x8bgarbage", &message));
    try std.testing.expectEqualStrings(not_aws, reason(error.HttpContentEncodingUnsupported));
}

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
