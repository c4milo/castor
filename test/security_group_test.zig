//! Mistakes with the rules of security groups for ICMP, IPv6 and prefix lists, and with prefix lists.
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const list = "peers = aws.prefix_list(name = 'peers', region = virginia, address_family = 'IPv4', max_entries = 2, entries = [PrefixListEntry(cidr = '192.0.2.0/24')])\n";
const far_list = "peers = aws.prefix_list(name = 'peers', region = ireland, address_family = 'IPv4', max_entries = 2, entries = [])\n";
const peering = "aws.vpc_peering_connection(name = 'a', vpc = other_vpc, peer_vpc = vpc)\n";

inline fn ingress(comptime rules: []const u8) []const u8 {
    return "aws.security_group(name = 'x', vpc = vpc, description = 'x', egress = [], ingress = [" ++ rules ++ "])";
}

inline fn egress(comptime rules: []const u8) []const u8 {
    return "aws.security_group(name = 'x', vpc = vpc, description = 'x', ingress = [], egress = [" ++ rules ++ "])";
}

const in_first = "aws.security_group: for parameter ingress[0]";
const same = "aws.security_group: for parameter ingress[1]: ingress[0] allows the same";

test "rules for ICMP" {
    // A ping, every type, all codes of one type, and the largest numbers.
    for ([_][]const u8{
        ingress("Ingress(ip_protocol = 'icmp', from_port = 8, to_port = 0, cidr_ip = '10.0.0.0/8')"),
        ingress("Ingress(ip_protocol = 'icmp', from_port = -1, to_port = -1, self = True)"),
        ingress("Ingress(ip_protocol = 'icmp', from_port = 3, to_port = -1, self = True)"),
        ingress("Ingress(ip_protocol = 'icmpv6', from_port = 255, to_port = 255, cidr_ipv6 = '::/0')"),
        egress("Egress(ip_protocol = 'icmpv6', from_port = -1, to_port = -1, cidr_ipv6 = '::/0')"),
    }) |source| try expect_success(source);
    try expect_failures(&.{
        .{ ingress("Ingress(ip_protocol = 'icmp', from_port = -2, to_port = -1, self = True)"), in_first ++ ".from_port: -2 is not an ICMP type between 0 and 255, or -1 for all types" },
        .{ ingress("Ingress(ip_protocol = 'icmp', from_port = 256, to_port = 0, self = True)"), in_first ++ ".from_port: 256 is not an ICMP type between 0 and 255, or -1 for all types" },
        .{ ingress("Ingress(ip_protocol = 'icmpv6', from_port = 1, to_port = -2, self = True)"), in_first ++ ".to_port: -2 is not an ICMP code between 0 and 255, or -1 for all codes" },
        .{ ingress("Ingress(ip_protocol = 'icmpv6', from_port = 1, to_port = 256, self = True)"), in_first ++ ".to_port: 256 is not an ICMP code between 0 and 255, or -1 for all codes" },
        .{ ingress("Ingress(ip_protocol = 'icmp', from_port = -1, to_port = 0, self = True)"), in_first ++ ".to_port: from_port = -1 is for all ICMP types, and needs to_port = -1" },
        .{ ingress("Ingress(ip_protocol = 'icmp', self = True)"), in_first ++ ": the rule needs from_port and to_port, or ip_protocol = \"-1\" for all traffic" },
        .{ egress("Egress(ip_protocol = 'icmpv6', self = True)"), "aws.security_group: for parameter egress[0]: icmpv6 needs from_port and to_port" },
    });
}

test "ports of the other protocols" {
    try expect_success(ingress("Ingress(from_port = 0, to_port = 65535, self = True)"));
    try expect_failures(&.{
        .{ ingress("Ingress(from_port = -1, to_port = -1, self = True)"), in_first ++ ".from_port: -1 is not between 0 and 65535" },
        .{ ingress("Ingress(from_port = 1, to_port = 65536, self = True)"), in_first ++ ".to_port: 65536 is not between 0 and 65535" },
        .{ ingress("Ingress(ip_protocol = 'udp', from_port = 65536, to_port = 65536, self = True)"), in_first ++ ".from_port: 65536 is not between 0 and 65535" },
    });
}

test "rules for IPv6" {
    try expect_success(ingress("Ingress(from_port = 443, to_port = 443, cidr_ip = '0.0.0.0/0'), Ingress(from_port = 443, to_port = 443, cidr_ipv6 = '::/0')"));
    try expect_success(egress("Egress(cidr_ipv6 = '2001:db8::/32'), Egress(cidr_ipv6 = '2001:db9::/32')"));
    try expect_failures(&.{
        .{ ingress("Ingress(from_port = 1, to_port = 1, cidr_ipv6 = '10.0.0.0/8')"), in_first ++ ".cidr_ipv6: \"10.0.0.0/8\" is not an IPv6 CIDR block such as 2001:db8::/32" },
        .{ ingress("Ingress(from_port = 1, to_port = 1, cidr_ipv6 = '2001:db8::1/32')"), in_first ++ ".cidr_ipv6: 2001:db8::1/32 does not start at the first address of its block" },
        .{ ingress("Ingress(from_port = 1, to_port = 1, cidr_ip = '::/0')"), in_first ++ ".cidr_ip: \"::/0\" is not an IPv4 CIDR block such as 10.0.0.0/16" },
        .{ ingress("Ingress(from_port = 1, to_port = 1, cidr_ipv6 = '2001:db8::/32'), Ingress(from_port = 1, to_port = 1, cidr_ipv6 = '2001:DB8:0::/32')"), same },
        .{ egress("Egress(cidr_ip = '0.0.0.0/0', cidr_ipv6 = '::/0')"), "aws.security_group: for parameter egress[0]: the rule needs exactly one of cidr_ip, cidr_ipv6, destination_security_group, destination_prefix_list, destination_prefix_list_id and self" },
    });
}

test "rules for prefix lists" {
    const by_list = "Ingress(from_port = 1, to_port = 1, source_prefix_list = peers)";
    const by_id = "Ingress(from_port = 1, to_port = 1, source_prefix_list_id = 'pl-63a5400a')";
    try expect_success(list ++ ingress(by_list ++ ", " ++ by_id ++ ", Ingress(from_port = 1, to_port = 1, source_prefix_list_id = 'pl-0123456789abcdef0'), Ingress(from_port = 1, to_port = 1, self = True)"));
    try expect_success(list ++ egress("Egress(destination_prefix_list = peers), Egress(destination_prefix_list_id = 'pl-63a5400a')"));
    const no_id = " is not an ID such as pl-0123456789abcdef0";
    try expect_failures(&.{
        .{ list ++ ingress(by_list ++ ", " ++ by_list), same },
        .{ ingress(by_id ++ ", " ++ by_id), same },
        .{ list ++ ingress("Ingress(from_port = 1, to_port = 1, source_prefix_list = peers, source_prefix_list_id = 'pl-63a5400a')"), in_first ++ ": the rule needs exactly one of cidr_ip, cidr_ipv6, source_security_group, source_prefix_list, source_prefix_list_id and self" },
        .{ far_list ++ ingress(by_list), in_first ++ ".source_prefix_list: peers is in another account or region" },
        .{ ingress("Ingress(from_port = 1, to_port = 1, source_prefix_list_id = 'pl-63a5400')"), in_first ++ ".source_prefix_list_id: \"pl-63a5400\"" ++ no_id },
        .{ ingress("Ingress(from_port = 1, to_port = 1, source_prefix_list_id = 'com.amazonaws.us-east-1.s3')"), in_first ++ ".source_prefix_list_id: \"com.amazonaws.us-east-1.s3\"" ++ no_id },
        .{ egress("Egress(destination_prefix_list_id = 'pl-63A5400A')"), "aws.security_group: for parameter egress[0].destination_prefix_list_id: \"pl-63A5400A\"" ++ no_id },
    });
}

test "a group of a peer VPC" {
    const by_group = "Ingress(from_port = 1, to_port = 1, source_security_group = other_group)";
    const far = "far = aws.vpc(name = 'c', region = ireland, cidr_block = '10.2.0.0/16')\nfar_group = aws.security_group(name = 'c', vpc = far, description = 'c', ingress = [], egress = [])\naws.vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = far)\n";
    try expect_success(peering ++ ingress(by_group));
    try expect_success(peering ++ egress("Egress(destination_security_group = other_group)"));
    // The peer can be in another account.
    try expect_success("customer = aws.vpc(name = 'c', region = aws.region(account = test, name = 'us-east-1'), cidr_block = '10.2.0.0/16')\ncustomer_group = aws.security_group(name = 'c', vpc = customer, description = 'c', ingress = [], egress = [])\naws.vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = customer)\n" ++ ingress("Ingress(from_port = 1, to_port = 1, source_security_group = customer_group)"));
    try expect_failures(&.{
        .{ ingress(by_group) ++ "\n" ++ peering, in_first ++ ".source_security_group: b is in the VPC b, and the rule needs an earlier call of aws.vpc_peering_connection between a and b" },
        .{ far ++ ingress("Ingress(from_port = 1, to_port = 1, source_security_group = far_group)"), in_first ++ ".source_security_group: c is in eu-west-1, and a rule can name a group of a peer VPC only in us-east-1, the region of its own group" },
    });
}

test "prefix lists" {
    const v4 = "aws.prefix_list(name = 'x', region = virginia, address_family = 'IPv4', max_entries = 2, entries = ";
    const v6 = "aws.prefix_list(name = 'x', region = virginia, address_family = 'IPv6', max_entries = 2, entries = ";
    try expect_success(v4 ++ "[])");
    try expect_success(v4 ++ "[PrefixListEntry(cidr = '10.0.0.0/8', description = 'x' * 255), PrefixListEntry(cidr = '10.0.0.0/9')])");
    try expect_success(v6 ++ "[PrefixListEntry(cidr = '2001:db8::/32')])");
    try expect_success("aws.prefix_list(name = 'x' * 255, region = virginia, address_family = 'IPv4', max_entries = 1000, entries = [PrefixListEntry(cidr = '10.0.%d.%d/32' % (i // 256, i % 256)) for i in range(1000)])");
    const parameter = "aws.prefix_list: for parameter ";
    try expect_failures(&.{
        .{ "aws.prefix_list(name = 'com.amazonaws.x', region = virginia, address_family = 'IPv4', max_entries = 1, entries = [])", parameter ++ "name: AWS keeps the names that start with com.amazonaws" },
        .{ "aws.prefix_list(name = 'x' * 256, region = virginia, address_family = 'IPv4', max_entries = 1, entries = [])", parameter ++ "name: the text has 256 characters, and the limit is 255" },
        .{ "aws.prefix_list(name = 'x', region = virginia, address_family = 'IPv4', max_entries = 0, entries = [])", parameter ++ "max_entries: 0 is not between 1 and 1000" },
        .{ "aws.prefix_list(name = 'x', region = virginia, address_family = 'IPv4', max_entries = 1001, entries = [])", parameter ++ "max_entries: 1001 is not between 1 and 1000" },
        .{ v4 ++ "[PrefixListEntry(cidr = '10.%d.0.0/16' % i) for i in range(3)])", parameter ++ "entries: 3 entries are more than max_entries, 2" },
        .{ v4 ++ "[PrefixListEntry(cidr = '2001:db8::/32')])", parameter ++ "entries[0].cidr: \"2001:db8::/32\" is not an IPv4 CIDR block such as 10.0.0.0/16" },
        .{ v6 ++ "[PrefixListEntry(cidr = '10.0.0.0/8')])", parameter ++ "entries[0].cidr: \"10.0.0.0/8\" is not an IPv6 CIDR block such as 2001:db8::/32" },
        .{ v4 ++ "[PrefixListEntry(cidr = '10.0.0.1/8')])", parameter ++ "entries[0].cidr: 10.0.0.1/8 does not start at the first address of its block" },
        .{ v4 ++ "[PrefixListEntry(cidr = '10.0.0.0/8'), PrefixListEntry(cidr = '10.0.0.0/8', description = 'x')])", parameter ++ "entries[1].cidr: entries[0] has the same block" },
        .{ v6 ++ "[PrefixListEntry(cidr = '2001:db8::/32'), PrefixListEntry(cidr = '2001:DB8::/32')])", parameter ++ "entries[1].cidr: entries[0] has the same block" },
        .{ v4 ++ "[PrefixListEntry(cidr = '10.0.0.0/8', description = 'x' * 256)])", parameter ++ "entries[0].description: the text has 256 characters, and the limit is 255" },
    });
}
