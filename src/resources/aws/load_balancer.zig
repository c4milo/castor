//! Load balancers and where their traffic goes: `aws.load_balancer` and `aws.target_group`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const dique = @import("dique");
const ec2_instance = @import("ec2_instance.zig");
const limits = @import("../../limits.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");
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

/// castor does not offer the type `gateway`.
pub const LoadBalancerType = enum {
    network,
    application,

    pub fn takes(balancer_type: LoadBalancerType, protocol: Protocol) bool {
        return protocol.is_http() == (balancer_type == .application);
    }

    /// The protocols of a listener, for a message.
    pub fn protocols(balancer_type: LoadBalancerType) []const u8 {
        return if (balancer_type == .network) "TCP, UDP, TCP_UDP or TLS" else "HTTP or HTTPS";
    }

    pub fn description(balancer_type: LoadBalancerType) []const u8 {
        return if (balancer_type == .network) "a network load balancer" else "an application load balancer";
    }
};

/// What AWS uses when the file gives no interval for the health check.
const default_interval_seconds: u16 = 30;

const port_rule: Rule = .{ .range = limits.port };

/// For a load balancer and for a target group.
const name_rule: Rule = .{ .text = .{ .characters_max = limits.load_balancer_name_characters_max, .other_characters = "-" } };

pub const Scheme = enum { @"internet-facing", internal };

/// For a listener and for a target group.
pub const Protocol = enum {
    TCP,
    UDP,
    TCP_UDP,
    TLS,
    HTTP,
    HTTPS,

    pub fn is_http(protocol: Protocol) bool {
        return protocol == .HTTP or protocol == .HTTPS;
    }

    /// Whether the load balancer needs a certificate for it.
    pub fn is_secure(protocol: Protocol) bool {
        return protocol == .TLS or protocol == .HTTPS;
    }

    /// Whether a listener with this protocol can send its traffic to a target group with the protocol `target`.
    pub fn goes_to(protocol: Protocol, target: Protocol) bool {
        return switch (protocol) {
            .TCP, .UDP => target == protocol or target == .TCP_UDP,
            .TCP_UDP => target == .TCP_UDP,
            .TLS => target == .TCP or target == .TLS,
            .HTTP, .HTTPS => target.is_http(),
        };
    }
};

/// How an application load balancer speaks with its targets. AWS uses `HTTP1` when the file gives none.
pub const ProtocolVersion = enum { HTTP1, HTTP2, GRPC };

pub const HealthCheckProtocol = enum { TCP, HTTP, HTTPS };

/// A subnet of the load balancer, and its fixed public address there, if any.
pub const SubnetMapping = struct {
    subnet: Handle(network.Subnet),
    eip: ?Handle(ec2_instance.Eip) = null,

    pub const parent = "subnet";
};

/// AWS's guides say that a network load balancer takes no subnet in a local zone or a Wavelength zone. AWS's list of the
/// services in each local zone has one for Phoenix: https://aws.amazon.com/about-aws/global-infrastructure/localzones/features/
const network_load_balancer_local_zone = "us-west-2-phx-2a";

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
        // AWS cannot add a group later to a network load balancer that started with none. It gives an application load
        // balancer the default group of the VPC, which no file shows.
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
        // One subnet is enough in a local zone.
        if (balancer.type == .application and balancer.subnet_mappings.len < limits.application_load_balancer_subnets_min) {
            const first = balancer.subnet_mappings[0].subnet;
            if (try data_source.value_of(scope, "subnet_mappings", first, "availability_zone")) |zone| {
                if (network.is_in_availability_zone(scope, scope.resources.get(first), zone)) return scope.refuse("subnet_mappings", "an application load balancer needs subnets in {d} availability zones or more", .{limits.application_load_balancer_subnets_min});
            }
        }
        try checks.check_list_in_vpc(scope, balancer, "security_groups", balancer.security_groups);
    }

    fn check_mapping(balancer: LoadBalancer, scope: Scope, mapping: SubnetMapping, index: usize) Error!void {
        const element = scope.at(.{ .list = "subnet_mappings", .index = index });
        try checks.check_same_vpc(element, balancer, "subnet", mapping.subnet);
        if (try data_source.value_of(element, "subnet", mapping.subnet, "availability_zone")) |zone| try balancer.check_zone(element, mapping.subnet, zone, index);
        const address = mapping.eip orelse return;
        if (balancer.type == .application) return element.refuse("eip", "only a network load balancer takes one", .{});
        if (balancer.scheme == .internal) return element.refuse("eip", "an internal load balancer has no public address", .{});
        try checks.check_same_location(element, balancer, "eip", address);
        try ec2_instance.check_free_address(element, "eip", address);
        try network.check_address_zone(element, "eip", mapping.subnet);
        for (balancer.subnet_mappings[0..index]) |earlier| {
            const other = earlier.eip orelse continue;
            if (other.index == address.index) return element.refuse("eip", "{s} is the address of another subnet", .{scope.resources.get(address).name});
        }
    }

    fn check_zone(balancer: LoadBalancer, element: Scope, handle: Handle(network.Subnet), zone: []const u8, index: usize) Error!void {
        const subnet = element.resources.get(handle);
        for (balancer.subnet_mappings[0..index]) |earlier| {
            const other = element.resources.get(earlier.subnet);
            if (std.mem.eql(u8, other.availability_zone orelse continue, zone)) return element.refuse("subnet", "{s} and {s} are both in {s}", .{ other.name, subnet.name, zone });
        }
        try balancer.check_zone_type(element, handle, zone);
        if (balancer.type == .network or !network.is_in_availability_zone(element, subnet, zone)) return;
        const block = try data_source.value_of(element, "subnet", handle, "cidr_block") orelse return;
        if (network.parse_checked(block).prefix_length > limits.application_load_balancer_prefix_length_max) {
            return element.refuse("subnet", "{s} has the block {s}, and an application load balancer needs /{d} or a larger one", .{ subnet.name, block, limits.application_load_balancer_prefix_length_max });
        }
    }

    fn check_zone_type(balancer: LoadBalancer, element: Scope, handle: Handle(network.Subnet), zone: []const u8) Error!void {
        const subnet = element.resources.get(handle);
        const zone_type = network.zone_type_of(element, subnet, zone);
        if (balancer.type == .network) {
            if (zone_type == .availability_zone or std.mem.eql(u8, zone, network_load_balancer_local_zone)) return;
            return element.refuse("subnet", "{s} is in {s}, and a network load balancer takes only availability zones and the local zone {s}", .{ subnet.name, zone, network_load_balancer_local_zone });
        }
        const first = element.resources.get(balancer.subnet_mappings[0].subnet);
        const first_zone = first.availability_zone orelse return;
        if (network.zone_type_of(element, first, first_zone) != zone_type) {
            return element.refuse("subnet", "{s} is in {s} and {s} in {s}, and the zones of an application load balancer must have one type: availability zones, local zones or Wavelength zones", .{ first.name, first_zone, subnet.name, zone });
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
    /// Only for `HTTP` and `HTTPS`.
    protocol_version: ?ProtocolVersion = null,
    /// Null means `HTTP` when `protocol` is `HTTP` or `HTTPS`, and `TCP` for the other protocols.
    health_check_protocol: ?HealthCheckProtocol = null,
    /// Null means `port`.
    health_check_port: ?u16 = null,
    health_check_path: ?[]const u8 = null,
    health_check_interval_seconds: ?u16 = null,
    health_check_timeout_seconds: ?u16 = null,
    healthy_threshold_count: ?u16 = null,
    unhealthy_threshold_count: ?u16 = null,
    /// The status codes of a healthy target, such as `200-299` or `200,204`.
    matcher: ?[]const u8 = null,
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
        .matcher = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";

    pub fn with_defaults(group: TargetGroup) TargetGroup {
        var complete = group;
        if (group.health_check_protocol == null) complete.health_check_protocol = if (group.protocol.is_http()) .HTTP else .TCP;
        return complete;
    }

    pub fn check(group: TargetGroup, scope: Scope) Error!void {
        try check_hyphens(scope, group.name);
        try check_attributes(scope, "target_group_attributes", group.target_group_attributes);
        try checks.check_list_in_vpc(scope, group, "targets", group.targets);
        if (group.protocol_version != null and !group.protocol.is_http()) return scope.refuse("protocol_version", "it needs protocol = \"HTTP\" or \"HTTPS\"", .{});
        try group.check_health_check(scope);
    }

    fn check_path(group: TargetGroup, scope: Scope, path: []const u8) Error!void {
        if (group.health_check_protocol == .TCP) return scope.refuse("health_check_path", "it needs health_check_protocol = \"HTTP\" or \"HTTPS\"", .{});
        if (!text_module.has_only(path, std.ascii.isGraphical, "")) return scope.refuse("health_check_path", "\"{s}\" can have only ASCII characters, without spaces", .{path});
        if (path[0] != '/') return scope.refuse("health_check_path", "\"{s}\" does not start with /", .{path});
    }

    fn check_matcher(group: TargetGroup, scope: Scope, matcher: []const u8) Error!void {
        if (group.health_check_protocol == .TCP) return scope.refuse("matcher", "it needs health_check_protocol = \"HTTP\" or \"HTTPS\"", .{});
        const codes = if (!group.protocol.is_http()) limits.network_matcher_codes else if (group.protocol_version == .GRPC) limits.grpc_matcher_codes else limits.http_matcher_codes;
        try dique.check_text(scope, "matcher", matcher, limits.matcher_characters_max);
        if (!is_matcher(matcher, codes)) return scope.refuse("matcher", "\"{s}\" is not a list of codes from {d} to {d}, such as {d} or {d}-{d}", .{ matcher, codes.min, codes.max, codes.min, codes.min, codes.max });
    }

    fn check_health_check(group: TargetGroup, scope: Scope) Error!void {
        if (group.protocol.is_http() and group.health_check_protocol == .TCP) return scope.refuse("health_check_protocol", "a target group with the protocol {t} takes HTTP or HTTPS", .{group.protocol});
        if (group.matcher) |matcher| try group.check_matcher(scope, matcher);
        if (group.health_check_path) |path| try group.check_path(scope, path);
        const interval = group.health_check_interval_seconds orelse default_interval_seconds;
        const timeout = group.health_check_timeout_seconds orelse {
            if (group.is_in_time(group.default_timeout_seconds(), interval)) return;
            return scope.fail("missing argument for health_check_timeout_seconds, which an interval of {d} seconds needs", .{interval});
        };
        if (group.is_in_time(timeout, interval)) return;
        if (timeout == interval) return scope.refuse("health_check_timeout_seconds", "{d} is also health_check_interval_seconds, and a target group with the protocol {t} needs a longer interval", .{ timeout, group.protocol });
        return scope.refuse("health_check_timeout_seconds", "{d} is more than health_check_interval_seconds, {d}", .{ timeout, interval });
    }

    /// Whether a check ends before the next one. The documentation of AWS does not say that a target group of an application
    /// load balancer needs a longer interval, but the AWS CDK refuses an equal one.
    fn is_in_time(group: TargetGroup, timeout: u16, interval: u16) bool {
        return timeout < interval or (timeout == interval and !group.protocol.is_http());
    }

    /// What AWS uses when the file gives no timeout.
    fn default_timeout_seconds(group: TargetGroup) u16 {
        if (group.protocol.is_http()) return 5;
        return if (group.health_check_protocol == .HTTP) 6 else 10;
    }
};

/// Whether the text has codes such as `200`, or ranges such as `200-299`, with commas between them.
fn is_matcher(text: []const u8, codes: limits.Range) bool {
    const code_max = limits.network_matcher_codes.max;
    var items = std.mem.splitScalar(u8, text, ',');
    while (items.next()) |item| {
        const first_text, const last_text = std.mem.cutScalar(u8, item, '-') orelse .{ item, item };
        const first = text_module.parse_number(first_text, code_max) orelse return false;
        const last = text_module.parse_number(last_text, code_max) orelse return false;
        if (first < codes.min or last < first or last > codes.max) return false;
    }
    return true;
}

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

test "a matcher has codes and ranges" {
    for ([_][]const u8{ "200", "200,204", "200-299", "200-299,404,499" }) |text| try std.testing.expect(is_matcher(text, limits.http_matcher_codes));
    for ([_][]const u8{ "", "199", "500", "200,", "200, 204", "299-200", "200-", "-200", "2XX", "200-500" }) |text| try std.testing.expect(!is_matcher(text, limits.http_matcher_codes));
}
