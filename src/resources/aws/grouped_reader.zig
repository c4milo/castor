//! Asks EC2 about many declared resources with one request, for the parts that no tag leads to.
const std = @import("std");
const alondra = @import("alondra");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const State = @import("comparison.zig").State;

pub const Region = alondra.Handle(location.Region);

/// Calls `context.read(region, ids)` with the IDs of the resources of type `Declared` in one region, `ids_max` at a time.
/// `context` also has this method, which gives the ID that castor asks for, or null to leave out the resource:
///
/// `fn id_of(context, declared: Declared, state: State) ?[]const u8`
///
/// Two resources can have the same ID. `reader` is the `Reader` of comparison.zig.
pub fn each_group(reader: anytype, comptime Declared: type, comptime ids_max: usize, context: anytype) !void {
    comptime std.debug.assert(ids_max <= limits.filter_values_max);
    for (0..reader.resources.providers.aws.regions.items.len) |region_index| {
        const region: Region = .{ .index = @intCast(region_index) };
        var ids: [ids_max][]const u8 = undefined;
        var len: usize = 0;
        for (reader.resources.entries.items, reader.comparison.states.items) |*entry, state| {
            const declared = entry.as(Declared) orelse continue;
            if (reader.region_of(declared).index != region.index) continue;
            if (len == ids.len) {
                try context.read(region, ids[0..len]);
                len = 0;
            }
            ids[len] = context.id_of(declared, state) orelse continue;
            len += 1;
        }
        if (len > 0) try context.read(region, ids[0..len]);
    }
}

/// Whether two IDs are the same. AWS does not have a resource whose ID is null.
pub fn is_same_id(declared: ?[]const u8, actual: ?[]const u8) bool {
    return std.mem.eql(u8, declared orelse return false, actual orelse return false);
}
