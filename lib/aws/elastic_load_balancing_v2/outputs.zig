//! The answers, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
const xml = @import("stdx").encoding.xml;

pub const CreateListenerOutput = struct {
    listeners: []const Listener = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .listeners = .{ .item_name = "member" },
    };
    pub const not_empty = .{"listeners"};
};

pub const CreateLoadBalancerOutput = struct {
    load_balancers: []const LoadBalancer = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .load_balancers = .{ .item_name = "member" },
    };
    pub const not_empty = .{"load_balancers"};
};

pub const CreateTargetGroupOutput = struct {
    target_groups: []const TargetGroup = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .target_groups = .{ .item_name = "member" },
    };
    pub const not_empty = .{"target_groups"};
};

pub const DescribeListenersOutput = struct {
    listeners: []const Listener = &.{},
    next_marker: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .listeners = .{ .item_name = "member" },
    };
};

pub const DescribeLoadBalancerAttributesOutput = struct {
    attributes: []const LoadBalancerAttribute = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .attributes = .{ .item_name = "member" },
    };
};

pub const DescribeLoadBalancersOutput = struct {
    load_balancers: []const LoadBalancer = &.{},
    next_marker: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .load_balancers = .{ .item_name = "member" },
    };
};

pub const DescribeTagsOutput = struct {
    tag_descriptions: []const TagDescription = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tag_descriptions = .{ .item_name = "member" },
    };
};

pub const DescribeTargetGroupAttributesOutput = struct {
    attributes: []const TargetGroupAttribute = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .attributes = .{ .item_name = "member" },
    };
};

pub const DescribeTargetGroupsOutput = struct {
    target_groups: []const TargetGroup = &.{},
    next_marker: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .target_groups = .{ .item_name = "member" },
    };
};

pub const DescribeTargetHealthOutput = struct {
    target_health_descriptions: []const TargetHealthDescription = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .target_health_descriptions = .{ .item_name = "member" },
    };
};

pub const ModifyLoadBalancerAttributesOutput = struct {
    attributes: []const LoadBalancerAttribute = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .attributes = .{ .item_name = "member" },
    };
};

pub const ModifyTargetGroupAttributesOutput = struct {
    attributes: []const TargetGroupAttribute = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .attributes = .{ .item_name = "member" },
    };
};

pub const Listener = struct {
    listener_arn: []const u8,
    load_balancer_arn: ?[]const u8 = null,
    port: ?i32 = null,
    protocol: ?[]const u8 = null,
    default_actions: []const Action = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .default_actions = .{ .item_name = "member" },
    };
};

pub const LoadBalancer = struct {
    load_balancer_arn: []const u8,
    dns_name: ?[]const u8 = null,
    canonical_hosted_zone_id: ?[]const u8 = null,
    load_balancer_name: ?[]const u8 = null,
    scheme: ?[]const u8 = null,
    vpc_id: ?[]const u8 = null,
    state: LoadBalancerState,
    type: ?[]const u8 = null,
    availability_zones: []const AvailabilityZone = &.{},
    security_groups: []const []const u8 = &.{},
    ip_address_type: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .dns_name = .{ .name = "DNSName" },
        .availability_zones = .{ .item_name = "member" },
        .security_groups = .{ .item_name = "member" },
    };
};

pub const TargetGroup = struct {
    target_group_arn: []const u8,
    target_group_name: ?[]const u8 = null,
    protocol: ?[]const u8 = null,
    port: ?i32 = null,
    vpc_id: ?[]const u8 = null,
    health_check_protocol: ?[]const u8 = null,
    health_check_port: ?[]const u8 = null,
    health_check_enabled: ?bool = null,
    health_check_interval_seconds: ?i32 = null,
    health_check_timeout_seconds: ?i32 = null,
    healthy_threshold_count: ?i32 = null,
    unhealthy_threshold_count: ?i32 = null,
    health_check_path: ?[]const u8 = null,
    load_balancer_arns: []const []const u8 = &.{},
    target_type: ?[]const u8 = null,
    ip_address_type: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .load_balancer_arns = .{ .item_name = "member" },
    };
};

pub const LoadBalancerAttribute = struct {
    key: ?[]const u8 = null,
    value: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
};

pub const TagDescription = struct {
    resource_arn: []const u8,
    tags: []const Tag = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .item_name = "member" },
    };
};

pub const TargetGroupAttribute = struct {
    key: ?[]const u8 = null,
    value: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
};

pub const TargetHealthDescription = struct {
    target: TargetDescription,
    target_health: TargetHealth,

    pub const xml_name_style = .pascal_case;
};

pub const Action = struct {
    type: []const u8,
    target_group_arn: ?[]const u8 = null,
    forward_config: ?ForwardActionConfig = null,

    pub const xml_name_style = .pascal_case;
};

pub const LoadBalancerState = struct {
    code: []const u8,
    reason: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
};

pub const AvailabilityZone = struct {
    zone_name: ?[]const u8 = null,
    subnet_id: []const u8,
    load_balancer_addresses: []const LoadBalancerAddress = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .load_balancer_addresses = .{ .item_name = "member" },
    };
};

pub const Tag = struct {
    key: []const u8,
    value: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
};

pub const TargetDescription = struct {
    id: []const u8,
    port: ?i32 = null,

    pub const xml_name_style = .pascal_case;
};

pub const TargetHealth = struct {
    state: []const u8,
    reason: ?[]const u8 = null,
    description: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
};

pub const ForwardActionConfig = struct {
    target_groups: []const TargetGroupTuple = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .target_groups = .{ .item_name = "member" },
    };
};

pub const LoadBalancerAddress = struct {
    ip_address: ?[]const u8 = null,
    allocation_id: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
};

pub const TargetGroupTuple = struct {
    target_group_arn: ?[]const u8 = null,
    weight: ?i32 = null,

    pub const xml_name_style = .pascal_case;
};
