//! The ways out of a network: `aws_nat_gateway`, `aws_route_table`, `aws_route` and
//! `aws_subnet_route_table_association`.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const ec2_instance = @import("ec2_instance.zig");
const ipv4_block = @import("ipv4_block.zig");
const network = @import("network.zig");
const network_interface = @import("network_interface.zig");
const scope_module = @import("scope.zig");
const transit_gateway = @import("transit_gateway.zig");
const vpc_endpoint = @import("vpc_endpoint.zig");
const vpc_peering_connection = @import("vpc_peering_connection.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// `169.254.168.0/22`, where an instance finds services of AWS such as its metadata.
const reserved_block = ipv4_block.Ipv4Block.parse("169.254.168.0/22") catch unreachable;

/// AWS::EC2::NatGateway, with a public address in one zone.
pub const NatGateway = struct {
    name: []const u8,
    subnet: Handle(network.Subnet),
    eip: Handle(ec2_instance.Eip),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = scope_module.tag_name_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "subnet";

    pub fn check(gateway: NatGateway, scope: Scope) Error!void {
        try network.check_internet(scope, "subnet", gateway);
        try scope.check_same_location(gateway, "eip", gateway.eip);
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
        .name = scope_module.tag_name_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";
};

/// The targets of a route: the field in the files, and that of an answer. An answer has no field of its own for an endpoint.
pub const targets = .{
    .{ "internet_gateway", "gateway_id" },
    .{ "nat_gateway", "nat_gateway_id" },
    .{ "network_interface", "network_interface_id" },
    .{ "vpc_peering_connection", "vpc_peering_connection_id" },
    .{ "transit_gateway", "transit_gateway_id" },
    .{ "vpc_endpoint", "gateway_id" },
};

/// AWS::EC2::Route. Exactly one of the fields after the destination says where the traffic goes.
pub const Route = struct {
    route_table: Handle(RouteTable),
    destination_cidr_block: []const u8,
    internet_gateway: ?Handle(network.InternetGateway) = null,
    nat_gateway: ?Handle(NatGateway) = null,
    network_interface: ?Handle(network_interface.NetworkInterface) = null,
    vpc_peering_connection: ?Handle(vpc_peering_connection.VpcPeeringConnection) = null,
    transit_gateway: ?Handle(transit_gateway.TransitGateway) = null,
    /// An endpoint of the type `GatewayLoadBalancer`. A gateway endpoint adds its routes itself.
    vpc_endpoint: ?Handle(vpc_endpoint.VpcEndpoint) = null,

    pub const rules = .{
        .destination_cidr_block = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{ "route_table", "destination_cidr_block" } };
    pub const parent = "route_table";

    pub fn check(route: Route, scope: Scope) Error!void {
        const destination = try scope.check_block("destination_cidr_block", route.destination_cidr_block);
        if (reserved_block.contains(destination)) return scope.refuse("destination_cidr_block", "{s} is inside 169.254.168.0/22, which AWS keeps for its services", .{route.destination_cidr_block});
        const vpc = scope.resources.get(scope.resources.vpc_of(route));
        if (vpc.block().contains(destination)) try route.check_subnet_destination(scope, vpc);
        if (route.count_targets() != 1) return scope.fail("the route needs exactly one of internet_gateway, nat_gateway, network_interface, vpc_peering_connection, transit_gateway and vpc_endpoint", .{});
        try route.check_connection(scope);
        if (route.nat_gateway) |handle| try scope.check_same_vpc(route, "nat_gateway", handle);
        if (route.network_interface) |handle| try route.check_network_interface(scope, handle);
        if (route.vpc_endpoint) |handle| try route.check_vpc_endpoint(scope, handle);
    }

    fn count_targets(route: Route) usize {
        var count: usize = 0;
        inline for (targets) |target| count += @intFromBool(@field(route, target[0]) != null);
        return count;
    }

    /// Checks that an earlier call connects the VPC of the route table to a gateway or to another VPC.
    fn check_connection(route: Route, scope: Scope) Error!void {
        const table = scope.resources.get(route.route_table);
        if (route.internet_gateway) |handle| {
            const attached = network.VpcGatewayAttachment.attached_vpc(scope, handle) orelse return scope.refuse("internet_gateway", "the route needs an earlier call of aws_vpc_gateway_attachment for this gateway", .{});
            if (attached.index != table.vpc.index) return scope.refuse("internet_gateway", "it is attached to another VPC than that of the route table {s}", .{table.name});
        }
        if (route.vpc_peering_connection) |handle| {
            const connection = scope.resources.get(handle);
            if (!connection.has_vpc(table.vpc)) return scope.refuse("vpc_peering_connection", "{s} does not connect the VPC of the route table {s}", .{ connection.name, table.name });
        }
        if (route.transit_gateway) |handle| {
            if (transit_gateway.TransitGatewayAttachment.find(scope, handle, table.vpc) == null) return scope.refuse("transit_gateway", "the route needs an earlier call of aws_transit_gateway_attachment for this gateway and the VPC {s}", .{scope.resources.get(table.vpc).name});
        }
    }

    fn check_network_interface(route: Route, scope: Scope, handle: Handle(network_interface.NetworkInterface)) Error!void {
        try scope.check_same_vpc(route, "network_interface", handle);
        const interface = scope.resources.get(handle);
        if (interface.source_dest_check) return scope.refuse("network_interface", "{s} needs source_dest_check = False, because AWS drops the traffic of others without it", .{interface.name});
    }

    fn check_vpc_endpoint(route: Route, scope: Scope, handle: Handle(vpc_endpoint.VpcEndpoint)) Error!void {
        try scope.check_same_vpc(route, "vpc_endpoint", handle);
        const endpoint = scope.resources.get(handle);
        if (endpoint.type_of() != .GatewayLoadBalancer) return scope.refuse("vpc_endpoint", "{s} has the type {t}, and a route can lead only to one of the type GatewayLoadBalancer", .{ endpoint.name, endpoint.type_of() });
    }

    /// Each route table has a route for the block of its VPC. AWS allows a narrower one only for a whole subnet, and only to
    /// some targets.
    fn check_subnet_destination(route: Route, scope: Scope, vpc: network.Vpc) Error!void {
        if (std.mem.eql(u8, route.destination_cidr_block, vpc.cidr_block)) return scope.refuse("destination_cidr_block", "{s} is the block of the VPC, and each route table has a route for it already", .{vpc.cidr_block});
        const has_inner_target = route.nat_gateway != null or route.network_interface != null or route.vpc_endpoint != null;
        if (has_inner_target and has_subnet(scope, scope.resources.vpc_of(route), route.destination_cidr_block)) return;
        return scope.refuse("destination_cidr_block", "{s} is inside {s}, the block of the VPC. The route needs a nat_gateway, a network_interface or a vpc_endpoint, and an earlier call of aws_subnet with exactly this block", .{ route.destination_cidr_block, vpc.cidr_block });
    }
};

/// Whether an earlier call makes a subnet of the VPC with exactly this block.
fn has_subnet(scope: Scope, vpc: Handle(network.Vpc), cidr_block: []const u8) bool {
    var subnets = scope.resources.all(network.Subnet);
    while (subnets.next()) |subnet| {
        if (subnet.vpc.index == vpc.index and std.mem.eql(u8, subnet.cidr_block, cidr_block)) return true;
    }
    return false;
}

/// AWS::EC2::SubnetRouteTableAssociation
pub const SubnetRouteTableAssociation = struct {
    subnet: Handle(network.Subnet),
    route_table: Handle(RouteTable),

    pub const key: Key = .{ .fields = &.{"subnet"} };
    pub const parent = "subnet";

    pub fn check(association: SubnetRouteTableAssociation, scope: Scope) Error!void {
        try scope.check_same_vpc(association, "route_table", association.route_table);
    }
};
