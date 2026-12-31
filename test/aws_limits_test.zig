//! Compares castor's limits with those of the types of AWS's models that this file names. A looser limit would let through a
//! value that AWS refuses.
const std = @import("std");
const limits = @import("limits");
const auto_scaling = @import("auto_scaling_types");
const elastic_load_balancing_v2 = @import("elastic_load_balancing_v2_types");
const iam = @import("iam_types");

/// For a field that castor does not send, whose value castor or AWS chooses, or for which the model has only a minimum.
const unused = {};

/// `own` has an entry for each limit of `Type`: castor's largest number, its range, or `unused`.
fn expect_within(comptime Type: type, comptime own: anytype) !void {
    inline for (@typeInfo(@TypeOf(Type.constraints)).@"struct".fields) |field| {
        if (!@hasField(@TypeOf(own), field.name)) @compileError(@typeName(Type) ++ " has a limit for " ++ field.name ++ ", and the test does not");
        errdefer std.debug.print("{s} of {s}\n", .{ field.name, @typeName(Type) });
        try expect_one_within(@field(Type.constraints, field.name), @field(own, field.name));
    }
}

fn expect_one_within(model: anytype, own: anytype) !void {
    if (@TypeOf(own) == void) return;
    if (@TypeOf(own) != limits.Range) return std.testing.expect(own <= model.max);
    if (@hasField(@TypeOf(model), "min")) try std.testing.expect(own.min >= model.min);
    try std.testing.expect(own.max <= model.max);
}

const tag = .{ .key = limits.tag_key_characters_max, .value = limits.tag_value_characters_max };

test "IAM" {
    try expect_within(iam.CreateRole, .{
        .path = limits.iam_path_characters_max,
        .role_name = limits.role_name_characters_max,
        .assume_role_policy_document = limits.assume_role_policy_characters_max,
        .description = limits.iam_description_characters_max,
        .max_session_duration = limits.role_session_duration_seconds,
        .max_signin_session_duration = unused,
        .permissions_boundary = unused,
        .tags = limits.tags_max,
    });
    try expect_within(iam.CreatePolicy, .{
        .policy_name = limits.iam_name_characters_max,
        .path = limits.iam_path_characters_max,
        .policy_document = limits.managed_policy_characters_max,
        .description = limits.iam_description_characters_max,
        .tags = unused,
    });
    try expect_within(iam.PutRolePolicy, .{
        .role_name = limits.role_name_characters_max,
        .policy_name = limits.iam_name_characters_max,
        .policy_document = limits.role_policies_characters_max,
    });
    try expect_within(iam.CreateInstanceProfile, .{ .instance_profile_name = limits.iam_name_characters_max, .path = limits.iam_path_characters_max, .tags = unused });
    try expect_within(iam.Tag, tag);
}

test "Elastic Load Balancing v2" {
    try expect_within(elastic_load_balancing_v2.CreateTargetGroup, .{
        .port = limits.port,
        .health_check_path = limits.health_check_path_characters_max,
        .health_check_interval_seconds = limits.health_check_interval_seconds,
        .health_check_timeout_seconds = limits.health_check_timeout_seconds,
        .healthy_threshold_count = limits.health_check_threshold_count,
        .unhealthy_threshold_count = limits.health_check_threshold_count,
        .tags = unused,
        .target_control_port = unused,
    });
    try expect_within(elastic_load_balancing_v2.CreateListener, .{ .port = limits.port, .tags = unused });
    try expect_within(elastic_load_balancing_v2.ModifyLoadBalancerAttributes, .{ .attributes = limits.load_balancer_attributes_max });
    try expect_within(elastic_load_balancing_v2.LoadBalancerAttribute, .{ .key = limits.attribute_key_characters_max, .value = limits.attribute_value_characters_max });
    try expect_within(elastic_load_balancing_v2.TargetGroupAttribute, .{ .key = limits.attribute_key_characters_max });
    try expect_within(elastic_load_balancing_v2.Tag, tag);
}

test "Amazon EC2 Auto Scaling" {
    try expect_within(auto_scaling.CreateAutoScalingGroup, .{
        .auto_scaling_group_name = limits.auto_scaling_group_name_characters_max,
        .launch_configuration_name = unused,
        .instance_id = unused,
        .availability_zones = unused,
        .availability_zone_ids = unused,
        .load_balancer_names = unused,
        .target_group_arns = unused,
        .termination_policies = unused,
        .health_check_type = unused,
        .placement_group = unused,
        .vpc_zone_identifier = limits.auto_scaling_group_subnets_max * "subnet-0123456789abcdef0,".len - 1,
        .service_linked_role_arn = unused,
        .desired_capacity_type = unused,
    });
    try expect_within(auto_scaling.LaunchTemplateSpecification, .{
        .launch_template_id = unused,
        .launch_template_name = limits.Range{ .min = limits.launch_template_name_characters_min, .max = limits.launch_template_name_characters_max },
        .version = unused,
    });
    try expect_within(auto_scaling.Tag, tag);
}
