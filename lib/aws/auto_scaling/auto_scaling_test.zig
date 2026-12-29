//! Compares the body of each request with the parameters that botocore 1.45.9 writes.
const expect_body = @import("../test_body.zig").expect_body;
const auto_scaling = @import("auto_scaling.zig");

test "CreateAutoScalingGroup" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateAutoScalingGroup" },
            .{ .name = "Version", .value = "2011-01-01" },
            .{ .name = "AutoScalingGroupName", .value = "web" },
            .{ .name = "LaunchTemplate.LaunchTemplateId", .value = "lt-1" },
            .{ .name = "LaunchTemplate.Version", .value = "3" },
            .{ .name = "MinSize", .value = "1" },
            .{ .name = "MaxSize", .value = "3" },
            .{ .name = "DesiredCapacity", .value = "2" },
            .{ .name = "TargetGroupARNs.member.1", .value = "arn:tg" },
            .{ .name = "HealthCheckType", .value = "ELB" },
            .{ .name = "HealthCheckGracePeriod", .value = "60" },
            .{ .name = "VPCZoneIdentifier", .value = "subnet-1,subnet-2" },
            .{ .name = "Tags.member.1.Key", .value = "Name" },
            .{ .name = "Tags.member.1.Value", .value = "web" },
            .{ .name = "Tags.member.1.PropagateAtLaunch", .value = "true" },
        },
        auto_scaling.CreateAutoScalingGroup{ .auto_scaling_group_name = "web", .launch_template = .{ .launch_template_id = "lt-1", .version = "3" }, .min_size = 1, .max_size = 3, .desired_capacity = 2, .target_group_arns = &.{"arn:tg"}, .health_check_type = "ELB", .health_check_grace_period = 60, .vpc_zone_identifier = "subnet-1,subnet-2", .tags = &.{.{ .key = "Name", .value = "web", .propagate_at_launch = true }} },
    );
}

test "the requests that read" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeAutoScalingGroups" },
            .{ .name = "Version", .value = "2011-01-01" },
            .{ .name = "AutoScalingGroupNames.member.1", .value = "web" },
            .{ .name = "MaxRecords", .value = "100" },
            .{ .name = "Filters.member.1.Name", .value = "tag:Name" },
            .{ .name = "Filters.member.1.Values.member.1", .value = "web" },
        },
        auto_scaling.DescribeAutoScalingGroups{ .auto_scaling_group_names = &.{"web"}, .filters = &.{.{ .name = "tag:Name", .values = &.{"web"} }}, .max_records = 100 },
    );
}
