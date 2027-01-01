//! Instances that AWS starts and replaces by itself: `aws.launch_template` and `aws.auto_scaling_group`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const dique = @import("dique");
const ec2_image = @import("ec2_image.zig");
const ec2_instance = @import("ec2_instance.zig");
const iam = @import("iam.zig");
const limits = @import("../../limits.zig");
const load_balancer = @import("load_balancer.zig");
const location = @import("location.zig");
const MaskableText = @import("../../builtin/mask.zig").MaskableText;
const network = @import("network.zig");
const scope_module = @import("../scope.zig");
const security_group = @import("security_group.zig");
const subnet_dependencies = @import("subnet_dependencies.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const ResourceList = @import("../resource_list.zig").ResourceList;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// What AWS allows in the name of a launch template, besides letters and digits.
const template_name_characters = "().-/_";

/// What tells AWS that an instance is broken: its own checks, or those of the load balancer too.
pub const HealthCheckType = enum { EC2, ELB };

/// AWS::EC2::LaunchTemplate
pub const LaunchTemplate = struct {
    name: []const u8,
    region: Handle(location.Region),
    /// An AMI of the files. An AMI that no file declares goes in `image_id`.
    image: ?Handle(ec2_image.Image) = null,
    image_id: ?[]const u8 = null,
    instance_type: []const u8,
    security_groups: []const Handle(security_group.SecurityGroup),
    iam_instance_profile: ?Handle(iam.IamInstanceProfile) = null,
    /// Anybody who may read the template can read it, also when the file masks it, so it must hold no secret.
    user_data: ?MaskableText = null,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_min = limits.launch_template_name_characters_min, .characters_max = limits.launch_template_name_characters_max, .other_characters = template_name_characters } },
        .image_id = ec2_instance.image_id_rule,
        .instance_type = ec2_instance.instance_type_rule,
        .security_groups = ec2_instance.security_groups_rule,
        .user_data = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "security_groups";

    pub fn check(template: LaunchTemplate, scope: Scope) Error!void {
        try ec2_instance.check_image(scope, template);
        try ec2_instance.check_instance_profile(scope, template);
        try ec2_instance.check_user_data(scope, template.user_data);
        // The groups say the VPC, so the check of the VPC does not see that all of them are in another region.
        try checks.check_list_in_location(scope, template, "security_groups", template.security_groups);
        try checks.check_list_in_vpc(scope, template, "security_groups", template.security_groups);
    }

    /// The first security group that the files declare. It is in the VPC of the instances.
    fn find_declared_group(template: LaunchTemplate) ?Handle(security_group.SecurityGroup) {
        for (template.security_groups) |handle| {
            if (data_source.position_of(handle) == null) return handle;
        }
        return null;
    }

    /// The VPC of the instances. A group that castor only reads can be in another one, and be associated with this one.
    pub fn find_vpc(template: LaunchTemplate, resources: *const ResourceList) Handle(network.Vpc) {
        return resources.get(template.find_declared_group() orelse template.security_groups[0]).vpc;
    }
};

/// AWS::AutoScaling::AutoScalingGroup. castor does not declare the instances of the group, and never touches them.
pub const AutoScalingGroup = struct {
    name: []const u8,
    launch_template: Handle(LaunchTemplate),
    subnets: []const Handle(network.Subnet),
    min_size: u31,
    max_size: u31,
    /// Null means that the group starts with `min_size` instances.
    desired_capacity: ?u31 = null,
    target_groups: []const Handle(load_balancer.TargetGroup) = &.{},
    health_check_type: HealthCheckType = .EC2,
    /// The seconds that a new instance has before the first check.
    health_check_grace_period: ?u31 = null,
    /// AWS copies them to each new instance.
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.auto_scaling_group_name_characters_max } },
        .subnets = Rule{ .non_empty = "the group needs a subnet" },
        .min_size = Rule.custom,
        .max_size = Rule.custom,
        .desired_capacity = Rule.custom,
        .health_check_grace_period = Rule.any,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "launch_template";

    pub fn check(group: AutoScalingGroup, scope: Scope) Error!void {
        try check_name_characters(scope, group.name);
        try group.check_sizes(scope);
        if (group.subnets.len > limits.auto_scaling_group_subnets_max) return scope.refuse("subnets", "{d} subnets are more than {d}", .{ group.subnets.len, limits.auto_scaling_group_subnets_max });
        try group.check_subnet_regions(scope);
        // The instances get the security groups of the template, so both must be in one VPC.
        try checks.check_list_in_vpc(scope, group, "subnets", group.subnets);
        for (scope.resources.get(group.launch_template).security_groups) |handle| try checks.check_same_vpc(scope, group, "launch_template", handle);
        try group.check_target_groups(scope);
        subnet_dependencies.depend_on_network(scope, group.subnets);
    }

    /// The VPC of the instances, as `LaunchTemplate.find_vpc` says. Without a declared group, the subnets say it.
    pub fn find_vpc(group: AutoScalingGroup, resources: *const ResourceList) Handle(network.Vpc) {
        const template = resources.get(group.launch_template);
        return if (template.find_declared_group() == null) resources.get(group.subnets[0]).vpc else template.find_vpc(resources);
    }

    /// The subnets can say the VPC, so the check of the VPC does not see that all of them are in another region. A subnet can be
    /// of another account, which shares it.
    fn check_subnet_regions(group: AutoScalingGroup, scope: Scope) Error!void {
        const region = location.region_name_of(scope, group);
        for (group.subnets, 0..) |handle, index| {
            const subnet = scope.resources.get(handle);
            const other = location.region_name_of(scope, subnet);
            if (!std.mem.eql(u8, region, other)) return scope.at(.{ .list = "subnets", .index = index }).fail("{s} is in {s}, and not in {s}", .{ subnet.name, other, region });
        }
    }

    fn check_sizes(group: AutoScalingGroup, scope: Scope) Error!void {
        if (group.min_size > group.max_size) return scope.fail("min_size {d} is more than max_size {d}", .{ group.min_size, group.max_size });
        const desired = group.desired_capacity orelse return;
        if (desired < group.min_size or desired > group.max_size) return scope.refuse("desired_capacity", "{d} is not between min_size {d} and max_size {d}", .{ desired, group.min_size, group.max_size });
    }

    fn check_target_groups(group: AutoScalingGroup, scope: Scope) Error!void {
        if (group.health_check_type == .ELB and group.target_groups.len == 0) return scope.refuse("health_check_type", "\"ELB\" needs target_groups", .{});
        try checks.check_list_in_vpc(scope, group, "target_groups", group.target_groups);
        for (group.target_groups, 0..) |handle, index| {
            const target_group = scope.resources.get(handle);
            // castor would remove the instances that AWS adds to the list.
            if (target_group.targets.len > 0) return scope.at(.{ .list = "target_groups", .index = index }).fail("{s} has targets, but AWS adds the instances of the group by itself", .{target_group.name});
        }
    }
};

/// AWS allows the ASCII characters from 33 to 126, except the colon.
fn check_name_characters(scope: Scope, name: []const u8) Error!void {
    for (name) |byte| {
        if (byte <= ' ' or byte > '~' or byte == ':') return scope.refuse("name", "\"{s}\" can have only ASCII characters, without spaces or colons", .{name});
    }
}
