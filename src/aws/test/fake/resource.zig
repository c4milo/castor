//! What the fake EC2 keeps.
const std = @import("std");
const limits = @import("limits.zig");

/// The values have the names that a tag specification gives them.
pub const ResourceType = enum {
    vpc,
    subnet,
    @"internet-gateway",
    @"egress-only-internet-gateway",
    @"route-table",
    @"security-group",
    instance,
    @"elastic-ip",
    natgateway,
    volume,
    @"network-interface",
    @"vpc-peering-connection",
    @"transit-gateway",
    @"transit-gateway-attachment",
    @"prefix-list",
    @"vpc-endpoint",
    @"vpc-endpoint-service",
    @"network-acl",
    @"dhcp-options",
    @"vpc-flow-log",
    @"customer-gateway",
    @"vpn-gateway",
    @"vpn-connection",
    @"transit-gateway-route-table",
    image,
    snapshot,

    /// What each ID starts with.
    pub fn prefix(resource_type: ResourceType) []const u8 {
        return switch (resource_type) {
            .vpc => "vpc-",
            .subnet => "subnet-",
            .@"internet-gateway" => "igw-",
            .@"egress-only-internet-gateway" => "eigw-",
            .@"route-table" => "rtb-",
            .@"security-group" => "sg-",
            .instance => "i-",
            .@"elastic-ip" => "eipalloc-",
            .natgateway => "nat-",
            .volume => "vol-",
            .@"network-interface" => "eni-",
            .@"vpc-peering-connection" => "pcx-",
            .@"transit-gateway" => "tgw-",
            .@"transit-gateway-attachment" => "tgw-attach-",
            .@"prefix-list" => "pl-",
            .@"vpc-endpoint" => "vpce-",
            .@"vpc-endpoint-service" => "vpce-svc-",
            .@"network-acl" => "acl-",
            .@"dhcp-options" => "dopt-",
            .@"vpc-flow-log" => "fl-",
            .@"customer-gateway" => "cgw-",
            .@"vpn-gateway" => "vgw-",
            .@"vpn-connection" => "vpn-",
            .@"transit-gateway-route-table" => "tgw-rtb-",
            .image => "ami-",
            .snapshot => "snap-",
        };
    }

    /// The filter for the ID of the resource itself, or null when this service does not know one. The API reference has none for
    /// an egress-only internet gateway.
    pub fn id_filter(resource_type: ResourceType) ?[]const u8 {
        return switch (resource_type) {
            .vpc => "vpc-id",
            .subnet => "subnet-id",
            .@"internet-gateway" => "internet-gateway-id",
            .@"route-table" => "route-table-id",
            .@"security-group" => "group-id",
            .@"elastic-ip" => "allocation-id",
            .natgateway => "nat-gateway-id",
            .@"dhcp-options" => "dhcp-options-id",
            .@"vpn-gateway" => "vpn-gateway-id",
            else => null,
        };
    }

    /// The filter for the VPC that has the resource, or null when the API reference has none.
    pub fn vpc_filter(resource_type: ResourceType) ?[]const u8 {
        return switch (resource_type) {
            .vpc, .@"egress-only-internet-gateway", .@"elastic-ip" => null,
            .@"internet-gateway" => "attachment.vpc-id",
            else => "vpc-id",
        };
    }

    /// The code of the error when the account has no resource with the ID.
    pub fn not_found_code(resource_type: ResourceType) []const u8 {
        return switch (resource_type) {
            .vpc => "InvalidVpcID.NotFound",
            .subnet => "InvalidSubnetID.NotFound",
            .@"internet-gateway" => "InvalidInternetGatewayID.NotFound",
            .@"egress-only-internet-gateway" => "InvalidGatewayID.NotFound",
            .@"route-table" => "InvalidRouteTableID.NotFound",
            .@"security-group" => "InvalidGroup.NotFound",
            .instance => "InvalidInstanceID.NotFound",
            .@"elastic-ip" => "InvalidAllocationID.NotFound",
            .natgateway => "NatGatewayNotFound",
            .volume => "InvalidVolume.NotFound",
            .@"network-interface" => "InvalidNetworkInterfaceID.NotFound",
            .@"vpc-peering-connection" => "InvalidVpcPeeringConnectionID.NotFound",
            .@"transit-gateway" => "InvalidTransitGatewayID.NotFound",
            .@"transit-gateway-attachment" => "InvalidTransitGatewayAttachmentID.NotFound",
            .@"prefix-list" => "InvalidPrefixListID.NotFound",
            .@"vpc-endpoint" => "InvalidVpcEndpointId.NotFound",
            .@"vpc-endpoint-service" => "InvalidVpcEndpointServiceId.NotFound",
            .@"network-acl" => "InvalidNetworkAclID.NotFound",
            .@"dhcp-options" => "InvalidDhcpOptionID.NotFound",
            .@"vpc-flow-log" => "InvalidFlowLogId.NotFound",
            .@"customer-gateway" => "InvalidCustomerGatewayID.NotFound",
            .@"vpn-gateway" => "InvalidVpnGatewayID.NotFound",
            .@"vpn-connection" => "InvalidVpnConnectionID.NotFound",
            .@"transit-gateway-route-table" => "InvalidRouteTableID.NotFound",
            .image => "InvalidAMIID.NotFound",
            .snapshot => "InvalidSnapshot.NotFound",
        };
    }
};

pub const Text = struct {
    bytes: [limits.text_bytes_max]u8 = undefined,
    len: usize = 0,

    pub fn from(text: []const u8) Text {
        var copy: Text = .{ .len = text.len };
        @memcpy(copy.bytes[0..text.len], text);
        return copy;
    }

    pub fn slice(text: *const Text) []const u8 {
        return text.bytes[0..text.len];
    }
};

pub const Tag = struct { key: Text, value: Text };

pub const Resource = struct {
    type: ResourceType,
    id: Text,
    /// The state of the resource, or of the attachment of an internet gateway. AWS can leave out the second.
    state: ?[]const u8 = "available",
    tags: [limits.tags_max]Tag = undefined,
    tags_len: usize = 0,
    /// The VPC of the resource, or the one that an internet gateway is attached to.
    vpc: ?usize = null,
    /// The instance that has the elastic IP, the volume or the network interface.
    instance: ?usize = null,
    /// The network interface that has the elastic IP.
    network_interface: ?usize = null,
    cidr_block: Text = .{},
    availability_zone: Text = .{},
    enable_dns_support: bool = true,
    enable_dns_hostnames: bool = false,
    enable_network_address_usage_metrics: bool = false,
    /// Whether AWS made the VPC with the region.
    is_default: bool = false,
    /// Whether AWS made the route table with its VPC.
    is_main: bool = false,
    map_public_ip_on_launch: bool = false,
    assign_ipv6_address_on_creation: bool = false,
    /// The XML of the items of `cidrBlockAssociationSet` after the first one, and of `ipv6CidrBlockAssociationSet`.
    ipv4_associations: Text = .{},
    ipv6_associations: Text = .{},
    /// The DHCP options of a VPC. A new one has those of the region.
    dhcp_options_id: []const u8 = "dopt-19edf471",
    /// The name of a security group.
    group_name: Text = .{},
    /// The description of a security group or of a network interface.
    description: Text = .{},
    /// The account that owns a VPC or a subnet.
    owner_id: []const u8 = "111122223333",
    /// The XML of a type of ec2_connections.zig, without the ID and the tags. For a VPC, a subnet or an elastic IP, elements after
    /// those that the fake writes.
    xml: Text = .{},

    /// Adds a tag, or replaces the one with the same key. False when there is no space.
    pub fn set_tag(resource: *Resource, key: []const u8, value: []const u8) bool {
        const tag: Tag = .{ .key = .from(key), .value = .from(value) };
        for (resource.tags[0..resource.tags_len]) |*old| {
            if (std.mem.eql(u8, old.key.slice(), key)) {
                old.* = tag;
                return true;
            }
        }
        if (resource.tags_len == resource.tags.len) return false;
        resource.tags[resource.tags_len] = tag;
        resource.tags_len += 1;
        return true;
    }

    pub fn tag_value(resource: *const Resource, key: []const u8) ?[]const u8 {
        for (resource.tags[0..resource.tags_len]) |*tag| {
            if (std.mem.eql(u8, tag.key.slice(), key)) return tag.value.slice();
        }
        return null;
    }
};

/// The addresses of a block, as its first and its last one.
pub const Block = struct {
    first: u32,
    last: u32,

    /// Null when the text is no block, or its prefix is not one that a VPC or a subnet can have.
    pub fn parse(text: []const u8) ?Block {
        const address_text, const prefix_text = std.mem.cut(u8, text, "/") orelse return null;
        var address: u32 = 0;
        var parts = std.mem.splitScalar(u8, address_text, '.');
        for (0..4) |_| address = address << 8 | (std.fmt.parseInt(u8, parts.next() orelse return null, 10) catch return null);
        const prefix = std.fmt.parseInt(u6, prefix_text, 10) catch return null;
        if (parts.next() != null or prefix < 16 or prefix > 28) return null;
        const size = @as(u32, 1) << @intCast(32 - prefix);
        const first = address & ~(size - 1);
        return .{ .first = first, .last = first + (size - 1) };
    }

    pub fn contains(block: Block, inner: Block) bool {
        return inner.first >= block.first and inner.last <= block.last;
    }

    pub fn overlaps(block: Block, other: Block) bool {
        return block.first <= other.last and other.first <= block.last;
    }
};
