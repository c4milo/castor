//! What the files declared: the resources in their order, and what each provider keeps besides them.
const std = @import("std");
const alondra = @import("alondra");
const DependencyList = @import("dependency_list.zig").DependencyList;
const DiskList = @import("../disk_image.zig").DiskList;
const IsoImage = @import("../iso_image.zig").IsoImage;
const limits = @import("../limits.zig");
const MaskedTexts = @import("../builtin/mask.zig").MaskedTexts;
const Mistake = @import("../mistake.zig").Mistake;
const OciImage = @import("../oci_image.zig").OciImage;
const Project = @import("project.zig").Project;
const resource_module = @import("resource.zig");
const SecretList = @import("../builtin/encrypted_secret.zig").SecretList;
const scope_module = @import("scope.zig");

const Adoption = @import("adoption.zig").Adoption;
const Allocator = std.mem.Allocator;
const Handle = alondra.Handle;
const Providers = resource_module.Providers;
pub const Resource = resource_module.Resource;
const Scope = scope_module.Scope;

/// The index of the first data source in a handle. A smaller index is a position in `entries`.
pub const first_data_source: u32 = limits.resources_max;

/// A check that castor cannot do, because it needs a value of a data source.
pub const Unchecked = struct {
    /// The position of the resource in `entries`.
    resource: u32,
    /// The parameter that the check is about.
    parameter: []const u8,
    /// The position of the data source in the list of its provider.
    data_source: u32,
    /// The field of the data source that the check needs, or what AWS has around it, such as `internet_gateway`.
    needs: []const u8,
    reason: Reason,

    pub const Reason = enum {
        /// castor does the check after it has read the data sources.
        after_read,
        /// castor does not read it, so only AWS finds a mistake.
        not_read,
    };
};

/// The index of a handle is a position in one of these lists. The strings and slices of the entries belong to the
/// evaluator, and stay valid until its `reset` or `deinit`.
pub const ResourceList = struct {
    providers: Providers,
    entries: std.ArrayList(Entry),
    dependencies: DependencyList,
    /// The positions in `entries` of the resources whose type and name another resource also has.
    resources_with_repeated_name: std.StaticBitSet(limits.resources_max) = .initEmpty(),
    unchecked: std.ArrayList(Unchecked),
    /// What the files gave to `mask`.
    masked_texts: MaskedTexts,
    /// The disk images that the resources can name.
    disks: *DiskList,
    /// The resources that exist already and get their tag with the next apply.
    adoptions: std.ArrayList(Adoption),
    /// What the files gave to `encrypted_secret`.
    secrets: SecretList,
    /// The project that the files name.
    project: ?Project = null,
    /// What the check that failed knows about the mistake.
    mistake: Mistake = .{},

    pub const Entry = struct {
        resource: Resource,
        /// The calls that declared it. The innermost is the first.
        trace: alondra.StackTrace,
        /// The positions of the earlier resources that this one waits for, in their order.
        dependencies: []const u32,

        /// The resource when it has this type, or null.
        pub fn as(entry: *const Entry, comptime Type: type) ?Type {
            const tag = @field(std.meta.Tag(Resource), function_of(Type));
            return if (entry.resource == tag) @field(entry.resource, @tagName(tag)) else null;
        }

        /// Fails because this earlier resource is the same one at the provider. `format` writes the fields that say so.
        pub fn refuse_same(entry: *const Entry, scope: Scope, comptime format: []const u8, arguments: anytype, comptime note: ?[]const u8) alondra.Error {
            const earlier = entry.trace.call(0).position;
            scope.mistake.headline.print("The {s} at {s}:{d}:{d} has the same " ++ format, .{ scope.function, earlier.file, earlier.line, earlier.column } ++ arguments);
            if (note) |text| scope.mistake.note.print("{s}", .{text});
            const end = if (note) |text| ". " ++ text else "";
            return scope.fail("{s}:{d}:{d} already declares one with the same " ++ format ++ end, .{ earlier.file, earlier.line, earlier.column } ++ arguments);
        }
    };

    pub fn init(gpa: Allocator, disks: *DiskList) Allocator.Error!ResourceList {
        var providers: Providers = try .init(gpa);
        errdefer providers.deinit(gpa);
        var masked_texts: MaskedTexts = try .init(gpa);
        errdefer masked_texts.deinit(gpa);
        var dependencies: DependencyList = try .init(gpa);
        errdefer dependencies.deinit(gpa);
        var unchecked: std.ArrayList(Unchecked) = try .initCapacity(gpa, limits.unchecked_max);
        errdefer unchecked.deinit(gpa);
        var entries: std.ArrayList(Entry) = try .initCapacity(gpa, limits.resources_max);
        errdefer entries.deinit(gpa);
        var adoptions: std.ArrayList(Adoption) = try .initCapacity(gpa, limits.resources_max);
        errdefer adoptions.deinit(gpa);
        return .{ .providers = providers, .entries = entries, .dependencies = dependencies, .unchecked = unchecked, .masked_texts = masked_texts, .disks = disks, .adoptions = adoptions, .secrets = try .init(gpa) };
    }

    pub fn deinit(list: *ResourceList, gpa: Allocator) void {
        list.providers.deinit(gpa);
        list.entries.deinit(gpa);
        list.dependencies.deinit(gpa);
        list.unchecked.deinit(gpa);
        list.masked_texts.deinit(gpa);
        list.adoptions.deinit(gpa);
        list.secrets.deinit(gpa);
        list.* = undefined;
    }

    /// Forgets what the files declared, and keeps the memory.
    pub fn clear(list: *ResourceList) void {
        list.providers.clear();
        list.entries.clearRetainingCapacity();
        list.dependencies.clear();
        list.resources_with_repeated_name = .initEmpty();
        list.unchecked.clearRetainingCapacity();
        list.masked_texts.texts.clearRetainingCapacity();
        list.adoptions.clearRetainingCapacity();
        list.secrets.clear();
        list.project = null;
        list.mistake = .{};
    }

    /// Adds a resource that passed its checks, and returns its position. It waits for the resources that it names, and for
    /// those that its checks found.
    pub fn add(list: *ResourceList, scope: Scope, resource: Resource) alondra.Error!u32 {
        try list.refuse_duplicate(scope, resource);
        if (list.entries.items.len == limits.resources_max) return scope.fail("the files declare more than {d} resources", .{limits.resources_max});
        switch (resource) {
            inline else => |value| list.dependencies.add_handles(value),
        }
        const dependencies = list.dependencies.finish() orelse return scope.fail("the resources of the files have more than {d} dependencies in total", .{limits.dependencies_max});
        list.entries.appendAssumeCapacity(.{ .resource = resource, .trace = try scope.evaluator.capture_trace(), .dependencies = dependencies });
        list.mark_repeated_name();
        return @intCast(list.entries.items.len - 1);
    }

    /// If an earlier resource has the type and the name of the last one, marks both.
    fn mark_repeated_name(list: *ResourceList) void {
        const last = list.entries.items.len - 1;
        switch (list.entries.items[last].resource) {
            inline else => |added, tag| for (list.entries.items[0..last], 0..) |*entry, index| {
                if (entry.resource != tag) continue;
                if (!has_same_name(added, @field(entry.resource, @tagName(tag)))) continue;
                list.resources_with_repeated_name.set(index);
                list.resources_with_repeated_name.set(last);
            },
        }
    }

    /// Whether no other resource has the type and the name of this one. The handle is not that of a data source.
    pub fn has_unique_name(list: *const ResourceList, handle: anytype) bool {
        return !list.resources_with_repeated_name.isSet(handle.index);
    }

    /// What a handle of a file stands for: a resource, or what a provider keeps besides them, such as an account of AWS.
    /// For a type that can be a data source, this gives what castor knows of it.
    pub fn get(list: *const ResourceList, handle: anytype) Known(Target(@TypeOf(handle))) {
        const Type = Target(@TypeOf(handle));
        if (comptime Known(Type) == Type) return list.target_of(handle);
        if (handle.index >= first_data_source) return list.providers.get_data_source(list, Known(Type), handle.index - first_data_source);
        const from_file = list.declared(handle);
        var known: Known(Type) = undefined;
        inline for (@typeInfo(Known(Type)).@"struct".fields) |field| @field(known, field.name) = @field(from_file, field.name);
        return known;
    }

    /// What a handle that is no data source stands for, with all its values.
    pub fn target_of(list: *const ResourceList, handle: anytype) Target(@TypeOf(handle)) {
        const Type = Target(@TypeOf(handle));
        return if (comptime resource_module.is_resource(Type)) list.declared(handle) else list.providers.get(Type, handle.index);
    }

    /// The resource of a handle that is no data source.
    pub fn declared(list: *const ResourceList, handle: anytype) Target(@TypeOf(handle)) {
        return @field(list.entries.items[handle.index].resource, function_of(Target(@TypeOf(handle))));
    }

    /// The ID that a file gives the resource at this position with `adopt`, or null.
    pub fn adopted_id(list: *const ResourceList, index: usize) ?[]const u8 {
        for (list.adoptions.items) |adoption| {
            if (adoption.index == index) return adoption.id;
        }
        return null;
    }

    /// The resources of one type, in the order of the calls. The check of a resource sees only those before it.
    pub fn all(list: *const ResourceList, comptime Type: type) Iterator(Type) {
        return .{ .entries = list.entries.items };
    }

    pub fn Iterator(comptime Type: type) type {
        return struct {
            entries: []const Entry,
            index: usize = 0,

            pub fn next(iterator: *@This()) ?Type {
                while (iterator.index < iterator.entries.len) {
                    const entry = &iterator.entries[iterator.index];
                    iterator.index += 1;
                    if (entry.as(Type)) |found| return found;
                }
                return null;
            }

            /// The handle of the resource that `next` returned last.
            pub fn handle(iterator: *const @This()) Handle(Type) {
                return .{ .index = @intCast(iterator.index - 1) };
            }
        };
    }

    /// What the field `parent` of the type names. The first element of a list is enough: all of them have the same
    /// account and region, and the same VPC when a check needs it.
    pub fn parent_of(list: *const ResourceList, child: anytype) Parent(@TypeOf(child)) {
        const value = @field(child, @TypeOf(child).parent);
        const parent = if (@typeInfo(@TypeOf(value)) == .pointer) value[0] else value;
        return if (@hasDecl(@TypeOf(parent), "is_handle")) list.get(parent) else parent;
    }

    /// castor could not tell two such resources apart at the provider.
    fn refuse_duplicate(list: *const ResourceList, scope: Scope, resource: Resource) alondra.Error!void {
        switch (resource) {
            inline else => |added, tag| for (list.entries.items) |*entry| {
                if (entry.resource != tag) continue;
                if (!list.has_same_key(added, @field(entry.resource, @tagName(tag)))) continue;
                const Type = @TypeOf(added);
                return entry.refuse_same(scope, "{f}", .{KeyNames(Type){ .declared = added }}, if (Type.key.ignores_case) comptime resource_module.provider_of(Type).title() ++ " ignores case" else null);
            },
        }
    }

    /// Whether two resources of one type are the same one for castor and at the provider.
    pub fn has_same_key(list: *const ResourceList, a: anytype, b: @TypeOf(a)) bool {
        const key = @TypeOf(a).key;
        inline for (key.fields) |name| {
            if (!is_equal(@field(a, name), @field(b, name), key.ignores_case)) return false;
        }
        return key.is_global or resource_module.has_same_place(list, a, b);
    }
};

/// The field that has the name of a resource, or null for a resource without one, such as a route.
pub fn name_field(comptime Type: type) ?[]const u8 {
    if (@hasDecl(Type, "name_field")) return Type.name_field;
    return if (@hasField(Type, "name")) "name" else null;
}

fn has_same_name(a: anytype, b: @TypeOf(a)) bool {
    const field = comptime name_field(@TypeOf(a));
    return if (field) |name| std.mem.eql(u8, @field(a, name), @field(b, name)) else false;
}

/// Whether two texts, two handles, two numbers or two enum values are equal, or both are null. Two lists are equal when
/// they have equal elements in the same order. Two OCI images are equal when they have the same digest, and two ISO images when they
/// have the same name.
pub fn is_equal(a: anytype, b: @TypeOf(a), ignores_case: bool) bool {
    if (@typeInfo(@TypeOf(a)) == .optional) return is_equal(a orelse return b == null, b orelse return false, ignores_case);
    if (@TypeOf(a) == []const u8) return if (ignores_case) std.ascii.eqlIgnoreCase(a, b) else std.mem.eql(u8, a, b);
    if (@typeInfo(@TypeOf(a)) == .pointer) return is_equal_list(a, b, ignores_case);
    if (@TypeOf(a) == OciImage) return std.mem.eql(u8, a.digest, b.digest);
    if (@TypeOf(a) == IsoImage) return std.mem.eql(u8, a.name, b.name);
    if (@typeInfo(@TypeOf(a)) == .@"struct") return a.index == b.index;
    return a == b;
}

fn is_equal_list(a: anytype, b: @TypeOf(a), ignores_case: bool) bool {
    if (a.len != b.len) return false;
    for (a, b) |item, other| {
        if (!is_equal(item, other, ignores_case)) return false;
    }
    return true;
}

/// Writes the names of the key's fields, without those that are null or empty.
fn KeyNames(comptime Type: type) type {
    return struct {
        declared: Type,

        pub fn format(names: @This(), writer: *std.Io.Writer) std.Io.Writer.Error!void {
            var separator: []const u8 = "";
            inline for (Type.key.fields) |name| {
                const value = @field(names.declared, name);
                const has_value = switch (@typeInfo(@TypeOf(value))) {
                    .optional => value != null,
                    .pointer => value.len > 0,
                    else => true,
                };
                if (has_value) {
                    try writer.print("{s}{s}", .{ separator, name });
                    separator = " and ";
                }
            }
        }
    };
}

/// The type of what the field `parent` of a type names: a resource, or a record that names one.
pub fn Parent(comptime Type: type) type {
    const Field = @FieldType(Type, Type.parent);
    const Element = if (@typeInfo(Field) == .pointer) std.meta.Child(Field) else Field;
    return if (@hasDecl(Element, "is_handle")) Known(Target(Element)) else Element;
}

/// What castor knows of a resource of this type. It is another type when the resource can be a data source, whose values
/// castor can have unread.
pub fn Known(comptime Type: type) type {
    return if (@hasDecl(Type, "Known")) Type.Known else Type;
}

/// The type that an `alondra.Handle` stands for.
pub fn Target(comptime HandleType: type) type {
    for (Providers.types) |Type| {
        if (HandleType == Handle(Type)) return Type;
    }
    for (@typeInfo(Resource).@"union".fields) |field| {
        if (HandleType == Handle(field.type)) return field.type;
    }
    @compileError("no resource has " ++ @typeName(HandleType));
}

pub fn function_of(comptime Type: type) []const u8 {
    for (@typeInfo(Resource).@"union".fields) |field| {
        if (field.type == Type) return field.name;
    }
    @compileError(@typeName(Type) ++ " is no resource");
}
