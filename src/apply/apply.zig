//! Creates what the files declare and AWS does not have. castor starts a resource when all that it needs is ready. One thread does the
//! steps of them all: a resource that waits for AWS lets the others go on.
//!
//! It does no I/O and has no clock. `src/cli/` gives it the client, the time and the random number.
const std = @import("std");
const Comparison = @import("../resources/aws/comparison.zig").Comparison;
const creation = @import("../resources/aws/creation.zig");
const is_unfinished = @import("../resources/aws/creation_readiness.zig").is_unfinished;
const limits = @import("../limits.zig");
const plan = @import("../plan.zig");
const ResourceList = @import("../resources/resource_list.zig").ResourceList;
const resource_label = @import("../resource_label.zig");
const uikit = @import("uikit");

const Allocator = std.mem.Allocator;

/// How long castor waits before it does a step again. The wait doubles each time, up to the second value.
const pause_ms_min = 50;
const pause_ms_max = 30_000;

/// How far castor is with a resource.
pub const Status = enum {
    /// AWS has it already.
    same,
    waiting,
    running,
    created,
    /// An earlier run created it, and it is complete since this one.
    ready,
    failed,
    /// It needs a resource that failed.
    skipped,
    /// The run ended before castor finished it. AWS has it, or castor does not know whether AWS has it.
    stopped,
    /// The run ended before castor created it.
    not_created,
};

pub const Work = creation.Work;
pub const Counts = std.EnumArray(Status, usize);

pub const Item = struct {
    status: Status,
    /// Null for a resource that castor has not started.
    started_ms: ?u64 = null,
    ended_ms: u64 = 0,
    /// The position of the resource that failed, for one that castor skipped.
    cause: u32 = 0,
    /// When castor does the next step of a running resource.
    next_ms: u64 = 0,
    /// How long castor waits when that step must run again.
    pause_ms: u64 = pause_ms_min,

    /// How long castor worked on a resource that has ended. Null when it never started.
    pub fn duration_ms(item: Item) ?u64 {
        return item.ended_ms - (item.started_ms orelse return null);
    }
};

/// A resource that castor cannot bring to what the files declare yet.
pub const Refusal = struct {
    /// The position in the `ResourceList`.
    index: usize,
    reason: Reason,

    pub const Reason = union(enum) {
        /// castor cannot read resources of this type yet.
        not_compared,
        change,
        replace,
        /// What castor cannot create: words such as `with vpn_gateway`, or nothing for the whole type.
        create: []const u8,
    };
};

/// Returns the first resource that castor cannot handle, so that it refuses the files before the first change.
pub fn find_refusal(resources: *const ResourceList, comparison: *const Comparison) ?Refusal {
    for (resources.entries.items, comparison.states.items, 0..) |entry, state, index| {
        if (state == .not_compared) return .{ .index = index, .reason = .not_compared };
        const reason: Refusal.Reason = switch (plan.action_of(state) orelse continue) {
            .change => .change,
            .replace => .replace,
            .create => .{ .create = creation.refusal_of(entry.resource) orelse continue },
        };
        return .{ .index = index, .reason = reason };
    }
    return null;
}

/// The creates of one `castor apply`, from the first step to the last.
pub const Apply = struct {
    resources: *const ResourceList,
    comparison: *const Comparison,
    work_list: *creation.WorkList,
    /// Does the steps.
    worker: creation.Worker,
    /// One for each resource of the files.
    items: []Item,
    /// The positions of the resources that have ended, in that order.
    ended: std.ArrayList(u32),
    /// Whether castor starts nothing more.
    is_stopping: bool = false,

    /// It allocates all that the run needs. `creator` is a pointer to a `Creator`, whose comparison has run, and in which `find_refusal`
    /// found nothing. `creator` must not move after it.
    pub fn init(apply: *Apply, gpa: Allocator, creator: anytype) Allocator.Error!void {
        const resources = creator.reader.resources;
        const comparison = creator.reader.comparison;
        const entries = resources.entries.items;
        const items = try gpa.alloc(Item, entries.len);
        errdefer gpa.free(items);
        const ended: std.ArrayList(u32) = try .initCapacity(gpa, entries.len);
        for (items, comparison.states.items, creator.work_list.works, entries) |*item, state, *work, entry| {
            // An earlier run can have stopped before AWS had finished the resource.
            work.was_there = is_unfinished(entry.resource, state);
            work.is_created = work.was_there;
            item.* = .{ .status = if (plan.action_of(state) == null and !work.was_there) .same else .waiting };
        }
        if (creator.work_list.open_creates) |creates| {
            for (items, creator.work_list.works, creates.sent_at) |item, *work, sent_at| {
                if (item.status == .waiting and !work.is_created) work.earlier_create_s = sent_at;
            }
        }
        apply.* = .{
            .resources = resources,
            .comparison = comparison,
            .work_list = creator.work_list,
            .worker = creator.worker(),
            .items = items,
            .ended = ended,
        };
    }

    pub fn deinit(apply: *Apply, gpa: Allocator) void {
        apply.ended.deinit(gpa);
        gpa.free(apply.items);
        apply.* = undefined;
    }

    /// Does at most one step, which can block until AWS has answered, so that the progress on the terminal goes on. Returns the time of
    /// the next call, or null at the end. The times are in milliseconds.
    pub fn poll(apply: *Apply, now_ms: u64) ?u64 {
        apply.work_list.now_ms = now_ms;
        if (!apply.is_stopping) apply.start_ready(now_ms);
        const index = apply.find_next() orelse {
            apply.end_rest(now_ms);
            return null;
        };
        const next_ms = apply.items[index].next_ms;
        if (next_ms > now_ms) return next_ms;
        apply.do_step(index, now_ms);
        return now_ms;
    }

    /// The running resource whose next step comes first. Null when castor has nothing more to do.
    fn find_next(apply: *const Apply) ?u32 {
        var first: ?u32 = null;
        for (apply.items, 0..) |item, index| {
            if (item.status != .running or !apply.can_go_on(index)) continue;
            if (first == null or item.next_ms < apply.items[first.?].next_ms) first = @intCast(index);
        }
        return first;
    }

    fn can_go_on(apply: *const Apply, index: usize) bool {
        if (!apply.is_stopping) return true;
        const work = apply.work_of(index);
        // At the last step, AWS has finished a slow resource too.
        return work.is_created and (work.step == .set_attributes or !creation.is_slow(apply.resources.entries.items[index].resource));
    }

    fn do_step(apply: *Apply, index: u32, now_ms: u64) void {
        const item = &apply.items[index];
        const work = apply.work_of(index);
        const is_last = apply.worker.do_step(apply.worker.context, index) catch |err| switch (err) {
            error.NotReady => {
                item.next_ms = now_ms + item.pause_ms;
                item.pause_ms = @min(2 * item.pause_ms, pause_ms_max);
                return;
            },
            // Without a failure of its own, castor sent nothing more in the region.
            error.Failed => return apply.end(index, if (work.failure != null) .failed else apply.unfinished_status(index), now_ms),
        };
        if (is_last) return apply.end(index, if (work.was_there) .ready else .created, now_ms);
        item.next_ms = now_ms;
        item.pause_ms = pause_ms_min;
    }

    /// Creates nothing more. `poll` still finishes what AWS has already, such as a subnet without its attributes, because the next run
    /// cannot change it. It does not wait for a slow resource, and leaves the rest as stopped.
    pub fn stop(apply: *Apply) void {
        apply.is_stopping = true;
    }

    pub fn counts(apply: *const Apply) Counts {
        return count_items(apply.items);
    }

    pub fn work_of(apply: *const Apply, index: usize) *const creation.Work {
        return &apply.work_list.works[index];
    }

    /// A resource can need only earlier ones, so one pass also skips what needs a skipped one.
    fn start_ready(apply: *Apply, now_ms: u64) void {
        var running = apply.counts().get(.running);
        for (apply.items, 0..) |*item, index| {
            if (item.status != .waiting) continue;
            switch (apply.readiness_of(index)) {
                .waits => {},
                .stopped => apply.end(@intCast(index), apply.unfinished_status(index), now_ms),
                .cause => |cause| {
                    item.cause = cause;
                    apply.end(@intCast(index), .skipped, now_ms);
                },
                .ready => if (running < limits.concurrent_creates_max) {
                    running += 1;
                    item.* = .{ .status = .running, .started_ms = now_ms, .next_ms = now_ms };
                },
            }
        }
    }

    const Readiness = union(enum) { ready, waits, stopped, cause: u32 };

    fn readiness_of(apply: *const Apply, index: usize) Readiness {
        var readiness: Readiness = .ready;
        for (apply.resources.entries.items[index].dependencies) |dependency| switch (apply.items[dependency].status) {
            .same, .created, .ready => {},
            .failed => return .{ .cause = dependency },
            .skipped => return .{ .cause = apply.items[dependency].cause },
            .stopped, .not_created => return .stopped,
            .waiting, .running => readiness = .waits,
        };
        return readiness;
    }

    fn end(apply: *Apply, index: u32, status: Status, now_ms: u64) void {
        const item = &apply.items[index];
        item.status = status;
        item.ended_ms = now_ms;
        apply.ended.appendAssumeCapacity(index);
        const creates = apply.work_list.open_creates orelse return;
        // AWS can leave a new resource out of an answer, also after it has shown the resource in another one. So the create of a resource
        // that AWS has stays open for some minutes.
        if (!can_exist(apply.work_of(index))) creates.close(index);
    }

    fn can_exist(work: *const Work) bool {
        return (work.is_created and !work.is_gone) or work.lost_answer != null or work.earlier_create_s != null;
    }

    fn end_rest(apply: *Apply, now_ms: u64) void {
        for (apply.items, 0..) |item, index| {
            if (item.status == .waiting or item.status == .running) apply.end(@intCast(index), apply.unfinished_status(index), now_ms);
        }
    }

    fn unfinished_status(apply: *const Apply, index: usize) Status {
        return if (can_exist(apply.work_of(index))) .stopped else .not_created;
    }
};

/// Writes why castor refuses the files.
pub fn write_refusal(resources: *const ResourceList, refusal: Refusal, writer: *std.Io.Writer) uikit.Error!void {
    const position = resources.entries.items[refusal.index].trace.call(0).position;
    try resource_label.write(resources, refusal.index, .plain(writer));
    try writer.print(" ({f}:{d}) ", .{ uikit.VisibleText{ .text = position.file }, position.line });
    switch (refusal.reason) {
        .not_compared => try writer.writeAll("is of a type that castor cannot create yet"),
        .change => try writer.writeAll("needs a change, and castor cannot do that yet"),
        .replace => try writer.writeAll("needs a replacement, and castor cannot do that yet"),
        .create => |what| if (what.len == 0) try writer.writeAll("is of a type that castor cannot create yet") else try writer.print("is new, and castor cannot create it {s} yet", .{what}),
    }
    try writer.writeAll(". castor changed nothing. castor apply --dry-run shows each difference");
}

fn count_items(items: []const Item) Counts {
    var counts: Counts = .initFill(0);
    for (items) |item| counts.getPtr(item.status).* += 1;
    return counts;
}
