//! Says whether a new resource is ready, and waits until it is.
const std = @import("std");
const creation = @import("creation.zig");
const limits = @import("../../limits.zig");
const Resource = @import("../resource_list.zig").Resource;
const resource_reader = @import("resource_reader.zig");
const resource_state = @import("resource_state.zig");
const State = @import("comparison.zig").State;

const Error = creation.Error;
const Failure = creation.Failure;

/// Whether an earlier run created the resource, and it is not ready yet. `castor apply` waits for it, and sends the whole disk of a
/// snapshot again.
pub fn is_unfinished(resource: Resource, state: State) bool {
    return state == .found and state.found.is_pending and creation.refusal_of(resource) == null;
}

pub const Readiness = union(enum) {
    /// AWS still makes the resource, or does not show it yet.
    pending,
    available,
    gone: Failure,
};

/// AWS does not show a new resource at once. What needs the resource can fail until then.
pub fn wait_until_ready(creator: anytype, comptime Type: type, declared: Type.Declared, index: usize) Error!void {
    const work = &creator.work_list.works[index];
    const readiness = find(creator, Type, declared, index) catch |err| return creation.wait_or_fail(creator, index, err);
    work.error_deadline_ms = null;
    switch (readiness) {
        .available => {},
        .gone => |failure| {
            work.is_gone = true;
            return creation.fail(work, failure);
        },
        .pending => {
            const seconds_max = comptime if (creation.is_slow_type(Type)) limits.ready_seconds_max else limits.visible_seconds_max;
            if (!creator.work_list.is_late(&work.step_deadline_ms, seconds_max)) return error.NotReady;
            return creation.fail(work, .{ .message = std.fmt.comptimePrint("AWS did not make it available in {d} minutes", .{seconds_max / 60}) });
        },
    }
}

pub fn find(creator: anytype, comptime Type: type, declared: Type.Declared, index: usize) !Readiness {
    if (!@hasDecl(Type, "Kind")) return if (try Type.find(creator, declared)) .available else .pending;
    const Page = struct {
        creator: @TypeOf(creator),
        readiness: Readiness = .pending,

        pub fn take(page: *@This(), match: anytype) !void {
            page.readiness = try readiness_of(page.creator, Type.Kind, match.actual);
        }
    };
    var page: Page = .{ .creator = creator };
    try resource_reader.read(creator.reader, Type.Kind, creator.reader.region_of(declared), &.{.{ .id = creator.own_id(index) }}, &page);
    return page.readiness;
}

fn readiness_of(creator: anytype, comptime Kind: type, actual: anytype) !Readiness {
    if (resource_state.is_gone(Kind, actual)) {
        var failure: Failure = .{ .message = "AWS could not make it, or somebody deleted it" };
        if (!@hasField(@TypeOf(actual), "failure_message")) return .{ .gone = failure };
        const client = creator.reader.client;
        failure.code = try creator.reader.keep(client.visible_text(actual.failure_code orelse ""));
        if (actual.failure_message) |message| failure.message = try creator.reader.keep(client.visible_text(message));
        return .{ .gone = failure };
    }
    // A type without a state is ready as soon as AWS shows it.
    const state = resource_state.state_of(Kind, actual) orelse return .available;
    return if (std.mem.eql(u8, state, if (@hasDecl(Kind, "ready_state")) Kind.ready_state else "available")) .available else .pending;
}
