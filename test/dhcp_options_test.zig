//! Mistakes with DHCP options and their associations.
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

inline fn options(comptime arguments: []const u8) []const u8 {
    return with_servers("['10.0.0.1']" ++ arguments);
}

inline fn with_servers(comptime servers: []const u8) []const u8 {
    return "options = aws_dhcp_options(name = 'a', region = virginia, domain_name_servers = " ++ servers ++ ")\n";
}

test "servers" {
    const five = "['10.0.0.1', '10.0.0.2', '10.0.0.3', '10.0.0.4', '10.0.0.5']";
    try expect_failures(&.{
        .{ with_servers("[]"), "aws_dhcp_options: for parameter domain_name_servers: the set needs a server, such as AmazonProvidedDNS" },
        .{ with_servers(five), "aws_dhcp_options: for parameter domain_name_servers: 5 servers are more than 4" },
        .{ options(", ntp_servers = " ++ five), "aws_dhcp_options: for parameter ntp_servers: 5 servers are more than 4" },
        .{ options(", netbios_name_servers = " ++ five), "aws_dhcp_options: for parameter netbios_name_servers: 5 servers are more than 4" },
        .{ options(", ntp_servers = ['10.0.0.1', '10.0.0.1']"), "aws_dhcp_options: for parameter ntp_servers[1]: the list has it already" },
        .{ options(", ntp_servers = ['time.example.com']"), "aws_dhcp_options: for parameter ntp_servers[0]: \"time.example.com\" is not an IPv4 address such as 10.0.0.2" },
        .{ options(", netbios_name_servers = ['10.0.0']"), "aws_dhcp_options: for parameter netbios_name_servers[0]: \"10.0.0\" is not an IPv4 address such as 10.0.0.2" },
        .{ with_servers("['10.0.0.1', 'dns.example.com']"), "aws_dhcp_options: for parameter domain_name_servers[1]: \"dns.example.com\" is not an IPv4 address such as 10.0.0.2, or AmazonProvidedDNS" },
        .{ with_servers("['10.0.0.1', 'AmazonProvidedDNS']"), "aws_dhcp_options: for parameter domain_name_servers[1]: AmazonProvidedDNS cannot be beside another server" },
    });
    try expect_success(with_servers("['AmazonProvidedDNS']"));
    try expect_success(with_servers("['10.0.0.1', '10.0.0.2', '10.0.0.3', '10.0.0.4']"));
}

test "other options" {
    try expect_failures(&.{
        .{ options(", netbios_name_servers = ['10.0.0.1']"), "aws_dhcp_options: missing argument for netbios_node_type, which netbios_name_servers needs" },
        .{ options(", domain_name = 'example..com'"), "aws_dhcp_options: for parameter domain_name: \"example..com\" is not a domain name such as example.com" },
        .{ options(", domain_name = 'a.example b.example'"), "aws_dhcp_options: for parameter domain_name: \"a.example b.example\" is not a domain name such as example.com" },
        .{ options(", netbios_node_type = 3"), "aws_dhcp_options: for parameter netbios_node_type: 3 is not 1, 2, 4 or 8" },
        .{ options(", ipv6_address_preferred_lease_time = 139"), "aws_dhcp_options: for parameter ipv6_address_preferred_lease_time: 139 is not between 140 and 2147483647" },
        .{ options(", ipv6_address_preferred_lease_time = 2147483648"), "aws_dhcp_options: for parameter ipv6_address_preferred_lease_time: 2147483648 is not between 140 and 2147483647" },
    });
    try expect_success(options(", domain_name = 'example.com'"));
    try expect_success(options(", netbios_node_type = 2"));
    try expect_success(options(", netbios_node_type = 8, netbios_name_servers = ['10.0.0.1']"));
    try expect_success(options(", ipv6_address_preferred_lease_time = 140"));
    try expect_success(options(", ipv6_address_preferred_lease_time = 2147483647"));
}

test "associations with VPCs" {
    const association = "aws_vpc_dhcp_options_association(vpc = vpc, dhcp_options = options)\n";
    const set = options("");
    try expect_success(set ++ association ++ "aws_vpc_dhcp_options_association(vpc = other_vpc, dhcp_options = options)\n");
    try expect_failures(&.{
        .{ "options = aws_dhcp_options(name = 'a', region = ireland, domain_name_servers = ['10.0.0.1'])\n" ++ association, "aws_vpc_dhcp_options_association: for parameter dhcp_options: a is in another account or region" },
        .{ set ++ association ++ association, "aws_vpc_dhcp_options_association: a.star:23:33 already declares one with the same vpc" },
    });
}
