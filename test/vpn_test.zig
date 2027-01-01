//! Mistakes with VPN connections, with the gateways at both ends, and with their routes.
const std = @import("std");
const support = @import("mistake_support.zig");

const expect_failure = support.expect_failure;
const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

/// A device, and one gateway of each type that it can have a connection to.
const names =
    \\office = aws_customer_gateway(name = "office", region = virginia, ip_address = "192.0.2.1")
    \\side = aws_vpn_gateway(name = "side", region = virginia)
    \\hub = aws_transit_gateway(name = "hub", region = virginia)
    \\
;

inline fn customer(comptime arguments: []const u8) []const u8 {
    return names ++ "aws_customer_gateway(name = 'a', region = virginia, " ++ arguments ++ ")\n";
}

/// A connection to the virtual private gateway.
inline fn to_side(comptime arguments: []const u8) []const u8 {
    return names ++ "link = aws_vpn_connection(name = 'a', customer_gateway = office, vpn_gateway = side" ++ arguments ++ ")\n";
}

/// A connection to the transit gateway.
inline fn to_hub(comptime arguments: []const u8) []const u8 {
    return names ++ "link = aws_vpn_connection(name = 'a', customer_gateway = office, transit_gateway = hub" ++ arguments ++ ")\n";
}

inline fn tunnel(comptime options: []const u8) []const u8 {
    return ", vpn_tunnel_options_specifications = [VpnTunnelOptionsSpecification(" ++ options ++ ")]";
}

const in_tunnel = "aws_vpn_connection: for parameter vpn_tunnel_options_specifications[0].";

test "customer gateways" {
    const private = " is not a public address. AWS takes a private one only for a VPN over AWS Direct Connect, which castor does not have";
    try expect_failures(&.{
        .{ customer("ip_address = 'office'"), "aws_customer_gateway: for parameter ip_address: \"office\" is not an IP address such as 192.0.2.1" },
        .{ customer("ip_address = '10.0.0.1'"), "aws_customer_gateway: for parameter ip_address: 10.0.0.1" ++ private },
        .{ customer("ip_address = '172.31.0.1'"), "aws_customer_gateway: for parameter ip_address: 172.31.0.1" ++ private },
        .{ customer("ip_address = '192.168.0.1'"), "aws_customer_gateway: for parameter ip_address: 192.168.0.1" ++ private },
        .{ customer("ip_address = '100.127.0.1'"), "aws_customer_gateway: for parameter ip_address: 100.127.0.1" ++ private },
        .{ customer("ip_address = '169.254.0.1'"), "aws_customer_gateway: for parameter ip_address: 169.254.0.1" ++ private },
        .{ customer("ip_address = '255.255.255.255'"), "aws_customer_gateway: for parameter ip_address: 255.255.255.255" ++ private },
        .{ customer("ip_address = 'fd00::1'"), "aws_customer_gateway: for parameter ip_address: fd00::1" ++ private },
        .{ customer("ip_address = '192.0.2.2', bgp_asn = 0"), "aws_customer_gateway: for parameter bgp_asn: 0 is not between 1 and 4294967294" },
        .{ customer("ip_address = '192.0.2.2', bgp_asn = 4294967295"), "aws_customer_gateway: for parameter bgp_asn: 4294967295 is not between 1 and 4294967294" },
        .{ customer("ip_address = '192.0.2.2', bgp_asn = 7224"), "aws_customer_gateway: for parameter bgp_asn: AWS keeps 7224 for itself in us-east-1" },
        .{ "aws_customer_gateway(name = 'a', region = ireland, ip_address = '192.0.2.2', bgp_asn = 9059)", "aws_customer_gateway: for parameter bgp_asn: AWS keeps 9059 for itself in eu-west-1" },
        .{ "aws_customer_gateway(name = 'a', region = aws_region(account = production, name = 'ap-northeast-1'), ip_address = '192.0.2.2', bgp_asn = 10124)", "aws_customer_gateway: for parameter bgp_asn: AWS keeps 10124 for itself in ap-northeast-1" },
        .{ "aws_customer_gateway(name = 'a', region = aws_region(account = production, name = 'ap-southeast-1'), ip_address = '192.0.2.2', bgp_asn = 17943)", "aws_customer_gateway: for parameter bgp_asn: AWS keeps 17943 for itself in ap-southeast-1" },
        .{ customer("ip_address = '192.0.2.2', device_name = ''"), "aws_customer_gateway: for parameter device_name: the text is empty" },
        .{ customer("ip_address = '192.0.2.2', device_name = 'x' * 256"), "aws_customer_gateway: for parameter device_name: the text has 256 characters, and the limit is 255" },
        .{ customer("ip_address = '192.0.2.1'"), "aws_customer_gateway: for parameter device_name: the customer gateway office has the same ip_address, bgp_asn and device_name. Use that one, or give this one another device_name" },
        .{ names ++ "aws_customer_gateway(name = 'office', region = virginia, ip_address = '192.0.2.2')", "aws_customer_gateway: a.star:22:30 already declares one with the same name" },
    });
    inline for (.{ "bgp_asn = 1", "bgp_asn = 4294967294", "bgp_asn = 9059", "device_name = 'x' * 255" }) |rest| try expect_success(customer("ip_address = '192.0.2.1', " ++ rest));
    inline for (.{ "2001:db8::1", "172.32.0.1", "100.128.0.1", "223.255.255.255" }) |address| try expect_success(customer("ip_address = '" ++ address ++ "'"));
    // The same device can have a gateway in each region.
    try expect_success(names ++ "aws_customer_gateway(name = 'office', region = ireland, ip_address = '192.0.2.1')");
}

test "virtual private gateways" {
    const ranges = " is not between 64512 and 65534, or between 4200000000 and 4294967294";
    try expect_failures(&.{
        .{ "aws_vpn_gateway(name = 'a', region = virginia, amazon_side_asn = 64511)", "aws_vpn_gateway: for parameter amazon_side_asn: 64511" ++ ranges },
        .{ "aws_vpn_gateway(name = 'a', region = virginia, amazon_side_asn = 4294967295)", "aws_vpn_gateway: for parameter amazon_side_asn: 4294967295" ++ ranges },
    });
    try expect_success("aws_vpn_gateway(name = 'a', region = virginia, amazon_side_asn = 65534)");
}

const attachment = names ++ "aws_vpc_gateway_attachment(vpc = vpc, vpn_gateway = side)\n";

test "attachments of gateways to a VPC" {
    const one_gateway = "aws_vpc_gateway_attachment: the call needs exactly one of internet_gateway and vpn_gateway";
    try expect_failures(&.{
        .{ "aws_vpc_gateway_attachment(vpc = other_vpc)", one_gateway },
        .{ names ++ "aws_vpc_gateway_attachment(vpc = other_vpc, internet_gateway = aws_internet_gateway(name = 'b', region = virginia), vpn_gateway = side)", one_gateway },
        .{ attachment ++ "aws_vpc_gateway_attachment(vpc = other_vpc, vpn_gateway = side)", "aws_vpc_gateway_attachment: for parameter vpn_gateway: it is attached to the VPC a already" },
        .{ attachment ++ "aws_vpc_gateway_attachment(vpc = vpc, vpn_gateway = aws_vpn_gateway(name = 'b', region = virginia))", "aws_vpc_gateway_attachment: a.star:25:27 already declares one with the same vpc. A VPC can have one vpn_gateway" },
        .{ "aws_vpc_gateway_attachment(vpc = vpc, internet_gateway = aws_internet_gateway(name = 'b', region = virginia))", "aws_vpc_gateway_attachment: a.star:21:27 already declares one with the same vpc. A VPC can have one internet_gateway" },
        .{ "aws_vpc_gateway_attachment(vpc = vpc, vpn_gateway = aws_vpn_gateway(name = 'b', region = ireland))", "aws_vpc_gateway_attachment: for parameter vpn_gateway: b is in another account or region" },
        // A virtual private gateway does not lead to the internet.
        .{ names ++ "aws_vpc_gateway_attachment(vpc = other_vpc, vpn_gateway = side)\nother_subnet = aws_subnet(name = 'b', vpc = other_vpc, cidr_block = '10.1.0.0/24', availability_zone = 'us-east-1b')\naws_nat_gateway(name = 'b', subnet = other_subnet, eip = aws_eip(name = 'b', region = virginia))", "aws_nat_gateway: for parameter subnet: the VPC b needs an earlier call of aws_vpc_gateway_attachment with an internet_gateway" },
    });
    // The VPC has an internet gateway too.
    try expect_success(attachment);
}

test "routes to a virtual private gateway" {
    const route = "aws_route(route_table = routes, destination_cidr_block = '192.168.0.0/16', vpn_gateway = side)";
    try expect_failures(&.{
        .{ names ++ route, "aws_route: for parameter vpn_gateway: the route needs an earlier call of aws_vpc_gateway_attachment for this gateway" },
        .{ attachment ++ "aws_route(route_table = other_routes, destination_cidr_block = '192.168.0.0/16', vpn_gateway = side)", "aws_route: for parameter vpn_gateway: it is attached to another VPC than that of the route table b" },
    });
    try expect_success(attachment ++ route);
}

test "the two ends of a connection" {
    const one_gateway = "aws_vpn_connection: the connection needs exactly one of vpn_gateway and transit_gateway";
    const start = names ++ "aws_vpn_connection(name = 'a', customer_gateway = office";
    try expect_failures(&.{
        .{ start ++ ")", one_gateway },
        .{ start ++ ", vpn_gateway = side, transit_gateway = hub)", one_gateway },
        .{ start ++ ", vpn_gateway = aws_vpn_gateway(name = 'b', region = ireland))", "aws_vpn_connection: for parameter vpn_gateway: b is in another account or region" },
        .{ start ++ ", transit_gateway = aws_transit_gateway(name = 'b', region = ireland))", "aws_vpn_connection: for parameter transit_gateway: b is in another account or region" },
        .{ to_side("") ++ "aws_vpn_connection(name = 'a', customer_gateway = office, transit_gateway = hub)", "aws_vpn_connection: a.star:25:26 already declares one with the same name" },
    });
    try expect_success(to_side(""));
    try expect_success(to_hub(""));
    const same_number = names ++ "near = aws_customer_gateway(name = 'near', region = virginia, ip_address = '192.0.2.2', bgp_asn = 64512)\naws_vpn_connection(name = 'a', customer_gateway = near, vpn_gateway = side";
    try expect_failure(same_number ++ ")", "aws_vpn_connection: for parameter vpn_gateway: side and the customer gateway near both have the number 64512, and BGP needs two different ones");
    try expect_success(same_number ++ ", static_routes_only = True)");
}

test "what only a transit gateway has" {
    const reason = "a connection to a virtual private gateway takes only the default. Use a transit_gateway for another value";
    try expect_failures(&.{
        .{ to_side(", enable_acceleration = True"), "aws_vpn_connection: for parameter enable_acceleration: " ++ reason },
        .{ to_side(", outside_ip_address_type = 'Ipv6'"), "aws_vpn_connection: for parameter outside_ip_address_type: " ++ reason },
        .{ to_side(", tunnel_inside_ip_version = 'ipv6'"), "aws_vpn_connection: for parameter tunnel_inside_ip_version: " ++ reason },
        .{ to_side(", tunnel_bandwidth = 'large'"), "aws_vpn_connection: for parameter tunnel_bandwidth: " ++ reason },
        .{ to_hub(", tunnel_bandwidth = 'large', enable_acceleration = True"), "aws_vpn_connection: for parameter tunnel_bandwidth: a connection with enable_acceleration takes only standard" },
        .{ to_hub(", tunnel_bandwidth = 'huge'"), "\"huge\" is not a TunnelBandwidth, want \"standard\" or \"large\"" },
    });
    inline for (.{ "enable_acceleration = True", "tunnel_inside_ip_version = 'ipv6'", "tunnel_bandwidth = 'large'", "pre_shared_key_storage = 'SecretsManager'" }) |argument| try expect_success(to_hub(", " ++ argument));
}

test "the address of the device and the outside of the tunnels" {
    const far = names ++ "far = aws_customer_gateway(name = 'far', region = virginia, ip_address = '2001:db8::1')\naws_vpn_connection(name = 'b', customer_gateway = far, transit_gateway = hub";
    try expect_failures(&.{
        .{ to_hub(", outside_ip_address_type = 'Ipv6'"), "aws_vpn_connection: for parameter outside_ip_address_type: the customer gateway office has the address 192.0.2.1, which needs PublicIpv4" },
        .{ far ++ ")", "aws_vpn_connection: for parameter outside_ip_address_type: the customer gateway far has the address 2001:db8::1, which needs Ipv6" },
    });
    try expect_success(far ++ ", outside_ip_address_type = 'Ipv6')");
}

test "the networks that can use the tunnels" {
    const ipv6 = ", tunnel_inside_ip_version = 'ipv6'";
    try expect_failures(&.{
        .{ to_side(", local_ipv4_network_cidr = '192.168.0.1/16'"), "aws_vpn_connection: for parameter local_ipv4_network_cidr: 192.168.0.1/16 does not start at the first address of its block" },
        .{ to_side(", remote_ipv4_network_cidr = '::/0'"), "aws_vpn_connection: for parameter remote_ipv4_network_cidr: \"::/0\" is not an IPv4 CIDR block such as 10.0.0.0/16" },
        .{ to_hub(ipv6 ++ ", local_ipv4_network_cidr = '192.168.0.0/16'"), "aws_vpn_connection: for parameter local_ipv4_network_cidr: it needs tunnel_inside_ip_version = \"ipv4\"" },
        .{ to_hub(ipv6 ++ ", local_ipv6_network_cidr = '10.0.0.0/8'"), "aws_vpn_connection: for parameter local_ipv6_network_cidr: \"10.0.0.0/8\" is not an IPv6 CIDR block such as 2001:db8::/32" },
        .{ to_hub(", remote_ipv6_network_cidr = '2001:db8::/32'"), "aws_vpn_connection: for parameter remote_ipv6_network_cidr: it needs tunnel_inside_ip_version = \"ipv6\"" },
    });
    try expect_success(to_side(", local_ipv4_network_cidr = '192.168.0.0/16', remote_ipv4_network_cidr = '10.0.0.0/16'"));
    try expect_success(to_hub(ipv6 ++ ", local_ipv6_network_cidr = '2001:db8::/32', remote_ipv6_network_cidr = '::/0'"));
}

test "the inside addresses of a tunnel" {
    const ipv6 = ", tunnel_inside_ip_version = 'ipv6'";
    try expect_failures(&.{
        .{ to_side(tunnel("tunnel_inside_cidr = '169.254.10.0'")), in_tunnel ++ "tunnel_inside_cidr: \"169.254.10.0\" is not an IPv4 CIDR block such as 10.0.0.0/16" },
        .{ to_side(tunnel("tunnel_inside_cidr = '169.254.10.0/29'")), in_tunnel ++ "tunnel_inside_cidr: 169.254.10.0/29 is not a /30 block inside 169.254.0.0/16" },
        .{ to_side(tunnel("tunnel_inside_cidr = '10.0.0.0/30'")), in_tunnel ++ "tunnel_inside_cidr: 10.0.0.0/30 is not a /30 block inside 169.254.0.0/16" },
        .{ to_side(tunnel("tunnel_inside_cidr = '169.254.5.0/30'")), in_tunnel ++ "tunnel_inside_cidr: AWS keeps 169.254.5.0/30 for itself" },
        .{ to_side(tunnel("tunnel_inside_cidr = '169.254.169.252/30'")), in_tunnel ++ "tunnel_inside_cidr: AWS keeps 169.254.169.252/30 for itself" },
        .{ to_hub(ipv6 ++ tunnel("tunnel_inside_ipv6_cidr = 'fd00::/125'")), in_tunnel ++ "tunnel_inside_ipv6_cidr: fd00::/125 is not a /126 block inside fd00::/8" },
        .{ to_hub(ipv6 ++ tunnel("tunnel_inside_ipv6_cidr = 'fc00::/126'")), in_tunnel ++ "tunnel_inside_ipv6_cidr: fc00::/126 is not a /126 block inside fd00::/8" },
        .{ to_hub(tunnel("tunnel_inside_ipv6_cidr = 'fd00::/126'")), in_tunnel ++ "tunnel_inside_ipv6_cidr: it needs tunnel_inside_ip_version = \"ipv6\" in the connection" },
    });
    try expect_success(to_side(tunnel("tunnel_inside_cidr = '169.254.5.4/30'")));
    try expect_success(to_hub(ipv6 ++ tunnel("tunnel_inside_cidr = '169.254.10.0/30', tunnel_inside_ipv6_cidr = 'fd00::/126'")));
}

test "one inside block for two tunnels" {
    const block = tunnel("tunnel_inside_cidr = '169.254.10.0/30'");
    const ipv6 = ", tunnel_inside_ip_version = 'ipv6'" ++ tunnel("tunnel_inside_ipv6_cidr = 'fd00::/126'");
    const second = "home = aws_customer_gateway(name = 'home', region = virginia, ip_address = '192.0.2.9')\naws_vpn_connection(name = 'b', customer_gateway = home, ";
    const twice = ", vpn_tunnel_options_specifications = [VpnTunnelOptionsSpecification(tunnel_inside_cidr = '169.254.10.0/30')] * 2";
    try expect_failures(&.{
        .{ to_hub(twice), "aws_vpn_connection: for parameter vpn_tunnel_options_specifications[1].tunnel_inside_cidr: 169.254.10.0/30 is the block of another tunnel already, in the connection a" },
        .{ to_side(block) ++ second ++ "vpn_gateway = side" ++ block ++ ")", in_tunnel ++ "tunnel_inside_cidr: 169.254.10.0/30 is the block of another tunnel already, in the connection a" },
        .{ to_hub(ipv6) ++ second ++ "transit_gateway = hub, tunnel_inside_ip_version = 'ipv6'" ++ tunnel("tunnel_inside_ipv6_cidr = 'fd00:0::/126'") ++ ")", in_tunnel ++ "tunnel_inside_ipv6_cidr: fd00:0::/126 is the block of another tunnel already, in the connection a" },
        .{ to_side(", vpn_tunnel_options_specifications = [VpnTunnelOptionsSpecification()] * 3"), "aws_vpn_connection: for parameter vpn_tunnel_options_specifications: a connection has 2 tunnels, and the list has 3" },
    });
    // AWS allows it for two connections to a transit gateway, and for two gateways.
    try expect_success(to_hub(block) ++ second ++ "transit_gateway = hub" ++ block ++ ")");
    try expect_success(to_hub(block) ++ second ++ "vpn_gateway = side" ++ block ++ ")");
    try expect_success(to_side(block) ++ second ++ "transit_gateway = hub" ++ block ++ ")");
}

test "the encryption of a tunnel" {
    try expect_failures(&.{
        .{ to_side(tunnel("phase1_dh_group_numbers = [14, 5]")), in_tunnel ++ "phase1_dh_group_numbers[1]: AWS does not take the Diffie-Hellman group 5 in this phase. It takes { 2, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 35 }" },
        .{ to_side(tunnel("phase2_dh_group_numbers = [25]")), in_tunnel ++ "phase2_dh_group_numbers[0]: AWS does not take the Diffie-Hellman group 25 in this phase. It takes { 2, 5, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 35, 36, 37 }" },
        .{ to_side(tunnel("phase2_dh_group_numbers = [14, 14]")), in_tunnel ++ "phase2_dh_group_numbers[1]: the list has it already" },
        .{ to_side(tunnel("ike_versions = ['ikev2', 'ikev2']")), in_tunnel ++ "ike_versions[1]: the list has it already" },
        .{ to_side(tunnel("phase1_encryption_algorithms = ['AES512']")), "\"AES512\" is not a EncryptionAlgorithm (did you mean \"AES128\"?)" },
        .{ to_side(tunnel("ike_versions = ['ikev1'], startup_action = 'start'")), in_tunnel ++ "startup_action: AWS starts a tunnel only with ikev2, which ike_versions does not have" },
    });
    try expect_success(to_side(tunnel("ike_versions = ['ikev2'], startup_action = 'start', phase1_dh_group_numbers = [2, 35], phase2_dh_group_numbers = [5, 37]")));
    try expect_success(to_side(tunnel("phase1_encryption_algorithms = ['AES256-GCM-16'], phase2_encryption_algorithms = ['AES128', 'AES256'], phase1_integrity_algorithms = ['SHA2-384'], phase2_integrity_algorithms = ['SHA2-512']")));
}

test "the times of a tunnel" {
    try expect_failures(&.{
        .{ to_side(tunnel("phase1_lifetime_seconds = 28801")), in_tunnel ++ "phase1_lifetime_seconds: 28801 is not between 900 and 28800" },
        .{ to_side(tunnel("phase2_lifetime_seconds = 899")), in_tunnel ++ "phase2_lifetime_seconds: 899 is not between 900 and 3600" },
        // Without a value, phase 2 has the 3,600 seconds of AWS.
        .{ to_side(tunnel("phase1_lifetime_seconds = 3600")), in_tunnel ++ "phase2_lifetime_seconds: it needs a value less than 3600, the phase1_lifetime_seconds, because the default of AWS is 3600" },
        .{ to_side(tunnel("phase1_lifetime_seconds = 1000, phase2_lifetime_seconds = 1000")), in_tunnel ++ "phase2_lifetime_seconds: 1000 is not less than 1000, the phase1_lifetime_seconds" },
        .{ to_side(tunnel("rekey_margin_time_seconds = 59")), in_tunnel ++ "rekey_margin_time_seconds: 59 is not between 60 and 1800, half of the seconds of phase 2" },
        .{ to_side(tunnel("phase2_lifetime_seconds = 1000, rekey_margin_time_seconds = 501")), in_tunnel ++ "rekey_margin_time_seconds: 501 is not between 60 and 500, half of the seconds of phase 2" },
        .{ to_side(tunnel("rekey_fuzz_percentage = 101")), in_tunnel ++ "rekey_fuzz_percentage: 101 is not between 0 and 100" },
        .{ to_side(tunnel("replay_window_size = 63")), in_tunnel ++ "replay_window_size: 63 is not between 64 and 2048" },
        .{ to_side(tunnel("dpd_timeout_seconds = 29")), in_tunnel ++ "dpd_timeout_seconds: 29 is not between 30 and 2147483647" },
    });
    try expect_success(to_side(tunnel("phase1_lifetime_seconds = 901, phase2_lifetime_seconds = 900, rekey_margin_time_seconds = 450, rekey_fuzz_percentage = 0, replay_window_size = 2048, dpd_timeout_seconds = 30")));
}

test "the tunnels of an accelerated connection" {
    const reason = "the device must start the tunnels of a connection with enable_acceleration";
    try expect_failures(&.{
        .{ to_hub(", enable_acceleration = True" ++ tunnel("startup_action = 'start'")), in_tunnel ++ "startup_action: " ++ reason },
        .{ to_hub(", enable_acceleration = True" ++ tunnel("dpd_timeout_action = 'restart'")), in_tunnel ++ "dpd_timeout_action: " ++ reason },
    });
    try expect_success(to_hub(", enable_acceleration = True" ++ tunnel("startup_action = 'add', dpd_timeout_action = 'clear', enable_tunnel_lifecycle_control = True")));
    try expect_success(to_hub(tunnel("startup_action = 'start', dpd_timeout_action = 'restart'")));
}

test "castor takes no key" {
    try expect_failure(to_side(tunnel("pre_shared_key = 'a1'")), "VpnTunnelOptionsSpecification: unexpected keyword argument pre_shared_key");
}

test "static routes of a connection" {
    const static = ", static_routes_only = True";
    const route = "aws_vpn_connection_route(vpn_connection = link, destination_cidr_block = '192.168.0.0/16')\n";
    const many = "[aws_vpn_connection_route(vpn_connection = link, destination_cidr_block = '192.168.%d.0/24' % i) for i in range(";
    try expect_failures(&.{
        .{ to_side(static) ++ "aws_vpn_connection_route(vpn_connection = link, destination_cidr_block = 'office')", "aws_vpn_connection_route: for parameter destination_cidr_block: \"office\" is not an IPv4 CIDR block such as 10.0.0.0/16" },
        .{ to_side("") ++ route, "aws_vpn_connection_route: for parameter vpn_connection: a needs static_routes_only = True, because it gets its routes from BGP otherwise" },
        .{ to_hub(static) ++ route, "aws_vpn_connection_route: for parameter vpn_connection: a leads to a transit gateway. Use aws_transit_gateway_route instead" },
        .{ to_side(static) ++ route ++ route, "aws_vpn_connection_route: a.star:26:25 already declares one with the same vpn_connection and destination_cidr_block" },
        .{ to_side(static) ++ many ++ "101)]", "aws_vpn_connection_route: for parameter vpn_connection: a has more than 100 static routes" },
    });
    try expect_success(to_side(static) ++ many ++ "100)]");
}
