//! Finds the types of EC2 resources that a comparison must list, so that castor sends no request for the others.
//!
//! One request, `DescribeTags`, gives the ID of each resource in a region that belongs to
//! the project of the files.
const std = @import("std");
const alondra = @import("alondra");
const aws = @import("aws");
const checks = @import("checks.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");

const Region = alondra.Handle(location.Region);

/// What the ID of a resource starts with, for each type that castor compares. AWS and moto agree on it, but moto has other
/// names than AWS for some types of a tag.
pub const IdPrefix = enum {
    acl,
    ami,
    cgw,
    dopt,
    eigw,
    eipalloc,
    eni,
    fl,
    i,
    igw,
    nat,
    pcx,
    pl,
    rtb,
    sg,
    snap,
    subnet,
    tgw,
    @"tgw-attach",
    @"tgw-rtb",
    vgw,
    vol,
    vpc,
    vpce,
    @"vpce-svc",
    vpn,

    /// Null for a type that castor does not compare.
    fn of(id: []const u8) ?IdPrefix {
        const end = std.mem.findScalarLast(u8, id, '-') orelse return null;
        return std.meta.stringToEnum(IdPrefix, id[0..end]);
    }
};

/// The types in one region that have a resource of the project.
pub const TaggedTypes = std.EnumSet(IdPrefix);

pub const Regions = std.StaticBitSet(limits.regions_max);

/// Asks each region for its tags, and fills `tagged_types` of the comparison. `reader` is the `Reader` of comparison.zig.
pub fn read(reader: anytype) !void {
    const results = &reader.comparison.tagged_types;
    for (0..reader.resources.providers.aws.regions.items.len) |index| {
        results.appendAssumeCapacity(.initEmpty());
        const project = reader.resources.project orelse continue;
        const region: Region = .{ .index = @intCast(index) };
        try reader.each_page(region, aws.ec2.DescribeTags{
            .filters = &.{ .{ .name = "key", .values = &.{checks.castor_project_tag} }, .{ .name = "value", .values = &.{project.name} } },
            .max_results = limits.page_tags_max,
        }, Page{ .types = &results.items[index] });
    }
}

const Page = struct {
    types: *TaggedTypes,

    pub fn take(page: Page, output: aws.ec2.DescribeTags.Output) !void {
        for (output.tags) |tag| {
            if (IdPrefix.of(tag.resource_id)) |prefix| page.types.insert(prefix);
        }
    }
};

/// The regions where the files declare a resource of the type, or where AWS has one of the project. `Kind` is one of the types
/// that `compare_tagged` of comparison.zig takes.
pub fn regions_of(reader: anytype, comptime Kind: type) Regions {
    var regions: Regions = .initEmpty();
    for (reader.comparison.tagged_types.items, 0..) |types, index| {
        if (types.contains(Kind.id_prefix)) regions.set(index);
    }
    for (reader.resources.entries.items) |entry| {
        if (entry.as(Kind.Declared)) |declared| regions.set(reader.region_of(declared).index);
    }
    return regions;
}

test "the prefix of an ID" {
    try std.testing.expectEqual(.i, IdPrefix.of("i-0123456789abcdef0"));
    try std.testing.expectEqual(.tgw, IdPrefix.of("tgw-0123456789abcdef0"));
    try std.testing.expectEqual(.@"tgw-rtb", IdPrefix.of("tgw-rtb-0123456789abcdef0"));
    for ([_][]const u8{ "", "i", "-", "key-0123456789abcdef0" }) |id| try std.testing.expectEqual(null, IdPrefix.of(id));
}
