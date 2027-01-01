//! Sends each request at a time that the limits of AWS allow, and sends it again after a failure that can pass. The numbers
//! come from `castor.request_limiter` and `castor.request_retry`, and this file has the clock and the waits.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");

const Allocator = std.mem.Allocator;
const Cause = castor.request_retry.Cause;
const Bucket = castor.request_limiter.Bucket;
const Io = std.Io;
const Rate = castor.request_limiter.Rate;
const RequestLimiter = castor.request_limiter.RequestLimiter;

/// Where AWS counts the requests of an operation.
pub const Place = struct {
    /// Empty for a request to STS, which castor does not pace. castor sends only a few of them, and STS allows many.
    account_id: []const u8 = "",
    region: []const u8,
};

/// The waits for a limit before castor says so for the first time.
const first_notice_ms = 2_000;
/// The waits for a limit between two lines about it.
const next_notice_ms = 5_000;

pub const Pacer = struct {
    io: Io,
    limiter: RequestLimiter,
    /// The requests to STS, which have no bucket.
    unpaced_requests: u64 = 0,
    /// Gets a line when castor waits for a long time. Null when nobody reads it.
    notice: ?*Io.Writer = null,
    /// How long castor waited for limits in the whole run.
    limit_wait_ms: u64 = 0,
    next_notice_at_ms: u64 = first_notice_ms,
    /// The last request.
    last: struct { operation: []const u8 = "", attempts: usize = 0 } = .{},

    pub fn init(gpa: Allocator, io: Io) Allocator.Error!Pacer {
        return .{ .io = io, .limiter = try .init(gpa) };
    }

    pub fn deinit(pacer: *Pacer, gpa: Allocator) void {
        pacer.limiter.deinit(gpa);
        pacer.* = undefined;
    }

    /// Calls `attempt.send()` until it gives an answer or an error that stays, or until no attempt is left. Returns what the last
    /// one gave.
    pub fn send(pacer: *Pacer, place: Place, comptime Operation: type, attempt: anytype) anyerror!aws.Answer(Operation) {
        pacer.last = .{ .operation = Operation.action };
        const bucket = try pacer.bucket_of(place, Operation);
        while (true) {
            if (bucket) |one| try pacer.wait_for_limit(place, one.reserve(pacer.now_ms()));
            const result: anyerror!aws.Answer(Operation) = attempt.send();
            const cause = cause_of(Operation, result);
            pacer.record(bucket, cause);
            if (!try pacer.wait_to_repeat(place, cause orelse return result)) return result;
        }
    }

    /// Counts an attempt. `cause` is null when its result stays.
    fn record(pacer: *Pacer, bucket: ?*Bucket, cause: ?Cause) void {
        pacer.last.attempts += 1;
        const is_first = pacer.last.attempts == 1;
        const paced = bucket orelse {
            pacer.unpaced_requests += @intFromBool(is_first);
            return;
        };
        paced.requests += @intFromBool(is_first);
        if (cause == null) paced.speed_up();
        if (cause == .throttling) paced.slow_down(pacer.now_ms());
    }

    /// Waits before the next attempt. Returns false when no attempt is left.
    fn wait_to_repeat(pacer: *Pacer, place: Place, cause: Cause) Io.Cancelable!bool {
        const random: std.Random.IoSource = .{ .io = pacer.io };
        const wait_ms = castor.request_retry.wait_ms(cause, pacer.last.attempts, random.interface().int(u64)) orelse return false;
        switch (cause) {
            .throttling => try pacer.wait_for_limit(place, wait_ms),
            .transient => try pacer.wait(wait_ms),
        }
        return true;
    }

    /// The requests of the run, and the least time that their limits allow.
    pub fn usage(pacer: *const Pacer) RequestLimiter.Usage {
        var total = pacer.limiter.usage();
        total.requests += pacer.unpaced_requests;
        return total;
    }

    /// Only EC2 has a bucket.
    fn bucket_of(pacer: *Pacer, place: Place, comptime Operation: type) !?*Bucket {
        if (comptime Operation.service != aws.ec2.service) return null;
        const rate = comptime aws.ec2.request_rate_of(Operation);
        const half = comptime (Rate{ .capacity = rate.capacity, .tokens_per_1000_seconds = rate.tokens_per_second * 1_000 }).half();
        return try pacer.limiter.bucket_of(&.{ place.account_id, place.region }, Operation.action, half, pacer.now_ms());
    }

    fn now_ms(pacer: *const Pacer) u64 {
        return @intCast(Io.Clock.awake.now(pacer.io).toMilliseconds());
    }

    fn wait(pacer: *const Pacer, duration_ms: u64) Io.Cancelable!void {
        if (duration_ms > 0) try pacer.io.sleep(.fromMilliseconds(@intCast(duration_ms)), .awake);
    }

    fn wait_for_limit(pacer: *Pacer, place: Place, duration_ms: u64) Io.Cancelable!void {
        pacer.limit_wait_ms += duration_ms;
        if (pacer.limit_wait_ms > pacer.next_notice_at_ms) {
            pacer.next_notice_at_ms = pacer.limit_wait_ms + next_notice_ms;
            // The requests matter more than a line about them.
            if (pacer.notice) |writer| pacer.write_notice(writer, place) catch {};
        }
        try pacer.wait(duration_ms);
    }

    fn write_notice(pacer: *const Pacer, writer: *Io.Writer, place: Place) Io.Writer.Error!void {
        const requests = pacer.usage().requests;
        try writer.print("castor: waiting for the limit of {s} in {s}. {d} {s} sent\n", .{ pacer.last.operation, place.region, requests, if (requests == 1) "request" else "requests" });
        try writer.flush();
    }
};

/// Why another attempt can work, or null when the result stays.
fn cause_of(comptime Operation: type, result: anyerror!aws.Answer(Operation)) ?Cause {
    const answer = result catch |err| return if (can_pass(err)) .transient else null;
    return switch (answer) {
        .output => null,
        .service_error => |service_error| switch (service_error.kind()) {
            .throttling => .throttling,
            .transient => .transient,
            .non_retryable => null,
        },
    };
}

/// A refused connection stays, because nothing listens there. So does an answer that castor cannot read.
fn can_pass(err: anyerror) bool {
    return switch (err) {
        error.ConnectionResetByPeer,
        error.HostUnreachable,
        error.NetworkUnreachable,
        error.NetworkDown,
        error.Timeout,
        error.HttpConnectionClosing,
        error.ReadFailed,
        error.WriteFailed,
        => true,
        else => false,
    };
}

test {
    _ = @import("aws_pacer_test.zig");
}
