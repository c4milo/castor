//! The resources that a program in a subnet uses from its first second: the routes, the network ACL, the DHCP options, the
//! endpoints and the internet gateway. AWS starts an instance without them, but then the first commands of the instance can
//! fail, because they have no network.
const std = @import("std");
const data_source = @import("data_source.zig");
const limits = @import("../../limits.zig");
const network = @import("network.zig");
const network_acl = @import("network_acl.zig");
const route = @import("route.zig");
const Handle = @import("alondra").Handle;
const Scope = @import("../scope.zig").Scope;
const VpcDhcpOptionsAssociation = @import("dhcp_options.zig").VpcDhcpOptionsAssociation;
const VpcEndpoint = @import("vpc_endpoint.zig").VpcEndpoint;

/// Positions in the `ResourceList`. With a set, the work does not grow with the number of subnets.
const Positions = std.StaticBitSet(limits.resources_max);

/// Makes a resource with programs in the subnets wait for what earlier calls declare for their network. All the subnets are
/// in one VPC, and there is at least one.
pub fn depend_on_network(scope: Scope, handles: []const Handle(network.Subnet)) void {
    const vpc = scope.resources.get(handles[0]).vpc;
    var subnets: Positions = .initEmpty();
    var has_public_subnet = false;
    for (handles) |handle| {
        // No file can change the network of a subnet that castor only reads.
        if (data_source.position_of(handle) != null) continue;
        subnets.set(handle.index);
        has_public_subnet = has_public_subnet or scope.resources.declared(handle).map_public_ip_on_launch;
    }
    // CloudFormation asks for this too, in "DependsOn attribute".
    if (has_public_subnet) {
        if (network.VpcGatewayAttachment.find_internet_gateway(scope, vpc)) |attachment| scope.depend_on(attachment);
    }
    scope.depend_on_all(VpcDhcpOptionsAssociation, "vpc", vpc);
    scope.depend_on_all(VpcEndpoint, "vpc", vpc);
    add_nat_gateway_subnets(scope, &subnets);
    const tables = depend_on_associations(scope, route.SubnetRouteTableAssociation, "route_table", subnets);
    depend_on_parts(scope, route.Route, "route_table", tables);
    const acls = depend_on_associations(scope, network_acl.SubnetNetworkAclAssociation, "network_acl", subnets);
    depend_on_parts(scope, network_acl.NetworkAclEntry, "network_acl", acls);
}

/// Adds the subnet of each NAT gateway that a route of the subnets leads to. The traffic goes through that subnet too.
fn add_nat_gateway_subnets(scope: Scope, subnets: *Positions) void {
    var tables: Positions = .initEmpty();
    var associations = scope.resources.all(route.SubnetRouteTableAssociation);
    while (associations.next()) |association| {
        if (subnets.isSet(association.subnet.index)) tables.set(association.route_table.index);
    }
    var routes = scope.resources.all(route.Route);
    while (routes.next()) |declared| {
        const gateway = declared.nat_gateway orelse continue;
        const subnet = scope.resources.get(gateway).subnet;
        if (tables.isSet(declared.route_table.index) and data_source.position_of(subnet) == null) subnets.set(subnet.index);
    }
}

/// Depends on the associations of the subnets, and returns what they name in `field`.
fn depend_on_associations(scope: Scope, comptime Type: type, comptime field: []const u8, subnets: Positions) Positions {
    var named: Positions = .initEmpty();
    var associations = scope.resources.all(Type);
    while (associations.next()) |association| {
        if (!subnets.isSet(association.subnet.index)) continue;
        scope.depend_on(associations.handle());
        named.set(@field(association, field).index);
    }
    return named;
}

/// Depends on each earlier resource of a type whose `field` names one of `owners`.
fn depend_on_parts(scope: Scope, comptime Type: type, comptime field: []const u8, owners: Positions) void {
    var parts = scope.resources.all(Type);
    while (parts.next()) |part| {
        if (owners.isSet(@field(part, field).index)) scope.depend_on(parts.handle());
    }
}
