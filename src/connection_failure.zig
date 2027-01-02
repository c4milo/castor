//! Why castor could not connect to a provider with the right identity. It knows no provider: the code of each one in
//! `src/io/` fills it, and `IdentityShow` prints it.
const std = @import("std");
const json_lines = @import("json_lines.zig");

const Line = json_lines.Line;

pub const ConnectionFailure = struct {
    reason: Reason,
    provider: Provider,
    /// What is wrong, as one sentence without a period.
    headline: []const u8,
    /// What the provider answered, when it says more than the headline.
    detail: ?[]const u8 = null,
    /// What to do next.
    help: []const u8,
    /// The ID of the declared account. Null when the failure is of the first credentials, which are for all the accounts.
    account: ?[]const u8 = null,
    /// What the files call the account.
    account_name: ?[]const u8 = null,
    /// Null when the failure is of the whole account.
    region: ?[]const u8 = null,
    /// The ARN of the role that castor assumes.
    role: ?[]const u8 = null,
    /// The setting that names the first credentials, such as `AWS_SHARED_CREDENTIALS_FILE`.
    source: ?[]const u8 = null,
    /// The file with the first credentials, when they are wrong.
    source_file: ?[]const u8 = null,
    /// The profile in that file.
    profile: ?[]const u8 = null,
    /// The URL that castor could not connect to.
    url: ?[]const u8 = null,
    /// The ARN of the credentials, when castor knows it.
    identity: ?[]const u8 = null,
    /// The request that failed each time, when castor sent it more than once.
    operation: ?[]const u8 = null,
    /// How many times castor sent it.
    attempts: ?usize = null,

    pub const Provider = @import("resources/resource.zig").Provider;

    /// A program decides by this name, so docs/json.md lists each one.
    pub const Reason = enum {
        no_endpoint,
        no_credentials,
        long_term_credentials,
        source_failed,
        expired_credentials,
        credentials_refused,
        wrong_account,
        wrong_partition,
        role_refused,
        region_refused,
        clock_skew,
        no_network,
        tls_failed,
        throttled,
        service_unavailable,
        other_answer,
    };

    const facts = .{ "account", "account_name", "region", "role", "source", "source_file", "profile", "url", "identity", "operation", "attempts" };

    /// Writes one line of JSON.
    pub fn write_json(failure: ConnectionFailure, writer: *std.Io.Writer) json_lines.Error!void {
        var line: Line = try .start(writer, "error");
        try line.member("kind", @as([]const u8, "connection"));
        try line.member("reason", failure.reason);
        try line.member("provider", failure.provider);
        try line.member("message", failure.headline);
        inline for (.{"detail"} ++ facts) |name| {
            if (@field(failure, name)) |value| try line.member(name, value);
        }
        try line.member("help", failure.help);
        try line.end();
    }
};

test "a failure as JSON escapes what the provider wrote" {
    var buffer: [1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const failure: ConnectionFailure = .{
        .reason = .wrong_account,
        .provider = .aws,
        .headline = "The credentials belong to another account",
        .detail = "a\x1b[31m",
        .help = "Use credentials of the account",
        .account = "123456789012",
        .account_name = "production",
        .region = "us-east-1",
        .source = "AWS_CONFIG_FILE",
        .operation = "DescribeVpcs",
        .attempts = 5,
    };
    try failure.write_json(&writer);
    try std.testing.expectEqualStrings(
        \\{"type":"error","kind":"connection","reason":"wrong_account","provider":"aws","message":"The credentials belong to another account","detail":"a\u001b[31m","account":"123456789012","account_name":"production","region":"us-east-1","source":"AWS_CONFIG_FILE","operation":"DescribeVpcs","attempts":5,"help":"Use credentials of the account"}
        \\
    , writer.buffered());
}
