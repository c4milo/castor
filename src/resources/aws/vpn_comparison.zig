//! Compares the VPN connections, with their gateways and their static routes, with those of AWS.
//!
//! castor does not list a static route that no file declares, because AWS gives it no tags.
const std = @import("std");
const aws = @import("aws");
const cidr = @import("../../builtin/cidr.zig");
const comparison = @import("comparison.zig");
const vpn = @import("vpn.zig");
const vpn_tunnel_options = @import("vpn_tunnel_options.zig");

const Differences = comparison.Differences;
const ec2 = aws.ec2;
const Error = comparison.Comparison.Error;
const VpnTunnelOptionsSpecification = vpn_tunnel_options.VpnTunnelOptionsSpecification;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare_gateways(reader: anytype) !void {
    try reader.compare_tagged(CustomerGateway);
    try reader.compare_tagged(VpnGateway);
}

pub fn compare_connections(reader: anytype) !void {
    reader.set_missing(vpn.VpnConnectionRoute);
    try reader.compare_tagged(VpnConnection);
}

const CustomerGateway = struct {
    pub const Declared = vpn.CustomerGateway;
    pub const Describe = ec2.DescribeCustomerGateways;
    pub const list = "customer_gateways";
    pub const id = "customer_gateway_id";
    pub const id_prefix = .cgw;

    pub fn compare(_: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        // AWS writes an IPv6 address in its own way.
        const has_same_address = std.meta.eql(cidr.Address.parse(actual.ip_address orelse ""), declared.address());
        if (!has_same_address) try differences.check_optional_text("ip_address", declared.ip_address, actual.ip_address, .replacement);
        const number = actual.bgp_asn_extended orelse actual.bgp_asn orelse return error.IncompleteAnswer;
        try differences.check_number("bgp_asn", declared.bgp_asn, @as(?i64, std.fmt.parseInt(i64, number, 10) catch return error.IncompleteAnswer), .replacement);
        try differences.check_optional_text("device_name", declared.device_name, actual.device_name, .replacement);
    }
};

const VpnGateway = struct {
    pub const Declared = vpn.VpnGateway;
    pub const Describe = ec2.DescribeVpnGateways;
    pub const list = "vpn_gateways";
    pub const id = "vpn_gateway_id";
    pub const id_prefix = .vgw;

    pub fn compare(_: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        try differences.check_number("amazon_side_asn", declared.amazon_side_asn, actual.amazon_side_asn, .replacement);
    }
};

const VpnConnection = struct {
    pub const Declared = vpn.VpnConnection;
    pub const Describe = ec2.DescribeVpnConnections;
    pub const list = "vpn_connections";
    pub const id = "vpn_connection_id";
    pub const id_prefix = .vpn;

    pub fn compare(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        const options: @typeInfo(@TypeOf(actual.options)).optional.child = actual.options orelse .{};
        // ModifyVpnConnection changes the gateway at each end.
        try differences.check_optional_id("customer_gateway", reader.id_of(declared.customer_gateway), actual.customer_gateway_id, .in_place);
        if (declared.vpn_gateway) |handle| try differences.check_optional_id("vpn_gateway", reader.id_of(handle), find_gateway(actual), .in_place);
        if (declared.transit_gateway) |handle| try differences.check_optional_id("transit_gateway", reader.id_of(handle), find_gateway(actual), .in_place);
        try compare_options(differences, declared, options);
        const storage: vpn.PreSharedKeyStorage = if (actual.pre_shared_key_arn == null) .Standard else .SecretsManager;
        try differences.check_text("pre_shared_key_storage", @tagName(declared.pre_shared_key_storage), @tagName(storage), .in_place);
        try compare_tunnels(differences, declared.vpn_tunnel_options_specifications, options.tunnel_options);
    }

    /// Compares the static routes that the files declare for the connection.
    pub fn compare_parts(reader: anytype, index: usize, actual: anytype) !void {
        for (reader.resources.entries.items, reader.comparison.states.items) |entry, *state| {
            const declared = entry.as(vpn.VpnConnectionRoute) orelse continue;
            if (declared.vpn_connection.index != index) continue;
            // A route has nothing but its destination.
            if (has_route(actual.routes, declared.destination_cidr_block)) state.* = .{ .found = .{ .id = null, .differences = &.{} } };
        }
    }
};

/// The ID or the ARN of what the connection ends at on the side of AWS, of any type.
fn find_gateway(actual: anytype) ?[]const u8 {
    // No file can declare a VPN concentrator or a core network.
    return actual.vpn_gateway_id orelse actual.transit_gateway_id orelse actual.vpn_concentrator_id orelse actual.core_network_arn;
}

fn has_route(routes: anytype, block: []const u8) bool {
    for (routes) |route| {
        const state = route.state orelse "";
        if (std.mem.eql(u8, state, "deleting") or std.mem.eql(u8, state, "deleted")) continue;
        if (std.mem.eql(u8, route.destination_cidr_block orelse continue, block)) return true;
    }
    return false;
}

/// AWS leaves out an option that a connection does not use, and then the option has AWS's default.
fn compare_options(differences: Differences, declared: vpn.VpnConnection, options: anytype) !void {
    try differences.check_boolean("static_routes_only", declared.static_routes_only, options.static_routes_only orelse false, .replacement);
    try differences.check_boolean("enable_acceleration", declared.enable_acceleration, options.enable_acceleration orelse false, .replacement);
    try differences.check_text("outside_ip_address_type", @tagName(declared.outside_ip_address_type), options.outside_ip_address_type orelse "PublicIpv4", .replacement);
    try differences.check_text("tunnel_inside_ip_version", @tagName(declared.tunnel_inside_ip_version), options.tunnel_inside_ip_version orelse "ipv4", .replacement);
    try differences.check_text("tunnel_bandwidth", @tagName(declared.tunnel_bandwidth), options.tunnel_bandwidth orelse "standard", .in_place);
    inline for (.{ "local_ipv4_network_cidr", "remote_ipv4_network_cidr" }) |field| {
        try compare_network(differences, field, @field(declared, field), @field(options, field), "0.0.0.0/0");
    }
    inline for (.{ "local_ipv6_network_cidr", "remote_ipv6_network_cidr" }) |field| {
        try compare_network(differences, field, @field(declared, field), @field(options, field), "::/0");
    }
}

/// `all` is the block of every address, which AWS takes when a request gives none.
fn compare_network(differences: Differences, field: []const u8, declared: ?[]const u8, actual: ?[]const u8, all: []const u8) !void {
    const expected = declared orelse all;
    const text = actual orelse all;
    // AWS writes an IPv6 block in its own way.
    if (!cidr.is_same_ipv6(expected, text)) try differences.check_text(field, expected, text, .in_place);
}

/// Compares only the options that the files give. AWS does not say which of its tunnels is the first one in the request, so
/// castor takes the order with fewer differences.
fn compare_tunnels(differences: Differences, declared: []const VpnTunnelOptionsSpecification, actual: anytype) !void {
    const parameter = "vpn_tunnel_options_specifications";
    if (declared.len == 0) return;
    if (actual.len < declared.len) return differences.add(parameter, .none, .in_place);
    const count = count_differences(declared, actual, 0);
    const other_count = count_differences(declared, actual, 1);
    if (count == 0 or other_count == 0) return;
    const offset: usize = if (other_count < count) 1 else 0;
    const results = differences.comparison;
    const start = results.ids.items.len;
    for (declared, 0..) |tunnel, index| try add_options(results, index, tunnel, actual[(index + offset) % actual.len]);
    try differences.add(parameter, .{ .ids = results.ids.items[start..] }, .in_place);
}

/// Adds the text of each option of AWS that differs from the declared one.
fn add_options(results: *comparison.Comparison, index: usize, declared: VpnTunnelOptionsSpecification, actual: anytype) !void {
    inline for (@typeInfo(VpnTunnelOptionsSpecification).@"struct".fields) |field| {
        const value = option_of(actual, field.name);
        if (!has_option(@field(declared, field.name), value)) {
            results.ids.appendBounded(try copy_option(results, index, field.name, value)) catch return error.TooManyResults;
        }
    }
}

/// How many declared options differ when each declared tunnel is the one of AWS that is `offset` places after it.
fn count_differences(declared: []const VpnTunnelOptionsSpecification, actual: anytype, offset: usize) usize {
    var count: usize = 0;
    for (declared, 0..) |tunnel, index| {
        const tunnel_of_aws = actual[(index + offset) % actual.len];
        inline for (@typeInfo(VpnTunnelOptionsSpecification).@"struct".fields) |field| {
            count += @intFromBool(!has_option(@field(tunnel, field.name), option_of(tunnel_of_aws, field.name)));
        }
    }
    return count;
}

/// An option of a tunnel at AWS. When AWS leaves it out, it has AWS's default.
fn option_of(tunnel: anytype, comptime name: []const u8) @FieldType(@TypeOf(tunnel), name) {
    const value = @field(tunnel, name);
    return if (@hasField(@TypeOf(vpn_tunnel_options.defaults), name)) value orelse @field(vpn_tunnel_options.defaults, name) else value;
}

/// Whether AWS has the value of an option, or the files give none.
fn has_option(declared: anytype, actual: anytype) bool {
    const Type = @TypeOf(declared);
    if (@typeInfo(Type) == .pointer) return declared.len == 0 or has_same_values(declared, actual);
    const value = declared orelse return true;
    const other = actual orelse return false;
    if (Type == ?[]const u8) return std.mem.eql(u8, value, other) or cidr.is_same_ipv6(value, other);
    return if (@typeInfo(@TypeOf(value)) == .@"enum") std.mem.eql(u8, @tagName(value), other) else value == other;
}

/// Compares two lists without their order. Neither side has a value twice.
fn has_same_values(declared: anytype, actual: anytype) bool {
    if (declared.len != actual.len) return false;
    for (declared) |value| {
        for (actual) |item| {
            const other = item.value orelse continue;
            const is_same = if (@typeInfo(@TypeOf(value)) == .@"enum") std.mem.eql(u8, @tagName(value), other) else value == other;
            if (is_same) break;
        } else return false;
    }
    return true;
}

/// Writes an option of AWS such as `[1].ike_versions = ikev1 ikev2`.
fn copy_option(results: *comparison.Comparison, index: usize, name: []const u8, value: anytype) Error![]const u8 {
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    write_option(&writer, index, name, value) catch return error.TooManyResults;
    return results.copy(writer.buffered());
}

fn write_option(writer: *std.Io.Writer, index: usize, name: []const u8, value: anytype) std.Io.Writer.Error!void {
    try writer.print("[{d}].{s} =", .{ index, name });
    if (@typeInfo(@TypeOf(value)) == .pointer) {
        for (value) |item| try write_value(writer, item.value);
    } else try write_value(writer, value);
}

fn write_value(writer: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    const present = value orelse return writer.writeAll(" None");
    try writer.print(if (@TypeOf(present) == []const u8) " {s}" else " {any}", .{present});
}
