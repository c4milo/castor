//! Reads and writes the objects of one S3 bucket, in the emulator of AWS on this computer. It sends each request once.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const colibri = @import("colibri");
const HttpClient = @import("http_client.zig").HttpClient;
const http_date = @import("http_date.zig");
const LocalEndpoint = @import("aws_endpoint.zig").LocalEndpoint;
const stdx = @import("stdx");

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
pub const EntityTag = struct {
    bytes: [s3.constants.limits.entity_tag_len_max]u8 = undefined,
    len: usize,

    fn of(answer: anytype) Error!EntityTag {
        const text = answer.headers.get("etag") orelse return error.InvalidAnswer;
        if (!s3.response.is_entity_tag(text)) return error.InvalidAnswer;
        var tag: EntityTag = .{ .len = text.len };
        @memcpy(tag.bytes[0..text.len], text);
        return tag;
    }

    pub fn slice(tag: *const EntityTag) []const u8 {
        return tag.bytes[0..tag.len];
    }
};

pub const Object = struct {
    /// It is right until the next request.
    text: []const u8,
    etag: EntityTag,
};

/// What S3 answered when it refused a request.
pub const Refusal = struct {
    status: u16 = 0,
    code_memory: [64]u8 = undefined,
    code_len: usize = 0,

    /// Such as `AccessDenied`. Empty when the answer has none.
    pub fn code(refusal: *const Refusal) []const u8 {
        return refusal.code_memory[0..refusal.code_len];
    }

    fn of(status: u16, body: []const u8) Refusal {
        var refusal: Refusal = .{ .status = status };
        const text = s3.response.error_code(body) orelse return refusal;
        // A server could put anything there, and the code goes to the terminal.
        if (text.len > refusal.code_memory.len) return refusal;
        for (text) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '.') return refusal;
        @memcpy(refusal.code_memory[0..text.len], text);
        refusal.code_len = text.len;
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

    /// The slices of `options` must live as long as the client.
    pub fn init(client: *BucketClient, io: Io, crypto: stdx.crypto.Context, options: Options) void {
        client.* = .{ .io = io, .http = undefined, .crypto = crypto, .bucket = options.bucket, .region = options.region, .owner = options.owner, .body = options.body, .host = undefined };
        var buffer: aws.endpoint.HostBuffer = undefined;
        // The checks of the files let only a region and a bucket name through that fit.
        const regional = aws.endpoint.resolve(&buffer, service, options.region) catch unreachable;
        const host = std.fmt.bufPrint(&client.host, "{s}.{s}", .{ options.bucket, regional.host }) catch unreachable;
        client.http.init(io, .{ .addresses = options.endpoint.addresses, .port = options.endpoint.port, .authority = host }, crypto);
    }

    pub fn deinit(client: *BucketClient) void {
        client.http.close();
        client.* = undefined;
    }

    pub fn get(client: *BucketClient, key: []const u8) Error!Object {
        var request: s3.Request = undefined;
        request.get(&client.endpoint(), client.local_s(), key, null) catch return error.InvalidAnswer;
        const answer = try client.send(&request, "");
        return .{ .text = answer.body, .etag = try .of(answer) };
    }

    /// Returns the entity tag of the new object.
    pub fn put(client: *BucketClient, key: []const u8, text: []const u8, condition: s3.Condition) Error!EntityTag {
        var request: s3.Request = undefined;
        // S3 then refuses a text that changed on the way. AWS also asks for a checksum when the bucket has an object lock.
        const checksum: s3.Checksum = .{ .crc32c = stdx.hash.crc32c(.fastest(.target()), 0, text) };
        request.put(&client.endpoint(), client.local_s(), .{ .key = key, .content_len = text.len, .condition = condition, .checksum = checksum }) catch return error.InvalidAnswer;
        return .of(try client.send(&request, text));
    }

    /// The seconds since 1970 by the clock of S3. Two computers can have clocks that differ.
    pub fn now_s(client: *const BucketClient) u64 {
        const time_s = (client.boot_time_s orelse return client.local_s()) + client.boot_s();
        return @intCast(@max(0, time_s));
    }

    fn local_s(client: *const BucketClient) u64 {
        return @intCast(@max(0, Io.Clock.real.now(client.io).toSeconds()));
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

    fn send(client: *BucketClient, request: *const s3.Request, body: []const u8) Error!@import("http_client.zig").Answer {
        const answer = client.http.send(.{ .method = request.method, .path = request.target(), .headers = request.client_headers().headers, .body = body }, client.body) catch |err| return switch (err) {
            error.NotConnected, error.ConnectionClosed, error.Timeout, error.NoResources => error.NoAnswer,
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

    /// Says what S3 refused, and what a person can do.
    pub fn write_refusal(client: *const BucketClient, writer: *Io.Writer) Io.Writer.Error!void {
        const code = client.refusal.code();
        try writer.print("S3 refused the bucket {s} of the state with the status {d}", .{ client.bucket, client.refusal.status });
        if (code.len > 0) try writer.print(" and {s}", .{code});
        try writer.writeAll(advice(client.refusal.status, code));
    }
};

/// What a person can do when S3 refuses a request of the state.
fn advice(status: u16, code: []const u8) []const u8 {
    for ([_]struct { []const u8, []const u8 }{
        .{ "ExpiredToken", ". The credentials have expired, so get new ones" },
        .{ "RequestTimeTooSkewed", ". The clock of this computer is wrong" },
        .{ "AuthorizationHeaderMalformed", wrong_region },
        .{ "PermanentRedirect", wrong_region },
        .{ "TemporaryRedirect", wrong_region },
    }) |known| if (std.mem.eql(u8, code, known[0])) return known[1];
    if (std.mem.startsWith(u8, code, "KMS.")) return ". Look at the KMS key of the bucket";
    return switch (status) {
        301, 307 => wrong_region,
        403 => ". The bucket must belong to the account of its region, and castor needs s3:GetObject, s3:PutObject and s3:ListBucket for it. If a KMS key encrypts the bucket, castor also needs kms:GenerateDataKey and kms:Decrypt for the key",
        404 => ". castor does not create this bucket, so create it first",
        else => "",
    };
}

const wrong_region = ". Check that the bucket is in the region of aws.StateBucket";

/// S3 wrote the date before the answer arrived, so the largest value is the best one.
fn later_boot_time(known: ?i64, date_s: i64, boot_s: i64) i64 {
    return @max(known orelse std.math.minInt(i64), date_s - boot_s);
}

fn error_of(status: u16, code: []const u8) Error {
    return switch (status) {
        404 => if (std.mem.eql(u8, code, "NoSuchKey")) error.NoObject else error.Refused,
        412 => error.Changed,
        // 409: S3 does another write of the same object at the same time.
        408, 409, 429, 500...599 => error.NoAnswer,
        // S3 gives this code with the status 400.
        else => if (std.mem.eql(u8, code, "RequestTimeout")) error.NoAnswer else error.Refused,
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

test "the advice for each refusal of S3" {
    for ([_]struct { u16, []const u8, []const u8 }{
        .{ 400, "AuthorizationHeaderMalformed", "region of aws.StateBucket" },
        .{ 301, "", "region of aws.StateBucket" },
        .{ 400, "ExpiredToken", "get new ones" },
        .{ 403, "RequestTimeTooSkewed", "clock" },
        .{ 400, "KMS.DisabledException", "KMS key" },
        .{ 403, "AccessDenied", "kms:GenerateDataKey" },
        .{ 404, "NoSuchBucket", "create it first" },
    }) |case| try std.testing.expect(std.mem.find(u8, advice(case[0], case[1]), case[2]) != null);
    for ([_][]const u8{ "InvalidRequest", "InvalidToken" }) |code| try std.testing.expectEqualStrings("", advice(400, code));
}
