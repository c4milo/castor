//! Says when a program can send a request, so that it stays under the limits of a provider.
//!
//! A provider gives each account a bucket of tokens for an operation. Each request takes one token, and the bucket gets new
//! ones at a fixed rate. When it is empty, the provider refuses the request. The limiter counts the tokens in the same way.
//!
//! It has no clock and never waits. The caller gives the time, and waits as long as the answer says. Callers that work at the
//! same time can share one limiter when they hold a lock during each call. Each one then gets a time of its own.
const std = @import("std");
const limits = @import("limits.zig");

const Allocator = std.mem.Allocator;

/// How many requests a bucket lets through.
pub const Rate = struct {
    /// The requests that can go at once when the bucket is full.
    capacity: u32,
    /// The tokens that the bucket gets in 1000 seconds, because some limits are less than one request in a second.
    tokens_per_1000_seconds: u32,

    /// Other tools use the same limit of the account, so castor leaves half of it to them.
    pub fn half(rate: Rate) Rate {
        return .{ .capacity = @max(1, rate.capacity / 2), .tokens_per_1000_seconds = @max(1, rate.tokens_per_1000_seconds / 2) };
    }
};

/// A bucket counts in parts of a token. A rate in tokens per 1000 seconds is the same number of these parts per millisecond.
const parts_per_token: i64 = 1_000_000;

pub const Bucket = struct {
    /// Tells it apart from the other buckets.
    id: u64,
    /// The name of the operation. It stays valid as long as the limiter.
    operation: []const u8,
    rate: Rate,
    /// The rate now. It is lower than `rate` after the provider refused a request.
    current_rate: i64,
    /// Less than zero when requests wait for tokens that the bucket does not have yet.
    token_parts: i64,
    updated_ms: u64,
    /// The requests of the caller. Another attempt of the same request does not count.
    requests: u64 = 0,

    /// Takes a token, and returns the milliseconds to wait before the request can go.
    pub fn reserve(bucket: *Bucket, now_ms: u64) u64 {
        bucket.refill(now_ms);
        bucket.token_parts -= parts_per_token;
        if (bucket.token_parts >= 0) return 0;
        return @intCast(@divFloor(-bucket.token_parts + bucket.current_rate - 1, bucket.current_rate));
    }

    /// The provider refused a request, so the real bucket has no tokens. Something else can use it too, so castor slows down.
    pub fn slow_down(bucket: *Bucket, now_ms: u64) void {
        bucket.refill(now_ms);
        bucket.token_parts = @min(bucket.token_parts, 0);
        bucket.current_rate = @max(bucket.current_rate >> 1, bucket.full_rate() >> 4, 1);
    }

    /// The provider took a request. After ten of them, a bucket has the half of its rate back that it lost.
    pub fn speed_up(bucket: *Bucket) void {
        bucket.current_rate = @min(bucket.current_rate + @divFloor(bucket.full_rate(), 20) + 1, bucket.full_rate());
    }

    /// The least time for all its requests, when the bucket was full before the first one.
    pub fn duration_ms(bucket: *const Bucket) u64 {
        const waiting = bucket.requests -| bucket.rate.capacity;
        return std.math.divCeil(u64, waiting * @as(u64, @intCast(parts_per_token)), bucket.rate.tokens_per_1000_seconds) catch unreachable;
    }

    fn full_rate(bucket: *const Bucket) i64 {
        return bucket.rate.tokens_per_1000_seconds;
    }

    fn refill(bucket: *Bucket, now_ms: u64) void {
        const elapsed: i64 = @intCast(@min(now_ms -| bucket.updated_ms, std.math.maxInt(u32)));
        bucket.updated_ms = @max(bucket.updated_ms, now_ms);
        bucket.token_parts = @min(bucket.token_parts + elapsed * bucket.current_rate, bucket.rate.capacity * parts_per_token);
    }
};

pub const RequestLimiter = struct {
    /// Has its full capacity from `init`, so a bucket never moves.
    buckets: std.ArrayList(Bucket),

    pub fn init(gpa: Allocator) Allocator.Error!RequestLimiter {
        return .{ .buckets = try .initCapacity(gpa, limits.request_buckets_max) };
    }

    pub fn deinit(limiter: *RequestLimiter, gpa: Allocator) void {
        limiter.buckets.deinit(gpa);
        limiter.* = undefined;
    }

    /// The bucket of an operation. `place` is where the provider counts, such as the account and the region.
    pub fn bucket_of(limiter: *RequestLimiter, place: []const []const u8, operation: []const u8, rate: Rate, now_ms: u64) error{TooManyBuckets}!*Bucket {
        std.debug.assert(rate.capacity > 0 and rate.tokens_per_1000_seconds > 0);
        const id = id_of(place, operation);
        for (limiter.buckets.items) |*bucket| {
            if (bucket.id == id) return bucket;
        }
        const bucket = limiter.buckets.addOneBounded() catch return error.TooManyBuckets;
        bucket.* = .{ .id = id, .operation = operation, .rate = rate, .current_rate = rate.tokens_per_1000_seconds, .token_parts = rate.capacity * parts_per_token, .updated_ms = now_ms };
        return bucket;
    }

    pub const Usage = struct {
        requests: u64 = 0,
        /// The least time that the requests of the slowest operation need, in a run that starts with full buckets. The other buckets
        /// fill in that time too. It comes from the limits and not from a clock, so it is the same for the same requests.
        duration_ms: u64 = 0,
        /// The operation that needs that time, or null when no request has to wait.
        slowest_operation: ?[]const u8 = null,

        /// The time in whole seconds.
        pub fn seconds(total: Usage) u64 {
            return std.math.divCeil(u64, total.duration_ms, 1_000) catch unreachable;
        }
    };

    pub fn usage(limiter: *const RequestLimiter) Usage {
        var total: Usage = .{};
        for (limiter.buckets.items) |*bucket| {
            const duration_ms = bucket.duration_ms();
            total.requests += bucket.requests;
            if (duration_ms <= total.duration_ms) continue;
            total.duration_ms = duration_ms;
            total.slowest_operation = bucket.operation;
        }
        return total;
    }
};

/// Two buckets with the same ID would share their tokens. castor would then only be slower.
fn id_of(place: []const []const u8, operation: []const u8) u64 {
    var hash: std.hash.Wyhash = .init(0);
    for (place) |part| {
        hash.update(part);
        hash.update("\x00");
    }
    hash.update(operation);
    return hash.final();
}

const testing = std.testing;
/// Half of what EC2 lets through for most requests that read.
const read_rate: Rate = .{ .capacity = 50, .tokens_per_1000_seconds = 10_000 };

test "a full bucket lets its capacity through at once, and then one request each 100 ms" {
    var limiter: RequestLimiter = try .init(testing.allocator);
    defer limiter.deinit(testing.allocator);
    const bucket = try limiter.bucket_of(&.{ "111122223333", "us-east-1" }, "DescribeInstanceAttribute", read_rate, 0);
    for (0..50) |_| try testing.expectEqual(0, bucket.reserve(0));
    // Callers at the same time get different times.
    for ([_]u64{ 100, 200, 300 }) |wait| try testing.expectEqual(wait, bucket.reserve(0));
    // At 300 ms, the bucket has paid its debt and is empty.
    try testing.expectEqual(100, bucket.reserve(300));
    // After a long time, it has no more than its capacity.
    for (0..50) |_| try testing.expectEqual(0, bucket.reserve(1_000_000));
    try testing.expectEqual(100, bucket.reserve(1_000_000));
}

test "a clock that goes back gives no tokens" {
    var limiter: RequestLimiter = try .init(testing.allocator);
    defer limiter.deinit(testing.allocator);
    const bucket = try limiter.bucket_of(&.{}, "Read", .{ .capacity = 1, .tokens_per_1000_seconds = 1_000 }, 5_000);
    try testing.expectEqual(0, bucket.reserve(5_000));
    try testing.expectEqual(1_000, bucket.reserve(4_000));
    try testing.expectEqual(1_000, bucket.reserve(6_000));
}

test "each account, region and operation has its own bucket" {
    var limiter: RequestLimiter = try .init(testing.allocator);
    defer limiter.deinit(testing.allocator);
    const rate: Rate = .{ .capacity = 1, .tokens_per_1000_seconds = 1_000 };
    const first = try limiter.bucket_of(&.{ "1", "us-east-1" }, "DescribeVpcs", rate, 0);
    try testing.expectEqual(0, first.reserve(0));
    try testing.expectEqual(first, try limiter.bucket_of(&.{ "1", "us-east-1" }, "DescribeVpcs", rate, 0));
    const others = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "2", "us-east-1" }, "DescribeVpcs" },
        .{ &.{ "1", "eu-west-1" }, "DescribeVpcs" },
        .{ &.{ "1", "us-east-1" }, "DescribeSubnets" },
        .{ &.{ "1u", "s-east-1" }, "DescribeVpcs" },
    };
    for (others) |other| try testing.expectEqual(0, (try limiter.bucket_of(other[0], other[1], rate, 0)).reserve(0));
    try testing.expectEqual(1_000, first.reserve(0));
}

test "a refused request slows its operation down, and requests that go through bring the rate back" {
    var limiter: RequestLimiter = try .init(testing.allocator);
    defer limiter.deinit(testing.allocator);
    const bucket = try limiter.bucket_of(&.{}, "Read", read_rate, 0);
    try testing.expectEqual(0, bucket.reserve(0));
    bucket.slow_down(0);
    try testing.expectEqual(200, bucket.reserve(0));
    for (0..10) |_| bucket.slow_down(0);
    // It never stops completely.
    try testing.expectEqual(@divFloor(10_000, 16), bucket.current_rate);
    for (0..20) |_| bucket.speed_up();
    try testing.expectEqual(10_000, bucket.current_rate);
}

test "half of a limit is never zero" {
    try testing.expectEqual(Rate{ .capacity = 2, .tokens_per_1000_seconds = 150 }, (Rate{ .capacity = 4, .tokens_per_1000_seconds = 300 }).half());
    try testing.expectEqual(Rate{ .capacity = 1, .tokens_per_1000_seconds = 1 }, (Rate{ .capacity = 1, .tokens_per_1000_seconds = 1 }).half());
}

test "the time of a run comes from the limits" {
    var limiter: RequestLimiter = try .init(testing.allocator);
    defer limiter.deinit(testing.allocator);
    (try limiter.bucket_of(&.{}, "DescribeVpcs", read_rate, 0)).requests = 13;
    try testing.expectEqual(RequestLimiter.Usage{ .requests = 13, .duration_ms = 0, .slowest_operation = null }, limiter.usage());
    (try limiter.bucket_of(&.{}, "DescribeVpcAttribute", read_rate, 0)).requests = 60;
    (try limiter.bucket_of(&.{}, "DescribeInstanceAttribute", read_rate, 0)).requests = 200;
    const usage = limiter.usage();
    try testing.expectEqual(273, usage.requests);
    try testing.expectEqual(15_000, usage.duration_ms);
    try testing.expectEqualStrings("DescribeInstanceAttribute", usage.slowest_operation.?);
}

test "more buckets than the limit are an error" {
    var limiter: RequestLimiter = try .init(testing.allocator);
    defer limiter.deinit(testing.allocator);
    limiter.buckets.items.len = limits.request_buckets_max;
    @memset(limiter.buckets.items, .{ .id = 0, .operation = "", .rate = read_rate, .current_rate = 1, .token_parts = 0, .updated_ms = 0 });
    try testing.expectError(error.TooManyBuckets, limiter.bucket_of(&.{}, "Read", read_rate, 0));
}
