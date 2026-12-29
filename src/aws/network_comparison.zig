//! Compares the resources of network.zig with those of AWS.
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const network = @import("network.zig");

const Differences = comparison.Differences;
const ec2 = aws.ec2;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(Vpc);
    try reader.compare_tagged(Subnet);
    try reader.compare_tagged(InternetGateway);
    try compare_attachments(reader);
}

const Vpc = struct {
    pub const Declared = network.Vpc;
    pub const Describe = ec2.DescribeVpcs;
    pub const list = "vpcs";
    pub const id = "vpc_id";

    pub fn compare(reader: anytype, differences: Differences, declared: network.Vpc, actual: anytype) !void {
        try differences.check_text("cidr_block", declared.cidr_block, actual.cidr_block, .replacement);
        // One answer has one attribute.
        const support = try describe_attribute(reader, declared, actual.vpc_id, .enableDnsSupport);
        try differences.check_boolean("enable_dns_support", declared.enable_dns_support, value_of(support.enable_dns_support), .in_place);
        const hostnames = try describe_attribute(reader, declared, actual.vpc_id, .enableDnsHostnames);
        try differences.check_boolean("enable_dns_hostnames", declared.enable_dns_hostnames, value_of(hostnames.enable_dns_hostnames), .in_place);
    }

    fn describe_attribute(reader: anytype, declared: network.Vpc, vpc_id: []const u8, attribute: anytype) !ec2.DescribeVpcAttribute.Output {
        return reader.call(declared.region, ec2.DescribeVpcAttribute{ .vpc_id = vpc_id, .attribute = attribute }, reader.comparison.resource_answer);
    }

    fn value_of(attribute: anytype) ?bool {
        return (attribute orelse return null).value;
    }
};

const Subnet = struct {
    pub const Declared = network.Subnet;
    pub const Describe = ec2.DescribeSubnets;
    pub const list = "subnets";
    pub const id = "subnet_id";

    pub fn compare(reader: anytype, differences: Differences, declared: network.Subnet, actual: anytype) !void {
        try differences.check_id("vpc", reader.id_of(declared.vpc), actual.vpc_id, .replacement);
        try differences.check_text("cidr_block", declared.cidr_block, actual.cidr_block, .replacement);
        try differences.check_text("availability_zone", declared.availability_zone, actual.availability_zone, .replacement);
        try differences.check_boolean("map_public_ip_on_launch", declared.map_public_ip_on_launch, actual.map_public_ip_on_launch, .in_place);
    }
};

const InternetGateway = struct {
    pub const Declared = network.InternetGateway;
    pub const Describe = ec2.DescribeInternetGateways;
    pub const list = "internet_gateways";
    pub const id = "internet_gateway_id";

    /// A gateway has only its tags.
    pub fn compare(_: anytype, _: Differences, _: network.InternetGateway, _: anytype) !void {}
};

/// An attachment has no tags and no ID. AWS lists it with its gateway.
fn compare_attachments(reader: anytype) !void {
    reader.set_missing(network.VpcGatewayAttachment);
    for (reader.resources.entries.items, reader.comparison.states.items) |entry, *state| {
        const declared = entry.as(network.VpcGatewayAttachment) orelse continue;
        const differences = reader.comparison.new_differences();
        if (try compare_attachment(reader, differences, declared)) state.* = .{ .found = .{ .id = null, .differences = differences.all() } };
    }
}

/// Whether the VPC or the gateway has an attachment. A VPC has at most one gateway, and a gateway at most one VPC, so another
/// attachment of either one is in the way of the declared one.
fn compare_attachment(reader: anytype, differences: Differences, declared: network.VpcGatewayAttachment) !bool {
    const has_gateway = try compare_attached_gateway(reader, differences, declared);
    // The declared gateway cannot have another VPC too.
    if (has_gateway and differences.all().len == 0) return true;
    return try compare_attached_vpc(reader, differences, declared) or has_gateway;
}

/// Compares the gateway that the declared VPC has, and returns whether it has one.
fn compare_attached_gateway(reader: anytype, differences: Differences, declared: network.VpcGatewayAttachment) !bool {
    const vpc_id = reader.id_of(declared.vpc) orelse return false;
    const output = try reader.call(reader.region_of(declared), ec2.DescribeInternetGateways{
        .filters = &.{.{ .name = "attachment.vpc-id", .values = &.{vpc_id} }},
    }, reader.comparison.resource_answer);
    for (output.internet_gateways) |gateway| {
        if (attached_vpc_id(gateway) == null) continue;
        // CloudFormation calls this an update, but no request of EC2 changes an attachment.
        try differences.check_id("internet_gateway", reader.id_of(declared.internet_gateway), gateway.internet_gateway_id, .replacement);
        return true;
    }
    return false;
}

/// Compares the VPC that the declared gateway has, and returns whether it has one.
fn compare_attached_vpc(reader: anytype, differences: Differences, declared: network.VpcGatewayAttachment) !bool {
    const gateway_id = reader.id_of(declared.internet_gateway) orelse return false;
    const output = try reader.call(reader.region_of(declared), ec2.DescribeInternetGateways{ .internet_gateway_ids = &.{gateway_id} }, reader.comparison.resource_answer);
    // AWS refuses an ID that it does not have.
    if (output.internet_gateways.len == 0) return error.IncompleteAnswer;
    const vpc_id = attached_vpc_id(output.internet_gateways[0]) orelse return false;
    try differences.check_id("vpc", reader.id_of(declared.vpc), vpc_id, .replacement);
    return true;
}

/// The VPC of a gateway, or null when it has none. AWS leaves out the state of an attachment that is not in use.
fn attached_vpc_id(gateway: anytype) ?[]const u8 {
    for (gateway.attachments) |attachment| {
        const state = attachment.state orelse continue;
        if (!std.mem.eql(u8, state, "detaching") and !std.mem.eql(u8, state, "detached")) return attachment.vpc_id;
    }
    return null;
}
