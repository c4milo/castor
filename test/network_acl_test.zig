//! Mistakes with network ACLs, their entries and their associations.
const support = @import("mistake_support.zig");

const expect_failure = support.expect_failure;
const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const acl = "acl = aws_network_acl(name = 'a', vpc = vpc)\n";
const one_block = "aws_network_acl_entry: the entry needs exactly one of cidr_block and ipv6_cidr_block";

inline fn entry(comptime arguments: []const u8) []const u8 {
    return acl ++ "aws_network_acl_entry(network_acl = acl, rule_action = 'allow', " ++ arguments ++ ")\n";
}

inline fn tcp(comptime arguments: []const u8) []const u8 {
    return entry("rule_number = 1, protocol = 'tcp', " ++ arguments);
}

test "the block of an entry" {
    try expect_failures(&.{
        .{ tcp("from_port = 1, to_port = 1"), one_block },
        .{ tcp("from_port = 1, to_port = 1, cidr_block = '0.0.0.0/0', ipv6_cidr_block = '::/0'"), one_block },
        .{ tcp("from_port = 1, to_port = 1, cidr_block = '10.0.0.1/8'"), "aws_network_acl_entry: for parameter cidr_block: 10.0.0.1/8 does not start at the first address of its block" },
        .{ tcp("from_port = 1, to_port = 1, ipv6_cidr_block = '2001:db8::1/32'"), "aws_network_acl_entry: for parameter ipv6_cidr_block: 2001:db8::1/32 does not start at the first address of its block" },
        .{ entry("rule_number = 1, protocol = 'icmpv6', from_port = -1, to_port = -1, cidr_block = '0.0.0.0/0'"), "aws_network_acl_entry: for parameter protocol: \"icmpv6\" needs ipv6_cidr_block" },
    });
}

test "the number of an entry" {
    const any = ", protocol = '-1', cidr_block = '0.0.0.0/0'";
    try expect_failures(&.{
        .{ entry("rule_number = 0" ++ any), "aws_network_acl_entry: for parameter rule_number: 0 is not between 1 and 32766" },
        .{ entry("rule_number = 32767" ++ any), "aws_network_acl_entry: for parameter rule_number: 32767 is not between 1 and 32766" },
        .{ entry("rule_number = 1" ++ any) ++ "aws_network_acl_entry(network_acl = acl, rule_action = 'deny', rule_number = 1" ++ any ++ ")\n", "aws_network_acl_entry: a.star:23:22 already declares one with the same network_acl and egress and rule_number" },
    });
    try expect_success(entry("rule_number = 1" ++ any));
    try expect_success(entry("rule_number = 32766" ++ any));
    // The two directions have their own numbers.
    try expect_success(entry("rule_number = 1" ++ any) ++ "aws_network_acl_entry(network_acl = acl, rule_action = 'deny', egress = True, rule_number = 1" ++ any ++ ")\n");
}

test "the ports of an entry" {
    const block = "cidr_block = '0.0.0.0/0'";
    const no_ports = "aws_network_acl_entry: tcp needs from_port and to_port";
    try expect_failures(&.{
        .{ tcp(block), no_ports },
        .{ tcp("from_port = 1, " ++ block), no_ports },
        .{ tcp("to_port = 1, " ++ block), no_ports },
        .{ tcp("from_port = 2, to_port = 1, " ++ block), "aws_network_acl_entry: from_port 2 is after to_port 1" },
        .{ tcp("from_port = 0, to_port = 65536, " ++ block), "aws_network_acl_entry: for parameter to_port: 65536 is not between 0 and 65535" },
        .{ entry("rule_number = 1, protocol = '-1', from_port = 1, to_port = 1, " ++ block), "aws_network_acl_entry: protocol = \"-1\" takes no ports" },
        .{ entry("rule_number = 1, protocol = 'icmp', from_port = 256, to_port = -1, " ++ block), "aws_network_acl_entry: for parameter from_port: 256 is not an ICMP type between 0 and 255, or -1 for all types" },
    });
    try expect_success(tcp("from_port = 0, to_port = 65535, " ++ block));
    try expect_success(entry("rule_number = 1, protocol = 'icmp', from_port = 8, to_port = -1, " ++ block));
    try expect_success(entry("rule_number = 1, protocol = 'icmpv6', from_port = 128, to_port = 0, ipv6_cidr_block = '::/0'"));
}

test "the number of entries" {
    const entries = acl ++ "def fill(egress: bool, count: int) -> None:\n    for number in range(count):\n        aws_network_acl_entry(network_acl = acl, egress = egress, rule_number = number + 1, protocol = '-1', rule_action = 'deny', cidr_block = '10.0.0.0/8')\n";
    try expect_success(entries ++ "fill(False, 40)\nfill(True, 40)\n");
    try expect_failure(entries ++ "fill(False, 41)\n", "aws_network_acl_entry: a has more than 40 entries with egress = False");
    try expect_failure(entries ++ "fill(True, 41)\n", "aws_network_acl_entry: a has more than 40 entries with egress = True");
}

test "associations with subnets" {
    try expect_success(acl ++ "aws_subnet_network_acl_association(subnet = subnet, network_acl = acl)\n");
    try expect_failures(&.{
        .{ "acl = aws_network_acl(name = 'a', vpc = other_vpc)\naws_subnet_network_acl_association(subnet = subnet, network_acl = acl)\n", "aws_subnet_network_acl_association: for parameter network_acl: a is in the VPC b, and not in a" },
        .{ acl ++ "aws_subnet_network_acl_association(subnet = subnet, network_acl = acl)\naws_subnet_network_acl_association(subnet = subnet, network_acl = acl)\n", "aws_subnet_network_acl_association: a.star:23:35 already declares one with the same subnet" },
    });
}
