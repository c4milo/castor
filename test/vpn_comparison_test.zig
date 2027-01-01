//! Compares declared VPN connections, their gateways and their routes with those of the fake EC2.
const std = @import("std");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const change_xml = support.change_xml;
const expect_missing = support.expect_missing;
const expect_text = support.expect_text;
const make_connection = support.make_connection;
const Test = support.Test;
const testing = std.testing;

/// The positions of the resources in `source`.
const office_index = 1;
const side_index = 2;
const attachment_index = 3;
const link_index = 4;
const link_route_index = 5;
const route_index = 7;
const far_index = 8;
const hub_link_index = 10;

const source = support.vpc_source ++
    \\office = aws.customer_gateway(name = "office", region = region, ip_address = "192.0.2.1", bgp_asn = 65010, device_name = "router")
    \\side = aws.vpn_gateway(name = "web", region = region, amazon_side_asn = 64513)
    \\aws.vpc_gateway_attachment(vpc = web, vpn_gateway = side)
    \\link = aws.vpn_connection(name = "office", customer_gateway = office, vpn_gateway = side, static_routes_only = True, local_ipv4_network_cidr = "192.168.0.0/16")
    \\aws.vpn_connection_route(vpn_connection = link, destination_cidr_block = "192.168.0.0/16")
    \\private = aws.route_table(name = "private", vpc = web)
    \\aws.route(route_table = private, destination_cidr_block = "192.168.0.0/16", vpn_gateway = side)
    \\far = aws.customer_gateway(name = "far", region = region, ip_address = "2001:DB8:0::1", bgp_asn = 4200000000)
    \\hub = aws.transit_gateway(name = "hub", region = region)
    \\aws.vpn_connection(
    \\    name = "far",
    \\    customer_gateway = far,
    \\    transit_gateway = hub,
    \\    outside_ip_address_type = "Ipv6",
    \\    tunnel_inside_ip_version = "ipv6",
    \\    tunnel_bandwidth = "large",
    \\    pre_shared_key_storage = "SecretsManager",
    \\    remote_ipv6_network_cidr = "2001:DB8:0::/32",
    \\    vpn_tunnel_options_specifications = [
    \\        VpnTunnelOptionsSpecification(tunnel_inside_cidr = "169.254.10.0/30", ike_versions = ["ikev2"], phase1_dh_group_numbers = [20, 21], startup_action = "start"),
    \\        VpnTunnelOptionsSpecification(tunnel_inside_cidr = "169.254.10.4/30", tunnel_inside_ipv6_cidr = "fd00:0::/126", replay_window_size = 128, enable_tunnel_lifecycle_control = True),
    \\    ],
    \\)
    \\
;

const office_xml = "<state>available</state><type>ipsec.1</type><ipAddress>{s}</ipAddress><bgpAsn>{d}</bgpAsn><deviceName>{s}</deviceName>";
const far_xml = "<state>available</state><type>ipsec.1</type><ipAddress>2001:db8::1</ipAddress><bgpAsnExtended>4200000000</bgpAsnExtended>";
const side_xml = "<state>available</state><amazonSideAsn>{d}</amazonSideAsn><attachments><item><state>detached</state><vpcId>vpc-old</vpcId></item><item><state>{s}</state><vpcId>{s}</vpcId></item></attachments>";
/// AWS sends the keys of the tunnels too.
const link_xml = "<state>available</state><customerGatewayConfiguration>&lt;pre_shared_key&gt;a1&lt;/pre_shared_key&gt;</customerGatewayConfiguration>" ++
    "<customerGatewayId>{s}</customerGatewayId><vpnGatewayId>{s}</vpnGatewayId><options><staticRoutesOnly>{s}</staticRoutesOnly><localIpv4NetworkCidr>{s}</localIpv4NetworkCidr>" ++
    "<remoteIpv4NetworkCidr>0.0.0.0/0</remoteIpv4NetworkCidr><tunnelOptionSet><item><tunnelInsideCidr>169.254.9.0/30</tunnelInsideCidr><preSharedKey>a1</preSharedKey></item></tunnelOptionSet></options>" ++
    "<routes><item><destinationCidrBlock>192.168.0.0/16</destinationCidrBlock><source>Static</source><state>{s}</state></item></routes>";
const hub_link_xml = "<state>available</state><customerGatewayId>{s}</customerGatewayId><transitGatewayId>{s}</transitGatewayId><preSharedKeyArn>arn:a</preSharedKeyArn>" ++
    "<options><outsideIpAddressType>Ipv6</outsideIpAddressType><tunnelInsideIpVersion>ipv6</tunnelInsideIpVersion><tunnelBandwidth>large</tunnelBandwidth><remoteIpv6NetworkCidr>2001:db8::/32</remoteIpv6NetworkCidr>" ++
    "<tunnelOptionSet>{s}</tunnelOptionSet></options>";
const first_tunnel = "<item><tunnelInsideCidr>169.254.10.0/30</tunnelInsideCidr><phase1DHGroupNumberSet><item><value>21</value></item><item><value>20</value></item></phase1DHGroupNumberSet><ikeVersionSet><item><value>ikev2</value></item></ikeVersionSet><startupAction>start</startupAction></item>";
const second_tunnel = "<item><tunnelInsideCidr>169.254.10.4/30</tunnelInsideCidr><tunnelInsideIpv6Cidr>fd00::/126</tunnelInsideIpv6Cidr><replayWindowSize>128</replayWindowSize><enableTunnelLifecycleControl>true</enableTunnelLifecycleControl></item>";

/// `hub_link_xml` with another element in the place of the transit gateway.
fn replace_gateway(comptime element: []const u8) []const u8 {
    const gateway = "<transitGatewayId>{s}</transitGatewayId>";
    const start = std.mem.indexOf(u8, hub_link_xml, gateway).?;
    return hub_link_xml[0..start] ++ element ++ hub_link_xml[start + gateway.len ..];
}

/// The IDs of what the test made at the fake EC2.
const Ids = struct { vpc: []const u8, office: []const u8, side: []const u8, link: []const u8, far: []const u8, hub: []const u8, hub_link: []const u8 };

/// Makes what `source` declares.
fn make_all(session: *fake.Session) !Ids {
    const vpc = try support.make_vpc(session, "10.0.0.0/16");
    const office = try make_connection(session, .@"customer-gateway", "office", office_xml, .{ "192.0.2.1", 65010, "router" });
    const side = try make_connection(session, .@"vpn-gateway", "web", side_xml, .{ 64513, "attached", vpc });
    const link = try make_connection(session, .@"vpn-connection", "office", link_xml, .{ office, side, "true", "192.168.0.0/16", "available" });
    const table = try support.make_route_table(session, vpc);
    try testing.expect(session.service.routes.add_route(.{ .table = support.place_of(session, table), .destination = .from("192.168.0.0/16"), .target = .{ .gateway = .from(side) } }));
    const far = try make_connection(session, .@"customer-gateway", "far", far_xml, .{});
    const hub = try make_connection(session, .@"transit-gateway", "hub", support.transit_gateway_xml, .{});
    const hub_link = try make_connection(session, .@"vpn-connection", "far", hub_link_xml, .{ far, hub, first_tunnel ++ second_tunnel });
    return .{ .vpc = vpc, .office = office, .side = side, .link = link, .far = far, .hub = hub, .hub_link = hub_link };
}

test "AWS has the declared VPN connections" {
    const self = try Test.start(source);
    defer self.end();
    const ids = try make_all(self.client.virginia);
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
    try testing.expectEqual(0, self.comparison.undeclared.items.len);
    try testing.expectEqualStrings(ids.link, self.states()[link_index].found.id.?);
    // Neither one has an ID.
    for ([_]usize{ attachment_index, link_route_index }) |index| try testing.expectEqual(null, self.states()[index].found.id);
}

test "an account without VPN connections" {
    const self = try Test.start(source);
    defer self.end();
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(.missing, std.meta.activeTag(state));
}

test "gateways with other values" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.office, office_xml, .{ "192.0.2.2", 65000, "firewall" });
    try change_xml(session, ids.side, side_xml, .{ 64512, "attached", ids.vpc });
    // A gateway without a device name.
    try change_xml(session, ids.far, "<state>available</state><ipAddress>2001:db8::2</ipAddress><bgpAsn>65000</bgpAsn>", .{});
    try self.compare();
    const office = self.differences(office_index);
    try testing.expectEqual(3, office.len);
    try expect_text("ip_address", "192.0.2.2", .replacement, office[0]);
    try testing.expectEqualStrings("bgp_asn", office[1].field);
    try testing.expectEqual(65000, office[1].actual.number);
    try expect_text("device_name", "firewall", .replacement, office[2]);
    try testing.expectEqual(1, self.differences(side_index).len);
    try testing.expectEqual(64512, self.differences(side_index)[0].actual.number);
    try expect_text("ip_address", "2001:db8::2", .replacement, self.differences(far_index)[0]);
}

test "the attachment of a virtual private gateway" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.side, side_xml, .{ 64513, "attached", "vpc-by-hand" });
    try self.compare();
    try testing.expectEqual(1, self.differences(attachment_index).len);
    try expect_text("vpc", "vpc-by-hand", .replacement, self.differences(attachment_index)[0]);
}

test "a virtual private gateway that AWS detaches" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.side, side_xml, .{ 64513, "detaching", ids.vpc });
    try self.compare();
    try expect_missing(self, attachment_index);
}

test "a VPC with another virtual private gateway" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.side, side_xml, .{ 64513, "detached", ids.vpc });
    const other = session.service.add(.@"vpn-gateway").?;
    var buffer: [512]u8 = undefined;
    other.xml = .from(try std.fmt.bufPrint(&buffer, side_xml, .{ 64512, "attached", ids.vpc }));
    try self.compare();
    try testing.expectEqual(1, self.differences(attachment_index).len);
    try expect_text("vpn_gateway", other.id.slice(), .replacement, self.differences(attachment_index)[0]);
}

test "a connection with other values" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.link, link_xml, .{ "cgw-by-hand", "vgw-by-hand", "false", "192.168.8.0/24", "deleted" });
    try self.compare();
    const differences = self.differences(link_index);
    try testing.expectEqual(4, differences.len);
    try expect_text("customer_gateway", "cgw-by-hand", .in_place, differences[0]);
    try expect_text("vpn_gateway", "vgw-by-hand", .in_place, differences[1]);
    try testing.expectEqualStrings("static_routes_only", differences[2].field);
    try testing.expectEqual(.replacement, differences[2].change);
    try expect_text("local_ipv4_network_cidr", "192.168.8.0/24", .in_place, differences[3]);
    try expect_missing(self, link_route_index);
}

test "a connection to another type of gateway" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.link, "<state>available</state><customerGatewayId>{s}</customerGatewayId><transitGatewayId>{s}</transitGatewayId><options><staticRoutesOnly>true</staticRoutesOnly><localIpv4NetworkCidr>192.168.0.0/16</localIpv4NetworkCidr></options>", .{ ids.office, ids.hub });
    try change_xml(session, ids.hub_link, comptime replace_gateway("<vpnGatewayId>{s}</vpnGatewayId>"), .{ ids.far, ids.side, first_tunnel ++ second_tunnel });
    try self.compare();
    try testing.expectEqual(1, self.differences(link_index).len);
    try expect_text("vpn_gateway", ids.hub, .in_place, self.differences(link_index)[0]);
    try testing.expectEqual(1, self.differences(hub_link_index).len);
    try expect_text("transit_gateway", ids.side, .in_place, self.differences(hub_link_index)[0]);
}

test "a connection to a gateway that castor cannot declare" {
    const Case = struct { []const u8, []const u8 };
    inline for ([_]Case{
        .{ "vpnConcentratorId", "vcn-1" },
        .{ "coreNetworkArn", "arn:aws:networkmanager::111122223333:core-network/core-network-1" },
    }) |case| {
        const element, const id = case;
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_all(session);
        try change_xml(session, ids.hub_link, comptime replace_gateway("<" ++ element ++ ">{s}</" ++ element ++ ">"), .{ ids.far, id, first_tunnel ++ second_tunnel });
        try self.compare();
        try testing.expectEqual(1, self.differences(hub_link_index).len);
        try expect_text("transit_gateway", id, .in_place, self.differences(hub_link_index)[0]);
    }
}

test "a connection that has only the defaults" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.hub_link, "<state>available</state><customerGatewayId>{s}</customerGatewayId><options><enableAcceleration>true</enableAcceleration><tunnelOptionSet>{s}</tunnelOptionSet></options>", .{ ids.far, first_tunnel ++ second_tunnel });
    try self.compare();
    const differences = self.differences(hub_link_index);
    const fields = [_][]const u8{ "transit_gateway", "enable_acceleration", "outside_ip_address_type", "tunnel_inside_ip_version", "tunnel_bandwidth", "remote_ipv6_network_cidr", "pre_shared_key_storage" };
    try testing.expectEqual(fields.len, differences.len);
    for (fields, differences) |field, difference| try testing.expectEqualStrings(field, difference.field);
    try testing.expectEqual(.none, std.meta.activeTag(differences[0].actual));
    try expect_text("tunnel_bandwidth", "standard", .in_place, differences[4]);
    try expect_text("remote_ipv6_network_cidr", "::/0", .in_place, differences[5]);
    try expect_text("pre_shared_key_storage", "Standard", .in_place, differences[6]);
}

test "a connection without options has the defaults" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.hub_link, "<state>available</state><customerGatewayId>{s}</customerGatewayId><transitGatewayId>{s}</transitGatewayId>", .{ ids.far, ids.hub });
    try self.compare();
    const differences = self.differences(hub_link_index);
    try testing.expectEqual(6, differences.len);
    try expect_text("outside_ip_address_type", "PublicIpv4", .replacement, differences[0]);
    try testing.expectEqualStrings("vpn_tunnel_options_specifications", differences[5].field);
    try testing.expectEqual(.none, std.meta.activeTag(differences[5].actual));
}

test "a connection that AWS removes" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.link, "<state>deleted</state>", .{});
    try self.compare();
    for ([_]usize{ link_index, link_route_index }) |index| try expect_missing(self, index);
}

test "the tunnels of a connection in the other order" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.hub_link, hub_link_xml, .{ ids.far, ids.hub, second_tunnel ++ first_tunnel });
    try self.compare();
    try testing.expectEqual(0, self.differences(hub_link_index).len);
}

test "the tunnels in the other order, and one with another option" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    const changed_tunnel = "<item><tunnelInsideCidr>169.254.10.4/30</tunnelInsideCidr><tunnelInsideIpv6Cidr>fd00::/126</tunnelInsideIpv6Cidr><replayWindowSize>1024</replayWindowSize><enableTunnelLifecycleControl>true</enableTunnelLifecycleControl></item>";
    try change_xml(session, ids.hub_link, hub_link_xml, .{ ids.far, ids.hub, changed_tunnel ++ first_tunnel });
    try self.compare();
    const options = self.differences(hub_link_index)[0].actual.ids;
    try testing.expectEqual(1, options.len);
    try testing.expectEqualStrings("[1].replay_window_size = 1024", options[0]);
}

test "tunnels with other options" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    const weak_tunnel = "<item><tunnelInsideCidr>169.254.10.0/30</tunnelInsideCidr><phase1DHGroupNumberSet><item><value>2</value></item><item><value>20</value></item></phase1DHGroupNumberSet><startupAction>add</startupAction></item>";
    const plain_tunnel = "<item><tunnelInsideCidr>169.254.10.4/30</tunnelInsideCidr><tunnelInsideIpv6Cidr>fd00::4/126</tunnelInsideIpv6Cidr><enableTunnelLifecycleControl>false</enableTunnelLifecycleControl></item>";
    try change_xml(session, ids.hub_link, hub_link_xml, .{ ids.far, ids.hub, weak_tunnel ++ plain_tunnel });
    try self.compare();
    try testing.expectEqual(1, self.differences(hub_link_index).len);
    const difference = self.differences(hub_link_index)[0];
    try testing.expectEqualStrings("vpn_tunnel_options_specifications", difference.field);
    try testing.expectEqual(.in_place, difference.change);
    const options = [_][]const u8{ "[0].ike_versions =", "[0].phase1_dh_group_numbers = 2 20", "[0].startup_action = add", "[1].tunnel_inside_ipv6_cidr = fd00::4/126", "[1].replay_window_size = 1024", "[1].enable_tunnel_lifecycle_control = false" };
    try testing.expectEqual(options.len, difference.actual.ids.len);
    for (options, difference.actual.ids) |option, actual| try testing.expectEqualStrings(option, actual);
}

test "a tunnel option that AWS leaves out has the default" {
    const self = try Test.start(support.vpc_source ++
        \\office = aws.customer_gateway(name = "office", region = region, ip_address = "192.0.2.1")
        \\side = aws.vpn_gateway(name = "web", region = region)
        \\tunnel = VpnTunnelOptionsSpecification(startup_action = "add", dpd_timeout_action = "clear", phase1_lifetime_seconds = 28800, rekey_fuzz_percentage = 99)
        \\aws.vpn_connection(name = "office", customer_gateway = office, vpn_gateway = side, vpn_tunnel_options_specifications = [tunnel])
        \\
    );
    defer self.end();
    const session = self.client.virginia;
    const office = try make_connection(session, .@"customer-gateway", "office", office_xml, .{ "192.0.2.1", 65000, "" });
    const side = try make_connection(session, .@"vpn-gateway", "web", side_xml, .{ 64512, "detached", "vpc-old" });
    _ = try make_connection(session, .@"vpn-connection", "office", "<state>available</state><customerGatewayId>{s}</customerGatewayId><vpnGatewayId>{s}</vpnGatewayId><options><tunnelOptionSet><item/><item/></tunnelOptionSet></options>", .{ office, side });
    try self.compare();
    const options = self.differences(3)[0].actual.ids;
    try testing.expectEqual(1, options.len);
    try testing.expectEqualStrings("[0].rekey_fuzz_percentage = 100", options[0]);
}

test "a route to another virtual private gateway" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    _ = try make_all(session);
    session.service.routes.routes[session.service.routes.routes_len - 1].target = .{ .gateway = .from("vgw-by-hand") };
    try self.compare();
    try expect_text("vpn_gateway", "vgw-by-hand", .in_place, self.differences(route_index)[0]);
}

test "VPN connections that the files do not declare" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    _ = try make_all(self.client.virginia);
    try self.compare();
    const functions = [_][]const u8{ "aws.customer_gateway", "aws.customer_gateway", "aws.vpn_gateway", "aws.transit_gateway", "aws.vpn_connection", "aws.vpn_connection", "aws.route_table" };
    try testing.expectEqual(functions.len, self.comparison.undeclared.items.len);
    for (functions, self.comparison.undeclared.items) |function, undeclared| try testing.expectEqualStrings(function, undeclared.function);
}
