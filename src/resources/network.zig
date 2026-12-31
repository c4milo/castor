//! Networks: `aws_vpc`, `aws_subnet`, `aws_internet_gateway` and `aws_vpc_gateway_attachment`.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const ipv4_block = @import("ipv4_block.zig");
const location = @import("location.zig");
const scope_module = @import("scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Ipv4Block = ipv4_block.Ipv4Block;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// This network, the loopback addresses, the link-local addresses and the multicast addresses.
const refused_blocks = [_][]const u8{ "0.0.0.0/8", "127.0.0.0/8", "169.254.0.0/16", "224.0.0.0/4" };

/// AWS::EC2::VPC
pub const Vpc = struct {
    name: []const u8,
    region: Handle(location.Region),
    cidr_block: []const u8,
    enable_dns_support: bool = true,
    enable_dns_hostnames: bool = false,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = scope_module.tag_name_rule,
        .cidr_block = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(vpc: Vpc, scope: Scope) Error!void {
        const own_block = try scope.check_network_block("cidr_block", vpc.cidr_block);
        for (refused_blocks) |text| {
            if (parse_checked(text).contains(own_block)) return scope.refuse("cidr_block", "{s} is inside {s}, which AWS does not allow", .{ vpc.cidr_block, text });
        }
        if (vpc.enable_dns_hostnames and !vpc.enable_dns_support) return scope.refuse("enable_dns_hostnames", "it needs enable_dns_support", .{});
    }

    /// The block of a VPC that passed its check.
    pub fn block(vpc: Vpc) Ipv4Block {
        return parse_checked(vpc.cidr_block);
    }
};

/// AWS::EC2::Subnet
pub const Subnet = struct {
    name: []const u8,
    vpc: Handle(Vpc),
    cidr_block: []const u8,
    availability_zone: []const u8,
    map_public_ip_on_launch: bool = false,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = scope_module.tag_name_rule,
        .cidr_block = Rule.custom,
        .availability_zone = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";

    pub fn check(subnet: Subnet, scope: Scope) Error!void {
        const own_block = try scope.check_network_block("cidr_block", subnet.cidr_block);
        const vpc = scope.resources.get(subnet.vpc);
        if (!vpc.block().contains(own_block)) return scope.refuse("cidr_block", "{s} is outside {s}, the block of the VPC {s}", .{ subnet.cidr_block, vpc.cidr_block, vpc.name });
        try scope.check_zone(subnet, subnet.availability_zone);
        var subnets = scope.resources.all(Subnet);
        while (subnets.next()) |other| {
            if (other.vpc.index != subnet.vpc.index) continue;
            const other_block = other.block();
            if (own_block.contains(other_block) or other_block.contains(own_block)) return scope.refuse("cidr_block", "{s} overlaps {s}, the block of the subnet {s}", .{ subnet.cidr_block, other.cidr_block, other.name });
        }
    }

    /// The block of a subnet that passed its check.
    pub fn block(subnet: Subnet) Ipv4Block {
        return parse_checked(subnet.cidr_block);
    }
};

/// AWS::EC2::InternetGateway
pub const InternetGateway = struct {
    name: []const u8,
    region: Handle(location.Region),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = scope_module.tag_name_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
};

/// AWS::EC2::VPCGatewayAttachment
pub const VpcGatewayAttachment = struct {
    vpc: Handle(Vpc),
    internet_gateway: Handle(InternetGateway),

    /// A VPC has at most one internet gateway.
    pub const key: Key = .{ .fields = &.{"vpc"} };
    pub const parent = "vpc";

    pub fn check(attachment: VpcGatewayAttachment, scope: Scope) Error!void {
        try scope.check_same_location(attachment, "internet_gateway", attachment.internet_gateway);
        const vpc = attached_vpc(scope, attachment.internet_gateway) orelse return;
        return scope.refuse("internet_gateway", "it is attached to the VPC {s} already", .{scope.resources.get(vpc).name});
    }

    /// The VPC that a gateway is attached to, or null when no earlier call attaches it.
    pub fn attached_vpc(scope: Scope, gateway: Handle(InternetGateway)) ?Handle(Vpc) {
        var attachments = scope.resources.all(VpcGatewayAttachment);
        while (attachments.next()) |attachment| {
            if (attachment.internet_gateway.index == gateway.index) return attachment.vpc;
        }
        return null;
    }
};

/// Reads a block that a check has parsed before.
fn parse_checked(text: []const u8) Ipv4Block {
    return Ipv4Block.parse(text) catch unreachable;
}

/// Refuses an elastic IP in a local zone or a Wavelength zone. An address works only in the zones of one network border
/// group. castor names no group, and then AWS takes the one with the availability zones of the region.
pub fn check_address_zone(scope: Scope, parameter: []const u8, handle: Handle(Subnet)) Error!void {
    const subnet = scope.resources.get(handle);
    if (is_in_availability_zone(scope, subnet)) return;
    return scope.refuse(parameter, "the subnet {s} is in {s}, and castor has no elastic IPs for a local zone or a Wavelength zone yet", .{ subnet.name, subnet.availability_zone });
}

/// Whether the zone of a subnet is an availability zone, and neither a local zone nor a Wavelength zone.
pub fn is_in_availability_zone(scope: Scope, subnet: Subnet) bool {
    // The name of an availability zone is that of its region and one letter.
    return subnet.availability_zone.len == scope.region_name_of(subnet).len + 1;
}

/// Refuses a list with two subnets in one zone.
pub fn check_one_subnet_per_zone(scope: Scope, list: []const u8, subnets: []const Handle(Subnet)) Error!void {
    for (subnets, 0..) |handle, index| {
        const subnet = scope.resources.get(handle);
        for (subnets[0..index]) |earlier| {
            const other = scope.resources.get(earlier);
            if (std.mem.eql(u8, other.availability_zone, subnet.availability_zone)) return scope.at(.{ .list = list, .index = index }).fail("{s} and {s} are both in {s}, and the list can have only one subnet for each availability zone", .{ other.name, subnet.name, subnet.availability_zone });
        }
    }
}

/// Refuses a resource with a public address in a VPC that no earlier call attaches to an internet gateway.
pub fn check_internet(scope: Scope, parameter: []const u8, declared: anytype) Error!void {
    const vpc = scope.resources.vpc_of(declared);
    var attachments = scope.resources.all(VpcGatewayAttachment);
    while (attachments.next()) |attachment| {
        if (attachment.vpc.index == vpc.index) return;
    }
    return scope.refuse(parameter, "the VPC {s} needs an earlier call of aws_vpc_gateway_attachment", .{scope.resources.get(vpc).name});
}
