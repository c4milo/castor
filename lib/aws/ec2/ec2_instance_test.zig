//! Compares the body of each request for instances and volumes with the parameters that botocore 1.45.9 writes.
const ec2 = @import("ec2.zig");
const expect_body = @import("../test_body.zig").expect_body;

const name_tag: []const ec2.Tag = &.{.{ .key = "Name", .value = "web" }};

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

test "launch templates" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateLaunchTemplate" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "ClientToken", .value = "t1" },
            .{ .name = "LaunchTemplateName", .value = "web" },
            .{ .name = "LaunchTemplateData.IamInstanceProfile.Name", .value = "web" },
            .{ .name = "LaunchTemplateData.ImageId", .value = "ami-1" },
            .{ .name = "LaunchTemplateData.InstanceType", .value = "m7a.large" },
            .{ .name = "LaunchTemplateData.UserData", .value = "IyEvYmluL3NoCmVjaG8gaGk=" },
            .{ .name = "LaunchTemplateData.TagSpecification.1.ResourceType", .value = "instance" },
            .{ .name = "LaunchTemplateData.TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "LaunchTemplateData.TagSpecification.1.Tag.1.Value", .value = "web" },
            .{ .name = "LaunchTemplateData.SecurityGroupId.1", .value = "sg-1" },
            .{ .name = "LaunchTemplateData.MetadataOptions.HttpTokens", .value = "required" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "launch-template" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
        },
        ec2.CreateLaunchTemplate{ .launch_template_name = "web", .client_token = "t1", .launch_template_data = .{ .image_id = "ami-1", .instance_type = "m7a.large", .security_group_ids = &.{"sg-1"}, .iam_instance_profile = .{ .name = "web" }, .user_data = .{ .bytes = "#!/bin/sh\necho hi" }, .tag_specifications = &.{.{ .resource_type = .instance, .tags = name_tag }}, .metadata_options = .{ .http_tokens = .required } }, .tag_specifications = &.{.{ .resource_type = .@"launch-template", .tags = name_tag }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateLaunchTemplateVersion" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "ClientToken", .value = "t2" },
            .{ .name = "LaunchTemplateId", .value = "lt-1" },
            .{ .name = "LaunchTemplateData.ImageId", .value = "ami-2" },
            .{ .name = "LaunchTemplateData.InstanceType", .value = "m7a.large" },
            .{ .name = "LaunchTemplateData.SecurityGroupId.1", .value = "sg-1" },
            .{ .name = "LaunchTemplateData.SecurityGroupId.2", .value = "sg-2" },
            .{ .name = "LaunchTemplateData.MetadataOptions.HttpTokens", .value = "required" },
        },
        ec2.CreateLaunchTemplateVersion{ .launch_template_id = "lt-1", .client_token = "t2", .launch_template_data = .{ .image_id = "ami-2", .instance_type = "m7a.large", .security_group_ids = &.{ "sg-1", "sg-2" }, .metadata_options = .{ .http_tokens = .required } } },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeLaunchTemplates" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "LaunchTemplateId.1", .value = "lt-1" },
            .{ .name = "LaunchTemplateName.1", .value = "web" },
            .{ .name = "Filter.1.Name", .value = "tag:Name" },
            .{ .name = "Filter.1.Value.1", .value = "web" },
        },
        ec2.DescribeLaunchTemplates{ .launch_template_ids = &.{"lt-1"}, .launch_template_names = &.{"web"}, .filters = &.{.{ .name = "tag:Name", .values = &.{"web"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeLaunchTemplateVersions" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "LaunchTemplateId", .value = "lt-1" },
            .{ .name = "LaunchTemplateVersion.1", .value = "$Latest" },
            .{ .name = "LaunchTemplateVersion.2", .value = "$Default" },
        },
        ec2.DescribeLaunchTemplateVersions{ .launch_template_id = "lt-1", .versions = &.{ "$Latest", "$Default" } },
    );
}

test "instances" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "RunInstances" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "ImageId", .value = "ami-1" },
            .{ .name = "InstanceType", .value = "m7a.large" },
            .{ .name = "MaxCount", .value = "1" },
            .{ .name = "MinCount", .value = "1" },
            .{ .name = "SecurityGroupId.1", .value = "sg-1" },
            .{ .name = "SecurityGroupId.2", .value = "sg-2" },
            .{ .name = "SubnetId", .value = "subnet-1" },
            .{ .name = "UserData", .value = "IyEvYmluL3NoCmVjaG8gaGk=" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "instance" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
            .{ .name = "TagSpecification.2.ResourceType", .value = "volume" },
            .{ .name = "TagSpecification.2.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.2.Tag.1.Value", .value = "web" },
            .{ .name = "MetadataOptions.HttpTokens", .value = "required" },
            .{ .name = "DisableApiTermination", .value = "true" },
            .{ .name = "ClientToken", .value = "t1" },
            .{ .name = "IamInstanceProfile.Name", .value = "web" },
        },
        ec2.RunInstances{ .image_id = "ami-1", .instance_type = "m7a.large", .min_count = 1, .max_count = 1, .subnet_id = "subnet-1", .security_group_ids = &.{ "sg-1", "sg-2" }, .iam_instance_profile = .{ .name = "web" }, .user_data = .{ .bytes = "#!/bin/sh\necho hi" }, .metadata_options = .{ .http_tokens = .required }, .disable_api_termination = true, .client_token = "t1", .tag_specifications = &.{ .{ .resource_type = .instance, .tags = name_tag }, .{ .resource_type = .volume, .tags = name_tag } } },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeInstances" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "InstanceId.1", .value = "i-1" },
            .{ .name = "Filter.1.Name", .value = "instance-state-name" },
            .{ .name = "Filter.1.Value.1", .value = "running" },
        },
        ec2.DescribeInstances{ .instance_ids = &.{"i-1"}, .filters = &.{.{ .name = "instance-state-name", .values = &.{"running"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeInstanceAttribute" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "InstanceId", .value = "i-1" },
            .{ .name = "Attribute", .value = "userData" },
        },
        ec2.DescribeInstanceAttribute{ .instance_id = "i-1", .attribute = .userData },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeInstanceTypes" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "InstanceType.1", .value = "m7a.large" },
        },
        ec2.DescribeInstanceTypes{ .instance_types = &.{"m7a.large"} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeImages" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "ExecutableBy.1", .value = "all" },
            .{ .name = "ImageId.1", .value = "ami-1" },
            .{ .name = "Owner.1", .value = "self" },
            .{ .name = "Filter.1.Name", .value = "state" },
            .{ .name = "Filter.1.Value.1", .value = "available" },
        },
        ec2.DescribeImages{ .image_ids = &.{"ami-1"}, .owners = &.{"self"}, .executable_users = &.{"all"}, .filters = &.{.{ .name = "state", .values = &.{"available"} }} },
    );
}

test "volumes" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateVolume" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "AvailabilityZone", .value = "us-east-1a" },
            .{ .name = "Encrypted", .value = "true" },
            .{ .name = "Iops", .value = "6000" },
            .{ .name = "Size", .value = "100" },
            .{ .name = "VolumeType", .value = "gp3" },
            .{ .name = "TagSpecification.1.ResourceType", .value = "volume" },
            .{ .name = "TagSpecification.1.Tag.1.Key", .value = "Name" },
            .{ .name = "TagSpecification.1.Tag.1.Value", .value = "web" },
            .{ .name = "Throughput", .value = "500" },
            .{ .name = "ClientToken", .value = "t1" },
        },
        ec2.CreateVolume{ .availability_zone = "us-east-1a", .size = 100, .volume_type = .gp3, .iops = 6000, .throughput = 500, .encrypted = true, .client_token = "t1", .tag_specifications = &.{.{ .resource_type = .volume, .tags = name_tag }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AttachVolume" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "Device", .value = "/dev/sdf" },
            .{ .name = "InstanceId", .value = "i-1" },
            .{ .name = "VolumeId", .value = "vol-1" },
        },
        ec2.AttachVolume{ .volume_id = "vol-1", .instance_id = "i-1", .device = "/dev/sdf" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeVolumes" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "VolumeId.1", .value = "vol-1" },
            .{ .name = "Filter.1.Name", .value = "attachment.instance-id" },
            .{ .name = "Filter.1.Value.1", .value = "i-1" },
        },
        ec2.DescribeVolumes{ .volume_ids = &.{"vol-1"}, .filters = &.{.{ .name = "attachment.instance-id", .values = &.{"i-1"} }} },
    );
}
