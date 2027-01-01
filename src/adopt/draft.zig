//! The resources that `castor adopt` found, before it writes them as code. The code of a provider fills it.
//!
//! A resource names another one by its ID, because the names of the variables depend on all the resources. resolve.zig
//! chooses them.
const std = @import("std");
const limits = @import("../limits.zig");
const scope = @import("../resources/scope.zig");

const Allocator = std.mem.Allocator;

pub const Error = error{TooManyResults};

pub const Argument = struct { name: []const u8, value: Value };

pub const Value = union(enum) {
    text: []const u8,
    boolean: bool,
    number: i64,
    /// The variable with the region of the resource.
    region,
    /// The ID of another resource. The code declares it too, or has a `Lookup` for it.
    reference: []const u8,
    records: []const Record,
};

/// A value such as `Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0")`.
pub const Record = struct {
    function: []const u8,
    arguments: []const Argument,
};

pub const Tag = scope.Tags.Entry;

pub const Region = struct {
    name: []const u8,
    /// Why castor did not search the region, or null.
    refusal: ?[]const u8 = null,
    /// The variable in the code, such as `us_east_1`.
    variable: []const u8 = "",
};

pub const LeftOut = struct {
    reason: Reason,
    /// The text that goes with the reason. `Reason` says what it is.
    detail: []const u8 = "",
};

/// Why a resource is not in the code.
pub const Reason = enum {
    /// It has the tag `castor:project`, `castor:name` or `castor:source`. The detail is its name in the files, and `castor_project` its project.
    managed,
    /// Another tool or service made it and changes it. The detail names that owner.
    other_owner,
    /// It belongs to another account. The detail is the ID of that account.
    other_account,
    /// It is the default VPC of a region, or a subnet that AWS made in it.
    default_vpc,
    /// The route table that AWS makes with a VPC.
    main_route_table,
    /// The security group that AWS makes with a VPC.
    default_security_group,
    /// castor has no way to write one of its settings. The detail is a sentence about it.
    not_supported,
    /// It needs a resource that is not in the code, and castor has no data source for it here. The detail is the ID of that
    /// resource.
    needs,
    /// Another resource has the name that castor would find it by. The detail is the ID of that resource.
    same_name,
    /// Its rules lead to resources that name each other. The code can name only an earlier resource.
    cycle,
    /// A check of castor refuses it. The detail is the message.
    refused,
};

pub const Resource = struct {
    /// The function of its type, such as `aws.vpc`.
    function: []const u8,
    /// The place of its type in the code. A type comes after those that it names.
    rank: u8,
    /// The position in `Draft.regions`.
    region: u32,
    /// The ID at the provider. For a resource without one, the IDs and the block that identify it.
    id: []const u8,
    /// Whether the code needs a call of `adopt` for it. castor finds the other ones by what identifies them.
    needs_adopt: bool = false,
    /// Whether it changes the resources that it names, as an attachment does. castor changes nothing that it only looks up.
    changes_references: bool = false,
    /// The account that owns it, when the answer says it.
    owner: ?[]const u8 = null,
    /// The value of the tag `castor:project`.
    castor_project: ?[]const u8 = null,
    /// Null for a type without a name, such as a route.
    name: ?[]const u8 = null,
    /// Whether the provider has the name, so that castor cannot choose another one.
    has_fixed_name: bool = false,
    arguments: [arguments_max]Argument = undefined,
    arguments_len: usize = 0,
    tags: []const Tag = &.{},
    /// The reason that does not depend on the other resources. It stays for the whole run.
    refusal: ?LeftOut = null,
    /// Why the resource is not in the code. resolve.zig computes it again each time, from `refusal` and the other resources.
    left_out: ?LeftOut = null,
    /// The position of the resource that keeps this one out of the code. It is this one itself, unless its reason is `needs`.
    cause: usize = 0,
    /// How many others this one keeps out of the code.
    dependents: usize = 0,
    /// The variable in the code. Empty when no other line names the resource.
    variable: []const u8 = "",
    /// The lines of the code with the resource and with its call of `adopt`. The first line has the number 1.
    line: u32 = 0,
    adopt_line: u32 = 0,

    const arguments_max = 8;

    pub fn add(resource: *Resource, name: []const u8, value: Value) void {
        resource.arguments[resource.arguments_len] = .{ .name = name, .value = value };
        resource.arguments_len += 1;
    }

    /// Adds a boolean that is not the default of castor.
    pub fn add_boolean(resource: *Resource, name: []const u8, value: bool, default: bool) void {
        if (value != default) resource.add(name, .{ .boolean = value });
    }

    /// Leaves the resource out of the code for the whole run. The first reason counts.
    pub fn leave_out(resource: *Resource, reason: Reason, detail: []const u8) void {
        if (resource.refusal == null) resource.refusal = .{ .reason = reason, .detail = detail };
        resource.left_out = resource.refusal;
    }

    /// The IDs of the resources that this one names.
    pub fn references(resource: *const Resource) References {
        return .{ .resource = resource };
    }
};

pub const References = struct {
    resource: *const Resource,
    argument: usize = 0,
    record: usize = 0,

    pub fn next(references: *References) ?[]const u8 {
        while (references.argument < references.resource.arguments_len) {
            const value = references.resource.arguments[references.argument].value;
            if (value == .records and references.record < value.records.len) {
                const record = value.records[references.record];
                references.record += 1;
                if (find_reference(record)) |id| return id;
                continue;
            }
            references.argument += 1;
            references.record = 0;
            if (value == .reference) return value.reference;
        }
        return null;
    }

    /// A record names at most one resource.
    fn find_reference(record: Record) ?[]const u8 {
        for (record.arguments) |argument| {
            if (argument.value == .reference) return argument.value.reference;
        }
        return null;
    }
};

/// A resource that the code finds by its ID, because it refers to it and does not declare it.
pub const Lookup = struct {
    /// The function of its data source, such as `aws.data.vpc`.
    function: []const u8,
    id: []const u8,
    /// The position in `Draft.regions`.
    region: u32,
    variable: []const u8 = "",
    line: u32 = 0,
};

/// A setting of a resource that castor has no argument for.
pub const UndeclaredSetting = struct {
    /// The position in `Draft.resources`.
    resource: u32,
    /// The name of the provider, such as `instanceTenancy`.
    name: []const u8,
    value: []const u8,
};

/// `init` gives each list its full capacity, so that no list moves.
pub const Draft = struct {
    regions: std.ArrayList(Region) = .empty,
    resources: std.ArrayList(Resource) = .empty,
    /// The positions of the resources that are in the code, in the order of their lines.
    order: std.ArrayList(u32) = .empty,
    /// What the resources in `order` name and the code does not declare. resolve.zig fills it again each time.
    lookups: std.ArrayList(Lookup) = .empty,
    /// The IDs that a data source did not find. They stay for the whole run.
    unknown_ids: std.ArrayList([]const u8) = .empty,
    undeclared_settings: std.ArrayList(UndeclaredSetting) = .empty,
    records: std.ArrayList(Record) = .empty,
    /// The arguments of the records.
    arguments: std.ArrayList(Argument) = .empty,
    tags: std.ArrayList(Tag) = .empty,
    texts: std.ArrayList(u8) = .empty,

    const capacities = .{
        .regions = limits.regions_max,
        .resources = limits.resources_max,
        .order = limits.resources_max,
        .lookups = limits.adopt_lookups_max,
        .unknown_ids = limits.adopt_lookups_max,
        .undeclared_settings = limits.adopt_settings_max,
        .records = limits.different_security_group_rules_max,
        .arguments = limits.adopt_rule_arguments_max,
        .tags = limits.different_tags_max,
        .texts = limits.comparison_text_bytes_max,
    };

    pub fn init(gpa: Allocator) Allocator.Error!Draft {
        var draft: Draft = .{};
        errdefer draft.deinit(gpa);
        inline for (@typeInfo(Draft).@"struct".fields) |field| try @field(draft, field.name).ensureTotalCapacityPrecise(gpa, @field(capacities, field.name));
        return draft;
    }

    pub fn deinit(draft: *Draft, gpa: Allocator) void {
        inline for (@typeInfo(Draft).@"struct".fields) |field| @field(draft, field.name).deinit(gpa);
        draft.* = undefined;
    }

    /// Adds a resource. The pointer stays valid.
    pub fn add(draft: *Draft, resource: Resource) Error!*Resource {
        const added = draft.resources.addOneBounded() catch return error.TooManyResults;
        added.* = resource;
        added.id = try draft.copy(resource.id);
        return added;
    }

    pub fn add_undeclared_setting(draft: *Draft, resource: *const Resource, name: []const u8, value: []const u8) Error!void {
        const setting: UndeclaredSetting = .{ .resource = draft.index_of(resource), .name = try draft.copy(name), .value = try draft.copy(value) };
        draft.undeclared_settings.appendBounded(setting) catch return error.TooManyResults;
    }

    pub fn index_of(draft: *const Draft, resource: *const Resource) u32 {
        return @intCast(resource - draft.resources.items.ptr);
    }

    /// Finds a resource by its ID at the provider.
    pub fn find(draft: *const Draft, id: []const u8) ?*Resource {
        for (draft.resources.items) |*resource| {
            if (resource.needs_adopt and std.mem.eql(u8, resource.id, id)) return resource;
        }
        return null;
    }

    /// The resource with this ID, when the code declares it.
    pub fn find_declared(draft: *const Draft, id: []const u8) ?*Resource {
        const resource = draft.find(id) orelse return null;
        return if (resource.left_out == null) resource else null;
    }

    pub fn find_lookup(draft: *const Draft, id: []const u8) ?*Lookup {
        for (draft.lookups.items) |*lookup| {
            if (std.mem.eql(u8, lookup.id, id)) return lookup;
        }
        return null;
    }

    /// Forgets the resources from this position on.
    pub fn drop_from(draft: *Draft, start: usize) void {
        draft.resources.shrinkRetainingCapacity(start);
        while (draft.undeclared_settings.items.len > 0 and draft.undeclared_settings.getLast().resource >= start) _ = draft.undeclared_settings.pop();
    }

    pub fn copy(draft: *Draft, text: []const u8) Error![]const u8 {
        const start = draft.texts.items.len;
        draft.texts.appendSliceBounded(text) catch return error.TooManyResults;
        return draft.texts.items[start..];
    }

    pub fn print(draft: *Draft, comptime format: []const u8, arguments: anytype) Error![]const u8 {
        const start = draft.texts.items.len;
        draft.texts.printBounded(format, arguments) catch return error.TooManyResults;
        return draft.texts.items[start..];
    }
};

test "the references of a resource are those of its arguments and of its records" {
    var resource: Resource = .{ .function = "f", .rank = 0, .region = 0, .id = "a" };
    resource.add("vpc", .{ .reference = "vpc-1" });
    resource.add("ingress", .{ .records = &.{
        .{ .function = "Ingress", .arguments = &.{ .{ .name = "from_port", .value = .{ .number = 1 } }, .{ .name = "source", .value = .{ .reference = "sg-1" } } } },
        .{ .function = "Ingress", .arguments = &.{} },
        .{ .function = "Ingress", .arguments = &.{.{ .name = "source", .value = .{ .reference = "sg-2" } }} },
    } });
    resource.add("subnet", .{ .reference = "subnet-1" });
    var references = resource.references();
    for ([_][]const u8{ "vpc-1", "sg-1", "sg-2", "subnet-1" }) |id| try std.testing.expectEqualStrings(id, references.next().?);
    try std.testing.expectEqual(null, references.next());
}
