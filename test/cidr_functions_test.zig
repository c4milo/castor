//! What the functions for blocks of IP addresses return, and the message for each mistake in their arguments.
const support = @import("mistake_support.zig");

const expect_failure = support.expect_failure;
const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

/// Runs a file that fails when the expression has another value than the expected one.
fn expect_value(comptime expression: []const u8, comptime expected: []const u8) !void {
    try expect_success("[fail(str(value)) for value in [" ++ expression ++ "] if value != " ++ expected ++ "]");
}

test "cidr_subnet" {
    const values = [_][2][]const u8{
        .{ "'10.0.0.0/16', prefix_length = 24, index = 0", "'10.0.0.0/24'" },
        .{ "'10.0.0.0/16', prefix_length = 24, index = 255", "'10.0.255.0/24'" },
        .{ "'10.0.0.0/16', prefix_length = 20, index = 4", "'10.0.64.0/20'" },
        .{ "'10.0.0.0/16', prefix_length = 16, index = 0", "'10.0.0.0/16'" },
        .{ "'0.0.0.0/0', prefix_length = 0, index = 0", "'0.0.0.0/0'" },
        .{ "'0.0.0.0/0', prefix_length = 32, index = 4294967295", "'255.255.255.255/32'" },
        .{ "'192.0.2.0/31', prefix_length = 32, index = 1", "'192.0.2.1/32'" },
        .{ "'192.0.2.1/32', prefix_length = 32, index = 0", "'192.0.2.1/32'" },
        .{ "'2001:DB8::/56', prefix_length = 64, index = 255", "'2001:db8:0:ff::/64'" },
        .{ "'2001:db8::/32', prefix_length = 128, index = (1 << 63) - 1", "'2001:db8::7fff:ffff:ffff:ffff/128'" },
    };
    inline for (values) |value| try expect_value("cidr_subnet(cidr_block = " ++ value[0] ++ ")", value[1]);
    try expect_failures(&.{
        .{ "cidr_subnet(cidr_block = '10.0.0.0', prefix_length = 24, index = 0)", "cidr_subnet: for parameter cidr_block: \"10.0.0.0\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/32" },
        .{ "cidr_subnet(cidr_block = '10.0.0.1/16', prefix_length = 24, index = 0)", "cidr_subnet: for parameter cidr_block: 10.0.0.1/16 does not start at the first address of its block" },
        .{ "cidr_subnet(cidr_block = '10.0.0.0/16', prefix_length = 15, index = 0)", "cidr_subnet: for parameter prefix_length: 15 is not between 16, the prefix length of 10.0.0.0/16, and 32" },
        .{ "cidr_subnet(cidr_block = '10.0.0.0/16', prefix_length = 33, index = 0)", "cidr_subnet: for parameter prefix_length: 33 is not between 16, the prefix length of 10.0.0.0/16, and 32" },
        .{ "cidr_subnet(cidr_block = '10.0.0.0/16', prefix_length = -1, index = 0)", "cidr_subnet: for parameter prefix_length: -1 is not between 16, the prefix length of 10.0.0.0/16, and 32" },
        .{ "cidr_subnet(cidr_block = '2001:db8::/56', prefix_length = 129, index = 0)", "cidr_subnet: for parameter prefix_length: 129 is not between 56, the prefix length of 2001:db8::/56, and 128" },
        .{ "cidr_subnet(cidr_block = '10.0.64.0/20', prefix_length = 24, index = 16)", "cidr_subnet: for parameter index: 16 is not between 0 and 15, the index of the last /24 of 10.0.64.0/20" },
        .{ "cidr_subnet(cidr_block = '10.0.64.0/20', prefix_length = 24, index = -1)", "cidr_subnet: for parameter index: -1 is not between 0 and 15, the index of the last /24 of 10.0.64.0/20" },
        .{ "cidr_subnet(cidr_block = '192.0.2.1/32', prefix_length = 32, index = 1)", "cidr_subnet: for parameter index: 1 is not between 0 and 0, the index of the last /32 of 192.0.2.1/32" },
    });
}

test "cidr_address" {
    const values = [_][2][]const u8{
        .{ "'10.0.1.0/24', index = 0", "'10.0.1.0'" },
        .{ "'10.0.1.0/24', index = 255", "'10.0.1.255'" },
        .{ "'0.0.0.0/0', index = 4294967295", "'255.255.255.255'" },
        .{ "'192.0.2.0/31', index = 1", "'192.0.2.1'" },
        .{ "'192.0.2.1/32', index = 0", "'192.0.2.1'" },
        .{ "'2001:db8::/64', index = 10", "'2001:db8::a'" },
        .{ "'2001:db8::/64', index = (1 << 63) - 1", "'2001:db8::7fff:ffff:ffff:ffff'" },
    };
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

test "cidr_contains" {
    try expect_value("cidr_contains(outer = '10.0.0.0/16', inner = '10.0.1.0/24')", "True");
    try expect_value("cidr_contains(outer = '10.0.1.0/24', inner = '10.0.0.0/16')", "False");
    try expect_value("cidr_contains(outer = '10.0.0.0/24', inner = '10.0.0.0/16')", "False");
    try expect_value("cidr_contains(outer = '::/0', inner = '0.0.0.0/0')", "False");
    try expect_failures(&.{
        .{ "cidr_contains(outer = '10.0.0.0', inner = '10.0.1.0/24')", "cidr_contains: for parameter outer: \"10.0.0.0\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/32" },
        .{ "cidr_contains(outer = '10.0.0.0/16', inner = '10.0.1.1/24')", "cidr_contains: for parameter inner: 10.0.1.1/24 does not start at the first address of its block" },
    });
}

test "cidr_overlaps" {
    const values = [_][2][]const u8{
        .{ "[]", "[]" },
        .{ "['10.0.0.0/16']", "[]" },
        .{ "['10.0.0.0/16', '10.1.0.0/16', '0.0.0.0/32', '::/0']", "[]" },
        .{ "['10.0.0.0/16', '10.0.0.0/16']", "[['10.0.0.0/16', '10.0.0.0/16']]" },
        .{ "['10.0.1.0/24', '10.1.0.0/16', '10.0.0.0/8', '10.0.1.128/25']", "[['10.0.1.0/24', '10.0.0.0/8'], ['10.1.0.0/16', '10.0.0.0/8'], ['10.0.1.0/24', '10.0.1.128/25'], ['10.0.0.0/8', '10.0.1.128/25']]" },
    };
    inline for (values) |value| try expect_value("cidr_overlaps(cidr_blocks = " ++ value[0] ++ ")", value[1]);
    // The most pairs that one call can give.
    try expect_value("len(cidr_overlaps(cidr_blocks = ['10.0.0.0/16'] * 1000))", "499500");
    try expect_failures(&.{
        .{ "cidr_overlaps(cidr_blocks = ['10.0.0.0/16', '10.0.1.0'])", "cidr_overlaps: for parameter cidr_blocks[1]: \"10.0.1.0\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/32" },
        .{ "cidr_overlaps(cidr_blocks = ['10.0.0.1/16'])", "cidr_overlaps: for parameter cidr_blocks[0]: 10.0.0.1/16 does not start at the first address of its block" },
        .{ "cidr_overlaps(cidr_blocks = ['10.0.0.0/16'] * 1001)", "cidr_overlaps: for parameter cidr_blocks: 1001 blocks are more than 1000" },
    });
}

test "the results are arguments of a resource" {
    const second_subnet = "second = aws.subnet(name = 'b', vpc = vpc, cidr_block = cidr_subnet(cidr_block = '10.0.0.0/16', prefix_length = 24, index = 1), availability_zone = 'us-east-1b')\n";
    try expect_success(second_subnet ++ "aws.network_interface(name = 'b', subnet = second, security_groups = [group], private_ip_address = cidr_address(cidr_block = '10.0.1.0/24', index = 10))");
}

test "two subnets with one index are a mistake" {
    try expect_failure("[aws.subnet(name = name, vpc = other_vpc, cidr_block = cidr_subnet(cidr_block = '10.1.0.0/16', prefix_length = 24, index = 3), availability_zone = 'us-east-1a') for name in ['x', 'y']]", "aws.subnet: for parameter cidr_block: 10.1.3.0/24 overlaps 10.1.3.0/24, the block of the subnet x");
}
