//! The login to a database of Amazon RDS as an IAM role, with no password that somebody keeps (Amazon RDS User Guide,
//! "IAM database authentication"). A client of the database shows an authentication token in the place of a password.
const std = @import("std");
const colibri = @import("colibri");
const stdx = @import("stdx");
const limits = @import("limits.zig");
const region_module = @import("region");
const Credentials = @import("credentials.zig").Credentials;

const sigv4 = colibri.sigv4;

/// The lifetime of a token. It ends sooner when the credentials expire. A session that started does not end with its token.
pub const token_seconds: u32 = 15 * 60;

pub const Login = struct {
    /// The name of the database's endpoint. `is_endpoint` checks it.
    host: []const u8,
    port: u16,
    user: []const u8,
    region: []const u8,
    credentials: Credentials,
    crypto: stdx.crypto.Context,

    const PresignError = @typeInfo(@typeInfo(@TypeOf(sigv4.presign)).@"fn".return_type.?).error_union.error_set;
    pub const Error = PresignError || error{NotAnEndpoint};

    /// Writes the token, which is a secret, in `buffer`. A buffer of `limits.rds_token_bytes_max` bytes holds a token with a
    /// session token of AWS. `unix_seconds` is the time now.
    pub fn write_token(login: *const Login, buffer: []u8, unix_seconds: u64) Error![]const u8 {
        if (!is_endpoint(login.host, login.region)) return error.NotAnEndpoint;
        // The signature covers the port too.
        var host_buffer: [sigv4.constants.limits.host_len_max]u8 = undefined;
        const host = std.fmt.bufPrint(&host_buffer, "{s}:{d}", .{ login.host, login.port }) catch return error.InvalidHost;
        var path: [limits.rds_path_bytes_max]u8 = undefined;
        const url = try sigv4.presign(buffer, &.{
            .host = host,
            .region = login.region,
            .service = "rds-db",
            .access_key_id = login.credentials.access_key_id,
            .secret_access_key = login.credentials.secret_access_key,
            .session_token = login.credentials.session_token,
            .crypto = login.crypto,
        }, unix_seconds, .{ .path = try write_path(&path, login.user), .expires_seconds = token_seconds });
        // The token is a presigned request to connect, without its scheme.
        return url["https://".len..];
    }
};

fn write_path(buffer: []u8, user: []const u8) colibri.core.Writer.Error![]const u8 {
    var writer: colibri.core.Writer = .init(buffer);
    try writer.write_bytes("/?Action=connect&DBUser=");
    try colibri.http.uri.write_encoded(&writer, user, .unreserved);
    return writer.written();
}

/// Whether `host` has the form of an endpoint of RDS in `region`, such as `orders.c1a2b3.us-east-1.rds.amazonaws.com`. AWS
/// does not take another name of the database: "You cannot use a custom Route 53 DNS record instead of the DB instance endpoint
/// to generate the authentication token." The writer endpoint of an Aurora global database has no region. For it, `region` is
/// that of the primary cluster.
pub fn is_endpoint(host: []const u8, region: []const u8) bool {
    const known = region_module.find(region) orelse return false;
    const suffix = known.partition.dns_suffix();
    if (ends_with_labels(host, &.{ "global", "rds", suffix })) return true;
    // The regions of China have the name of the service first.
    return ends_with_labels(host, &.{ known.name, "rds", suffix }) or ends_with_labels(host, &.{ "rds", known.name, suffix });
}

/// Whether `host` has a label, and then `parts`.
fn ends_with_labels(host: []const u8, parts: []const []const u8) bool {
    var rest = host;
    var index = parts.len;
    while (index > 0) : (index -= 1) {
        rest = std.mem.cutSuffix(u8, rest, parts[index - 1]) orelse return false;
        rest = std.mem.cutSuffix(u8, rest, ".") orelse return false;
    }
    return rest.len > 0;
}

const testing = std.testing;
const test_crypto = @import("test_crypto.zig");

test "the host of an endpoint has the region" {
    try testing.expect(is_endpoint("orders.c1a2b3.us-east-1.rds.amazonaws.com", "us-east-1"));
    try testing.expect(is_endpoint("orders.c1a2b3.rds.cn-north-1.amazonaws.com.cn", "cn-north-1"));
    try testing.expect(is_endpoint("orders.global-c1a2b3.global.rds.amazonaws.com", "us-east-1"));
    const others = [_][]const u8{
        "",
        "db.example.com",
        ".us-east-1.rds.amazonaws.com",
        "us-east-1.rds.amazonaws.com",
        "orders.c1a2b3.eu-west-1.rds.amazonaws.com",
        "orders.c1a2b3-us-east-1.rds.amazonaws.com",
        "orders.c1a2b3.us-east-1.rds.amazonaws.com.example.com",
        "rds.us-east-1.example.com",
    };
    for (others) |host| try testing.expect(!is_endpoint(host, "us-east-1"));
    try testing.expect(!is_endpoint("orders.c1a2b3.nowhere-1.rds.amazonaws.com", "nowhere-1"));
}

test "a token is what botocore makes" {
    var login: Login = .{
        .host = "orders.c1a2b3.us-east-1.rds.amazonaws.com",
        .port = 5432,
        .user = "o@b",
        .region = "us-east-1",
        .credentials = .{ .access_key_id = "ASIAFIRST", .secret_access_key = "secret", .session_token = "to/ken==" },
        .crypto = test_crypto.context(),
    };
    var buffer: [limits.rds_token_bytes_max]u8 = undefined;
    try testing.expectEqualStrings(expected_token, try login.write_token(&buffer, 1_440_938_160));
    try testing.expectError(error.NoSpaceLeft, login.write_token(buffer[0..100], 1_440_938_160));
    login.host = "orders.example.com";
    try testing.expectError(error.NotAnEndpoint, login.write_token(&buffer, 1_440_938_160));
    login.host = "a" ** sigv4.constants.limits.host_len_max ++ ".us-east-1.rds.amazonaws.com";
    try testing.expectError(error.InvalidHost, login.write_token(&buffer, 1_440_938_160));
}

/// What botocore 1.45.10 makes for the same login, credentials and time (`generate_db_auth_token`), with the parameters in
/// the order that the signature has them.
const expected_token = "orders.c1a2b3.us-east-1.rds.amazonaws.com:5432/?Action=connect&DBUser=o%40b" ++
    "&X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=ASIAFIRST%2F20150830%2Fus-east-1%2Frds-db%2Faws4_request&X-Amz-Date=20150830T123600Z&X-Amz-Expires=900" ++
    "&X-Amz-Security-Token=to%2Fken%3D%3D&X-Amz-SignedHeaders=host&X-Amz-Signature=65c80f6c5f1f86d7aa602e0bb9a39fb8554d9863bdc19d867d51daf2fe3bef7d";
