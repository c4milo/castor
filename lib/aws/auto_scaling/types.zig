//! The requests, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
const outputs = @import("outputs.zig");

pub const service_metadata = struct {
    /// The first part of the host. It is also the name of the service in a signature.
    pub const endpoint_prefix = "autoscaling";
    pub const api_version = "2011-01-01";
    /// The word before the number of a list element, as in `Tags.member.1.Key`.
    pub const list_member_name: ?[]const u8 = "member";
};

pub const CreateAutoScalingGroup = struct {
    auto_scaling_group_name: []const u8,
    launch_configuration_name: ?[]const u8 = null,
    launch_template: ?LaunchTemplateSpecification = null,
    instance_id: ?[]const u8 = null,
    min_size: i32,
    max_size: i32,
    desired_capacity: ?i32 = null,
    default_cooldown: ?i32 = null,
    availability_zones: []const []const u8 = &.{},
    availability_zone_ids: []const []const u8 = &.{},
    load_balancer_names: []const []const u8 = &.{},
    target_group_arns: []const []const u8 = &.{},
    health_check_type: ?[]const u8 = null,
    health_check_grace_period: ?i32 = null,
    placement_group: ?[]const u8 = null,
    vpc_zone_identifier: ?[]const u8 = null,
    termination_policies: []const []const u8 = &.{},
    new_instances_protected_from_scale_in: ?bool = null,
    capacity_rebalance: ?bool = null,
    lifecycle_hook_specification_list: []const LifecycleHookSpecification = &.{},
    deletion_protection: ?DeletionProtection = null,
    tags: []const Tag = &.{},
    service_linked_role_arn: ?[]const u8 = null,
    max_instance_lifetime: ?i32 = null,
    context: ?[]const u8 = null,
    desired_capacity_type: ?[]const u8 = null,
    default_instance_warmup: ?i32 = null,
    traffic_sources: []const TrafficSourceIdentifier = &.{},
    instance_maintenance_policy: ?InstanceMaintenancePolicy = null,
    availability_zone_distribution: ?AvailabilityZoneDistribution = null,
    availability_zone_impairment_policy: ?AvailabilityZoneImpairmentPolicy = null,
    skip_zonal_shift_validation: ?bool = null,
    capacity_reservation_specification: ?CapacityReservationSpecification = null,
    instance_lifecycle_policy: ?InstanceLifecyclePolicy = null,
    operator: ?Operator = null,

    pub const query_names = .{
        .target_group_arns = "TargetGroupARNs",
        .vpc_zone_identifier = "VPCZoneIdentifier",
        .service_linked_role_arn = "ServiceLinkedRoleARN",
    };

    pub const constraints = .{
        .auto_scaling_group_name = .{ .min = 1, .max = 255 },
        .launch_configuration_name = .{ .min = 1, .max = 255 },
        .instance_id = .{ .min = 1, .max = 19 },
        .availability_zones = .{ .element = .{ .min = 1, .max = 255 } },
        .availability_zone_ids = .{ .element = .{ .min = 1, .max = 255 } },
        .load_balancer_names = .{ .element = .{ .min = 1, .max = 255 } },
        .target_group_arns = .{ .element = .{ .min = 1, .max = 511 } },
        .health_check_type = .{ .min = 1, .max = 32 },
        .placement_group = .{ .min = 1, .max = 255 },
        .vpc_zone_identifier = .{ .min = 1, .max = 5000 },
        .termination_policies = .{ .element = .{ .min = 1, .max = 1600 } },
        .service_linked_role_arn = .{ .min = 1, .max = 1600 },
        .desired_capacity_type = .{ .min = 1, .max = 255 },
    };

    pub const service = service_metadata;
    pub const action = "CreateAutoScalingGroup";
    pub const Output = void;
};

pub const DescribeAutoScalingGroups = struct {
    auto_scaling_group_names: []const []const u8 = &.{},
    include_instances: ?bool = null,
    include_managed_resources: ?bool = null,
    next_token: ?[]const u8 = null,
    max_records: ?i32 = null,
    filters: []const Filter = &.{},

    pub const constraints = .{
        .auto_scaling_group_names = .{ .element = .{ .min = 1, .max = 255 } },
    };

    pub const service = service_metadata;
    pub const action = "DescribeAutoScalingGroups";
    pub const Output = outputs.AutoScalingGroupsType;
};

pub const LaunchTemplateSpecification = struct {
    launch_template_id: ?[]const u8 = null,
    launch_template_name: ?[]const u8 = null,
    version: ?[]const u8 = null,

    pub const constraints = .{
        .launch_template_id = .{ .min = 1, .max = 255 },
        .launch_template_name = .{ .min = 3, .max = 128 },
        .version = .{ .min = 1, .max = 255 },
    };
};

pub const LifecycleHookSpecification = struct {
    lifecycle_hook_name: []const u8,
    lifecycle_transition: []const u8,
    notification_metadata: ?[]const u8 = null,
    heartbeat_timeout: ?i32 = null,
    default_result: ?[]const u8 = null,
    notification_target_arn: ?[]const u8 = null,
    role_arn: ?[]const u8 = null,

    pub const query_names = .{
        .notification_target_arn = "NotificationTargetARN",
        .role_arn = "RoleARN",
    };

    pub const constraints = .{
        .lifecycle_hook_name = .{ .min = 1, .max = 255 },
        .notification_metadata = .{ .min = 1, .max = 4000 },
        .notification_target_arn = .{ .min = 0, .max = 255 },
        .role_arn = .{ .min = 1, .max = 255 },
    };
};

pub const DeletionProtection = enum {
    none,
    @"prevent-force-deletion",
    @"prevent-all-deletion",
};

pub const Tag = struct {
    resource_id: ?[]const u8 = null,
    resource_type: ?[]const u8 = null,
    key: []const u8,
    value: ?[]const u8 = null,
    propagate_at_launch: ?bool = null,

    pub const constraints = .{
        .key = .{ .min = 1, .max = 128 },
        .value = .{ .min = 0, .max = 256 },
    };
};

pub const TrafficSourceIdentifier = struct {
    identifier: []const u8,
    type: ?[]const u8 = null,

    pub const constraints = .{
        .identifier = .{ .min = 1, .max = 511 },
        .type = .{ .min = 1, .max = 511 },
    };
};

pub const InstanceMaintenancePolicy = struct {
    min_healthy_percentage: ?i32 = null,
    max_healthy_percentage: ?i32 = null,

    pub const constraints = .{
        .min_healthy_percentage = .{ .min = -1, .max = 100 },
        .max_healthy_percentage = .{ .min = -1, .max = 200 },
    };
};

pub const AvailabilityZoneDistribution = struct {
    capacity_distribution_strategy: ?CapacityDistributionStrategy = null,
};

pub const AvailabilityZoneImpairmentPolicy = struct {
    zonal_shift_enabled: ?bool = null,
    impaired_zone_health_check_behavior: ?ImpairedZoneHealthCheckBehavior = null,
};

pub const CapacityReservationSpecification = struct {
    capacity_reservation_preference: ?CapacityReservationPreference = null,
    capacity_reservation_target: ?CapacityReservationTarget = null,
};

pub const InstanceLifecyclePolicy = struct {
    retention_triggers: ?RetentionTriggers = null,
};

pub const Operator = struct {
    principal: []const u8,

    pub const constraints = .{
        .principal = .{ .min = 1, .max = 128 },
    };
};

pub const Filter = struct {
    name: []const u8,
    values: []const []const u8,
};

pub const CapacityDistributionStrategy = enum {
    @"balanced-only",
    @"balanced-best-effort",
    @"reservations-then-balanced",
};

pub const ImpairedZoneHealthCheckBehavior = enum {
    ReplaceUnhealthy,
    IgnoreUnhealthy,
};

pub const CapacityReservationPreference = enum {
    @"capacity-reservations-only",
    @"capacity-reservations-first",
    none,
    default,
};

pub const CapacityReservationTarget = struct {
    capacity_reservation_ids: []const []const u8 = &.{},
    capacity_reservation_resource_group_arns: []const []const u8 = &.{},

    pub const constraints = .{
        .capacity_reservation_ids = .{ .element = .{ .min = 1, .max = 255 } },
        .capacity_reservation_resource_group_arns = .{ .element = .{ .min = 1, .max = 1600 } },
    };
};

pub const RetentionTriggers = struct {
    terminate_hook_abandon: ?RetentionAction = null,
};

pub const RetentionAction = enum {
    retain,
    terminate,
};
