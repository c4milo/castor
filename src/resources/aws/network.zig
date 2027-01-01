//! Networks: `aws_vpc`, `aws_subnet`, and the gateways to the internet. vpc_cidr_block.zig has more blocks for a VPC.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const data_source_checks = @import("data_source_checks.zig");
const dique = @import("dique");
const ipv4_block = @import("../ipv4_block.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const resource_list = @import("../resource_list.zig");
const scope_module = @import("../scope.zig");
const vpc_cidr_block = @import("vpc_cidr_block.zig");
const vpn = @import("vpn.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Ipv4Block = ipv4_block.Ipv4Block;
const Key = scope_module.Key;
const Rule = dique.Rule;
const ResourceList = resource_list.ResourceList;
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

    pub const Known = data_source.KnownVpc;
    pub const rules = .{
        .name = checks.tag_name_rule,
        .cidr_block = Rule.custom,
    };

    pub const id_rule = checks.id_rule("vpc-");
    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(vpc: Vpc, scope: Scope) Error!void {
        _ = try check_vpc_block(scope, vpc.cidr_block);
        if (vpc.enable_dns_hostnames and !vpc.enable_dns_support) return scope.refuse("enable_dns_hostnames", "it needs enable_dns_support", .{});
    }
};

/// Checks one IPv4 block of a VPC, the first one or another one.
pub fn check_vpc_block(scope: Scope, text: []const u8) Error!Ipv4Block {
    const block = try checks.check_network_block(scope, "cidr_block", text);
    for (refused_blocks) |refused| {
        if (parse_checked(refused).contains(block)) return scope.refuse("cidr_block", "{s} is inside {s}, which AWS does not allow", .{ text, refused });
    }
    return block;
}

/// AWS::EC2::Subnet
pub const Subnet = struct {
    name: []const u8,
    vpc: Handle(Vpc),
    cidr_block: []const u8,
    availability_zone: []const u8,
    map_public_ip_on_launch: bool = false,
    /// Which /64 block the subnet gets of the /56 block that AWS gives the VPC. The first one has the index 0. No file can
    /// name the block itself, because AWS chooses it.
    ipv6_cidr_block_index: ?u32 = null,
    assign_ipv6_address_on_creation: bool = false,
    tags: Tags = scope_module.no_tags,

    pub const Known = data_source.KnownSubnet;
    pub const rules = .{
        .name = checks.tag_name_rule,
        .cidr_block = Rule.custom,
        .availability_zone = Rule.custom,
        .ipv6_cidr_block_index = Rule{ .range = limits.subnet_ipv6_cidr_block_index },
    };

    pub const id_rule = checks.id_rule("subnet-");
    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";
    /// In a shared VPC, AWS lets only the owner make it.
    pub const owner_parameters = .{"vpc"};

    pub fn check(subnet: Subnet, scope: Scope) Error!void {
        const own_block = try checks.check_network_block(scope, "cidr_block", subnet.cidr_block);
        try subnet.check_inside_vpc(scope, own_block);
        try checks.check_zone(scope, subnet, subnet.availability_zone);
        if (subnet.ipv6_cidr_block_index) |index| try subnet.check_ipv6_index(scope, index);
        if (subnet.assign_ipv6_address_on_creation and subnet.ipv6_cidr_block_index == null) return scope.refuse("assign_ipv6_address_on_creation", "it needs ipv6_cidr_block_index", .{});
        var subnets = scope.resources.all(Subnet);
        while (subnets.next()) |other| {
            if (other.vpc.index != subnet.vpc.index) continue;
            const other_block = other.block();
            if (own_block.overlaps(other_block)) return scope.refuse("cidr_block", "{s} overlaps {s}, the block of the subnet {s}", .{ subnet.cidr_block, other.cidr_block, other.name });
        }
        try data_source_checks.check_subnet(scope, subnet);
    }

    fn check_inside_vpc(subnet: Subnet, scope: Scope, own_block: Ipv4Block) Error!void {
        var blocks: vpc_cidr_block.BlockIterator = .init(scope, subnet.vpc);
        var count: usize = 0;
        while (blocks.next()) |block_of_vpc| : (count += 1) {
            if (!parse_checked(block_of_vpc).contains(own_block)) continue;
            if (blocks.association) |association| scope.depend_on(association);
            return;
        }
        const vpc = scope.resources.get(subnet.vpc);
        // The file can know the first block of the VPC, and not that it has more.
        if (data_source.blocks_of(scope.resources, subnet.vpc) == null) return data_source.wait_for_blocks(scope, "cidr_block", subnet.vpc);
        if (data_source.position_of(subnet.vpc) != null) scope.mistake.help.print("castor read the block of the VPC from AWS. Choose a block inside it", .{});
        if (count == 1) return scope.refuse("cidr_block", "{s} is outside {s}, the block of the VPC {s}", .{ subnet.cidr_block, vpc.cidr_block.?, vpc.name });
        return scope.refuse("cidr_block", "{s} is outside each of the {d} IPv4 blocks of the VPC {s}", .{ subnet.cidr_block, count, vpc.name });
    }

    fn check_ipv6_index(subnet: Subnet, scope: Scope, index: u32) Error!void {
        const parameter = "ipv6_cidr_block_index";
        try check_ipv6_block(scope, parameter, subnet.vpc);
        // An IPv6 block belongs to one network border group too, as an elastic IP does. See `check_address_zone`.
        if (!is_in_availability_zone(scope, subnet, subnet.availability_zone)) return scope.refuse(parameter, "the subnet is in {s}, and castor has no IPv6 blocks for a local zone or a Wavelength zone yet", .{subnet.availability_zone});
        var subnets = scope.resources.all(Subnet);
        while (subnets.next()) |other| {
            if (other.vpc.index == subnet.vpc.index and other.ipv6_cidr_block_index == index) return scope.refuse(parameter, "{d} is the index of the subnet {s} already", .{ index, other.name });
        }
        if (data_source.position_of(subnet.vpc)) |position| try scope.leave_unchecked(parameter, position, "subnet", .not_read);
    }

    fn check_ipv6_block(scope: Scope, parameter: []const u8, vpc: Handle(Vpc)) Error!void {
        const name = scope.resources.get(vpc).name;
        const source = data_source.find(scope.resources, vpc) orelse {
            _ = try scope.need(vpc_cidr_block.find_ipv6_block(scope, vpc), parameter, "the VPC {s} needs an earlier call of aws_vpc_cidr_block with amazon_provided_ipv6_cidr_block = True", .{name});
            return;
        };
        const answer = source.answer orelse return scope.leave_unchecked(parameter, data_source.position_of(vpc).?, "ipv6_cidr_block", .after_read);
        switch (answer.ipv6) {
            .none => return scope.refuse(parameter, "the VPC {s} has no IPv6 block", .{name}),
            .one_56 => {},
            .other => return scope.refuse(parameter, "castor needs exactly one IPv6 block of the size /56 in the VPC {s}", .{name}),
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
        .name = checks.tag_name_rule,
    };

    pub const id_rule = checks.id_rule("igw-");
    pub const key: Key = .{ .fields = &.{"name"} };
};

/// AWS::EC2::EgressOnlyInternetGateway. It lets a VPC open connections to the internet over IPv6, and lets none in.
pub const EgressOnlyInternetGateway = struct {
    name: []const u8,
    vpc: Handle(Vpc),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
    };

    pub const id_rule = checks.id_rule("eigw-");
    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";
    /// In a shared VPC, AWS lets only the owner make it.
    pub const owner_parameters = .{"vpc"};

    pub fn check(gateway: EgressOnlyInternetGateway, scope: Scope) Error!void {
        var gateways = scope.resources.all(EgressOnlyInternetGateway);
        while (gateways.next()) |other| {
            if (other.vpc.index == gateway.vpc.index) return scope.refuse("vpc", "{s} is the egress-only internet gateway of the VPC already", .{other.name});
        }
    }
};

/// AWS::EC2::VPCGatewayAttachment. It has exactly one of the two gateways. A VPC has at most one of each type.
pub const VpcGatewayAttachment = struct {
    vpc: Handle(Vpc),
    internet_gateway: ?Handle(InternetGateway) = null,
    vpn_gateway: ?Handle(vpn.VpnGateway) = null,

    pub const key: Key = .{ .fields = &.{ "vpc", "internet_gateway", "vpn_gateway" } };
    pub const parent = "vpc";

    pub fn check(attachment: VpcGatewayAttachment, scope: Scope) Error!void {
        try data_source.refuse_change(scope, "vpc", attachment.vpc);
        if ((attachment.internet_gateway == null) == (attachment.vpn_gateway == null)) return scope.fail("the call needs exactly one of internet_gateway and vpn_gateway", .{});
        inline for (.{ "internet_gateway", "vpn_gateway" }) |field| {
            if (@field(attachment, field)) |handle| try attachment.check_gateway(scope, field, handle);
        }
    }

    fn check_gateway(attachment: VpcGatewayAttachment, scope: Scope, comptime field: []const u8, handle: anytype) Error!void {
        try checks.check_same_location(scope, attachment, field, handle);
        if (find(scope, field, handle)) |other| return scope.refuse(field, "it is attached to the VPC {s} already", .{scope.resources.get(scope.resources.get(other).vpc).name});
        // A VPC can have one gateway of each type, so the VPC and the type identify the attachment.
        for (scope.resources.entries.items) |*entry| {
            const other = entry.as(VpcGatewayAttachment) orelse continue;
            if (other.vpc.index == attachment.vpc.index and @field(other, field) != null) return entry.refuse_same(scope, "vpc", .{}, "A VPC can have one " ++ field);
        }
    }

    /// The attachment of a gateway, or null when no earlier call attaches it. `field` is that of the gateway.
    pub fn find(scope: Scope, comptime field: []const u8, gateway: anytype) ?Handle(VpcGatewayAttachment) {
        var attachments = scope.resources.all(VpcGatewayAttachment);
        while (attachments.next()) |attachment| {
            const attached = @field(attachment, field) orelse continue;
            if (attached.index == gateway.index) return attachments.handle();
        }
        return null;
    }

    /// The attachment of an internet gateway to the VPC, or null when no earlier call makes it.
    pub fn find_internet_gateway(scope: Scope, vpc: Handle(Vpc)) ?Handle(VpcGatewayAttachment) {
        var attachments = scope.resources.all(VpcGatewayAttachment);
        while (attachments.next()) |attachment| {
            if (attachment.vpc.index == vpc.index and attachment.internet_gateway != null) return attachments.handle();
        }
        return null;
    }
};

/// Reads a block that a check has parsed before.
pub fn parse_checked(text: []const u8) Ipv4Block {
    return Ipv4Block.parse(text) catch unreachable;
}

/// Refuses an elastic IP in a local zone or a Wavelength zone. An address works only in the zones of one network border
/// group. castor names no group, and then AWS takes the one with the availability zones of the region.
pub fn check_address_zone(scope: Scope, parameter: []const u8, handle: Handle(Subnet)) Error!void {
    const subnet = scope.resources.get(handle);
    const zone = try data_source.value_of(scope, parameter, handle, "availability_zone") orelse return;
    if (is_in_availability_zone(scope, subnet, zone)) return;
    return scope.refuse(parameter, "the subnet {s} is in {s}, and castor has no elastic IPs for a local zone or a Wavelength zone yet", .{ subnet.name, zone });
}

pub const ZoneType = enum { availability_zone, local_zone, wavelength_zone };

/// The type of `zone`, a zone in the region of the subnet.
pub fn zone_type_of(scope: Scope, subnet: anytype, zone: []const u8) ZoneType {
    // The name of an availability zone is that of its region and one letter.
    if (zone.len == location.region_name_of(scope, subnet).len + 1) return .availability_zone;
    // Such as `us-east-1-wl1-bos-wlz-1`.
    return if (std.mem.find(u8, zone, "-wlz-") != null) .wavelength_zone else .local_zone;
}

pub fn is_in_availability_zone(scope: Scope, subnet: anytype, zone: []const u8) bool {
    return zone_type_of(scope, subnet, zone) == .availability_zone;
}

/// Refuses a list with two subnets in one zone.
pub fn check_one_subnet_per_zone(scope: Scope, list: []const u8, subnets: []const Handle(Subnet)) Error!void {
    for (subnets, 0..) |handle, index| {
        const element = scope.at(.{ .list = list, .index = index });
        const zone = try data_source.value_of(element, null, handle, "availability_zone") orelse continue;
        for (subnets[0..index]) |earlier| {
            const other = scope.resources.get(earlier);
            if (std.mem.eql(u8, other.availability_zone orelse continue, zone)) return element.fail("{s} and {s} are both in {s}, and the list can have only one subnet for each availability zone", .{ other.name, scope.resources.get(handle).name, zone });
        }
    }
}

/// The VPC of a resource that is in one.
pub fn vpc_of(resources: *const ResourceList, declared: anytype) Handle(Vpc) {
    if (@hasField(@TypeOf(declared), "vpc")) return declared.vpc;
    if (@hasDecl(@TypeOf(declared), "find_vpc")) return declared.find_vpc(resources);
    return vpc_of(resources, resources.parent_of(declared));
}

/// Whether the VPC gives its resources DNS names. This is true when castor does not know it, and the check of `parameter` waits.
pub fn has_dns(scope: Scope, parameter: ?[]const u8, vpc: Handle(Vpc)) Error!bool {
    const support = try data_source.value_of(scope, parameter, vpc, "enable_dns_support") orelse true;
    const hostnames = try data_source.value_of(scope, parameter, vpc, "enable_dns_hostnames") orelse true;
    return support and hostnames;
}

/// Whether one of the subnets is in the zone. This is true when castor does not know it, and the check of `parameter` waits.
pub fn has_subnet_in_zone(scope: Scope, parameter: []const u8, subnets: []const Handle(Subnet), zone: []const u8) Error!bool {
    for (subnets) |handle| {
        if (std.mem.eql(u8, scope.resources.get(handle).availability_zone orelse continue, zone)) return true;
    }
    for (subnets) |handle| _ = try data_source.value_of(scope, parameter, handle, "availability_zone") orelse return true;
    return false;
}

/// Refuses a resource with a public address in a VPC that no earlier call attaches to an internet gateway.
pub fn check_internet(scope: Scope, parameter: []const u8, declared: anytype) Error!void {
    const vpc = vpc_of(scope.resources, declared);
    try data_source.need_in_vpc(scope, vpc, "internet_gateway", VpcGatewayAttachment.find_internet_gateway(scope, vpc), parameter, "the VPC {s} needs an earlier call of aws_vpc_gateway_attachment with an internet_gateway", .{scope.resources.get(vpc).name});
}
