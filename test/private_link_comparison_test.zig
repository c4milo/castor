//! Compares declared VPC endpoints and endpoint services with those of the fake EC2.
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
const service_index = 5;
const permissions_index = 6;
const own_index = 7;
const ec2_index = 8;
const s3_index = 9;

const source = support.vpc_source ++
    \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\group = aws.security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [Egress(cidr_ip = "0.0.0.0/0")])
    \\private = aws.route_table(name = "private", vpc = web)
    \\balancer = aws.load_balancer(name = "api", type = "network", scheme = "internal", subnet_mappings = [SubnetMapping(subnet = subnet)], security_groups = [group])
    \\service = aws.vpc_endpoint_service(name = "api", network_load_balancers = [balancer])
    \\aws.vpc_endpoint_service_permissions(service = service, allowed_principals = ["arn:aws:iam::444455556666:root", "arn:aws:iam::111122223333:root"])
    \\aws.vpc_endpoint(name = "api", vpc = web, vpc_endpoint_type = "Interface", service = service, subnets = [subnet], security_groups = [group])
    \\aws.vpc_endpoint(name = "ec2", vpc = web, vpc_endpoint_type = "Interface", service_name = "com.amazonaws.us-east-1.ec2", subnets = [subnet], security_groups = [group])
    \\aws.vpc_endpoint(name = "s3", vpc = web, service_name = "com.amazonaws.us-east-1.s3", route_tables = [private])
    \\
;

const balancer_arn = "arn:aws:elasticloadbalancing:us-east-1:111122223333:loadbalancer/net/api/50dc6c495c0c9188";
const service_xml = "<serviceState>{s}</serviceState><acceptanceRequired>{}</acceptanceRequired><networkLoadBalancerArnSet><item>{s}</item></networkLoadBalancerArnSet>";
const interface_xml = "<vpcEndpointType>Interface</vpcEndpointType><vpcId>{s}</vpcId><serviceName>{s}</serviceName><state>{s}</state><routeTableIdSet/><subnetIdSet><item>{s}</item></subnetIdSet><groupSet><item><groupId>{s}</groupId><groupName>x</groupName></item></groupSet><privateDnsEnabled>{}</privateDnsEnabled>";
const gateway_xml = "<vpcEndpointType>Gateway</vpcEndpointType><vpcId>{s}</vpcId><serviceName>com.amazonaws.us-east-1.s3</serviceName><state>{s}</state><routeTableIdSet><item>{s}</item></routeTableIdSet><privateDnsEnabled>false</privateDnsEnabled>";

/// The IDs of what the test made at the fake EC2.
const Ids = struct { vpc: []const u8, subnet: []const u8, group: []const u8, table: []const u8, service: []const u8, own: []const u8, ec2: []const u8, s3: []const u8 };

/// The states that AWS gives. The API reference has capital letters for them, and its samples have small ones.
const States = struct { service: []const u8 = "Available", endpoint: []const u8 = "available" };

/// Makes what `source` declares, in the state `states`.
fn make_all(session: *fake.Session, states: States) !Ids {
    const vpc = try support.make_vpc(session, "10.0.0.0/16");
    const subnet = try support.make_subnet(session, vpc);
    const group = try support.make_group(session, vpc, "server", "Test", &named("server"));
    const table = try support.make_route_table(session, vpc);
    const service = try make_connection(session, .@"vpc-endpoint-service", "api", service_xml, .{ states.service, true, balancer_arn });
    const members = &session.service.list_members;
    for ([_][]const u8{ "111122223333", "444455556666" }) |account| {
        var buffer: [256]u8 = undefined;
        members.add(place_of(session, service), try std.fmt.bufPrint(&buffer, "<principalType>Account</principalType><principal>arn:aws:iam::{s}:root</principal>", .{account}));
    }
    // The permission of another type is not for endpoints.
    members.add(place_of(session, service), "<principal>arn:aws:iam::777788889999:root</principal><permissionType>transit-gateway-attachment</permissionType>");
    var buffer: [128]u8 = undefined;
    const service_name = try std.fmt.bufPrint(&buffer, "com.amazonaws.vpce.us-east-1.{s}", .{service});
    return .{
        .vpc = vpc,
        .subnet = subnet,
        .group = group,
        .table = table,
        .service = service,
        .own = try make_connection(session, .@"vpc-endpoint", "api", interface_xml, .{ vpc, service_name, states.endpoint, subnet, group, false }),
        .ec2 = try make_connection(session, .@"vpc-endpoint", "ec2", interface_xml, .{ vpc, "com.amazonaws.us-east-1.ec2", states.endpoint, subnet, group, false }),
        .s3 = try make_connection(session, .@"vpc-endpoint", "s3", gateway_xml, .{ vpc, states.endpoint, table }),
    };
}

fn expect_ids(field: []const u8, ids: []const []const u8, wanted: castor.comparison.Change, difference: castor.comparison.Difference) !void {
    try testing.expectEqualDeep(castor.comparison.Difference{ .field = field, .actual = .{ .ids = ids }, .change = wanted }, difference);
}

test "AWS has what the file declares" {
    // The second time, each page has one resource or one principal.
    for ([_]usize{ 1000, 1 }) |page_max| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_all(session, .{});
        session.service.page_max = page_max;
        try self.compare();
        for (self.states(), 0..) |state, index| {
            // castor cannot compare the load balancer yet.
            if (index == service_index - 1) try testing.expectEqual(.not_compared, std.meta.activeTag(state)) else try testing.expectEqual(0, state.found.differences.len);
        }
        try testing.expectEqualStrings(ids.service, self.states()[service_index].found.id.?);
        try testing.expectEqual(null, self.states()[permissions_index].found.id);
        try testing.expectEqualStrings(ids.own, self.states()[own_index].found.id.?);
        try testing.expectEqual(0, self.comparison.undeclared.items.len);
        try testing.expectEqual(0, self.comparison.ids.items.len);
    }
}

test "an empty account" {
    const self = try Test.start(source);
    defer self.end();
    try self.compare();
    for ([_]usize{ service_index, permissions_index, own_index, ec2_index, s3_index }) |index| try expect_missing(self, index);
}

test "endpoints and services that failed or that AWS removes" {
    const gone = [_]States{
        .{ .service = "Failed", .endpoint = "failed" },
        .{ .service = "Deleting", .endpoint = "Rejected" },
        .{ .service = "Deleted", .endpoint = "expired" },
        .{ .service = "deleted", .endpoint = "Deleting" },
        .{ .service = "deleted", .endpoint = "deleted" },
    };
    for (gone) |states| {
        const self = try Test.start(source);
        defer self.end();
        _ = try make_all(self.client.virginia, states);
        try self.compare();
        for ([_]usize{ service_index, permissions_index, own_index, ec2_index, s3_index }) |index| try expect_missing(self, index);
    }
    const self = try Test.start(source);
    defer self.end();
    _ = try make_all(self.client.virginia, .{ .service = "Pending", .endpoint = "pendingAcceptance" });
    try self.compare();
    for ([_]usize{ service_index, permissions_index, own_index, ec2_index, s3_index }) |index| try testing.expectEqual(0, self.differences(index).len);
}

test "a service with another load balancer that accepts each endpoint" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    const other_arn = "arn:aws:elasticloadbalancing:us-east-1:111122223333:loadbalancer/net/api-2/50dc6c495c0c9188";
    try change_xml(session, ids.service, service_xml, .{ "Available", false, other_arn });
    try self.compare();
    const differences = self.differences(service_index);
    try testing.expectEqual(2, differences.len);
    try testing.expectEqualStrings("acceptance_required", differences[0].field);
    try testing.expectEqual(.in_place, differences[0].change);
    try testing.expectEqual(false, differences[0].actual.boolean);
    try expect_ids("network_load_balancers", &.{other_arn}, .in_place, differences[1]);
}

test "a service with one more load balancer" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try change_xml(session, ids.service, service_xml, .{ "Available", true, balancer_arn ++ "</item><item>arn:by-hand" });
    try self.compare();
    try testing.expectEqual(1, self.differences(service_index).len);
    try expect_ids("network_load_balancers", &.{ balancer_arn, "arn:by-hand" }, .in_place, self.differences(service_index)[0]);
}

test "a service for other principals, or for none" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    _ = try make_all(session, .{});
    session.service.list_members.items[1].xml = .from("<principal>*</principal><permissionType>vpc-endpoint</permissionType>");
    try self.compare();
    try testing.expectEqual(1, self.differences(permissions_index).len);
    try expect_ids("allowed_principals", &.{ "arn:aws:iam::111122223333:root", "*" }, .in_place, self.differences(permissions_index)[0]);

    const other = try Test.start(source);
    defer other.end();
    _ = try make_all(other.client.virginia, .{});
    other.client.virginia.service.list_members.len = 0;
    try other.compare();
    try expect_missing(other, permissions_index);
    try testing.expectEqual(0, other.differences(service_index).len);
}

test "an interface endpoint with other values" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    const name = "com.amazonaws.us-east-1.sts";
    for ([_][]const u8{ ids.own, ids.ec2 }) |id| try change_xml(session, id, interface_xml, .{ "vpc-by-hand", name, "available", "subnet-by-hand", "sg-by-hand", true });
    try self.compare();
    for ([_]usize{ own_index, ec2_index }) |index| {
        const differences = self.differences(index);
        try testing.expectEqual(5, differences.len);
        try expect_text("vpc", "vpc-by-hand", .replacement, differences[0]);
        try expect_text(if (index == own_index) "service" else "service_name", name, .replacement, differences[1]);
        try expect_ids("subnets", &.{"subnet-by-hand"}, .in_place, differences[2]);
        try expect_ids("security_groups", &.{"sg-by-hand"}, .in_place, differences[3]);
        try testing.expectEqualStrings("private_dns_enabled", differences[4].field);
        try testing.expectEqual(true, differences[4].actual.boolean);
    }
}

test "an endpoint for a service that AWS does not have any more" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{ .service = "Deleted" });
    var buffer: [128]u8 = undefined;
    try self.compare();
    try expect_missing(self, service_index);
    try testing.expectEqual(1, self.differences(own_index).len);
    try expect_text("service", try std.fmt.bufPrint(&buffer, "com.amazonaws.vpce.us-east-1.{s}", .{ids.service}), .replacement, self.differences(own_index)[0]);
}

test "a gateway endpoint with other route tables and another tag" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try change_xml(session, ids.s3, gateway_xml, .{ ids.vpc, "available", "rtb-by-hand" });
    try session.call(ec2.CreateTags{ .resources = &.{ids.s3}, .tags = &.{.{ .key = "Name", .value = "by hand" }} });
    try self.compare();
    // The second pass keeps the differences of the first one.
    const differences = self.differences(s3_index);
    try testing.expectEqual(2, differences.len);
    try testing.expectEqualStrings("tags", differences[0].field);
    try expect_ids("route_tables", &.{"rtb-by-hand"}, .in_place, differences[1]);
}

test "an endpoint of another type" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    try change_xml(session, ids.s3, interface_xml, .{ ids.vpc, "com.amazonaws.us-east-1.s3", "available", ids.subnet, ids.group, false });
    try self.compare();
    // The route tables of a gateway endpoint say nothing about an interface endpoint.
    try testing.expectEqual(1, self.differences(s3_index).len);
    try expect_text("vpc_endpoint_type", "Interface", .replacement, self.differences(s3_index)[0]);
}

test "an endpoint for a Gateway Load Balancer cannot change its subnet" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\aws.vpc_endpoint(name = "inspection", vpc = web, vpc_endpoint_type = "GatewayLoadBalancer", service_name = "com.amazonaws.vpce.us-east-1.vpce-svc-0123456789abcdef0", subnets = [subnet])
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc = try support.make_vpc(session, "10.0.0.0/16");
    _ = try support.make_subnet(session, vpc);
    _ = try make_connection(session, .@"vpc-endpoint", "inspection", "<vpcEndpointType>GatewayLoadBalancer</vpcEndpointType><vpcId>{s}</vpcId><serviceName>com.amazonaws.vpce.us-east-1.vpce-svc-0123456789abcdef0</serviceName><state>available</state><subnetIdSet><item>subnet-by-hand</item></subnetIdSet>", .{vpc});
    try self.compare();
    try testing.expectEqual(1, self.differences(2).len);
    try expect_ids("subnets", &.{"subnet-by-hand"}, .replacement, self.differences(2)[0]);
}

test "a gateway endpoint that is not in the second answer" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_all(session, .{});
    // The filter of the fake EC2 does not see this type.
    try change_xml(session, ids.s3, "<vpcEndpointType >Gateway</vpcEndpointType><vpcId>{s}</vpcId><serviceName>com.amazonaws.us-east-1.s3</serviceName><state>available</state><privateDnsEnabled>false</privateDnsEnabled>", .{ids.vpc});
    try testing.expectError(error.IncompleteAnswer, self.compare());
}
