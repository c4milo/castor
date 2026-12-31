//! What the functions for blocks of IP addresses return, and the message for each mistake in their arguments.
const std = @import("std");
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

/// Runs a file that fails when the expression has another value than the expected one.
fn expect_value(comptime expression: []const u8, comptime expected: []const u8) !void {
    try expect_success("[fail(str(value)) for value in [" ++ expression ++ "] if value != " ++ expected ++ "]");
}

test "cidr_subnets" {
    const values = [_][2][]const u8{
        .{ "'10.0.0.0/16', prefix_lengths = [24] * 3", "['10.0.0.0/24', '10.0.1.0/24', '10.0.2.0/24']" },
        // The third subnet goes into the gap before the second one.
        .{ "'10.0.0.0/16', prefix_lengths = [20, 18, 20]", "['10.0.0.0/20', '10.0.64.0/18', '10.0.16.0/20']" },
        .{ "'10.0.0.0/16', prefix_lengths = []", "[]" },
        .{ "'10.0.0.0/16', prefix_lengths = [16]", "['10.0.0.0/16']" },
        .{ "'0.0.0.0/0', prefix_lengths = [1, 1]", "['0.0.0.0/1', '128.0.0.0/1']" },
        .{ "'192.0.2.0/31', prefix_lengths = [32, 32]", "['192.0.2.0/32', '192.0.2.1/32']" },
        .{ "'192.0.2.1/32', prefix_lengths = [32]", "['192.0.2.1/32']" },
        .{ "'2001:db8::/56', prefix_lengths = [64, 60, 64]", "['2001:db8::/64', '2001:db8:0:10::/60', '2001:db8:0:1::/64']" },
    };
    inline for (values) |value| try expect_value("cidr_subnets(cidr_block = " ++ value[0] ++ ")", value[1]);
    try expect_success("cidr_subnets(cidr_block = '10.0.0.0/16', prefix_lengths = [28] * 1000)");
    try expect_failures(&.{
        .{ "cidr_subnets(cidr_block = '10.0.0.0', prefix_lengths = [24])", "cidr_subnets: for parameter cidr_block: \"10.0.0.0\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/32" },
        .{ "cidr_subnets(cidr_block = '10.0.0.1/16', prefix_lengths = [24])", "cidr_subnets: for parameter cidr_block: 10.0.0.1/16 does not start at the first address of its block" },
        .{ "cidr_subnets(cidr_block = '10.0.0.0/16', prefix_lengths = [24, 15])", "cidr_subnets: for parameter prefix_lengths[1]: 15 is not between 16, the prefix length of 10.0.0.0/16, and 32" },
        .{ "cidr_subnets(cidr_block = '10.0.0.0/16', prefix_lengths = [33])", "cidr_subnets: for parameter prefix_lengths[0]: 33 is not between 16, the prefix length of 10.0.0.0/16, and 32" },
        .{ "cidr_subnets(cidr_block = '10.0.0.0/16', prefix_lengths = [-1])", "cidr_subnets: for parameter prefix_lengths[0]: -1 is not between 16, the prefix length of 10.0.0.0/16, and 32" },
        .{ "cidr_subnets(cidr_block = '2001:db8::/56', prefix_lengths = [129])", "cidr_subnets: for parameter prefix_lengths[0]: 129 is not between 56, the prefix length of 2001:db8::/56, and 128" },
        .{ "cidr_subnets(cidr_block = '10.0.0.0/16', prefix_lengths = [17, 17, 28])", "cidr_subnets: for parameter prefix_lengths[2]: 10.0.0.0/16 has no space left for a /28" },
        .{ "cidr_subnets(cidr_block = '192.0.2.1/32', prefix_lengths = [32, 32])", "cidr_subnets: for parameter prefix_lengths[1]: 192.0.2.1/32 has no space left for a /32" },
        .{ "cidr_subnets(cidr_block = '10.0.0.0/16', prefix_lengths = [28] * 1001)", "cidr_subnets: for parameter prefix_lengths: 1001 prefix lengths are more than 1000" },
    });
}

test "a prefix length at the end does not change the subnets before it" {
    try expect_value("cidr_subnets(cidr_block = '10.0.0.0/16', prefix_lengths = [20, 18, 24, 20, 17])[:-1]", "cidr_subnets(cidr_block = '10.0.0.0/16', prefix_lengths = [20, 18, 24, 20])");
}

test "cidr_address" {
    const values = [_][2][]const u8{
        .{ "'10.0.1.0/24', index = 0", "'10.0.1.0'" },
        .{ "'10.0.1.0/24', index = 255", "'10.0.1.255'" },
        .{ "'0.0.0.0/0', index = 4294967295", "'255.255.255.255'" },
        .{ "'192.0.2.0/31', index = 1", "'192.0.2.1'" },
        .{ "'192.0.2.1/32', index = 0", "'192.0.2.1'" },
        .{ "'2001:db8::/64', index = 10", "'2001:db8::a'" },
    };
    try expect_value("cidr_address(cidr_block = '2001:db8::/64', index = (1 << 63) - 1)", "'2001:db8::7fff:ffff:ffff:ffff'");
    inline for (values) |value| try expect_value("cidr_address(cidr_block = " ++ value[0] ++ ")", value[1]);
    try expect_failures(&.{
        .{ "cidr_address(cidr_block = 'x', index = 0)", "cidr_address: for parameter cidr_block: \"x\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/32" },
        .{ "cidr_address(cidr_block = '2001:db8::1/64', index = 0)", "cidr_address: for parameter cidr_block: 2001:db8::1/64 does not start at the first address of its block" },
        .{ "cidr_address(cidr_block = '10.0.1.0/24', index = 256)", "cidr_address: for parameter index: 256 is not between 0 and 255, the index of the last address of 10.0.1.0/24" },
        .{ "cidr_address(cidr_block = '10.0.1.0/24', index = -1)", "cidr_address: for parameter index: -1 is not between 0 and 255, the index of the last address of 10.0.1.0/24" },
        .{ "cidr_address(cidr_block = '192.0.2.1/32', index = 1)", "cidr_address: for parameter index: 1 is not between 0 and 0, the index of the last address of 192.0.2.1/32" },
        .{ "cidr_address(cidr_block = '2001:db8::/64', index = 1 << 63)", "cidr_address: for parameter index: 9223372036854775808 is not between -9223372036854775808 and 9223372036854775807" },
    });
}

test "cidr_contains and cidr_overlaps" {
    try expect_value("cidr_contains(outer = '10.0.0.0/16', inner = '10.0.1.0/24')", "True");
    try expect_value("cidr_contains(outer = '10.0.1.0/24', inner = '10.0.0.0/16')", "False");
    try expect_value("cidr_overlaps(first = '10.0.1.0/24', second = '10.0.0.0/16')", "True");
    try expect_value("cidr_overlaps(first = '10.0.0.0/16', second = '10.1.0.0/16')", "False");
    try expect_value("cidr_overlaps(first = '0.0.0.0/0', second = '::/0')", "False");
    try expect_failures(&.{
        .{ "cidr_contains(outer = '10.0.0.0', inner = '10.0.1.0/24')", "cidr_contains: for parameter outer: \"10.0.0.0\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/32" },
        .{ "cidr_contains(outer = '10.0.0.0/16', inner = '10.0.1.1/24')", "cidr_contains: for parameter inner: 10.0.1.1/24 does not start at the first address of its block" },
        .{ "cidr_overlaps(first = '10.0.0.1/16', second = '10.0.1.0/24')", "cidr_overlaps: for parameter first: 10.0.0.1/16 does not start at the first address of its block" },
        .{ "cidr_overlaps(first = '10.0.0.0/16', second = '10.0.1.0')", "cidr_overlaps: for parameter second: \"10.0.1.0\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/32" },
    });
}

test "cidr_details" {
    const values = [_][2][]const u8{
        .{ "10.0.0.0/16", "(16, '10.0.0.0', '10.0.255.255', 65536)" },
        .{ "0.0.0.0/0", "(0, '0.0.0.0', '255.255.255.255', 1 << 32)" },
        .{ "192.0.2.0/31", "(31, '192.0.2.0', '192.0.2.1', 2)" },
        .{ "192.0.2.1/32", "(32, '192.0.2.1', '192.0.2.1', 1)" },
        .{ "2001:DB8::/64", "(64, '2001:db8::', '2001:db8::ffff:ffff:ffff:ffff', 1 << 64)" },
        .{ "::/0", "(0, '::', 'ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff', 1 << 128)" },
    };
    inline for (values) |value| try expect_value("(d.prefix_length, d.first_address, d.last_address, d.address_count) for d in [cidr_details(cidr_block = '" ++ value[0] ++ "')]", value[1]);
    try expect_failures(&.{
        .{ "cidr_details(cidr_block = '10.0.0.0/33')", "cidr_details: for parameter cidr_block: \"10.0.0.0/33\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/32" },
        .{ "cidr_details(cidr_block = '10.0.0.1/31')", "cidr_details: for parameter cidr_block: 10.0.0.1/31 does not start at the first address of its block" },
    });
}

test "the results are arguments of a resource" {
    try expect_success(
        \\second = aws_subnet(name = "b", vpc = vpc, cidr_block = cidr_subnets(cidr_block = "10.0.0.0/16", prefix_lengths = [24, 24])[1], availability_zone = "us-east-1b")
        \\aws_network_interface(name = "b", subnet = second, security_groups = [group], private_ip_address = cidr_address(cidr_block = "10.0.1.0/24", index = 10))
    );
}
