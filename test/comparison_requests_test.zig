//! Counts the requests of a comparison: castor lists only the types that it needs, and asks for many resources at once.
const std = @import("std");
const aws = @import("aws");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const expect_missing = support.expect_missing;
const expect_text = support.expect_text;
const lasting = support.lasting;
const named = support.named;
const Test = support.Test;
const testing = std.testing;

const region_source =
    \\production = aws_account(name = "production", id = "111122223333")
    \\region = aws_region(account = production, name = "us-east-1")
    \\ireland = aws_region(account = production, name = "eu-west-1")
    \\
;

fn expect_requests(self: *const Test, expected: []const []const u8) !void {
    const actual = self.client.actions[0..self.client.requests];
    for (expected[0..@min(expected.len, actual.len)], actual[0..@min(expected.len, actual.len)]) |wanted, action| try testing.expectEqualStrings(wanted, action);
    try testing.expectEqual(expected.len, actual.len);
}

test "castor asks only for the tags of a region without resources" {
    const self = try Test.start(region_source);
    defer self.end();
    try self.compare();
    try expect_requests(self, &.{ "DescribeTags", "DescribeTags" });
}

test "castor lists a type only in the regions where a file or a tag names it" {
    const self = try Test.start(region_source ++
        \\aws_vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
    );
    defer self.end();
    _ = try support.make_gateway(self.client.ireland, &named("old"));
    // castor did not make this one.
    _ = try support.make_gateway(self.client.virginia, &.{.{ .key = "Name", .value = "by hand" }});
    try self.compare();
    try expect_requests(self, &.{ "DescribeTags", "DescribeTags", "DescribeVpcs", "DescribeInternetGateways" });
    try expect_missing(self, 0);
    try testing.expectEqual(1, self.comparison.undeclared.items.len);
    try testing.expectEqualStrings("old", self.comparison.undeclared.items[0].name);
}

test "the tags of a region take several pages" {
    const self = try Test.start(region_source);
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = lasting(session, (try session.call(ec2.CreateVpc{ .cidr_block = "10.0.0.0/16" })).vpc.vpc_id);
    _ = try support.make_gateway(session, &named("old"));
    _ = try support.make_subnet(session, vpc_id);
    session.service.page_max = 1;
    try self.compare();
    try testing.expectEqual(2, self.comparison.undeclared.items.len);
}

/// Two regions with the same networks. The fake EC2 gives the resources of both the same IDs.
const networks_source = region_source ++
    \\def network(region: Region, zone: str) -> None:
    \\    vpc = aws_vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
    \\    table = aws_route_table(name = "private", vpc = vpc)
    \\    for number in range(3):
    \\        subnet = aws_subnet(name = "web-" + str(number), vpc = vpc, cidr_block = "10.0." + str(number) + ".0/24", availability_zone = zone)
    \\        aws_subnet_route_table_association(subnet = subnet, route_table = table)
    \\network(region, "us-east-1a")
    \\network(ireland, "eu-west-1a")
    \\
;

/// The positions in one region of `networks_source`, and how many resources the region has.
const first_association = 3;
const resources_of_network = 8;

fn make_network(session: *fake.Session, zone: []const u8) ![3][]const u8 {
    const vpc_id = lasting(session, (try session.call(ec2.CreateVpc{ .cidr_block = "10.0.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &named("web") }} })).vpc.vpc_id);
    _ = try support.make_route_table(session, vpc_id);
    var subnets: [3][]const u8 = undefined;
    inline for (&subnets, .{ "0", "1", "2" }) |*subnet, number| {
        const output = try session.call(ec2.CreateSubnet{ .vpc_id = vpc_id, .cidr_block = "10.0." ++ number ++ ".0/24", .availability_zone = zone, .tag_specifications = &.{.{ .resource_type = .subnet, .tags = &named("web-" ++ number) }} });
        subnet.* = lasting(session, output.subnet.subnet_id);
    }
    return subnets;
}

test "one request for the route tables of all subnets of a region" {
    const self = try Test.start(networks_source);
    defer self.end();
    const virginia = self.client.virginia;
    const subnets = try make_network(virginia, "us-east-1a");
    _ = try make_network(self.client.ireland, "eu-west-1a");
    // The ID of the one table with a tag.
    const table = virginia.service.resources[1].id.slice();
    for (subnets[0..2]) |subnet| _ = try virginia.call(ec2.AssociateRouteTable{ .subnet_id = subnet, .route_table_id = table });
    try self.compare();
    // In each region, one for the tables with a tag and one for the subnets.
    try testing.expectEqual(4, self.count_requests("DescribeRouteTables"));
    for ([_]usize{ 0, 1 }) |number| try testing.expectEqual(0, self.differences(first_association + 2 * number).len);
    try expect_missing(self, first_association + 4);
    for (0..3) |number| try expect_missing(self, resources_of_network + first_association + 2 * number);
}

const groups_source = support.vpc_source ++
    \\[aws_security_group(name = "group-" + str(number), vpc = web, description = "A group", ingress = [], egress = [Egress(cidr_ip = "0.0.0.0/0")]) for number in range(17)]
    \\
;

test "the rules of 16 security groups in one request" {
    const self = try Test.start(groups_source);
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    var groups: [17][]const u8 = undefined;
    inline for (0..17) |number| {
        const name = std.fmt.comptimePrint("group-{d}", .{number});
        groups[number] = try support.make_group(session, vpc_id, name, "A group", &named(name));
    }
    // One in the middle of the first request, one without rules, and the one of the second request.
    for ([_]usize{ 5, 16 }, [_]i32{ 22, 80 }) |number, port| {
        _ = try session.call(ec2.AuthorizeSecurityGroupIngress{ .group_id = groups[number], .ip_permissions = &.{.{ .ip_protocol = "tcp", .from_port = port, .to_port = port, .peers = .{ .ip_ranges = &.{.{ .cidr_ip = "10.0.0.0/8" }} } }} });
    }
    session.service.rules.remove_egress(support.place_of(session, groups[9]));
    try self.compare();
    try testing.expectEqual(2, self.count_requests("DescribeSecurityGroupRules"));
    for (0..17) |number| try testing.expectEqual(@as(usize, if (number == 5 or number == 9 or number == 16) 1 else 0), self.differences(number + 1).len);
    for ([_]usize{ 5, 16 }, [_]i32{ 22, 80 }) |number, port| {
        const rules = self.differences(number + 1)[0].actual.security_group_rules;
        try testing.expectEqual(1, rules.len);
        try testing.expectEqual(port, rules[0].from_port.?);
        try testing.expectEqualStrings(groups[number], rules[0].group_id);
    }
    try testing.expectEqualStrings("egress", self.differences(10)[0].field);
    try testing.expectEqual(0, self.differences(10)[0].actual.security_group_rules.len);
    // Only the rules of the groups that differ stay.
    try testing.expectEqual(4, self.comparison.security_group_rules.items.len);
}

const gateways_source = region_source ++
    \\def network(number: int) -> None:
    \\    vpc = aws_vpc(name = "web-" + str(number), region = region, cidr_block = "10.0.0.0/16")
    \\    gateway = aws_internet_gateway(name = "web-" + str(number), region = region)
    \\    aws_vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
    \\network(0)
    \\network(1)
    \\
;

test "the gateways of two VPCs that are exchanged" {
    const self = try Test.start(gateways_source);
    defer self.end();
    const session = self.client.virginia;
    var vpcs: [2][]const u8 = undefined;
    var gateways: [2][]const u8 = undefined;
    inline for (.{ "web-0", "web-1" }, 0..) |name, number| {
        vpcs[number] = lasting(session, (try session.call(ec2.CreateVpc{ .cidr_block = "10.0.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &named(name) }} })).vpc.vpc_id);
        gateways[number] = try support.make_gateway(session, &named(name));
    }
    for (vpcs, 0..) |vpc, number| try session.call(ec2.AttachInternetGateway{ .vpc_id = vpc, .internet_gateway_id = gateways[1 - number] });
    try self.compare();
    // One for the gateways with a tag, one for the VPCs, and one for the gateways of the files.
    try testing.expectEqual(3, self.count_requests("DescribeInternetGateways"));
    for (0..2) |number| {
        const differences = self.differences(3 * number + 2);
        try testing.expectEqual(2, differences.len);
        try expect_text("internet_gateway", gateways[1 - number], .replacement, differences[0]);
        try expect_text("vpc", vpcs[1 - number], .replacement, differences[1]);
    }
}
