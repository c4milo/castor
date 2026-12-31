//! What a load balancer does with its traffic: `aws_listener` and `aws_listener_rule`.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../limits.zig");
const listener_action = @import("listener_action.zig");
const load_balancer = @import("load_balancer.zig");
const rule_condition = @import("rule_condition.zig");
const scope_module = @import("scope.zig");
const server_certificate = @import("server_certificate.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const LoadBalancer = load_balancer.LoadBalancer;
const Protocol = load_balancer.Protocol;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const TargetGroup = load_balancer.TargetGroup;
const text_module = dique.text;

/// The policy that AWS recommends. Without a policy, the API takes `ELBSecurityPolicy-2016-08`, which allows TLS 1.0.
const default_ssl_policy = ssl_policy_prefix ++ "TLS13-1-2-Res-PQ-2025-09";
const ssl_policy_prefix = "ELBSecurityPolicy-";

/// AWS::ElasticLoadBalancingV2::Listener. Its action is for each connection or request that no rule takes.
pub const Listener = struct {
    load_balancer: Handle(LoadBalancer),
    port: u16,
    protocol: Protocol,
    target_group: ?Handle(TargetGroup) = null,
    redirect_config: ?listener_action.RedirectConfig = null,
    fixed_response_config: ?listener_action.FixedResponseConfig = null,
    /// For HTTPS and TLS.
    certificate_arn: ?[]const u8 = null,
    /// For HTTPS and TLS: the versions of TLS and the ciphers.
    ssl_policy: ?[]const u8 = null,

    pub const rules = .{
        .port = Rule{ .range = limits.port },
        .certificate_arn = server_certificate.rule,
        .ssl_policy = Rule{ .format = .{ .is_valid = is_ssl_policy, .description = "a security policy such as " ++ default_ssl_policy } },
    };

    pub const key: Key = .{ .fields = &.{ "load_balancer", "port" } };
    pub const parent = "load_balancer";

    pub fn with_defaults(listener: Listener) Listener {
        var complete = listener;
        if (listener.protocol.is_secure()) complete.ssl_policy = listener.ssl_policy orelse default_ssl_policy;
        return complete;
    }

    pub fn check(listener: Listener, scope: Scope) Error!void {
        const balancer = scope.resources.get(listener.load_balancer);
        if (!balancer.type.takes(listener.protocol)) return scope.refuse("protocol", "{s} is {s}, which takes {s}", .{ balancer.name, balancer.type.description(), balancer.type.protocols() });
        try listener.check_certificate(scope);
        try check_action(scope, listener, listener);
    }

    fn check_certificate(listener: Listener, scope: Scope) Error!void {
        if (!listener.protocol.is_secure()) {
            const name = if (listener.certificate_arn != null) "certificate_arn" else if (listener.ssl_policy != null) "ssl_policy" else return;
            return scope.refuse(name, "it needs protocol = \"HTTPS\" or \"TLS\"", .{});
        }
        const certificate = listener.certificate_arn orelse return scope.fail("missing argument for certificate_arn, which protocol = \"{t}\" needs", .{listener.protocol});
        try server_certificate.check_region(scope, listener, certificate);
    }
};

/// AWS::ElasticLoadBalancingV2::ListenerRule, for an application load balancer.
pub const ListenerRule = struct {
    listener: Handle(Listener),
    /// AWS starts with the lowest number, and the first rule whose conditions are all true takes the request.
    priority: u16,
    conditions: []const rule_condition.RuleCondition,
    target_group: ?Handle(TargetGroup) = null,
    redirect_config: ?listener_action.RedirectConfig = null,
    fixed_response_config: ?listener_action.FixedResponseConfig = null,

    pub const rules = .{
        .priority = Rule{ .range = limits.listener_rule_priority },
        .conditions = Rule{ .non_empty = "the rule needs a condition" },
    };

    pub const key: Key = .{ .fields = &.{ "listener", "priority" } };
    pub const parent = "listener";

    pub fn check(rule: ListenerRule, scope: Scope) Error!void {
        const listener = scope.resources.get(rule.listener);
        const balancer = scope.resources.get(listener.load_balancer);
        if (balancer.type != .application) return scope.refuse("listener", "{s} is {s}, and castor offers rules only for an application load balancer", .{ balancer.name, balancer.type.description() });
        try rule_condition.check_all(scope, rule.conditions);
        try check_action(scope, rule, listener);
    }
};

/// Checks the action of a listener or of a rule. A rule gets its traffic from `listener`.
fn check_action(scope: Scope, declared: anytype, listener: Listener) Error!void {
    const balancer = scope.resources.get(listener.load_balancer);
    if (balancer.type == .network) {
        const other: ?[]const u8 = if (declared.redirect_config != null) "redirect_config" else if (declared.fixed_response_config != null) "fixed_response_config" else null;
        if (other) |name| return scope.refuse(name, "it needs an application load balancer, and {s} is {s}", .{ balancer.name, balancer.type.description() });
        if (declared.target_group == null) return scope.fail("missing argument for target_group", .{});
    }
    const count = @as(u8, @intFromBool(declared.target_group != null)) + @intFromBool(declared.redirect_config != null) + @intFromBool(declared.fixed_response_config != null);
    if (count != 1) return scope.fail("the call needs exactly one of target_group, redirect_config and fixed_response_config", .{});
    if (declared.target_group) |group| try check_target_group(scope, declared, listener, group);
    if (declared.redirect_config) |redirect| try redirect.check(scope, listener.protocol, listener.port);
    if (declared.fixed_response_config) |response| try response.check(scope);
}

fn check_target_group(scope: Scope, declared: anytype, listener: Listener, handle: Handle(TargetGroup)) Error!void {
    try scope.check_same_vpc(declared, "target_group", handle);
    const group = scope.resources.get(handle);
    if (!listener.protocol.goes_to(group.protocol)) return scope.refuse("target_group", "{s} takes {t}, and not {t}", .{ group.name, group.protocol, listener.protocol });
    const version = group.protocol_version orelse .HTTP1;
    if (version != .HTTP1 and listener.protocol != .HTTPS) return scope.refuse("target_group", "{s} has protocol_version = \"{t}\", which needs a listener with the protocol HTTPS", .{ group.name, version });
    const user = balancer_of(scope, handle) orelse return;
    if (user.index != listener.load_balancer.index) return scope.refuse("target_group", "{s} belongs to the load balancer {s} already", .{ group.name, scope.resources.get(user).name });
}

/// The load balancer that sends traffic to the target group. AWS allows only one.
fn balancer_of(scope: Scope, group: Handle(TargetGroup)) ?Handle(LoadBalancer) {
    var listeners = scope.resources.all(Listener);
    while (listeners.next()) |listener| {
        if (is_same(listener.target_group, group)) return listener.load_balancer;
    }
    var rules = scope.resources.all(ListenerRule);
    while (rules.next()) |rule| {
        if (is_same(rule.target_group, group)) return scope.resources.get(rule.listener).load_balancer;
    }
    return null;
}

fn is_same(known: ?Handle(TargetGroup), group: Handle(TargetGroup)) bool {
    return known != null and known.?.index == group.index;
}

fn is_ssl_policy(text: []const u8) bool {
    const name = std.mem.cutPrefix(u8, text, ssl_policy_prefix) orelse return false;
    return name.len > 0 and text_module.has_only(name, std.ascii.isAlphanumeric, "-");
}
