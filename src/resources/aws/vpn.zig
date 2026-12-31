//! VPN connections to a network outside AWS: `aws_customer_gateway` for the device there, `aws_vpn_gateway` for the side of
//! a VPC, `aws_vpn_connection` between them, and `aws_vpn_connection_route`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const cidr = @import("../../builtin/cidr.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");
const transit_gateway = @import("transit_gateway.zig");
const vpn_tunnel_options = @import("vpn_tunnel_options.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const VpnTunnelOptionsSpecification = vpn_tunnel_options.VpnTunnelOptionsSpecification;

/// The addresses that a device on the internet cannot have: those of RFC 1918 and RFC 6598, this network, and the
/// loopback, link-local and multicast addresses.
const non_public_blocks = [_][]const u8{ "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "0.0.0.0/8", "127.0.0.0/8", "169.254.0.0/16", "224.0.0.0/3" };

/// The numbers of autonomous systems that AWS keeps for itself. Without a region, it is in all of them.
const reserved_asns = [_]struct { number: u32, region: ?[]const u8 = null }{
    .{ .number = 7224 },
    .{ .number = 9059, .region = "eu-west-1" },
    .{ .number = 10124, .region = "ap-northeast-1" },
    .{ .number = 17943, .region = "ap-southeast-1" },
};

/// AWS::EC2::CustomerGateway. A change of any argument but the tags needs a new gateway.
pub const CustomerGateway = struct {
    name: []const u8,
    region: Handle(location.Region),
    /// The static public address of the device.
    ip_address: []const u8,
    /// The number of the network for BGP. This default is AWS's.
    bgp_asn: u32 = 65_000,
    device_name: ?[]const u8 = null,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .ip_address = Rule.custom,
        .bgp_asn = Rule{ .range = limits.customer_gateway_bgp_asn },
        .device_name = Rule{ .text = .{ .characters_max = limits.customer_gateway_device_name_characters_max } },
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(gateway: CustomerGateway, scope: Scope) Error!void {
        const own_address = cidr.Address.parse(gateway.ip_address) orelse return scope.refuse("ip_address", "\"{s}\" is not an IP address such as 192.0.2.1", .{gateway.ip_address});
        if (!is_public(own_address)) return scope.refuse("ip_address", "{s} is not a public address. AWS takes a private one only for a VPN over AWS Direct Connect, which castor does not have", .{gateway.ip_address});
        const region = location.region_name_of(scope, gateway);
        for (reserved_asns) |reserved| {
            if (reserved.number == gateway.bgp_asn and std.mem.eql(u8, reserved.region orelse region, region)) return scope.refuse("bgp_asn", "AWS keeps {d} for itself in {s}", .{ gateway.bgp_asn, region });
        }
        var gateways = scope.resources.all(CustomerGateway);
        while (gateways.next()) |other| {
            if (other.region.index != gateway.region.index or other.bgp_asn != gateway.bgp_asn or !std.meta.eql(other.address(), own_address)) continue;
            if (std.mem.eql(u8, other.device_name orelse "", gateway.device_name orelse "")) return scope.refuse("device_name", "the customer gateway {s} has the same ip_address, bgp_asn and device_name. Use that one, or give this one another device_name", .{other.name});
        }
    }

    /// The address of a gateway that passed its check.
    pub fn address(gateway: CustomerGateway) cidr.Address {
        return cidr.Address.parse(gateway.ip_address).?;
    }
};

fn is_public(address: cidr.Address) bool {
    // Only the block 2000::/3 has public addresses of IPv6.
    if (address.family == .ipv6) return address.number >> 125 == 1;
    const block: cidr.Block = .{ .first_address = address, .prefix_length = 32 };
    for (non_public_blocks) |text| {
        if ((cidr.Block.parse(text) catch unreachable).contains(block)) return false;
    }
    return true;
}

/// AWS::EC2::VPNGateway, a virtual private gateway.
pub const VpnGateway = struct {
    name: []const u8,
    region: Handle(location.Region),
    /// The private number of the gateway for BGP. This default is AWS's.
    amazon_side_asn: u32 = limits.amazon_side_asn_16_bits.min,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .amazon_side_asn = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(gateway: VpnGateway, scope: Scope) Error!void {
        try transit_gateway.check_amazon_side_asn(scope, gateway.amazon_side_asn);
    }
};

pub const OutsideIpAddressType = enum { PublicIpv4, Ipv6 };
pub const TunnelInsideIpVersion = enum { ipv4, ipv6 };
pub const PreSharedKeyStorage = enum { Standard, SecretsManager };
pub const TunnelBandwidth = enum { standard, large };

/// AWS::EC2::VPNConnection. It has exactly one of the two gateways of AWS.
pub const VpnConnection = struct {
    name: []const u8,
    customer_gateway: Handle(CustomerGateway),
    vpn_gateway: ?Handle(VpnGateway) = null,
    transit_gateway: ?Handle(transit_gateway.TransitGateway) = null,
    /// Whether the device does not use BGP. Then each network behind it needs a route.
    static_routes_only: bool = false,
    /// Whether the traffic enters the network of AWS at the nearest edge location.
    enable_acceleration: bool = false,
    outside_ip_address_type: OutsideIpAddressType = .PublicIpv4,
    tunnel_inside_ip_version: TunnelInsideIpVersion = .ipv4,
    tunnel_bandwidth: TunnelBandwidth = .standard,
    /// The networks that can use the tunnels: `local` is the side of the device, and `remote` is that of AWS. Null means all.
    local_ipv4_network_cidr: ?[]const u8 = null,
    remote_ipv4_network_cidr: ?[]const u8 = null,
    local_ipv6_network_cidr: ?[]const u8 = null,
    remote_ipv6_network_cidr: ?[]const u8 = null,
    /// Where AWS keeps the keys that it makes for the tunnels.
    pre_shared_key_storage: PreSharedKeyStorage = .Standard,
    vpn_tunnel_options_specifications: []const VpnTunnelOptionsSpecification = &.{},
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .local_ipv4_network_cidr = Rule.custom,
        .remote_ipv4_network_cidr = Rule.custom,
        .local_ipv6_network_cidr = Rule.custom,
        .remote_ipv6_network_cidr = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "customer_gateway";

    pub fn check(connection: VpnConnection, scope: Scope) Error!void {
        if ((connection.vpn_gateway == null) == (connection.transit_gateway == null)) return scope.fail("the connection needs exactly one of vpn_gateway and transit_gateway", .{});
        if (connection.vpn_gateway) |handle| {
            try checks.check_same_location(scope, connection, "vpn_gateway", handle);
            try connection.check_virtual_private_gateway(scope);
            try connection.check_numbers(scope, scope.resources.get(handle));
        }
        if (connection.transit_gateway) |handle| try checks.check_same_location(scope, connection, "transit_gateway", handle);
        if (connection.enable_acceleration and connection.tunnel_bandwidth == .large) return scope.refuse("tunnel_bandwidth", "a connection with enable_acceleration takes only standard", .{});
        try connection.check_outside_address(scope);
        try connection.check_networks(scope);
        try connection.check_tunnels(scope);
    }

    /// Refuses what only a transit gateway has.
    fn check_virtual_private_gateway(connection: VpnConnection, scope: Scope) Error!void {
        const reason = "a connection to a virtual private gateway takes only the default. Use a transit_gateway for another value";
        if (connection.enable_acceleration) return scope.refuse("enable_acceleration", reason, .{});
        if (connection.outside_ip_address_type == .Ipv6) return scope.refuse("outside_ip_address_type", reason, .{});
        if (connection.tunnel_inside_ip_version == .ipv6) return scope.refuse("tunnel_inside_ip_version", reason, .{});
        if (connection.tunnel_bandwidth == .large) return scope.refuse("tunnel_bandwidth", reason, .{});
    }

    /// BGP needs a number of its own at each end.
    fn check_numbers(connection: VpnConnection, scope: Scope, gateway: VpnGateway) Error!void {
        const device = scope.resources.get(connection.customer_gateway);
        if (connection.static_routes_only or device.bgp_asn != gateway.amazon_side_asn) return;
        return scope.refuse("vpn_gateway", "{s} and the customer gateway {s} both have the number {d}, and BGP needs two different ones", .{ gateway.name, device.name, device.bgp_asn });
    }

    fn check_outside_address(connection: VpnConnection, scope: Scope) Error!void {
        const gateway = scope.resources.get(connection.customer_gateway);
        const expected: OutsideIpAddressType = switch (gateway.address().family) {
            .ipv4 => .PublicIpv4,
            .ipv6 => .Ipv6,
        };
        if (connection.outside_ip_address_type != expected) return scope.refuse("outside_ip_address_type", "the customer gateway {s} has the address {s}, which needs {t}", .{ gateway.name, gateway.ip_address, expected });
    }

    /// The tunnels have either IPv4 traffic or IPv6 traffic.
    fn check_networks(connection: VpnConnection, scope: Scope) Error!void {
        const version = connection.tunnel_inside_ip_version;
        inline for (.{ "local_ipv4_network_cidr", "remote_ipv4_network_cidr" }) |field| {
            if (@field(connection, field)) |text| {
                _ = try checks.check_block(scope, field, text);
                if (version != .ipv4) return scope.refuse(field, "it needs tunnel_inside_ip_version = \"ipv4\"", .{});
            }
        }
        inline for (.{ "local_ipv6_network_cidr", "remote_ipv6_network_cidr" }) |field| {
            if (@field(connection, field)) |text| {
                _ = try checks.check_ipv6_block(scope, field, text);
                if (version != .ipv6) return scope.refuse(field, "it needs tunnel_inside_ip_version = \"ipv6\"", .{});
            }
        }
    }

    fn check_tunnels(connection: VpnConnection, scope: Scope) Error!void {
        const list = "vpn_tunnel_options_specifications";
        const tunnels = connection.vpn_tunnel_options_specifications;
        if (tunnels.len > limits.vpn_tunnels_per_connection) return scope.refuse(list, "a connection has {d} tunnels, and the list has {d}", .{ limits.vpn_tunnels_per_connection, tunnels.len });
        for (tunnels, 0..) |tunnel, index| {
            const element = scope.at(.{ .list = list, .index = index });
            try tunnel.check(element);
            if (tunnel.tunnel_inside_ipv6_cidr != null and connection.tunnel_inside_ip_version != .ipv6) return element.refuse("tunnel_inside_ipv6_cidr", "it needs tunnel_inside_ip_version = \"ipv6\" in the connection", .{});
            if (connection.enable_acceleration) try check_accelerated(element, tunnel);
            try connection.check_inside_blocks(element, tunnel, tunnels[0..index]);
        }
    }

    /// The device must start the tunnels of an accelerated connection.
    fn check_accelerated(scope: Scope, tunnel: VpnTunnelOptionsSpecification) Error!void {
        const reason = "the device must start the tunnels of a connection with enable_acceleration";
        if (tunnel.startup_action == .start) return scope.refuse("startup_action", reason, .{});
        if (tunnel.dpd_timeout_action == .restart) return scope.refuse("dpd_timeout_action", reason, .{});
    }

    /// Refuses a block of another tunnel of this connection, or of another connection to the same gateway. For IPv4, AWS
    /// allows the second one at a transit gateway.
    fn check_inside_blocks(connection: VpnConnection, scope: Scope, tunnel: VpnTunnelOptionsSpecification, earlier: []const VpnTunnelOptionsSpecification) Error!void {
        try refuse_same_blocks(scope, tunnel, earlier, connection.name, true);
        var connections = scope.resources.all(VpnConnection);
        while (connections.next()) |other| {
            if (!has_same_gateway(connection, other)) continue;
            try refuse_same_blocks(scope, tunnel, other.vpn_tunnel_options_specifications, other.name, connection.vpn_gateway != null);
        }
    }
};

fn has_same_gateway(a: VpnConnection, b: VpnConnection) bool {
    if (a.vpn_gateway) |gateway| return gateway.index == (b.vpn_gateway orelse return false).index;
    return a.transit_gateway.?.index == (b.transit_gateway orelse return false).index;
}

/// `name` is that of the connection with the tunnels `others`.
fn refuse_same_blocks(scope: Scope, tunnel: VpnTunnelOptionsSpecification, others: []const VpnTunnelOptionsSpecification, name: []const u8, checks_ipv4: bool) Error!void {
    const reason = "{s} is the block of another tunnel already, in the connection {s}";
    for (others) |other| {
        if (tunnel.tunnel_inside_cidr) |text| {
            if (checks_ipv4 and std.mem.eql(u8, other.tunnel_inside_cidr orelse "", text)) return scope.refuse("tunnel_inside_cidr", reason, .{ text, name });
        }
        if (tunnel.tunnel_inside_ipv6_cidr) |text| {
            if (cidr.is_same_ipv6(other.tunnel_inside_ipv6_cidr orelse "", text)) return scope.refuse("tunnel_inside_ipv6_cidr", reason, .{ text, name });
        }
    }
}

/// AWS::EC2::VPNConnectionRoute, a static route from a virtual private gateway to a network behind the device.
pub const VpnConnectionRoute = struct {
    vpn_connection: Handle(VpnConnection),
    destination_cidr_block: []const u8,

    pub const rules = .{
        .destination_cidr_block = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{ "vpn_connection", "destination_cidr_block" } };
    pub const parent = "vpn_connection";

    pub fn check(route: VpnConnectionRoute, scope: Scope) Error!void {
        _ = try checks.check_block(scope, "destination_cidr_block", route.destination_cidr_block);
        const connection = scope.resources.get(route.vpn_connection);
        if (connection.vpn_gateway == null) return scope.refuse("vpn_connection", "{s} leads to a transit gateway. Use aws_transit_gateway_route instead", .{connection.name});
        if (!connection.static_routes_only) return scope.refuse("vpn_connection", "{s} needs static_routes_only = True, because it gets its routes from BGP otherwise", .{connection.name});
        var count: usize = 1;
        var routes = scope.resources.all(VpnConnectionRoute);
        while (routes.next()) |other| count += @intFromBool(other.vpn_connection.index == route.vpn_connection.index);
        if (count > limits.vpn_static_routes_max) return scope.refuse("vpn_connection", "{s} has more than {d} static routes", .{ connection.name, limits.vpn_static_routes_max });
    }
};
