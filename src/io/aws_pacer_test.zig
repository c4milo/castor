//! Tests the pacing and the retries with a clock that moves only when castor sleeps, so no test waits.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const Pacer = @import("aws_pacer.zig").Pacer;

const Answer = aws.Answer(Read);
const Io = std.Io;
const Read = aws.ec2.DescribeInstanceAttribute;
const Vpcs = aws.ec2.DescribeVpcs;
const testing = std.testing;

const attempts_max = castor.limits.request_attempts_max;
const virginia: @import("aws_pacer.zig").Place = .{ .account_id = "111122223333", .region = "us-east-1" };

/// The clock of the test that runs now.
threadlocal var clock_ns: i96 = 0;
threadlocal var is_canceled = false;

fn now(_: ?*anyopaque, _: Io.Clock) Io.Timestamp {
    return .{ .nanoseconds = clock_ns };
}

fn sleep(_: ?*anyopaque, timeout: Io.Timeout) Io.Cancelable!void {
    if (is_canceled) return error.Canceled;
    clock_ns += timeout.duration.raw.nanoseconds;
}

/// A provider that gives the same results in each run.
const Provider = struct {
    results: []const anyerror!Answer,
    sent: usize = 0,

    /// After the last result, it gives that one again.
    fn send(provider: *Provider) anyerror!Answer {
        defer provider.sent += 1;
        return provider.results[@min(provider.sent, provider.results.len - 1)];
    }
};

/// It must not move after `init`.
const Fixture = struct {
    pacer: Pacer,
    vtable: Io.VTable,
    notices: Io.Writer.Allocating,

    fn init(fixture: *Fixture) !void {
        clock_ns = 0;
        is_canceled = false;
        fixture.vtable = testing.io.vtable.*;
        fixture.vtable.now = now;
        fixture.vtable.sleep = sleep;
        fixture.notices = .init(testing.allocator);
        fixture.pacer = try .init(testing.allocator, .{ .userdata = testing.io.userdata, .vtable = &fixture.vtable });
        fixture.pacer.notice_writer = &fixture.notices.writer;
    }

    fn deinit(fixture: *Fixture) void {
        fixture.pacer.deinit(testing.allocator);
        fixture.notices.deinit();
    }

    fn send(fixture: *Fixture, provider: *Provider) anyerror!Answer {
        return fixture.pacer.send(virginia, Read, Provider.send, .{provider});
    }
};

fn list_vpcs() anyerror!aws.Answer(Vpcs) {
    return .{ .output = undefined };
}

const success: Answer = .{ .output = undefined };
const throttled: Answer = .{ .service_error = .{ .status = 503, .code = "RequestLimitExceeded" } };
const unavailable: Answer = .{ .service_error = .{ .status = 503, .code = "Unavailable" } };
const no_permission: Answer = .{ .service_error = .{ .status = 403, .code = "UnauthorizedOperation" } };

fn elapsed_ms() i96 {
    return @divFloor(clock_ns, std.time.ns_per_ms);
}

test "castor sends half of the capacity at once, and then half of the rate" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var provider: Provider = .{ .results = &.{success} };
    for (0..50) |_| _ = try fixture.send(&provider);
    try testing.expectEqual(0, elapsed_ms());
    for (0..30) |_| _ = try fixture.send(&provider);
    try testing.expectEqual(3_000, elapsed_ms());
    // Another operation, region or account has tokens of its own.
    _ = try fixture.pacer.send(virginia, Vpcs, list_vpcs, .{});
    _ = try fixture.pacer.send(.{ .account_id = virginia.account_id, .region = "eu-west-1" }, Read, Provider.send, .{&provider});
    _ = try fixture.pacer.send(.{ .account_id = "444455556666", .region = virginia.region }, Read, Provider.send, .{&provider});
    try testing.expectEqual(3_000, elapsed_ms());
    const usage = fixture.pacer.usage();
    try testing.expectEqual(83, usage.requests);
    try testing.expectEqual(3_000, usage.duration_ms);
    try testing.expectEqualStrings("DescribeInstanceAttribute", usage.slowest_operation.?);
}

test "a request that AWS throttles goes out again, and counts once" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var provider: Provider = .{ .results = &.{ throttled, throttled, success } };
    try testing.expect(try fixture.send(&provider) == .output);
    try testing.expectEqual(3, provider.sent);
    try testing.expectEqual(3, fixture.pacer.last_request.attempts);
    try testing.expectEqual(1, fixture.pacer.usage().requests);
    // The bucket is empty after a refusal, so each attempt waits for a token, also when the random wait is zero.
    try testing.expect(elapsed_ms() >= 400);
}

test "castor gives up after the last attempt" {
    for ([_]anyerror!Answer{ throttled, unavailable, error.ConnectionClosed, error.Timeout }) |result| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        var provider: Provider = .{ .results = &.{result} };
        try testing.expectEqualDeep(result, fixture.send(&provider));
        try testing.expectEqual(attempts_max, provider.sent);
        try testing.expectEqualStrings("DescribeInstanceAttribute", fixture.pacer.last_request.operation);
    }
}

test "castor does not repeat a request after a failure that stays" {
    for ([_]anyerror!Answer{ no_permission, error.NotConnected, error.InvalidAnswer, error.Canceled }) |result| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        var provider: Provider = .{ .results = &.{result} };
        try testing.expectEqualDeep(result, fixture.send(&provider));
        try testing.expectEqual(1, provider.sent);
        try testing.expectEqual(0, elapsed_ms());
    }
}

test "a create without a token goes out again only after a throttled attempt" {
    const Create = aws.ec2.CreateVpc;
    const Vpc = struct {
        sent: usize = 0,
        first: anyerror!aws.Answer(Create),

        fn send(provider: *@This()) anyerror!aws.Answer(Create) {
            defer provider.sent += 1;
            return if (provider.sent == 0) provider.first else .{ .output = undefined };
        }
    };
    const cases = [_]struct { anyerror!aws.Answer(Create), usize }{
        .{ .{ .service_error = throttled.service_error }, 2 },
        .{ .{ .service_error = unavailable.service_error }, 1 },
        .{ error.ConnectionClosed, 1 },
        .{ error.Timeout, 1 },
    };
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        var provider: Vpc = .{ .first = case[0] };
        _ = fixture.pacer.send(virginia, Create, Vpc.send, .{&provider}) catch {};
        try testing.expectEqual(case[1], provider.sent);
    }
}

test "a person can stop castor while it waits" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    is_canceled = true;
    var provider: Provider = .{ .results = &.{throttled} };
    // A random wait can be zero, and then castor does not sleep.
    try testing.expectError(error.Canceled, fixture.send(&provider));
    try testing.expect(provider.sent < attempts_max);
}

test "castor says that it waits after 2 seconds, and then each 5 seconds" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var provider: Provider = .{ .results = &.{success} };
    for (0..70) |_| _ = try fixture.send(&provider);
    try testing.expectEqualStrings("", fixture.notices.written());
    for (0..60) |_| _ = try fixture.send(&provider);
    try testing.expectEqualStrings(
        \\castor: waiting for the limit of DescribeInstanceAttribute in us-east-1. 70 requests sent
        \\castor: waiting for the limit of DescribeInstanceAttribute in us-east-1. 121 requests sent
        \\
    , fixture.notices.written());
}

test "a request without a region, and without a limit" {
    const Operation = aws.sts.AssumeRoleWithWebIdentity;
    const Service = struct {
        fn refuse() anyerror!aws.Answer(Operation) {
            return .{ .service_error = .{ .status = 429 } };
        }
    };
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    for (0..60) |_| _ = try fixture.pacer.send(.{}, Operation, Service.refuse, .{});
    try testing.expect(std.mem.startsWith(u8, fixture.notices.written(), "castor: AWS refused AssumeRoleWithWebIdentity. Attempt "));
    try testing.expectEqual(60, fixture.pacer.usage().requests);
}

test "each operation that reads has room for a bucket in each region" {
    @setEvalBranchQuota(100_000);
    var reads: usize = 0;
    inline for (@typeInfo(aws.ec2).@"struct".decls) |declaration| {
        inline for (.{ "Describe", "Get", "Search" }) |verb| reads += @intFromBool(comptime std.mem.startsWith(u8, declaration.name, verb));
    }
    try testing.expect(reads > 0);
    try testing.expect(reads * castor.limits.regions_max <= castor.limits.request_buckets_max);
}
