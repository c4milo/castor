//! Creates what the files declare and AWS does not have. Each resource is a workflow of hormiga, which starts when all that it needs
//! is ready. One thread runs them all: a resource that waits for AWS lets the others go on.
//!
//! It does no I/O and has no clock. `src/cli/` gives it the client, the time and the random number.
const std = @import("std");
const Comparison = @import("../resources/aws/comparison.zig").Comparison;
const create_run = @import("create_run");
const create_workflow = @import("create_workflow");
const creation = @import("../resources/aws/creation.zig");
const hormiga = @import("hormiga");
const limits = @import("../limits.zig");
const plan = @import("../plan.zig");
const ResourceList = @import("../resources/resource_list.zig").ResourceList;
const resource_label = @import("../resource_label.zig");
const stdx = @import("stdx");
const uikit = @import("uikit");

const Allocator = std.mem.Allocator;
const Workflow = hormiga.Workflow("create", 1, create_workflow.create);
const Engine = hormiga.Engine(hormiga.Memory, &.{Workflow});

/// How far castor is with a resource.
pub const Status = enum {
    /// AWS has it already.
    same,
    waiting,
    running,
    created,
    /// An earlier run created it, and AWS has finished it in this one.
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
    /// Sends the requests.
    creator: create_run.Worker,
    /// Calls `do_step`, which calls `creator`.
    worker: create_run.Worker,
    memory: hormiga.Memory,
    engine: Engine,
    /// One for each resource of the files.
    items: []Item,
    /// The positions of the resources that have ended, in that order.
    ended: std.ArrayList(u32),
    /// Whether castor starts nothing more.
    is_stopping: bool = false,
    has_engine_stopped: bool = false,
    /// Whether a step ran in this call of `poll`.
    has_done_step: bool = false,
    /// Whether `poll` has more to do at once.
    has_more_now: bool = false,

    /// It allocates all that the run needs. `creator` is a pointer to a `Creator`, whose comparison has run, and in which `find_refusal`
    /// found nothing. `apply` and `creator` must not move after it.
    pub fn init(apply: *Apply, gpa: Allocator, creator: anytype) Allocator.Error!void {
        const resources = creator.reader.resources;
        const comparison = creator.reader.comparison;
        const entries = resources.entries.items;
        const items = try gpa.alloc(Item, entries.len);
        errdefer gpa.free(items);
        var ended: std.ArrayList(u32) = try .initCapacity(gpa, entries.len);
        errdefer ended.deinit(gpa);
        for (items, comparison.states.items, creator.work_list.works, entries) |*item, state, *work, entry| {
            // An earlier run can have stopped before AWS had finished the resource.
            work.was_there = state == .found and state.found.is_pending and creation.refusal_of(entry.resource) == null;
            work.is_created = work.was_there;
            item.* = .{ .status = if (plan.action_of(state) == null and !work.was_there) .same else .waiting };
        }
        const creates = count_items(items).get(.waiting);
        const steps_max = @typeInfo(create_run.Step).@"enum".fields.len;
        apply.* = .{
            .resources = resources,
            .comparison = comparison,
            .work_list = creator.work_list,
            .creator = creator.worker(),
            .worker = .{ .context = apply, .do_step = do_step },
            .memory = try .init(gpa, .{ .workflows_max = creates, .steps_max = creates * steps_max }),
            .engine = undefined,
            .items = items,
            .ended = ended,
        };
        errdefer apply.memory.deinit(gpa);
        apply.engine = try .init(gpa, .{
            .context = &apply.worker,
            .storage = &apply.memory,
            .concurrent_workflows_max = limits.concurrent_creates_max,
            .steps_max = steps_max,
            .concurrent_steps_max = 1,
            .seed = std.mem.readInt(u64, creator.work_list.run_id[0..8], .little),
            .features = creator.crypto.features,
            .observe = observe,
        });
    }

    /// Call it only after `poll` has returned null.
    pub fn deinit(apply: *Apply, gpa: Allocator) void {
        apply.engine.deinit(gpa);
        apply.memory.deinit(gpa);
        apply.ended.deinit(gpa);
        gpa.free(apply.items);
        apply.* = undefined;
    }

    /// Does at most one step, which can block until AWS has answered. Returns the time of the next call, or null at the end.
    /// The times are in milliseconds.
    pub fn poll(apply: *Apply, now_ms: u64) ?u64 {
        apply.work_list.now_ms = now_ms;
        apply.has_done_step = false;
        apply.has_more_now = false;
        if (!apply.is_stopping) apply.start_ready(now_ms);
        const next_ms = apply.engine.poll(now_ms);
        if (!apply.has_more()) apply.stop_engine();
        if (apply.has_engine_stopped and apply.engine.is_idle()) {
            apply.end_rest(now_ms);
            return null;
        }
        return if (apply.has_more_now or apply.has_done_step or apply.has_engine_stopped) now_ms else next_ms;
    }

    /// Creates nothing more. `poll` still finishes what AWS has already, such as a subnet without its attributes, because the next run
    /// cannot change it. It does not wait for a slow resource, and leaves the rest as stopped.
    pub fn stop(apply: *Apply) void {
        apply.is_stopping = true;
    }

    fn stop_engine(apply: *Apply) void {
        if (apply.has_engine_stopped) return;
        apply.has_engine_stopped = true;
        apply.engine.stop();
    }

    fn has_more(apply: *const Apply) bool {
        for (apply.items, apply.work_list.works, apply.resources.entries.items) |item, work, entry| {
            if (item.status != .waiting and item.status != .running) continue;
            if (!apply.is_stopping) return true;
            if (item.status == .running and work.is_created and !creation.is_slow(entry.resource)) return true;
        }
        return false;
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
                .stopped => apply.end(@intCast(index), .not_created, now_ms),
                .cause => |cause| {
                    item.cause = cause;
                    apply.end(@intCast(index), .skipped, now_ms);
                },
                .ready => if (running < limits.concurrent_creates_max) {
                    running += 1;
                    apply.start(@intCast(index), now_ms);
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

    fn start(apply: *Apply, index: u32, now_ms: u64) void {
        var pending = apply.engine.start(Workflow, apply.id_of(index), .{ .index = index }, now_ms);
        // The storage is in memory, and has space for each create.
        const started = pending.wait_poll().? catch unreachable;
        std.debug.assert(started != .exists);
        apply.items[index] = .{ .status = .running, .started_ms = now_ms };
    }

    /// The ID of a workflow ends with the position of its resource.
    fn id_of(apply: *const Apply, index: u32) hormiga.Uuid {
        var id: hormiga.Uuid = .{ .bytes = apply.work_list.run_id };
        std.mem.writeInt(u32, id.bytes[12..16], index, .big);
        return id;
    }

    fn end(apply: *Apply, index: u32, status: Status, now_ms: u64) void {
        const item = &apply.items[index];
        item.status = status;
        item.ended_ms = now_ms;
        apply.ended.appendAssumeCapacity(index);
        // Another resource can have waited for it.
        apply.has_more_now = true;
    }

    fn end_rest(apply: *Apply, now_ms: u64) void {
        for (apply.items, 0..) |item, index| {
            if (item.status == .waiting or item.status == .running) apply.end(@intCast(index), apply.unfinished_status(index), now_ms);
        }
    }

    fn unfinished_status(apply: *const Apply, index: usize) Status {
        const work = &apply.work_list.works[index];
        return if (work.is_created or work.lost_answer != null) .stopped else .not_created;
    }

    /// Does one step in each `poll`, so that the progress on the terminal goes on.
    fn do_step(context: *anyopaque, step: create_run.Step, index: u32) ?create_run.Error!void {
        const apply: *Apply = @ptrCast(@alignCast(context));
        if (apply.is_stopping and !apply.work_list.works[index].is_created) return error.NotReady;
        if (apply.has_done_step) return null;
        apply.has_done_step = true;
        return apply.creator.do_step(apply.creator.context, step, index);
    }

    fn observe(worker: *create_run.Worker, event: *const hormiga.Event) void {
        const apply: *Apply = @ptrCast(@alignCast(worker.context));
        const index = std.mem.readInt(u32, event.id.bytes[12..16], .big);
        const work = &apply.work_list.works[index];
        const status: Status = switch (event.name) {
            .completed => if (work.was_there) .ready else .created,
            // Without a failure of its own, castor sent nothing more in the region.
            .failed => if (work.failure != null) .failed else apply.unfinished_status(index),
            // hormiga goes on by itself after each other event.
            else => return,
        };
        apply.end(index, status, apply.work_list.now_ms);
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
