//! Compares the network ACLs, with their entries and associations, with those of AWS.
//!
//! castor does not list an entry or an association that no file declares, because AWS gives them no tags.
const cidr = @import("../../builtin/cidr.zig");
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const grouped_reader = @import("grouped_reader.zig");
const limits = @import("../../limits.zig");
const network_acl = @import("network_acl.zig");
const IpProtocol = @import("security_group.zig").IpProtocol;

const Differences = comparison.Differences;
const ec2 = aws.ec2;
const Region = grouped_reader.Region;
const State = comparison.State;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    reader.set_missing(network_acl.NetworkAclEntry);
    try reader.compare_tagged(NetworkAcl);
    try compare_associations(reader);
}

const NetworkAcl = struct {
    pub const Declared = network_acl.NetworkAcl;
    pub const Describe = ec2.DescribeNetworkAcls;
    pub const list = "network_acls";
    pub const id = "network_acl_id";
    pub const id_prefix = .acl;

    pub fn compare(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        try differences.check_id("vpc", reader.id_of(declared.vpc), actual.vpc_id, .replacement);
    }

    /// Compares the entries that the files declare for the ACL.
    pub fn compare_parts(reader: anytype, index: usize, actual: anytype) !void {
        for (reader.resources.entries.items, reader.comparison.states.items) |resource, *state| {
            const declared = resource.as(network_acl.NetworkAclEntry) orelse continue;
            if (declared.network_acl.index != index) continue;
            for (actual.entries) |entry| {
                if (entry.egress != declared.egress or entry.rule_number != declared.rule_number) continue;
                const differences = reader.comparison.new_differences();
                try compare_entry(differences, declared, entry);
                state.* = .{ .found = .{ .id = null, .differences = differences.all() } };
            }
        }
    }
};

/// ReplaceNetworkAclEntry changes everything but the number and the direction.
fn compare_entry(differences: Differences, declared: network_acl.NetworkAclEntry, actual: anytype) !void {
    try differences.check_text("protocol", @tagName(declared.protocol), name_of_protocol(actual.protocol), .in_place);
    try differences.check_text("rule_action", @tagName(declared.rule_action), actual.rule_action, .in_place);
    try differences.check_optional_text("cidr_block", declared.cidr_block, actual.cidr_block, .in_place);
    // AWS writes an IPv6 block in its own way.
    const has_same_block = cidr.is_same_ipv6(declared.ipv6_cidr_block orelse "", actual.ipv6_cidr_block orelse "");
    if (!has_same_block) try differences.check_optional_text("ipv6_cidr_block", declared.ipv6_cidr_block, actual.ipv6_cidr_block, .in_place);
    const from_port, const to_port = ports_of(actual);
    try check_port(differences, "from_port", declared.from_port, from_port);
    try check_port(differences, "to_port", declared.to_port, to_port);
}

/// The ports of an entry, or the type and the code of ICMP, as the fields `from_port` and `to_port` have them.
fn ports_of(actual: anytype) struct { ?i32, ?i32 } {
    if (actual.port_range) |range| return .{ range.from, range.to };
    if (actual.icmp_type_code) |icmp| return .{ icmp.type, icmp.code };
    return .{ null, null };
}

fn check_port(differences: Differences, field: []const u8, declared: ?i32, actual: ?i32) !void {
    if (declared == actual) return;
    try differences.add(field, if (actual) |number| .{ .number = number } else .none, .in_place);
}

/// The name of a protocol in the files. AWS gives the number, and it stays when castor has no name for it.
fn name_of_protocol(number: []const u8) []const u8 {
    const names = [_]struct { []const u8, IpProtocol }{ .{ "6", .tcp }, .{ "17", .udp }, .{ "1", .icmp }, .{ "58", .icmpv6 } };
    for (names) |known| {
        if (std.mem.eql(u8, known[0], number)) return @tagName(known[1]);
    }
    return number;
}

/// Each subnet has exactly one association. Nobody made the one with the default ACL of the VPC.
fn compare_associations(reader: anytype) !void {
    const Declared = network_acl.SubnetNetworkAclAssociation;
    const Group = struct {
        reader: @TypeOf(reader),
        region: Region = undefined,

        pub fn id_of(group: @This(), declared: Declared, _: State) ?[]const u8 {
            return group.reader.id_of(declared.subnet);
        }

        pub fn read(group: @This(), region: Region, subnet_ids: []const []const u8) !void {
            const page: @This() = .{ .reader = group.reader, .region = region };
            try group.reader.each_page(region, ec2.DescribeNetworkAcls{ .filters = &.{.{ .name = "association.subnet-id", .values = subnet_ids }} }, page);
        }

        pub fn take(page: @This(), output: ec2.DescribeNetworkAcls.Output) !void {
            for (output.network_acls) |actual| {
                if (actual.is_default orelse false) continue;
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

fn compare_association(reader: anytype, declared: network_acl.SubnetNetworkAclAssociation, actual: anytype, state: *State) !void {
    const association_id = find_association(actual.associations, reader.id_of(declared.subnet) orelse return) orelse return;
    const differences = reader.comparison.new_differences();
    try differences.check_id("network_acl", reader.id_of(declared.network_acl), actual.network_acl_id, .in_place);
    state.* = .{ .found = .{ .id = try reader.comparison.copy(association_id), .differences = differences.all() } };
}

fn find_association(associations: anytype, subnet_id: []const u8) ?[]const u8 {
    for (associations) |association| {
        if (std.mem.eql(u8, association.subnet_id orelse continue, subnet_id)) return association.network_acl_association_id;
    }
    return null;
}
