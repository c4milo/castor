//! The ways out of a network: `aws_nat_gateway`, `aws_route_table`, `aws_route`, `aws_subnet_route_table_association`
//! and `aws_vpc_endpoint`.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const ec2_instance = @import("ec2_instance.zig");
const ipv4_block = @import("ipv4_block.zig");
const network = @import("network.zig");
const scope_module = @import("scope.zig");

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

/// AWS::EC2::Route. Exactly one of `internet_gateway` and `nat_gateway` says where the traffic goes.
pub const Route = struct {
    route_table: Handle(RouteTable),
    destination_cidr_block: []const u8,
    internet_gateway: ?Handle(network.InternetGateway) = null,
    nat_gateway: ?Handle(NatGateway) = null,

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
        if ((route.internet_gateway == null) == (route.nat_gateway == null)) return scope.fail("the route needs exactly one of internet_gateway and nat_gateway", .{});
        if (route.internet_gateway) |handle| {
            const table = scope.resources.get(route.route_table);
            const attached = network.VpcGatewayAttachment.attached_vpc(scope, handle) orelse return scope.refuse("internet_gateway", "the route needs an earlier call of aws_vpc_gateway_attachment for this gateway", .{});
            if (attached.index != table.vpc.index) return scope.refuse("internet_gateway", "it is attached to another VPC than that of the route table {s}", .{table.name});
        }
        if (route.nat_gateway) |handle| try scope.check_same_vpc(route, "nat_gateway", handle);
    }

    /// Each route table has a route for the block of its VPC. AWS allows a narrower one only for a whole subnet, and a NAT
    /// gateway is the only target of castor that can take it.
    fn check_subnet_destination(route: Route, scope: Scope, vpc: network.Vpc) Error!void {
        if (std.mem.eql(u8, route.destination_cidr_block, vpc.cidr_block)) return scope.refuse("destination_cidr_block", "{s} is the block of the VPC, and each route table has a route for it already", .{vpc.cidr_block});
        if (route.nat_gateway != null) {
            const vpc_index = scope.resources.vpc_of(route).index;
            var subnets = scope.resources.all(network.Subnet);
            while (subnets.next()) |subnet| {
                const is_destination = subnet.vpc.index == vpc_index and std.mem.eql(u8, subnet.cidr_block, route.destination_cidr_block);
                if (is_destination) return;
            }
        }
        return scope.refuse("destination_cidr_block", "{s} is inside {s}, the block of the VPC. The route needs a nat_gateway, and an earlier call of aws_subnet with exactly this block", .{ route.destination_cidr_block, vpc.cidr_block });
    }
};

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

/// AWS::EC2::VPCEndpoint, of the type `Gateway`.
pub const VpcEndpoint = struct {
    name: []const u8,
    vpc: Handle(network.Vpc),
    service_name: []const u8,
    route_tables: []const Handle(RouteTable),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = scope_module.tag_name_rule,
        .service_name = Rule.custom,
        .route_tables = Rule{ .non_empty = "the endpoint needs a route table" },
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";

    pub fn check(endpoint: VpcEndpoint, scope: Scope) Error!void {
        const region = scope.resources.get(scope.resources.location_of(endpoint).region.?);
        if (!is_gateway_service(endpoint.service_name, region.name)) {
            return scope.refuse("service_name", "\"{s}\" is not com.amazonaws.{s}.s3 or com.amazonaws.{s}.dynamodb", .{ endpoint.service_name, region.name, region.name });
        }
        try scope.check_list_in_vpc(endpoint, "route_tables", endpoint.route_tables);
        for (endpoint.route_tables, 0..) |handle, index| {
            const table = scope.resources.get(handle);
            var endpoints = scope.resources.all(VpcEndpoint);
            while (endpoints.next()) |other| {
                if (other.leads_to(endpoint.service_name, handle)) return scope.at(.{ .list = "route_tables", .index = index }).fail("{s} leads to {s} already, through {s}", .{ table.name, endpoint.service_name, other.name });
            }
        }
    }

    fn leads_to(endpoint: VpcEndpoint, service_name: []const u8, table: Handle(RouteTable)) bool {
        if (!std.mem.eql(u8, endpoint.service_name, service_name)) return false;
        for (endpoint.route_tables) |known| {
            if (known.index == table.index) return true;
        }
        return false;
    }
};

fn is_gateway_service(name: []const u8, region: []const u8) bool {
    const after_domain = std.mem.cutPrefix(u8, name, "com.amazonaws.") orelse return false;
    const after_region = std.mem.cutPrefix(u8, after_domain, region) orelse return false;
    const service = std.mem.cutPrefix(u8, after_region, ".") orelse return false;
    return std.mem.eql(u8, service, "s3") or std.mem.eql(u8, service, "dynamodb");
}
