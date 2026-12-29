//! The regions of AWS, and the zones that each one can have.
//!
//! The regions are those of the AWS SDK for Go. The zones are those of the list of regions that AWS publishes, read on
//! 2026-12-29. When AWS opens a region or a zone, change this table. tools/aws_update.sh finds a new region, and no new
//! zone.
const std = @import("std");

/// A part of AWS with accounts and ARNs of its own. Each value has AWS's name, as in `arn:aws-cn:`.
pub const Partition = enum {
    aws,
    @"aws-cn",
    @"aws-eusc",
    @"aws-iso",
    @"aws-iso-b",
    @"aws-iso-e",
    @"aws-iso-f",
    @"aws-us-gov",

    /// The end of the name of each host. From the AWS SDK for Go too.
    pub fn dns_suffix(partition: Partition) []const u8 {
        return switch (partition) {
            .aws, .@"aws-us-gov" => "amazonaws.com",
            .@"aws-cn" => "amazonaws.com.cn",
            .@"aws-eusc" => "amazonaws.eu",
            .@"aws-iso" => "c2s.ic.gov",
            .@"aws-iso-b" => "sc2s.sgov.gov",
            .@"aws-iso-e" => "cloud.adc-e.uk",
            .@"aws-iso-f" => "csp.hci.ic.gov",
        };
    }
};

pub const Region = struct {
    name: []const u8,
    partition: Partition = .aws,
    /// The last letter that a zone of the region has. Null when the list of AWS does not say it. A letter before it can have no
    /// zone, and one account can have fewer zones. Only `DescribeAvailabilityZones` says which zones an account has.
    last_zone: ?u8 = 'c',

    /// Whether the letter, such as `a` of `us-east-1a`, is not after the last zone of the region.
    pub fn has_zone(region: Region, letter: u8) bool {
        return letter >= 'a' and letter <= (region.last_zone orelse 'z');
    }
};

pub const all = [_]Region{
    .{ .name = "af-south-1" },
    .{ .name = "ap-east-1" },
    .{ .name = "ap-east-2" },
    .{ .name = "ap-northeast-1", .last_zone = 'd' },
    .{ .name = "ap-northeast-2", .last_zone = 'd' },
    .{ .name = "ap-northeast-3" },
    .{ .name = "ap-south-1" },
    .{ .name = "ap-south-2" },
    .{ .name = "ap-southeast-1" },
    .{ .name = "ap-southeast-2" },
    .{ .name = "ap-southeast-3" },
    .{ .name = "ap-southeast-4" },
    .{ .name = "ap-southeast-5" },
    .{ .name = "ap-southeast-6" },
    .{ .name = "ap-southeast-7" },
    // It has three zones, and their letters are a, b and d.
    .{ .name = "ca-central-1", .last_zone = 'd' },
    .{ .name = "ca-west-1" },
    .{ .name = "eu-central-1" },
    .{ .name = "eu-central-2" },
    .{ .name = "eu-north-1" },
    .{ .name = "eu-south-1" },
    .{ .name = "eu-south-2" },
    .{ .name = "eu-west-1" },
    // AWS's list of regions says three zones, and its list of zone IDs has four.
    .{ .name = "eu-west-2", .last_zone = 'd' },
    .{ .name = "eu-west-3" },
    .{ .name = "il-central-1" },
    .{ .name = "me-central-1" },
    .{ .name = "me-south-1" },
    .{ .name = "me-west-1", .last_zone = null },
    .{ .name = "mx-central-1" },
    .{ .name = "sa-east-1" },
    .{ .name = "sa-west-1", .last_zone = null },
    .{ .name = "us-east-1", .last_zone = 'f' },
    .{ .name = "us-east-2" },
    .{ .name = "us-west-1" },
    .{ .name = "us-west-2", .last_zone = 'd' },
    .{ .name = "cn-north-1", .partition = .@"aws-cn", .last_zone = null },
    .{ .name = "cn-northwest-1", .partition = .@"aws-cn", .last_zone = null },
    .{ .name = "eusc-de-east-1", .partition = .@"aws-eusc", .last_zone = null },
    .{ .name = "us-iso-east-1", .partition = .@"aws-iso", .last_zone = null },
    .{ .name = "us-iso-west-1", .partition = .@"aws-iso", .last_zone = null },
    .{ .name = "us-isob-east-1", .partition = .@"aws-iso-b", .last_zone = null },
    .{ .name = "us-isob-west-1", .partition = .@"aws-iso-b", .last_zone = null },
    .{ .name = "eu-isoe-west-1", .partition = .@"aws-iso-e", .last_zone = null },
    .{ .name = "us-isof-east-1", .partition = .@"aws-iso-f", .last_zone = null },
    .{ .name = "us-isof-south-1", .partition = .@"aws-iso-f", .last_zone = null },
    .{ .name = "us-gov-east-1", .partition = .@"aws-us-gov", .last_zone = null },
    .{ .name = "us-gov-west-1", .partition = .@"aws-us-gov", .last_zone = null },
};

pub fn find(name: []const u8) ?Region {
    for (all) |region| {
        if (std.mem.eql(u8, region.name, name)) return region;
    }
    return null;
}

test "a region that AWS has, and one that it does not have" {
    try std.testing.expectEqual(Partition.aws, find("us-east-1").?.partition);
    try std.testing.expectEqual(Partition.@"aws-us-gov", find("us-gov-west-1").?.partition);
    for ([_][]const u8{ "", "us-east-3", "us-east-1a", "aws-global" }) |name| try std.testing.expectEqual(null, find(name));
}

test "the zones of a region" {
    const virginia = find("us-east-1").?;
    try std.testing.expect(virginia.has_zone('a') and virginia.has_zone('f'));
    try std.testing.expect(!virginia.has_zone('g') and !virginia.has_zone('A'));
    try std.testing.expect(!find("eu-west-1").?.has_zone('d'));
    try std.testing.expect(find("sa-west-1").?.has_zone('z'));
}
