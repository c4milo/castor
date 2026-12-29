//! Compares declared route tables, routes and associations with those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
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

fn expect_missing(self: *const Test, index: usize) !void {
    try testing.expectEqual(.missing, std.meta.activeTag(self.states()[index]));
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
    try testing.expectEqualStrings("internet_gateway", self.differences(route_index)[0].field);
    try testing.expectEqual(.none, std.meta.activeTag(self.differences(route_index)[0].actual));
}

test "a route that a virtual private gateway adds" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_table(session);
    const table = session.service.find(ids.table).?;
    const table_place = table - @as([*]const @TypeOf(table.*), &session.service.resources);
    try testing.expect(session.service.routes.add_route(.{ .table = table_place, .destination = .from("0.0.0.0/0"), .target = .{ .gateway = .from("vgw-1") }, .origin = "EnableVgwRoutePropagation" }));
    try self.compare();
    try expect_missing(self, route_index);
}

test "a route to a declared NAT gateway" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\gateway = aws_internet_gateway(name = "web", region = region)
        \\aws_vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
        \\nat = aws_nat_gateway(name = "a", subnet = subnet, eip = aws_eip(name = "a", region = region))
        \\private = aws_route_table(name = "private", vpc = web)
        \\aws_route(route_table = private, destination_cidr_block = "0.0.0.0/0", nat_gateway = nat)
    );
    defer self.end();
    const session = self.client.virginia;
    const table_id = try make_route_table(session, try support.make_vpc(session, "10.0.0.0/16"), &named("private"));
    try make_route(session, table_id, "0.0.0.0/0", "igw-1");
    try self.compare();
    try testing.expectEqual(0, self.differences(6).len);
    try testing.expectEqual(.not_compared, std.meta.activeTag(self.states()[7]));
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
