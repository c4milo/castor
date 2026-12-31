//! Mistakes with what connects a VPC to another network: peering connections, transit gateways, and the routes to them.
const std = @import("std");
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const peering = "peering = aws_vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = other_vpc)\n";
const third_vpc = "third = aws_vpc(name = 'c', region = virginia, cidr_block = '10.2.0.0/16')\n";
const transit = "transit = aws_transit_gateway(name = 'a', region = virginia)\n";
const attachment = transit ++ "aws_transit_gateway_attachment(name = 'a', transit_gateway = transit, vpc = vpc, subnets = [subnet])\n";
/// Makes `interface`, which takes the traffic of others.
const router = "interface = aws_network_interface(name = 'a', subnet = subnet, security_groups = [group], source_dest_check = False)\n";
const firewall = "firewall = aws_vpc_endpoint(name = 'a', vpc = vpc, vpc_endpoint_type = 'GatewayLoadBalancer', service_name = 'com.amazonaws.vpce.us-east-1.vpce-svc-0123456789abcdef0', subnets = [subnet])\n";
const one_target = "aws_route: the route needs exactly one of internet_gateway, egress_only_internet_gateway, nat_gateway, network_interface, vpc_peering_connection, transit_gateway, vpc_endpoint and vpn_gateway";

inline fn route(comptime arguments: []const u8) []const u8 {
    return "aws_route(route_table = routes, destination_cidr_block = '10.8.0.0/16', " ++ arguments ++ ")\n";
}

test "peering connections" {
    try expect_success(peering);
    try expect_success(peering ++ third_vpc ++ "aws_vpc_peering_connection(name = 'b', vpc = vpc, peer_vpc = third)");
    // The peer can be in another account and another region.
    try expect_success("far = aws_vpc(name = 'c', region = aws_region(account = test, name = 'eu-west-1'), cidr_block = '10.2.0.0/16')\naws_vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = far)");
    try expect_failures(&.{
        .{ "aws_vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = vpc)", "aws_vpc_peering_connection: for parameter peer_vpc: it is the same VPC as vpc" },
        .{ "far = aws_vpc(name = 'c', region = ireland, cidr_block = '10.0.0.0/20')\naws_vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = far)", "aws_vpc_peering_connection: for parameter peer_vpc: 10.0.0.0/20, the block of the VPC c, overlaps 10.0.0.0/16, the block of the VPC a" },
        .{ "far = aws_vpc(name = 'c', region = ireland, cidr_block = '10.0.0.0/20')\naws_vpc_peering_connection(name = 'a', vpc = far, peer_vpc = vpc)", "aws_vpc_peering_connection: for parameter peer_vpc: 10.0.0.0/16, the block of the VPC a, overlaps 10.0.0.0/20, the block of the VPC c" },
        .{ peering ++ "aws_vpc_peering_connection(name = 'b', vpc = vpc, peer_vpc = other_vpc)", "aws_vpc_peering_connection: for parameter peer_vpc: a connects the two VPCs already" },
        .{ peering ++ "aws_vpc_peering_connection(name = 'b', vpc = other_vpc, peer_vpc = vpc)", "aws_vpc_peering_connection: for parameter peer_vpc: a connects the two VPCs already" },
        .{ peering ++ third_vpc ++ "aws_vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = third)", "aws_vpc_peering_connection: a.star:22:37 already declares one with the same name" },
        .{ "aws_vpc_peering_connection(name = '', vpc = vpc, peer_vpc = other_vpc)", "aws_vpc_peering_connection: for parameter name: the text is empty" },
    });
}

test "transit gateways" {
    for ([_][]const u8{ "64512", "65534", "4200000000", "4294967294" }) |number| {
        var buffer: [128]u8 = undefined;
        const source = try std.fmt.bufPrint(&buffer, "aws_transit_gateway(name = 'a', region = virginia, amazon_side_asn = {s})", .{number});
        try expect_success(source);
    }
    try expect_success("aws_transit_gateway(name = 'a', region = virginia, description = 'x' * 255)");
    const ranges = " is not between 64512 and 65534, or between 4200000000 and 4294967294";
    try expect_failures(&.{
        .{ "aws_transit_gateway(name = 'a', region = virginia, amazon_side_asn = 64511)", "aws_transit_gateway: for parameter amazon_side_asn: 64511" ++ ranges },
        .{ "aws_transit_gateway(name = 'a', region = virginia, amazon_side_asn = 65535)", "aws_transit_gateway: for parameter amazon_side_asn: 65535" ++ ranges },
        .{ "aws_transit_gateway(name = 'a', region = virginia, amazon_side_asn = 4199999999)", "aws_transit_gateway: for parameter amazon_side_asn: 4199999999" ++ ranges },
        .{ "aws_transit_gateway(name = 'a', region = virginia, amazon_side_asn = 4294967295)", "aws_transit_gateway: for parameter amazon_side_asn: 4294967295" ++ ranges },
        .{ "aws_transit_gateway(name = 'a', region = virginia, description = 'x' * 256)", "aws_transit_gateway: for parameter description: the text has 256 characters, and the limit is 255" },
    });
}

test "attachments of transit gateways" {
    const in_vpc = "aws_transit_gateway_attachment(name = 'b', transit_gateway = transit, vpc = vpc, subnets = ";
    try expect_success(attachment ++ "aws_transit_gateway_attachment(name = 'b', transit_gateway = aws_transit_gateway(name = 'b', region = virginia), vpc = vpc, subnets = [subnet])");
    try expect_success(transit ++ "second = aws_subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1b')\n" ++ in_vpc ++ "[subnet, second])");
    try expect_failures(&.{
        .{ transit ++ in_vpc ++ "[])", "aws_transit_gateway_attachment: for parameter subnets: the attachment needs a subnet" },
        .{ transit ++ in_vpc ++ "[subnet, subnet])", "aws_transit_gateway_attachment: for parameter subnets[1]: the list has it already" },
        .{ transit ++ "second = aws_subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1a')\n" ++ in_vpc ++ "[subnet, second])", "aws_transit_gateway_attachment: for parameter subnets[1]: a and b are both in us-east-1a, and the list can have only one subnet for each availability zone" },
        .{ transit ++ "aws_transit_gateway_attachment(name = 'b', transit_gateway = transit, vpc = other_vpc, subnets = [subnet])", "aws_transit_gateway_attachment: for parameter subnets[0]: a is in the VPC a, and not in b" },
        .{ transit ++ "local = aws_subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1-bos-1a')\n" ++ in_vpc ++ "[subnet, local])", "aws_transit_gateway_attachment: for parameter subnets[1]: the subnet b is in us-east-1-bos-1a, and a transit gateway takes no subnet of a local zone or a Wavelength zone" },
        .{ "transit = aws_transit_gateway(name = 'a', region = ireland)\n" ++ in_vpc ++ "[subnet])", "aws_transit_gateway_attachment: for parameter transit_gateway: a is in another account or region" },
        .{ attachment ++ in_vpc ++ "[subnet])", "aws_transit_gateway_attachment: for parameter vpc: a attaches the VPC to this gateway already" },
    });
}

test "routes to each target" {
    try expect_success(router ++ route("network_interface = interface"));
    try expect_success(peering ++ route("vpc_peering_connection = peering"));
    // The VPC that did not ask for the connection needs a route back.
    try expect_success(peering ++ "aws_route(route_table = other_routes, destination_cidr_block = '10.0.0.0/16', vpc_peering_connection = peering)");
    try expect_success(attachment ++ route("transit_gateway = transit"));
    try expect_success(firewall ++ route("vpc_endpoint = firewall"));
    // These two can also take the traffic between two subnets.
    try expect_success(router ++ "aws_route(route_table = routes, destination_cidr_block = '10.0.0.0/24', network_interface = interface)");
    try expect_success(firewall ++ "aws_route(route_table = routes, destination_cidr_block = '10.0.0.0/24', vpc_endpoint = firewall)");
}

test "routes with a wrong target" {
    const inside = "aws_route: for parameter destination_cidr_block: 10.0.0.0/24 is inside 10.0.0.0/16, the block of the VPC. The route needs a nat_gateway, a network_interface or a vpc_endpoint, and an earlier call of aws_subnet with exactly this block";
    const link = "link = aws_vpc_endpoint(name = 'a', vpc = vpc, vpc_endpoint_type = 'Interface', service_name = 'com.amazonaws.us-east-1.ec2', subnets = [subnet], security_groups = [group])\n";
    try expect_failures(&.{
        .{ "interface = aws_network_interface(name = 'a', subnet = subnet, security_groups = [group])\n" ++ route("network_interface = interface"), "aws_route: for parameter network_interface: a needs source_dest_check = False, because AWS drops the traffic of others without it" },
        .{ router ++ "aws_route(route_table = other_routes, destination_cidr_block = '10.8.0.0/16', network_interface = interface)", "aws_route: for parameter network_interface: a is in the VPC a, and not in b" },
        .{ third_vpc ++ "peering = aws_vpc_peering_connection(name = 'a', vpc = other_vpc, peer_vpc = third)\n" ++ route("vpc_peering_connection = peering"), "aws_route: for parameter vpc_peering_connection: a does not connect the VPC of the route table a" },
        .{ transit ++ route("transit_gateway = transit"), "aws_route: for parameter transit_gateway: the route needs an earlier call of aws_transit_gateway_attachment for this gateway and the VPC a" },
        .{ attachment ++ "aws_route(route_table = other_routes, destination_cidr_block = '10.8.0.0/16', transit_gateway = transit)", "aws_route: for parameter transit_gateway: the route needs an earlier call of aws_transit_gateway_attachment for this gateway and the VPC b" },
        .{ firewall ++ "aws_route(route_table = other_routes, destination_cidr_block = '10.8.0.0/16', vpc_endpoint = firewall)", "aws_route: for parameter vpc_endpoint: a is in the VPC a, and not in b" },
        .{ firewall ++ "offices = aws_prefix_list(name = 'a', region = virginia, address_family = 'IPv4', max_entries = 1, entries = [])\naws_route(route_table = routes, destination_prefix_list = offices, vpc_endpoint = firewall)", "aws_route: for parameter vpc_endpoint: AWS allows no prefix list as the destination of a route to an endpoint" },
        .{ firewall ++ "aws_route(route_table = routes, destination_prefix_list_id = 'pl-0123456789abcdef0', vpc_endpoint = firewall)", "aws_route: for parameter vpc_endpoint: AWS allows no prefix list as the destination of a route to an endpoint" },
        .{ link ++ route("vpc_endpoint = link"), "aws_route: for parameter vpc_endpoint: a has the type Interface, and a route can lead only to one of the type GatewayLoadBalancer" },
        .{ "s3 = aws_vpc_endpoint(name = 'a', vpc = vpc, service_name = 'com.amazonaws.us-east-1.s3', route_tables = [routes])\n" ++ route("vpc_endpoint = s3"), "aws_route: for parameter vpc_endpoint: a has the type Gateway, and a route can lead only to one of the type GatewayLoadBalancer" },
        .{ peering ++ attachment ++ route("vpc_peering_connection = peering, transit_gateway = transit"), one_target },
        .{ router ++ firewall ++ route("network_interface = interface, vpc_endpoint = firewall"), one_target },
        .{ peering ++ "aws_route(route_table = routes, destination_cidr_block = '10.0.0.0/24', vpc_peering_connection = peering)", inside },
        .{ attachment ++ "aws_route(route_table = routes, destination_cidr_block = '10.0.0.0/24', transit_gateway = transit)", inside },
    });
}

test {
    _ = @import("vpn_test.zig");
    _ = @import("hosted_zone_test.zig");
    _ = @import("transit_gateway_route_table_test.zig");
}
