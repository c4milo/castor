//! A program in a cluster that runs sandboxes for CoreWeave: `coreweave.sandbox_managed_runner`.
//!
//! No argument takes `spec.overrides.env` or `policy.base`. CoreWeave treats them as secrets, and each person who can read
//! the files could read them too.
const std = @import("std");
const alondra = @import("alondra");
const block_checks = @import("block_checks.zig");
const checks = @import("../checks.zig");
const cluster = @import("cluster.zig");
const dique = @import("dique");
const domain_name = @import("../domain_name.zig");
const limits = @import("../../limits.zig");
const rules_module = @import("rules.zig");
const sandbox_policy = @import("sandbox_policy.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const text_module = dique.text;

/// The annotations of an object of Kubernetes. A value can be a certificate in PEM form.
const annotations_rule: Rule = .file_text;

pub const SandboxReleaseChannel = enum { RELEASE_CHANNEL_STABLE, RELEASE_CHANNEL_RAPID };

/// When CoreWeave can update the runner, each time that the expression in `cron` matches.
pub const SandboxMaintenanceWindow = struct {
    /// Five fields in UTC, such as `0 2 * * SAT`.
    cron: []const u8,
    duration_seconds: u32,

    pub const rules = .{
        .cron = Rule{ .format = .{ .is_valid = is_cron, .description = "a cron expression with five fields such as 0 2 * * SAT" } },
        .duration_seconds = Rule{ .range = limits.maintenance_window_seconds },
    };
};

/// A time when CoreWeave cannot start an update.
pub const SandboxMaintenanceExclusion = struct {
    start_time: []const u8,
    /// The first moment after the exclusion.
    end_time: []const u8,
    reason: ?[]const u8 = null,

    pub const rules = .{ .start_time = rules_module.utc_time, .end_time = rules_module.utc_time, .reason = rules_module.not_empty };
};

pub const SandboxMaintenancePolicy = struct {
    /// An empty list is all the time.
    windows: []const SandboxMaintenanceWindow = &.{},
    exclusions: []const SandboxMaintenanceExclusion = &.{},

    fn check(policy: SandboxMaintenancePolicy, scope: Scope) Error!void {
        for (policy.exclusions, 0..) |exclusion, index| {
            // All the times have one form, so their texts are in the order of the times.
            if (std.mem.lessThan(u8, exclusion.start_time, exclusion.end_time)) continue;
            return scope.at(.{ .list = "exclusions", .index = index }).refuse("end_time", "{s} is not after start_time, {s}", .{ exclusion.end_time, exclusion.start_time });
        }
    }
};

pub const SandboxVolumes = struct {
    enabled: ?bool = null,
    /// An empty list is the default of CoreWeave.
    csi_driver_allowlist: []const []const u8 = &.{},

    pub const rules = .{ .csi_driver_allowlist = rules_module.not_empty };
};

pub const SandboxTenantMetrics = struct {
    enabled: ?bool = null,
    image: ?[]const u8 = null,

    pub const rules = .{ .image = rules_module.not_empty };
};

pub const SandboxImagePullPolicy = enum { SANDBOX_IMAGE_PULL_POLICY_IF_NOT_PRESENT, SANDBOX_IMAGE_PULL_POLICY_ALWAYS };

pub const SandboxImagePull = struct { policy: SandboxImagePullPolicy };

pub const SandboxClusterIp = struct {
    annotations: Tags = scope_module.no_tags,

    pub const rules = .{ .annotations = annotations_rule };
};

pub const SandboxLoadBalancerScope = enum { RUNNER_DATA_PLANE_SERVICE_SCOPE_PUBLIC, RUNNER_DATA_PLANE_SERVICE_SCOPE_PRIVATE };

pub const SandboxExternalTrafficPolicy = enum { RUNNER_DATA_PLANE_EXTERNAL_TRAFFIC_POLICY_CLUSTER, RUNNER_DATA_PLANE_EXTERNAL_TRAFFIC_POLICY_LOCAL };

pub const SandboxLoadBalancer = struct {
    /// CoreWeave does not document its default, and the internet can reach a public load balancer.
    scope: SandboxLoadBalancerScope,
    load_balancer_class: ?[]const u8 = null,
    annotations: Tags = scope_module.no_tags,
    /// The networks of the clients.
    source_ranges: []const []const u8 = &.{},
    external_traffic_policy: ?SandboxExternalTrafficPolicy = null,
    hostname: ?[]const u8 = null,

    pub const rules = .{
        .load_balancer_class = rules_module.not_empty,
        .annotations = annotations_rule,
        .source_ranges = Rule.custom,
        .hostname = Rule{ .format = .{ .is_valid = domain_name.is_domain_name, .description = "a domain name such as sandboxes.example.com, without a dot at its end" } },
    };
};

/// A way to the sandboxes that you make yourself.
pub const SandboxCustomDataPlane = struct {
    advertised_uri: []const u8,
    service_annotations: Tags = scope_module.no_tags,

    pub const rules = .{
        .advertised_uri = Rule{ .format = .{ .is_valid = is_absolute_uri, .description = "a URI with a scheme such as https://sandboxes.example.com" } },
        .service_annotations = annotations_rule,
    };
};

/// How clients connect to the sandboxes without the API of CoreWeave.
pub const SandboxDataPlane = struct {
    /// Lets no client connect.
    disabled: bool = false,
    cluster_ip: ?SandboxClusterIp = null,
    load_balancer: ?SandboxLoadBalancer = null,
    custom: ?SandboxCustomDataPlane = null,

    fn check(plane: SandboxDataPlane, scope: Scope) Error!void {
        try checks.check_exactly_one(scope, plane, &.{ "disabled", "cluster_ip", "load_balancer", "custom" });
        if (plane.cluster_ip) |cluster_ip| try checks.check_texts(scope.at(.{ .list = "cluster_ip" }), "annotations", cluster_ip.annotations);
        if (plane.custom) |custom| try checks.check_texts(scope.at(.{ .list = "custom" }), "service_annotations", custom.service_annotations);
        const balancer = plane.load_balancer orelse return;
        try checks.check_texts(scope.at(.{ .list = "load_balancer" }), "annotations", balancer.annotations);
        try block_checks.check_blocks(scope.at(.{ .list = "load_balancer" }), "source_ranges", balancer.source_ranges, block_checks.check_block);
    }
};

pub const SandboxTolerationOperator = enum { Equal, Exists };

pub const SandboxTaintEffect = enum { NoSchedule, PreferNoSchedule, NoExecute };

pub const SandboxToleration = struct {
    key: ?[]const u8 = null,
    operator: ?SandboxTolerationOperator = null,
    value: ?[]const u8 = null,
    /// Without one, the toleration is for every effect.
    effect: ?SandboxTaintEffect = null,

    pub const rules = .{ .key = rules_module.not_empty, .value = rules_module.not_empty };
};

pub const SandboxRunnerResources = struct {
    cpu_request: ?[]const u8 = null,
    memory_request: ?[]const u8 = null,
    cpu_limit: ?[]const u8 = null,
    memory_limit: ?[]const u8 = null,

    pub const rules = .{
        .cpu_request = rules_module.quantity,
        .memory_request = rules_module.quantity,
        .cpu_limit = rules_module.quantity,
        .memory_limit = rules_module.quantity,
    };
};

pub const SandboxScaling = struct {
    /// How many replicas run without autoscaling.
    replicas: ?u32 = null,
    autoscaling_enabled: ?bool = null,
    min_replicas: ?u32 = null,
    /// 0 is the same as no value.
    max_replicas: ?u32 = null,

    pub const rules = .{ .replicas = Rule.any, .min_replicas = Rule.any, .max_replicas = Rule.any };

    fn check(scaling: SandboxScaling, scope: Scope) Error!void {
        const min = scaling.min_replicas orelse return;
        const max = scaling.max_replicas orelse return;
        if (max != 0 and max < min) return scope.refuse("max_replicas", "{d} is less than min_replicas, {d}", .{ max, min });
    }
};

/// What differs from the default in the Pods of the runner. They are not the Pods of the sandboxes.
pub const SandboxOverrides = struct {
    /// The JSON of the `affinity` of a Pod.
    affinity: ?[]const u8 = null,
    node_selector: Tags = scope_module.no_tags,
    tolerations: []const SandboxToleration = &.{},
    resources: ?SandboxRunnerResources = null,
    annotations: Tags = scope_module.no_tags,
    labels: Tags = scope_module.no_tags,
    args: []const []const u8 = &.{},
    scaling: ?SandboxScaling = null,
    cpu_runtime_class: ?[]const u8 = null,
    gpu_runtime_class: ?[]const u8 = null,

    pub const rules = .{
        .affinity = rules_module.json_object,
        .annotations = annotations_rule,
        .args = rules_module.not_empty,
        .cpu_runtime_class = rules_module.not_empty,
        .gpu_runtime_class = rules_module.not_empty,
    };

    fn check(overrides: SandboxOverrides, scope: Scope) Error!void {
        try checks.check_texts(scope, "node_selector", overrides.node_selector);
        try checks.check_texts(scope, "annotations", overrides.annotations);
        try checks.check_texts(scope, "labels", overrides.labels);
        if (overrides.scaling) |scaling| try scaling.check(scope.at(.{ .list = "scaling" }));
    }
};

pub const SandboxRunnerSpec = struct {
    release_channel: ?SandboxReleaseChannel = null,
    maintenance_policy: ?SandboxMaintenancePolicy = null,
    enforce_resource_limits: ?bool = null,
    volumes: ?SandboxVolumes = null,
    tenant_metrics: ?SandboxTenantMetrics = null,
    image_pull: ?SandboxImagePull = null,
    data_plane: ?SandboxDataPlane = null,
    overrides: ?SandboxOverrides = null,

    fn check(spec: SandboxRunnerSpec, scope: Scope) Error!void {
        if (spec.maintenance_policy) |policy| try policy.check(scope.at(.{ .list = "maintenance_policy" }));
        if (spec.data_plane) |plane| try plane.check(scope.at(.{ .list = "data_plane" }));
        if (spec.overrides) |overrides| try overrides.check(scope.at(.{ .list = "overrides" }));
    }
};

/// It is in the zone of its cluster.
pub const SandboxManagedRunner = struct {
    runner_id: []const u8,
    cluster: alondra.Handle(cluster.CksCluster),
    runner_group_id: []const u8 = "default",
    display_name: ?[]const u8 = null,
    spec: ?SandboxRunnerSpec = null,
    policy: sandbox_policy.SandboxPolicy,

    pub const rules = .{
        .runner_id = rules_module.not_empty,
        .runner_group_id = rules_module.not_empty,
        .display_name = rules_module.not_empty,
    };

    pub const key: Key = .{ .fields = &.{"runner_id"} };
    pub const parent = "cluster";
    pub const name_field = "runner_id";

    pub fn check(runner: SandboxManagedRunner, scope: Scope) Error!void {
        if (runner.spec) |spec| try spec.check(scope.at(.{ .list = "spec" }));
        try runner.policy.check(scope.at(.{ .list = "policy" }));
    }
};

/// Whether the text has five fields with the characters of cron. CoreWeave checks the numbers.
fn is_cron(text: []const u8) bool {
    var fields = std.mem.splitScalar(u8, text, ' ');
    var count: usize = 0;
    while (fields.next()) |field| : (count += 1) {
        if (field.len == 0 or !text_module.has_only(field, std.ascii.isAlphanumeric, "*/,-")) return false;
    }
    return count == 5;
}

fn is_absolute_uri(text: []const u8) bool {
    const scheme, const rest = std.mem.cut(u8, text, "://") orelse return false;
    if (scheme.len == 0 or !std.ascii.isAlphabetic(scheme[0]) or !text_module.has_only(scheme, std.ascii.isAlphanumeric, "+-.")) return false;
    return rules_module.starts_with_host(rest);
}

test "the cron expressions and the URIs" {
    for ([_][]const u8{ "0 2 * * SAT", "*/15 0-6 1,15 * *" }) |text| try std.testing.expect(is_cron(text));
    for ([_][]const u8{ "", "0 2 * *", "0 2 * * SAT 2027", "0  2 * *", "@daily", "0 2 * * SAT;" }) |text| try std.testing.expect(!is_cron(text));
    for ([_][]const u8{ "https://sandboxes.example.com", "grpc+tls://10.0.0.1:443/a" }) |text| try std.testing.expect(is_absolute_uri(text));
    for ([_][]const u8{ "", "sandboxes.example.com", "https://", "https:///a", "://a", "1a://b", "https://a b" }) |text| try std.testing.expect(!is_absolute_uri(text));
}
