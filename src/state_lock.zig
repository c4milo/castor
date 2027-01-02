//! The lock of a state in a bucket, which lets one castor at a time work on a project. It decides what castor does next. It does no I/O
//! and has no clock: `src/io/` reads and writes the object, and gives it the time.
//!
//! No person frees the lock. A run that works writes it again all the time. When it stays the same for some minutes, its run is gone,
//! and another one takes it. castor compares no clocks of two computers: it only sees whether the object changes.
//!
//! A run can pause for longer than that, and then go on. So the lock makes a double run rare, and cannot prevent it. The new run also
//! writes `creates.json` again, so that the bucket refuses a late write of the old run.
const std = @import("std");
const limits = @import("limits.zig");

/// castor refuses a lock with a larger number, because a newer castor wrote it.
const format = 1;

const ms_per_s = 1_000;

/// The bytes of a random number that is another one in each run.
pub const run_id_len = 16;
/// In hexadecimal.
pub const RunId = [run_len]u8;
const run_len = 2 * run_id_len;

/// For the text of a lock.
pub const text_bytes_max = 512;

/// What the object has.
pub const Lock = struct {
    run: RunId,
    /// It grows with each renewal. Without it, the bucket would give the same entity tag for each one.
    renewal: u64 = 0,
    /// Whether the run has ended.
    is_free: bool = false,

    const Document = struct { format: u64, run: []const u8, renewal: u64, is_free: bool };

    pub const ParseError = std.mem.Allocator.Error || error{ InvalidState, NewerState };

    pub fn parse(gpa: std.mem.Allocator, text: []const u8) ParseError!Lock {
        // Another format can have other members.
        const version = std.json.parseFromSlice(struct { format: u64 }, gpa, text, .{ .ignore_unknown_fields = true }) catch |err| return refuse(err);
        defer version.deinit();
        if (version.value.format > format) return error.NewerState;
        const document = std.json.parseFromSlice(Document, gpa, text, .{}) catch |err| return refuse(err);
        defer document.deinit();
        const value = document.value;
        if (value.run.len != run_len) return error.InvalidState;
        return .{ .run = value.run[0..run_len].*, .renewal = value.renewal, .is_free = value.is_free };
    }

    fn refuse(err: anyerror) ParseError {
        return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidState;
    }

    pub fn write(lock: Lock, buffer: *[text_bytes_max]u8) []const u8 {
        // The run has 32 characters, and a number has 20 at most.
        return std.fmt.bufPrint(buffer, "{{\"format\":{d},\"run\":\"{s}\",\"renewal\":{d},\"is_free\":{}}}\n", .{ format, &lock.run, lock.renewal, lock.is_free }) catch unreachable;
    }
};

/// Watches the lock until castor can take it, or knows that another run works.
pub const Watch = struct {
    seen: ?Seen = null,

    const Seen = struct {
        lock: Lock,
        /// When castor asked for it the first time. The answer can come much later.
        since_ms: u64,
    };

    pub const Next = union(enum) {
        /// Write the lock of this run, on the condition that the object has not changed since castor read it.
        take,
        /// Read the object again after this time.
        wait_ms: u64,
        /// Another run works on the project.
        busy,
    };

    /// `found` is what the bucket has, or null when it has no lock. castor asked for it at `asked_ms`, and got it at `now_ms`. Both are
    /// of a clock that never goes back.
    pub fn next(watch: *Watch, found: ?Lock, asked_ms: u64, now_ms: u64) Next {
        const lock = found orelse return .take;
        if (lock.is_free) return .take;
        const seen = watch.seen orelse {
            watch.seen = .{ .lock = lock, .since_ms = now_ms };
            return .{ .wait_ms = limits.lock_read_seconds * ms_per_s };
        };
        if (!std.meta.eql(seen.lock, lock)) return .busy;
        // From the end of the first read to the start of this one, so that castor never thinks that it has watched for longer.
        if (asked_ms -| seen.since_ms >= limits.lock_lost_seconds * ms_per_s) return .take;
        return .{ .wait_ms = limits.lock_read_seconds * ms_per_s };
    }
};

/// The lock of this run, after it has taken it.
pub const Held = struct {
    run: RunId,
    renewal: u64 = 0,
    /// When castor sent the last write that the bucket took. Another run saw it later, so castor stops first.
    renewed_ms: u64,

    pub fn lock(held: *const Held, is_free: bool) Lock {
        return .{ .run = held.run, .renewal = held.renewal, .is_free = is_free };
    }

    /// Whether castor must write the lock again now.
    pub fn is_due(held: *const Held, now_ms: u64) bool {
        return now_ms -| held.renewed_ms >= limits.lock_renewal_seconds * ms_per_s;
    }

    /// Whether castor can still send a create. Another run can take the lock some minutes later.
    pub fn can_create(held: *const Held, now_ms: u64) bool {
        return now_ms -| held.renewed_ms < limits.lock_valid_seconds * ms_per_s;
    }

    /// Whether the lock in the bucket is one that this run wrote. castor asks after a write without an answer.
    pub fn is_own(held: *const Held, found: Lock) bool {
        return std.mem.eql(u8, &found.run, &held.run);
    }
};

comptime {
    // Another run must see a change before it gives up, and castor must stop before that.
    std.debug.assert(limits.lock_renewal_seconds + limits.http_read_seconds_max < limits.lock_valid_seconds);
    std.debug.assert(limits.lock_valid_seconds + limits.http_read_seconds_max < limits.lock_lost_seconds);
}
