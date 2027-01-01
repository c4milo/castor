//! What `castor adopt` takes from the NAT gateways and the route tables of AWS. network_adoption.zig says what each type
//! declares.
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const resource_state = @import("resource_state.zig");
const draft_module = @import("../../adopt/draft.zig");
const route = @import("route.zig");
const route_comparison = @import("route_comparison.zig");

const KnownElement = aws.unknown_elements.KnownElement;
const Resource = draft_module.Resource;

pub const NatGateway = struct {
    pub const Kind = route_comparison.NatGateway;

    pub const known = [_]KnownElement{
        .{ .path = "natGatewayId" },
        .{ .path = "state" },
        .{ .path = "createTime" },
        .{ .path = "deleteTime" },
        .{ .path = "failureCode" },
        .{ .path = "failureMessage" },
        .{ .path = "subnetId" },
        .{ .path = "vpcId" },
        .{ .path = "tagSet" },
        .{ .path = "connectivityType" },
        .{ .path = "availabilityMode" },
        .{ .path = "natGatewayAddressSet.allocationId" },
        .{ .path = "natGatewayAddressSet.associationId" },
        .{ .path = "natGatewayAddressSet.networkInterfaceId" },
        .{ .path = "natGatewayAddressSet.privateIp" },
        .{ .path = "natGatewayAddressSet.publicIp" },
        .{ .path = "natGatewayAddressSet.status" },
        .{ .path = "natGatewayAddressSet.failureMessage" },
        // castor has one address for a gateway. `fill` reports the others.
        .{ .path = "natGatewayAddressSet.isPrimary" },
    };

    pub fn fill(reader: anytype, resource: *Resource, actual: anytype) !void {
        const is_private = std.mem.eql(u8, actual.connectivity_type orelse "public", "private");
        if (is_private) return resource.leave_out(.not_supported, "It is a private NAT gateway, and castor has only public ones");
        const is_regional = std.mem.eql(u8, actual.availability_mode orelse "zonal", "regional");
        const subnet_id = actual.subnet_id orelse "";
        if (is_regional or subnet_id.len == 0) return resource.leave_out(.not_supported, "It is a NAT gateway for a whole region, and castor has only those of one subnet");
        const address_id = route_comparison.find_primary_address(actual.nat_gateway_addresses) orelse return resource.leave_out(.not_supported, "It has no elastic IP");
        resource.add("subnet", .{ .reference = try reader.keep(subnet_id) });
        resource.add("eip", .{ .reference = try reader.keep(address_id) });
        for (actual.nat_gateway_addresses) |address| {
            if (address.is_primary orelse true) continue;
            try reader.draft.add_undeclared_setting(resource, "natGatewayAddressSet", address.allocation_id orelse address.public_ip orelse "another address");
        }
    }
};

pub const RouteTable = struct {
    pub const Kind = route_comparison.RouteTable;

    pub const known = [_]KnownElement{
        .{ .path = "routeTableId" },
        .{ .path = "ownerId" },
        .{ .path = "vpcId" },
        .{ .path = "tagSet" },
        // Each route becomes a resource, or `add_route` says why it does not.
        .{ .path = "routeSet" },
        .{ .path = "associationSet.main" },
        .{ .path = "associationSet.routeTableAssociationId" },
        .{ .path = "associationSet.routeTableId" },
        .{ .path = "associationSet.subnetId" },
        .{ .path = "associationSet.associationState" },
    };

    pub fn fill(reader: anytype, resource: *Resource, actual: anytype) !void {
        resource.add("vpc", .{ .reference = try reader.keep(actual.vpc_id orelse return error.IncompleteAnswer) });
        for (actual.associations) |association| {
            if (association.main orelse false) resource.leave_out(.main_route_table, "");
        }
        for (actual.routes) |actual_route| try add_route(reader, resource, actual_route);
        for (actual.associations) |association| {
            const subnet_id = association.subnet_id orelse continue;
            if (!resource_state.is_in_use(association.association_state)) continue;
            const part = try reader.add_part("aws.subnet_route_table_association", association.route_table_association_id);
            part.add("subnet", .{ .reference = try reader.keep(subnet_id) });
            part.add("route_table", .{ .reference = resource.id });
        }
    }

    /// The parameters of `aws.route` for the destinations in an answer, which have the same names there.
    const destinations = .{ "destination_cidr_block", "destination_ipv6_cidr_block", "destination_prefix_list_id" };

    fn add_route(reader: anytype, table: *const Resource, actual: anytype) !void {
        const gateway_id = actual.gateway_id orelse "";
        const origin = actual.origin orelse "";
        // A virtual private gateway makes such a route, and `propagatingVgwSet` has its ID.
        if (std.mem.eql(u8, origin, "EnableVgwRoutePropagation")) return;
        // AWS makes a route for each block of the VPC.
        if (std.mem.eql(u8, gateway_id, "local")) return;
        const parameter, const destination = inline for (destinations) |name| {
            if (@field(actual, name)) |text| break .{ name, text };
        } else return error.IncompleteAnswer;
        const part = try reader.add_part("aws.route", try reader.draft.print("{s} {s}", .{ table.id, destination }));
        part.add("route_table", .{ .reference = table.id });
        part.add(parameter, .{ .text = try reader.keep(destination) });
        if (std.mem.eql(u8, origin, "Advertisement")) part.leave_out(.other_owner, "a route server of the VPC");
        const is_of_endpoint = std.mem.startsWith(u8, gateway_id, "vpce-") and actual.destination_prefix_list_id != null;
        if (is_of_endpoint) part.leave_out(.other_owner, try reader.draft.print("the VPC endpoint {s}", .{gateway_id}));
        if (std.mem.eql(u8, actual.state, "blackhole")) try reader.draft.add_undeclared_setting(part, "state", "blackhole");
        if (std.mem.eql(u8, origin, "CreateRouteTable")) part.leave_out(.not_supported, "It is the route that AWS makes for a block of the VPC, with another target, and castor cannot change that route");
        const field, const target_id = find_target(actual, gateway_id) orelse return part.leave_out(.not_supported, "castor has no route to a target of this type");
        part.add(field, .{ .reference = try reader.keep(target_id) });
    }

    /// The parameter for the target of a route, and the ID of the target.
    fn find_target(actual: anytype, gateway_id: []const u8) ?struct { []const u8, []const u8 } {
        if (gateway_id.len > 0) return .{ gateway_parameter(gateway_id) orelse return null, gateway_id };
        inline for (route.targets) |target| {
            if (comptime std.mem.eql(u8, target[1], "gateway_id")) continue;
            if (@field(actual, target[1])) |id| return .{ target[0], id };
        }
        return null;
    }

    /// An answer has one element for three types of gateways, and only the ID tells them apart.
    fn gateway_parameter(id: []const u8) ?[]const u8 {
        const parameters = [_][2][]const u8{ .{ "igw-", "internet_gateway" }, .{ "vgw-", "vpn_gateway" }, .{ "vpce-", "vpc_endpoint" } };
        for (parameters) |parameter| {
            if (std.mem.startsWith(u8, id, parameter[0])) return parameter[1];
        }
        return null;
    }
};
