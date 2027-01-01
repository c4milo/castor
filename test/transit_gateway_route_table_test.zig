//! Mistakes with the route tables of transit gateways, and with what uses them.
const std = @import("std");
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

/// Two transit gateways. `hub` has a table, an attachment of a VPC and a VPN connection.
const names =
    \\hub = aws_transit_gateway(name = "hub", region = virginia, default_route_table_association = "disable", default_route_table_propagation = "disable")
    \\plain = aws_transit_gateway(name = "plain", region = virginia)
    \\offices = aws_transit_gateway_route_table(name = "offices", transit_gateway = hub)
    \\networks = aws_transit_gateway_route_table(name = "networks", transit_gateway = hub)
    \\plain_table = aws_transit_gateway_route_table(name = "plain", transit_gateway = plain)
    \\web = aws_transit_gateway_attachment(name = "web", transit_gateway = hub, vpc = vpc, subnets = [subnet])
    \\plain_web = aws_transit_gateway_attachment(name = "plain", transit_gateway = plain, vpc = vpc, subnets = [subnet])
    \\office = aws_customer_gateway(name = "office", region = virginia, ip_address = "192.0.2.1")
    \\link = aws_vpn_connection(name = "office", customer_gateway = office, transit_gateway = hub)
    \\side_link = aws_vpn_connection(name = "side", customer_gateway = office, vpn_gateway = aws_vpn_gateway(name = "side", region = virginia))
    \\
;

inline fn association(comptime arguments: []const u8) []const u8 {
    return "aws_transit_gateway_route_table_association(transit_gateway_route_table = " ++ arguments ++ ")\n";
}

inline fn propagation(comptime arguments: []const u8) []const u8 {
    return "aws_transit_gateway_route_table_propagation(transit_gateway_route_table = " ++ arguments ++ ")\n";
}

inline fn route(comptime block: []const u8, comptime arguments: []const u8) []const u8 {
    return "aws_transit_gateway_route(transit_gateway_route_table = offices, destination_cidr_block = '" ++ block ++ "'" ++ arguments ++ ")\n";
}

const other_gateway = " is not an attachment of hub, the transit gateway of the route table offices";

test "transit gateway route tables" {
    try expect_failures(&.{
        .{ "aws_transit_gateway(name = 'a', region = virginia, default_route_table_association = 'off')", "\"off\" is not a DefaultRouteTableValue, want \"enable\" or \"disable\"" },
        .{ names ++ "aws_transit_gateway_route_table(name = '', transit_gateway = hub)", "aws_transit_gateway_route_table: for parameter name: the text is empty" },
        .{ names ++ "aws_transit_gateway_route_table(name = 'offices', transit_gateway = plain)", "aws_transit_gateway_route_table: a.star:24:42 already declares one with the same name" },
    });
}

test "associations and propagations" {
    try expect_failures(&.{
        .{ names ++ association("offices"), "aws_transit_gateway_route_table_association: the association needs exactly one of transit_gateway_attachment and vpn_connection" },
        .{ names ++ association("offices, transit_gateway_attachment = web, vpn_connection = link"), "aws_transit_gateway_route_table_association: the association needs exactly one of transit_gateway_attachment and vpn_connection" },
        .{ names ++ association("offices, transit_gateway_attachment = plain_web"), "aws_transit_gateway_route_table_association: for parameter transit_gateway_attachment: plain" ++ other_gateway },
        .{ names ++ association("offices, vpn_connection = side_link"), "aws_transit_gateway_route_table_association: for parameter vpn_connection: side" ++ other_gateway },
        .{ names ++ association("plain_table, transit_gateway_attachment = plain_web"), "aws_transit_gateway_route_table_association: for parameter transit_gateway_route_table: the transit gateway plain needs default_route_table_association = \"disable\", because AWS puts each attachment in its default route table without it" },
        .{ names ++ association("offices, transit_gateway_attachment = web") ++ association("networks, transit_gateway_attachment = web"), "aws_transit_gateway_route_table_association: a.star:32:44 already declares one with the same transit_gateway_attachment" },
        .{ names ++ association("offices, vpn_connection = link") ++ association("networks, vpn_connection = link"), "aws_transit_gateway_route_table_association: a.star:32:44 already declares one with the same vpn_connection" },
        .{ names ++ propagation("offices"), "aws_transit_gateway_route_table_propagation: the propagation needs exactly one of transit_gateway_attachment and vpn_connection" },
        .{ names ++ propagation("offices, transit_gateway_attachment = web, vpn_connection = link"), "aws_transit_gateway_route_table_propagation: the propagation needs exactly one of transit_gateway_attachment and vpn_connection" },
        .{ names ++ propagation("offices, transit_gateway_attachment = plain_web"), "aws_transit_gateway_route_table_propagation: for parameter transit_gateway_attachment: plain" ++ other_gateway },
        .{ names ++ propagation("offices, vpn_connection = side_link"), "aws_transit_gateway_route_table_propagation: for parameter vpn_connection: side" ++ other_gateway },
        .{ names ++ propagation("offices, transit_gateway_attachment = web") ** 2, "aws_transit_gateway_route_table_propagation: a.star:32:44 already declares one with the same transit_gateway_route_table and transit_gateway_attachment" },
    });
    try expect_success(names ++ association("offices, transit_gateway_attachment = web") ++ association("offices, vpn_connection = link"));
    // An attachment can add its routes to several tables, also when the gateway has a default one.
    try expect_success(names ++ propagation("offices, vpn_connection = link") ++ propagation("networks, vpn_connection = link") ++ propagation("plain_table, transit_gateway_attachment = plain_web"));
}

test "static routes of transit gateways" {
    const one_target = "aws_transit_gateway_route: the route needs exactly one of transit_gateway_attachment, vpn_connection and blackhole = True";
    const destination = "aws_transit_gateway_route: for parameter destination_cidr_block: ";
    try expect_failures(&.{
        .{ names ++ route("10.0.0.0/8", ""), one_target },
        .{ names ++ route("10.0.0.0/8", ", transit_gateway_attachment = web, vpn_connection = link"), one_target },
        .{ names ++ route("10.0.0.0/8", ", transit_gateway_attachment = web, blackhole = True"), one_target },
        .{ names ++ route("10.0.0.0/8", ", transit_gateway_attachment = plain_web"), "aws_transit_gateway_route: for parameter transit_gateway_attachment: plain" ++ other_gateway },
        .{ names ++ route("10.0.0.0/8", ", vpn_connection = side_link"), "aws_transit_gateway_route: for parameter vpn_connection: side" ++ other_gateway },
        .{ names ++ route("office", ", blackhole = True"), destination ++ "\"office\" is not an IPv4 CIDR block such as 10.0.0.0/16" },
        .{ names ++ route("10.0.0.1/8", ", blackhole = True"), destination ++ "10.0.0.1/8 does not start at the first address of its block" },
        .{ names ++ route("2001:db8::/129", ", blackhole = True"), destination ++ "\"2001:db8::/129\" is not an IPv6 CIDR block such as 2001:db8::/32" },
        .{ names ++ route("2001:db8::1/32", ", blackhole = True"), destination ++ "2001:db8::1/32 does not start at the first address of its block" },
        .{ names ++ route("10.0.0.0/8", ", blackhole = True") ++ route("10.0.0.0/8", ", vpn_connection = link"), "aws_transit_gateway_route: a.star:32:26 already declares one with the same transit_gateway_route_table and destination_cidr_block" },
        .{ names ++ route("2001:db8::/32", ", blackhole = True") ++ route("2001:DB8:0::/32", ", vpn_connection = link"), destination ++ "2001:DB8:0::/32 is the same block as 2001:db8::/32, for which the table has a route already" },
    });
    try expect_success(names ++ route("0.0.0.0/0", ", vpn_connection = link") ++ route("::/0", ", transit_gateway_attachment = web") ++ route("10.0.0.0/8", ", blackhole = True") ++
        "aws_transit_gateway_route(transit_gateway_route_table = networks, destination_cidr_block = '10.0.0.0/8', transit_gateway_attachment = web)");
}
