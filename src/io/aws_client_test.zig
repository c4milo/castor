//! Tests the client with a server on this computer, which gives the answers of a list.
const std = @import("std");
const aws = @import("aws");
const aws_client = @import("aws_client.zig");
const castor = @import("castor");
const Source = @import("aws_credential_source.zig").Source;
const stdx = @import("stdx");

const AwsClient = aws_client.AwsClient;
const Io = std.Io;
const testing = std.testing;

const Account = castor.AwsAccount;

pub const Answer = struct {
    status: std.http.Status = .ok,
    content_encoding: []const u8 = "identity",
    body: []const u8,
    /// The server promises to keep the connection, and then closes it.
    breaks_promise: bool = false,
};

/// What the client sent.
const Seen = struct {
    memory: [160]u8 = undefined,
    len: usize = 0,

    /// Writes the action, the key and the region that signed the request, and the role and the session that it asks for.
    fn record(seen: *Seen, authorization: []const u8, body: []const u8) void {
        const action = between(body, "Action=", "&");
        var scope = std.mem.splitScalar(u8, between(authorization, "Credential=", ","), '/');
        const key = scope.next().?;
        _ = scope.next();
        const region = scope.next() orelse "";
        var writer: std.Io.Writer = .fixed(&seen.memory);
        writer.writeAll(action) catch unreachable;
        for ([_][]const u8{ key, region, between(body, "RoleArn=", "&"), between(body, "RoleSessionName=", "&") }) |part| {
            if (part.len > 0) writer.print(" {s}", .{part}) catch unreachable;
        }
        seen.len = writer.end;
    }
};

/// The text from the end of `start` to `end`, or to the end of the text.
fn between(text: []const u8, start: []const u8, end: []const u8) []const u8 {
    const rest = text[(std.mem.find(u8, text, start) orelse return "") + start.len ..];
    return rest[0 .. std.mem.find(u8, rest, end) orelse rest.len];
}

fn answer_all(io: Io, server: *Io.net.Server, answers: []const Answer, seen: []Seen) !void {
    for (answers, seen) |answer, *one| {
        var stream = try server.accept(io);
        defer stream.close(io);
        var read_buffer: [8192]u8 = undefined;
        var write_buffer: [1024]u8 = undefined;
        var reader = stream.reader(io, &read_buffer);
        var writer = stream.writer(io, &write_buffer);
        var http: std.http.Server = .init(&reader.interface, &writer.interface);
        var request = try http.receiveHead();
        var authorization: [512]u8 = undefined;
        var authorization_len: usize = 0;
        var headers = request.iterateHeaders();
        while (headers.next()) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name, "authorization")) continue;
            authorization_len = header.value.len;
            @memcpy(authorization[0..authorization_len], header.value);
        }
        var body: [32 << 10]u8 = undefined;
        const length = request.head.content_length.?;
        try (try request.readerExpectContinue(&.{})).readSliceAll(body[0..length]);
        one.record(authorization[0..authorization_len], body[0..length]);
        try request.respond(answer.body, .{ .status = answer.status, .keep_alive = answer.breaks_promise, .extra_headers = &.{.{ .name = "content-encoding", .value = answer.content_encoding }} });
    }
}

/// A client, and a server that gives `answers` in their order.
pub const Fixture = struct {
    server: Io.net.Server,
    seen: [12]Seen = @splat(.{}),
    answers_len: usize,
    answered: Io.Future(@typeInfo(@TypeOf(answer_all)).@"fn".return_type.?),
    client: AwsClient,
    /// The endpoint keeps slices of it.
    url: [64]u8 = undefined,
    memory: [4096]u8 = undefined,

    pub fn init(fixture: *Fixture, source: Source, answers: []const Answer) !void {
        const io = testing.io;
        var address: Io.net.IpAddress = try .parse("127.0.0.1", 0);
        fixture.* = .{ .server = try address.listen(io, .{}), .answers_len = answers.len, .answered = undefined, .client = undefined };
        errdefer fixture.server.deinit(io);
        const url = try std.fmt.bufPrint(&fixture.url, "http://127.0.0.1:{d}", .{fixture.server.socket.address.getPort()});
        const random: std.Random.IoSource = .{ .io = io };
        try fixture.client.init(testing.allocator, io, .{
            .endpoint = try .parse(url),
            .source = source,
            .role_session_name = "run-42",
            .crypto = stdx.crypto.init(.detect(), random.interface()),
        });
        errdefer fixture.client.deinit(testing.allocator);
        fixture.answered = try io.concurrent(answer_all, .{ io, &fixture.server, answers, fixture.seen[0..answers.len] });
    }

    pub fn deinit(fixture: *Fixture) void {
        const io = testing.io;
        fixture.answered.cancel(io) catch {};
        fixture.client.deinit(testing.allocator);
        fixture.server.deinit(io);
    }

    pub fn describe(fixture: *Fixture, account: Account, region: []const u8) !void {
        _ = try fixture.client.call(account, region, aws.ec2.DescribeVpcs{}, &fixture.memory);
    }

    /// Compares the requests that the server got with `expected`, which must be as many as the answers.
    fn expect_requests(fixture: *Fixture, expected: []const []const u8) !void {
        try fixture.answered.await(testing.io);
        try testing.expectEqual(expected.len, fixture.answers_len);
        for (expected, fixture.seen[0..expected.len]) |text, *seen| try testing.expectEqualStrings(text, seen.memory[0..seen.len]);
    }

    fn expect_failure(fixture: *const Fixture, reason: @FieldType(@TypeOf(fixture.client.failure()), "reason"), detail: ?[]const u8) !void {
        const failure = fixture.client.failure();
        try testing.expectEqual(reason, failure.reason);
        if (detail) |text| try testing.expectEqualStrings(text, failure.detail.?) else try testing.expectEqual(null, failure.detail);
    }
};

pub const first: Source = .{ .environment = .{ .access_key_id = "ASIAFIRST", .secret_access_key = "example-secret", .session_token = "example-token" } };
const production: Account = .{ .name = "production", .id = "222222222222", .role_name = "tools/castor" };
pub const no_role: Account = .{ .name = "production", .id = "222222222222" };
const assume_production = "AssumeRole ASIAFIRST us-east-1 arn%3Aaws%3Aiam%3A%3A222222222222%3Arole%2Ftools%2Fcastor run-42";

pub fn identity(comptime account: []const u8, comptime resource: []const u8) Answer {
    return identity_in("aws", account, resource);
}

fn identity_in(comptime partition: []const u8, comptime account: []const u8, comptime resource: []const u8) Answer {
    return .{ .body = "<GetCallerIdentityResponse xmlns=\"https://sts.amazonaws.com/doc/2011-06-15/\"><GetCallerIdentityResult><Arn>arn:" ++ partition ++ ":sts::" ++ account ++ ":" ++ resource ++ "</Arn><UserId>a</UserId><Account>" ++ account ++ "</Account></GetCallerIdentityResult></GetCallerIdentityResponse>" };
}

const first_identity = identity("111111111111", "assumed-role/ci/run-42");
const role_identity = identity("222222222222", "assumed-role/castor/castor");
pub const vpcs: Answer = .{ .body = "<DescribeVpcsResponse><vpcSet/></DescribeVpcsResponse>" };

fn role_credentials(comptime operation: []const u8, comptime key: []const u8) Answer {
    return .{ .body = "<" ++ operation ++ "Response><" ++ operation ++ "Result><AssumedRoleUser><Arn>a</Arn></AssumedRoleUser><Credentials><AccessKeyId>" ++ key ++ "</AccessKeyId><SecretAccessKey>example-role-secret</SecretAccessKey><SessionToken>example-role-token</SessionToken><Expiration>2999-12-31T00:00:00Z</Expiration></Credentials></" ++ operation ++ "Result></" ++ operation ++ "Response>" };
}

fn sts_error(comptime code: []const u8, comptime message: []const u8) Answer {
    return .{ .status = .forbidden, .body = "<ErrorResponse><Error><Type>Sender</Type><Code>" ++ code ++ "</Code><Message>" ++ message ++ "</Message></Error><RequestId>r</RequestId></ErrorResponse>" };
}

fn ec2_error(comptime message: []const u8) Answer {
    return .{ .status = .forbidden, .body = "<Response><Errors><Error><Code>UnauthorizedOperation</Code><Message>" ++ message ++ "</Message></Error></Errors><RequestID>r</RequestID></Response>" };
}

test "castor assumes the role of the account once, and checks it once in each region" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ first_identity, role_credentials("AssumeRole", "ASIAROLE"), role_identity, vpcs, vpcs, role_identity, vpcs });
    defer fixture.deinit();
    try fixture.describe(production, "eu-central-1");
    try fixture.describe(production, "eu-central-1");
    try fixture.describe(production, "us-east-1");
    try fixture.expect_requests(&.{
        "GetCallerIdentity ASIAFIRST us-east-1",
        assume_production,
        "GetCallerIdentity ASIAROLE eu-central-1",
        "DescribeVpcs ASIAROLE eu-central-1",
        "DescribeVpcs ASIAROLE eu-central-1",
        "GetCallerIdentity ASIAROLE us-east-1",
        "DescribeVpcs ASIAROLE us-east-1",
    });
}

test "the client keeps an account after the memory of its ID changed" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ first_identity, role_credentials("AssumeRole", "ASIAROLE"), role_identity, vpcs, vpcs });
    defer fixture.deinit();
    var id = production.id[0..12].*;
    var account = production;
    account.id = &id;
    try fixture.describe(account, "us-east-1");
    // castor runs a file with data sources again, which gives the texts of the first run to other values.
    @memset(&id, '0');
    try fixture.describe(production, "us-east-1");
    try fixture.expect_requests(&.{ "GetCallerIdentity ASIAFIRST us-east-1", assume_production, "GetCallerIdentity ASIAROLE us-east-1", "DescribeVpcs ASIAROLE us-east-1", "DescribeVpcs ASIAROLE us-east-1" });
}

test "each account has credentials of its own" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ first_identity, role_credentials("AssumeRole", "ASIAROLE"), role_identity, role_credentials("AssumeRole", "ASIAOTHER"), identity("333333333333", "assumed-role/castor/castor"), vpcs, vpcs });
    defer fixture.deinit();
    const staging: Account = .{ .name = "staging", .id = "333333333333", .role_name = "castor" };
    try testing.expectEqualStrings("arn:aws:sts::222222222222:assumed-role/castor/castor", try fixture.client.check(production, "us-east-1"));
    try testing.expectEqualStrings("arn:aws:sts::333333333333:assumed-role/castor/castor", try fixture.client.check(staging, "us-east-1"));
    try fixture.describe(production, "us-east-1");
    try fixture.describe(staging, "us-east-1");
    try fixture.expect_requests(&.{
        "GetCallerIdentity ASIAFIRST us-east-1",
        assume_production,
        "GetCallerIdentity ASIAROLE us-east-1",
        "AssumeRole ASIAFIRST us-east-1 arn%3Aaws%3Aiam%3A%3A333333333333%3Arole%2Fcastor run-42",
        "GetCallerIdentity ASIAOTHER us-east-1",
        "DescribeVpcs ASIAROLE us-east-1",
        "DescribeVpcs ASIAOTHER us-east-1",
    });
}

test "castor does not assume the role that it already has" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ role_identity, vpcs, role_identity, vpcs });
    defer fixture.deinit();
    // The first request is also the check of the home region.
    try fixture.describe(production, "us-east-1");
    try fixture.describe(production, "eu-central-1");
    try fixture.expect_requests(&.{ "GetCallerIdentity ASIAFIRST us-east-1", "DescribeVpcs ASIAFIRST us-east-1", "GetCallerIdentity ASIAFIRST eu-central-1", "DescribeVpcs ASIAFIRST eu-central-1" });
}

test "castor gets new credentials of a role, and checks them again in each region" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ first_identity, role_credentials("AssumeRole", "ASIAROLE"), role_identity, role_identity, role_credentials("AssumeRole", "ASIANEW"), role_identity, role_identity, sts_error("AccessDenied", "no"), vpcs });
    defer fixture.deinit();
    const role = &fixture.client.sessions.sessions[0].role;
    for ([_][]const u8{ "us-east-1", "eu-central-1" }) |region| _ = try fixture.client.check(production, region);
    role.renew_at = 0;
    for ([_][]const u8{ "us-east-1", "eu-central-1" }) |region| _ = try fixture.client.check(production, region);
    // AWS refuses the role now, and the old credentials are still right.
    role.renew_at = 0;
    try fixture.describe(production, "us-east-1");
    try fixture.expect_requests(&.{
        "GetCallerIdentity ASIAFIRST us-east-1",
        assume_production,
        "GetCallerIdentity ASIAROLE us-east-1",
        "GetCallerIdentity ASIAROLE eu-central-1",
        assume_production,
        "GetCallerIdentity ASIANEW us-east-1",
        "GetCallerIdentity ASIANEW eu-central-1",
        assume_production,
        "DescribeVpcs ASIANEW us-east-1",
    });
}

const china: Account = .{ .name = "china", .id = "444444444444", .role_name = "castor" };

test "an account in China has a role and a home region of its partition" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ identity_in("aws-cn", "111111111111", "assumed-role/ci/run-42"), role_credentials("AssumeRole", "ASIAROLE"), identity_in("aws-cn", "444444444444", "assumed-role/castor/run-42") });
    defer fixture.deinit();
    const known = try fixture.client.check_first("cn-northwest-1");
    try testing.expectEqualStrings("111111111111", known.account);
    try testing.expectEqualStrings("cn-north-1", known.home_region);
    try testing.expectEqualStrings("arn:aws-cn:sts::444444444444:assumed-role/castor/run-42", try fixture.client.check(china, "cn-northwest-1"));
    try fixture.expect_requests(&.{
        "GetCallerIdentity ASIAFIRST cn-north-1",
        "AssumeRole ASIAFIRST cn-north-1 arn%3Aaws-cn%3Aiam%3A%3A444444444444%3Arole%2Fcastor run-42",
        "GetCallerIdentity ASIAROLE cn-northwest-1",
    });
}

test "credentials of one partition for an account in another one" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{first_identity});
    defer fixture.deinit();
    _ = try fixture.client.check_first("us-east-1");
    try testing.expectError(error.ConnectionFailed, fixture.client.check(china, "cn-north-1"));
    try fixture.expect_failure(.wrong_partition, null);
    try testing.expectEqual(null, fixture.client.failure().region);
    try testing.expectEqualStrings("arn:aws-cn:iam::444444444444:role/castor", fixture.client.failure().role.?);
    try fixture.expect_requests(&.{"GetCallerIdentity ASIAFIRST us-east-1"});
}

test "no request for an account goes out with the credentials of another one" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{first_identity});
    defer fixture.deinit();
    // A second try does not take the wrong account for a checked one.
    for ([_][]const u8{ "us-east-1", "us-east-1", "eu-central-1" }) |region| {
        try testing.expectError(error.ConnectionFailed, fixture.describe(no_role, region));
        try fixture.expect_failure(.wrong_account, null);
        const failure = fixture.client.failure();
        try testing.expectEqualStrings("arn:aws:sts::111111111111:assumed-role/ci/run-42", failure.identity.?);
        try testing.expectEqualStrings("production", failure.account_name.?);
        // The failure is the same in each region of the account.
        try testing.expectEqual(null, failure.region);
    }
    try fixture.expect_requests(&.{"GetCallerIdentity ASIAFIRST us-east-1"});
}

test "a region that gives another identity" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ role_identity, first_identity, first_identity });
    defer fixture.deinit();
    for (0..2) |_| {
        try testing.expectError(error.ConnectionFailed, fixture.describe(no_role, "eu-central-1"));
        try fixture.expect_failure(.wrong_account, null);
        try testing.expectEqualStrings("arn:aws:sts::111111111111:assumed-role/ci/run-42", fixture.client.failure().identity.?);
        // The home region has the right account.
        try testing.expectEqualStrings("eu-central-1", fixture.client.failure().region.?);
    }
    try fixture.expect_requests(&.{ "GetCallerIdentity ASIAFIRST us-east-1", "GetCallerIdentity ASIAFIRST eu-central-1", "GetCallerIdentity ASIAFIRST eu-central-1" });
}

test "a role that AWS refuses" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ first_identity, sts_error("AccessDenied", "not authorized") });
    defer fixture.deinit();
    try testing.expectError(error.ConnectionFailed, fixture.describe(production, "us-east-1"));
    try fixture.expect_failure(.role_refused, "AccessDenied: not authorized");
    try testing.expectEqualStrings("arn:aws:sts::111111111111:assumed-role/ci/run-42", fixture.client.failure().identity.?);
}

test "a region that refuses credentials which the home region accepts" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ role_identity, sts_error("InvalidClientTokenId", "The security token is invalid") });
    defer fixture.deinit();
    try testing.expectError(error.ConnectionFailed, fixture.describe(no_role, "ap-east-1"));
    try fixture.expect_failure(.region_refused, "InvalidClientTokenId: The security token is invalid");
    try testing.expectEqualStrings("InvalidClientTokenId: The security token is invalid", fixture.client.region_refusal().?);
    try testing.expectEqualStrings("ap-east-1", fixture.client.failure().region.?);
    try fixture.expect_requests(&.{ "GetCallerIdentity ASIAFIRST us-east-1", "GetCallerIdentity ASIAFIRST ap-east-1" });
}

test "credentials that the home region refuses" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{sts_error("InvalidClientTokenId", "The security token is invalid")});
    defer fixture.deinit();
    try testing.expectError(error.ConnectionFailed, fixture.describe(no_role, "ap-east-1"));
    try fixture.expect_failure(.credentials_refused, "InvalidClientTokenId: The security token is invalid");
    try testing.expectEqual(null, fixture.client.failure().account);
    try testing.expectEqual(null, fixture.client.region_refusal());
    try fixture.expect_requests(&.{"GetCallerIdentity ASIAFIRST us-east-1"});
}

fn write_file(folder: Io.Dir, name: []const u8, text: []const u8) !void {
    try folder.writeFile(testing.io, .{ .sub_path = name, .data = text });
}

test "castor signs no request with the token of an identity provider" {
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_file(temporary.dir, "token", "example-web-token\n");
    const path = try temporary.dir.realPathFileAlloc(testing.io, "token", testing.allocator);
    defer testing.allocator.free(path);
    const source: Source = .{ .web_identity = .{ .token_path = path, .role_arn = "arn:aws:iam::222222222222:role/ci" } };
    var fixture: Fixture = undefined;
    try fixture.init(source, &.{ role_credentials("AssumeRoleWithWebIdentity", "ASIAWEB"), role_identity, vpcs, sts_error("InvalidIdentityToken", "wrong token example-web-token") });
    defer fixture.deinit();
    try fixture.describe(no_role, "us-east-1");
    // A new token goes to AWS when the credentials are old.
    fixture.client.sessions.first.renew_at = 0;
    fixture.client.sessions.first.expires_at = 0;
    try testing.expectError(error.ConnectionFailed, fixture.describe(no_role, "us-east-1"));
    try fixture.expect_failure(.credentials_refused, "InvalidIdentityToken: a text that castor does not print, because it has a credential");
    try testing.expectEqualStrings("AWS_WEB_IDENTITY_TOKEN_FILE", fixture.client.failure().source.?);
    const exchange = "AssumeRoleWithWebIdentity arn%3Aaws%3Aiam%3A%3A222222222222%3Arole%2Fci run-42";
    try fixture.expect_requests(&.{ exchange, "GetCallerIdentity ASIAWEB us-east-1", "DescribeVpcs ASIAWEB us-east-1", exchange });
}

fn profile_text(comptime key: []const u8) []const u8 {
    return "[default]\naws_access_key_id = " ++ key ++ "\naws_secret_access_key = example-secret\naws_session_token = example-token\n";
}

test "castor checks the new credentials of a file before it uses them" {
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_file(temporary.dir, "credentials", profile_text("ASIAOLD"));
    const path = try temporary.dir.realPathFileAlloc(testing.io, "credentials", testing.allocator);
    defer testing.allocator.free(path);
    var fixture: Fixture = undefined;
    try fixture.init(.{ .profile = .{ .name = "default", .credentials_path = path, .config_path = null } }, &.{ role_identity, vpcs, first_identity });
    defer fixture.deinit();
    try fixture.describe(no_role, "us-east-1");
    try write_file(temporary.dir, "credentials", profile_text("ASIANEW"));
    try testing.expectError(error.ConnectionFailed, fixture.describe(no_role, "us-east-1"));
    try fixture.expect_failure(.wrong_account, null);
    try fixture.expect_requests(&.{ "GetCallerIdentity ASIAOLD us-east-1", "DescribeVpcs ASIAOLD us-east-1", "GetCallerIdentity ASIANEW us-east-1" });
}

test "a failure names the file that castor read" {
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_file(temporary.dir, "credentials", profile_text("ASIAOTHER"));
    try write_file(temporary.dir, "config", "[profile ci]\ncredential_process = /usr/bin/false\n");
    const credentials = try temporary.dir.realPathFileAlloc(testing.io, "credentials", testing.allocator);
    defer testing.allocator.free(credentials);
    const config = try temporary.dir.realPathFileAlloc(testing.io, "config", testing.allocator);
    defer testing.allocator.free(config);
    var fixture: Fixture = undefined;
    try fixture.init(.{ .profile = .{ .name = "ci", .credentials_path = credentials, .config_path = config } }, &.{});
    defer fixture.deinit();
    try testing.expectError(error.ConnectionFailed, fixture.client.check_first("us-east-1"));
    try fixture.expect_failure(.source_failed, null);
    try testing.expectEqualStrings("AWS_CONFIG_FILE", fixture.client.failure().source.?);
    try testing.expectEqualStrings(config, fixture.client.failure().source_file.?);
    try testing.expectEqualStrings("ci", fixture.client.failure().profile.?);
}

test "castor does not print a message of the service that has a credential" {
    const hidden = "a text that castor does not print, because it has a credential";
    inline for (.{ "the clock is wrong", "x-amz-security-token:example-token", "key example-secret", "Credential=ASIAFIRST/20260101", "example%2Dtoken" }, 0..) |text, index| {
        var fixture: Fixture = undefined;
        try fixture.init(first, &.{ role_identity, ec2_error(text) });
        defer fixture.deinit();
        try testing.expectError(error.ServiceError, fixture.describe(no_role, "us-east-1"));
        try testing.expectEqualStrings(if (index == 0) text else hidden, fixture.client.service_error.message);
    }
}

test "an identity that has a credential is not one of AWS" {
    const long: Source = .{ .environment = .{ .access_key_id = "ASIAFIRST", .secret_access_key = "example-secret", .session_token = "example-session-token" } };
    var fixture: Fixture = undefined;
    try fixture.init(long, &.{identity("222222222222", "user/example-session-token")});
    defer fixture.deinit();
    try testing.expectError(error.ConnectionFailed, fixture.client.check_first("us-east-1"));
    try fixture.expect_failure(.other_answer, null);
}

test "an emulator can take the account ID or a common word as a credential" {
    const source: Source = .{ .environment = .{ .access_key_id = "222222222222", .secret_access_key = "test", .session_token = "test" } };
    var fixture: Fixture = undefined;
    try fixture.init(source, &.{identity("222222222222", "assumed-role/test-role/test")});
    defer fixture.deinit();
    try testing.expectEqualStrings("arn:aws:sts::222222222222:assumed-role/test-role/test", (try fixture.client.check_first("us-east-1")).arn);
}

test "castor does not use expired credentials after a slow program that fails" {
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_file(temporary.dir, "program", "echo '{\"Version\":1,\"AccessKeyId\":\"ASIAFIRST\",\"SecretAccessKey\":\"example-secret\",\"SessionToken\":\"example-token\",\"Expiration\":\"2999-12-31T00:00:00Z\"}'");
    const program = try temporary.dir.realPathFileAlloc(testing.io, "program", testing.allocator);
    defer testing.allocator.free(program);
    const text = try std.fmt.allocPrint(testing.allocator, "[default]\ncredential_process = /bin/sh \"{s}\"\n", .{program});
    defer testing.allocator.free(text);
    try write_file(temporary.dir, "config", text);
    const config = try temporary.dir.realPathFileAlloc(testing.io, "config", testing.allocator);
    defer testing.allocator.free(config);
    var fixture: Fixture = undefined;
    try fixture.init(.{ .profile = .{ .name = "default", .credentials_path = null, .config_path = config } }, &.{ role_identity, vpcs, vpcs });
    defer fixture.deinit();
    try fixture.describe(no_role, "us-east-1");
    // The program fails, and the old credentials are still right.
    const held = &fixture.client.sessions.first;
    try write_file(temporary.dir, "program", "exit 1");
    held.renew_at = 0;
    try fixture.describe(no_role, "us-east-1");
    // They expire while the program runs.
    try write_file(temporary.dir, "program", "sleep 2; exit 1");
    held.renew_at = 0;
    held.expires_at = std.Io.Clock.real.now(testing.io).toSeconds() + 1;
    try testing.expectError(error.ConnectionFailed, fixture.describe(no_role, "us-east-1"));
    try fixture.expect_failure(.source_failed, null);
    try fixture.expect_requests(&.{ "GetCallerIdentity ASIAFIRST us-east-1", "DescribeVpcs ASIAFIRST us-east-1", "DescribeVpcs ASIAFIRST us-east-1" });
}

test "castor refuses a compressed answer" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ role_identity, .{ .content_encoding = "gzip", .body = "\x1f\x8bgarbage" } });
    defer fixture.deinit();
    try testing.expectError(error.CompressedAnswer, fixture.describe(no_role, "us-east-1"));
}

test "an answer of another program is no identity" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{.{ .body = "<html>hello</html>" }});
    defer fixture.deinit();
    try testing.expectError(error.ConnectionFailed, fixture.describe(no_role, "us-east-1"));
    try fixture.expect_failure(.other_answer, null);
}

test "a region that cannot answer gets each attempt, and the failure says so" {
    const unavailable: Answer = .{ .status = .service_unavailable, .body = "<Response><Errors><Error><Code>Unavailable</Code><Message>try later</Message></Error></Errors><RequestID>r</RequestID></Response>" };
    var fixture: Fixture = undefined;
    try fixture.init(first, &(.{ role_identity, vpcs } ++ @as([5]Answer, @splat(unavailable))));
    defer fixture.deinit();
    try fixture.describe(no_role, "us-east-1");
    try testing.expectError(error.ConnectionFailed, fixture.describe(no_role, "us-east-1"));
    try fixture.expect_failure(.service_unavailable, "Unavailable: try later");
    const failure = fixture.client.failure();
    try testing.expectEqualStrings("DescribeVpcs", failure.operation.?);
    try testing.expectEqual(5, failure.attempts.?);
    // The identity counts too, and five attempts are one request.
    try testing.expectEqual(3, fixture.client.usage().requests);
}

test "a request on a connection that the server closed goes out on a new one" {
    var fixture: Fixture = undefined;
    try fixture.init(first, &.{ .{ .body = role_identity.body, .breaks_promise = true }, vpcs });
    defer fixture.deinit();
    _ = try fixture.client.check(no_role, "us-east-1");
    // Such a long request needs several writes, and the last one fails.
    const ids: [200][]const u8 = @splat("vpc-0123456789abcdef0" ++ "0" ** 79);
    _ = try fixture.client.call(no_role, "us-east-1", aws.ec2.DescribeVpcs{ .filters = &.{.{ .name = "vpc-id", .values = &ids }} }, &fixture.memory);
    try fixture.expect_requests(&.{ "GetCallerIdentity ASIAFIRST us-east-1", "DescribeVpcs ASIAFIRST us-east-1" });
}
