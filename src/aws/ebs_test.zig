//! The requests and the answers of ebs.zig. Each signature is the one of botocore 1.45.11 for the same request.
const std = @import("std");
const ebs = @import("ebs.zig");
const limits = @import("limits.zig");
const Request = @import("request.zig").Request;
const Response = @import("response.zig").Response;
const test_crypto = @import("test_crypto.zig");

const testing = std.testing;
const snapshot_id = "snap-0123456789abcdef0";
const block: [ebs.block_bytes]u8 = @splat(7);

fn sign(request: *Request, buffer: []u8, operation: anytype) Request.Error!void {
    return request.sign(buffer, &.{
        .host = "ebs.us-east-1.amazonaws.com",
        .region = "us-east-1",
        .service = ebs.service.endpoint_prefix,
        .access_key_id = "ASIAFIRST",
        .secret_access_key = "secret",
        .session_token = "to/ken==",
        .crypto = test_crypto.context(),
    }, 1_440_938_160, operation);
}

fn expect_headers(expected: []const [2][]const u8, request: *const Request) !void {
    const headers = request.headers().headers;
    try testing.expectEqual(expected.len, headers.len);
    for (expected, headers) |pair, header| {
        try testing.expectEqualStrings(pair[0], header.name);
        try testing.expectEqualStrings(pair[1], header.value);
    }
}

fn sha256(bytes: []const u8) !ebs.Checksum {
    var digest: ebs.Checksum = undefined;
    try test_crypto.context().hash.sha256(&digest, bytes);
    return digest;
}

test "a block goes out with its checksum, and the signature leaves it out" {
    var request: Request = undefined;
    var buffer: [256]u8 = undefined;
    try sign(&request, &buffer, ebs.PutSnapshotBlock{ .snapshot_id = snapshot_id, .block_index = 3, .block_data = &block, .checksum = try sha256(&block) });
    try testing.expectEqualStrings("PUT", request.method());
    try testing.expectEqualStrings("/snapshots/" ++ snapshot_id ++ "/blocks/3", request.target());
    // The request does not copy the block.
    try testing.expectEqual(@as([*]const u8, &block), request.body.ptr);
    try expect_headers(&.{
        .{ "x-amz-checksum", "tAwxgAgWAt0K1xXWD3v780t3erlGZ/MYbDLRljAlS8c=" },
        .{ "x-amz-checksum-algorithm", "SHA256" },
        .{ "x-amz-data-length", "524288" },
        .{ "x-amz-content-sha256", "UNSIGNED-PAYLOAD" },
        .{ "x-amz-date", "20150830T123600Z" },
        .{ "x-amz-security-token", "to/ken==" },
        .{ "authorization", "AWS4-HMAC-SHA256 Credential=ASIAFIRST/20150830/us-east-1/ebs/aws4_request, SignedHeaders=host;x-amz-checksum;x-amz-checksum-algorithm;x-amz-content-sha256;x-amz-data-length;x-amz-date;x-amz-security-token, Signature=e416267a9133c2015fd1ea2ecc772e3d4aa3b4749ce13cdf0f6b9a09825247fe" },
    }, &request);
}

test "the end of a snapshot has the checksum of the checksums" {
    var request: Request = undefined;
    var buffer: [256]u8 = undefined;
    const checksum = try sha256(&block);
    try sign(&request, &buffer, ebs.CompleteSnapshot{ .snapshot_id = snapshot_id, .changed_blocks_count = 2, .checksum = try sha256(&(checksum ++ checksum)) });
    try testing.expectEqualStrings("POST", request.method());
    try testing.expectEqualStrings("/snapshots/completion/" ++ snapshot_id, request.target());
    try testing.expectEqualStrings("", request.body);
    try expect_headers(&.{
        .{ "x-amz-changedblockscount", "2" },
        .{ "x-amz-checksum", "iYDwkBEH599spgXFKvUYeYZ1ApBGLuUIFYyTqkIfgLI=" },
        .{ "x-amz-checksum-aggregation-method", "LINEAR" },
        .{ "x-amz-checksum-algorithm", "SHA256" },
        .{ "x-amz-date", "20150830T123600Z" },
        .{ "x-amz-security-token", "to/ken==" },
        .{ "authorization", "AWS4-HMAC-SHA256 Credential=ASIAFIRST/20150830/us-east-1/ebs/aws4_request, SignedHeaders=host;x-amz-changedblockscount;x-amz-checksum;x-amz-checksum-aggregation-method;x-amz-checksum-algorithm;x-amz-date;x-amz-security-token, Signature=12d998c32354474e45b5b39ac02147fe228e3a1b91bffa926113a8b4f56618c8" },
    }, &request);
}

const start: ebs.StartSnapshot = .{ .volume_size = 1, .description = "sha256:00", .client_token = "token", .tags = &.{.{ .key = "castor:name", .value = "a \"web\"" }} };

test "a new snapshot has its size, its description, a token and the tags" {
    var request: Request = undefined;
    var buffer: [256]u8 = undefined;
    try sign(&request, &buffer, start);
    try testing.expectEqualStrings("POST", request.method());
    try testing.expectEqualStrings("/snapshots", request.target());
    try testing.expectEqualStrings("application/json", request.headers().headers[0].value);
    try testing.expectEqualStrings(
        \\{"VolumeSize":1,"Description":"sha256:00","ClientToken":"token","Tags":[{"Key":"castor:name","Value":"a \"web\""}]}
    , request.body);
}

test "a request that AWS refuses is not written" {
    var request: Request = undefined;
    var buffer: [1024]u8 = undefined;
    inline for (.{
        .{ "volume_size", 0 },
        .{ "volume_size", limits.ebs_volume_gib_max + 1 },
        .{ "description", "d" ** (limits.ebs_description_bytes_max + 1) },
        .{ "description", "\xff" },
        .{ "client_token", "" },
        .{ "client_token", "t" ** (limits.ebs_client_token_bytes_max + 1) },
        .{ "tags", &(@as([limits.ebs_tags_max + 1]ebs.Tag, @splat(.{ .key = "a", .value = "b" }))) },
    }) |case| {
        var wrong = start;
        @field(wrong, case[0]) = case[1];
        try testing.expectError(error.InvalidParameter, sign(&request, &buffer, wrong));
    }
    try testing.expectError(error.NoSpaceLeft, sign(&request, buffer[0..32], start));
    for ([_][]const u8{ "", "snap", "vol-1", "snap-1/../2", "snap-1?a=b", "snap-" ++ "0" ** limits.ebs_snapshot_id_bytes_max }) |id| {
        try testing.expectError(error.InvalidParameter, sign(&request, &buffer, ebs.PutSnapshotBlock{ .snapshot_id = id, .block_index = 0, .block_data = &block, .checksum = @splat(0) }));
        try testing.expectError(error.InvalidParameter, sign(&request, &buffer, ebs.CompleteSnapshot{ .snapshot_id = id, .changed_blocks_count = 1, .checksum = @splat(0) }));
    }
}

test "an answer has the ID of the snapshot" {
    var storage: [64]u8 = undefined;
    const response: Response = .{ .status = 201, .body = "{\"Status\":\"pending\",\"SnapshotId\":\"" ++ snapshot_id ++ "\",\"BlockSize\":524288}" };
    try testing.expectEqualStrings(snapshot_id, (try response.read(ebs.StartSnapshot, .detect(), &storage)).output.snapshot_id);
    for ([_][]const u8{ "", "{}", "{\"SnapshotId\":1}", "{\"SnapshotId\":\"snap-1/2\"}" }) |body| {
        try testing.expectError(error.InvalidAnswer, (Response{ .status = 201, .body = body }).read(ebs.StartSnapshot, .detect(), &storage));
    }
    try testing.expectEqual({}, (try (Response{ .status = 201, .body = "{}" }).read(ebs.PutSnapshotBlock, .detect(), &storage)).output);
}

test "the code of an error is in a header" {
    var storage: [128]u8 = undefined;
    for ([_][]const u8{ "ConflictException", "ConflictException:http://internal.amazon.com/", "com.amazonaws.ebs#ConflictException" }) |error_type| {
        const response: Response = .{ .status = 409, .error_type = error_type, .body = "{\"Message\":\"The snapshot is not pending.\"}" };
        const service_error = (try response.read(ebs.PutSnapshotBlock, .detect(), &storage)).service_error;
        try testing.expectEqualStrings("ConflictException", service_error.code);
        try testing.expectEqualStrings("The snapshot is not pending.", service_error.message);
        try testing.expectEqual(.non_retryable, service_error.kind());
    }
    const throttled: Response = .{ .status = 400, .error_type = "RequestThrottledException", .body = "{}" };
    try testing.expectEqual(.throttling, (try throttled.read(ebs.PutSnapshotBlock, .detect(), &storage)).service_error.kind());
    try testing.expectError(error.NoSpaceLeft, throttled.read(ebs.PutSnapshotBlock, .detect(), storage[0..8]));
}
