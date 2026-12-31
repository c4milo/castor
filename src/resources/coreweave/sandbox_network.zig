//! The network rules in the policy of a sandbox runner.
const std = @import("std");
const alondra = @import("alondra");
const block_checks = @import("block_checks.zig");
const checks = @import("../checks.zig");
const dique = @import("dique");
const domain_name = @import("../domain_name.zig");
const limits = @import("../../limits.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

pub const SandboxProtocol = enum { TCP, UDP, SCTP };

pub const SandboxPort = struct {
    port: u32,
    /// The last port of a range that starts at `port`.
    end_port: ?u32 = null,
    /// Without one, it is TCP.
    protocol: ?SandboxProtocol = null,

    pub const rules = .{ .port = Rule{ .range = limits.port }, .end_port = Rule{ .range = limits.port } };
};

/// The addresses of a block, without those of some smaller blocks in it.
pub const SandboxCidr = struct {
    cidr: []const u8,
    cidr_except: []const []const u8 = &.{},

    pub const rules = .{ .cidr = Rule.custom, .cidr_except = Rule.custom };

    fn check(peer: SandboxCidr, scope: Scope) Error!void {
        const block = try block_checks.check_canonical_network(scope, "cidr", peer.cidr);
        try block_checks.check_blocks(scope, "cidr_except", peer.cidr_except, block_checks.check_block);
        for (peer.cidr_except) |text| {
            const inner = try block_checks.check_block(scope, "cidr_except", text);
            if (!block.contains(inner)) return scope.refuse("cidr_except", "{s} is not in {s}", .{ text, peer.cidr });
        }
    }
};

/// The sandboxes that belong to the same user or organization, or to the same sandbox network.
pub const SandboxTenantScope = enum { TENANT_SCOPE_SAME_USER, TENANT_SCOPE_SAME_ORG, TENANT_SCOPE_SANDBOX_NETWORK };

/// The Pods of the cluster with these labels.
pub const SandboxSelector = struct {
    pod_labels: Tags,
    /// Without one, the Pods are in the namespace of the sandbox.
    namespace_labels: Tags = scope_module.no_tags,

    fn check(selector: SandboxSelector, scope: Scope) Error!void {
        if (selector.pod_labels.entries.len == 0) return scope.refuse("pod_labels", "the selector needs a label", .{});
        try checks.check_texts(scope, "pod_labels", selector.pod_labels);
        try checks.check_texts(scope, "namespace_labels", selector.namespace_labels);
    }
};

/// Where a sandbox can connect to.
pub const SandboxEgressRule = struct {
    /// Every address.
    any: bool = false,
    cidr: ?SandboxCidr = null,
    tenant: ?SandboxTenantScope = null,
    selector: ?SandboxSelector = null,
    /// Such as `api.example.com` or `*.example.com`.
    https_hostname: ?[]const u8 = null,
    https_hostname_except: []const []const u8 = &.{},
    /// An empty list is every port, or for `https_hostname` the port 443.
    ports: []const SandboxPort = &.{},

    pub const rules = .{ .https_hostname = hostname_rule, .https_hostname_except = hostname_rule };

    const hostname_rule: Rule = .{ .format = .{ .is_valid = is_hostname, .description = "a host name such as api.example.com, *.example.com or *" } };
};

/// Who can connect to a sandbox.
pub const SandboxIngressRule = struct {
    /// Every address.
    any: bool = false,
    cidr: ?SandboxCidr = null,
    tenant: ?SandboxTenantScope = null,
    /// An empty list is every port.
    ports: []const SandboxPort = &.{},
};

pub const SandboxDnsEgressMode = enum { DNS_EGRESS_MODE_ALLOW, DNS_EGRESS_MODE_DENY };

/// An empty list of allowed rules allows everything.
pub const SandboxNetworkConstraints = struct {
    allowed_egress: []const SandboxEgressRule = &.{},
    /// For a sandbox that asks for no rules of its own.
    default_egress: []const SandboxEgressRule = &.{},
    allowed_ingress: []const SandboxIngressRule = &.{},
    default_ingress: []const SandboxIngressRule = &.{},
    deny_https_hostname_rules: ?bool = null,
    dns_egress: ?SandboxDnsEgressMode = null,

    pub fn check(network: SandboxNetworkConstraints, scope: Scope) Error!void {
        for (network.allowed_egress, 0..) |rule, index| try check_egress(scope.at(.{ .list = "allowed_egress", .index = index }), rule);
        for (network.default_egress, 0..) |rule, index| {
            const element = scope.at(.{ .list = "default_egress", .index = index });
            if (rule.https_hostname != null) return element.refuse("https_hostname", "only allowed_egress takes it", .{});
            try check_egress(element, rule);
        }
        for (network.allowed_ingress, 0..) |rule, index| try check_ingress(scope.at(.{ .list = "allowed_ingress", .index = index }), rule);
        for (network.default_ingress, 0..) |rule, index| try check_ingress(scope.at(.{ .list = "default_ingress", .index = index }), rule);
    }
};

fn check_egress(scope: Scope, rule: SandboxEgressRule) Error!void {
    try checks.check_exactly_one(scope, rule, &.{ "any", "cidr", "tenant", "selector", "https_hostname" });
    if (rule.selector) |selector| try selector.check(scope.at(.{ .list = "selector" }));
    if (rule.https_hostname_except.len > 0 and rule.https_hostname == null) return scope.refuse("https_hostname_except", "it needs https_hostname", .{});
    try check_peer(scope, rule);
}

fn check_ingress(scope: Scope, rule: SandboxIngressRule) Error!void {
    try checks.check_exactly_one(scope, rule, &.{ "any", "cidr", "tenant" });
    try check_peer(scope, rule);
}

/// Checks what the two types of rules have in common.
fn check_peer(scope: Scope, rule: anytype) Error!void {
    if (rule.cidr) |cidr| try cidr.check(scope.at(.{ .list = "cidr" }));
    for (rule.ports, 0..) |port, index| {
        const end_port = port.end_port orelse continue;
        if (end_port < port.port) return scope.at(.{ .list = "ports", .index = index }).refuse("end_port", "{d} is less than port, {d}", .{ end_port, port.port });
    }
}

/// Whether the text is `*`, or a domain name whose first label can be `*`.
fn is_hostname(text: []const u8) bool {
    if (std.mem.eql(u8, text, "*")) return true;
    return domain_name.is_domain_name(std.mem.cutPrefix(u8, text, "*.") orelse text);
}

test "the host names of a rule" {
    for ([_][]const u8{ "*", "example.com", "*.example.com" }) |text| try std.testing.expect(is_hostname(text));
    for ([_][]const u8{ "", "*.", "a.*.example.com", "**", "*example.com", "https://example.com" }) |text| try std.testing.expect(!is_hostname(text));
}
