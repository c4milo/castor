//! Compares the NAT gateways and the route tables of route.zig, with their routes and associations, with those of AWS.
//!
//! castor does not list a route or an association that no file declares, because AWS gives them no tags.
const cidr = @import("../../builtin/cidr.zig");
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const resource_state = @import("resource_state.zig");
const grouped_reader = @import("grouped_reader.zig");
const limits = @import("../../limits.zig");
const route = @import("route.zig");

const Differences = comparison.Differences;
const ec2 = aws.ec2;
const Region = grouped_reader.Region;
const State = comparison.State;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(NatGateway);
    reader.set_missing(route.Route);
    try reader.compare_tagged(RouteTable);
    try compare_associations(reader);
}

pub const NatGateway = struct {
    pub const Declared = route.NatGateway;
    pub const Describe = ec2.DescribeNatGateways;
    pub const ignores_tag_filter = true;
    pub const list = "nat_gateways";
    pub const id = "nat_gateway_id";
    pub const id_prefix = .nat;
    pub const id_filter = "nat-gateway-id";
    pub const vpc_filter = "vpc-id";
    pub const failed_states: []const []const u8 = &.{"failed"};

    pub fn compare(reader: anytype, differences: Differences, declared: route.NatGateway, actual: anytype) !void {
        // A gateway for a whole region has no subnet.
        try differences.check_optional_id("subnet", reader.id_of(declared.subnet), actual.subnet_id, .replacement);
        try differences.check_optional_id("eip", reader.id_of(declared.eip), find_primary_address(actual.nat_gateway_addresses), .replacement);
    }
};

/// The allocation ID of the address that AWS gave the gateway first. A person can add more, but not change this one.
pub fn find_primary_address(addresses: anytype) ?[]const u8 {
    for (addresses) |address| {
        if (address.is_primary orelse true) return address.allocation_id;
    }
    return null;
}

pub const RouteTable = struct {
    pub const Declared = route.RouteTable;
    pub const Describe = ec2.DescribeRouteTables;
    pub const list = "route_tables";
    pub const id = "route_table_id";
    pub const id_prefix = .rtb;
    pub const id_filter = "route-table-id";
    pub const vpc_filter = "vpc-id";

    pub fn compare(reader: anytype, differences: Differences, declared: route.RouteTable, actual: anytype) !void {
        try differences.check_id("vpc", reader.id_of(declared.vpc), actual.vpc_id, .replacement);
    }

    /// Compares the routes that the files declare for the table.
    pub fn compare_parts(reader: anytype, index: usize, actual: anytype) !void {
        for (reader.resources.entries.items, reader.comparison.states.items) |entry, *state| {
            const declared = entry.as(route.Route) orelse continue;
            if (declared.route_table.index != index) continue;
            const actual_route = try find_route(reader, actual.routes, declared) orelse continue;
            const differences = reader.comparison.new_differences();
            try compare_target(reader, differences, declared, actual_route);
            state.* = .{ .found = .{ .id = null, .differences = differences.all() } };
        }
    }
};

fn compare_target(reader: anytype, differences: Differences, declared: route.Route, actual: anytype) !void {
    inline for (route.targets) |target| {
        const field = target[0];
        if (@field(declared, field)) |handle| return differences.check_optional_id(field, reader.id_of(handle), find_target(actual), .in_place);
    }
    // The check of a route refuses one without a target.
    unreachable;
}

/// The ID or the ARN of the target that the route has at AWS, of any type.
fn find_target(actual: anytype) ?[]const u8 {
    inline for (route.targets) |target| {
        if (@field(actual, target[1])) |id| return id;
    }
    // No file can declare these. AWS can give the network interface of an instance too, which the first loop finds.
    inline for (.{ "carrier_gateway_id", "core_network_arn", "local_gateway_id", "odb_network_arn", "instance_id" }) |field| {
        if (@field(actual, field)) |id| return id;
    }
    return null;
}

/// The route that a request made. A virtual private gateway can add another one for the same block.
fn find_route(reader: anytype, routes: anytype, declared: route.Route) comparison.Comparison.Error!?@typeInfo(@TypeOf(routes)).pointer.child {
    for (routes) |actual| {
        if (!has_destination(reader, actual, declared)) continue;
        if (std.mem.eql(u8, actual.origin orelse return error.IncompleteAnswer, "CreateRoute")) return actual;
    }
    return null;
}

fn has_destination(reader: anytype, actual: anytype, declared: route.Route) bool {
    if (declared.destination_cidr_block) |block| return std.mem.eql(u8, actual.destination_cidr_block orelse return false, block);
    // AWS writes an IPv6 block in its own way.
    if (declared.destination_ipv6_cidr_block) |block| return cidr.is_same_ipv6(actual.destination_ipv6_cidr_block orelse return false, block);
    // Null when AWS does not have the declared list.
    const list_id = if (declared.destination_prefix_list) |handle| reader.id_of(handle) else declared.destination_prefix_list_id;
    return std.mem.eql(u8, actual.destination_prefix_list_id orelse return false, list_id orelse return false);
}

/// A subnet has at most one association, which can be with a table that castor does not know.
fn compare_associations(reader: anytype) !void {
    const Declared = route.SubnetRouteTableAssociation;
    const Group = struct {
        reader: @TypeOf(reader),
        region: Region = undefined,

        pub fn id_of(group: @This(), declared: Declared, _: State) ?[]const u8 {
            return group.reader.id_of(declared.subnet);
        }

        pub fn read(group: @This(), region: Region, subnet_ids: []const []const u8) !void {
            const page: @This() = .{ .reader = group.reader, .region = region };
            try group.reader.each_page(region, ec2.DescribeRouteTables{ .filters = &.{.{ .name = "association.subnet-id", .values = subnet_ids }} }, page);
        }

        pub fn take(page: @This(), output: ec2.DescribeRouteTables.Output) !void {
            for (output.route_tables) |actual| {
                for (page.reader.resources.entries.items, page.reader.comparison.states.items) |*entry, *state| {
                    const declared = entry.as(Declared) orelse continue;
                    if (page.reader.region_of(declared).index == page.region.index) try compare_association(page.reader, declared, actual, state);
                }
            }
        }
    };
    reader.set_missing(Declared);
    try grouped_reader.each_group(reader, Declared, limits.filter_values_max, Group{ .reader = reader });
}

fn compare_association(reader: anytype, declared: route.SubnetRouteTableAssociation, actual: anytype, state: *State) !void {
    const association_id = find_association(actual.associations, reader.id_of(declared.subnet) orelse return) orelse return;
    const differences = reader.comparison.new_differences();
    try differences.check_id("route_table", reader.id_of(declared.route_table), actual.route_table_id, .in_place);
    state.* = .{ .found = .{ .id = try reader.comparison.copy(association_id), .differences = differences.all() } };
}

fn find_association(associations: anytype, subnet_id: []const u8) ?[]const u8 {
    for (associations) |association| {
        if (!std.mem.eql(u8, association.subnet_id orelse continue, subnet_id)) continue;
        if (resource_state.is_in_use(association.association_state)) return association.route_table_association_id;
    }
    return null;
}
