//! The resources of all providers together. The folders `aws/`, `coreweave/` and `redfish/` each hold those of one provider. Of the
//! files directly in `src/resources/`, only this one imports from them.
const std = @import("std");
const alondra = @import("alondra");
const aws = @import("aws/aws.zig");
const aws_data_source = @import("aws/data_source.zig");
const aws_data_source_checks = @import("aws/data_source_checks.zig");
const aws_location = @import("aws/location.zig");
const coreweave = @import("coreweave/coreweave.zig");
const coreweave_zone = @import("coreweave/zone.zig");
const dique = @import("dique");
const redfish = @import("redfish/redfish.zig");
const resource_list = @import("resource_list.zig");
const scope_module = @import("scope.zig");

const Allocator = std.mem.Allocator;
const Error = alondra.Error;
const Evaluator = alondra.Evaluator;
const Handle = alondra.Handle;
const ResourceList = resource_list.ResourceList;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// One declared resource. The name of the field is the name of the function.
pub const Resource = Join(std.enums.values(Provider));

pub const Provider = enum {
    aws,
    coreweave,
    redfish,

    /// The name for a message.
    pub fn title(provider: Provider) []const u8 {
        return switch (provider) {
            .aws => "AWS",
            .coreweave => "CoreWeave",
            .redfish => "Redfish",
        };
    }

    /// The start of the name of each function: the module that has it, if any.
    fn function_prefix(comptime provider: Provider) []const u8 {
        return switch (provider) {
            .aws, .redfish => @tagName(provider) ++ ".",
            .coreweave => "",
        };
    }

    fn Resources(comptime provider: Provider) type {
        return switch (provider) {
            .aws => aws.Resource,
            .coreweave => coreweave.Resource,
            .redfish => redfish.Resource,
        };
    }
};

/// The provider of a type of resources.
pub fn provider_of(comptime Type: type) Provider {
    @setEvalBranchQuota(10_000);
    for (std.enums.values(Provider)) |provider| {
        if (has_type(provider.Resources(), Type)) return provider;
    }
    @compileError(@typeName(Type) ++ " is no resource");
}

/// The name `aws.vpc` for `aws_vpc`, which other tools use. Null when castor has no such function for a resource.
pub fn name_in_module(name: []const u8) ?[]const u8 {
    const module, const member = std.mem.cut(u8, name, "_") orelse return null;
    return find_in_module(std.meta.stringToEnum(Provider, module) orelse return null, member);
}

/// The full name `aws.vpc` for `vpc`, or null when the module of the provider has no such function for a resource.
pub fn find_in_module(provider: Provider, wanted: []const u8) ?[]const u8 {
    return for ([_][]const u8{ "aws.account", "aws.region" } ++ comptime std.meta.fieldNames(Resource)) |known| {
        const module, const member = std.mem.cut(u8, known, ".") orelse continue;
        if (std.mem.eql(u8, module, @tagName(provider)) and std.mem.eql(u8, member, wanted)) break known;
    } else null;
}

pub fn is_resource(comptime Type: type) bool {
    return has_type(Resource, Type);
}

fn has_type(comptime Union: type, comptime Type: type) bool {
    for (@typeInfo(Union).@"union".fields) |field| {
        if (field.type == Type) return true;
    }
    return false;
}

/// What the files declare besides resources, for each provider: the accounts and the regions of AWS.
pub const Providers = struct {
    aws: aws_location.Locations,

    /// The types that a handle can stand for, besides the resources.
    pub const types = aws_location.Locations.types;

    pub fn init(gpa: Allocator) Allocator.Error!Providers {
        return .{ .aws = try .init(gpa) };
    }

    pub fn deinit(providers: *Providers, gpa: Allocator) void {
        providers.aws.deinit(gpa);
        providers.* = undefined;
    }

    pub fn clear(providers: *Providers) void {
        providers.aws.clear();
    }

    pub fn get(providers: *const Providers, comptime Type: type, index: u32) Type {
        return providers.aws.get(Type, index);
    }

    /// What castor knows of a data source.
    pub fn get_data_source(providers: *const Providers, resources: *const ResourceList, comptime Known: type, index: u32) Known {
        return providers.aws.get_data_source(resources, Known, index);
    }
};

/// Where a provider has a resource.
pub const Place = union(enum) {
    aws: aws_location.Location,
    coreweave: coreweave_zone.AvailabilityZone,
};

/// The place of a resource, or null for one of a whole organization of CoreWeave, and for one of Redfish, which has no regions.
pub fn place_of(resources: *const ResourceList, declared: anytype) ?Place {
    const Type = @TypeOf(declared);
    return switch (comptime provider_of(Type)) {
        .aws => .{ .aws = aws_location.of(resources, declared) },
        .coreweave => if (comptime coreweave_zone.has_zone(Type)) .{ .coreweave = coreweave_zone.zone_of(resources, declared) } else null,
        .redfish => null,
    };
}

/// Whether two resources of one type have the same account and region at AWS. This is always true for CoreWeave: its
/// functions take no account, and a type whose name is unique only in a zone has `zone` in its key.
pub fn has_same_place(resources: *const ResourceList, a: anytype, b: @TypeOf(a)) bool {
    return switch (comptime provider_of(@TypeOf(a))) {
        .aws => std.meta.eql(aws_location.of(resources, a), aws_location.of(resources, b)),
        .coreweave, .redfish => true,
    };
}

/// A union with the fields of the unions of all the providers. The name of each field is the full name of a function.
fn Join(comptime providers: []const Provider) type {
    var names: []const []const u8 = &.{};
    var types: []const type = &.{};
    for (providers) |provider| {
        for (@typeInfo(provider.Resources()).@"union".fields) |field| {
            names = names ++ .{provider.function_prefix() ++ field.name};
            types = types ++ .{field.type};
        }
    }
    const Tag = @Enum(u16, .exhaustive, names, &std.simd.iota(u16, names.len));
    return @Union(.auto, Tag, names, types[0..names.len], &@splat(.{}));
}

/// Gives the files the functions and the types of the resources in the union `Resources`. The functions add to `resources`,
/// which must not move. Each function has the name of its field.
pub fn define(evaluator: *Evaluator, resources: *ResourceList, comptime Resources: type) Error!void {
    try define_types(evaluator, Resources);
    inline for (@typeInfo(Resources).@"union".fields) |field| {
        try evaluator.define_function(field.name, resources, Declaration(field.name, field.type, null).add);
    }
}

/// Lets annotations name the types of the resources in the union `Resources`.
pub fn define_types(evaluator: *Evaluator, comptime Resources: type) Error!void {
    inline for (@typeInfo(Resources).@"union".fields) |field| try evaluator.define_type(Handle(field.type));
}

/// The type of the members of a module, for `alondra.create_module`: `members`, and a function for each resource of the
/// provider. `check_tags`, if any, checks the argument `tags` of each resource that has one.
pub fn WithDeclarations(comptime members: anytype, comptime provider: Provider, comptime check_tags: ?fn (Scope, Tags) Error!void) type {
    @setEvalBranchQuota(10_000);
    const Attributes = std.builtin.Type.StructField.Attributes;
    var names: []const []const u8 = &.{};
    var types: []const type = &.{};
    var attributes: []const Attributes = &.{};
    for (@typeInfo(@TypeOf(members)).@"struct".fields) |field| {
        names = names ++ .{field.name};
        types = types ++ .{field.type};
        attributes = attributes ++ .{Attributes{ .@"comptime" = true, .default_value_ptr = field.default_value_ptr }};
    }
    for (@typeInfo(provider.Resources()).@"union".fields) |field| {
        const add = Declaration(provider.function_prefix() ++ field.name, field.type, check_tags).add;
        names = names ++ .{field.name};
        types = types ++ .{@TypeOf(add)};
        attributes = attributes ++ .{Attributes{ .@"comptime" = true, .default_value_ptr = &add }};
    }
    return @Struct(.auto, null, names, types[0..names.len], attributes[0..names.len]);
}

fn Declaration(comptime function: []const u8, comptime Type: type, comptime check_tags: ?fn (Scope, Tags) Error!void) type {
    return struct {
        fn add(resources: *ResourceList, evaluator: *Evaluator, given: Type) Error!Handle(Type) {
            // Some defaults depend on another argument.
            const with_defaults = if (@hasDecl(Type, "with_defaults")) given.with_defaults() else given;
            const scope: Scope = .init(resources, evaluator, function);
            const declared = if (comptime provider_of(Type) == .aws) try aws_data_source.resolve(scope, with_defaults) else with_defaults;
            try dique.check(scope, declared);
            if (check_tags) |check| if (@hasField(Type, "tags")) try check(scope, declared.tags);
            if (@hasDecl(Type, "check")) try declared.check(scope);
            if (@hasDecl(Type, "owner_parameters")) try aws_data_source_checks.check_owners(scope, declared, Type.owner_parameters);
            return .{ .index = try resources.add(scope, @unionInit(Resource, function, declared)) };
        }
    };
}
