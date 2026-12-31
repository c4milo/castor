//! The route tables of a transit gateway: `aws_transit_gateway_route_table`, the attachments that use one, the attachments
//! that add their routes to one, and its static routes.
const std = @import("std");
const alondra = @import("alondra");
const cidr = @import("../builtin/cidr.zig");
const dique = @import("dique");
const scope_module = @import("scope.zig");
const transit_gateway = @import("transit_gateway.zig");
const vpn = @import("vpn.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const TransitGatewayAttachment = transit_gateway.TransitGatewayAttachment;

/// AWS::EC2::TransitGatewayRouteTable
pub const TransitGatewayRouteTable = struct {
    name: []const u8,
    transit_gateway: Handle(transit_gateway.TransitGateway),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = scope_module.tag_name_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "transit_gateway";
};

/// AWS::EC2::TransitGatewayRouteTableAssociation. The traffic that comes from the attachment follows the routes of the table.
pub const TransitGatewayRouteTableAssociation = struct {
    transit_gateway_route_table: Handle(TransitGatewayRouteTable),
    transit_gateway_attachment: ?Handle(TransitGatewayAttachment) = null,
    /// A VPN connection to the gateway, which is an attachment too.
    vpn_connection: ?Handle(vpn.VpnConnection) = null,

    /// AWS allows one table for each attachment.
    pub const key: Key = .{ .fields = &.{ "transit_gateway_attachment", "vpn_connection" } };
    pub const parent = "transit_gateway_route_table";

    pub fn check(association: TransitGatewayRouteTableAssociation, scope: Scope) Error!void {
        if (scope_module.count_given(association, attachments) != 1) return scope.fail("the association needs exactly one of transit_gateway_attachment and vpn_connection", .{});
        try check_attachment(scope, association);
        const table = scope.resources.get(association.transit_gateway_route_table);
        const gateway = scope.resources.get(table.transit_gateway);
        if (gateway.default_route_table_association == .enable) return scope.refuse("transit_gateway_route_table", "the transit gateway {s} needs default_route_table_association = \"disable\", because AWS puts each attachment in its default route table without it", .{gateway.name});
    }
};

/// AWS::EC2::TransitGatewayRouteTablePropagation. The table gets a route to each network behind the attachment.
pub const TransitGatewayRouteTablePropagation = struct {
    transit_gateway_route_table: Handle(TransitGatewayRouteTable),
    transit_gateway_attachment: ?Handle(TransitGatewayAttachment) = null,
    /// A VPN connection to the gateway, which is an attachment too.
    vpn_connection: ?Handle(vpn.VpnConnection) = null,

    pub const key: Key = .{ .fields = &.{ "transit_gateway_route_table", "transit_gateway_attachment", "vpn_connection" } };
    pub const parent = "transit_gateway_route_table";

    pub fn check(propagation: TransitGatewayRouteTablePropagation, scope: Scope) Error!void {
        if (scope_module.count_given(propagation, attachments) != 1) return scope.fail("the propagation needs exactly one of transit_gateway_attachment and vpn_connection", .{});
        try check_attachment(scope, propagation);
    }
};

/// AWS::EC2::TransitGatewayRoute, a static route.
pub const TransitGatewayRoute = struct {
    transit_gateway_route_table: Handle(TransitGatewayRouteTable),
    /// A block of IPv4 or of IPv6.
    destination_cidr_block: []const u8,
    transit_gateway_attachment: ?Handle(TransitGatewayAttachment) = null,
    /// A VPN connection to the gateway, which is an attachment too.
    vpn_connection: ?Handle(vpn.VpnConnection) = null,
    /// Whether the gateway drops the traffic to this destination.
    blackhole: bool = false,

    pub const rules = .{
        .destination_cidr_block = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{ "transit_gateway_route_table", "destination_cidr_block" } };
    pub const parent = "transit_gateway_route_table";

    pub fn check(route: TransitGatewayRoute, scope: Scope) Error!void {
        const text = route.destination_cidr_block;
        const is_ipv6 = std.mem.findScalar(u8, text, ':') != null;
        if (is_ipv6) try route.check_ipv6_destination(scope) else _ = try scope.check_block("destination_cidr_block", text);
        if (scope_module.count_given(route, attachments) + @intFromBool(route.blackhole) != 1) return scope.fail("the route needs exactly one of transit_gateway_attachment, vpn_connection and blackhole = True", .{});
        try check_attachment(scope, route);
    }

    fn check_ipv6_destination(route: TransitGatewayRoute, scope: Scope) Error!void {
        const text = route.destination_cidr_block;
        _ = try scope.check_ipv6_block("destination_cidr_block", text);
        var routes = scope.resources.all(TransitGatewayRoute);
        while (routes.next()) |other| {
            const other_text = other.destination_cidr_block;
            // `refuse_duplicate` finds the same text.
            if (other.transit_gateway_route_table.index != route.transit_gateway_route_table.index or std.mem.eql(u8, other_text, text)) continue;
            if (cidr.is_same_ipv6(other_text, text)) return scope.refuse("destination_cidr_block", "{s} is the same block as {s}, for which the table has a route already", .{ text, other_text });
        }
    }
};

/// The fields that name an attachment.
const attachments = .{ "transit_gateway_attachment", "vpn_connection" };

/// Refuses an attachment of another transit gateway than that of the route table.
fn check_attachment(scope: Scope, declared: anytype) Error!void {
    const table = scope.resources.get(declared.transit_gateway_route_table);
    inline for (attachments) |field| {
        if (@field(declared, field)) |handle| {
            const attachment = scope.resources.get(handle);
            const gateway: ?Handle(transit_gateway.TransitGateway) = attachment.transit_gateway;
            const is_same = gateway != null and gateway.?.index == table.transit_gateway.index;
            if (!is_same) return scope.refuse(field, "{s} is not an attachment of {s}, the transit gateway of the route table {s}", .{ attachment.name, scope.resources.get(table.transit_gateway).name, table.name });
        }
    }
}
