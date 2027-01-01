//! The NAT gateways and the route tables of the fake EC2, with their routes and associations.
const std = @import("std");
const ec2_module = @import("ec2.zig");
const limits = @import("limits.zig");
const resource_module = @import("resource.zig");

const Call = ec2_module.Call;
const Resource = resource_module.Resource;
const ResourceType = resource_module.ResourceType;
const Text = resource_module.Text;
const Writer = std.Io.Writer;

/// What a NAT gateway has besides the fields of `Resource`.
pub const NatGateway = struct {
    /// The indexes in `Ec2.resources`. A gateway for a whole region has no subnet.
    subnet: ?usize,
    address: ?usize,
    /// An address that a person added.
    second_address: ?Text = null,
};

pub const Route = struct {
    /// The index of the route table in `Ec2.resources`.
    table: usize,
    destination: Text,
    /// The kind of the destination, as the name of its XML element.
    destination_element: []const u8 = "destinationCidrBlock",
    target: Target,
    origin: []const u8 = "CreateRoute",

    pub const Target = union(enum) {
        gateway: Text,
        egress_only_internet_gateway: Text,
        nat_gateway: Text,
        network_interface: Text,
        vpc_peering_connection: Text,
        transit_gateway: Text,
        /// The XML elements of a target that castor cannot declare.
        xml: Text,
    };
};

pub const Association = struct {
    id: Text,
    /// The indexes in `Ec2.resources`.
    table: usize,
    subnet: usize,
    /// AWS can leave it out.
    state: ?[]const u8 = "associated",
};

pub const Routes = struct {
    routes: [limits.resources_max]Route = undefined,
    routes_len: usize = 0,
    associations: [limits.resources_max]Association = undefined,
    associations_len: usize = 0,

    /// Adds a route as a request does, or as a virtual private gateway does.
    pub fn add_route(all: *Routes, route: Route) bool {
        if (all.routes_len == all.routes.len) return false;
        all.routes[all.routes_len] = route;
        all.routes_len += 1;
        return true;
    }

    /// Whether the table has an association with the subnet of this ID, for the filter `association.subnet-id`.
    pub fn has_subnet(all: *const Routes, table: usize, resources: []const Resource, subnet_id: []const u8) bool {
        for (all.associations[0..all.associations_len]) |*association| {
            if (association.table == table and std.mem.eql(u8, resources[association.subnet].id.slice(), subnet_id)) return true;
        }
        return false;
    }
};

pub fn create_nat_gateway(call: Call) Call.Result {
    const subnet = call.find("SubnetId", .subnet) orelse return ResourceType.subnet.not_found_code();
    const address = call.find("AllocationId", .@"elastic-ip") orelse return ResourceType.@"elastic-ip".not_found_code();
    const gateway = call.add(.natgateway) orelse return "NatGatewayLimitExceeded";
    gateway.vpc = subnet.vpc;
    call.ec2.nat_gateways[call.index_of(gateway)] = .{ .subnet = call.index_of(subnet), .address = call.index_of(address) };
    return call.finish_create(gateway, "natGateway");
}

pub fn describe_nat_gateways(call: Call) Call.Result {
    return call.describe(.natgateway, "natGatewaySet", "NatGatewayId.{d}");
}

/// Writes what a NAT gateway has besides its tags.
pub fn write_nat_gateway(call: Call, resource: *const Resource) Writer.Error!void {
    const writer = call.writer;
    const resources = &call.ec2.resources;
    const gateway = &call.ec2.nat_gateways[call.index_of(resource)];
    try writer.print("<natGatewayId>{s}</natGatewayId><state>{s}</state><vpcId>{s}</vpcId>", .{ resource.id.slice(), resource.state.?, resources[resource.vpc.?].id.slice() });
    if (gateway.subnet) |subnet| try writer.print("<subnetId>{s}</subnetId>", .{resources[subnet].id.slice()});
    try writer.writeAll("<natGatewayAddressSet>");
    if (gateway.second_address) |*id| try writer.print("<item><allocationId>{s}</allocationId><isPrimary>false</isPrimary></item>", .{id.slice()});
    if (gateway.address) |address| try writer.print("<item><allocationId>{s}</allocationId><isPrimary>true</isPrimary></item>", .{resources[address].id.slice()});
    try writer.writeAll("</natGatewayAddressSet>");
}

pub fn create_route_table(call: Call) Call.Result {
    const vpc = call.find("VpcId", .vpc) orelse return ResourceType.vpc.not_found_code();
    const vpc_index = call.index_of(vpc);
    const table = call.add(.@"route-table") orelse return "RouteTableLimitExceeded";
    table.vpc = vpc_index;
    return call.finish_create(table, "routeTable");
}

pub fn create_route(call: Call) Call.Result {
    const table = call.index_of(call.find("RouteTableId", .@"route-table") orelse return ResourceType.@"route-table".not_found_code());
    var destination_buffer: Call.Buffer = undefined;
    const destination = call.form.get(&destination_buffer, "DestinationCidrBlock", .{}) orelse return "MissingParameter";
    const all = &call.ec2.routes;
    for (all.routes[0..all.routes_len]) |*route| {
        if (route.table == table and std.mem.eql(u8, route.destination.slice(), destination)) return "RouteAlreadyExists";
    }
    var buffer: Call.Buffer = undefined;
    const target: Route.Target = if (call.form.get(&buffer, "GatewayId", .{})) |id|
        .{ .gateway = .from(id) }
    else
        .{ .nat_gateway = .from(call.form.get(&buffer, "NatGatewayId", .{}) orelse return "MissingParameter") };
    if (!all.add_route(.{ .table = table, .destination = .from(destination), .target = target })) return "RouteLimitExceeded";
    return call.succeed();
}

pub fn associate_route_table(call: Call) Call.Result {
    const table = call.index_of(call.find("RouteTableId", .@"route-table") orelse return ResourceType.@"route-table".not_found_code());
    const subnet = call.index_of(call.find("SubnetId", .subnet) orelse return ResourceType.subnet.not_found_code());
    const all = &call.ec2.routes;
    for (all.associations[0..all.associations_len]) |association| {
        if (association.subnet == subnet) return "Resource.AlreadyAssociated";
    }
    if (all.associations_len == all.associations.len) return "InternalError";
    const association = &all.associations[all.associations_len];
    all.associations_len += 1;
    var buffer: [32]u8 = undefined;
    const id = std.fmt.bufPrint(&buffer, "rtbassoc-{x:0>17}", .{all.associations_len}) catch unreachable;
    association.* = .{ .id = .from(id), .table = table, .subnet = subnet };
    try call.writer.print("<associationId>{s}</associationId><associationState><state>associated</state></associationState>", .{id});
    return null;
}

pub fn describe_route_tables(call: Call) Call.Result {
    return call.describe(.@"route-table", "routeTableSet", "RouteTableId.{d}");
}

/// Writes what a route table has besides its tags. `vpc` is its VPC.
pub fn write_table(call: Call, table: *const Resource, vpc: *const Resource) Writer.Error!void {
    const writer = call.writer;
    const index = call.index_of(table);
    const id = table.id.slice();
    try writer.print("<routeTableId>{s}</routeTableId><vpcId>{s}</vpcId><ownerId>111122223333</ownerId><routeSet>", .{ id, vpc.id.slice() });
    // An example of AWS's model leaves out the origin of this route.
    try writer.print("<item><destinationCidrBlock>{s}</destinationCidrBlock><gatewayId>local</gatewayId><state>active</state></item>", .{vpc.cidr_block.slice()});
    const all = &call.ec2.routes;
    for (all.routes[0..all.routes_len]) |*route| {
        if (route.table != index) continue;
        try writer.print("<item><{s}>{s}</{s}>", .{ route.destination_element, route.destination.slice(), route.destination_element });
        switch (route.target) {
            .gateway => |*target| try writer.print("<gatewayId>{s}</gatewayId>", .{target.slice()}),
            .egress_only_internet_gateway => |*target| try writer.print("<egressOnlyInternetGatewayId>{s}</egressOnlyInternetGatewayId>", .{target.slice()}),
            .nat_gateway => |*target| try writer.print("<natGatewayId>{s}</natGatewayId>", .{target.slice()}),
            .network_interface => |*target| try writer.print("<networkInterfaceId>{s}</networkInterfaceId>", .{target.slice()}),
            .vpc_peering_connection => |*target| try writer.print("<vpcPeeringConnectionId>{s}</vpcPeeringConnectionId>", .{target.slice()}),
            .transit_gateway => |*target| try writer.print("<transitGatewayId>{s}</transitGatewayId>", .{target.slice()}),
            .xml => |*elements| try writer.writeAll(elements.slice()),
        }
        try writer.print("<state>active</state><origin>{s}</origin></item>", .{route.origin});
    }
    try writer.writeAll("</routeSet><associationSet>");
    if (table.is_main) try writer.print("<item><routeTableAssociationId>rtbassoc-main</routeTableAssociationId><routeTableId>{s}</routeTableId><main>true</main><associationState><state>associated</state></associationState></item>", .{id});
    for (all.associations[0..all.associations_len]) |*association| {
        if (association.table != index) continue;
        const subnet_id = call.ec2.resources[association.subnet].id.slice();
        try writer.print("<item><routeTableAssociationId>{s}</routeTableAssociationId><routeTableId>{s}</routeTableId><subnetId>{s}</subnetId><main>false</main>", .{ association.id.slice(), id, subnet_id });
        if (association.state) |state| try writer.print("<associationState><state>{s}</state></associationState>", .{state});
        try writer.writeAll("</item>");
    }
    try writer.writeAll("</associationSet><propagatingVgwSet/>");
}
