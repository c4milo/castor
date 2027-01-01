//! Compares the other blocks of a VPC, the IPv6 blocks of subnets, the egress-only internet gateways and the routes to IPv6
//! blocks and prefix lists with those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const expect_missing = support.expect_missing;
const expect_text = support.expect_text;
const place_of = support.place_of;
const Test = support.Test;
const testing = std.testing;

/// The positions of the resources in `source`.
const ipv4_index = 1;
const ipv6_index = 2;
const subnet_index = 3;
const gateway_index = 4;
const list_index = 5;
const ipv6_route_index = 7;
const list_route_index = 8;
const other_list_route_index = 9;

const source = support.vpc_source ++
    \\aws.vpc_cidr_block(vpc = web, cidr_block = "10.8.0.0/16")
    \\aws.vpc_cidr_block(vpc = web, amazon_provided_ipv6_cidr_block = True)
    \\aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a", ipv6_cidr_block_index = 10, assign_ipv6_address_on_creation = True)
    \\outbound = aws.egress_only_internet_gateway(name = "web", vpc = web)
    \\offices = aws.prefix_list(name = "offices", region = region, address_family = "IPv6", max_entries = 1, entries = [])
    \\private = aws.route_table(name = "private", vpc = web)
    \\aws.route(route_table = private, destination_ipv6_cidr_block = "2001:DB8:0::/32", egress_only_internet_gateway = outbound)
    \\aws.route(route_table = private, destination_prefix_list = offices, egress_only_internet_gateway = outbound)
    \\aws.route(route_table = private, destination_prefix_list_id = "pl-0123456789abcdef0", egress_only_internet_gateway = outbound)
    \\
;

const ipv4_item = "<item><associationId>{s}</associationId><cidrBlock>{s}</cidrBlock><cidrBlockState><state>{s}</state></cidrBlockState></item>";
const ipv6_item = "<item><associationId>{s}</associationId><ipv6CidrBlock>{s}</ipv6CidrBlock><ipv6CidrBlockState><state>{s}</state></ipv6CidrBlockState><ipv6Pool>{s}</ipv6Pool></item>";
const attached = "<attachmentSet><item><state>attached</state><vpcId>{s}</vpcId></item></attachmentSet>";
const list_xml = "<addressFamily>IPv6</addressFamily><state>create-complete</state><prefixListName>offices</prefixListName><maxEntries>1</maxEntries>";

/// The IDs of what the test made at the fake EC2.
const Ids = struct { vpc: []const u8, subnet: []const u8, gateway: []const u8, list: []const u8, table: usize };

const Blocks = struct { state: []const u8 = "associated", pool: []const u8 = "Amazon", subnet_block: []const u8 = "2001:db8:1234:1a0a::/64" };

/// Makes what `source` declares, but no route.
fn make_all(session: *fake.Session, blocks: Blocks) !Ids {
    var buffer: [512]u8 = undefined;
    const vpc = try support.make_vpc(session, "10.0.0.0/16");
    const vpc_resource = session.service.find(vpc).?;
    vpc_resource.ipv4_associations = .from(try std.fmt.bufPrint(&buffer, ipv4_item, .{ "vpc-cidr-assoc-2", "10.8.0.0/16", blocks.state }));
    vpc_resource.ipv6_associations = .from(try std.fmt.bufPrint(&buffer, ipv6_item, .{ "vpc-cidr-assoc-3", "2001:db8:1234:1a00::/56", blocks.state, blocks.pool }));
    const subnet = try support.make_subnet(session, vpc);
    const subnet_resource = session.service.find(subnet).?;
    subnet_resource.ipv6_associations = .from(try std.fmt.bufPrint(&buffer, ipv6_item, .{ "subnet-cidr-assoc-1", blocks.subnet_block, blocks.state, "Amazon" }));
    subnet_resource.assign_ipv6_address_on_creation = true;
    const table = try support.make_route_table(session, vpc);
    return .{
        .vpc = vpc,
        .subnet = subnet,
        .gateway = try support.make_connection(session, .@"egress-only-internet-gateway", "web", attached, .{vpc}),
        .list = try support.make_connection(session, .@"prefix-list", "offices", list_xml, .{}),
        .table = place_of(session, table),
    };
}

fn add_route(session: *fake.Session, table: usize, element: []const u8, destination: []const u8, gateway: []const u8) !void {
    try testing.expect(session.service.routes.add_route(.{ .table = table, .destination = .from(destination), .destination_element = element, .target = .{ .egress_only_internet_gateway = .from(gateway) } }));
}

test "AWS has what the file declares" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try add_route(session, ids.table, "destinationIpv6CidrBlock", "2001:db8::/32", ids.gateway);
    try add_route(session, ids.table, "destinationPrefixListId", ids.list, ids.gateway);
    try add_route(session, ids.table, "destinationPrefixListId", "pl-0123456789abcdef0", ids.gateway);
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
    try testing.expectEqual(0, self.comparison.undeclared.items.len);
    try testing.expectEqualStrings("vpc-cidr-assoc-2", self.states()[ipv4_index].found.id.?);
    try testing.expectEqualStrings("vpc-cidr-assoc-3", self.states()[ipv6_index].found.id.?);
    try testing.expectEqualStrings(ids.gateway, self.states()[gateway_index].found.id.?);
}

test "an empty account" {
    const self = try Test.start(source);
    defer self.end();
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(.missing, std.meta.activeTag(state));
}

test "routes to other destinations" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try add_route(session, ids.table, "destinationIpv6CidrBlock", "::/0", ids.gateway);
    try add_route(session, ids.table, "destinationPrefixListId", "pl-1", ids.gateway);
    try self.compare();
    for ([_]usize{ ipv6_route_index, list_route_index, other_list_route_index }) |index| try expect_missing(self, index);
}

test "a route to a list that AWS does not have" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try add_route(session, ids.table, "destinationPrefixListId", ids.list, ids.gateway);
    try support.change_xml(session, ids.list, "<state>delete-complete</state>", .{});
    try self.compare();
    try expect_missing(self, list_index);
    try expect_missing(self, list_route_index);
}

test "a route to another gateway" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try add_route(session, ids.table, "destinationIpv6CidrBlock", "2001:db8::/32", "eigw-1");
    try self.compare();
    try testing.expectEqual(1, self.differences(ipv6_route_index).len);
    try expect_text("egress_only_internet_gateway", "eigw-1", .in_place, self.differences(ipv6_route_index)[0]);
}

test "blocks that AWS adds or removes" {
    for ([_]struct { []const u8, bool }{ .{ "associating", true }, .{ "disassociating", false }, .{ "disassociated", false }, .{ "failing", false }, .{ "failed", false } }) |case| {
        const self = try Test.start(source);
        defer self.end();
        _ = try make_all(self.client.virginia, .{ .state = case[0] });
        try self.compare();
        for ([_]usize{ ipv4_index, ipv6_index }) |index| try testing.expectEqual(case[1], self.states()[index] == .found);
        const differences = self.differences(subnet_index);
        if (case[1]) {
            try testing.expectEqual(0, differences.len);
        } else {
            try testing.expectEqual(1, differences.len);
            try testing.expectEqualStrings("ipv6_cidr_block_index", differences[0].field);
            try testing.expectEqual(.none, std.meta.activeTag(differences[0].actual));
        }
    }
}

test "an IPv6 block from a pool of the account" {
    const self = try Test.start(source);
    defer self.end();
    _ = try make_all(self.client.virginia, .{ .pool = "ipv6pool-ec2-0123456789abcdef0" });
    try self.compare();
    try expect_missing(self, ipv6_index);
}

test "a subnet with another IPv6 block" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{ .subnet_block = "2001:db8:1234:1aff::/64" });
    session.service.find(ids.subnet).?.assign_ipv6_address_on_creation = false;
    try self.compare();
    const differences = self.differences(subnet_index);
    try testing.expectEqual(2, differences.len);
    try testing.expectEqualStrings("ipv6_cidr_block_index", differences[0].field);
    try testing.expectEqual(255, differences[0].actual.number);
    try testing.expectEqualStrings("assign_ipv6_address_on_creation", differences[1].field);
    try testing.expectEqual(false, differences[1].actual.boolean);
}

test "a subnet with an IPv6 block of another size" {
    const self = try Test.start(source);
    defer self.end();
    _ = try make_all(self.client.virginia, .{ .subnet_block = "2001:db8:1234:1a00::/60" });
    try self.compare();
    try testing.expectEqual(1, self.differences(subnet_index).len);
    try expect_text("ipv6_cidr_block_index", "2001:db8:1234:1a00::/60", .in_place, self.differences(subnet_index)[0]);
}

test "a subnet whose IPv6 block no file declares" {
    const self = try Test.start(support.vpc_source ++ "aws.subnet(name = \"web-a\", vpc = web, cidr_block = \"10.0.0.0/24\", availability_zone = \"us-east-1a\")");
    defer self.end();
    const ids = try make_all(self.client.virginia, .{});
    self.client.virginia.service.find(ids.subnet).?.assign_ipv6_address_on_creation = false;
    try self.compare();
    try testing.expectEqual(1, self.differences(1).len);
    try testing.expectEqual(10, self.differences(1)[0].actual.number);
}

test "an egress-only internet gateway of another VPC, or of none" {
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "<attachmentSet><item><state>attached</state><vpcId>vpc-1</vpcId></item></attachmentSet>", "vpc-1" },
        .{ "<attachmentSet><item><state>detached</state><vpcId>vpc-1</vpcId></item></attachmentSet>", null },
        .{ "<attachmentSet/>", null },
    }) |case| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_all(session, .{});
        session.service.find(ids.gateway).?.xml = .from(case[0]);
        try self.compare();
        const differences = self.differences(gateway_index);
        try testing.expectEqual(1, differences.len);
        if (case[1]) |vpc| try expect_text("vpc", vpc, .replacement, differences[0]) else try testing.expectEqual(.none, std.meta.activeTag(differences[0].actual));
    }
}
