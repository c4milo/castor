//! The resources of all providers together. aws.zig and coreweave.zig list those of one provider.
const std = @import("std");
const alondra = @import("alondra");
const aws = @import("aws.zig");
const coreweave = @import("coreweave/coreweave.zig");
const dique = @import("dique");
const resource_list = @import("resource_list.zig");
const scope_module = @import("scope.zig");

const Error = alondra.Error;
const Evaluator = alondra.Evaluator;
const Handle = alondra.Handle;
const ResourceList = resource_list.ResourceList;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// One declared resource. The name of the field is the name of the function.
pub const Resource = Join(&.{ aws.Resource, coreweave.Resource });

/// A union with the fields of all the unions.
fn Join(comptime unions: []const type) type {
    var names: []const []const u8 = &.{};
    var types: []const type = &.{};
    for (unions) |Union| {
        for (@typeInfo(Union).@"union".fields) |field| {
            names = names ++ .{field.name};
            types = types ++ .{field.type};
        }
    }
    const Tag = @Enum(u16, .exhaustive, names, &std.simd.iota(u16, names.len));
    return @Union(.auto, Tag, names, types[0..names.len], &@splat(.{}));
}

/// Gives the files the functions and the types of the resources in the union `Resources`. The functions add to `resources`,
/// which must not move. `check_tags` checks the argument `tags` of each resource that has one,
/// when all the resources of the provider have the same rules for tags.
pub fn define(evaluator: *Evaluator, resources: *ResourceList, comptime Resources: type, comptime check_tags: ?fn (Scope, Tags) Error!void) Error!void {
    inline for (@typeInfo(Resources).@"union".fields) |field| {
        try evaluator.define_type(Handle(field.type));
        try evaluator.define_function(field.name, resources, Declaration(field.name, field.type, check_tags).add);
    }
}

fn Declaration(comptime function: []const u8, comptime Type: type, comptime check_tags: ?fn (Scope, Tags) Error!void) type {
    return struct {
        fn add(resources: *ResourceList, evaluator: *Evaluator, given: Type) Error!Handle(Type) {
            // Some defaults depend on another argument.
            const declared = if (@hasDecl(Type, "with_defaults")) given.with_defaults() else given;
            const scope: Scope = .{ .evaluator = evaluator, .resources = resources, .mistake = &resources.mistake, .function = function };
            try dique.check(scope, declared);
            if (check_tags) |check| if (@hasField(Type, "tags")) try check(scope, declared.tags);
            if (@hasDecl(Type, "check")) try declared.check(scope);
            return .{ .index = try resources.add(scope, @unionInit(Resource, function, declared)) };
        }
    };
}
