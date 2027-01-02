//! `project`: names the project that the resources of a file belong to. castor finds a resource by its project and its name
//! together, so that two files can use the same name.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../limits.zig");
const LocalState = @import("local_state.zig").LocalState;
const ResourceList = @import("resource_list.zig").ResourceList;
const scope_module = @import("scope.zig");
const State = @import("resource.zig").State;

const Error = alondra.Error;
const Evaluator = alondra.Evaluator;

/// The name of the function in the files.
pub const function = "project";

/// The line that a file without a project needs.
pub const example = function ++ "(name = \"shop\")";

pub const Project = struct {
    name: []const u8,
    /// Where castor keeps its state. Null for no state.
    state: ?State,
    /// The calls that led to `project`. The innermost is the first.
    trace: alondra.StackTrace,
};

const Call = struct {
    name: []const u8,
    state: ?State = null,

    pub const rules = .{
        .name = dique.Rule{ .format = .{ .is_valid = is_name, .description = std.fmt.comptimePrint("a name of 1 to {d} lowercase letters, digits and hyphens", .{limits.project_name_characters_max}) } },
        .state = dique.Rule.custom,
    };
};

pub fn define(evaluator: *Evaluator, resources: *ResourceList) Error!void {
    try evaluator.define_type(LocalState);
    try evaluator.define_function(function, resources, set);
}

/// Whether a text can be the name of a project.
pub fn is_name(text: []const u8) bool {
    return text.len > 0 and text.len <= limits.project_name_characters_max and dique.text.has_only(text, dique.text.is_lower_or_digit, "-");
}

fn set(resources: *ResourceList, evaluator: *Evaluator, call: Call) Error!void {
    const scope: scope_module.Scope = .init(resources, evaluator, function);
    if (resources.project) |*earlier| {
        const position = earlier.trace.call(0).position;
        resources.mistake.help.print("Keep one call, in the file that you give to castor", .{});
        return scope.fail("{s}:{d}:{d} names the project already, and all files of a run have one project", .{ position.file, position.line, position.column });
    }
    try dique.check(scope, call);
    // `aws.StateBucket` checks its own arguments.
    if (call.state) |state| if (state == .folder) try dique.check(scope.at(.{ .list = "state" }), state.folder);
    resources.project = .{ .name = call.name, .state = call.state, .trace = try evaluator.capture_trace() };
}

/// Fails at the first resource when the files declare one and name no project.
pub fn check(resources: *ResourceList, evaluator: *Evaluator) Error!void {
    if (resources.project != null or resources.entries.items.len == 0) return;
    const entry = &resources.entries.items[0];
    resources.mistake.headline.print("The files declare resources, but no project", .{});
    resources.mistake.help.print("Add this line to the file that you give to castor, with the name of your project: {s}", .{example});
    const scope: scope_module.Scope = .init(resources, evaluator, @tagName(entry.resource));
    const err = scope.fail("the files declare resources, but no project. Add the line {s}, with the name of your project", .{example});
    move_failure(&evaluator.failure, entry.trace);
    return err;
}

/// The run is over, so the failure does not know a position.
fn move_failure(failure: *alondra.Failure, trace: alondra.StackTrace) void {
    const offset = trace.entries[0].offset;
    failure.position = trace.call(0).position;
    failure.range = .{ .start = offset, .end = offset + 1 };
    failure.calls_len = @min(trace.len(), failure.calls_storage.len);
    for (failure.calls_storage[0..failure.calls_len], 0..) |*call, index| call.* = trace.call(index);
}

test "the name of a project" {
    for ([_][]const u8{ "shop", "shop-staging", "1", "a" ** limits.project_name_characters_max }) |name| try std.testing.expect(is_name(name));
    for ([_][]const u8{ "", "Shop", "shop/new", "my shop", "shop_1", "caf\u{e9}", "a" ** (limits.project_name_characters_max + 1) }) |name| try std.testing.expect(!is_name(name));
}
