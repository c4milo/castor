//! The registry of CoreWeave for container images: `coreweave.container_registry_namespace`,
//! `coreweave.container_registry_access_configuration` and `coreweave.container_registry_lifecycle_policy`.
const std = @import("std");
const alondra = @import("alondra");
const block_checks = @import("block_checks.zig");
const checks = @import("../checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");
const AvailabilityZone = @import("zone.zig").AvailabilityZone;

const Dict = alondra.Dict;
const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const text_module = dique.text;

/// Who a policy set is for.
pub const ContainerRegistryIdentitySelector = enum { COREWEAVE, WORKLOAD_FEDERATION, ANY_AUTHENTICATED, ANONYMOUS };

pub const ContainerRegistryPolicyRule = struct {
    /// The expression in CEL that is true for the requests that the rule allows.
    expression: []const u8,

    pub const rules = .{ .expression = rules_module.not_blank(limits.registry_expression_characters_max) };
};

pub const ContainerRegistryPolicySet = struct {
    identity_selector: ContainerRegistryIdentitySelector,
    /// From the ID of a rule to the rule.
    rules: Dict([]const u8, ContainerRegistryPolicyRule),
};

/// The networks that a request can come from. It gives access to nobody by itself.
pub const ContainerRegistryRequestIpAcl = struct {
    allow_cidrs: []const []const u8 = &.{},
    deny_cidrs: []const []const u8 = &.{},

    pub const rules = .{ .allow_cidrs = Rule.custom, .deny_cidrs = Rule.custom };

    fn check(acl: ContainerRegistryRequestIpAcl, scope: Scope) Error!void {
        const count = acl.allow_cidrs.len + acl.deny_cidrs.len;
        if (count == 0) return scope.fail("it needs allow_cidrs or deny_cidrs", .{});
        if (count > limits.registry_networks_max) return scope.fail("{d} networks are more than {d}", .{ count, limits.registry_networks_max });
        try block_checks.check_blocks(scope, "allow_cidrs", acl.allow_cidrs, block_checks.check_canonical_network);
        try block_checks.check_blocks(scope, "deny_cidrs", acl.deny_cidrs, block_checks.check_canonical_network);
    }
};

const PolicySets = Dict([]const u8, ContainerRegistryPolicySet);

/// The access that CoreWeave gives a namespace when it creates it.
pub const ContainerRegistryInitialAccessConfiguration = struct {
    /// From the ID of a policy set to the set. `{}` lets nobody in.
    policy_sets: PolicySets,
    request_ip_acl: ?ContainerRegistryRequestIpAcl = null,
};

/// A host name of the registry, with its repositories.
pub const ContainerRegistryNamespace = struct {
    name: []const u8,
    zone: AvailabilityZone,
    /// The most bytes in the namespace. 0 refuses each push.
    storage_quota_bytes: ?u64 = null,
    /// Without it, CoreWeave chooses the first access. It has no effect on a namespace that exists.
    initial_access_configuration: ?ContainerRegistryInitialAccessConfiguration = null,

    pub const rules = .{ .name = rules_module.not_empty, .storage_quota_bytes = Rule.any };

    /// CoreWeave does not document whether two zones can have the same name. castor needs a difference to tell them apart.
    pub const key: Key = .{ .fields = &.{ "name", "zone" } };

    pub fn check(namespace: ContainerRegistryNamespace, scope: Scope) Error!void {
        const access = namespace.initial_access_configuration orelse return;
        try check_access(scope.at(.{ .list = "initial_access_configuration" }), access.policy_sets, access.request_ip_acl);
    }
};

/// Who can push and pull the images of a namespace.
pub const ContainerRegistryAccessConfiguration = struct {
    namespace: Handle(ContainerRegistryNamespace),
    /// From the ID of a policy set to the set. `{}` lets nobody in.
    policy_sets: PolicySets,
    request_ip_acl: ?ContainerRegistryRequestIpAcl = null,

    pub const key: Key = .{ .fields = &.{"namespace"} };
    pub const parent = "namespace";

    pub fn check(configuration: ContainerRegistryAccessConfiguration, scope: Scope) Error!void {
        try check_access(scope, configuration.policy_sets, configuration.request_ip_acl);
    }
};

fn check_access(scope: Scope, policy_sets: PolicySets, request_ip_acl: ?ContainerRegistryRequestIpAcl) Error!void {
    var count: usize = 0;
    for (policy_sets.entries) |set| {
        try checks.check_key(scope, "policy_sets", set.key);
        for (set.value.rules.entries) |rule| try checks.check_key(scope.at(.{ .list = "policy_sets", .key = set.key }), "rules", rule.key);
        count += set.value.rules.entries.len;
    }
    try checks.check_count(scope, "policy_sets", count, limits.registry_policy_rules_max, "rules");
    if (request_ip_acl) |acl| try acl.check(scope.at(.{ .list = "request_ip_acl" }));
}

/// Which images CoreWeave deletes from the repositories of a namespace.
pub const ContainerRegistryLifecycleRule = struct {
    /// The regular expression, in the syntax of RE2, that the image must match.
    regex: []const u8,
    /// Such as `2592000s`.
    older_than: ?[]const u8 = null,
    /// How many of the newest images stay.
    keep_newest: ?u32 = null,

    pub const rules = .{
        .regex = rules_module.not_empty,
        .older_than = Rule{ .format = .{ .is_valid = is_duration, .description = "a number of seconds such as 2592000s" } },
        .keep_newest = Rule{ .range = limits.registry_keep_newest },
    };
};

pub const ContainerRegistryLifecyclePolicy = struct {
    namespace: Handle(ContainerRegistryNamespace),
    enabled: bool = false,
    /// From the ID of a rule to the rule.
    rules: Dict([]const u8, ContainerRegistryLifecycleRule),

    pub const key: Key = .{ .fields = &.{"namespace"} };
    pub const parent = "namespace";

    pub fn check(policy: ContainerRegistryLifecyclePolicy, scope: Scope) Error!void {
        for (policy.rules.entries) |rule| {
            try checks.check_key(scope, "rules", rule.key);
            if (rule.value.older_than == null and rule.value.keep_newest == null) return scope.at(.{ .list = "rules", .key = rule.key }).fail("the rule needs older_than or keep_newest", .{});
        }
    }
};

/// Whether the text is a whole number of seconds that is not zero, in the form of protobuf.
fn is_duration(text: []const u8) bool {
    const digits = std.mem.cutSuffix(u8, text, "s") orelse return false;
    return (text_module.parse_number(digits, std.math.maxInt(u32)) orelse 0) > 0;
}

test "the age of an image" {
    for ([_][]const u8{ "1s", "2592000s" }) |text| try std.testing.expect(is_duration(text));
    for ([_][]const u8{ "", "s", "0s", "1", "01s", "1.5s", "30d", "-1s" }) |text| try std.testing.expect(!is_duration(text));
}
