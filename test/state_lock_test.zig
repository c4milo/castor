//! The lock of a state in a bucket, with a clock that the test moves.
const std = @import("std");
const castor = @import("castor");

const Held = castor.state_lock.Held;
const Lock = castor.state_lock.Lock;
const RunId = castor.state_lock.RunId;
const Watch = castor.state_lock.Watch;
const testing = std.testing;
const own_run: RunId = @splat('a');
const other_run: RunId = @splat('b');

test "castor takes a lock that is free or not there" {
    var watch: Watch = .{};
    try testing.expectEqual(Watch.Next.take, watch.next(null, 0, 1));
    try testing.expectEqual(Watch.Next.take, watch.next(.{ .run = other_run, .is_free = true }, 0, 1));
}

test "another run works when its lock changes" {
    for ([_]Lock{
        .{ .run = other_run, .renewal = 4 },
        .{ .run = own_run, .renewal = 3 },
    }) |later| {
        var watch: Watch = .{};
        const first: Lock = .{ .run = other_run, .renewal = 3 };
        try testing.expectEqual(Watch.Next{ .wait_ms = 5_000 }, watch.next(first, 0, 100));
        try testing.expectEqual(Watch.Next{ .wait_ms = 5_000 }, watch.next(first, 5_100, 5_200));
        try testing.expectEqual(Watch.Next.busy, watch.next(later, 30_000, 30_100));
    }
}

test "castor takes a lock that stays the same for 5 minutes, and not before" {
    var watch: Watch = .{};
    const lock: Lock = .{ .run = other_run, .renewal = 3 };
    _ = watch.next(lock, 0, 1_000);
    // The answer comes after the 5 minutes, but castor asked before.
    try testing.expectEqual(Watch.Next{ .wait_ms = 5_000 }, watch.next(lock, 300_999, 340_000));
    try testing.expectEqual(Watch.Next.take, watch.next(lock, 301_000, 301_100));
}

test "a run that ends while castor waits frees the lock" {
    var watch: Watch = .{};
    _ = watch.next(.{ .run = other_run, .renewal = 3 }, 0, 1);
    try testing.expectEqual(Watch.Next.take, watch.next(.{ .run = other_run, .renewal = 3, .is_free = true }, 5_000, 5_001));
}

test "castor renews its lock, and sends no create when it could not" {
    const held: Held = .{ .run = own_run, .renewed_ms = 10_000 };
    try testing.expect(!held.is_due(39_999));
    try testing.expect(held.is_due(40_000));
    try testing.expect(held.can_create(189_999));
    try testing.expect(!held.can_create(190_000));
    try testing.expect(held.is_own(.{ .run = own_run, .renewal = 9 }));
    try testing.expect(!held.is_own(.{ .run = other_run }));
}

test "the text of a lock" {
    var buffer: [castor.state_lock.text_bytes_max]u8 = undefined;
    for ([_]Lock{
        .{ .run = own_run },
        .{ .run = own_run, .renewal = std.math.maxInt(u64), .is_free = true },
    }) |lock| try testing.expectEqualDeep(lock, try Lock.parse(testing.allocator, lock.write(&buffer)));
    for ([_]struct { []const u8, castor.open_creates.OpenCreates.InitError }{
        .{ "", error.InvalidState },
        .{ "{\"format\":1}", error.InvalidState },
        .{ "{\"format\":2,\"owner\":\"a\"}", error.NewerState },
        .{ "{\"format\":1,\"run\":\"a\",\"renewal\":0,\"is_free\":true}", error.InvalidState },
    }) |case| try testing.expectError(case[1], Lock.parse(testing.allocator, case[0]));
}
