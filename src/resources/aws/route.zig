//! The ways out of a network: `aws.nat_gateway`, `aws.route_table`, `aws.route` and
//! `aws.subnet_route_table_association`.
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const cidr = @import("../../builtin/cidr.zig");
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const ec2_instance = @import("ec2_instance.zig");
const ipv4_block = @import("../ipv4_block.zig");
const network = @import("network.zig");
const network_interface = @import("network_interface.zig");
const prefix_list = @import("prefix_list.zig");
const scope_module = @import("../scope.zig");
const transit_gateway = @import("transit_gateway.zig");
const vpc_cidr_block = @import("vpc_cidr_block.zig");
const vpc_endpoint = @import("vpc_endpoint.zig");
const vpc_peering_connection = @import("vpc_peering_connection.zig");
const vpn = @import("vpn.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// `169.254.168.0/22`, where an instance finds services of AWS such as its metadata.
const reserved_block = ipv4_block.Ipv4Block.parse("169.254.168.0/22") catch unreachable;
/// The same for IPv6.
const reserved_ipv6_block = cidr.Block.parse_ipv6("fd00:ec2::/32") catch unreachable;
/// The addresses that stand for those of IPv4 (RFC 6052). A NAT gateway takes no other IPv6 traffic.
const nat64_block = cidr.Block.parse_ipv6("64:ff9b::/96") catch unreachable;

/// AWS::EC2::NatGateway, with a public address in one zone.
pub const NatGateway = struct {
    name: []const u8,
    subnet: Handle(network.Subnet),
    eip: Handle(ec2_instance.Eip),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
    };

    pub const id_rule = checks.id_rule("nat-");
    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "subnet";
    /// In a shared VPC, AWS lets only the owner make it.
    pub const owner_parameters = .{"subnet"};

    pub fn check(gateway: NatGateway, scope: Scope) Error!void {
        try network.check_internet(scope, "subnet", gateway);
        try checks.check_same_location(scope, gateway, "eip", gateway.eip);
        try ec2_instance.check_free_address(scope, "eip", gateway.eip);
        try network.check_address_zone(scope, "eip", gateway.subnet);
    }
};

/// AWS::EC2::RouteTable
pub const RouteTable = struct {
    name: []const u8,
    vpc: Handle(network.Vpc),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
    };

    pub const id_rule = checks.id_rule("rtb-");
    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";
    /// In a shared VPC, AWS lets only the owner make it.
    pub const owner_parameters = .{"vpc"};
};

/// The destinations of a route.
const destinations = .{ "destination_cidr_block", "destination_ipv6_cidr_block", "destination_prefix_list", "destination_prefix_list_id" };

/// The targets of a route: the field in the files, and that of an answer. An answer has no field of its own for
/// an endpoint and for a virtual private gateway.
pub const targets = .{
    .{ "internet_gateway", "gateway_id" },
    .{ "egress_only_internet_gateway", "egress_only_internet_gateway_id" },
    .{ "nat_gateway", "nat_gateway_id" },
    .{ "network_interface", "network_interface_id" },
    .{ "vpc_peering_connection", "vpc_peering_connection_id" },
    .{ "transit_gateway", "transit_gateway_id" },
    .{ "vpc_endpoint", "gateway_id" },
    .{ "vpn_gateway", "gateway_id" },
};

/// AWS::EC2::Route. It has exactly one destination, and exactly one of the fields after `destination_prefix_list_id`, which
/// say where the traffic goes.
pub const Route = struct {
    route_table: Handle(RouteTable),
    destination_cidr_block: ?[]const u8 = null,
    destination_ipv6_cidr_block: ?[]const u8 = null,
    destination_prefix_list: ?Handle(prefix_list.PrefixList) = null,
    /// The ID of a list that no file declares, such as those of AWS.
    destination_prefix_list_id: ?[]const u8 = null,
    internet_gateway: ?Handle(network.InternetGateway) = null,
    /// Only for IPv6.
    egress_only_internet_gateway: ?Handle(network.EgressOnlyInternetGateway) = null,
    nat_gateway: ?Handle(NatGateway) = null,
    network_interface: ?Handle(network_interface.NetworkInterface) = null,
    vpc_peering_connection: ?Handle(vpc_peering_connection.VpcPeeringConnection) = null,
    transit_gateway: ?Handle(transit_gateway.TransitGateway) = null,
    /// An endpoint of the type `GatewayLoadBalancer`. A gateway endpoint adds its routes itself.
    vpc_endpoint: ?Handle(vpc_endpoint.VpcEndpoint) = null,
    /// A virtual private gateway. It sends the traffic to the network behind a VPN connection.
    vpn_gateway: ?Handle(vpn.VpnGateway) = null,

    pub const rules = .{
        .destination_cidr_block = Rule.custom,
        .destination_ipv6_cidr_block = Rule.custom,
        .destination_prefix_list_id = prefix_list.id_rule,
    };

    pub const key: Key = .{ .fields = &.{ "route_table", "destination_cidr_block", "destination_ipv6_cidr_block", "destination_prefix_list", "destination_prefix_list_id" } };
    pub const parent = "route_table";

    pub fn check(route: Route, scope: Scope) Error!void {
        if (scope_module.count_given(route, destinations) != 1) return scope.fail("the route needs exactly one of destination_cidr_block, destination_ipv6_cidr_block, destination_prefix_list and destination_prefix_list_id", .{});
        if (route.destination_cidr_block) |text| try route.check_ipv4_destination(scope, text);
        if (route.destination_ipv6_cidr_block) |text| try route.check_ipv6_destination(scope, text);
        if (route.destination_prefix_list) |handle| try route.check_prefix_list(scope, handle);
        if (route.count_targets() != 1) return scope.fail("the route needs exactly one of internet_gateway, egress_only_internet_gateway, nat_gateway, network_interface, vpc_peering_connection, transit_gateway, vpc_endpoint and vpn_gateway", .{});
        try route.check_connection(scope);
        if (route.egress_only_internet_gateway) |handle| try checks.check_same_vpc(scope, route, "egress_only_internet_gateway", handle);
        if (route.nat_gateway) |handle| try checks.check_same_vpc(scope, route, "nat_gateway", handle);
        if (route.network_interface) |handle| try route.check_network_interface(scope, handle);
        if (route.vpc_endpoint) |handle| try route.check_vpc_endpoint(scope, handle);
    }

    fn count_targets(route: Route) usize {
        var count: usize = 0;
        inline for (targets) |target| count += @intFromBool(@field(route, target[0]) != null);
        return count;
    }

    fn check_ipv4_destination(route: Route, scope: Scope, text: []const u8) Error!void {
        const destination = try checks.check_block(scope, "destination_cidr_block", text);
        if (reserved_block.contains(destination)) return scope.refuse("destination_cidr_block", "{s} is inside 169.254.168.0/22, which AWS keeps for its services", .{text});
        try route.refuse_egress_only(scope);
        var blocks: vpc_cidr_block.BlockIterator = .init(scope, network.vpc_of(scope.resources, route));
        while (blocks.next()) |block| {
            if (network.parse_checked(block).contains(destination)) return route.check_subnet_destination(scope, text, block);
        }
        const vpc = network.vpc_of(scope.resources, route);
        try data_source.wait_for_blocks(scope, "destination_cidr_block", vpc);
    }

    fn check_ipv6_destination(route: Route, scope: Scope, text: []const u8) Error!void {
        const parameter = "destination_ipv6_cidr_block";
        const destination = try checks.check_ipv6_block(scope, parameter, text);
        if (reserved_ipv6_block.contains(destination)) return scope.refuse(parameter, "{s} is inside fd00:ec2::/32, which AWS keeps for its services", .{text});
        if (route.nat_gateway != null and !nat64_block.contains(destination)) return scope.refuse("nat_gateway", "it takes no IPv6 traffic but that to 64:ff9b::/96. For the internet, use an egress_only_internet_gateway", .{});
        var routes = scope.resources.all(Route);
        while (routes.next()) |other| {
            const other_text = other.destination_ipv6_cidr_block orelse continue;
            // `refuse_duplicate` finds the same text.
            if (other.route_table.index != route.route_table.index or std.mem.eql(u8, other_text, text)) continue;
            if (cidr.is_same_ipv6(other_text, text)) return scope.refuse(parameter, "{s} is the same block as {s}, for which the table has a route already", .{ text, other_text });
        }
    }

    fn check_prefix_list(route: Route, scope: Scope, handle: Handle(prefix_list.PrefixList)) Error!void {
        try checks.check_same_location(scope, route, "destination_prefix_list", handle);
        const list = scope.resources.get(handle);
        switch (list.address_family) {
            .IPv4 => try route.refuse_egress_only(scope),
            .IPv6 => if (route.nat_gateway != null) return scope.refuse("nat_gateway", "castor does not allow it with a list of IPv6 blocks, and {s} is one. For the internet, use an egress_only_internet_gateway", .{list.name}),
        }
    }

    fn refuse_egress_only(route: Route, scope: Scope) Error!void {
        if (route.egress_only_internet_gateway != null) return scope.refuse("egress_only_internet_gateway", "it is only for IPv6 traffic. For IPv4, use a nat_gateway", .{});
    }

    /// Checks that an earlier call connects the VPC of the route table to a gateway or to another VPC.
    fn check_connection(route: Route, scope: Scope) Error!void {
        const table = scope.resources.get(route.route_table);
        inline for (.{ "internet_gateway", "vpn_gateway" }) |field| {
            if (@field(route, field)) |handle| try check_attached(scope, table, field, handle);
        }
        if (route.vpc_peering_connection) |handle| {
            const connection = scope.resources.get(handle);
            const has_vpc = connection.has_vpc(scope, table.vpc) orelse return wait_for_connection(scope, connection, table);
            if (!has_vpc) return scope.refuse("vpc_peering_connection", "{s} does not connect the VPC of the route table {s}", .{ connection.name, table.name });
        }
        if (route.transit_gateway) |handle| {
            try data_source.need_in_vpc(scope, table.vpc, "transit_gateway_attachment", transit_gateway.TransitGatewayAttachment.find(scope, handle, table.vpc), "transit_gateway", "the route needs an earlier call of aws.transit_gateway_attachment for this gateway and the VPC {s}", .{scope.resources.get(table.vpc).name});
        }
    }

    fn wait_for_connection(scope: Scope, connection: vpc_peering_connection.VpcPeeringConnection, table: RouteTable) Error!void {
        const is_other_vpc = data_source.is_same_vpc(scope.resources, table.vpc, connection.vpc) != null;
        return data_source.wait_for_vpc(scope, "vpc_peering_connection", table.vpc, if (is_other_vpc) connection.peer_vpc else connection.vpc);
    }

    fn check_attached(scope: Scope, table: RouteTable, comptime field: []const u8, gateway: anytype) Error!void {
        const attachment = try scope.need(network.VpcGatewayAttachment.find(scope, field, gateway), field, "the route needs an earlier call of aws.vpc_gateway_attachment for this gateway", .{});
        const attached = scope.resources.get(attachment).vpc;
        const is_same = data_source.is_same_vpc(scope.resources, table.vpc, attached) orelse return data_source.wait_for_vpc(scope, field, table.vpc, attached);
        if (!is_same) return scope.refuse(field, "it is attached to another VPC than that of the route table {s}", .{table.name});
    }

    fn check_network_interface(route: Route, scope: Scope, handle: Handle(network_interface.NetworkInterface)) Error!void {
        try checks.check_same_vpc(scope, route, "network_interface", handle);
        const interface = scope.resources.get(handle);
        if (interface.source_dest_check) return scope.refuse("network_interface", "{s} needs source_dest_check = False, because AWS drops the traffic of others without it", .{interface.name});
        // Without an instance behind it, AWS drops the traffic of the route.
        scope.depend_on_all(network_interface.NetworkInterfaceAttachment, "network_interface", handle);
    }

    fn check_vpc_endpoint(route: Route, scope: Scope, handle: Handle(vpc_endpoint.VpcEndpoint)) Error!void {
        try checks.check_same_vpc(scope, route, "vpc_endpoint", handle);
        if (route.destination_prefix_list != null or route.destination_prefix_list_id != null) return scope.refuse("vpc_endpoint", "AWS allows no prefix list as the destination of a route to an endpoint", .{});
        const endpoint = scope.resources.get(handle);
        if (endpoint.type_of() != .GatewayLoadBalancer) return scope.refuse("vpc_endpoint", "{s} has the type {t}, and a route can lead only to one of the type GatewayLoadBalancer", .{ endpoint.name, endpoint.type_of() });
    }

    /// Each route table has a route for each block of its VPC. AWS allows a narrower one only for a whole subnet, and only to
    /// some targets.
    fn check_subnet_destination(route: Route, scope: Scope, destination: []const u8, vpc_block: []const u8) Error!void {
        if (std.mem.eql(u8, destination, vpc_block)) return scope.refuse("destination_cidr_block", "{s} is the block of the VPC, and each route table has a route for it already", .{vpc_block});
        const has_inner_target = route.nat_gateway != null or route.network_interface != null or route.vpc_endpoint != null;
        const vpc = network.vpc_of(scope.resources, route);
        const message = "{s} is inside {s}, the block of the VPC. The route needs a nat_gateway, a network_interface or a vpc_endpoint, and an earlier call of aws.subnet with exactly this block";
        if (!has_inner_target) return scope.refuse("destination_cidr_block", message, .{ destination, vpc_block });
        try data_source.need_in_vpc(scope, vpc, "subnet", find_subnet(scope, vpc, destination), "destination_cidr_block", message, .{ destination, vpc_block });
    }
};

/// The subnet of the VPC with exactly this block, or null when no earlier call makes it.
fn find_subnet(scope: Scope, vpc: Handle(network.Vpc), cidr_block: []const u8) ?Handle(network.Subnet) {
    var subnets = scope.resources.all(network.Subnet);
    while (subnets.next()) |subnet| {
        if (subnet.vpc.index == vpc.index and std.mem.eql(u8, subnet.cidr_block, cidr_block)) return subnets.handle();
    }
    return null;
}

/// AWS::EC2::SubnetRouteTableAssociation
pub const SubnetRouteTableAssociation = struct {
    subnet: Handle(network.Subnet),
    route_table: Handle(RouteTable),

    pub const key: Key = .{ .fields = &.{"subnet"} };
    pub const parent = "subnet";

    pub fn check(association: SubnetRouteTableAssociation, scope: Scope) Error!void {
        try data_source.refuse_change(scope, "subnet", association.subnet);
        try checks.check_same_vpc(scope, association, "route_table", association.route_table);
    }
};
