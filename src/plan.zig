//! The action that castor takes for each resource, so that AWS has what the files declare. The plan comes from a comparison
//! alone, and this file sends no request.
const std = @import("std");
const comparison = @import("resources/aws/comparison.zig");

const State = comparison.State;

pub const Action = enum { create, change, replace };
pub const Counts = std.EnumArray(Action, usize);

/// Null for a resource that is the same at AWS, and for one that castor cannot compare yet.
pub fn action_of(state: State) ?Action {
    const found = switch (state) {
        .not_compared => return null,
        .missing => return .create,
        .found => |found| found,
    };
    if (found.differences.len == 0) return null;
    for (found.differences) |difference| {
        if (difference.change == .replacement) return .replace;
    }
    return .change;
}

pub fn count_actions(states: []const State) Counts {
    var counts: Counts = .initFill(0);
    for (states) |state| {
        if (action_of(state)) |action| counts.getPtr(action).* += 1;
    }
    return counts;
}

/// Whether a resource that depends on this one must wait for it. One that is the same at AWS is ready. One that castor cannot
/// compare yet can be missing at AWS.
pub fn must_wait_for(state: State) bool {
    return state.outcome() != .same;
}

test "the action for each state" {
    const Difference = comparison.Difference;
    const in_place: Difference = .{ .field = "tags", .actual = .none, .change = .in_place };
    const while_stopped: Difference = .{ .field = "instance_type", .actual = .none, .change = .while_stopped };
    const replacement: Difference = .{ .field = "cidr_block", .actual = .none, .change = .replacement };
    const states = [_]State{
        .not_compared,
        .missing,
        .{ .found = .{ .id = null, .differences = &.{} } },
        .{ .found = .{ .id = null, .differences = &.{ in_place, while_stopped } } },
        .{ .found = .{ .id = null, .differences = &.{ in_place, replacement } } },
    };
    const actions = [_]?Action{ null, .create, null, .change, .replace };
    for (states, actions) |state, action| try std.testing.expectEqual(action, action_of(state));
    try std.testing.expectEqual(Counts.init(.{ .create = 1, .change = 1, .replace = 1 }), count_actions(&states));
    for (states, [_]bool{ true, true, false, true, true }) |state, must_wait| try std.testing.expectEqual(must_wait, must_wait_for(state));
}
