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
    /// Null for a request that no credentials sign, because its region does not matter.
    region: ?[]const u8 = null,
};

/// How long all the waits for limits are together before the first line about them.
const first_notice_ms = 2_000;
/// How much longer they are before each next line.
const next_notice_ms = 5_000;

pub const Pacer = struct {
    io: Io,
    limiter: RequestLimiter,
    /// The requests to STS, which have no bucket.
    unpaced_requests: u64 = 0,
    /// Gets a line when castor waits for a long time. Null when nobody reads it.
    notice_writer: ?*Io.Writer = null,
    /// The create that the next calls send, if castor must write it into its state before each attempt.
    next_create: ?castor.open_creates.NextCreate = null,
    /// How long castor waited for limits in the whole run.
    limit_wait_ms: u64 = 0,
    next_notice_at_ms: u64 = first_notice_ms,
    last_request: struct {
        operation: []const u8 = "",
        attempts: usize = 0,
        /// Whether AWS can have done the work of an attempt before the last one.
        can_have_worked: bool = false,
    } = .{},

    pub fn init(gpa: Allocator, io: Io) Allocator.Error!Pacer {
        return .{ .io = io, .limiter = try .init(gpa) };
    }

    pub fn deinit(pacer: *Pacer, gpa: Allocator) void {
        pacer.limiter.deinit(gpa);
        pacer.* = undefined;
    }

    /// Calls `send_request` with `arguments` until it succeeds, fails with an error that castor does not retry, or reaches the limit
    /// of attempts. Returns the last result.
    pub fn send(pacer: *Pacer, place: Place, comptime Operation: type, comptime send_request: anytype, arguments: anytype) anyerror!aws.Answer(Operation) {
        pacer.last_request = .{ .operation = Operation.action };
        const bucket = try pacer.bucket_of(place, Operation);
        var last: ?anyerror!aws.Answer(Operation) = null;
        while (true) {
            if (bucket) |one| try pacer.wait_for_limit(.pace, place, one.reserve(pacer.now_ms()));
            // The last result says whether AWS can have done the work of an earlier attempt.
            pacer.write_state(Operation) catch |err| return last orelse err;
            const result: anyerror!aws.Answer(Operation) = @call(.auto, send_request, arguments);
            last = result;
            const cause = cause_of(Operation, result);
            pacer.record(bucket, cause);
            if (!try pacer.wait_to_repeat(place, cause orelse return result)) return result;
        }
    }

    /// A request for credentials can come before the create, and it makes nothing that stays.
    fn write_state(pacer: *const Pacer, comptime Operation: type) error{StateNotWritten}!void {
        if (Operation.service == aws.sts.service) return;
        if (pacer.next_create) |create| try create.write();
    }

    /// Counts an attempt. `cause` is null when its result stays.
    fn record(pacer: *Pacer, bucket: ?*Bucket, cause: ?Cause) void {
        pacer.last_request.attempts += 1;
        const is_first = pacer.last_request.attempts == 1;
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
        const wait_ms = castor.request_retry.wait_ms(cause, pacer.last_request.attempts, random.interface().int(u64)) orelse return false;
        switch (cause) {
            .throttling => try pacer.wait_for_limit(.refusal, place, wait_ms),
            .transient => {
                pacer.last_request.can_have_worked = true;
                try pacer.wait(wait_ms);
            },
        }
        return true;
    }

    /// The requests of the run, and the least time that their limits allow.
    pub fn usage(pacer: *const Pacer) RequestLimiter.Usage {
        var total = pacer.limiter.usage();
        total.requests += pacer.unpaced_requests;
        return total;
    }

    fn bucket_of(pacer: *Pacer, place: Place, comptime Operation: type) !?*Bucket {
        if (comptime Operation.service == aws.sts.service) return null;
        const rate = comptime service_of(Operation).request_rate_of(Operation);
        const half = comptime (Rate{ .capacity = rate.capacity, .tokens_per_1000_seconds = rate.tokens_per_second * 1_000 }).half();
        return try pacer.limiter.bucket_of(&.{ place.account_id, place.region.? }, Operation.action, half, pacer.now_ms());
    }

    fn now_ms(pacer: *const Pacer) u64 {
        return @intCast(Io.Clock.awake.now(pacer.io).toMilliseconds());
    }

    fn wait(pacer: *const Pacer, duration_ms: u64) Io.Cancelable!void {
        if (duration_ms > 0) try pacer.io.sleep(.fromMilliseconds(@intCast(duration_ms)), .awake);
    }

    /// Why castor waits for a limit: it keeps its own pace, or AWS refused the last attempt.
    const LimitWait = enum { pace, refusal };

    fn wait_for_limit(pacer: *Pacer, cause: LimitWait, place: Place, duration_ms: u64) Io.Cancelable!void {
        pacer.limit_wait_ms += duration_ms;
        if (pacer.limit_wait_ms > pacer.next_notice_at_ms) {
            pacer.next_notice_at_ms = pacer.limit_wait_ms + next_notice_ms;
            // The requests matter more than a line about them.
            if (pacer.notice_writer) |writer| pacer.write_notice(writer, cause, place, duration_ms) catch {};
        }
        try pacer.wait(duration_ms);
    }

    fn write_notice(pacer: *const Pacer, writer: *Io.Writer, cause: LimitWait, place: Place, duration_ms: u64) Io.Writer.Error!void {
        try writer.print("castor: {s} {s}", .{ switch (cause) {
            .pace => "waiting for the limit of",
            .refusal => "AWS refused",
        }, pacer.last_request.operation });
        if (place.region) |region| try writer.print(" in {s}", .{region});
        switch (cause) {
            .pace => {
                const requests = pacer.usage().requests;
                try writer.print(". {d} {s} sent\n", .{ requests, if (requests == 1) "request" else "requests" });
            },
            .refusal => {
                const seconds = @max(1, std.math.divCeil(u64, duration_ms, std.time.ms_per_s) catch unreachable);
                try writer.print(". Attempt {d} of {d} in {d} {s}\n", .{ pacer.last_request.attempts + 1, castor.limits.request_attempts_max, seconds, if (seconds == 1) "second" else "seconds" });
            },
        }
        try writer.flush();
    }
};

/// The file of the library with the rates of the operation. Another service needs its rates first, and a rule for the operations that
/// write.
fn service_of(comptime Operation: type) type {
    return if (Operation.service == aws.ebs.service) aws.ebs else aws.ec2;
}

/// Why another attempt can work, or null when the result stays. A throttled request did nothing, so each operation can go out
/// again. After another failure, AWS may have done the work. Then only an operation that can go out twice goes out again, and the caller
/// of each other one must look for the resource.
fn cause_of(comptime Operation: type, result: anyerror!aws.Answer(Operation)) ?Cause {
    // STS makes nothing that stays.
    const is_repeatable = comptime Operation.service == aws.sts.service or service_of(Operation).is_repeatable(Operation);
    const answer = result catch |err| return if (is_repeatable and can_pass(err)) .transient else null;
    return switch (answer) {
        .output => null,
        .service_error => |service_error| switch (service_error.kind()) {
            .throttling => .throttling,
            .transient => if (is_repeatable) .transient else null,
            .non_retryable => null,
        },
    };
}

/// Another attempt does not help when nothing listens at the address, or when castor cannot read the answer.
fn can_pass(err: anyerror) bool {
    return switch (err) {
        error.ConnectionClosed, error.Timeout => true,
        else => false,
    };
}

test {
    _ = @import("aws_pacer_test.zig");
}
