//! Compares the body of each request for networks and tags with the parameters that botocore 1.45.9 writes.
const ec2 = @import("ec2.zig");
const expect_body = @import("../test_body.zig").expect_body;

const tags: []const ec2.Tag = &.{ .{ .key = "Name", .value = "web" }, .{ .key = "team:name", .value = "web" } };
const name_tag: []const ec2.Tag = &.{.{ .key = "Name", .value = "web" }};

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
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeEgressOnlyInternetGateways" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "EgressOnlyInternetGatewayId.1", .value = "eigw-1" },
            .{ .name = "MaxResults", .value = "50" },
            .{ .name = "NextToken", .value = "next" },
            .{ .name = "Filter.1.Name", .value = "tag-key" },
            .{ .name = "Filter.1.Value.1", .value = "castor:name" },
        },
        ec2.DescribeEgressOnlyInternetGateways{ .egress_only_internet_gateway_ids = &.{"eigw-1"}, .max_results = 50, .next_token = "next", .filters = &.{.{ .name = "tag-key", .values = &.{"castor:name"} }} },
    );
}

test "network ACLs, DHCP options and flow logs" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeNetworkAcls" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "NextToken", .value = "abc" },
            .{ .name = "MaxResults", .value = "5" },
            .{ .name = "NetworkAclId.1", .value = "acl-1" },
            .{ .name = "Filter.1.Name", .value = "association.subnet-id" },
            .{ .name = "Filter.1.Value.1", .value = "subnet-1" },
        },
        ec2.DescribeNetworkAcls{ .network_acl_ids = &.{"acl-1"}, .filters = &.{.{ .name = "association.subnet-id", .values = &.{"subnet-1"} }}, .max_results = 5, .next_token = "abc" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeDhcpOptions" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "DhcpOptionsId.1", .value = "dopt-1" },
            .{ .name = "NextToken", .value = "abc" },
            .{ .name = "MaxResults", .value = "5" },
            .{ .name = "Filter.1.Name", .value = "tag-key" },
            .{ .name = "Filter.1.Value.1", .value = "castor:name" },
        },
        ec2.DescribeDhcpOptions{ .dhcp_options_ids = &.{"dopt-1"}, .filters = &.{.{ .name = "tag-key", .values = &.{"castor:name"} }}, .max_results = 5, .next_token = "abc" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeFlowLogs" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "Filter.1.Name", .value = "tag-key" },
            .{ .name = "Filter.1.Value.1", .value = "castor:name" },
            .{ .name = "FlowLogId.1", .value = "fl-1" },
            .{ .name = "MaxResults", .value = "5" },
            .{ .name = "NextToken", .value = "abc" },
        },
        ec2.DescribeFlowLogs{ .flow_log_ids = &.{"fl-1"}, .filter = &.{.{ .name = "tag-key", .values = &.{"castor:name"} }}, .max_results = 5, .next_token = "abc" },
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

test "network interfaces" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateNetworkInterface" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "network-interface" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
            .{ .name = "ClientToken", .value = "t1" },
            .{ .name = "SubnetId", .value = "subnet-1" },
            .{ .name = "Description", .value = "Router" },
            .{ .name = "PrivateIpAddress", .value = "10.0.0.10" },
            .{ .name = "SecurityGroupId.1", .value = "sg-1" },
            .{ .name = "SecurityGroupId.2", .value = "sg-2" },
        },
        ec2.CreateNetworkInterface{ .subnet_id = "subnet-1", .groups = &.{ "sg-1", "sg-2" }, .description = "Router", .private_ip_address = "10.0.0.10", .client_token = "t1", .tag_specifications = &.{.{ .resource_type = .@"network-interface", .tags = name_tag }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AttachNetworkInterface" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "NetworkInterfaceId", .value = "eni-1" },
            .{ .name = "InstanceId", .value = "i-1" },
            .{ .name = "DeviceIndex", .value = "1" },
        },
        ec2.AttachNetworkInterface{ .network_interface_id = "eni-1", .instance_id = "i-1", .device_index = 1 },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeNetworkInterfaces" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "NetworkInterfaceId.1", .value = "eni-1" },
            .{ .name = "Filter.1.Name", .value = "tag:Name" },
            .{ .name = "Filter.1.Value.1", .value = "web" },
        },
        ec2.DescribeNetworkInterfaces{ .network_interface_ids = &.{"eni-1"}, .filters = &.{.{ .name = "tag:Name", .values = &.{"web"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AssociateAddress" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "AllocationId", .value = "eipalloc-1" },
            .{ .name = "AllowReassociation", .value = "false" },
            .{ .name = "NetworkInterfaceId", .value = "eni-1" },
        },
        ec2.AssociateAddress{ .allocation_id = "eipalloc-1", .target = .{ .network_interface_id = "eni-1" }, .allow_reassociation = false },
    );
}

test "Elastic IP addresses and NAT gateways" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AllocateAddress" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "elastic-ip" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
        },
        ec2.AllocateAddress{ .tag_specifications = &.{.{ .resource_type = .@"elastic-ip", .tags = name_tag }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AssociateAddress" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "AllocationId", .value = "eipalloc-1" },
            .{ .name = "AllowReassociation", .value = "false" },
            .{ .name = "InstanceId", .value = "i-1" },
        },
        ec2.AssociateAddress{ .allocation_id = "eipalloc-1", .target = .{ .instance_id = "i-1" }, .allow_reassociation = false },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeAddresses" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "Filter.1.Name", .value = "tag:Name" },
            .{ .name = "Filter.1.Value.1", .value = "web" },
            .{ .name = "AllocationId.1", .value = "eipalloc-1" },
        },
        ec2.DescribeAddresses{ .allocation_ids = &.{"eipalloc-1"}, .filters = &.{.{ .name = "tag:Name", .values = &.{"web"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateNatGateway" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "AllocationId", .value = "eipalloc-1" },
            .{ .name = "ClientToken", .value = "t1" },
            .{ .name = "SubnetId", .value = "subnet-1" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "natgateway" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
        },
        ec2.CreateNatGateway{ .subnet_id = "subnet-1", .allocation_id = "eipalloc-1", .client_token = "t1", .tag_specifications = &.{.{ .resource_type = .natgateway, .tags = name_tag }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeNatGateways" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "Filter.1.Name", .value = "state" },
            .{ .name = "Filter.1.Value.1", .value = "pending" },
            .{ .name = "Filter.1.Value.2", .value = "available" },
            .{ .name = "MaxResults", .value = "5" },
            .{ .name = "NatGatewayId.1", .value = "nat-1" },
        },
        ec2.DescribeNatGateways{ .nat_gateway_ids = &.{"nat-1"}, .filter = &.{.{ .name = "state", .values = &.{ "pending", "available" } }}, .max_results = 5 },
    );
}

test "route tables" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateRouteTable" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "route-table" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
            .{ .name = "ClientToken", .value = "t1" },
            .{ .name = "VpcId", .value = "vpc-1" },
        },
        ec2.CreateRouteTable{ .vpc_id = "vpc-1", .client_token = "t1", .tag_specifications = &.{.{ .resource_type = .@"route-table", .tags = name_tag }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateRoute" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "RouteTableId", .value = "rtb-1" },
            .{ .name = "DestinationCidrBlock", .value = "0.0.0.0/0" },
            .{ .name = "GatewayId", .value = "igw-1" },
        },
        ec2.CreateRoute{ .route_table_id = "rtb-1", .destination_cidr_block = "0.0.0.0/0", .target = .{ .gateway_id = "igw-1" } },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateRoute" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "RouteTableId", .value = "rtb-1" },
            .{ .name = "DestinationCidrBlock", .value = "0.0.0.0/0" },
            .{ .name = "NatGatewayId", .value = "nat-1" },
        },
        ec2.CreateRoute{ .route_table_id = "rtb-1", .destination_cidr_block = "0.0.0.0/0", .target = .{ .nat_gateway_id = "nat-1" } },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AssociateRouteTable" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "SubnetId", .value = "subnet-1" },
            .{ .name = "RouteTableId", .value = "rtb-1" },
        },
        ec2.AssociateRouteTable{ .route_table_id = "rtb-1", .subnet_id = "subnet-1" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeRouteTables" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "RouteTableId.1", .value = "rtb-1" },
            .{ .name = "Filter.1.Name", .value = "vpc-id" },
            .{ .name = "Filter.1.Value.1", .value = "vpc-1" },
        },
        ec2.DescribeRouteTables{ .route_table_ids = &.{"rtb-1"}, .filters = &.{.{ .name = "vpc-id", .values = &.{"vpc-1"} }} },
    );
}

test "gateway endpoints" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateVpcEndpoint" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "VpcId", .value = "vpc-1" },
            .{ .name = "ServiceName", .value = "com.amazonaws.us-east-1.s3" },
            .{ .name = "RouteTableId.1", .value = "rtb-1" },
            .{ .name = "RouteTableId.2", .value = "rtb-2" },
            .{ .name = "ClientToken", .value = "t1" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "vpc-endpoint" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
        },
        ec2.CreateVpcEndpoint{ .vpc_id = "vpc-1", .service_name = "com.amazonaws.us-east-1.s3", .route_table_ids = &.{ "rtb-1", "rtb-2" }, .client_token = "t1", .tag_specifications = &.{.{ .resource_type = .@"vpc-endpoint", .tags = name_tag }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeVpcEndpoints" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "VpcEndpointId.1", .value = "vpce-1" },
            .{ .name = "Filter.1.Name", .value = "vpc-id" },
            .{ .name = "Filter.1.Value.1", .value = "vpc-1" },
        },
        ec2.DescribeVpcEndpoints{ .vpc_endpoint_ids = &.{"vpce-1"}, .filters = &.{.{ .name = "vpc-id", .values = &.{"vpc-1"} }} },
    );
}

test "security groups" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateSecurityGroup" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "GroupDescription", .value = "The web servers" },
            .{ .name = "GroupName", .value = "web" },
            .{ .name = "VpcId", .value = "vpc-1" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "security-group" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
        },
        ec2.CreateSecurityGroup{ .group_name = "web", .description = "The web servers", .vpc_id = "vpc-1", .tag_specifications = &.{.{ .resource_type = .@"security-group", .tags = name_tag }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AuthorizeSecurityGroupIngress" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "GroupId", .value = "sg-1" },
            .{ .name = "IpPermissions.1.IpProtocol", .value = "tcp" },
            .{ .name = "IpPermissions.1.FromPort", .value = "443" },
            .{ .name = "IpPermissions.1.ToPort", .value = "443" },
            .{ .name = "IpPermissions.1.IpRanges.1.Description", .value = "HTTPS" },
            .{ .name = "IpPermissions.1.IpRanges.1.CidrIp", .value = "0.0.0.0/0" },
            .{ .name = "IpPermissions.2.IpProtocol", .value = "tcp" },
            .{ .name = "IpPermissions.2.FromPort", .value = "22" },
            .{ .name = "IpPermissions.2.ToPort", .value = "22" },
            .{ .name = "IpPermissions.2.Groups.1.GroupId", .value = "sg-2" },
        },
        ec2.AuthorizeSecurityGroupIngress{ .group_id = "sg-1", .ip_permissions = &.{ .{ .ip_protocol = "tcp", .from_port = 443, .to_port = 443, .peers = .{ .ip_ranges = &.{.{ .cidr_ip = "0.0.0.0/0", .description = "HTTPS" }} } }, .{ .ip_protocol = "tcp", .from_port = 22, .to_port = 22, .peers = .{ .user_id_group_pairs = &.{.{ .group_id = "sg-2" }} } } } },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AuthorizeSecurityGroupEgress" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "GroupId", .value = "sg-1" },
            .{ .name = "IpPermissions.1.IpProtocol", .value = "-1" },
            .{ .name = "IpPermissions.1.IpRanges.1.CidrIp", .value = "0.0.0.0/0" },
        },
        ec2.AuthorizeSecurityGroupEgress{ .group_id = "sg-1", .ip_permissions = &.{.{ .ip_protocol = "-1", .peers = .{ .ip_ranges = &.{.{ .cidr_ip = "0.0.0.0/0" }} } }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeSecurityGroups" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "GroupId.1", .value = "sg-1" },
            .{ .name = "GroupName.1", .value = "web" },
            .{ .name = "Filter.1.Name", .value = "vpc-id" },
            .{ .name = "Filter.1.Value.1", .value = "vpc-1" },
        },
        ec2.DescribeSecurityGroups{ .group_ids = &.{"sg-1"}, .group_names = &.{"web"}, .filters = &.{.{ .name = "vpc-id", .values = &.{"vpc-1"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeSecurityGroupRules" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "Filter.1.Name", .value = "group-id" },
            .{ .name = "Filter.1.Value.1", .value = "sg-1" },
            .{ .name = "SecurityGroupRuleId.1", .value = "sgr-1" },
        },
        ec2.DescribeSecurityGroupRules{ .security_group_rule_ids = &.{"sgr-1"}, .filters = &.{.{ .name = "group-id", .values = &.{"sg-1"} }} },
    );
}
