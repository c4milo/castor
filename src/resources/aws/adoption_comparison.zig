//! Finds the resources that a file adopts. They have an ID in the file, and no tag `castor:name` before the first apply.
const std = @import("std");
const adoption_module = @import("../adoption.zig");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const comparison_module = @import("comparison.zig");
const resource_state = @import("resource_state.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const resource_reader = @import("resource_reader.zig");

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
        /// The resource has a tag `castor:name` with this other name.
        other_name: []const u8,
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
            if (resource_reader.find_tag(resource_reader.tags_of(Kind, match.actual), checks.castor_name_tag)) |name| {
                return refuse(reader, index, .{ .other_name = try reader.keep(name) });
            }
            try comparison_module.compare_found(reader, Kind, reader.resources.adoptions.items[index].index, match.actual);
        }
    };
}
