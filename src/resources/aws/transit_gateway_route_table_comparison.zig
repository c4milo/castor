//! Compares the route tables of the transit gateways, with their associations, propagations and static routes, with those of
//! AWS.
//!
//! castor does not list an association, a propagation or a route that no file declares, because AWS gives them no tags.
const std = @import("std");
const alondra = @import("alondra");
const aws = @import("aws");
const cidr = @import("../../builtin/cidr.zig");
const comparison = @import("comparison.zig");
const location = @import("location.zig");
const route_table = @import("transit_gateway_route_table.zig");

const Differences = comparison.Differences;
const ec2 = aws.ec2;
const Region = alondra.Handle(location.Region);
const State = comparison.State;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(TransitGatewayRouteTable);
    try compare_associations(reader);
    try compare_propagations(reader);
    try compare_routes(reader);
}

const TransitGatewayRouteTable = struct {
    pub const Declared = route_table.TransitGatewayRouteTable;
    pub const Describe = ec2.DescribeTransitGatewayRouteTables;
    pub const has_tag_filter = false;
    pub const list = "transit_gateway_route_tables";
    pub const id = "transit_gateway_route_table_id";

    pub fn compare(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        try differences.check_optional_id("transit_gateway", reader.id_of(declared.transit_gateway), actual.transit_gateway_id, .replacement);
    }
};

/// Whether the answer is about the attachment that a resource of the files names. An answer names a VPN connection as the
/// resource of its attachment.
fn is_attachment_of(reader: anytype, declared: anytype, actual: anytype) bool {
    if (declared.transit_gateway_attachment) |handle| return is_same_id(reader.id_of(handle), actual.transit_gateway_attachment_id);
    if (declared.vpn_connection) |handle| return is_same_id(reader.id_of(handle), actual.resource_id);
    return false;
}

fn is_same_id(declared: ?[]const u8, actual: ?[]const u8) bool {
    return std.mem.eql(u8, declared orelse return false, actual orelse return false);
}

fn compare_associations(reader: anytype) !void {
    const Declared = route_table.TransitGatewayRouteTableAssociation;
    const Page = struct {
        reader: @TypeOf(reader),
        region: Region,

        pub fn take(page: @This(), output: ec2.DescribeTransitGatewayAttachments.Output) !void {
            for (page.reader.resources.entries.items, page.reader.comparison.states.items) |*entry, *state| {
                const declared = entry.as(Declared) orelse continue;
                if (page.reader.region_of(declared).index != page.region.index) continue;
                for (output.transit_gateway_attachments) |actual| {
                    if (is_attachment_of(page.reader, declared, actual)) try compare_association(page.reader, declared, actual, state);
                }
            }
        }
    };
    if (!declares(reader, Declared)) return;
    reader.set_missing(Declared);
    for (0..reader.resources.providers.aws.regions.items.len) |index| {
        const region: Region = .{ .index = @intCast(index) };
        try reader.each_page(region, ec2.DescribeTransitGatewayAttachments{}, Page{ .reader = reader, .region = region });
    }
}

fn compare_association(reader: anytype, declared: anytype, actual: anytype, state: *State) !void {
    const association = actual.association orelse return;
    if (!comparison.is_in_use(actual.association)) return;
    const differences = reader.comparison.new_differences();
    try differences.check_optional_id("transit_gateway_route_table", reader.id_of(declared.transit_gateway_route_table), association.transit_gateway_route_table_id, .replacement);
    state.* = .{ .found = .{ .id = null, .differences = differences.all() } };
}

fn compare_propagations(reader: anytype) !void {
    const Declared = route_table.TransitGatewayRouteTablePropagation;
    const Page = struct {
        reader: @TypeOf(reader),
        declared: Declared,
        state: *State,

        pub fn take(page: @This(), output: ec2.GetTransitGatewayRouteTablePropagations.Output) !void {
            for (output.transit_gateway_route_table_propagations) |actual| {
                if (!is_attachment_of(page.reader, page.declared, actual) or !is_active(actual.state, &.{ "enabling", "enabled" })) continue;
                // A propagation has nothing but its table and its attachment.
                page.state.* = .{ .found = .{ .id = null, .differences = &.{} } };
            }
        }
    };
    reader.set_missing(Declared);
    for (reader.resources.entries.items, reader.comparison.states.items) |*entry, *state| {
        const declared = entry.as(Declared) orelse continue;
        const table = reader.id_of(declared.transit_gateway_route_table) orelse continue;
        const request: ec2.GetTransitGatewayRouteTablePropagations = .{ .transit_gateway_route_table_id = table };
        try reader.each_page(reader.region_of(declared), request, Page{ .reader = reader, .declared = declared, .state = state });
    }
}

fn compare_routes(reader: anytype) !void {
    const Declared = route_table.TransitGatewayRoute;
    reader.set_missing(Declared);
    for (reader.resources.entries.items, reader.comparison.states.items) |*entry, *state| {
        const declared = entry.as(Declared) orelse continue;
        const table = reader.id_of(declared.transit_gateway_route_table) orelse continue;
        // AWS writes an IPv6 block in its own way.
        var buffer: [64]u8 = undefined;
        const destination = std.fmt.bufPrint(&buffer, "{f}", .{cidr.Block.parse(declared.destination_cidr_block) catch unreachable}) catch unreachable;
        // A propagated route can have the same destination.
        const request: ec2.SearchTransitGatewayRoutes = .{ .transit_gateway_route_table_id = table, .filters = &.{
            .{ .name = "type", .values = &.{"static"} },
            .{ .name = "route-search.exact-match", .values = &.{destination} },
        } };
        const output = try reader.call(reader.region_of(declared), request, reader.comparison.resource_answer);
        for (output.routes) |actual| {
            if (is_active(actual.state, &.{ "pending", "active", "blackhole" })) try compare_route(reader, declared, actual, state);
        }
    }
}

/// A route whose attachment is gone has the state `blackhole` too, and it still names the attachment.
fn compare_route(reader: anytype, declared: route_table.TransitGatewayRoute, actual: anytype, state: *State) !void {
    const differences = reader.comparison.new_differences();
    const attachments = actual.transit_gateway_attachments;
    try differences.check_boolean("blackhole", declared.blackhole, attachments.len == 0 and is_active(actual.state, &.{"blackhole"}), .in_place);
    const attachment_id = if (attachments.len > 0) attachments[0].transit_gateway_attachment_id else null;
    const resource_id = if (attachments.len > 0) attachments[0].resource_id else null;
    if (declared.transit_gateway_attachment) |handle| try differences.check_optional_id("transit_gateway_attachment", reader.id_of(handle), attachment_id, .in_place);
    if (declared.vpn_connection) |handle| try differences.check_optional_id("vpn_connection", reader.id_of(handle), resource_id, .in_place);
    state.* = .{ .found = .{ .id = null, .differences = differences.all() } };
}

fn declares(reader: anytype, comptime Declared: type) bool {
    var declared = reader.resources.all(Declared);
    return declared.next() != null;
}

/// Whether AWS has something in this state, or is about to have it.
fn is_active(state: ?[]const u8, active: []const []const u8) bool {
    for (active) |name| {
        if (std.mem.eql(u8, name, state orelse return false)) return true;
    }
    return false;
}
