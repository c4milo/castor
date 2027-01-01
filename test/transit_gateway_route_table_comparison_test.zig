//! Compares declared route tables of a transit gateway, and what uses them, with those of the fake EC2.
const std = @import("std");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const change_xml = support.change_xml;
const expect_missing = support.expect_missing;
const expect_text = support.expect_text;
const make_connection = support.make_connection;
const place_of = support.place_of;
const Test = support.Test;
const testing = std.testing;

/// The positions of the resources in `source`.
const table_index = 6;
const web_association_index = 7;
const link_association_index = 8;
const web_propagation_index = 9;
const link_propagation_index = 10;
const web_route_index = 11;
const link_route_index = 12;
const blackhole_index = 13;

const source = support.vpc_source ++
    \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\hub = aws.transit_gateway(name = "hub", region = region, default_route_table_association = "disable", default_route_table_propagation = "disable")
    \\attachment = aws.transit_gateway_attachment(name = "web", transit_gateway = hub, vpc = web, subnets = [subnet])
    \\office = aws.customer_gateway(name = "office", region = region, ip_address = "192.0.2.1")
    \\link = aws.vpn_connection(name = "office", customer_gateway = office, transit_gateway = hub)
    \\table = aws.transit_gateway_route_table(name = "main", transit_gateway = hub)
    \\aws.transit_gateway_route_table_association(transit_gateway_route_table = table, transit_gateway_attachment = attachment)
    \\aws.transit_gateway_route_table_association(transit_gateway_route_table = table, vpn_connection = link)
    \\aws.transit_gateway_route_table_propagation(transit_gateway_route_table = table, transit_gateway_attachment = attachment)
    \\aws.transit_gateway_route_table_propagation(transit_gateway_route_table = table, vpn_connection = link)
    \\aws.transit_gateway_route(transit_gateway_route_table = table, destination_cidr_block = "10.8.0.0/16", transit_gateway_attachment = attachment)
    \\aws.transit_gateway_route(transit_gateway_route_table = table, destination_cidr_block = "0.0.0.0/0", vpn_connection = link)
    \\aws.transit_gateway_route(transit_gateway_route_table = table, destination_cidr_block = "2001:DB8:0::/32", blackhole = True)
    \\
;

const gateway_xml = "<state>available</state><options><amazonSideAsn>64512</amazonSideAsn><defaultRouteTableAssociation>disable</defaultRouteTableAssociation><defaultRouteTablePropagation>disable</defaultRouteTablePropagation></options>";
const attachment_xml = "<transitGatewayId>{s}</transitGatewayId><vpcId>{s}</vpcId><resourceId>{s}</resourceId><state>available</state><subnetIds><item>{s}</item></subnetIds>" ++ association_xml;
const association_xml = "<association><transitGatewayRouteTableId>{s}</transitGatewayRouteTableId><state>{s}</state></association>";
const link_xml = "<state>available</state><customerGatewayId>{s}</customerGatewayId><transitGatewayId>{s}</transitGatewayId><options><staticRoutesOnly>false</staticRoutesOnly></options>";
const link_attachment_xml = "<transitGatewayId>{s}</transitGatewayId><resourceId>{s}</resourceId><state>available</state>" ++ association_xml;
const propagation_xml = "<transitGatewayAttachmentId>{s}</transitGatewayAttachmentId><resourceId>{s}</resourceId><state>{s}</state>";
const route_xml = "<destinationCidrBlock>{s}</destinationCidrBlock><transitGatewayAttachments><item><transitGatewayAttachmentId>{s}</transitGatewayAttachmentId><resourceId>{s}</resourceId></item></transitGatewayAttachments><type>{s}</type><state>{s}</state>";
const blackhole_xml = "<destinationCidrBlock>2001:db8::/32</destinationCidrBlock><type>static</type><state>blackhole</state>";

const Ids = struct { hub: []const u8, vpc: []const u8, subnet: []const u8, attachment: []const u8, link: []const u8, link_attachment: []const u8, table: []const u8 };

/// The indexes of the members of the table in `list_members`.
const web_propagation = 0;
const link_propagation = 1;
const web_route = 2;
const link_route = 3;
const blackhole = 4;

fn make_all(session: *fake.Session) !Ids {
    const vpc = try support.make_vpc(session, "10.0.0.0/16");
    const subnet = try support.make_subnet(session, vpc);
    const hub = try make_connection(session, .@"transit-gateway", "hub", gateway_xml, .{});
    const table = try make_connection(session, .@"transit-gateway-route-table", "main", "<transitGatewayId>{s}</transitGatewayId><state>available</state>", .{hub});
    const attachment = try make_connection(session, .@"transit-gateway-attachment", "web", attachment_xml, .{ hub, vpc, vpc, subnet, table, "associated" });
    const office = try make_connection(session, .@"customer-gateway", "office", "<state>available</state><ipAddress>192.0.2.1</ipAddress><bgpAsn>65000</bgpAsn>", .{});
    const link = try make_connection(session, .@"vpn-connection", "office", link_xml, .{ office, hub });
    // AWS makes this attachment, so it has no tags of castor.
    const link_attachment = session.service.add(.@"transit-gateway-attachment").?;
    try change_xml(session, link_attachment.id.slice(), link_attachment_xml, .{ hub, link, table, "associating" });
    const ids: Ids = .{ .hub = hub, .vpc = vpc, .subnet = subnet, .attachment = attachment, .link = link, .link_attachment = link_attachment.id.slice(), .table = table };
    try add_member(session, table, propagation_xml, .{ attachment, vpc, "enabled" });
    try add_member(session, table, propagation_xml, .{ ids.link_attachment, link, "enabling" });
    try add_member(session, table, route_xml, .{ "10.8.0.0/16", attachment, vpc, "static", "active" });
    try add_member(session, table, route_xml, .{ "0.0.0.0/0", ids.link_attachment, link, "static", "active" });
    try add_member(session, table, blackhole_xml, .{});
    return ids;
}

fn add_member(session: *fake.Session, table: []const u8, comptime format: []const u8, arguments: anytype) !void {
    var buffer: [1024]u8 = undefined;
    session.service.list_members.add(place_of(session, table), try std.fmt.bufPrint(&buffer, format, arguments));
}

fn change_member(session: *fake.Session, member: usize, comptime format: []const u8, arguments: anytype) !void {
    var buffer: [1024]u8 = undefined;
    session.service.list_members.items[member].xml = .from(try std.fmt.bufPrint(&buffer, format, arguments));
}

test "AWS has the declared route tables" {
    // The second time, each page has one item.
    for ([_]usize{ 1000, 1 }, [_]usize{ 1, 3 }) |page_max, pages| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_all(session);
        session.service.page_max = page_max;
        try self.compare();
        // One list has both propagations of the table.
        try testing.expectEqual(pages, self.count_requests("GetTransitGatewayRouteTablePropagations"));
        for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
        try testing.expectEqual(0, self.comparison.undeclared.items.len);
        try testing.expectEqualStrings(ids.table, self.states()[table_index].found.id.?);
        for (web_association_index..blackhole_index + 1) |index| try testing.expectEqual(null, self.states()[index].found.id);
    }
}

test "an account without route tables of transit gateways" {
    const self = try Test.start(source);
    defer self.end();
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(.missing, std.meta.activeTag(state));
}

test "a route table of another transit gateway" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.table, "<transitGatewayId>tgw-by-hand</transitGatewayId><state>available</state>", .{});
    try self.compare();
    try testing.expectEqual(1, self.differences(table_index).len);
    try expect_text("transit_gateway", "tgw-by-hand", .replacement, self.differences(table_index)[0]);
}

test "a route table that AWS deletes" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.table, "<transitGatewayId>{s}</transitGatewayId><state>deleting</state>", .{ids.hub});
    try self.compare();
    for ([_]usize{ table_index, web_propagation_index, link_propagation_index, web_route_index, link_route_index, blackhole_index }) |index| try expect_missing(self, index);
}

test "associations with another table, or with none" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.attachment, attachment_xml, .{ ids.hub, ids.vpc, ids.vpc, ids.subnet, "tgw-rtb-by-hand", "associated" });
    try change_xml(session, ids.link_attachment, link_attachment_xml, .{ ids.hub, ids.link, ids.table, "disassociating" });
    try self.compare();
    try testing.expectEqual(1, self.differences(web_association_index).len);
    try expect_text("transit_gateway_route_table", "tgw-rtb-by-hand", .replacement, self.differences(web_association_index)[0]);
    try expect_missing(self, link_association_index);
}

test "an attachment without an association" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_xml(session, ids.link_attachment, "<transitGatewayId>{s}</transitGatewayId><resourceId>{s}</resourceId><state>available</state>", .{ ids.hub, ids.link });
    try self.compare();
    try expect_missing(self, link_association_index);
}

test "propagations of other attachments, and one that AWS disables" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_member(session, web_propagation, propagation_xml, .{ "tgw-attach-by-hand", "vpc-by-hand", "enabled" });
    try change_member(session, link_propagation, propagation_xml, .{ ids.link_attachment, ids.link, "disabling" });
    try self.compare();
    for ([_]usize{ web_propagation_index, link_propagation_index }) |index| try expect_missing(self, index);
}

test "routes to other attachments" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_member(session, web_route, route_xml, .{ "10.8.0.0/16", ids.link_attachment, ids.link, "static", "active" });
    try change_member(session, link_route, "<destinationCidrBlock>0.0.0.0/0</destinationCidrBlock><type>static</type><state>blackhole</state>", .{});
    // The attachment of this route is gone, so AWS gives it the state of a blackhole route.
    try change_member(session, blackhole, route_xml, .{ "2001:db8::/32", ids.attachment, ids.vpc, "static", "blackhole" });
    try self.compare();
    try testing.expectEqual(1, self.differences(web_route_index).len);
    try expect_text("transit_gateway_attachment", ids.link_attachment, .in_place, self.differences(web_route_index)[0]);
    const link_differences = self.differences(link_route_index);
    try testing.expectEqual(2, link_differences.len);
    try testing.expectEqualStrings("blackhole", link_differences[0].field);
    try testing.expect(link_differences[0].actual.boolean);
    try testing.expectEqualStrings("vpn_connection", link_differences[1].field);
    try testing.expectEqual(.none, std.meta.activeTag(link_differences[1].actual));
    try testing.expectEqual(1, self.differences(blackhole_index).len);
    try testing.expect(!self.differences(blackhole_index)[0].actual.boolean);
}

test "a route to a VPC in place of a VPN connection" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_member(session, link_route, route_xml, .{ "0.0.0.0/0", ids.attachment, ids.vpc, "static", "active" });
    try self.compare();
    try testing.expectEqual(1, self.differences(link_route_index).len);
    try expect_text("vpn_connection", ids.vpc, .in_place, self.differences(link_route_index)[0]);
}

test "routes that AWS deletes, and a propagated one" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try change_member(session, web_route, route_xml, .{ "10.8.0.0/16", ids.attachment, ids.vpc, "static", "deleting" });
    try change_member(session, link_route, route_xml, .{ "0.0.0.0/0", ids.link_attachment, ids.link, "propagated", "active" });
    try self.compare();
    for ([_]usize{ web_route_index, link_route_index }) |index| try expect_missing(self, index);
}

test "a route table that no file declares" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session);
    try self.compare();
    for (self.comparison.undeclared.items) |undeclared| {
        if (std.mem.eql(u8, undeclared.id, ids.table)) return testing.expectEqualStrings("aws.transit_gateway_route_table", undeclared.function);
    }
    return error.TestExpectedUndeclared;
}
