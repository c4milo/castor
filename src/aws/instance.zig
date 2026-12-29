//! Instances and their public addresses: `aws_instance` and `aws_eip`.
const std = @import("std");
const alondra = @import("alondra");
const iam = @import("iam.zig");
const limits = @import("../limits.zig");
const load_balancer = @import("load_balancer.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const route = @import("route.zig");
const scope_module = @import("scope.zig");
const security_group = @import("security_group.zig");
const text_module = @import("text.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// AWS::EC2::Instance
pub const Instance = struct {
    name: []const u8,
    subnet: Handle(network.Subnet),
    image_id: []const u8,
    instance_type: []const u8,
    security_groups: []const Handle(security_group.SecurityGroup),
    iam_instance_profile: ?Handle(iam.IamInstanceProfile) = null,
    /// Anybody who may describe the instance can read it, so it must hold no secret.
    user_data: ?[]const u8 = null,
    disable_api_termination: bool = false,
    tags: Tags = scope_module.no_tags,

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "subnet";

    pub fn check(instance: Instance, scope: Scope) Error!void {
        try scope.check_tag_name(instance.name);
        try check_instance_settings(scope, instance);
        try scope.check_list_in_vpc(instance, "security_groups", instance.security_groups);
    }
};

/// Checks what `aws_instance` and `aws_launch_template` both say about an instance.
pub fn check_instance_settings(scope: Scope, declared: anytype) Error!void {
    if (!is_image_id(declared.image_id)) return scope.refuse("image_id", "\"{s}\" is not an ID such as ami-0123456789abcdef0", .{declared.image_id});
    if (!is_instance_type(declared.instance_type)) return scope.refuse("instance_type", "\"{s}\" is not a type such as m7a.large", .{declared.instance_type});
    // AWS would use the default group of the VPC, which no file shows.
    if (declared.security_groups.len == 0) return scope.refuse("security_groups", "an instance needs a security group", .{});
    if (declared.user_data) |data| {
        if (data.len > limits.user_data_bytes_max) return scope.refuse("user_data", "{d} bytes are more than {d}", .{ data.len, limits.user_data_bytes_max });
    }
    const profile = scope.resources.get(declared.iam_instance_profile orelse return);
    const account = scope.resources.location_of(declared).account;
    if (scope.resources.location_of(profile).account.index != account.index) return scope.refuse("iam_instance_profile", "{s} is in another account", .{profile.name});
}

/// AWS::EC2::EIP
pub const Eip = struct {
    name: []const u8,
    region: Handle(location.Region),
    instance: ?Handle(Instance) = null,
    tags: Tags = scope_module.no_tags,

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(address: Eip, scope: Scope) Error!void {
        try scope.check_tag_name(address.name);
        const handle = address.instance orelse return;
        try scope.check_same_location(address, "instance", handle);
        try network.check_internet(scope, "instance", scope.resources.get(handle));
        var addresses = scope.resources.all(Eip);
        while (addresses.next()) |other| {
            const known = other.instance orelse continue;
            if (known.index == handle.index) return scope.refuse("instance", "the instance {s} has the address {s} already", .{ scope.resources.get(handle).name, other.name });
        }
    }
};

/// Refuses an address that an instance, a NAT gateway or a load balancer has already.
pub fn check_free_address(scope: Scope, parameter: []const u8, handle: Handle(Eip)) Error!void {
    const address = scope.resources.get(handle);
    if (address.instance) |instance| return scope.refuse(parameter, "{s} is the address of the instance {s}", .{ address.name, scope.resources.get(instance).name });
    var gateways = scope.resources.all(route.NatGateway);
    while (gateways.next()) |gateway| {
        if (gateway.eip.index == handle.index) return scope.refuse(parameter, "{s} is the address of the NAT gateway {s}", .{ address.name, gateway.name });
    }
    var balancers = scope.resources.all(load_balancer.LoadBalancer);
    while (balancers.next()) |balancer| {
        if (balancer.has_address(handle)) return scope.refuse(parameter, "{s} is the address of the load balancer {s}", .{ address.name, balancer.name });
    }
}

/// Whether the text is `ami-` and then 17 hexadecimal digits, or 8 in the older IDs.
fn is_image_id(text: []const u8) bool {
    const digits = std.mem.cutPrefix(u8, text, "ami-") orelse return false;
    return (digits.len == 17 or digits.len == 8) and text_module.has_only(digits, std.ascii.isDigit, "abcdef");
}

/// Whether the text has the form `<family>.<size>`.
fn is_instance_type(text: []const u8) bool {
    const family, const size = std.mem.cutScalar(u8, text, '.') orelse return false;
    for ([_][]const u8{ family, size }) |part| {
        if (part.len == 0 or !text_module.has_only(part, text_module.is_lower_or_digit, "-")) return false;
    }
    return true;
}
