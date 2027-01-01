//! The calls of the client against the fake EC2.
const std = @import("std");
const aws = @import("aws");
const fake = @import("fake");
const stdx = @import("stdx");

const ec2 = aws.ec2;
const Session = fake.Session;
const testing = std.testing;

const vpc_id = "vpc-00000000000000001";
const subnet_id = "subnet-00000000000000002";
const gateway_id = "igw-00000000000000003";

test {
    // colibri's C code links only together with its Zig part. `-Dtest-filter` can leave out every test that signs, so this
    // line names a function that uses that part.
    _ = &stdx.crypto.init;
}

test "a network" {
    const session = try Session.start("us-east-1");
    defer session.end();
    try session.expect(200, "<vpcId>" ++ vpc_id, ec2.CreateVpc{ .cidr_block = "10.0.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &.{.{ .key = "Name", .value = "a&b" }} }} });
    try session.expect(200, "<subnetId>" ++ subnet_id, ec2.CreateSubnet{ .vpc_id = vpc_id, .cidr_block = "10.0.0.0/24", .availability_zone = "us-east-1a" });
    try session.expect(200, "<internetGatewayId>" ++ gateway_id, ec2.CreateInternetGateway{});
    try session.expect(200, "<return>true", ec2.AttachInternetGateway{ .internet_gateway_id = gateway_id, .vpc_id = vpc_id });
    try session.expect(200, "<return>true", ec2.ModifyVpcAttribute{ .vpc_id = vpc_id, .attribute = .{ .enable_dns_hostnames = .{ .value = true } } });
    try session.expect(200, "<return>true", ec2.ModifySubnetAttribute{ .subnet_id = subnet_id, .attribute = .{ .map_public_ip_on_launch = .{ .value = true } } });
    try session.expect(200, "<return>true", ec2.CreateTags{ .resources = &.{gateway_id}, .tags = &.{.{ .key = "team:name", .value = "web" }} });

    try session.expect(200, "<key>Name</key><value>a&amp;b</value>", ec2.DescribeVpcs{ .filters = &.{.{ .name = "tag:Name", .values = &.{"a&b"} }} });
    try session.expect(200, "<vpcSet></vpcSet>", ec2.DescribeVpcs{ .filters = &.{.{ .name = "tag:Name", .values = &.{"a"} }} });
    try session.expect(200, "<enableDnsHostnames><value>true", ec2.DescribeVpcAttribute{ .vpc_id = vpc_id, .attribute = .enableDnsHostnames });
    try session.expect(200, "<mapPublicIpOnLaunch>true", ec2.DescribeSubnets{ .subnet_ids = &.{subnet_id} });
    try session.expect(200, "<attachmentSet><item><vpcId>" ++ vpc_id, ec2.DescribeInternetGateways{ .filters = &.{.{ .name = "tag:team:name", .values = &.{ "api", "web" } }} });
}

test "the answers" {
    const session = try Session.start("us-east-1");
    defer session.end();
    const vpc = (try session.call(ec2.CreateVpc{ .cidr_block = "10.0.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &.{.{ .key = "Name", .value = "a&b" }} }} })).vpc;
    try testing.expectEqualStrings(vpc_id, vpc.vpc_id);
    try testing.expectEqualStrings("10.0.0.0/16", vpc.cidr_block.?);
    try testing.expectEqualStrings("a&b", vpc.tags[0].value.?);

    const subnet = (try session.call(ec2.CreateSubnet{ .vpc_id = vpc_id, .cidr_block = "10.0.0.0/24", .availability_zone = "us-east-1a" })).subnet;
    try testing.expectEqualStrings(subnet_id, subnet.subnet_id);
    try testing.expectEqual(false, subnet.map_public_ip_on_launch.?);
    const gateway = (try session.call(ec2.CreateInternetGateway{})).internet_gateway;
    try testing.expectEqualStrings(gateway_id, gateway.internet_gateway_id);
    try session.call(ec2.AttachInternetGateway{ .internet_gateway_id = gateway_id, .vpc_id = vpc_id });
    try session.call(ec2.ModifyVpcAttribute{ .vpc_id = vpc_id, .attribute = .{ .enable_dns_hostnames = .{ .value = true } } });

    const gateways = (try session.call(ec2.DescribeInternetGateways{})).internet_gateways;
    try testing.expectEqualStrings(vpc_id, gateways[0].attachments[0].vpc_id);
    const attribute = try session.call(ec2.DescribeVpcAttribute{ .vpc_id = vpc_id, .attribute = .enableDnsHostnames });
    try testing.expectEqual(true, attribute.enable_dns_hostnames.?.value.?);
    try testing.expectEqual(null, attribute.enable_dns_support);
    try testing.expectEqual(1, (try session.call(ec2.DescribeSubnets{})).subnets.len);
}

test "the answer to a refused request" {
    const session = try Session.start("us-east-1");
    defer session.end();
    const response = try session.send(ec2.CreateVpc{ .cidr_block = "10.0.0.0/8" });
    const answer = try (aws.Response{ .status = response.status, .body = response.body }).read(ec2.CreateVpc, .detect(), &session.answer);
    try testing.expectEqualStrings("InvalidVpc.Range", answer.service_error.code);
    try testing.expectEqualStrings("The fake EC2 refuses this request.", answer.service_error.message);
    try testing.expectEqualStrings("59dbff89-35bd-4eac-99ed-be587EXAMPLE", answer.service_error.request_id);
}

test "a filter by ID" {
    const session = try Session.start("us-east-1");
    defer session.end();
    for ([_][]const u8{ "10.0.0.0/16", "10.1.0.0/16" }) |block| _ = try session.send(ec2.CreateVpc{ .cidr_block = block });

    // An unknown ID in a filter is no error. In `vpc_ids`, it is one.
    const vpcs = (try session.call(ec2.DescribeVpcs{ .filters = &.{.{ .name = "vpc-id", .values = &.{ "vpc-0123456789abcdef0", vpc_id } }} })).vpcs;
    try testing.expectEqual(1, vpcs.len);
    try testing.expectEqualStrings(vpc_id, vpcs[0].vpc_id);
    const gateway = (try session.call(ec2.CreateInternetGateway{})).internet_gateway.internet_gateway_id;
    try session.expect(200, "<internetGatewayId>", ec2.DescribeInternetGateways{ .filters = &.{.{ .name = "internet-gateway-id", .values = &.{gateway} }} });
    try session.expect(200, "<internetGatewaySet></internetGatewaySet>", ec2.DescribeInternetGateways{ .filters = &.{.{ .name = "internet-gateway-id", .values = &.{vpc_id} }} });

    // The API reference lists no such filters.
    try session.expect(400, "InvalidParameterValue", ec2.DescribeAddresses{ .filters = &.{.{ .name = "vpc-id", .values = &.{vpc_id} }} });
    try session.expect(400, "InvalidParameterValue", ec2.DescribeEgressOnlyInternetGateways{ .filters = &.{.{ .name = "vpc-id", .values = &.{vpc_id} }} });
}

test "a long value of a tag" {
    const session = try Session.start("us-east-1");
    defer session.end();
    const value = "é " ** 128;
    try session.expect(200, "<value>" ++ value ++ "</value>", ec2.CreateVpc{ .cidr_block = "10.0.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &.{.{ .key = "a", .value = value }} }} });
    try session.expect(200, vpc_id, ec2.DescribeVpcs{ .filters = &.{.{ .name = "tag:a", .values = &.{value} }} });
}

test "what the fake EC2 refuses" {
    const session = try Session.start("us-east-1");
    defer session.end();
    try session.expect(400, "InvalidVpc.Range", ec2.CreateVpc{ .cidr_block = "10.0.0.0/8" });
    try session.expect(400, "InvalidVpcID.NotFound", ec2.DescribeVpcs{ .vpc_ids = &.{vpc_id} });
    try session.expect(400, "InvalidParameterValue", ec2.CreateVpc{ .cidr_block = "10.0.0.0/16", .tag_specifications = &.{.{ .resource_type = .subnet, .tags = &.{.{ .key = "a", .value = "b" }} }} });
    try testing.expectEqual(0, session.service.count(.vpc));
    try session.expect(400, "InvalidParameterValue", ec2.DescribeVpcs{ .filters = &.{.{ .name = "attachment.vpc-id", .values = &.{vpc_id} }} });
    try session.expect(400, "InvalidParameterValue", ec2.CreateTags{ .resources = &.{vpc_id}, .tags = &.{.{ .key = "a", .value = "b" ** 1025 }} });
    try session.expect(400, "InvalidNextToken", ec2.DescribeVpcs{ .next_token = "x" });
    _ = try session.send(ec2.CreateVpc{ .cidr_block = "10.0.0.0/16" });
    const zone = "us-east-1a";
    try session.expect(400, "InvalidSubnet.Range", ec2.CreateSubnet{ .vpc_id = vpc_id, .cidr_block = "10.1.0.0/24", .availability_zone = zone });
    _ = try session.send(ec2.CreateSubnet{ .vpc_id = vpc_id, .cidr_block = "10.0.0.0/24", .availability_zone = zone });
    try session.expect(400, "InvalidSubnet.Conflict", ec2.CreateSubnet{ .vpc_id = vpc_id, .cidr_block = "10.0.0.0/20", .availability_zone = zone });
    _ = try session.send(ec2.CreateInternetGateway{});
    try session.expect(200, "true", ec2.AttachInternetGateway{ .internet_gateway_id = gateway_id, .vpc_id = vpc_id });
    try session.expect(400, "Resource.AlreadyAssociated", ec2.AttachInternetGateway{ .internet_gateway_id = gateway_id, .vpc_id = vpc_id });
}

test "pages" {
    const session = try Session.start("us-east-1");
    defer session.end();
    for (0..6) |_| _ = try session.send(ec2.CreateVpc{ .cidr_block = "10.0.0.0/16" });
    try session.expect(200, "<nextToken>5</nextToken>", ec2.DescribeVpcs{ .max_results = 5 });
    try session.expect(200, "<vpcSet><item><vpcId>vpc-00000000000000006", ec2.DescribeVpcs{ .max_results = 5, .next_token = "5" });
    try testing.expectEqualStrings("5", (try session.call(ec2.DescribeVpcs{ .max_results = 5 })).next_token.?);
    try testing.expectEqual(null, (try session.call(ec2.DescribeVpcs{ .max_results = 5, .next_token = "5" })).next_token);
}
