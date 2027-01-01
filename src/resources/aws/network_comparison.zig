//! Compares the resources of network.zig with those of AWS.
const cidr = @import("../../builtin/cidr.zig");
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const resource_state = @import("resource_state.zig");
const dhcp_options = @import("dhcp_options.zig");
const grouped_reader = @import("grouped_reader.zig");
const limits = @import("../../limits.zig");
const network = @import("network.zig");
const vpc_cidr_block = @import("vpc_cidr_block.zig");

const Differences = comparison.Differences;
const ec2 = aws.ec2;
const is_same_id = grouped_reader.is_same_id;
const Region = grouped_reader.Region;
const State = comparison.State;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    reader.set_missing(vpc_cidr_block.VpcCidrBlock);
    reader.set_missing(dhcp_options.VpcDhcpOptionsAssociation);
    try reader.compare_tagged(Vpc);
    try reader.compare_tagged(Subnet);
    try reader.compare_tagged(InternetGateway);
    try compare_attachments(reader);
    try reader.compare_tagged(EgressOnlyInternetGateway);
}

pub const Vpc = struct {
    pub const Declared = network.Vpc;
    pub const Describe = ec2.DescribeVpcs;
    pub const list = "vpcs";
    pub const id = "vpc_id";
    pub const id_prefix = .vpc;
    pub const id_filter = "vpc-id";

    pub fn compare(reader: anytype, differences: Differences, declared: network.Vpc, actual: anytype) !void {
        try differences.check_text("cidr_block", declared.cidr_block, actual.cidr_block, .replacement);
        // One answer has one attribute.
        const support = try describe_attribute(reader, declared.region, actual.vpc_id, .enableDnsSupport);
        try differences.check_boolean("enable_dns_support", declared.enable_dns_support, value_of(support.enable_dns_support), .in_place);
        const hostnames = try describe_attribute(reader, declared.region, actual.vpc_id, .enableDnsHostnames);
        try differences.check_boolean("enable_dns_hostnames", declared.enable_dns_hostnames, value_of(hostnames.enable_dns_hostnames), .in_place);
    }

    /// Compares the DHCP options and the other blocks that the files declare for the VPC.
    pub fn compare_parts(reader: anytype, index: usize, actual: anytype) !void {
        try compare_blocks(reader, index, actual);
        const association = reader.part_of(dhcp_options.VpcDhcpOptionsAssociation, index) orelse return;
        const differences = reader.comparison.new_differences();
        // A VPC always has this value: the ID of a set, or `default` for none.
        try differences.check_id("dhcp_options", reader.id_of(association.declared.dhcp_options), actual.dhcp_options_id, .in_place);
        association.state.* = .{ .found = .{ .id = null, .differences = differences.all() } };
    }

    /// AWS gives a block no tags, so castor does not list one that no file declares.
    fn compare_blocks(reader: anytype, index: usize, actual: anytype) !void {
        for (reader.resources.entries.items, reader.comparison.states.items) |entry, *state| {
            const declared = entry.as(vpc_cidr_block.VpcCidrBlock) orelse continue;
            if (declared.vpc.index != index) continue;
            const association_id = if (declared.cidr_block) |block| find_ipv4_association(actual, block) else find_ipv6_association(actual);
            if (association_id) |text| state.* = .{ .found = .{ .id = try reader.comparison.copy(text), .differences = &.{} } };
        }
    }

    fn find_ipv4_association(actual: anytype, block: []const u8) ?[]const u8 {
        for (actual.cidr_block_association_set) |association| {
            if (resource_state.is_in_use(association.cidr_block_state) and std.mem.eql(u8, association.cidr_block orelse continue, block)) return association.association_id;
        }
        return null;
    }

    /// The block that AWS chose. A VPC can also have one from a pool of the account, whose name is an ID.
    fn find_ipv6_association(actual: anytype) ?[]const u8 {
        for (actual.ipv6_cidr_block_association_set) |association| {
            if (resource_state.is_in_use(association.ipv6_cidr_block_state) and std.mem.eql(u8, association.ipv6_pool orelse "Amazon", "Amazon")) return association.association_id;
        }
        return null;
    }

    /// `region` is any value that `reader.call` takes.
    pub fn describe_attribute(reader: anytype, region: anytype, vpc_id: []const u8, attribute: anytype) !ec2.DescribeVpcAttribute.Output {
        return reader.call(region, ec2.DescribeVpcAttribute{ .vpc_id = vpc_id, .attribute = attribute }, reader.comparison.resource_answer);
    }

    pub fn value_of(attribute: anytype) ?bool {
        return (attribute orelse return null).value;
    }
};

pub const Subnet = struct {
    pub const Declared = network.Subnet;
    pub const Describe = ec2.DescribeSubnets;
    pub const list = "subnets";
    pub const id = "subnet_id";
    pub const id_prefix = .subnet;
    pub const failed_states: []const []const u8 = &.{ "failed", "failed-insufficient-capacity" };
    pub const id_filter = "subnet-id";
    pub const vpc_filter = "vpc-id";

    pub fn compare(reader: anytype, differences: Differences, declared: network.Subnet, actual: anytype) !void {
        try differences.check_id("vpc", reader.id_of(declared.vpc), actual.vpc_id, .replacement);
        try differences.check_text("cidr_block", declared.cidr_block, actual.cidr_block, .replacement);
        try differences.check_text("availability_zone", declared.availability_zone, actual.availability_zone, .replacement);
        try differences.check_boolean("map_public_ip_on_launch", declared.map_public_ip_on_launch, actual.map_public_ip_on_launch, .in_place);
        try compare_ipv6_block(differences, declared, actual);
        try differences.check_boolean("assign_ipv6_address_on_creation", declared.assign_ipv6_address_on_creation, actual.assign_ipv6_address_on_creation, .in_place);
    }

    fn compare_ipv6_block(differences: Differences, declared: network.Subnet, actual: anytype) !void {
        const field = "ipv6_cidr_block_index";
        const text = find_ipv6_block(actual) orelse {
            if (declared.ipv6_cidr_block_index != null) try differences.add(field, .none, .in_place);
            return;
        };
        const block = cidr.Block.parse_ipv6(text) catch return error.IncompleteAnswer;
        // A block of another size has no index. castor cannot declare it.
        if (block.prefix_length != 64) return differences.add(field, .{ .text = try differences.comparison.copy(text) }, .in_place);
        // The VPC has a /56 block, and the next 8 bits number its parts.
        const index = index_of(block);
        if (declared.ipv6_cidr_block_index != index) try differences.add(field, .{ .number = index }, .in_place);
    }

    /// The position of a /64 block in the /56 block of its VPC.
    pub fn index_of(block: cidr.Block) u8 {
        return @truncate(block.first_address.number >> 64);
    }

    /// A subnet has at most one IPv6 block.
    pub fn find_ipv6_block(actual: anytype) ?[]const u8 {
        for (actual.ipv6_cidr_block_association_set) |association| {
            if (resource_state.is_in_use(association.ipv6_cidr_block_state)) return association.ipv6_cidr_block;
        }
        return null;
    }
};

pub const InternetGateway = struct {
    pub const Declared = network.InternetGateway;
    pub const Describe = ec2.DescribeInternetGateways;
    pub const list = "internet_gateways";
    pub const id = "internet_gateway_id";
    pub const id_prefix = .igw;
    pub const id_filter = "internet-gateway-id";
    pub const vpc_filter = "attachment.vpc-id";

    /// A gateway has only its tags.
    pub fn compare(_: anytype, _: Differences, _: network.InternetGateway, _: anytype) !void {}
};

pub const EgressOnlyInternetGateway = struct {
    pub const Declared = network.EgressOnlyInternetGateway;
    pub const Describe = ec2.DescribeEgressOnlyInternetGateways;
    pub const ignores_tag_filter = true;
    pub const list = "egress_only_internet_gateways";
    pub const id = "egress_only_internet_gateway_id";
    pub const id_prefix = .eigw;

    pub fn compare(reader: anytype, differences: Differences, declared: network.EgressOnlyInternetGateway, actual: anytype) !void {
        try differences.check_optional_id("vpc", reader.id_of(declared.vpc), vpc_id_of(actual), .replacement);
    }

    pub fn vpc_id_of(actual: anytype) ?[]const u8 {
        for (actual.attachments) |attachment| {
            if (!resource_state.is_detached(attachment.state orelse "")) return attachment.vpc_id;
        }
        return null;
    }

    /// AWS has no filter for the VPC of such a gateway.
    pub fn is_in_vpc(actual: anytype, vpc_id: []const u8) bool {
        return std.mem.eql(u8, vpc_id_of(actual) orelse return false, vpc_id);
    }
};

/// An attachment has no tags and no ID. AWS lists it with its gateway. A VPC has at most one gateway of a type, and a gateway at
/// most one VPC, so another attachment of either one is in the way of the declared one.
fn compare_attachments(reader: anytype) !void {
    reader.set_missing(network.VpcGatewayAttachment);
    inline for (.{ internet_gateway_type, vpn_gateway_type }) |gateway_type| {
        inline for (.{ .vpc, .gateway }) |known_end| {
            const Group = AttachmentGroup(@TypeOf(reader), gateway_type, known_end);
            try grouped_reader.each_group(reader, network.VpcGatewayAttachment, limits.filter_values_max, Group{ .reader = reader });
        }
    }
}

/// A type of gateway that a VPC has at most one of. `field` is the one in the files, and `attachments` the one in the answer.
const GatewayType = struct {
    field: []const u8,
    Describe: type,
    attachments: []const u8,
    id_filter: []const u8,
};
const internet_gateway_type: GatewayType = .{ .field = "internet_gateway", .Describe = ec2.DescribeInternetGateways, .attachments = "attachments", .id_filter = "internet-gateway-id" };
const vpn_gateway_type: GatewayType = .{ .field = "vpn_gateway", .Describe = ec2.DescribeVpnGateways, .attachments = "vpc_attachments", .id_filter = "vpn-gateway-id" };

/// The end of an attachment whose ID castor sends. castor asks for the VPCs first.
const KnownEnd = enum { vpc, gateway };

/// Asks for the gateways of the declared VPCs, or for the declared gateways.
fn AttachmentGroup(comptime Reader: type, comptime gateway_type: GatewayType, comptime known_end: KnownEnd) type {
    return struct {
        reader: Reader,
        region: Region = undefined,

        const Group = @This();

        pub fn id_of(group: Group, declared: network.VpcGatewayAttachment, state: State) ?[]const u8 {
            const gateway = @field(declared, gateway_type.field) orelse return null;
            if (known_end == .vpc) return group.reader.id_of(declared.vpc);
            // The VPC has the declared gateway, which cannot have another VPC too.
            return if (is_same(state)) null else group.reader.id_of(gateway);
        }

        pub fn read(group: Group, region: Region, ids: []const []const u8) !void {
            const filter = if (known_end == .vpc) "attachment.vpc-id" else gateway_type.id_filter;
            const page: Group = .{ .reader = group.reader, .region = region };
            try group.reader.each_page(region, gateway_type.Describe{ .filters = &.{.{ .name = filter, .values = ids }} }, page);
        }

        pub fn take(page: Group, output: gateway_type.Describe.Output) !void {
            for (@field(output, gateway_type.field ++ "s")) |actual| {
                // A gateway can have an older attachment to another VPC.
                const vpc_id = attached_vpc_id(@field(actual, gateway_type.attachments)) orelse continue;
                const ends: Ends = .{ .vpc = vpc_id, .gateway = @field(actual, gateway_type.field ++ "_id") };
                try compare_ends(page.reader, page.region, gateway_type.field, known_end, ends);
            }
        }
    };
}

fn is_same(state: State) bool {
    return state == .found and state.found.differences.len == 0;
}

/// The IDs of an attachment, at AWS or in the files. An ID is null when AWS does not have the declared resource.
const Ends = struct {
    vpc: ?[]const u8,
    gateway: ?[]const u8,
};

/// Compares an attachment of AWS with each declared one that has the same known end. `field` is the one of the gateway.
fn compare_ends(reader: anytype, region: Region, comptime field: []const u8, comptime known_end: KnownEnd, actual: Ends) !void {
    for (reader.resources.entries.items, reader.comparison.states.items) |*entry, *state| {
        const attachment = entry.as(network.VpcGatewayAttachment) orelse continue;
        const gateway = @field(attachment, field) orelse continue;
        const declared: Ends = .{ .vpc = reader.id_of(attachment.vpc), .gateway = reader.id_of(gateway) };
        if (reader.region_of(attachment).index != region.index) continue;
        if (!is_same_id(@field(declared, @tagName(known_end)), @field(actual, @tagName(known_end)))) continue;
        const differences = if (state.* == .found) try reader.comparison.continue_differences(state.found) else reader.comparison.new_differences();
        // CloudFormation calls this an update, but no request of EC2 changes an attachment.
        switch (known_end) {
            .vpc => try differences.check_id(field, declared.gateway, actual.gateway, .replacement),
            .gateway => try differences.check_id("vpc", declared.vpc, actual.vpc, .replacement),
        }
        state.* = .{ .found = .{ .id = null, .differences = differences.all() } };
    }
}

/// The VPC of a gateway, or null when it has none. AWS leaves out the state of an attachment that is not in use.
pub fn attached_vpc_id(attachments: anytype) ?[]const u8 {
    for (attachments) |attachment| {
        const state = attachment.state orelse continue;
        if (!resource_state.is_detached(state)) return attachment.vpc_id;
    }
    return null;
}
