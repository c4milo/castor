//! Mistakes with the IPv6 blocks and the other blocks of a VPC, and with the routes that use them.
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const ipv6 = "aws_vpc_cidr_block(vpc = vpc, amazon_provided_ipv6_cidr_block = True)\n";
const second_block = "aws_vpc_cidr_block(vpc = vpc, cidr_block = '10.8.0.0/16')\n";
const peering = "peering = aws_vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = other_vpc)\n";
const egress_only = "outbound = aws_egress_only_internet_gateway(name = 'a', vpc = vpc)\n";
const nat = "nat = aws_nat_gateway(name = 'a', subnet = subnet, eip = aws_eip(name = 'nat', region = virginia))\n";
const ipv4_list = "blocks = aws_prefix_list(name = 'a', region = virginia, address_family = 'IPv4', max_entries = 1, entries = [PrefixListEntry(cidr = '192.0.2.0/24')])\n";
const ipv6_list = "blocks = aws_prefix_list(name = 'a', region = virginia, address_family = 'IPv6', max_entries = 1, entries = [PrefixListEntry(cidr = '2001:db8::/32')])\n";

inline fn block(comptime text: []const u8) []const u8 {
    return "aws_vpc_cidr_block(vpc = vpc, cidr_block = '" ++ text ++ "')\n";
}

inline fn vpc_with(comptime text: []const u8) []const u8 {
    return "third = aws_vpc(name = 'c', region = virginia, cidr_block = '" ++ text ++ "')\n";
}

inline fn third_block(comptime text: []const u8) []const u8 {
    return "aws_vpc_cidr_block(vpc = third, cidr_block = '" ++ text ++ "')\n";
}

inline fn subnet_with(comptime arguments: []const u8) []const u8 {
    return "aws_subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1b', " ++ arguments ++ ")\n";
}

inline fn route(comptime arguments: []const u8) []const u8 {
    return "aws_route(route_table = routes, " ++ arguments ++ ")\n";
}

test "more blocks for a VPC" {
    try expect_success(second_block ++ block("100.64.0.0/16") ++ ipv6);
    // The blocks are next to each other, and the one of the other VPC counts for that VPC only.
    try expect_success(block("10.1.0.0/16"));
    try expect_success(vpc_with("172.16.0.0/16") ++ third_block("172.20.0.0/16"));
    try expect_success(vpc_with("192.168.0.0/24") ++ third_block("192.168.1.0/28"));
    // A route to a larger block than the new one stays right.
    try expect_success(route("destination_cidr_block = '0.0.0.0/0', internet_gateway = gateway") ++ second_block);
    const one = "aws_vpc_cidr_block: the call needs exactly one of cidr_block and amazon_provided_ipv6_cidr_block = True";
    try expect_failures(&.{
        .{ "aws_vpc_cidr_block(vpc = vpc)", one },
        .{ "aws_vpc_cidr_block(vpc = vpc, cidr_block = '10.8.0.0/16', amazon_provided_ipv6_cidr_block = True)", one },
        .{ ipv6 ++ ipv6, "aws_vpc_cidr_block: for parameter amazon_provided_ipv6_cidr_block: the VPC a has an IPv6 block already, and castor offers only one" },
        .{ block("10.8.0.0/15"), "aws_vpc_cidr_block: for parameter cidr_block: 10.8.0.0/15 is not between /16 and /28" },
        .{ block("127.0.0.0/16"), "aws_vpc_cidr_block: for parameter cidr_block: 127.0.0.0/16 is inside 127.0.0.0/8, which AWS does not allow" },
        .{ block("10.0.128.0/20"), "aws_vpc_cidr_block: for parameter cidr_block: 10.0.128.0/20 overlaps 10.0.0.0/16, a block that the VPC has already" },
        .{ second_block ++ block("10.8.1.0/24"), "aws_vpc_cidr_block: for parameter cidr_block: 10.8.1.0/24 overlaps 10.8.0.0/16, a block that the VPC has already" },
    });
}

test "ranges that AWS does not allow together" {
    const only = "AWS allows that only when 10.0.0.0/16, the first block of the VPC a, is in the same range";
    try expect_failures(&.{
        .{ block("172.16.0.0/16"), "aws_vpc_cidr_block: for parameter cidr_block: 172.16.0.0/16 is in 172.16.0.0/12, and " ++ only },
        .{ block("192.168.0.0/24"), "aws_vpc_cidr_block: for parameter cidr_block: 192.168.0.0/24 is in 192.168.0.0/16, and " ++ only },
        .{ block("198.19.0.0/16"), "aws_vpc_cidr_block: for parameter cidr_block: 198.19.0.0/16 is in 198.19.0.0/16, and " ++ only },
        .{ vpc_with("100.64.0.0/16") ++ third_block("10.8.0.0/16"), "aws_vpc_cidr_block: for parameter cidr_block: 10.8.0.0/16 is in 10.0.0.0/8, and AWS allows that only when 100.64.0.0/16, the first block of the VPC c, is in the same range" },
        .{ block("172.31.0.0/24"), "aws_vpc_cidr_block: for parameter cidr_block: 172.31.0.0/24 is inside 172.31.0.0/16, which AWS does not allow for a second block" },
        .{ vpc_with("172.16.0.0/16") ++ third_block("172.31.0.0/20"), "aws_vpc_cidr_block: for parameter cidr_block: 172.31.0.0/20 is inside 172.31.0.0/16, which AWS does not allow for a second block" },
        .{ vpc_with("10.1.0.0/16") ++ third_block("10.0.0.0/20"), "aws_vpc_cidr_block: for parameter cidr_block: 10.0.0.0/20 is inside 10.0.0.0/16, and AWS does not allow that when the VPC has 10.1.0.0/16, a block inside 10.0.0.0/15" },
    });
}

test "the number of blocks" {
    const fill = "def fill(count: int) -> None:\n    for number in range(count):\n        aws_vpc_cidr_block(vpc = vpc, cidr_block = '10.' + str(number + 2) + '.0.0/24')\n";
    // The first block of the VPC and the IPv6 block: only the first counts.
    try expect_success(ipv6 ++ fill ++ "fill(49)\n");
    try expect_failures(&.{.{ fill ++ "fill(50)\n", "aws_vpc_cidr_block: for parameter cidr_block: the VPC a has more than 50 IPv4 blocks" }});
}

test "blocks, peers and routes" {
    try expect_success(peering ++ second_block);
    try expect_failures(&.{
        .{ peering ++ block("10.1.0.0/20"), "aws_vpc_cidr_block: for parameter cidr_block: 10.1.0.0/20 overlaps 10.1.0.0/16, a block of the VPC b, which a connects to this one" },
        .{ peering ++ "aws_vpc_cidr_block(vpc = other_vpc, cidr_block = '10.0.0.0/20')", "aws_vpc_cidr_block: for parameter cidr_block: 10.0.0.0/20 is inside 10.0.0.0/16, and AWS does not allow that when the VPC has 10.1.0.0/16, a block inside 10.0.0.0/15" },
        .{ second_block ++ vpc_with("10.8.0.0/20") ++ "aws_vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = third)", "aws_vpc_peering_connection: for parameter peer_vpc: 10.8.0.0/20, the block of the VPC c, overlaps 10.8.0.0/16, the block of the VPC a" },
        .{ vpc_with("10.9.0.0/20") ++ third_block("10.0.4.0/24") ++ "aws_vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = third)", "aws_vpc_peering_connection: for parameter peer_vpc: 10.0.4.0/24, the block of the VPC c, overlaps 10.0.0.0/16, the block of the VPC a" },
        .{ route("destination_cidr_block = '10.8.0.0/16', internet_gateway = gateway") ++ second_block, "aws_vpc_cidr_block: for parameter cidr_block: the route table a has a route to 10.8.0.0/16, which is inside 10.8.0.0/16" },
        .{ second_block ++ route("destination_cidr_block = '10.8.0.0/16', internet_gateway = gateway"), "aws_route: for parameter destination_cidr_block: 10.8.0.0/16 is the block of the VPC, and each route table has a route for it already" },
    });
}

test "subnets in a second block" {
    try expect_success(second_block ++ "aws_subnet(name = 'b', vpc = vpc, cidr_block = '10.8.0.0/24', availability_zone = 'us-east-1a')");
    try expect_failures(&.{
        .{ second_block ++ "aws_subnet(name = 'b', vpc = vpc, cidr_block = '10.9.0.0/24', availability_zone = 'us-east-1a')", "aws_subnet: for parameter cidr_block: 10.9.0.0/24 is outside each of the 2 IPv4 blocks of the VPC a" },
        // The IPv6 block does not count.
        .{ ipv6 ++ "aws_subnet(name = 'b', vpc = vpc, cidr_block = '10.9.0.0/24', availability_zone = 'us-east-1a')", "aws_subnet: for parameter cidr_block: 10.9.0.0/24 is outside 10.0.0.0/16, the block of the VPC a" },
    });
}

test "IPv6 blocks of subnets" {
    try expect_success(ipv6 ++ subnet_with("ipv6_cidr_block_index = 0"));
    try expect_success(ipv6 ++ subnet_with("ipv6_cidr_block_index = 255, assign_ipv6_address_on_creation = True"));
    // Each VPC has its own numbers.
    try expect_success(ipv6 ++ subnet_with("ipv6_cidr_block_index = 1") ++ "aws_vpc_cidr_block(vpc = other_vpc, amazon_provided_ipv6_cidr_block = True)\naws_subnet(name = 'c', vpc = other_vpc, cidr_block = '10.1.1.0/24', availability_zone = 'us-east-1b', ipv6_cidr_block_index = 1)");
    const no_block = "aws_subnet: for parameter ipv6_cidr_block_index: the VPC a needs an earlier call of aws_vpc_cidr_block with amazon_provided_ipv6_cidr_block = True";
    try expect_failures(&.{
        .{ subnet_with("ipv6_cidr_block_index = 0"), no_block },
        .{ second_block ++ subnet_with("ipv6_cidr_block_index = 0"), no_block },
        .{ ipv6 ++ subnet_with("ipv6_cidr_block_index = 256"), "aws_subnet: for parameter ipv6_cidr_block_index: 256 is not between 0 and 255" },
        .{ ipv6 ++ subnet_with("assign_ipv6_address_on_creation = True"), "aws_subnet: for parameter assign_ipv6_address_on_creation: it needs ipv6_cidr_block_index" },
        .{ ipv6 ++ subnet_with("ipv6_cidr_block_index = 1") ++ "aws_subnet(name = 'c', vpc = vpc, cidr_block = '10.0.2.0/24', availability_zone = 'us-east-1b', ipv6_cidr_block_index = 1)", "aws_subnet: for parameter ipv6_cidr_block_index: 1 is the index of the subnet b already" },
        .{ ipv6 ++ "aws_subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1-bos-1a', ipv6_cidr_block_index = 1)", "aws_subnet: for parameter ipv6_cidr_block_index: the subnet is in us-east-1-bos-1a, and castor has no IPv6 blocks for a local zone or a Wavelength zone yet" },
    });
}

test "egress-only internet gateways" {
    try expect_success(egress_only ++ "aws_egress_only_internet_gateway(name = 'b', vpc = other_vpc)\n" ++ route("destination_ipv6_cidr_block = '::/0', egress_only_internet_gateway = outbound"));
    try expect_success(egress_only ++ ipv6_list ++ route("destination_prefix_list = blocks, egress_only_internet_gateway = outbound"));
    const only_ipv6 = "aws_route: for parameter egress_only_internet_gateway: it is only for IPv6 traffic. For IPv4, use a nat_gateway";
    try expect_failures(&.{
        .{ egress_only ++ "aws_egress_only_internet_gateway(name = 'b', vpc = vpc)", "aws_egress_only_internet_gateway: for parameter vpc: a is the egress-only internet gateway of the VPC already" },
        .{ "aws_egress_only_internet_gateway(name = '', vpc = vpc)", "aws_egress_only_internet_gateway: for parameter name: the text is empty" },
        .{ egress_only ++ route("destination_cidr_block = '0.0.0.0/0', egress_only_internet_gateway = outbound"), only_ipv6 },
        .{ egress_only ++ ipv4_list ++ route("destination_prefix_list = blocks, egress_only_internet_gateway = outbound"), only_ipv6 },
        .{ egress_only ++ "aws_route(route_table = other_routes, destination_ipv6_cidr_block = '::/0', egress_only_internet_gateway = outbound)", "aws_route: for parameter egress_only_internet_gateway: a is in the VPC a, and not in b" },
    });
}

test "destinations of a route" {
    try expect_success(route("destination_ipv6_cidr_block = '::/0', internet_gateway = gateway") ++ route("destination_cidr_block = '0.0.0.0/0', internet_gateway = gateway"));
    try expect_success(nat ++ route("destination_ipv6_cidr_block = '64:ff9b::/96', nat_gateway = nat"));
    try expect_success(ipv4_list ++ nat ++ route("destination_prefix_list = blocks, nat_gateway = nat"));
    try expect_success(route("destination_prefix_list_id = 'pl-0123456789abcdef0', internet_gateway = gateway"));
    const one = "aws_route: the route needs exactly one of destination_cidr_block, destination_ipv6_cidr_block, destination_prefix_list and destination_prefix_list_id";
    try expect_failures(&.{
        .{ route("internet_gateway = gateway"), one },
        .{ route("destination_cidr_block = '0.0.0.0/0', destination_ipv6_cidr_block = '::/0', internet_gateway = gateway"), one },
        .{ route("destination_ipv6_cidr_block = '0.0.0.0/0', internet_gateway = gateway"), "aws_route: for parameter destination_ipv6_cidr_block: \"0.0.0.0/0\" is not an IPv6 CIDR block such as 2001:db8::/32" },
        .{ route("destination_ipv6_cidr_block = '2001:db8::1/32', internet_gateway = gateway"), "aws_route: for parameter destination_ipv6_cidr_block: 2001:db8::1/32 does not start at the first address of its block" },
        .{ route("destination_ipv6_cidr_block = 'fd00:ec2::/64', internet_gateway = gateway"), "aws_route: for parameter destination_ipv6_cidr_block: fd00:ec2::/64 is inside fd00:ec2::/32, which AWS keeps for its services" },
        .{ nat ++ route("destination_ipv6_cidr_block = '::/0', nat_gateway = nat"), "aws_route: for parameter nat_gateway: it takes no IPv6 traffic but that to 64:ff9b::/96. For the internet, use an egress_only_internet_gateway" },
        .{ nat ++ ipv6_list ++ route("destination_prefix_list = blocks, nat_gateway = nat"), "aws_route: for parameter nat_gateway: castor does not allow it with a list of IPv6 blocks, and a is one. For the internet, use an egress_only_internet_gateway" },
        .{ "blocks = aws_prefix_list(name = 'a', region = ireland, address_family = 'IPv4', max_entries = 1, entries = [])\n" ++ route("destination_prefix_list = blocks, internet_gateway = gateway"), "aws_route: for parameter destination_prefix_list: a is in another account or region" },
        .{ route("destination_prefix_list_id = 'sg-1', internet_gateway = gateway"), "aws_route: for parameter destination_prefix_list_id: \"sg-1\" is not an ID such as pl-0123456789abcdef0" },
    });
}

test "two routes with one destination" {
    const to_all = "destination_ipv6_cidr_block = '::/0', internet_gateway = gateway";
    const to_list = "destination_prefix_list_id = 'pl-0123456789abcdef0', internet_gateway = gateway";
    try expect_failures(&.{
        .{ route(to_all) ++ route(to_all), "aws_route: a.star:22:10 already declares one with the same route_table and destination_ipv6_cidr_block" },
        .{ route(to_list) ++ route(to_list), "aws_route: a.star:22:10 already declares one with the same route_table and destination_prefix_list_id" },
        .{ route("destination_ipv6_cidr_block = '2001:db8::/32', internet_gateway = gateway") ++ route("destination_ipv6_cidr_block = '2001:DB8:0::/32', internet_gateway = gateway"), "aws_route: for parameter destination_ipv6_cidr_block: 2001:DB8:0::/32 is the same block as 2001:db8::/32, for which the table has a route already" },
    });
}
