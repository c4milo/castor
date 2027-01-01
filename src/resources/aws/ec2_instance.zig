//! Instances and their public addresses: `aws_instance` and `aws_eip`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const dique = @import("dique");
const ec2_image = @import("ec2_image.zig");
const iam = @import("iam.zig");
const limits = @import("../../limits.zig");
const load_balancer = @import("load_balancer.zig");
const location = @import("location.zig");
const MaskableText = @import("../../builtin/mask.zig").MaskableText;
const network = @import("network.zig");
const network_interface = @import("network_interface.zig");
const route = @import("route.zig");
const scope_module = @import("../scope.zig");
const security_group = @import("security_group.zig");
const subnet_dependencies = @import("subnet_dependencies.zig");
const user_data_module = @import("../../builtin/user_data.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const text_module = dique.text;

// What `aws_instance` and `aws_launch_template` both say about an instance.
pub const image_id_rule: Rule = .{ .format = .{ .is_valid = is_image_id, .description = "an ID such as ami-0123456789abcdef0" } };
pub const instance_type_rule: Rule = .{ .format = .{ .is_valid = is_instance_type, .description = "a type such as m7a.large" } };
/// AWS would use the default group of the VPC, which no file shows.
pub const security_groups_rule: Rule = .{ .non_empty = "an instance needs a security group" };

/// AWS::EC2::Instance
pub const Instance = struct {
    name: []const u8,
    subnet: Handle(network.Subnet),
    /// An AMI of the files. An AMI that no file declares goes in `image_id`.
    image: ?Handle(ec2_image.Image) = null,
    image_id: ?[]const u8 = null,
    instance_type: []const u8,
    security_groups: []const Handle(security_group.SecurityGroup),
    iam_instance_profile: ?Handle(iam.IamInstanceProfile) = null,
    /// Anybody who may describe the instance can read it, also when the file masks it, so it must hold no secret.
    user_data: ?MaskableText = null,
    disable_api_termination: bool = false,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .image_id = image_id_rule,
        .instance_type = instance_type_rule,
        .security_groups = security_groups_rule,
        .user_data = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "subnet";

    pub fn check(instance: Instance, scope: Scope) Error!void {
        try check_image(scope, instance);
        try check_instance_profile(scope, instance);
        try check_user_data(scope, instance.user_data);
        try checks.check_list_in_vpc(scope, instance, "security_groups", instance.security_groups);
        subnet_dependencies.depend_on_network(scope, &.{instance.subnet});
    }
};

/// Refuses an instance or a launch template without an AMI, with two, or with one of another region.
pub fn check_image(scope: Scope, declared: anytype) Error!void {
    if ((declared.image == null) == (declared.image_id == null)) return scope.fail("the call needs exactly one of image and image_id", .{});
    if (declared.image) |image| try checks.check_same_location(scope, declared, "image", image);
}

/// Refuses an instance profile of another account. `declared` is an instance or a launch template.
pub fn check_instance_profile(scope: Scope, declared: anytype) Error!void {
    const profile = scope.resources.get(declared.iam_instance_profile orelse return);
    const account = location.of(scope.resources, declared).account;
    if (location.of(scope.resources, profile).account.index != account.index) return scope.refuse("iam_instance_profile", "{s} is in another account", .{profile.name});
}

/// Refuses a text that is too long, and a first line that cloud-init ignores or that Linux cannot run. No message has the
/// text in it, because the file can mask it.
pub fn check_user_data(scope: Scope, user_data: ?MaskableText) Error!void {
    const text = try scope.check_maskable("user_data", user_data orelse return);
    if (text.len > limits.user_data_bytes_max) return scope.refuse("user_data", "{d} bytes are more than {d}", .{ text.len, limits.user_data_bytes_max });
    return switch (user_data_module.first_line_mistake(text) orelse return) {
        .space_before_script => scope.refuse("user_data", "the text has white space or a line break before \"#!\", so Linux cannot run the script. Start the text with \"#!\", directly after the opening quotes", .{}),
        .space_after_number_sign => scope.refuse("user_data", "the first line has white space after the \"#\", so cloud-init ignores the whole text. Write \"#cloud-config\"", .{}),
    };
}

/// AWS::EC2::EIP
pub const Eip = struct {
    name: []const u8,
    region: Handle(location.Region),
    instance: ?Handle(Instance) = null,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(address: Eip, scope: Scope) Error!void {
        const handle = address.instance orelse return;
        try checks.check_same_location(scope, address, "instance", handle);
        const instance = scope.resources.get(handle);
        try network.check_internet(scope, "instance", instance);
        try network.check_address_zone(scope, "instance", instance.subnet);
        var addresses = scope.resources.all(Eip);
        while (addresses.next()) |other| {
            const known = other.instance orelse continue;
            if (known.index == handle.index) return scope.refuse("instance", "the instance {s} has the address {s} already", .{ instance.name, other.name });
        }
    }
};

/// Refuses an address that an instance, a network interface, a NAT gateway or a load balancer has already.
pub fn check_free_address(scope: Scope, parameter: []const u8, handle: Handle(Eip)) Error!void {
    const address = scope.resources.get(handle);
    if (address.instance) |instance| return scope.refuse(parameter, "{s} is the address of the instance {s}", .{ address.name, scope.resources.get(instance).name });
    var associations = scope.resources.all(network_interface.EipAssociation);
    while (associations.next()) |association| {
        if (association.eip.index == handle.index) return scope.refuse(parameter, "{s} is the address of the network interface {s}", .{ address.name, scope.resources.get(association.network_interface).name });
    }
    var gateways = scope.resources.all(route.NatGateway);
    while (gateways.next()) |gateway| {
        if (gateway.eip.index == handle.index) return scope.refuse(parameter, "{s} is the address of the NAT gateway {s}", .{ address.name, gateway.name });
    }
    var balancers = scope.resources.all(load_balancer.LoadBalancer);
    while (balancers.next()) |balancer| {
        if (balancer.has_address(handle)) return scope.refuse(parameter, "{s} is the address of the load balancer {s}", .{ address.name, balancer.name });
    }
}

fn is_image_id(text: []const u8) bool {
    return checks.is_id(text, "ami-");
}

/// Whether the text has the form `<family>.<size>`.
pub fn is_instance_type(text: []const u8) bool {
    const family, const size = std.mem.cutScalar(u8, text, '.') orelse return false;
    for ([_][]const u8{ family, size }) |part| {
        if (part.len == 0 or !text_module.has_only(part, text_module.is_lower_or_digit, "-")) return false;
    }
    return true;
}
