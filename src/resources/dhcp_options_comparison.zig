//! Compares the sets of DHCP options with those of AWS. network_comparison.zig compares their associations, because the
//! answer about a VPC has the ID of its set.
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const dhcp_options = @import("dhcp_options.zig");

const Differences = comparison.Differences;
const ec2 = aws.ec2;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(DhcpOptions);
}

const DhcpOptions = struct {
    pub const Declared = dhcp_options.DhcpOptions;
    pub const Describe = ec2.DescribeDhcpOptions;
    pub const list = "dhcp_options";
    pub const id = "dhcp_options_id";

    pub fn compare(_: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        const options = actual.dhcp_configurations;
        try check_value(differences, "domain_name", declared.domain_name, find_option(options, "domain-name"));
        try check_servers(differences, "domain_name_servers", declared.domain_name_servers, find_option(options, "domain-name-servers"));
        try check_servers(differences, "ntp_servers", declared.ntp_servers, find_option(options, "ntp-servers"));
        try check_servers(differences, "netbios_name_servers", declared.netbios_name_servers, find_option(options, "netbios-name-servers"));
        try check_number(differences, "netbios_node_type", declared.netbios_node_type, find_option(options, "netbios-node-type"));
        try check_number(differences, "ipv6_address_preferred_lease_time", declared.ipv6_address_preferred_lease_time, find_option(options, "ipv6-address-preferred-lease-time"));
    }
};

/// The values of an option, or none when the set does not have the option.
fn find_option(options: anytype, key: []const u8) @FieldType(std.meta.Child(@TypeOf(options)), "values") {
    for (options) |option| {
        if (std.mem.eql(u8, option.key, key)) return option.values;
    }
    return &.{};
}

fn first_of(values: anytype) !?[]const u8 {
    return if (values.len == 0) null else values[0].value orelse error.IncompleteAnswer;
}

fn check_value(differences: Differences, field: []const u8, declared: ?[]const u8, values: anytype) !void {
    const text = try first_of(values) orelse {
        if (declared != null) try differences.add(field, .none, .replacement);
        return;
    };
    try differences.check_text(field, declared orelse "", text, .replacement);
}

fn check_number(differences: Differences, field: []const u8, declared: anytype, values: anytype) !void {
    const text = try first_of(values) orelse {
        if (declared != null) try differences.add(field, .none, .replacement);
        return;
    };
    const number = std.fmt.parseInt(u32, text, 10) catch return error.IncompleteAnswer;
    if (declared == null or declared.? != number) try differences.add(field, .{ .number = number }, .replacement);
}

/// The order counts: an instance asks the first server first.
fn check_servers(differences: Differences, field: []const u8, declared: []const []const u8, values: anytype) !void {
    const is_same = declared.len == values.len and for (declared, values) |server, actual| {
        if (!std.mem.eql(u8, server, actual.value orelse "")) break false;
    } else true;
    if (is_same) return;
    const results = differences.comparison;
    const start = results.ids.items.len;
    for (values) |actual| results.ids.appendBounded(try results.copy(actual.value orelse return error.IncompleteAnswer)) catch return error.TooManyResults;
    try differences.add(field, .{ .ids = results.ids.items[start..] }, .replacement);
}
