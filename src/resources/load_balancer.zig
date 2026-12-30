//! Network load balancers: `aws_load_balancer`, `aws_target_group` and `aws_listener`.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const ec2_instance = @import("ec2_instance.zig");
const limits = @import("../limits.zig");
const network = @import("network.zig");
const scope_module = @import("scope.zig");
const security_group = @import("security_group.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const text_module = dique.text;

/// The settings that AWS keeps as pairs of texts, such as `proxy_protocol_v2.enabled` and `true`.
const Attributes = alondra.Dict([]const u8, []const u8);
const no_attributes: Attributes = .{ .entries = &.{} };

/// castor offers only one of AWS's types. The file names it, because AWS's own default is `application`.
pub const LoadBalancerType = enum { network };

/// What AWS uses when the file gives no interval for the health check.
const default_interval_seconds: u16 = 30;

const port_rule: Rule = .{ .range = limits.port };

/// For a load balancer and for a target group.
const name_rule: Rule = .{ .text = .{ .characters_max = limits.load_balancer_name_characters_max, .other_characters = "-" } };

pub const Scheme = enum { @"internet-facing", internal };

pub const Protocol = enum { TCP, UDP, TCP_UDP };

pub const HealthCheckProtocol = enum { TCP, HTTP, HTTPS };

/// A subnet of the load balancer, and its fixed public address there, if any.
pub const SubnetMapping = struct {
    subnet: Handle(network.Subnet),
    eip: ?Handle(ec2_instance.Eip) = null,

    pub const parent = "subnet";
};

/// AWS::ElasticLoadBalancingV2::LoadBalancer
pub const LoadBalancer = struct {
    name: []const u8,
    type: LoadBalancerType,
    /// It has no default, because AWS's own makes the load balancer public.
    scheme: Scheme,
    subnet_mappings: []const SubnetMapping,
    security_groups: []const Handle(security_group.SecurityGroup),
    load_balancer_attributes: Attributes = no_attributes,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = name_rule,
        .subnet_mappings = Rule{ .non_empty = "the load balancer needs a subnet" },
        // AWS cannot add a group later to a network load balancer that started with none.
        .security_groups = Rule{ .non_empty = "the load balancer needs a security group" },
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "subnet_mappings";

    pub fn check(balancer: LoadBalancer, scope: Scope) Error!void {
        try check_hyphens(scope, balancer.name);
        if (std.mem.startsWith(u8, balancer.name, "internal-")) return scope.refuse("name", "AWS keeps the names that start with internal-", .{});
        const attributes_count = balancer.load_balancer_attributes.entries.len;
        if (attributes_count > limits.load_balancer_attributes_max) return scope.refuse("load_balancer_attributes", "{d} attributes are more than {d}", .{ attributes_count, limits.load_balancer_attributes_max });
        try check_attributes(scope, "load_balancer_attributes", balancer.load_balancer_attributes);
        if (balancer.scheme == .@"internet-facing") try network.check_internet(scope, "scheme", balancer);
        for (balancer.subnet_mappings, 0..) |mapping, index| try balancer.check_mapping(scope, mapping, index);
        try scope.check_list_in_vpc(balancer, "security_groups", balancer.security_groups);
    }

    fn check_mapping(balancer: LoadBalancer, scope: Scope, mapping: SubnetMapping, index: usize) Error!void {
        const element = scope.at(.{ .list = "subnet_mappings", .index = index });
        try element.check_same_vpc(balancer, "subnet", mapping.subnet);
        const subnet = scope.resources.get(mapping.subnet);
        for (balancer.subnet_mappings[0..index]) |earlier| {
            const other = scope.resources.get(earlier.subnet);
            if (std.mem.eql(u8, other.availability_zone, subnet.availability_zone)) return element.refuse("subnet", "{s} and {s} are both in {s}", .{ other.name, subnet.name, subnet.availability_zone });
        }
        const address = mapping.eip orelse return;
        if (balancer.scheme == .internal) return element.refuse("eip", "an internal load balancer has no public address", .{});
        try element.check_same_location(balancer, "eip", address);
        try ec2_instance.check_free_address(element, "eip", address);
        try network.check_address_zone(element, "eip", mapping.subnet);
        for (balancer.subnet_mappings[0..index]) |earlier| {
            const other = earlier.eip orelse continue;
            if (other.index == address.index) return element.refuse("eip", "{s} is the address of another subnet", .{scope.resources.get(address).name});
        }
    }

    pub fn has_address(balancer: LoadBalancer, address: Handle(ec2_instance.Eip)) bool {
        for (balancer.subnet_mappings) |mapping| {
            const known = mapping.eip orelse continue;
            if (known.index == address.index) return true;
        }
        return false;
    }
};

/// AWS::ElasticLoadBalancingV2::TargetGroup, of the type `instance`.
pub const TargetGroup = struct {
    name: []const u8,
    vpc: Handle(network.Vpc),
    protocol: Protocol,
    port: u16,
    /// The instances that get the traffic. An auto scaling group adds its own, and then this list stays empty.
    targets: []const Handle(ec2_instance.Instance) = &.{},
    health_check_protocol: HealthCheckProtocol = .TCP,
    /// Null means `port`.
    health_check_port: ?u16 = null,
    health_check_path: ?[]const u8 = null,
    health_check_interval_seconds: ?u16 = null,
    health_check_timeout_seconds: ?u16 = null,
    healthy_threshold_count: ?u16 = null,
    unhealthy_threshold_count: ?u16 = null,
    target_group_attributes: Attributes = no_attributes,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = name_rule,
        .port = port_rule,
        .health_check_port = port_rule,
        .health_check_path = Rule{ .text = .{ .characters_max = limits.health_check_path_characters_max } },
        .health_check_interval_seconds = Rule{ .range = limits.health_check_interval_seconds },
        .health_check_timeout_seconds = Rule{ .range = limits.health_check_timeout_seconds },
        .healthy_threshold_count = Rule{ .range = limits.health_check_threshold_count },
        .unhealthy_threshold_count = Rule{ .range = limits.health_check_threshold_count },
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";

    pub fn check(group: TargetGroup, scope: Scope) Error!void {
        try check_hyphens(scope, group.name);
        try check_attributes(scope, "target_group_attributes", group.target_group_attributes);
        try scope.check_list_in_vpc(group, "targets", group.targets);
        try group.check_health_check(scope);
    }

    fn check_path(group: TargetGroup, scope: Scope, path: []const u8) Error!void {
        if (group.health_check_protocol == .TCP) return scope.refuse("health_check_path", "it needs health_check_protocol = \"HTTP\" or \"HTTPS\"", .{});
        if (!text_module.has_only(path, std.ascii.isGraphical, "")) return scope.refuse("health_check_path", "\"{s}\" can have only ASCII characters, without spaces", .{path});
        if (path[0] != '/') return scope.refuse("health_check_path", "\"{s}\" does not start with /", .{path});
    }

    fn check_health_check(group: TargetGroup, scope: Scope) Error!void {
        if (group.health_check_path) |path| try group.check_path(scope, path);
        const interval = group.health_check_interval_seconds orelse default_interval_seconds;
        const timeout = group.health_check_timeout_seconds orelse {
            if (interval >= default_timeout_seconds(group.health_check_protocol)) return;
            return scope.fail("missing argument for health_check_timeout_seconds, which an interval of {d} seconds needs", .{interval});
        };
        if (timeout > interval) return scope.refuse("health_check_timeout_seconds", "{d} is more than health_check_interval_seconds, {d}", .{ timeout, interval });
    }
};

/// What AWS uses when the file gives no timeout.
fn default_timeout_seconds(protocol: HealthCheckProtocol) u16 {
    return if (protocol == .HTTP) 6 else 10;
}

/// AWS::ElasticLoadBalancingV2::Listener. It sends every connection to one target group.
pub const Listener = struct {
    load_balancer: Handle(LoadBalancer),
    port: u16,
    protocol: Protocol,
    target_group: Handle(TargetGroup),

    pub const rules = .{
        .port = port_rule,
    };

    pub const key: Key = .{ .fields = &.{ "load_balancer", "port" } };
    pub const parent = "load_balancer";

    pub fn check(listener: Listener, scope: Scope) Error!void {
        try scope.check_same_vpc(listener, "target_group", listener.target_group);
        const group = scope.resources.get(listener.target_group);
        // A target group of both protocols takes a listener of one of them.
        if (group.protocol != listener.protocol and group.protocol != .TCP_UDP) return scope.refuse("target_group", "{s} takes {t}, and not {t}", .{ group.name, group.protocol, listener.protocol });
        var listeners = scope.resources.all(Listener);
        while (listeners.next()) |other| {
            if (other.target_group.index != listener.target_group.index or other.load_balancer.index == listener.load_balancer.index) continue;
            return scope.refuse("target_group", "{s} belongs to the load balancer {s} already", .{ group.name, scope.resources.get(other.load_balancer).name });
        }
    }
};

fn check_hyphens(scope: Scope, name: []const u8) Error!void {
    if (name[0] == '-' or name[name.len - 1] == '-') return scope.refuse("name", "\"{s}\" starts or ends with a hyphen", .{name});
}

/// castor does not know the attributes, because AWS adds new ones. It checks only their characters and their length.
fn check_attributes(scope: Scope, parameter: []const u8, attributes: Attributes) Error!void {
    for (attributes.entries) |attribute| {
        try dique.check_text(scope, parameter, attribute.key, limits.attribute_key_characters_max);
        if (attribute.value.len > 0) try dique.check_text(scope, parameter, attribute.value, limits.attribute_value_characters_max);
    }
}
