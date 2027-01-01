//! Where a request to a service goes. Most services have a host in each region. IAM has one for each partition.
const std = @import("std");
const limits = @import("limits.zig");
const region_module = @import("region");

const Partition = region_module.Partition;

pub const Error = error{UnknownRegion};
pub const HostBuffer = [limits.host_bytes_max]u8;

pub const Endpoint = struct {
    host: []const u8,
    /// The region in the signature.
    signing_region: []const u8,
};

/// `service` is one such as `ec2.service`. The host can be in `buffer`. `UnknownRegion`: the table of `region` does not have
/// the region.
pub fn resolve(buffer: *HostBuffer, comptime service: type, region_name: []const u8) Error!Endpoint {
    const region = region_module.find(region_name) orelse return error.UnknownRegion;
    if (comptime std.mem.eql(u8, service.endpoint_prefix, "iam")) return resolve_iam(buffer, service, region.partition);
    return .{ .host = regional_host(buffer, service, region), .signing_region = region.name };
}

fn regional_host(buffer: *HostBuffer, comptime service: type, region: region_module.Region) []const u8 {
    comptime std.debug.assert(service.endpoint_prefix.len <= limits.endpoint_prefix_bytes_max);
    return std.fmt.bufPrint(buffer, service.endpoint_prefix ++ ".{s}.{s}", .{ region.name, region.partition.dns_suffix() }) catch unreachable;
}

/// A region that each account of the partition has. An account must enable some of the other regions first.
pub fn home_region(partition: Partition) []const u8 {
    return switch (partition) {
        .aws => "us-east-1",
        .@"aws-cn" => "cn-north-1",
        .@"aws-eusc" => "eusc-de-east-1",
        .@"aws-iso" => "us-iso-east-1",
        .@"aws-iso-b" => "us-isob-east-1",
        .@"aws-iso-e" => "eu-isoe-west-1",
        .@"aws-iso-f" => "us-isof-south-1",
        .@"aws-us-gov" => "us-gov-west-1",
    };
}

fn resolve_iam(buffer: *HostBuffer, comptime service: type, partition: Partition) Endpoint {
    const signing_region = home_region(partition);
    const host = switch (partition) {
        .aws => "iam.amazonaws.com",
        .@"aws-us-gov" => "iam.us-gov.amazonaws.com",
        else => regional_host(buffer, service, region_module.find(signing_region).?),
    };
    return .{ .host = host, .signing_region = signing_region };
}

fn expect_endpoint(host: []const u8, signing_region: []const u8, comptime service: type, region_name: []const u8) !void {
    var buffer: HostBuffer = undefined;
    const endpoint = try resolve(&buffer, service, region_name);
    try std.testing.expectEqualStrings(host, endpoint.host);
    try std.testing.expectEqualStrings(signing_region, endpoint.signing_region);
}

test "a service with a host in each region" {
    const service = struct {
        const endpoint_prefix = "elasticloadbalancing";
    };
    try expect_endpoint("elasticloadbalancing.eu-west-1.amazonaws.com", "eu-west-1", service, "eu-west-1");
    try expect_endpoint("elasticloadbalancing.cn-north-1.amazonaws.com.cn", "cn-north-1", service, "cn-north-1");
    var buffer: HostBuffer = undefined;
    try std.testing.expectError(error.UnknownRegion, resolve(&buffer, service, "us-east-3"));
    for (region_module.all) |region| _ = try resolve(&buffer, service, region.name);
}

test "IAM has one endpoint for each partition" {
    const service = @import("iam/iam.zig").service;
    try expect_endpoint("iam.amazonaws.com", "us-east-1", service, "eu-west-1");
    try expect_endpoint("iam.us-gov.amazonaws.com", "us-gov-west-1", service, "us-gov-east-1");
    try expect_endpoint("iam.cn-north-1.amazonaws.com.cn", "cn-north-1", service, "cn-northwest-1");
    var buffer: HostBuffer = undefined;
    for (region_module.all) |region| {
        const endpoint = try resolve(&buffer, service, region.name);
        try std.testing.expectEqual(region.partition, region_module.find(endpoint.signing_region).?.partition);
    }
}
