//! `adopt`: says that a declared resource exists already, and gives its ID at the provider. castor finds a resource by its own
//! tag, which such a resource does not have before the first apply.
const std = @import("std");
const alondra = @import("alondra");
const resource_list = @import("resource_list.zig");
const resource_module = @import("resource.zig");
const scope_module = @import("scope.zig");

const Error = alondra.Error;
const Evaluator = alondra.Evaluator;
const Handle = alondra.Handle;
const ResourceList = resource_list.ResourceList;

/// The name of the function in the files.
pub const function = "adopt";

pub const Adoption = struct {
    /// The position of the resource in the `ResourceList`.
    index: u32,
    id: []const u8,
    /// The calls that led to `adopt`. The innermost is the first.
    trace: alondra.StackTrace,
};

const Call = struct {
    resource: AnyHandle(resource_module.Resource),
    id: []const u8,
};

pub fn define(evaluator: *Evaluator, resources: *ResourceList) Error!void {
    try evaluator.define_function(function, resources, add);
}

/// Whether a file can adopt a resource of this type. Such a type has `id_rule`, the rule for its ID. A type without tags, such
/// as a route, needs no `adopt`, because castor finds it by what identifies it at the provider.
pub fn is_adoptable(comptime Type: type) bool {
    return @hasDecl(Type, "id_rule");
}

fn add(resources: *ResourceList, evaluator: *Evaluator, call: Call) Error!void {
    const scope: scope_module.Scope = .init(resources, evaluator, function);
    try scope.check_every_text("id", call.id, null);
    const index = switch (call.resource) {
        inline else => |handle| index: {
            if (handle.index >= resource_list.first_data_source) return scope.refuse("resource", "castor only reads the result of a data source, and adopt needs a resource that the files declare", .{});
            const Type = resource_list.Target(@TypeOf(handle));
            const format = Type.id_rule.format;
            if (!format.is_valid(call.id)) return scope.refuse("id", "\"{s}\" is not {s}", .{ call.id, format.description });
            break :index handle.index;
        },
    };
    for (resources.adoptions.items) |*earlier| {
        const position = earlier.trace.call(0).position;
        if (earlier.index == index) return scope.refuse("resource", "{s}:{d}:{d} adopts it already", .{ position.file, position.line, position.column });
        if (std.mem.eql(u8, earlier.id, call.id)) return scope.refuse("id", "{s}:{d}:{d} gives {s} to another resource already", .{ position.file, position.line, position.column, call.id });
    }
    // Each resource has one adoption at most, so the list has room.
    resources.adoptions.appendAssumeCapacity(.{ .index = index, .id = call.id, .trace = try evaluator.capture_trace() });
}

/// A union with the handle of each type that a file can adopt.
fn AnyHandle(comptime Resources: type) type {
    @setEvalBranchQuota(10_000);
    var names: []const []const u8 = &.{};
    var types: []const type = &.{};
    for (@typeInfo(Resources).@"union".fields) |field| {
        if (!is_adoptable(field.type)) continue;
        names = names ++ .{field.name};
        types = types ++ .{Handle(field.type)};
    }
    const Tag = @Enum(u16, .exhaustive, names, &std.simd.iota(u16, names.len));
    return @Union(.auto, Tag, names, types[0..names.len], &@splat(.{}));
}
