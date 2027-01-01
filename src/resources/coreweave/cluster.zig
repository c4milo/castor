//! CoreWeave Kubernetes Service: `coreweave.cks_cluster`.
const std = @import("std");
const alondra = @import("alondra");
const block_checks = @import("block_checks.zig");
const checks = @import("../checks.zig");
const dique = @import("dique");
const ip_block = @import("ip_block.zig");
const limits = @import("../../limits.zig");
const network = @import("network.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");
const AvailabilityZone = @import("zone.zig").AvailabilityZone;

const Error = alondra.Error;
const Family = @import("../../builtin/cidr.zig").Family;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const text_module = dique.text;

/// The ports that Kubernetes can give to a Service of the type NodePort.
pub const NodePortRange = struct {
    start: u32,
    end: u32,

    pub const rules = .{ .start = Rule{ .range = limits.port }, .end = Rule{ .range = limits.port } };
};

/// How the Kubernetes API server checks the tokens of an OpenID Connect issuer.
pub const Oidc = struct {
    issuer_url: []const u8,
    client_id: []const u8,
    /// The certificate of the issuer's authority, as PEM in base 64.
    ca: ?[]const u8 = null,
    username_claim: ?[]const u8 = null,
    username_prefix: ?[]const u8 = null,
    groups_claim: ?[]const u8 = null,
    groups_prefix: ?[]const u8 = null,
    required_claim: ?[]const u8 = null,
    /// Such as `SIGNING_ALGORITHM_RS256`. The documents of CoreWeave do not list the others.
    signing_algs: []const []const u8 = &.{},
    /// The group that gets the role cluster-admin.
    admin_group_binding: ?[]const u8 = null,

    pub const rules = .{
        .issuer_url = rules_module.url,
        .client_id = rules_module.not_empty,
        .ca = rules_module.base64,
        .username_claim = rules_module.not_empty,
        .username_prefix = rules_module.not_empty,
        .groups_claim = rules_module.not_empty,
        .groups_prefix = rules_module.not_empty,
        .required_claim = rules_module.not_empty,
        .signing_algs = rules_module.not_empty,
        .admin_group_binding = rules_module.not_empty,
    };
};

/// A server that the Kubernetes API server asks who a person is, or what they may do.
pub const ClusterWebhook = struct {
    server: []const u8,
    /// The certificate of the server's authority, as PEM in base 64.
    ca: ?[]const u8 = null,

    pub const rules = .{ .server = rules_module.url, .ca = rules_module.base64 };
};

/// Lets the people of a tailnet reach the cluster.
pub const ClusterTailscale = struct {
    /// The client ID of a federated identity at Tailscale.
    client_id: []const u8,

    pub const rules = .{ .client_id = rules_module.not_blank(limits.tailscale_client_id_characters_max) };
};

/// The clients on the internet that can reach the Kubernetes API server without the login of CoreWeave.
pub const KubeApiPublicAccess = struct {
    /// An empty list is every client.
    allow_cidrs: []const []const u8,
    /// They win over `allow_cidrs`.
    deny_cidrs: []const []const u8 = &.{},

    pub const rules = .{ .allow_cidrs = Rule.custom, .deny_cidrs = Rule.custom };

    fn check(access: KubeApiPublicAccess, scope: Scope) Error!void {
        try block_checks.check_blocks(scope, "allow_cidrs", access.allow_cidrs, block_checks.check_network);
        try block_checks.check_blocks(scope, "deny_cidrs", access.deny_cidrs, block_checks.check_network);
    }
};

pub const KubeApiAccess = struct { public: KubeApiPublicAccess };

/// The prefixes of the VPC in which the control plane gets addresses. They have the type `PRIVATE_ACCESS`.
pub const ClusterPrivateAccess = struct {
    prefix_name_ipv4: ?[]const u8 = null,
    prefix_name_ipv6: ?[]const u8 = null,

    pub const rules = .{ .prefix_name_ipv4 = Rule.custom, .prefix_name_ipv6 = Rule.custom };

    fn check(access: ClusterPrivateAccess, scope: Scope, vpc: network.NetworkingVpc) Error!void {
        if (access.prefix_name_ipv4 == null and access.prefix_name_ipv6 == null) return scope.fail("it needs prefix_name_ipv4 or prefix_name_ipv6", .{});
        if (access.prefix_name_ipv4) |name| try check_prefix(scope.at(.{ .list = "prefix_name_ipv4" }), vpc, name, .ipv4);
        if (access.prefix_name_ipv6) |name| try check_prefix(scope.at(.{ .list = "prefix_name_ipv6" }), vpc, name, .ipv6);
    }

    fn check_prefix(scope: Scope, vpc: network.NetworkingVpc, name: []const u8, family: Family) Error!void {
        const prefix = try find_prefix(scope, vpc, name, family);
        if (prefix.type != .PRIVATE_ACCESS) return scope.fail("the prefix \"{s}\" does not have the type PRIVATE_ACCESS", .{name});
    }
};

pub const CksCluster = struct {
    name: []const u8,
    zone: AvailabilityZone,
    vpc: alondra.Handle(network.NetworkingVpc),
    /// The minor version of Kubernetes, such as `v1.38`.
    version: []const u8,
    /// The names of prefixes in `vpc_prefixes` of the VPC.
    pod_cidr_name: []const u8,
    service_cidr_name: []const u8,
    internal_lb_cidr_names: []const []const u8,
    pod_cidr_name_v6: ?[]const u8 = null,
    service_cidr_name_v6: ?[]const u8 = null,
    internal_lb_cidr_names_v6: []const []const u8 = &.{},
    /// Whether the internet can reach the Kubernetes API server.
    public: bool = false,
    additional_server_sans: []const []const u8 = &.{},
    kube_api_access: ?KubeApiAccess = null,
    private_access: ?ClusterPrivateAccess = null,
    /// The audit policy of Kubernetes, in base 64.
    audit_policy: ?[]const u8 = null,
    /// The JSON of what differs from the default in the configuration of the kubelet on each Node.
    kubelet: ?[]const u8 = null,
    node_port_range: ?NodePortRange = null,
    oidc: ?Oidc = null,
    authn_webhook: ?ClusterWebhook = null,
    authz_webhook: ?ClusterWebhook = null,
    tailscale: ?ClusterTailscale = null,
    /// The cluster whose storage this one uses too.
    shared_storage_cluster: ?alondra.Handle(CksCluster) = null,

    pub const rules = .{
        .name = Rule{ .format = .{ .is_valid = is_cluster_name, .description = std.fmt.comptimePrint("a cluster name: 1 to {d} lowercase letters, digits and hyphens, with a letter or a digit at each end", .{limits.coreweave_name_characters_max}) } },
        .version = Rule{ .format = .{ .is_valid = is_version, .description = "a minor version of Kubernetes such as v1.38" } },
        .pod_cidr_name = Rule.custom,
        .service_cidr_name = Rule.custom,
        .internal_lb_cidr_names = Rule.custom,
        .pod_cidr_name_v6 = Rule.custom,
        .service_cidr_name_v6 = Rule.custom,
        .internal_lb_cidr_names_v6 = Rule.custom,
        .additional_server_sans = rules_module.not_empty,
        .audit_policy = rules_module.base64,
        .kubelet = rules_module.json_object,
    };

    /// CoreWeave does not document whether two clusters can have the same name. castor needs a difference to tell them apart.
    pub const key: Key = .{ .fields = &.{ "name", "zone" } };

    pub fn check(cluster: CksCluster, scope: Scope) Error!void {
        const vpc = scope.resources.get(cluster.vpc);
        if (vpc.zone != cluster.zone) return scope.refuse("vpc", "{s} is in {t}, and not in {t}", .{ vpc.name, vpc.zone, cluster.zone });
        try cluster.check_prefixes(scope, vpc);
        try checks.check_count(scope, "additional_server_sans", cluster.additional_server_sans.len, limits.additional_server_sans_max, "names");
        try scope.check_unique("additional_server_sans", cluster.additional_server_sans);
        if (cluster.kube_api_access) |access| try access.public.check(scope.at(.{ .list = "kube_api_access" }).at(.{ .list = "public" }));
        if (cluster.private_access) |access| try access.check(scope.at(.{ .list = "private_access" }), vpc);
        if (rules_module.is_empty_json_object(cluster.kubelet orelse "")) return scope.refuse("kubelet", "the object is empty", .{});
        const range = cluster.node_port_range orelse return;
        if (range.end < range.start) return scope.at(.{ .list = "node_port_range" }).refuse("end", "{d} is less than start, {d}", .{ range.end, range.start });
    }

    fn check_prefixes(cluster: CksCluster, scope: Scope, vpc: network.NetworkingVpc) Error!void {
        const names: PrefixNames = .{ .cluster = cluster, .vpc = vpc };
        try names.check(scope.at(.{ .list = "pod_cidr_name" }), cluster.pod_cidr_name, .ipv4);
        try names.check(scope.at(.{ .list = "service_cidr_name" }), cluster.service_cidr_name, .ipv4);
        try names.check_list(scope, "internal_lb_cidr_names", cluster.internal_lb_cidr_names, .ipv4);
        const pod = cluster.pod_cidr_name_v6;
        const service = cluster.service_cidr_name_v6;
        if (pod == null and service == null and cluster.internal_lb_cidr_names_v6.len == 0) return;
        if (pod == null or service == null) return scope.fail("pod_cidr_name_v6, service_cidr_name_v6 and internal_lb_cidr_names_v6 need each other", .{});
        try names.check(scope.at(.{ .list = "pod_cidr_name_v6" }), pod.?, .ipv6);
        try names.check(scope.at(.{ .list = "service_cidr_name_v6" }), service.?, .ipv6);
        try names.check_list(scope, "internal_lb_cidr_names_v6", cluster.internal_lb_cidr_names_v6, .ipv6);
    }
};

/// Checks the names by which a cluster refers to the prefixes of its VPC.
const PrefixNames = struct {
    cluster: CksCluster,
    vpc: network.NetworkingVpc,

    /// `scope` names the parameter, or the element of the list, that has the name.
    fn check(names: PrefixNames, scope: Scope, name: []const u8, family: Family) Error!void {
        _ = try find_prefix(scope, names.vpc, name, family);
        if (names.count_uses(name) > 1) return scope.fail("the cluster uses the prefix \"{s}\" twice", .{name});
    }

    fn check_list(names: PrefixNames, scope: Scope, parameter: []const u8, list: []const []const u8, family: Family) Error!void {
        if (list.len == 0) return scope.refuse(parameter, "the cluster needs a prefix for its internal load balancers", .{});
        for (list, 0..) |name, index| try names.check(scope.at(.{ .list = parameter, .index = index }), name, family);
    }

    fn count_uses(names: PrefixNames, name: []const u8) usize {
        const cluster = names.cluster;
        var count: usize = 0;
        for ([_]?[]const u8{ cluster.pod_cidr_name, cluster.service_cidr_name, cluster.pod_cidr_name_v6, cluster.service_cidr_name_v6 }) |other| {
            if (std.mem.eql(u8, other orelse continue, name)) count += 1;
        }
        for ([_][]const []const u8{ cluster.internal_lb_cidr_names, cluster.internal_lb_cidr_names_v6 }) |list| {
            for (list) |other| count += @intFromBool(std.mem.eql(u8, other, name));
        }
        return count;
    }
};

/// The prefix with this name in the VPC. `scope` names the parameter, or the element of the list, that has the name.
fn find_prefix(scope: Scope, vpc: network.NetworkingVpc, name: []const u8, family: Family) Error!network.VpcPrefix {
    const prefix = vpc.find_prefix(name) orelse return scope.fail("the VPC {s} has no prefix with the name \"{s}\" in vpc_prefixes", .{ vpc.name, name });
    // The VPC passed its check.
    const actual = ip_block.parse_any_address(prefix.value).?.first_address.family;
    if (actual != family) return scope.fail("the prefix \"{s}\" is {s}, and not {s}", .{ name, ip_block.name_of(actual), ip_block.name_of(family) });
    return prefix;
}

fn is_cluster_name(name: []const u8) bool {
    return name.len <= limits.coreweave_name_characters_max and rules_module.is_lowercase_label(name);
}

fn is_version(text: []const u8) bool {
    const minor = std.mem.cutPrefix(u8, text, "v1.") orelse return false;
    return text_module.parse_number(minor, std.math.maxInt(u16)) != null;
}

test "the names of clusters, and the versions of Kubernetes" {
    for ([_][]const u8{ "a", "training-1", "1a", "a" ** 30 }) |name| try std.testing.expect(is_cluster_name(name));
    for ([_][]const u8{ "", "-a", "a-", "A", "a_b", "a.b", "a" ** 31 }) |name| try std.testing.expect(!is_cluster_name(name));
    for ([_][]const u8{ "v1.9", "v1.38" }) |version| try std.testing.expect(is_version(version));
    for ([_][]const u8{ "", "1.38", "v1", "v1.", "v1.38.2", "v2.0", "v1.038" }) |version| try std.testing.expect(!is_version(version));
}
