//! What the states in the answers of EC2 mean for a comparison.
const std = @import("std");

/// Whether AWS has removed an attachment that has this state, or is about to.
pub fn is_detached(state: []const u8) bool {
    return std.mem.eql(u8, state, "detaching") or std.mem.eql(u8, state, "detached");
}

/// Whether AWS has associated a block, a subnet or a route table, or is about to. An answer without a state is one of an
/// association in use, as in the samples of the API reference.
pub fn is_in_use(association_state: anytype) bool {
    const state = (association_state orelse return true).state orelse return true;
    return std.mem.eql(u8, state, "associating") or std.mem.eql(u8, state, "associated");
}

/// Whether the resource failed, or AWS has deleted it, or will do so soon. AWS lists some resources for an hour after that.
pub fn is_gone(comptime Kind: type, actual: anytype) bool {
    const state = state_of(Kind, actual) orelse return false;
    const failed_states: []const []const u8 = if (@hasDecl(Kind, "failed_states")) Kind.failed_states else &.{};
    const gone_states = [_][]const u8{ "deleting", "deleted", "shutting-down", "terminated" };
    for ([_][]const []const u8{ failed_states, &gone_states }) |states| {
        for (states) |gone| {
            // The API reference has the states of an endpoint with a capital letter, and its samples have them without one.
            if (std.ascii.eqlIgnoreCase(state, gone)) return true;
        }
    }
    return false;
}

/// Whether AWS still makes the resource.
pub fn is_pending(comptime Kind: type, actual: anytype) bool {
    return std.ascii.eqlIgnoreCase(state_of(Kind, actual) orelse return false, "pending");
}

/// Null for a type without a state.
pub fn state_of(comptime Kind: type, actual: anytype) ?[]const u8 {
    if (@hasDecl(Kind, "state_of")) return Kind.state_of(actual);
    if (!@hasField(@TypeOf(actual), "state")) return null;
    return if (@TypeOf(actual.state) == []const u8) actual.state else actual.state.name;
}
