//! Compares declared peering connections, transit gateways, prefix lists, and the routes and rules that use them, with those of
//! the fake EC2.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const change_xml = support.change_xml;
const expect_missing = support.expect_missing;
const expect_text = support.expect_text;
const lasting = support.lasting;
const make_connection = support.make_connection;
const named = support.named;
const place_of = support.place_of;
const Test = support.Test;
const testing = std.testing;

/// The positions of the resources in `source`.
const peering_index = 3;
const gateway_index = 4;
const attachment_index = 5;
const list_index = 6;

const source = support.vpc_source ++
    \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\data = aws_vpc(name = "data", region = region, cidr_block = "10.1.0.0/16")
    \\peering = aws_vpc_peering_connection(name = "web-data", vpc = web, peer_vpc = data)
    \\hub = aws_transit_gateway(name = "hub", region = region, description = "The hub", amazon_side_asn = 4200000000)
    \\aws_transit_gateway_attachment(name = "web", transit_gateway = hub, vpc = web, subnets = [subnet])
    \\offices = aws_prefix_list(name = "offices", region = region, address_family = "IPv4", max_entries = 5, entries = [
    \\    PrefixListEntry(cidr = "192.0.2.0/24", description = "Lisbon"),
    \\    PrefixListEntry(cidr = "198.51.100.0/24"),
    \\])
    \\
;

const peering_xml = "<requesterVpcInfo><vpcId>{s}</vpcId></requesterVpcInfo><accepterVpcInfo><vpcId>{s}</vpcId></accepterVpcInfo><status><code>{s}</code></status>";
const gateway_xml = "<state>{s}</state><description>The hub</description><options><amazonSideAsn>{d}</amazonSideAsn><defaultRouteTableAssociation>enable</defaultRouteTableAssociation><defaultRouteTablePropagation>enable</defaultRouteTablePropagation></options>";
const attachment_xml = "<transitGatewayId>{s}</transitGatewayId><vpcId>{s}</vpcId><state>{s}</state><subnetIds><item>{s}</item></subnetIds>";
const list_xml = "<addressFamily>IPv4</addressFamily><state>{s}</state><prefixListName>offices</prefixListName><maxEntries>5</maxEntries>";

/// The IDs of what the test made at the fake EC2.
const Ids = struct { vpc: []const u8, subnet: []const u8, data: []const u8, peering: []const u8, gateway: []const u8, attachment: []const u8, list: []const u8 };

/// The states that AWS gives for the four types.
const States = struct { peering: []const u8 = "active", gateway: []const u8 = "available", attachment: []const u8 = "available", list: []const u8 = "create-complete" };

/// Makes what `source` declares. The entries of the list are in another order.
fn make_all(session: *fake.Session, states: States) !Ids {
    const vpc = try support.make_vpc(session, "10.0.0.0/16");
    const subnet = try support.make_subnet(session, vpc);
    const data = lasting(session, (try session.call(ec2.CreateVpc{ .cidr_block = "10.1.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &named("data") }} })).vpc.vpc_id);
    const gateway = try make_connection(session, .@"transit-gateway", "hub", gateway_xml, .{ states.gateway, 4200000000 });
    const list = try make_connection(session, .@"prefix-list", "offices", list_xml, .{states.list});
    session.service.list_members.add(place_of(session, list), "<cidr>198.51.100.0/24</cidr>");
    session.service.list_members.add(place_of(session, list), "<cidr>192.0.2.0/24</cidr><description>Lisbon</description>");
    return .{
        .vpc = vpc,
        .subnet = subnet,
        .data = data,
        .peering = try make_connection(session, .@"vpc-peering-connection", "web-data", peering_xml, .{ vpc, data, states.peering }),
        .gateway = gateway,
        .attachment = try make_connection(session, .@"transit-gateway-attachment", "web", attachment_xml, .{ gateway, vpc, states.attachment, subnet }),
        .list = list,
    };
}

fn expect_id(id: []const u8, state: castor.comparison.State) !void {
    try testing.expectEqualStrings(id, state.found.id.?);
}

test "AWS has what the file declares" {
    // The second time, each page has one resource or one entry.
    for ([_]usize{ 1000, 1 }) |page_max| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_all(session, .{});
        // AWS lists its own prefix lists too, and castor did not make them.
        session.service.add(.@"prefix-list").?.xml = .from("<addressFamily>IPv4</addressFamily><state>create-complete</state><prefixListName>com.amazonaws.us-east-1.s3</prefixListName>");
        session.service.page_max = page_max;
        try self.compare();
        for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
        try testing.expectEqual(0, self.comparison.undeclared.items.len);
        try expect_id(ids.peering, self.states()[peering_index]);
        try expect_id(ids.gateway, self.states()[gateway_index]);
        try expect_id(ids.attachment, self.states()[attachment_index]);
        try expect_id(ids.list, self.states()[list_index]);
        // The memory of equal entries is free again.
        try testing.expectEqual(0, self.comparison.prefix_list_entries.items.len);
    }
}

test "an empty account" {
    const self = try Test.start(source);
    defer self.end();
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(.missing, std.meta.activeTag(state));
}

test "connections that the files do not declare" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    _ = try make_all(self.client.virginia, .{});
    try self.compare();
    const functions = [_][]const u8{ "aws_vpc", "aws_subnet", "aws_vpc_peering_connection", "aws_transit_gateway", "aws_transit_gateway_attachment", "aws_prefix_list" };
    try testing.expectEqual(functions.len, self.comparison.undeclared.items.len);
    for (functions, self.comparison.undeclared.items) |function, undeclared| try testing.expectEqualStrings(function, undeclared.function);
}

test "states of connections that failed or that AWS removes" {
    const gone = [_]States{
        .{ .peering = "failed", .gateway = "deleting", .attachment = "failed", .list = "create-failed" },
        .{ .peering = "expired", .gateway = "deleted", .attachment = "rejected", .list = "delete-in-progress" },
        .{ .peering = "rejected", .gateway = "deleted", .attachment = "rejecting", .list = "delete-complete" },
        .{ .peering = "deleting", .gateway = "deleted", .attachment = "failing", .list = "delete-complete" },
        .{ .peering = "deleted", .gateway = "deleted", .attachment = "deleted", .list = "delete-complete" },
    };
    for (gone) |states| {
        const self = try Test.start(source);
        defer self.end();
        _ = try make_all(self.client.virginia, states);
        try self.compare();
        for ([_]usize{ peering_index, gateway_index, attachment_index, list_index }) |index| try expect_missing(self, index);
    }
    const kept = [_]States{
        .{ .peering = "pending-acceptance", .gateway = "pending", .attachment = "pendingAcceptance", .list = "modify-failed" },
        .{ .peering = "provisioning", .gateway = "modifying", .attachment = "modifying", .list = "delete-failed" },
    };
    for (kept) |states| {
        const self = try Test.start(source);
        defer self.end();
        _ = try make_all(self.client.virginia, states);
        try self.compare();
        for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
    }
}

test "a peering connection with other VPCs" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try change_xml(session, ids.peering, peering_xml, .{ ids.data, "vpc-by-hand", "active" });
    try self.compare();
    const differences = self.differences(peering_index);
    try testing.expectEqual(2, differences.len);
    try expect_text("vpc", ids.data, .replacement, differences[0]);
    try expect_text("peer_vpc", "vpc-by-hand", .replacement, differences[1]);
}

test "a transit gateway with other values" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    // AWS can leave out an empty description.
    try change_xml(session, ids.gateway, "<state>available</state><options><amazonSideAsn>{d}</amazonSideAsn><defaultRouteTableAssociation>disable</defaultRouteTableAssociation><defaultRouteTablePropagation>disable</defaultRouteTablePropagation></options>", .{4294967294});
    try self.compare();
    const differences = self.differences(gateway_index);
    try testing.expectEqual(4, differences.len);
    try expect_text("description", "", .in_place, differences[0]);
    try testing.expectEqualStrings("amazon_side_asn", differences[1].field);
    try testing.expectEqual(.replacement, differences[1].change);
    try testing.expectEqual(4294967294, differences[1].actual.number);
    try expect_text("default_route_table_association", "disable", .in_place, differences[2]);
    try expect_text("default_route_table_propagation", "disable", .in_place, differences[3]);
}

test "an attachment of another VPC to another gateway" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try change_xml(session, ids.attachment, attachment_xml, .{ "tgw-by-hand", ids.data, "available", "subnet-by-hand" });
    try self.compare();
    const differences = self.differences(attachment_index);
    try testing.expectEqual(3, differences.len);
    try expect_text("transit_gateway", "tgw-by-hand", .replacement, differences[0]);
    try expect_text("vpc", ids.data, .replacement, differences[1]);
    try testing.expectEqualStrings("subnets", differences[2].field);
    try testing.expectEqual(.in_place, differences[2].change);
    try testing.expectEqualStrings("subnet-by-hand", differences[2].actual.ids[0]);
}

test "a prefix list with other values" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try change_xml(session, ids.list, "<addressFamily>IPv6</addressFamily><state>modify-complete</state><prefixListName>all offices</prefixListName><maxEntries>10</maxEntries>", .{});
    session.service.list_members.len = 1;
    try self.compare();
    const differences = self.differences(list_index);
    try testing.expectEqual(4, differences.len);
    try expect_text("name", "all offices", .in_place, differences[0]);
    try expect_text("address_family", "IPv6", .replacement, differences[1]);
    try testing.expectEqualStrings("max_entries", differences[2].field);
    try testing.expectEqual(10, differences[2].actual.number);
    try testing.expectEqualStrings("entries", differences[3].field);
    try testing.expectEqual(.in_place, differences[3].change);
    try testing.expectEqualStrings("198.51.100.0/24", differences[3].actual.prefix_list_entries[0].cidr);
}

test "entries that differ in the block or in the description" {
    const changes = [_][]const u8{ "<cidr>192.0.2.0/25</cidr><description>Lisbon</description>", "<cidr>192.0.2.0/24</cidr><description>Porto</description>", "<cidr>192.0.2.0/24</cidr>" };
    for (changes) |xml| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        _ = try make_all(session, .{});
        session.service.list_members.items[1].xml = .from(xml);
        try self.compare();
        try testing.expectEqual(1, self.differences(list_index).len);
        try testing.expectEqual(2, self.differences(list_index)[0].actual.prefix_list_entries.len);
    }
}

test "an IPv6 block that AWS writes in another way" {
    const self = try Test.start(support.vpc_source ++
        \\aws_prefix_list(name = "offices", region = region, address_family = "IPv6", max_entries = 1, entries = [PrefixListEntry(cidr = "2001:DB8:0:0::/64")])
    );
    defer self.end();
    const session = self.client.virginia;
    const list = try make_connection(session, .@"prefix-list", "offices", "<addressFamily>IPv6</addressFamily><state>create-complete</state><prefixListName>offices</prefixListName><maxEntries>1</maxEntries>", .{});
    session.service.list_members.add(place_of(session, list), "<cidr>2001:db8::/64</cidr>");
    try self.compare();
    try testing.expectEqual(0, self.differences(1).len);
}

/// The table and its routes, after the resources of `source`.
const route_source = source ++
    \\eni_group = aws_security_group(name = "eni", vpc = web, description = "The firewall", ingress = [], egress = [])
    \\eni = aws_network_interface(name = "firewall", subnet = subnet, security_groups = [eni_group], source_dest_check = False)
    \\inspection = aws_vpc_endpoint(name = "inspection", vpc = web, vpc_endpoint_type = "GatewayLoadBalancer", service_name = "com.amazonaws.vpce.us-east-1.vpce-svc-0123456789abcdef0", subnets = [subnet])
    \\private = aws_route_table(name = "private", vpc = web)
    \\aws_route(route_table = private, destination_cidr_block = "10.1.0.0/16", vpc_peering_connection = peering)
    \\aws_route(route_table = private, destination_cidr_block = "10.2.0.0/16", transit_gateway = hub)
    \\aws_route(route_table = private, destination_cidr_block = "10.3.0.0/16", network_interface = eni)
    \\aws_route(route_table = private, destination_cidr_block = "0.0.0.0/0", vpc_endpoint = inspection)
    \\
;
const first_route_index = 11;

test "routes to each kind of target" {
    for ([_]bool{ true, false }) |is_same| {
        const self = try Test.start(route_source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_all(session, .{});
        const group = try support.make_group(session, ids.vpc, "eni", "The firewall", &named("eni"));
        const eni = lasting(session, (try session.call(ec2.CreateNetworkInterface{ .subnet_id = ids.subnet, .groups = &.{group}, .client_token = "token", .tag_specifications = &.{.{ .resource_type = .@"network-interface", .tags = &named("firewall") }} })).network_interface.network_interface_id);
        const endpoint = try make_connection(session, .@"vpc-endpoint", "inspection", "<vpcEndpointType>GatewayLoadBalancer</vpcEndpointType><vpcId>{s}</vpcId><serviceName>com.amazonaws.vpce.us-east-1.vpce-svc-0123456789abcdef0</serviceName><state>available</state><subnetIdSet><item>{s}</item></subnetIdSet>", .{ ids.vpc, ids.subnet });
        const table_id = try support.make_route_table(session, ids.vpc);
        const Target = fake.Route.Target;
        const targets: [4]Target = if (is_same)
            .{ .{ .vpc_peering_connection = .from(ids.peering) }, .{ .transit_gateway = .from(ids.gateway) }, .{ .network_interface = .from(eni) }, .{ .gateway = .from(endpoint) } }
        else
            .{ .{ .vpc_peering_connection = .from("pcx-by-hand") }, .{ .transit_gateway = .from("tgw-by-hand") }, .{ .network_interface = .from("eni-by-hand") }, .{ .gateway = .from("vpce-by-hand") } };
        for ([_][]const u8{ "10.1.0.0/16", "10.2.0.0/16", "10.3.0.0/16", "0.0.0.0/0" }, targets) |block, target| {
            try testing.expect(session.service.routes.add_route(.{ .table = place_of(session, table_id), .destination = .from(block), .target = target }));
        }
        try self.compare();
        const fields = [_][]const u8{ "vpc_peering_connection", "transit_gateway", "network_interface", "vpc_endpoint" };
        for (fields, [_][]const u8{ "pcx-by-hand", "tgw-by-hand", "eni-by-hand", "vpce-by-hand" }, first_route_index..) |field, id, index| {
            const differences = self.differences(index);
            try testing.expectEqual(@intFromBool(!is_same), differences.len);
            if (!is_same) try expect_text(field, id, .in_place, differences[0]);
        }
    }
}

test "a route whose target is of another kind" {
    const self = try Test.start(source ++
        \\private = aws_route_table(name = "private", vpc = web)
        \\aws_route(route_table = private, destination_cidr_block = "10.1.0.0/16", vpc_peering_connection = peering)
    );
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    const table_id = try support.make_route_table(session, ids.vpc);
    try testing.expect(session.service.routes.add_route(.{ .table = place_of(session, table_id), .destination = .from("10.1.0.0/16"), .target = .{ .transit_gateway = .from(ids.gateway) } }));
    try self.compare();
    const differences = self.differences(8);
    try testing.expectEqual(1, differences.len);
    try testing.expectEqualStrings("vpc_peering_connection", differences[0].field);
    try testing.expectEqual(.none, std.meta.activeTag(differences[0].actual));
}

const rule_source = source ++
    \\aws_security_group(name = "server", vpc = web, description = "The server", ingress = [
    \\    Ingress(ip_protocol = "icmp", from_port = 8, to_port = -1, cidr_ip = "10.0.0.0/8"),
    \\    Ingress(ip_protocol = "icmpv6", from_port = -1, to_port = -1, cidr_ipv6 = "2001:DB8:0::/48"),
    \\    Ingress(from_port = 22, to_port = 22, source_prefix_list = offices),
    \\], egress = [Egress(from_port = 443, to_port = 443, destination_prefix_list_id = "pl-0123456789abcdef0")])
    \\
;
const group_index = 7;

/// Makes the group of `rule_source` with its rules. They are the last ones of the service.
fn make_rules(session: *fake.Session, ids: Ids) !void {
    const id = try support.make_group(session, ids.vpc, "server", "The server", &named("server"));
    session.service.rules.remove_egress(place_of(session, id));
    const rules = [_]fake.SecurityGroupRule{
        .{ .group = 0, .is_egress = false, .protocol = .from("tcp"), .from_port = 22, .to_port = 22, .peer = .{ .prefix_list = .from(ids.list) } },
        .{ .group = 0, .is_egress = false, .protocol = .from("icmpv6"), .from_port = -1, .to_port = -1, .peer = .{ .block_ipv6 = .from("2001:db8::/48") } },
        .{ .group = 0, .is_egress = false, .protocol = .from("icmp"), .from_port = 8, .to_port = -1, .peer = .{ .block = .from("10.0.0.0/8") } },
        .{ .group = 0, .is_egress = true, .protocol = .from("tcp"), .from_port = 443, .to_port = 443, .peer = .{ .prefix_list = .from("pl-0123456789abcdef0") } },
    };
    for (rules) |rule| {
        var own = rule;
        own.group = place_of(session, id);
        try testing.expect(session.service.rules.add(own));
    }
}

test "rules for ICMP, IPv6 and prefix lists" {
    const self = try Test.start(rule_source);
    defer self.end();
    const session = self.client.virginia;
    try make_rules(session, try make_all(session, .{}));
    try self.compare();
    try testing.expectEqual(0, self.differences(group_index).len);
}

test "rules for ICMP, IPv6 and prefix lists that differ" {
    const changes = [_]fake.SecurityGroupRule.Peer{ .{ .prefix_list = .from("pl-by-hand") }, .{ .block_ipv6 = .from("2001:db8::/49") } };
    for (changes, 0..) |peer, place| {
        const self = try Test.start(rule_source);
        defer self.end();
        const session = self.client.virginia;
        try make_rules(session, try make_all(session, .{}));
        session.service.rules.rules[place].peer = peer;
        try self.compare();
        try testing.expectEqual(1, self.differences(group_index).len);
        try testing.expectEqualStrings("ingress", self.differences(group_index)[0].field);
    }
    // Another type or another code of ICMP is another rule.
    for ([_][2]i32{ .{ 0, -1 }, .{ 8, 0 }, .{ -1, -1 } }) |numbers| {
        const self = try Test.start(rule_source);
        defer self.end();
        const session = self.client.virginia;
        try make_rules(session, try make_all(session, .{}));
        session.service.rules.rules[2].from_port = numbers[0];
        session.service.rules.rules[2].to_port = numbers[1];
        try self.compare();
        try testing.expectEqual(1, self.differences(group_index).len);
    }
}

test "a rule for a prefix list that AWS does not have" {
    const self = try Test.start(rule_source);
    defer self.end();
    const session = self.client.virginia;
    try make_rules(session, try make_all(session, .{ .list = "delete-complete" }));
    try self.compare();
    try expect_missing(self, list_index);
    try testing.expectEqualStrings("ingress", self.differences(group_index)[0].field);
}

test "two rules that name one prefix list" {
    const list_id = "pl-00000000000000005";
    const self = try Test.start(source ++
        \\aws_security_group(name = "server", vpc = web, description = "The server", ingress = [
        \\    Ingress(from_port = 22, to_port = 22, source_prefix_list = offices),
        \\    Ingress(from_port = 22, to_port = 22, source_prefix_list_id = "
    ++ list_id ++
        \\"),
        \\], egress = [])
    );
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try testing.expectEqualStrings(list_id, ids.list);
    const id = try support.make_group(session, ids.vpc, "server", "The server", &named("server"));
    const group = place_of(session, id);
    session.service.rules.remove_egress(group);
    // The number of rules is right, but the second one opens the port to everyone.
    for ([_]fake.SecurityGroupRule.Peer{ .{ .prefix_list = .from(list_id) }, .{ .block = .from("0.0.0.0/0") } }) |peer| {
        try testing.expect(session.service.rules.add(.{ .group = group, .is_egress = false, .protocol = .from("tcp"), .from_port = 22, .to_port = 22, .peer = peer }));
    }
    try self.compare();
    try testing.expectEqualStrings("ingress", self.differences(group_index)[0].field);
}
