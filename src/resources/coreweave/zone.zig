//! The Availability Zones of CoreWeave, from https://docs.coreweave.com/platform/regions/all-availability-zones on
//! 2026-12-30. When CoreWeave opens a zone, add it here.
const std = @import("std");
const resource_list = @import("../resource_list.zig");

const ResourceList = resource_list.ResourceList;

pub const AvailabilityZone = enum {
    ATL2A,
    ATL4A,
    AUS1A,
    @"CA-EAST-01A",
    DFW1A,
    @"EU-NORTH-01A",
    @"EU-NORTH-02A",
    @"EU-NORTH-04A",
    @"EU-NORTH-05A",
    @"EU-SOUTH-01A",
    @"EU-SOUTH-03B",
    @"EU-SOUTH-04A",
    @"EU-WEST-01A",
    @"EU-WEST-02A",
    PDX2A,
    RDU1A,
    RNO2A,
    SBN1A,
    @"US-CENTRAL-01A",
    @"US-CENTRAL-02A",
    @"US-CENTRAL-03A",
    @"US-CENTRAL-04A",
    @"US-CENTRAL-05A",
    @"US-CENTRAL-06A",
    @"US-CENTRAL-07A",
    @"US-CENTRAL-08A",
    @"US-CENTRAL-08B",
    @"US-CENTRAL-09A",
    @"US-CENTRAL-10A",
    @"US-CENTRAL-11A",
    @"US-EAST-01A",
    @"US-EAST-02A",
    @"US-EAST-02B",
    @"US-EAST-03A",
    @"US-EAST-04A",
    @"US-EAST-04B",
    @"US-EAST-05A",
    @"US-EAST-06A",
    @"US-EAST-07A",
    @"US-EAST-08A",
    @"US-EAST-09A",
    @"US-EAST-10A",
    @"US-EAST-11A",
    @"US-EAST-12A",
    @"US-EAST-12B",
    @"US-EAST-13A",
    @"US-EAST-14A",
    @"US-EAST-15A",
    @"US-EAST-17A",
    @"US-EAST-18A",
    @"US-WEST-01A",
    @"US-WEST-02A",
    @"US-WEST-02B",
    @"US-WEST-03A",
    @"US-WEST-04A",
    @"US-WEST-05A",
    @"US-WEST-06A",
    @"US-WEST-07A",
    @"US-WEST-08A",
    @"US-WEST-09B",
    @"US-WEST-10A",

    /// Whether the zone can have a bucket.
    pub fn has_object_storage(zone: AvailabilityZone) bool {
        return object_storage_zones.contains(zone);
    }
};

const object_storage_zones: std.EnumSet(AvailabilityZone) = .initMany(&.{
    .@"CA-EAST-01A",
    .@"EU-NORTH-05A",
    .@"EU-SOUTH-03B",
    .@"EU-SOUTH-04A",
    .RNO2A,
    .@"US-CENTRAL-05A",
    .@"US-CENTRAL-06A",
    .@"US-CENTRAL-07A",
    .@"US-CENTRAL-08A",
    .@"US-CENTRAL-08B",
    .@"US-EAST-01A",
    .@"US-EAST-02A",
    .@"US-EAST-03A",
    .@"US-EAST-04A",
    .@"US-EAST-04B",
    .@"US-EAST-06A",
    .@"US-EAST-08A",
    .@"US-EAST-13A",
    .@"US-EAST-14A",
    .@"US-EAST-15A",
    .@"US-EAST-17A",
    .@"US-EAST-18A",
    .@"US-WEST-01A",
    .@"US-WEST-04A",
    .@"US-WEST-09B",
    .@"US-WEST-10A",
});

/// The zone of a resource for which `has_zone` is true. A resource without a field for it is in the zone of its parent.
pub fn zone_of(resources: *const ResourceList, declared: anytype) AvailabilityZone {
    return if (@hasField(@TypeOf(declared), "zone")) declared.zone else zone_of(resources, resources.parent_of(declared));
}

/// Whether `zone_of` knows the zone of a resource. Some resources of CoreWeave belong to the whole organization.
pub fn has_zone(comptime Type: type) bool {
    if (@hasField(Type, "zone")) return true;
    return @hasDecl(Type, "parent") and has_zone(resource_list.Parent(Type));
}

test "the zones with AI Object Storage" {
    try std.testing.expect(AvailabilityZone.@"US-EAST-04A".has_object_storage());
    try std.testing.expect(!AvailabilityZone.@"US-EAST-05A".has_object_storage());
}
