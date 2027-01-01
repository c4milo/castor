//! What the sandboxes on a runner can do: the argument `policy` of `coreweave.sandbox_managed_runner`.
const std = @import("std");
const alondra = @import("alondra");
const block_checks = @import("block_checks.zig");
const checks = @import("../checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const rules_module = @import("rules.zig");
const sandbox_network = @import("sandbox_network.zig");
const scope_module = @import("../scope.zig");
const Block = @import("../../builtin/cidr.zig").Block;

const Error = alondra.Error;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

/// The clients that the public API of the sandboxes takes requests from.
pub const SandboxSourceIpAllowlist = struct {
    /// An empty list refuses every client on the internet.
    cidrs: []const []const u8,

    pub const rules = .{ .cidrs = Rule.custom };

    fn check(allowlist: SandboxSourceIpAllowlist, scope: Scope) Error!void {
        const cidrs = allowlist.cidrs;
        try checks.check_count(scope, "cidrs", cidrs.len, limits.sandbox_source_networks_max, "networks");
        try block_checks.check_blocks(scope, "cidrs", cidrs, block_checks.check_canonical_network);
        var buffer: [limits.sandbox_source_networks_max]Block = undefined;
        const blocks = buffer[0..cidrs.len];
        // `check_blocks` took each text.
        for (blocks, cidrs) |*block, text| block.* = Block.parse(text) catch unreachable;
        for (blocks, 0..) |outer, outer_index| {
            for (blocks, 0..) |inner, inner_index| {
                if (outer_index != inner_index and outer.contains(inner)) return scope.refuse("cidrs", "{s} is in {s} already", .{ cidrs[inner_index], cidrs[outer_index] });
            }
        }
    }
};

pub const SandboxControlPlaneAccess = struct {
    /// Without a list, every client can send requests.
    source_ip_allowlist: ?SandboxSourceIpAllowlist = null,
};

/// For each container, unless the name ends in `_ceiling`: that is for the whole sandbox.
pub const SandboxResourceConstraints = struct {
    max_cpu: ?[]const u8 = null,
    max_memory: ?[]const u8 = null,
    min_cpu: ?[]const u8 = null,
    min_memory: ?[]const u8 = null,
    default_cpu: ?[]const u8 = null,
    default_memory: ?[]const u8 = null,
    cpu_ceiling: ?[]const u8 = null,
    memory_ceiling: ?[]const u8 = null,
    /// 0 allows no GPU. Without a value, there is no limit.
    max_gpu_count: ?u32 = null,
    require_limits: ?bool = null,

    pub const rules = .{
        .max_cpu = rules_module.quantity,
        .max_memory = rules_module.quantity,
        .min_cpu = rules_module.quantity,
        .min_memory = rules_module.quantity,
        .default_cpu = rules_module.quantity,
        .default_memory = rules_module.quantity,
        .cpu_ceiling = rules_module.quantity,
        .memory_ceiling = rules_module.quantity,
        .max_gpu_count = Rule.any,
    };
};

/// An empty list allows every registry or image.
pub const SandboxImageConstraints = struct {
    /// Such as `registry.example.com/team`.
    allowed_registries: []const []const u8 = &.{},
    allowed_images: []const []const u8 = &.{},

    pub const rules = .{ .allowed_registries = rules_module.not_empty, .allowed_images = rules_module.not_empty };
};

pub const SandboxRuntimeClass = enum { RUNTIME_CLASS_CPU_DEFAULT, RUNTIME_CLASS_CPU_NESTED_VIRT, RUNTIME_CLASS_CPU_SNAPSHOT_RESTORE, RUNTIME_CLASS_GPU_DEFAULT };

/// The RuntimeClass of Kubernetes for a runtime class of the sandboxes.
pub const SandboxRuntimeClassMapping = struct {
    runtime_class: SandboxRuntimeClass,
    kubernetes_runtime_class_name: ?[]const u8 = null,
    /// Takes the runtime of the Node.
    node_default: bool = false,

    pub const rules = .{ .kubernetes_runtime_class_name = rules_module.kubernetes_name };

    fn check(mapping: SandboxRuntimeClassMapping, scope: Scope) Error!void {
        try checks.check_exactly_one(scope, mapping, &.{ "kubernetes_runtime_class_name", "node_default" });
        const is_default = mapping.runtime_class == .RUNTIME_CLASS_CPU_DEFAULT or mapping.runtime_class == .RUNTIME_CLASS_GPU_DEFAULT;
        if (mapping.node_default and !is_default) return scope.refuse("node_default", "only RUNTIME_CLASS_CPU_DEFAULT and RUNTIME_CLASS_GPU_DEFAULT take it", .{});
    }
};

pub const SandboxSecurityConstraints = struct {
    allow_privileged: ?bool = null,
    /// The capabilities of Linux that a container can add. An empty list is none.
    allowed_capabilities: []const []const u8 = &.{},
    /// Such as `RuntimeDefault`.
    allowed_seccomp_profiles: []const []const u8 = &.{},
    /// The classes that a sandbox can ask for. An empty list is none.
    allowed_runtime_classes: []const []const u8 = &.{},
    default_cpu_runtime_class: ?[]const u8 = null,
    default_gpu_runtime_class: ?[]const u8 = null,
    /// It replaces the three arguments before it.
    runtime_class_mappings: []const SandboxRuntimeClassMapping = &.{},

    pub const rules = .{
        .allowed_capabilities = rules_module.not_empty,
        .allowed_seccomp_profiles = rules_module.not_empty,
        .allowed_runtime_classes = rules_module.not_empty,
        .default_cpu_runtime_class = rules_module.not_empty,
        .default_gpu_runtime_class = rules_module.not_empty,
    };

    fn check(security: SandboxSecurityConstraints, scope: Scope) Error!void {
        try security.check_default(scope, "default_cpu_runtime_class", security.default_cpu_runtime_class);
        try security.check_default(scope, "default_gpu_runtime_class", security.default_gpu_runtime_class);
        const mappings = security.runtime_class_mappings;
        if (mappings.len == 0) return;
        const has_classes = security.allowed_runtime_classes.len > 0 or security.default_cpu_runtime_class != null or security.default_gpu_runtime_class != null;
        if (has_classes) return scope.refuse("runtime_class_mappings", "it replaces allowed_runtime_classes, default_cpu_runtime_class and default_gpu_runtime_class", .{});
        for (mappings, 0..) |mapping, index| try mapping.check(scope.at(.{ .list = "runtime_class_mappings", .index = index }));
        try checks.refuse_repeated_field(scope, "runtime_class_mappings", mappings, "runtime_class");
    }

    fn check_default(security: SandboxSecurityConstraints, scope: Scope, field: []const u8, class: ?[]const u8) Error!void {
        const allowed = security.allowed_runtime_classes;
        if (allowed.len == 0 or checks.is_one_of(class orelse return, allowed)) return;
        return scope.refuse(field, "allowed_runtime_classes has no \"{s}\"", .{class.?});
    }
};

pub const SandboxInstanceConstraints = struct {
    /// An empty list allows every type of the runner.
    allowed_instance_types: []const []const u8,

    pub const rules = .{ .allowed_instance_types = rules_module.not_empty };
};

pub const SandboxLifecycleConstraints = struct {
    /// 0 takes the default of CoreWeave.
    default_lifetime_seconds: u32,

    pub const rules = .{ .default_lifetime_seconds = Rule{ .range = limits.sandbox_lifetime_seconds } };
};

pub const SandboxMetadataConstraints = struct {
    /// The starts of the names of annotations that a sandbox cannot have.
    denied_annotation_prefixes: []const []const u8 = &.{},
    /// 0 is no limit.
    max_annotation_count: ?u32 = null,

    pub const rules = .{ .denied_annotation_prefixes = rules_module.not_empty, .max_annotation_count = Rule.any };
};

pub const SandboxVolumeConstraints = struct {
    max_size: []const u8,

    pub const rules = .{ .max_size = rules_module.quantity };
};

/// A group without a value limits nothing.
pub const SandboxConstraints = struct {
    resources: ?SandboxResourceConstraints = null,
    image: ?SandboxImageConstraints = null,
    network: ?sandbox_network.SandboxNetworkConstraints = null,
    security: ?SandboxSecurityConstraints = null,
    instance: ?SandboxInstanceConstraints = null,
    lifecycle: ?SandboxLifecycleConstraints = null,
    metadata: ?SandboxMetadataConstraints = null,
    volumes: ?SandboxVolumeConstraints = null,
};

/// `SandboxPolicy()` limits nothing.
pub const SandboxPolicy = struct {
    display_name: ?[]const u8 = null,
    control_plane_access: ?SandboxControlPlaneAccess = null,
    constraints: ?SandboxConstraints = null,

    pub const rules = .{ .display_name = rules_module.not_empty };

    pub fn check(policy: SandboxPolicy, scope: Scope) Error!void {
        if (policy.control_plane_access) |access| {
            if (access.source_ip_allowlist) |allowlist| try allowlist.check(scope.at(.{ .list = "control_plane_access" }).at(.{ .list = "source_ip_allowlist" }));
        }
        const constraints = policy.constraints orelse return;
        const inner = scope.at(.{ .list = "constraints" });
        if (constraints.network) |network| try network.check(inner.at(.{ .list = "network" }));
        if (constraints.security) |security| try security.check(inner.at(.{ .list = "security" }));
    }
};
