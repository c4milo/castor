//! A model that CoreWeave Inference serves: `coreweave.inference_deployment` and `coreweave.inference_hot_load`.
const std = @import("std");
const alondra = @import("alondra");
const block_checks = @import("block_checks.zig");
const checks = @import("../checks.zig");
const dique = @import("dique");
const inference = @import("inference.zig");
const limits = @import("../../limits.zig");
const MaskableText = @import("../../builtin/mask.zig").MaskableText;
const object_storage = @import("object_storage.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// The numbers of GPUs that an instance can have.
const gpu_counts = [_]u32{ 1, 2, 4, 8, 16, 32, 64 };

/// The one engine that can run the prefill and the decode of a model apart.
const prefill_decode_engine = "dynamo-vllm";

/// The program that runs the model.
pub const InferenceRuntime = struct {
    /// Such as `vllm`.
    engine: []const u8,
    /// Such as `0.8.5`. Without one, CoreWeave takes the newest.
    version: ?[]const u8 = null,
    engine_config: Tags = scope_module.no_tags,
    /// The environment variables of the engine.
    engine_env: alondra.Dict([]const u8, MaskableText) = .{ .entries = &.{} },

    pub const rules = .{
        .engine = rules_module.not_empty,
        .version = Rule{ .format = .{ .is_valid = is_version, .description = "a version with three numbers such as 0.8.5" } },
    };

    fn check(runtime: InferenceRuntime, scope: Scope) Error!void {
        try checks.check_texts(scope, "engine_config", runtime.engine_config);
        for (runtime.engine_env.entries) |entry| {
            const value = try scope.at(.{ .list = "engine_env", .key = entry.key }).check_maskable(null, entry.value);
            try checks.check_text(scope, "engine_env", entry.key, value);
        }
    }
};

/// What one replica of the model runs on.
pub const InferenceResources = struct {
    instance_type: []const u8,
    gpu_count: u32,

    pub const rules = .{ .instance_type = rules_module.not_empty, .gpu_count = Rule.custom };

    fn check(resources: InferenceResources, scope: Scope) Error!void {
        if (std.mem.findScalar(u32, &gpu_counts, resources.gpu_count) == null) return scope.refuse("gpu_count", "{d} is not 1, 2, 4, 8, 16, 32 or 64", .{resources.gpu_count});
    }
};

pub const InferenceModel = struct {
    /// What a request calls the model. The deployments of one gateway with the same name share the traffic.
    name: []const u8,
    bucket: Handle(object_storage.ObjectStorageBucket),
    /// Where the files of the model are in the bucket.
    path: []const u8,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_min = limits.inference_model_name_characters_min, .characters_max = limits.inference_model_name_characters_max } },
        .path = rules_module.not_empty,
    };
};

pub const InferenceCapacityClass = enum { CAPACITY_CLASS_RESERVED, CAPACITY_CLASS_PREEMPTIBLE };

/// How many replicas run.
pub const InferenceAutoscaling = struct {
    min: u32,
    max: u32,
    /// Which deployment gets capacity first. A higher number wins, and 0 is the same as no value.
    priority: ?u32 = null,
    /// The first class with capacity wins.
    capacity_classes: []const InferenceCapacityClass = &.{},
    /// The first claim with capacity wins. An empty list is every claim.
    claims: []const Handle(inference.InferenceCapacityClaim) = &.{},
    /// How many requests a replica should have at the same time.
    concurrency: ?u32 = null,

    pub const rules = .{
        .min = Rule{ .range = limits.one_or_more },
        .max = Rule{ .range = limits.one_or_more },
        .priority = Rule{ .range = limits.inference_priority },
        .concurrency = Rule{ .range = limits.one_or_more },
    };
};

/// `InferenceAutoscaling` for the prefill. The priority is that of the whole deployment.
pub const InferencePrefillAutoscaling = struct {
    min: u32,
    max: u32,
    capacity_classes: []const InferenceCapacityClass = &.{},
    claims: []const Handle(inference.InferenceCapacityClaim) = &.{},
    concurrency: ?u32 = null,

    pub const rules = .{
        .min = Rule{ .range = limits.one_or_more },
        .max = Rule{ .range = limits.one_or_more },
        .concurrency = Rule{ .range = limits.one_or_more },
    };
};

/// Checks what the two types of autoscaling have in common.
fn check_autoscaling(scope: Scope, autoscaling: anytype) Error!void {
    if (autoscaling.max < autoscaling.min) return scope.refuse("max", "{d} is less than min, {d}", .{ autoscaling.max, autoscaling.min });
    const classes = autoscaling.capacity_classes;
    try checks.refuse_repeated(scope, "capacity_classes", classes);
    try checks.check_count(scope, "claims", autoscaling.claims.len, limits.inference_claims_max, "claims");
    try scope.check_unique("claims", autoscaling.claims);
    if (autoscaling.claims.len == 0 or classes.len == 0) return;
    if (std.mem.findScalar(InferenceCapacityClass, classes, .CAPACITY_CLASS_RESERVED) == null) return scope.refuse("claims", "capacity_classes needs CAPACITY_CLASS_RESERVED too", .{});
}

pub const InferenceTraffic = struct {
    /// The part of the requests, compared with the other deployments of the same model.
    weight: u32,

    pub const rules = .{ .weight = Rule{ .range = limits.inference_traffic_weight } };
};

pub const InferenceEgressMode = enum { MODE_OPEN, MODE_CLOSED, MODE_ALLOW_LIST };

/// What the model can reach outside.
pub const InferenceEgress = struct {
    mode: InferenceEgressMode,
    allowed_destination_ip_ranges: []const []const u8 = &.{},

    pub const rules = .{ .allowed_destination_ip_ranges = Rule.custom };

    fn check(egress: InferenceEgress, scope: Scope) Error!void {
        const ranges = egress.allowed_destination_ip_ranges;
        if (egress.mode == .MODE_ALLOW_LIST and ranges.len == 0) return scope.refuse("allowed_destination_ip_ranges", "MODE_ALLOW_LIST needs a network", .{});
        if (egress.mode != .MODE_ALLOW_LIST and ranges.len > 0) return scope.refuse("allowed_destination_ip_ranges", "only MODE_ALLOW_LIST takes networks", .{});
        try checks.check_count(scope, "allowed_destination_ip_ranges", ranges.len, limits.inference_networks_max, "networks");
        try block_checks.check_blocks(scope, "allowed_destination_ip_ranges", ranges, block_checks.check_block);
    }
};

pub const InferenceTransitionMode = enum { TRANSITION_MODE_ASYNC };

/// Where the snapshots are that `coreweave.inference_hot_load` loads into the running model.
pub const InferenceHotLoadSource = struct {
    bucket: Handle(object_storage.ObjectStorageBucket),
    path_prefix: ?[]const u8 = null,
    transition_mode: InferenceTransitionMode,

    pub const rules = .{ .path_prefix = Rule{ .format = .{ .is_valid = is_path_prefix, .description = "a path such as runs/my-model, without a part \"..\"" } } };
};

/// Runs the prefill apart from the decode. `resources` and `autoscaling` of the deployment are then those of the decode.
pub const InferencePrefillDecode = struct {
    prefill_resources: InferenceResources,
    prefill_autoscaling: InferencePrefillAutoscaling,

    fn check(pd: InferencePrefillDecode, scope: Scope) Error!void {
        try pd.prefill_resources.check(scope.at(.{ .list = "prefill_resources" }));
        try check_autoscaling(scope.at(.{ .list = "prefill_autoscaling" }), pd.prefill_autoscaling);
    }
};

pub const InferenceDeployment = struct {
    name: []const u8,
    gateways: []const Handle(inference.InferenceGateway),
    disabled: bool = false,
    runtime: InferenceRuntime,
    resources: InferenceResources,
    model: InferenceModel,
    autoscaling: InferenceAutoscaling,
    traffic: ?InferenceTraffic = null,
    egress: ?InferenceEgress = null,
    hot_load: ?InferenceHotLoadSource = null,
    pd: ?InferencePrefillDecode = null,

    pub const rules = .{
        .name = rules_module.hostname_label,
        .gateways = Rule{ .non_empty = "the deployment needs a gateway" },
    };

    /// CoreWeave does not document whether two deployments can have the same name. castor needs a difference to tell them
    /// apart.
    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(deployment: InferenceDeployment, scope: Scope) Error!void {
        try scope.check_unique("gateways", deployment.gateways);
        try deployment.runtime.check(scope.at(.{ .list = "runtime" }));
        try deployment.resources.check(scope.at(.{ .list = "resources" }));
        try check_autoscaling(scope.at(.{ .list = "autoscaling" }), deployment.autoscaling);
        if (deployment.egress) |egress| try egress.check(scope.at(.{ .list = "egress" }));
        const pd = deployment.pd orelse return;
        if (!std.mem.eql(u8, deployment.runtime.engine, prefill_decode_engine)) return scope.refuse("pd", "only the engine {s} takes it", .{prefill_decode_engine});
        try pd.check(scope.at(.{ .list = "pd" }));
    }
};

pub const InferenceSnapshotType = enum { SNAPSHOT_TYPE_FULL, SNAPSHOT_TYPE_INCREMENTAL };

pub const InferencePromptCachePolicy = enum { PROMPT_CACHE_POLICY_PRESERVE, PROMPT_CACHE_POLICY_RESET_ALL };

pub const InferenceCompressionFormat = enum { COMPRESSION_FORMAT_ZSTD };

pub const InferenceChecksumFormat = enum { CHECKSUM_FORMAT_ADLER32 };

const identity_rule: Rule = .{ .text = .{ .characters_max = limits.inference_snapshot_identity_characters_max } };

/// How a snapshot with only the changes depends on the one before it.
pub const InferenceIncrementalSnapshotMetadata = struct {
    previous_snapshot_identity: []const u8,
    compression_format: InferenceCompressionFormat,
    checksum_format: InferenceChecksumFormat,

    pub const rules = .{ .previous_snapshot_identity = identity_rule };
};

/// Loads a snapshot into a running deployment. CoreWeave does it once.
pub const InferenceHotLoad = struct {
    deployment: Handle(InferenceDeployment),
    /// The name of the snapshot after `path_prefix` in the bucket.
    identity: []const u8,
    type: InferenceSnapshotType,
    prompt_cache_policy: InferencePromptCachePolicy = .PROMPT_CACHE_POLICY_PRESERVE,
    incremental_snapshot_metadata: ?InferenceIncrementalSnapshotMetadata = null,

    pub const rules = .{ .identity = identity_rule };

    /// CoreWeave can load the same snapshot twice. castor needs a difference to tell two loads apart.
    pub const key: Key = .{ .fields = &.{ "deployment", "identity" } };
    pub const parent = "deployment";

    pub fn check(load: InferenceHotLoad, scope: Scope) Error!void {
        const deployment = scope.resources.get(load.deployment);
        if (deployment.hot_load == null) return scope.refuse("deployment", "{s} has no hot_load", .{deployment.name});
        if (!is_path_segment(load.identity)) return scope.refuse("identity", "\"{s}\" is not one part of a path", .{load.identity});
        const has_metadata = load.incremental_snapshot_metadata != null;
        if (load.type == .SNAPSHOT_TYPE_INCREMENTAL and !has_metadata) return scope.refuse("type", "{t} needs incremental_snapshot_metadata", .{load.type});
        if (load.type == .SNAPSHOT_TYPE_FULL and has_metadata) return scope.refuse("incremental_snapshot_metadata", "{t} takes none", .{load.type});
    }
};

fn is_version(text: []const u8) bool {
    _ = std.SemanticVersion.parse(text) catch return false;
    return true;
}

fn is_path_prefix(text: []const u8) bool {
    if (!rules_module.is_not_empty(text)) return false;
    var parts = std.mem.splitScalar(u8, text, '/');
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

fn is_path_segment(text: []const u8) bool {
    return !checks.is_one_of(text, &.{ ".", ".." }) and std.mem.findScalar(u8, text, '/') == null;
}

test "the versions and the paths" {
    for ([_][]const u8{ "0.8.5", "1.2.3-rc.1", "1.2.3+a" }) |text| try std.testing.expect(is_version(text));
    for ([_][]const u8{ "", "0.8", "v0.8.5", "latest", "01.2.3" }) |text| try std.testing.expect(!is_version(text));
    for ([_][]const u8{ "runs", "runs/my-model/", "a..b/c" }) |text| try std.testing.expect(is_path_prefix(text));
    for ([_][]const u8{ "", "..", "a/../b", "a/..", "a\n" }) |text| try std.testing.expect(!is_path_prefix(text));
    for ([_][]const u8{ "weight_v001", "...", "a.b" }) |text| try std.testing.expect(is_path_segment(text));
    for ([_][]const u8{ ".", "..", "a/b" }) |text| try std.testing.expect(!is_path_segment(text));
}
