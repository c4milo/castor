//! How long to wait before the next attempt of a request that failed.
//!
//! The numbers are those of "Retry behavior" in the AWS SDKs and Tools Reference Guide. With so few attempts, no wait gets to the
//! 20 seconds that they allow at most.
const std = @import("std");
const limits = @import("limits.zig");

/// Why another attempt can work.
pub const Cause = enum {
    /// The provider refused the request, because the account sent too many.
    throttling,
    /// The provider failed, or the connection did.
    transient,

    fn first_wait_ms(cause: Cause) u64 {
        return switch (cause) {
            .throttling => 1_000,
            .transient => 50,
        };
    }
};

/// The milliseconds to wait after `failures` attempts, or null when the request has no attempt left. The longest wait
/// doubles with each failure. `random` picks a time up to it, so that programs that failed together do not come back together.
pub fn wait_ms(cause: Cause, failures: usize, random: u64) ?u64 {
    std.debug.assert(failures > 0);
    if (failures >= limits.request_attempts_max) return null;
    const longest = cause.first_wait_ms() << @intCast(failures - 1);
    return random % (longest + 1);
}

test "the longest wait doubles, and the last attempt has none" {
    const cases = [_]struct { Cause, [4]u64 }{ .{ .throttling, .{ 1_000, 2_000, 4_000, 8_000 } }, .{ .transient, .{ 50, 100, 200, 400 } } };
    for (cases) |case| {
        for (case[1], 1..) |longest, failures| {
            try std.testing.expectEqual(longest, wait_ms(case[0], failures, longest));
            try std.testing.expectEqual(0, wait_ms(case[0], failures, longest + 1));
        }
        try std.testing.expectEqual(null, wait_ms(case[0], limits.request_attempts_max, 0));
    }
}
