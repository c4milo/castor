//! Machines that AWS starts and replaces by itself: `aws_launch_template` and `aws_auto_scaling_group`.
const alondra = @import("alondra");
const iam = @import("iam.zig");
const instance = @import("instance.zig");
const limits = @import("../limits.zig");
const load_balancer = @import("load_balancer.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const scope_module = @import("scope.zig");
const security_group = @import("security_group.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// What AWS allows in the name of a launch template, besides letters and digits.
const template_name_characters = "().-/_";

/// What tells AWS that a machine is broken: its own checks, or those of the load balancer too.
pub const HealthCheckType = enum { EC2, ELB };

/// AWS::EC2::LaunchTemplate
pub const LaunchTemplate = struct {
    name: []const u8,
    region: Handle(location.AwsRegion),
    image_id: []const u8,
    instance_type: []const u8,
    security_groups: []const Handle(security_group.SecurityGroup),
    iam_instance_profile: ?Handle(iam.IamInstanceProfile) = null,
    /// Anybody who may read the template can read it, so it must hold no secret.
    user_data: ?[]const u8 = null,
    tags: Tags = scope_module.no_tags,

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "security_groups";

    pub fn check(template: LaunchTemplate, scope: Scope) Error!void {
        if (template.name.len < limits.launch_template_name_characters_min) return scope.refuse("name", "AWS needs {d} characters or more", .{limits.launch_template_name_characters_min});
        try scope.check_name("name", template.name, limits.launch_template_name_characters_max, template_name_characters);
        try scope.check_tags(template.tags);
        try instance.check_machine(scope, template);
        try scope.check_same_place(template, "security_groups", template.security_groups[0]);
        try scope.check_list_in_vpc(template, "security_groups", template.security_groups);
    }
};

/// AWS::AutoScaling::AutoScalingGroup. castor does not declare the machines of the group, and never touches them.
pub const AutoScalingGroup = struct {
    name: []const u8,
    launch_template: Handle(LaunchTemplate),
    subnets: []const Handle(network.Subnet),
    min_size: u32,
    max_size: u32,
    /// Null means that the group starts with `min_size` machines.
    desired_capacity: ?u32 = null,
    target_groups: []const Handle(load_balancer.TargetGroup) = &.{},
    health_check_type: HealthCheckType = .EC2,
    /// The seconds that a new machine has before the first check.
    health_check_grace_period: ?u32 = null,
    /// AWS copies them to each new machine.
    tags: Tags = scope_module.no_tags,

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "launch_template";

    pub fn check(group: AutoScalingGroup, scope: Scope) Error!void {
        try scope.check_text("name", group.name, limits.auto_scaling_group_name_characters_max);
        try check_name_characters(scope, group.name);
        try scope.check_tags(group.tags);
        try group.check_sizes(scope);
        if (group.subnets.len == 0) return scope.refuse("subnets", "the group needs a subnet", .{});
        // The machines get the security groups of the template, so both must be in one VPC.
        try scope.check_list_in_vpc(group, "subnets", group.subnets);
        try group.check_target_groups(scope);
    }

    fn check_sizes(group: AutoScalingGroup, scope: Scope) Error!void {
        if (group.min_size > group.max_size) return scope.fail("min_size {d} is more than max_size {d}", .{ group.min_size, group.max_size });
        const desired = group.desired_capacity orelse return;
        if (desired < group.min_size or desired > group.max_size) return scope.refuse("desired_capacity", "{d} is not between min_size {d} and max_size {d}", .{ desired, group.min_size, group.max_size });
    }

    fn check_target_groups(group: AutoScalingGroup, scope: Scope) Error!void {
        if (group.health_check_type == .ELB and group.target_groups.len == 0) return scope.refuse("health_check_type", "\"ELB\" needs target_groups", .{});
        try scope.check_list_in_vpc(group, "target_groups", group.target_groups);
        for (group.target_groups, 0..) |handle, index| {
            const target_group = scope.resources.get(handle);
            // castor would remove the machines that AWS adds to the list.
            if (target_group.targets.len > 0) return scope.at(.{ .list = "target_groups", .index = index }).fail("{s} has targets, but AWS adds the instances of the group by itself", .{target_group.name});
        }
    }
};

/// AWS allows the ASCII characters from 33 to 126, except the colon.
fn check_name_characters(scope: Scope, name: []const u8) Error!void {
    for (name) |byte| {
        if (byte <= ' ' or byte > '~' or byte == ':') return scope.refuse("name", "\"{s}\" can have only ASCII characters, without spaces and colons", .{name});
    }
}
