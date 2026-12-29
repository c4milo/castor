//! Compares the body of each request with the parameters that botocore 1.45.9 writes.
const ec2 = @import("ec2.zig");
const expect_body = @import("../test_body.zig").expect_body;

const tags: []const ec2.Tag = &.{ .{ .key = "Name", .value = "web" }, .{ .key = "team:name", .value = "web" } };

test "VPCs" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateVpc" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "CidrBlock", .value = "10.0.0.0/16" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "vpc" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
            .{ .name = "TagSpecification.1.Tag.2.Key", .value = "team:name" },
            .{ .name = "TagSpecification.1.Tag.2.Value", .value = "web" },
        },
        ec2.CreateVpc{ .cidr_block = "10.0.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = tags }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeVpcs" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "Filter.1.Name", .value = "tag:team:name" },
            .{ .name = "Filter.1.Value.1", .value = "web" },
            .{ .name = "Filter.1.Value.2", .value = "api" },
            .{ .name = "VpcId.1", .value = "vpc-1" },
            .{ .name = "VpcId.2", .value = "vpc-2" },
            .{ .name = "NextToken", .value = "abc" },
            .{ .name = "MaxResults", .value = "5" },
        },
        ec2.DescribeVpcs{ .vpc_ids = &.{ "vpc-1", "vpc-2" }, .filters = &.{.{ .name = "tag:team:name", .values = &.{ "web", "api" } }}, .max_results = 5, .next_token = "abc" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeVpcAttribute" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "Attribute", .value = "enableDnsHostnames" },
            .{ .name = "VpcId", .value = "vpc-1" },
        },
        ec2.DescribeVpcAttribute{ .vpc_id = "vpc-1", .attribute = .enableDnsHostnames },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "ModifyVpcAttribute" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "VpcId", .value = "vpc-1" },
            .{ .name = "EnableDnsHostnames.Value", .value = "true" },
        },
        ec2.ModifyVpcAttribute{ .vpc_id = "vpc-1", .attribute = .{ .enable_dns_hostnames = .{ .value = true } } },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "ModifyVpcAttribute" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "VpcId", .value = "vpc-1" },
            .{ .name = "EnableDnsSupport.Value", .value = "false" },
        },
        ec2.ModifyVpcAttribute{ .vpc_id = "vpc-1", .attribute = .{ .enable_dns_support = .{ .value = false } } },
    );
}

test "subnets" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateSubnet" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "subnet" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
            .{ .name = "TagSpecification.1.Tag.2.Key", .value = "team:name" },
            .{ .name = "TagSpecification.1.Tag.2.Value", .value = "web" },
            .{ .name = "AvailabilityZone", .value = "us-east-1a" },
            .{ .name = "CidrBlock", .value = "10.0.0.0/24" },
            .{ .name = "VpcId", .value = "vpc-1" },
        },
        ec2.CreateSubnet{ .vpc_id = "vpc-1", .cidr_block = "10.0.0.0/24", .availability_zone = "us-east-1a", .tag_specifications = &.{.{ .resource_type = .subnet, .tags = tags }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeSubnets" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "Filter.1.Name", .value = "vpc-id" },
            .{ .name = "Filter.1.Value.1", .value = "vpc-1" },
            .{ .name = "SubnetId.1", .value = "subnet-1" },
        },
        ec2.DescribeSubnets{ .subnet_ids = &.{"subnet-1"}, .filters = &.{.{ .name = "vpc-id", .values = &.{"vpc-1"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "ModifySubnetAttribute" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "SubnetId", .value = "subnet-1" },
            .{ .name = "MapPublicIpOnLaunch.Value", .value = "true" },
        },
        ec2.ModifySubnetAttribute{ .subnet_id = "subnet-1", .attribute = .{ .map_public_ip_on_launch = .{ .value = true } } },
    );
}

test "internet gateways" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateInternetGateway" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "internet-gateway" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
            .{ .name = "TagSpecification.1.Tag.2.Key", .value = "team:name" },
            .{ .name = "TagSpecification.1.Tag.2.Value", .value = "web" },
        },
        ec2.CreateInternetGateway{ .tag_specifications = &.{.{ .resource_type = .@"internet-gateway", .tags = tags }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AttachInternetGateway" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "InternetGatewayId", .value = "igw-1" },
            .{ .name = "VpcId", .value = "vpc-1" },
        },
        ec2.AttachInternetGateway{ .internet_gateway_id = "igw-1", .vpc_id = "vpc-1" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeInternetGateways" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "InternetGatewayId.1", .value = "igw-1" },
            .{ .name = "Filter.1.Name", .value = "attachment.vpc-id" },
            .{ .name = "Filter.1.Value.1", .value = "vpc-1" },
        },
        ec2.DescribeInternetGateways{ .internet_gateway_ids = &.{"igw-1"}, .filters = &.{.{ .name = "attachment.vpc-id", .values = &.{"vpc-1"} }} },
    );
}

test "tags" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateTags" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "ResourceId.1", .value = "vpc-1" },
            .{ .name = "Tag.1.Key", .value = "Name" },
            .{ .name = "Tag.1.Value", .value = "web" },
            .{ .name = "Tag.2.Key", .value = "team:name" },
            .{ .name = "Tag.2.Value", .value = "web" },
        },
        ec2.CreateTags{ .resources = &.{"vpc-1"}, .tags = tags },
    );
}

test "the zones of an account, and the instance types of a zone" {
    try expect_body(&.{
        .{ .name = "Action", .value = "DescribeAvailabilityZones" },
        .{ .name = "Version", .value = "2016-11-15" },
    }, ec2.DescribeAvailabilityZones{});
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeInstanceTypeOfferings" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "LocationType", .value = "availability-zone" },
            .{ .name = "Filter.1.Name", .value = "instance-type" },
            .{ .name = "Filter.1.Value.1", .value = "m7a.large" },
        },
        ec2.DescribeInstanceTypeOfferings{ .location_type = .@"availability-zone", .filters = &.{.{ .name = "instance-type", .values = &.{"m7a.large"} }} },
    );
}
