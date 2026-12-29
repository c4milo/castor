//! Compares the body of each request with the parameters that botocore 1.45.9 writes.
const expect_body = @import("../test_body.zig").expect_body;
const elastic_load_balancing_v2 = @import("elastic_load_balancing_v2.zig");

test "CreateListener" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateListener" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "LoadBalancerArn", .value = "arn:lb" },
            .{ .name = "Protocol", .value = "TCP" },
            .{ .name = "Port", .value = "443" },
            .{ .name = "DefaultActions.member.1.Type", .value = "forward" },
            .{ .name = "DefaultActions.member.1.TargetGroupArn", .value = "arn:tg" },
        },
        elastic_load_balancing_v2.CreateListener{ .load_balancer_arn = "arn:lb", .protocol = .TCP, .port = 443, .default_actions = &.{.{ .type = .forward, .target_group_arn = "arn:tg" }} },
    );
}

test "CreateLoadBalancer" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateLoadBalancer" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "Name", .value = "proxy" },
            .{ .name = "SubnetMappings.member.1.SubnetId", .value = "subnet-1" },
            .{ .name = "SubnetMappings.member.1.AllocationId", .value = "eipalloc-1" },
            .{ .name = "SubnetMappings.member.2.SubnetId", .value = "subnet-2" },
            .{ .name = "SubnetMappings.member.2.PrivateIPv4Address", .value = "10.0.0.9" },
            .{ .name = "SubnetMappings.member.2.IPv6Address", .value = "2001:db8::9" },
            .{ .name = "SecurityGroups.member.1", .value = "sg-1" },
            .{ .name = "Scheme", .value = "internet-facing" },
            .{ .name = "Tags.member.1.Key", .value = "Name" },
            .{ .name = "Tags.member.1.Value", .value = "web" },
            .{ .name = "Type", .value = "network" },
        },
        elastic_load_balancing_v2.CreateLoadBalancer{ .name = "proxy", .subnet_mappings = &.{ .{ .subnet_id = "subnet-1", .allocation_id = "eipalloc-1" }, .{ .subnet_id = "subnet-2", .private_ipv4_address = "10.0.0.9", .ipv6_address = "2001:db8::9" } }, .security_groups = &.{"sg-1"}, .scheme = .@"internet-facing", .tags = &.{.{ .key = "Name", .value = "web" }}, .type = .network },
    );
}

test "CreateTargetGroup" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateTargetGroup" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "Name", .value = "proxy" },
            .{ .name = "Protocol", .value = "TCP" },
            .{ .name = "Port", .value = "443" },
            .{ .name = "VpcId", .value = "vpc-1" },
            .{ .name = "HealthCheckProtocol", .value = "HTTP" },
            .{ .name = "HealthCheckPort", .value = "8080" },
            .{ .name = "HealthCheckPath", .value = "/health" },
            .{ .name = "HealthCheckIntervalSeconds", .value = "10" },
            .{ .name = "TargetType", .value = "instance" },
        },
        elastic_load_balancing_v2.CreateTargetGroup{ .name = "proxy", .protocol = .TCP, .port = 443, .vpc_id = "vpc-1", .health_check_protocol = .HTTP, .health_check_port = "8080", .health_check_path = "/health", .health_check_interval_seconds = 10, .target_type = .instance },
    );
}

test "ModifyLoadBalancerAttributes" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "ModifyLoadBalancerAttributes" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "LoadBalancerArn", .value = "arn:lb" },
            .{ .name = "Attributes.member.1.Key", .value = "load_balancing.cross_zone.enabled" },
            .{ .name = "Attributes.member.1.Value", .value = "true" },
        },
        elastic_load_balancing_v2.ModifyLoadBalancerAttributes{ .load_balancer_arn = "arn:lb", .attributes = &.{.{ .key = "load_balancing.cross_zone.enabled", .value = "true" }} },
    );
}

test "ModifyTargetGroupAttributes" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "ModifyTargetGroupAttributes" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "TargetGroupArn", .value = "arn:tg" },
            .{ .name = "Attributes.member.1.Key", .value = "proxy_protocol_v2.enabled" },
            .{ .name = "Attributes.member.1.Value", .value = "true" },
        },
        elastic_load_balancing_v2.ModifyTargetGroupAttributes{ .target_group_arn = "arn:tg", .attributes = &.{.{ .key = "proxy_protocol_v2.enabled", .value = "true" }} },
    );
}

test "RegisterTargets" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "RegisterTargets" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "TargetGroupArn", .value = "arn:tg" },
            .{ .name = "Targets.member.1.Id", .value = "i-1" },
            .{ .name = "Targets.member.2.Id", .value = "i-2" },
            .{ .name = "Targets.member.2.Port", .value = "8443" },
        },
        elastic_load_balancing_v2.RegisterTargets{ .target_group_arn = "arn:tg", .targets = &.{ .{ .id = "i-1" }, .{ .id = "i-2", .port = 8443 } } },
    );
}

test "the requests that read" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeListeners" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "LoadBalancerArn", .value = "arn:lb" },
        },
        elastic_load_balancing_v2.DescribeListeners{ .load_balancer_arn = "arn:lb" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeLoadBalancerAttributes" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "LoadBalancerArn", .value = "arn:lb" },
        },
        elastic_load_balancing_v2.DescribeLoadBalancerAttributes{ .load_balancer_arn = "arn:lb" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeLoadBalancers" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "Names.member.1", .value = "web" },
            .{ .name = "PageSize", .value = "400" },
        },
        elastic_load_balancing_v2.DescribeLoadBalancers{ .names = &.{"web"}, .page_size = 400 },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeTags" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "ResourceArns.member.1", .value = "arn:lb" },
            .{ .name = "ResourceArns.member.2", .value = "arn:tg" },
        },
        elastic_load_balancing_v2.DescribeTags{ .resource_arns = &.{ "arn:lb", "arn:tg" } },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeTargetGroupAttributes" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "TargetGroupArn", .value = "arn:tg" },
        },
        elastic_load_balancing_v2.DescribeTargetGroupAttributes{ .target_group_arn = "arn:tg" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeTargetGroups" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "Names.member.1", .value = "web" },
        },
        elastic_load_balancing_v2.DescribeTargetGroups{ .names = &.{"web"} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeTargetHealth" },
            .{ .name = "Version", .value = "2015-12-01" },
            .{ .name = "TargetGroupArn", .value = "arn:tg" },
            .{ .name = "Targets.member.1.Id", .value = "i-1" },
            .{ .name = "Targets.member.1.Port", .value = "443" },
        },
        elastic_load_balancing_v2.DescribeTargetHealth{ .target_group_arn = "arn:tg", .targets = &.{.{ .id = "i-1", .port = 443 }} },
    );
}
