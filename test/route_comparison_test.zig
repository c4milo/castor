//! Compares declared route tables, NAT gateways, routes and associations with those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const expect_missing = support.expect_missing;
const expect_text = support.expect_text;
const lasting = support.lasting;
const named = support.named;
const Test = support.Test;
const testing = std.testing;

/// The positions of the resources in `source`.
const table_index = 4;
const route_index = 5;
const association_index = 6;

const source = support.vpc_source ++
    \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\gateway = aws_internet_gateway(name = "web", region = region)
    \\aws_vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
    \\public = aws_route_table(name = "public", vpc = web)
    \\aws_route(route_table = public, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
    \\aws_subnet_route_table_association(subnet = subnet, route_table = public)
    \\
;

/// The IDs of what the test made at the fake EC2.
const Ids = struct { vpc: []const u8, subnet: []const u8, gateway: []const u8, table: []const u8 };

/// Makes what `source` declares, but no route and no association.
fn make_table(session: *fake.Session) !Ids {
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const subnet_id = try support.make_subnet(session, vpc_id);
    const gateway_id = try support.make_gateway(session, &named("web"));
    try session.call(ec2.AttachInternetGateway{ .vpc_id = vpc_id, .internet_gateway_id = gateway_id });
    return .{ .vpc = vpc_id, .subnet = subnet_id, .gateway = gateway_id, .table = try make_route_table(session, vpc_id, &named("public")) };
}

fn make_route_table(session: *fake.Session, vpc_id: []const u8, tags: []const ec2.Tag) ![]const u8 {
    const output = try session.call(ec2.CreateRouteTable{ .vpc_id = vpc_id, .client_token = "token", .tag_specifications = &.{.{ .resource_type = .@"route-table", .tags = tags }} });
    return lasting(session, output.route_table.route_table_id);
}

fn make_route(session: *fake.Session, table_id: []const u8, block: []const u8, gateway_id: []const u8) !void {
    _ = try session.call(ec2.CreateRoute{ .route_table_id = table_id, .destination_cidr_block = block, .target = .{ .gateway_id = gateway_id } });
}

/// Adds a route to 0.0.0.0/0 whose target `make_route` cannot make.
fn add_route(session: *fake.Session, table_id: []const u8, target: fake.Route.Target) !void {
    try testing.expect(session.service.routes.add_route(.{ .table = support.place_of(session, table_id), .destination = .from("0.0.0.0/0"), .target = target }));
}

test "AWS has what the file declares" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_table(session);
    try make_route(session, ids.table, "0.0.0.0/0", ids.gateway);
    _ = try session.call(ec2.AssociateRouteTable{ .subnet_id = ids.subnet, .route_table_id = ids.table });
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
    try testing.expectEqualStrings(ids.table, self.states()[table_index].found.id.?);
    try testing.expectEqual(null, self.states()[route_index].found.id);
    try testing.expectEqualStrings("rtbassoc-00000000000000001", self.states()[association_index].found.id.?);
}

test "an empty account" {
    const self = try Test.start(source);
    defer self.end();
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(.missing, std.meta.activeTag(state));
}

test "a route table without its route and its association" {
    const self = try Test.start(source ++ "aws_route_table(name = \"private\", vpc = web)");
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_table(session);
    try make_route(session, ids.table, "10.8.0.0/16", ids.gateway);
    // The route of another table does not count.
    const other_table = try make_route_table(session, ids.vpc, &named("private"));
    try make_route(session, other_table, "0.0.0.0/0", ids.gateway);
    try self.compare();
    try testing.expectEqual(0, self.differences(table_index).len);
    try expect_missing(self, route_index);
    try expect_missing(self, association_index);
}

test "a route table of another VPC" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    _ = try support.make_vpc(session, "10.0.0.0/16");
    const other_vpc = lasting(session, (try session.call(ec2.CreateVpc{ .cidr_block = "10.9.0.0/16" })).vpc.vpc_id);
    _ = try make_route_table(session, other_vpc, &named("public"));
    try self.compare();
    try testing.expectEqual(1, self.differences(table_index).len);
    try expect_text("vpc", other_vpc, .replacement, self.differences(table_index)[0]);
}

test "a route to another gateway" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_table(session);
    try make_route(session, ids.table, "0.0.0.0/0", "igw-0fedcba9876543210");
    try self.compare();
    try testing.expectEqual(1, self.differences(route_index).len);
    try expect_text("internet_gateway", "igw-0fedcba9876543210", .in_place, self.differences(route_index)[0]);
}

test "a route to a NAT gateway in place of an internet gateway" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_table(session);
    _ = try session.call(ec2.CreateRoute{ .route_table_id = ids.table, .destination_cidr_block = "0.0.0.0/0", .target = .{ .nat_gateway_id = "nat-1" } });
    try self.compare();
    try testing.expectEqual(1, self.differences(route_index).len);
    try expect_text("internet_gateway", "nat-1", .in_place, self.differences(route_index)[0]);
}

test "a route to a target that castor cannot declare" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "<carrierGatewayId>cagw-1</carrierGatewayId>", "cagw-1" },
        .{ "<coreNetworkArn>arn:aws:networkmanager::111122223333:core-network/core-network-1</coreNetworkArn>", "arn:aws:networkmanager::111122223333:core-network/core-network-1" },
        .{ "<localGatewayId>lgw-1</localGatewayId>", "lgw-1" },
        .{ "<odbNetworkArn>arn:aws:odb:us-east-1:111122223333:odb-network/odbnet-1</odbNetworkArn>", "arn:aws:odb:us-east-1:111122223333:odb-network/odbnet-1" },
        .{ "<instanceId>i-1</instanceId>", "i-1" },
        // A file can declare the network interface of an instance, but not the instance.
        .{ "<instanceId>i-1</instanceId><instanceOwnerId>111122223333</instanceOwnerId><networkInterfaceId>eni-1</networkInterfaceId>", "eni-1" },
    }) |case| {
        const elements, const id = case;
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_table(session);
        try add_route(session, ids.table, .{ .xml = .from(elements) });
        try self.compare();
        try testing.expectEqual(1, self.differences(route_index).len);
        try expect_text("internet_gateway", id, .in_place, self.differences(route_index)[0]);
    }
}

test "a route for which AWS gives no target" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_table(session);
    try add_route(session, ids.table, .{ .xml = .from("") });
    try self.compare();
    try testing.expectEqualDeep(&[_]castor.comparison.Difference{.{ .field = "internet_gateway", .actual = .none, .change = .in_place }}, self.differences(route_index));
}

test "a route that a virtual private gateway adds" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_table(session);
    try testing.expect(session.service.routes.add_route(.{ .table = support.place_of(session, ids.table), .destination = .from("0.0.0.0/0"), .target = .{ .gateway = .from("vgw-1") }, .origin = "EnableVgwRoutePropagation" }));
    try self.compare();
    try expect_missing(self, route_index);
}

/// The positions of the resources in `nat_source`.
const nat_index = 5;
const nat_route_index = 7;

const nat_source = support.vpc_source ++
    \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\gateway = aws_internet_gateway(name = "web", region = region)
    \\aws_vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
    \\address = aws_eip(name = "web", region = region)
    \\nat = aws_nat_gateway(name = "web", subnet = subnet, eip = address)
    \\private = aws_route_table(name = "private", vpc = web)
    \\aws_route(route_table = private, destination_cidr_block = "0.0.0.0/0", nat_gateway = nat)
    \\
;

/// The IDs of what the test made at the fake EC2.
const NatIds = struct { subnet: []const u8, address: []const u8, gateway: []const u8, table: []const u8 };

/// Makes what `nat_source` declares, but no internet gateway, no attachment and no route.
fn make_nat(session: *fake.Session) !NatIds {
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const subnet_id = try support.make_subnet(session, vpc_id);
    const address_id = try support.make_address(session);
    const gateway_id = try make_nat_gateway(session, subnet_id, address_id);
    return .{ .subnet = subnet_id, .address = address_id, .gateway = gateway_id, .table = try make_route_table(session, vpc_id, &named("private")) };
}

fn make_nat_gateway(session: *fake.Session, subnet_id: []const u8, address_id: []const u8) ![]const u8 {
    const output = try session.call(ec2.CreateNatGateway{ .subnet_id = subnet_id, .allocation_id = address_id, .client_token = "token", .tag_specifications = &.{.{ .resource_type = .natgateway, .tags = &named("web") }} });
    return lasting(session, output.nat_gateway.nat_gateway_id);
}

fn make_nat_route(session: *fake.Session, table_id: []const u8, gateway_id: []const u8) !void {
    _ = try session.call(ec2.CreateRoute{ .route_table_id = table_id, .destination_cidr_block = "0.0.0.0/0", .target = .{ .nat_gateway_id = gateway_id } });
}

test "AWS has the declared NAT gateway and the route to it" {
    const self = try Test.start(nat_source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_nat(session);
    try make_nat_route(session, ids.table, ids.gateway);
    session.service.nat_gateways[support.place_of(session, ids.gateway)].second_address = .from("eipalloc-by-hand");
    try self.compare();
    for (self.states()[nat_index - 1 ..]) |state| try testing.expectEqual(0, state.found.differences.len);
    try testing.expectEqualStrings(ids.gateway, self.states()[nat_index].found.id.?);
}

test "a route to another NAT gateway" {
    const self = try Test.start(nat_source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_nat(session);
    try make_nat_route(session, ids.table, "nat-by-hand");
    try self.compare();
    try testing.expectEqual(1, self.differences(nat_route_index).len);
    try expect_text("nat_gateway", "nat-by-hand", .in_place, self.differences(nat_route_index)[0]);
}

test "a route to an internet gateway in place of a NAT gateway" {
    const self = try Test.start(nat_source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_nat(session);
    try make_route(session, ids.table, "0.0.0.0/0", "igw-1");
    try self.compare();
    try testing.expectEqual(1, self.differences(nat_route_index).len);
    try expect_text("nat_gateway", "igw-1", .in_place, self.differences(nat_route_index)[0]);
}

test "a NAT gateway with another subnet and another address" {
    const self = try Test.start(nat_source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_nat(session);
    const vpc_id = session.service.resources[0].id.slice();
    const other_subnet = lasting(session, (try session.call(ec2.CreateSubnet{ .vpc_id = vpc_id, .cidr_block = "10.0.1.0/24", .availability_zone = "us-east-1a" })).subnet.subnet_id);
    const other_address = lasting(session, (try session.call(ec2.AllocateAddress{})).allocation_id);
    session.service.nat_gateways[support.place_of(session, ids.gateway)] = .{ .subnet = support.place_of(session, other_subnet), .address = support.place_of(session, other_address) };
    try self.compare();
    try testing.expectEqual(2, self.differences(nat_index).len);
    try expect_text("subnet", other_subnet, .replacement, self.differences(nat_index)[0]);
    try expect_text("eip", other_address, .replacement, self.differences(nat_index)[1]);
}

test "a NAT gateway without a subnet and without an address" {
    const self = try Test.start(nat_source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_nat(session);
    session.service.nat_gateways[support.place_of(session, ids.gateway)] = .{ .subnet = null, .address = null };
    try self.compare();
    try testing.expectEqualDeep(&[_]castor.comparison.Difference{
        .{ .field = "subnet", .actual = .none, .change = .replacement },
        .{ .field = "eip", .actual = .none, .change = .replacement },
    }, self.differences(nat_index));
}

test "a NAT gateway that AWS deletes, or could not make" {
    for ([_][]const u8{ "deleting", "deleted", "failed" }) |state| {
        const self = try Test.start(nat_source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_nat(session);
        session.service.find(ids.gateway).?.state = state;
        const new_gateway = try make_nat_gateway(session, ids.subnet, ids.address);
        try self.compare();
        try testing.expectEqualStrings(new_gateway, self.states()[nat_index].found.id.?);
    }
}

test "a subnet with another route table" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_table(session);
    const other_table = try make_route_table(session, ids.vpc, &.{.{ .key = "Name", .value = "by hand" }});
    _ = try session.call(ec2.AssociateRouteTable{ .subnet_id = ids.subnet, .route_table_id = other_table });
    try self.compare();
    try testing.expectEqual(1, self.differences(association_index).len);
    try expect_text("route_table", other_table, .in_place, self.differences(association_index)[0]);
}

test "the states of an association" {
    const Case = struct { ?[]const u8, bool };
    for ([_]Case{ .{ null, true }, .{ "associating", true }, .{ "disassociating", false }, .{ "disassociated", false }, .{ "failed", false } }) |case| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_table(session);
        _ = try session.call(ec2.AssociateRouteTable{ .subnet_id = ids.subnet, .route_table_id = ids.table });
        session.service.routes.associations[0].state = case[0];
        try self.compare();
        try testing.expectEqual(case[1], self.states()[association_index] == .found);
    }
}
