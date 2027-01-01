//! Finds the resources that a file adopts. They have an ID in the file, and no tag of castor before the first apply.
const std = @import("std");
const adoption_module = @import("../adoption.zig");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const comparison_module = @import("comparison.zig");
const resource_state = @import("resource_state.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const resource_list = @import("../resource_list.zig");
const resource_reader = @import("resource_reader.zig");
const tagged_comparison = @import("tagged_comparison.zig");

const Handle = alondra.Handle;
const Region = location.Region;
const Selector = resource_reader.Selector;

/// Why castor cannot adopt a resource.
pub const RefusedAdoption = struct {
    /// The position in the `adoptions` of the `ResourceList`.
    index: usize,
    reason: Reason,

    pub const Reason = union(enum) {
        /// The region has no resource of the type with the ID.
        no_resource,
        /// The resource belongs to the account with this ID, which shares it. AWS does not show the tags of the owner.
        other_account: []const u8,
        /// The resource has a tag `castor:name` with this other name.
        other_name: []const u8,
        /// The resource belongs to this other project, and has this name there.
        other_project: struct { project: []const u8, name: []const u8 },
        /// The resource is the declared one with this name, which castor found by its name at AWS.
        other_declared: []const u8,
        /// The tag `castor:source` has the path of another file.
        other_file,
        /// The resource with this ID has the name already.
        other_id: []const u8,
    };
};

/// Compares each adopted resource of a type that no tag led to. `reader` is the `Reader` of comparison.zig, and has compared
/// the resources with a tag.
pub fn compare(reader: anytype, comptime Kind: type) !void {
    if (comptime !adoption_module.is_adoptable(Kind.Declared)) return;
    for (0..reader.resources.providers.aws.regions.items.len) |region_index| {
        const region: Handle(Region) = .{ .index = @intCast(region_index) };
        var group: Group(@TypeOf(reader), Kind) = .{ .reader = reader };
        for (reader.resources.adoptions.items, 0..) |adoption, index| {
            const declared = reader.resources.entries.items[adoption.index].as(Kind.Declared) orelse continue;
            if (reader.region_of(declared).index != region.index) continue;
            switch (reader.comparison.states.items[adoption.index]) {
                .missing => try group.add(region, index, adoption.id),
                // After the first apply, the tag leads to the resource, and the call does nothing.
                .found => |found| if (!std.mem.eql(u8, found.id.?, adoption.id)) return refuse(reader, index, .{ .other_id = found.id.? }),
                .not_compared => unreachable,
            }
        }
        try group.read(region);
    }
}

fn refuse(reader: anytype, index: usize, reason: RefusedAdoption.Reason) error{AdoptionRefused} {
    reader.comparison.refused_adoption = .{ .index = index, .reason = reason };
    return error.AdoptionRefused;
}

/// The account that owns a resource, when it is not the one of the region. Null for a type that AWS gives without an owner.
fn find_other_account(reader: anytype, actual: anytype, region: Handle(Region)) ?[]const u8 {
    if (!@hasField(@TypeOf(actual), "owner_id")) return null;
    const owner: []const u8 = actual.owner_id orelse return null;
    const account = reader.resources.get(reader.resources.get(region).account);
    return if (std.mem.eql(u8, owner, account.id)) null else owner;
}

/// Whether castor found another resource for a declared one. Two VPCs can have a security group with the same name.
fn is_found_elsewhere(state: comparison_module.State, id: []const u8) bool {
    return state == .found and !std.mem.eql(u8, state.found.id.?, id);
}

/// Why castor cannot adopt a resource as the declared one at `index`. Null when it can. A missing tag is no reason, because the next apply writes it.
fn find_refusal(reader: anytype, comptime Kind: type, actual: anytype, index: usize) !?RefusedAdoption.Reason {
    const declared = reader.resources.entries.items[index].as(Kind.Declared).?;
    if (find_other_account(reader, actual, reader.region_of(declared))) |owner| return .{ .other_account = try reader.keep(owner) };
    const tags = resource_reader.tags_of(Kind, actual);
    if (resource_reader.find_tag(tags, checks.castor_project_tag)) |found| {
        const is_same = if (reader.resources.project) |project| std.mem.eql(u8, found, project.name) else false;
        if (!is_same) return .{ .other_project = .{ .project = try reader.keep(found), .name = try reader.keep(tagged_comparison.name_of(Kind, actual)) } };
    }
    if (tagged_comparison.is_of_other_file(reader, Kind, actual)) return .other_file;
    if (resource_reader.find_tag(tags, checks.castor_name_tag)) |name| {
        return if (resource_list.is_equal(name, declared.name, Kind.Declared.key.ignores_case)) null else .{ .other_name = try reader.keep(name) };
    }
    // A person can have removed `castor:project` too, so the name at AWS counts without it.
    const name = tagged_comparison.name_of(Kind, actual);
    const named = tagged_comparison.find_declared(reader, Kind.Declared, reader.region_of(declared), name) orelse return null;
    if (named == index or is_found_elsewhere(reader.comparison.states.items[named], @field(actual, Kind.id))) return null;
    return .{ .other_declared = try reader.keep(name) };
}

/// Removes a resource of the project whose tag `castor:name` is missing. The search by tags did not know which one it is.
fn remove_undeclared(reader: anytype, comptime Kind: type, region: Handle(Region), id: []const u8) void {
    const undeclared = &reader.comparison.undeclared;
    for (undeclared.items, 0..) |resource, index| {
        if (resource.region.index == region.index and std.mem.eql(u8, resource.id, id) and std.mem.eql(u8, resource.function, comptime resource_list.function_of(Kind.Declared))) {
            _ = undeclared.orderedRemove(index);
            return;
        }
    }
}

/// The adoptions that one request asks for.
fn Group(comptime Reader: type, comptime Kind: type) type {
    return struct {
        reader: Reader,
        selectors: [limits.filter_values_max]Selector = undefined,
        /// The position of each one in the `adoptions` of the `ResourceList`.
        indexes: [limits.filter_values_max]usize = undefined,
        len: usize = 0,

        fn add(group: *@This(), region: Handle(Region), index: usize, id: []const u8) !void {
            if (group.len == group.selectors.len) try group.read(region);
            group.selectors[group.len] = .{ .id = id };
            group.indexes[group.len] = index;
            group.len += 1;
        }

        fn read(group: *@This(), region: Handle(Region)) !void {
            if (group.len == 0) return;
            const reader = group.reader;
            try resource_reader.read(reader, Kind, region, group.selectors[0..group.len], group);
            for (group.indexes[0..group.len]) |index| {
                const adoption = reader.resources.adoptions.items[index];
                if (reader.comparison.states.items[adoption.index] == .missing) return refuse(reader, index, .no_resource);
            }
            group.len = 0;
        }

        pub fn take(group: *@This(), match: anytype) !void {
            const reader = group.reader;
            if (resource_state.is_gone(Kind, match.actual)) return;
            const index = group.indexes[match.selector];
            const adoption = reader.resources.adoptions.items[index];
            const declared = reader.resources.entries.items[adoption.index].as(Kind.Declared).?;
            if (try find_refusal(reader, Kind, match.actual, adoption.index)) |reason| return refuse(reader, index, reason);
            remove_undeclared(reader, Kind, reader.region_of(declared), adoption.id);
            try comparison_module.compare_found(reader, Kind, adoption.index, match.actual);
        }
    };
}
