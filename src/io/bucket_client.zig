//! Reads and writes the objects of one S3 bucket, in the emulator of AWS on this computer. It sends each request once.
const std = @import("std");
const aws = @import("aws");
const aws_identity = @import("aws_identity.zig");
const castor = @import("castor");
const colibri = @import("colibri");
const http_client = @import("http_client.zig");
const http_date = @import("http_date.zig");
const LocalEndpoint = @import("aws_endpoint.zig").LocalEndpoint;
const Network = @import("network.zig").Network;
const state_folder = @import("state_folder.zig");
const stdx = @import("stdx");

const HttpClient = http_client.HttpClient;
const Io = std.Io;
const s3 = colibri.s3;

/// The part of `aws.endpoint` that differs for each service.
const service = struct {
    pub const endpoint_prefix = "s3";
};

pub const Error = error{
    /// The bucket has no such object.
    NoObject,
    /// The object is not the one that the condition names.
    Changed,
    /// No answer came, or S3 cannot do it now. After a write, the object can be the old one or the new one.
    NoAnswer,
    /// `BucketClient.refusal` says why.
    Refused,
    /// The answer is not one of S3.
    InvalidAnswer,
};

/// Names one version of an object.
pub const EntityTag = aws_identity.Text(s3.constants.limits.entity_tag_len_max);

fn entity_tag_of(answer: http_client.Answer) Error!EntityTag {
    const text = answer.headers.get("etag") orelse return error.InvalidAnswer;
    if (!s3.response.is_entity_tag(text)) return error.InvalidAnswer;
    var tag: EntityTag = .{};
    // `is_entity_tag` refuses a longer one.
    tag.set(text) catch unreachable;
    return tag;
}

pub const Object = struct {
    /// It is right until the next request.
    text: []const u8,
    etag: EntityTag,
};

/// What S3 answered when it refused a request.
pub const Refusal = struct {
    status: u16 = 0,
    code_text: aws_identity.Text(64) = .{},

    /// Such as `AccessDenied`. Empty when the answer has none.
    pub fn code(refusal: *const Refusal) []const u8 {
        return refusal.code_text.slice();
    }

    fn of(status: u16, body: []const u8) Refusal {
        var refusal: Refusal = .{ .status = status };
        const text = s3.response.error_code(body) orelse return refusal;
        // A server could put anything there, and the code goes to the terminal.
        for (text) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '.') return refusal;
        // A longer one is not a code of S3.
        refusal.code_text.set(text) catch {};
        return refusal;
    }
};

/// It must not move after `init`.
pub const BucketClient = struct {
    io: Io,
    http: HttpClient,
    crypto: stdx.crypto.Context,
    /// The caller sets them before the first request, and keeps them right.
    credentials: *const aws.Credentials = undefined,
    bucket: []const u8,
    region: []const u8,
    /// The ID of the account that must own the bucket.
    owner: []const u8,
    /// For the body of an answer.
    body: []u8,
    host: [castor.limits.bucket_name_characters_max + 1 + aws.limits.host_bytes_max]u8,
    refusal: Refusal = .{},
    /// The time of S3 when the clock `boot` of this computer was at 0. Null before the first answer.
    boot_time_s: ?i64 = null,

    pub const Options = struct { endpoint: LocalEndpoint, bucket: []const u8, region: []const u8, owner: []const u8, body: []u8 };

    /// `network` and the slices of `options` must live as long as the client.
    pub fn init(client: *BucketClient, io: Io, network: *Network, crypto: stdx.crypto.Context, options: Options) void {
        client.* = .{ .io = io, .http = undefined, .crypto = crypto, .bucket = options.bucket, .region = options.region, .owner = options.owner, .body = options.body, .host = undefined };
        var buffer: aws.endpoint.HostBuffer = undefined;
        // The checks of the files let only a region and a bucket name through that fit.
        const regional = aws.endpoint.resolve(&buffer, service, options.region) catch unreachable;
        const host = std.fmt.bufPrint(&client.host, "{s}.{s}", .{ options.bucket, regional.host }) catch unreachable;
        client.http.init(io, network, .{ .host = .{ .addresses = options.endpoint.addresses }, .port = options.endpoint.port, .authority = host }, crypto);
    }

    pub fn deinit(client: *BucketClient) void {
        client.http.close();
        client.* = undefined;
    }

    pub fn get(client: *BucketClient, key: []const u8) Error!Object {
        var request: s3.Request = undefined;
        request.get(&client.endpoint(), state_folder.unix_s(client.io), key, null) catch return error.InvalidAnswer;
        const answer = try client.send(&request, "");
        return .{ .text = answer.body, .etag = try entity_tag_of(answer) };
    }

    /// Returns the entity tag of the new object.
    pub fn put(client: *BucketClient, key: []const u8, text: []const u8, condition: s3.Condition) Error!EntityTag {
        var request: s3.Request = undefined;
        // S3 then refuses a text that changed on the way. AWS also asks for a checksum when the bucket has an object lock.
        const checksum: s3.Checksum = .{ .crc32c = stdx.hash.crc32c(.fastest(.target()), 0, text) };
        request.put(&client.endpoint(), state_folder.unix_s(client.io), .{ .key = key, .content_len = text.len, .condition = condition, .checksum = checksum }) catch return error.InvalidAnswer;
        return entity_tag_of(try client.send(&request, text));
    }

    /// The seconds since 1970 by the clock of S3. Two computers can have clocks that differ.
    pub fn now_s(client: *const BucketClient) u64 {
        const time_s = (client.boot_time_s orelse return state_folder.unix_s(client.io)) + client.boot_s();
        return @intCast(@max(0, time_s));
    }

    fn boot_s(client: *const BucketClient) i64 {
        return Io.Clock.boot.now(client.io).toSeconds();
    }

    fn endpoint(client: *const BucketClient) s3.Endpoint {
        return .{
            .host = client.http.server.authority,
            .region = client.region,
            .access_key_id = client.credentials.access_key_id,
            .secret_access_key = client.credentials.secret_access_key,
            .session_token = if (client.credentials.session_token.len > 0) client.credentials.session_token else null,
            .expected_bucket_owner = client.owner,
            .crypto = client.crypto,
        };
    }

    fn send(client: *BucketClient, request: *const s3.Request, body: []const u8) Error!http_client.Answer {
        const answer = client.http.send(.{ .method = request.method, .path = request.target(), .headers = request.client_headers().headers, .body = body }, client.body) catch |err| return switch (err) {
            error.NotConnected, error.HandshakeClosed, error.HandshakeTimeout, error.ConnectionClosed, error.Timeout, error.NoResources => error.NoAnswer,
            else => error.InvalidAnswer,
        };
        if (answer.headers.get("date")) |text| {
            if (http_date.parse(text)) |time_s| client.boot_time_s = later_boot_time(client.boot_time_s, time_s, client.boot_s());
        }
        if (answer.status == 200) return answer;
        const refusal: Refusal = .of(answer.status, answer.body);
        const err = error_of(answer.status, refusal.code());
        // castor can free the lock after a refusal, and a busy S3 must not replace the reason then.
        if (err == error.Refused) client.refusal = refusal;
        return err;
    }
};

/// S3 wrote the date before the answer arrived, so the largest value is the best one.
fn later_boot_time(known: ?i64, date_s: i64, boot_s: i64) i64 {
    return @max(known orelse std.math.minInt(i64), date_s - boot_s);
}

fn error_of(status: u16, code: []const u8) Error {
    return switch (status) {
        404 => if (std.mem.eql(u8, code, "NoSuchKey")) error.NoObject else error.Refused,
        412 => error.Changed,
        // 409: S3 does another write of the same object at the same time.
        408, 409 => error.NoAnswer,
        else => if ((aws.ServiceError{ .status = status, .code = code }).kind() == .non_retryable) error.Refused else error.NoAnswer,
    };
}

test "an answer that arrives late does not put the clock back" {
    const first = later_boot_time(null, 1_000, 10);
    try std.testing.expectEqual(990, first);
    try std.testing.expectEqual(990, later_boot_time(first, 1_005, 45));
    try std.testing.expectEqual(991, later_boot_time(first, 1_041, 50));
}

test "what an answer of S3 means" {
    const cases = [_]struct { u16, []const u8, Error }{
        .{ 404, "NoSuchKey", error.NoObject },
        .{ 404, "NoSuchBucket", error.Refused },
        .{ 412, "PreconditionFailed", error.Changed },
        .{ 409, "ConditionalRequestConflict", error.NoAnswer },
        .{ 503, "SlowDown", error.NoAnswer },
        .{ 400, "RequestTimeout", error.NoAnswer },
        .{ 403, "AccessDenied", error.Refused },
        .{ 301, "PermanentRedirect", error.Refused },
    };
    for (cases) |case| try std.testing.expectEqual(case[2], error_of(case[0], case[1]));
}

test "the code of a refusal has only letters, digits and dots" {
    try std.testing.expectEqualStrings("KMS.DisabledException", Refusal.of(400, "<Error><Code>KMS.DisabledException</Code></Error>").code());
    try std.testing.expectEqualStrings("AccessDenied", Refusal.of(403, "<Error><Code>AccessDenied</Code></Error>").code());
    try std.testing.expectEqualStrings("", Refusal.of(403, "<Error><Code>a\x1b[2J</Code></Error>").code());
    try std.testing.expectEqualStrings("", Refusal.of(403, "<Error><Code>" ++ "a" ** 65 ++ "</Code></Error>").code());
    try std.testing.expectEqualStrings("", Refusal.of(403, "").code());
}
