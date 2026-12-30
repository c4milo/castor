//! AWS Key Management Service. Its API has JSON where the other services have a query and XML, so its operations are written
//! by hand from the AWS KMS API Reference.
const std = @import("std");
const stdx = @import("stdx");
const limits = @import("limits.zig");

const base64 = stdx.encoding.base64;
const json = stdx.encoding.json;
const CpuFeatures = stdx.platform.CpuFeatures;

pub const service = service_metadata;
const service_metadata = struct {
    pub const endpoint_prefix = "kms";
    /// The start of the header `x-amz-target`, which names the operation.
    pub const target_prefix = "TrentService.";
};

/// One key-value pair of an encryption context.
pub const EncryptionContextPair = struct { key: []const u8, value: []const u8 };

/// Decrypts what `Encrypt` gave for a symmetric key.
pub const Decrypt = struct {
    /// The ciphertext in base64, as the AWS CLI prints it. `is_ciphertext` checks it.
    ciphertext_blob: []const u8,
    /// The same pairs as in the encryption, in any order. KMS refuses the ciphertext when one differs.
    encryption_context: []const EncryptionContextPair,
    /// The key ID, the key ARN, the alias name with its prefix `alias/`, or the alias ARN. KMS can find the key without it, but
    /// this library requires it: KMS then refuses what another key encrypted.
    key_id: []const u8,

    pub const service = service_metadata;
    pub const action = "Decrypt";
    pub const Output = struct {
        /// A secret in the storage that the caller gave. The body of the response has it too, in base64. Wipe both after the use.
        /// The code and the message of an error also go in that storage, so give a few hundred bytes even for a short secret.
        plaintext: []u8,
    };

    /// Writes the body of the request. `aws.Request.sign` calls it.
    pub fn write_body(decrypt: *const Decrypt, buffer: []u8, features: CpuFeatures) error{ InvalidParameter, NoSpaceLeft }![]const u8 {
        if (!is_ciphertext(decrypt.ciphertext_blob, features)) return error.InvalidParameter;
        if (decrypt.key_id.len == 0 or decrypt.key_id.len > limits.kms_key_id_bytes_max) return error.InvalidParameter;
        return decrypt.write_json(buffer, features) catch |reason| switch (reason) {
            error.NoSpaceLeft => error.NoSpaceLeft,
            // A text that is not UTF-8.
            else => error.InvalidParameter,
        };
    }

    fn write_json(decrypt: *const Decrypt, buffer: []u8, features: CpuFeatures) json.TextWriter.Error![]const u8 {
        var writer: json.TextWriter = .init(buffer, .text, features);
        try writer.begin_object();
        try writer.member_string("CiphertextBlob", decrypt.ciphertext_blob);
        try writer.member_begin_object("EncryptionContext");
        for (decrypt.encryption_context) |pair| try writer.member_string(pair.key, pair.value);
        try writer.end_object();
        try writer.member_string("KeyId", decrypt.key_id);
        try writer.end_object();
        return writer.written();
    }

    /// Reads the body of an answer with no error. `aws.Response.read` calls it. The output is in `storage`, which has no part of
    /// the secret after an error.
    pub fn read_output(body: []const u8, features: CpuFeatures, storage: []u8) error{ InvalidAnswer, NoSpaceLeft }!Output {
        // A string of JSON that has an escape is written here first.
        var unescaped: [base64.Encoder.encoded_len(limits.kms_plaintext_bytes_max, true)]u8 = undefined;
        defer std.crypto.secureZero(u8, &unescaped);
        const member = json.find_member(body, "Plaintext", &unescaped, features) catch return error.InvalidAnswer;
        const text = switch (member orelse return error.InvalidAnswer) {
            .string => |string| string,
            else => return error.InvalidAnswer,
        };
        errdefer std.crypto.secureZero(u8, storage);
        const len = decode_base64(text, storage, features) catch |reason| return if (reason == error.NoSpaceLeft) error.NoSpaceLeft else error.InvalidAnswer;
        // KMS encrypts one byte at least.
        if (len == 0) return error.InvalidAnswer;
        return .{ .plaintext = storage[0..len] };
    }
};

/// Whether `text` can be a ciphertext of KMS in base64. A secret that nobody encrypted is refused in most cases: it is not
/// base64, or it is too short, as a key of 32 bytes in hexadecimal is.
pub fn is_ciphertext(text: []const u8, features: CpuFeatures) bool {
    var bytes: [limits.kms_ciphertext_bytes_max]u8 = undefined;
    const len = decode_base64(text, &bytes, features) catch return false;
    return len >= limits.kms_ciphertext_bytes_min;
}

fn decode_base64(text: []const u8, buffer: []u8, features: CpuFeatures) (base64.Error || error{NoSpaceLeft})!usize {
    var decoder: base64.Decoder = undefined;
    decoder.init(.{ .accept = .standard, .padding = .required }, features);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&decoder));
    return decoder.decode_all(text, buffer);
}

const testing = std.testing;
const request_module = @import("request.zig");
const test_crypto = @import("test_crypto.zig");
const Response = @import("response.zig").Response;

const example: Decrypt = .{
    .ciphertext_blob = "AQIC" ** 22,
    .encryption_context = &.{ .{ .key = "service", .value = "web" }, .{ .key = "file", .value = "a.key" } },
    .key_id = "arn:aws:kms:us-east-1:123456789012:key/1",
};

test "a request is what botocore makes" {
    var request: request_module.Request = undefined;
    var buffer: [512]u8 = undefined;
    try request.sign(&buffer, &.{
        .host = "kms.us-east-1.amazonaws.com",
        .region = "us-east-1",
        .service = service.endpoint_prefix,
        .access_key_id = "ASIAFIRST",
        .secret_access_key = "secret",
        .session_token = "to/ken==",
        .crypto = test_crypto.context(),
    }, 1_440_938_160, example);
    try testing.expectEqualStrings("POST", request.method());
    try testing.expectEqualStrings("/", request.target());
    try testing.expectEqualStrings("{\"CiphertextBlob\":\"" ++ "AQIC" ** 22 ++
        \\","EncryptionContext":{"service":"web","file":"a.key"},"KeyId":"arn:aws:kms:us-east-1:123456789012:key/1"}
    , request.body);
    const expected = [_][2][]const u8{
        .{ "content-type", "application/x-amz-json-1.1" },
        .{ "x-amz-target", "TrentService.Decrypt" },
        .{ "x-amz-date", "20150830T123600Z" },
        .{ "x-amz-security-token", "to/ken==" },
        // What botocore 1.45.10 writes for the same request.
        .{ "authorization", "AWS4-HMAC-SHA256 Credential=ASIAFIRST/20150830/us-east-1/kms/aws4_request, SignedHeaders=content-type;host;x-amz-date;x-amz-security-token;x-amz-target, Signature=8671a836f2b5501d7c62dbb02b4066c9284793051be0d369d2657c3a765eb650" },
    };
    const headers = request.headers().headers;
    try testing.expectEqual(expected.len, headers.len);
    for (expected, headers) |pair, header| {
        try testing.expectEqualStrings(pair[0], header.name);
        try testing.expectEqualStrings(pair[1], header.value);
    }
}

test "a request that KMS refuses is not written" {
    var buffer: [16 * 1024]u8 = undefined;
    var decrypt = example;
    decrypt.key_id = "k" ** limits.kms_key_id_bytes_max;
    _ = try decrypt.write_body(&buffer, .detect());
    try testing.expectError(error.NoSpaceLeft, decrypt.write_body(buffer[0..2048], .detect()));
    for ([_][]const u8{ "", "k" ** (limits.kms_key_id_bytes_max + 1), "\xff" }) |key_id| {
        decrypt.key_id = key_id;
        try testing.expectError(error.InvalidParameter, decrypt.write_body(&buffer, .detect()));
    }
    decrypt = example;
    decrypt.ciphertext_blob = "a secret";
    try testing.expectError(error.InvalidParameter, decrypt.write_body(&buffer, .detect()));
}

test "a text that is not base64, or has a wrong length, is not a ciphertext" {
    const texts = [_][]const u8{
        "",
        // A key of 32 bytes in hexadecimal is base64 of 48 bytes.
        "0f" ** 32,
        "-----BEGIN PRIVATE KEY-----\n" ++ "a" ** 200,
        "A" ** 201,
        "AQIC" ** 22 ++ "\n",
        // Without its padding, and in the alphabet of URLs.
        "A" ** 84 ++ "AA",
        "AQI_" ** 22,
        "AQIC" ** (limits.kms_ciphertext_bytes_max / 3 + 1),
    };
    for (texts) |text| try testing.expect(!is_ciphertext(text, .detect()));
    for ([_][]const u8{ "AQIC" ** 22, "AQIC" ** (limits.kms_ciphertext_bytes_max / 3), "A" ** 84 ++ "AA==" }) |text| {
        try testing.expect(is_ciphertext(text, .detect()));
    }
}

test "an answer" {
    const response: Response = .{ .status = 200, .body =
        \\{"KeyId":"arn:aws:kms:us-east-1:123456789012:key/1","Plaintext":"YSBr\/ZU=","EncryptionAlgorithm":"SYMMETRIC_DEFAULT"}
    };
    var storage: [8]u8 = undefined;
    try testing.expectEqualStrings("a k\xfd\x95", (try response.read(Decrypt, .detect(), &storage)).output.plaintext);
    try testing.expectError(error.NoSpaceLeft, response.read(Decrypt, .detect(), storage[0..4]));
    try testing.expectEqualSlices(u8, &@as([4]u8, @splat(0)), storage[0..4]);

    const longest = try testing.allocator.alloc(u8, limits.kms_plaintext_bytes_max);
    defer testing.allocator.free(longest);
    const body = "{\"Plaintext\":\"" ++ "\\/\\/\\/\\/" ** (limits.kms_plaintext_bytes_max / 3) ++ "\\/w==\"}";
    const answer = try (Response{ .status = 200, .body = body }).read(Decrypt, .detect(), longest);
    try testing.expectEqual(limits.kms_plaintext_bytes_max, answer.output.plaintext.len);
}

test "a body that is not an answer" {
    var storage: [64]u8 = undefined;
    for ([_][]const u8{ "", "<html/>", "[]", "{}", "{\"Plaintext\":null}", "{\"Plaintext\":\"\"}", "{\"Plaintext\":\"a key\"}" }) |body| {
        try testing.expectError(error.InvalidAnswer, (Response{ .status = 200, .body = body }).read(Decrypt, .detect(), &storage));
    }
}

test "an error" {
    var storage: [128]u8 = undefined;
    const cases = [_]struct { u16, []const u8, []const u8, []const u8, @import("service_error.zig").ServiceError.Kind }{
        .{ 400, "{\"__type\":\"com.amazonaws.kms#InvalidCiphertextException\"}", "InvalidCiphertextException", "", .non_retryable },
        .{ 400, "{\"__type\":\"ThrottlingException\",\"message\":\"Rate \\\"exceeded\\\"\"}", "ThrottlingException", "Rate \"exceeded\"", .throttling },
        .{ 400, "{\"__type\":\"aws.kms#ThrottlingException:http://example.com/#a\"}", "ThrottlingException", "", .throttling },
        .{ 400, "{\"Message\":\"No access.\",\"__type\":\"AccessDeniedException\"}", "AccessDeniedException", "No access.", .non_retryable },
        .{ 500, "{\"__type\":\"KMSInternalException\"}", "KMSInternalException", "", .transient },
        .{ 502, "<html/>", "", "", .transient },
        .{ 400, "{\"__type\":1}", "", "", .non_retryable },
    };
    for (cases) |case| {
        const service_error = (try (Response{ .status = case[0], .body = case[1] }).read(Decrypt, .detect(), &storage)).service_error;
        try testing.expectEqual(case[0], service_error.status);
        try testing.expectEqualStrings(case[2], service_error.code);
        try testing.expectEqualStrings(case[3], service_error.message);
        try testing.expectEqual(case[4], service_error.kind());
    }
    try testing.expectError(error.NoSpaceLeft, (Response{ .status = cases[0][0], .body = cases[0][1] }).read(Decrypt, .detect(), storage[0..20]));
}
