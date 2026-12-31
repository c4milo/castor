//! What the files declared: the resources in their order, and the accounts and regions that hold them.
const std = @import("std");
const alondra = @import("alondra");
const aws_region = @import("aws").region;
const limits = @import("../limits.zig");
const Mistake = @import("../mistake.zig").Mistake;
const location = @import("location.zig");
const network = @import("network.zig");
const scope_module = @import("scope.zig");

const Allocator = std.mem.Allocator;
const Account = location.Account;
const Region = location.Region;
const Handle = alondra.Handle;
const Resource = @import("resource.zig").Resource;
const Scope = scope_module.Scope;
const Zone = @import("coreweave/zone.zig").AvailabilityZone;

/// The account and the region of a resource of AWS. The resources of IAM and Route 53 have no region.
pub const Location = struct {
    account: Handle(Account),
    region: ?Handle(Region) = null,
};

/// The index of a handle is a position in one of these lists. The strings and slices of the entries belong to the
/// evaluator, and stay valid until its `reset` or `deinit`.
pub const ResourceList = struct {
    accounts: std.ArrayList(Account),
    regions: std.ArrayList(Region),
    entries: std.ArrayList(Entry),
    /// What the check that failed knows about the mistake.
    mistake: Mistake = .{},

    pub const Entry = struct {
        resource: Resource,
        /// The calls that declared it. The innermost is the first.
        trace: alondra.StackTrace,

        /// The resource when it has this type, or null.
        pub fn as(entry: *const Entry, comptime Type: type) ?Type {
            const tag = @field(std.meta.Tag(Resource), function_of(Type));
            return if (entry.resource == tag) @field(entry.resource, @tagName(tag)) else null;
        }

        /// Fails because this earlier resource is the same one at AWS. `format` writes the fields that say so.
        pub fn refuse_same(entry: *const Entry, scope: Scope, comptime format: []const u8, arguments: anytype, comptime note: ?[]const u8) alondra.Error {
            const earlier = entry.trace.call(0).position;
            scope.mistake.headline.print("The {s} at {s}:{d}:{d} has the same " ++ format, .{ scope.function, earlier.file, earlier.line, earlier.column } ++ arguments);
            if (note) |text| scope.mistake.note.print("{s}", .{text});
            const end = if (note) |text| ". " ++ text else "";
            return scope.fail("{s}:{d}:{d} already declares one with the same " ++ format ++ end, .{ earlier.file, earlier.line, earlier.column } ++ arguments);
        }
    };

    pub fn init(gpa: Allocator) Allocator.Error!ResourceList {
        var accounts: std.ArrayList(Account) = try .initCapacity(gpa, limits.accounts_max);
        errdefer accounts.deinit(gpa);
        var regions: std.ArrayList(Region) = try .initCapacity(gpa, limits.regions_max);
        errdefer regions.deinit(gpa);
        return .{ .accounts = accounts, .regions = regions, .entries = try .initCapacity(gpa, limits.resources_max) };
    }

    pub fn deinit(list: *ResourceList, gpa: Allocator) void {
        list.accounts.deinit(gpa);
        list.regions.deinit(gpa);
        list.entries.deinit(gpa);
        list.* = undefined;
    }

    /// Forgets what the files declared, and keeps the memory.
    pub fn clear(list: *ResourceList) void {
        list.accounts.clearRetainingCapacity();
        list.regions.clearRetainingCapacity();
        list.entries.clearRetainingCapacity();
        list.mistake = .{};
    }

    /// Adds a resource, and returns its position.
    pub fn add(list: *ResourceList, scope: Scope, resource: Resource) alondra.Error!u32 {
        try list.refuse_duplicate(scope, resource);
        if (list.entries.items.len == limits.resources_max) return scope.fail("the files declare more than {d} resources", .{limits.resources_max});
        list.entries.appendAssumeCapacity(.{ .resource = resource, .trace = try scope.evaluator.capture_trace() });
        return @intCast(list.entries.items.len - 1);
    }

    /// What a handle of a file stands for: a resource, an account or a region.
    pub fn get(list: *const ResourceList, handle: anytype) Target(@TypeOf(handle)) {
        const Type = Target(@TypeOf(handle));
        if (Type == Account) return list.accounts.items[handle.index];
        if (Type == Region) return list.regions.items[handle.index];
        return @field(list.entries.items[handle.index].resource, function_of(Type));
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
                    if (entry.as(Type)) |declared| return declared;
                }
                return null;
            }
        };
    }

    /// The Availability Zone of a resource of CoreWeave for which `has_zone` is true. A resource without a field for it is
    /// in the zone of its parent.
    pub fn zone_of(list: *const ResourceList, declared: anytype) Zone {
        return if (@hasField(@TypeOf(declared), "zone")) declared.zone else list.zone_of(list.parent_of(declared));
    }

    pub fn location_of(list: *const ResourceList, declared: anytype) Location {
        const Type = @TypeOf(declared);
        if (comptime has_region(Type)) return .{ .account = list.get(declared.region).account, .region = declared.region };
        if (@hasField(Type, "account")) return .{ .account = declared.account };
        if (@hasDecl(Type, "parents")) {
            inline for (Type.parents) |name| {
                if (@field(declared, name)) |handle| return list.location_of(list.get(handle));
            }
            // The check of the type refuses a resource without a parent.
            unreachable;
        }
        return list.location_of(list.parent_of(declared));
    }

    /// The partition of AWS that has the account, as its regions say. castor takes `aws` for an account without a region.
    pub fn partition_of(list: *const ResourceList, account: Handle(Account)) aws_region.Partition {
        for (list.regions.items) |region| {
            if (region.account.index == account.index) return aws_region.find(region.name).?.partition;
        }
        return .aws;
    }

    pub fn vpc_of(list: *const ResourceList, declared: anytype) Handle(network.Vpc) {
        if (@hasField(@TypeOf(declared), "vpc")) return declared.vpc;
        return list.vpc_of(list.parent_of(declared));
    }

    /// What the field `parent` of the type names. All the elements of a list are in one VPC, so the first is enough.
    fn parent_of(list: *const ResourceList, declared: anytype) Parent(@TypeOf(declared)) {
        const value = @field(declared, @TypeOf(declared).parent);
        const parent = if (@typeInfo(@TypeOf(value)) == .pointer) value[0] else value;
        return if (@hasDecl(@TypeOf(parent), "is_handle")) list.get(parent) else parent;
    }

    /// castor could not tell two such resources apart at AWS.
    fn refuse_duplicate(list: *const ResourceList, scope: Scope, resource: Resource) alondra.Error!void {
        switch (resource) {
            inline else => |declared, tag| for (list.entries.items) |*entry| {
                if (entry.resource != tag) continue;
                if (!list.has_same_key(declared, @field(entry.resource, @tagName(tag)))) continue;
                const Type = @TypeOf(declared);
                return entry.refuse_same(scope, "{f}", .{KeyNames(Type){ .declared = declared }}, if (Type.key.ignores_case) "AWS ignores case" else null);
            },
        }
    }

    /// Whether two resources of one type are the same one for castor and at AWS.
    pub fn has_same_key(list: *const ResourceList, a: anytype, b: @TypeOf(a)) bool {
        const key = @TypeOf(a).key;
        inline for (key.fields) |name| {
            if (!is_equal(@field(a, name), @field(b, name), key.ignores_case)) return false;
        }
        // Only the key tells two resources without an account apart.
        if (comptime !has_account(@TypeOf(a))) return true;
        return key.is_global or std.meta.eql(list.location_of(a), list.location_of(b));
    }
};

/// Whether `location_of` knows the account of a resource. The functions of CoreWeave take no account.
pub fn has_account(comptime Type: type) bool {
    // Each type with `parents` is of AWS.
    if (has_region(Type) or @hasField(Type, "account") or @hasDecl(Type, "parents")) return true;
    return @hasDecl(Type, "parent") and has_account(Parent(Type));
}

/// Whether the field `region` of the type is a region of AWS. The one of an S3 endpoint at CoreWeave is a text.
fn has_region(comptime Type: type) bool {
    return @hasField(Type, "region") and @FieldType(Type, "region") == Handle(Region);
}

/// Whether `zone_of` knows the zone of a resource. Some resources of CoreWeave belong to the whole organization.
pub fn has_zone(comptime Type: type) bool {
    if (@hasField(Type, "zone")) return true;
    return @hasDecl(Type, "parent") and has_zone(Parent(Type));
}

/// The field that has the name of a resource, or null for a resource without one, such as a route.
pub fn name_field(comptime Type: type) ?[]const u8 {
    if (@hasDecl(Type, "name_field")) return Type.name_field;
    return if (@hasField(Type, "name")) "name" else null;
}

/// Whether two texts, two handles, two numbers or two enum values are equal, or both are null. Two lists are equal when
/// they have equal elements in the same order.
pub fn is_equal(a: anytype, b: @TypeOf(a), ignores_case: bool) bool {
    if (@typeInfo(@TypeOf(a)) == .optional) return is_equal(a orelse return b == null, b orelse return false, ignores_case);
    if (@TypeOf(a) == []const u8) return if (ignores_case) std.ascii.eqlIgnoreCase(a, b) else std.mem.eql(u8, a, b);
    if (@typeInfo(@TypeOf(a)) == .pointer) return is_equal_list(a, b, ignores_case);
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

/// The list in the key of a type whose name alone does not identify a resource, or null. Only a hosted zone has one: the VPCs
/// of a private zone.
pub fn key_list(comptime Type: type) ?[]const u8 {
    if (name_field(Type) == null) return null;
    for (Type.key.fields) |name| {
        const Field = @FieldType(Type, name);
        if (@typeInfo(Field) == .pointer and Field != []const u8) return name;
    }
    return null;
}

/// The type of what the field `parent` of a type names: a resource, or a record that names one.
fn Parent(comptime Type: type) type {
    const Field = @FieldType(Type, Type.parent);
    const Element = if (@typeInfo(Field) == .pointer) std.meta.Child(Field) else Field;
    return if (@hasDecl(Element, "is_handle")) Target(Element) else Element;
}

/// The type that an `alondra.Handle` stands for.
fn Target(comptime HandleType: type) type {
    if (HandleType == Handle(Account)) return Account;
    if (HandleType == Handle(Region)) return Region;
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
