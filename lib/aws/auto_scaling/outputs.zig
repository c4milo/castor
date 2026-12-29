//! The answers, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
const xml = @import("stdx").encoding.xml;

pub const AutoScalingGroupsType = struct {
    auto_scaling_groups: []const AutoScalingGroup,
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .auto_scaling_groups = .{ .item_name = "member" },
    };
};

pub const AutoScalingGroup = struct {
    auto_scaling_group_name: []const u8,
    auto_scaling_group_arn: ?[]const u8 = null,
    launch_template: ?LaunchTemplateSpecification = null,
    min_size: i32,
    max_size: i32,
    desired_capacity: i32,
    target_group_arns: []const []const u8 = &.{},
    health_check_type: []const u8,
    health_check_grace_period: ?i32 = null,
    instances: []const Instance = &.{},
    vpc_zone_identifier: ?[]const u8 = null,
    status: ?[]const u8 = null,
    tags: []const TagDescription = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .auto_scaling_group_arn = .{ .name = "AutoScalingGroupARN" },
        .target_group_arns = .{ .name = "TargetGroupARNs", .item_name = "member" },
        .instances = .{ .item_name = "member" },
        .vpc_zone_identifier = .{ .name = "VPCZoneIdentifier" },
        .tags = .{ .item_name = "member" },
    };
};

pub const LaunchTemplateSpecification = struct {
    launch_template_id: ?[]const u8 = null,
    launch_template_name: ?[]const u8 = null,
    version: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
};

pub const Instance = struct {
    instance_id: []const u8,
    lifecycle_state: []const u8,
    health_status: []const u8,

    pub const xml_name_style = .pascal_case;
};

pub const TagDescription = struct {
    resource_id: ?[]const u8 = null,
    resource_type: ?[]const u8 = null,
    key: ?[]const u8 = null,
    value: ?[]const u8 = null,
    propagate_at_launch: ?bool = null,

    pub const xml_name_style = .pascal_case;
};
