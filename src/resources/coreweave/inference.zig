//! What the models of CoreWeave Inference run on and behind: `coreweave_inference_capacity_claim` and
//! `coreweave_inference_gateway`.
const std = @import("std");
const alondra = @import("alondra");
const block_checks = @import("block_checks.zig");
const checks = @import("../checks.zig");
const dique = @import("dique");
const domain_name = @import("../domain_name.zig");
const limits = @import("../../limits.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");
const AvailabilityZone = @import("zone.zig").AvailabilityZone;

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

pub const InferenceCapacityType = enum { CAPACITY_TYPE_MANAGED };

/// The instances that a claim reserves.
pub const InferenceCapacityClaimResources = struct {
    /// Such as `gb200-4x`.
    instance_type: []const u8,
    instance_count: u32,
    capacity_type: InferenceCapacityType,
    /// CoreWeave takes a list, but only one zone.
    zones: []const AvailabilityZone,

    pub const rules = .{
        .instance_type = rules_module.not_empty,
        .instance_count = Rule{ .range = limits.one_or_more },
    };
};

/// A reservation of instances for deployments.
pub const InferenceCapacityClaim = struct {
    name: []const u8,
    resources: InferenceCapacityClaimResources,

    pub const rules = .{ .name = rules_module.hostname_label };

    /// CoreWeave does not document whether two claims can have the same name. castor needs a difference to tell them apart.
    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(claim: InferenceCapacityClaim, scope: Scope) Error!void {
        const count = claim.resources.zones.len;
        if (count != 1) return scope.at(.{ .list = "resources" }).refuse("zones", "a claim has exactly one zone, and not {d}", .{count});
    }
};

/// Takes the access tokens of CoreWeave.
pub const InferenceCoreweaveAuth = struct {};

/// Takes the keys of Weights & Biases.
pub const InferenceWeightsAndBiasesAuth = struct {
    enable_usage_reports: ?bool = null,
    enable_rate_limiting: ?bool = null,
};

/// Who a gateway lets in.
pub const InferenceGatewayAuth = struct {
    coreweave: ?InferenceCoreweaveAuth = null,
    weights_and_biases: ?InferenceWeightsAndBiasesAuth = null,
};

pub const InferenceApiType = enum { API_TYPE_OPENAI };

/// Reads the name of the model in the body of the request.
pub const InferenceBodyBasedRouting = struct { api_type: InferenceApiType };

/// Reads the name of the model in a header.
pub const InferenceHeaderBasedRouting = struct {
    header_name: []const u8,

    pub const rules = .{ .header_name = Rule{ .text = .{ .characters_max = limits.inference_header_name_characters_max } } };
};

/// Reads the name of the model in the first part of the path.
pub const InferencePathBasedRouting = struct {};

/// How a gateway finds the model of a request.
pub const InferenceGatewayRouting = struct {
    body_based: ?InferenceBodyBasedRouting = null,
    header_based: ?InferenceHeaderBasedRouting = null,
    path_based: ?InferencePathBasedRouting = null,
};

pub const InferenceEdgeProxyMode = enum { EDGE_PROXY_MODE_MANAGED, EDGE_PROXY_MODE_DIRECT };

pub const InferenceEndpointConfiguration = struct {
    /// More names for the gateway. You point each one at the gateway yourself.
    additional_dns: []const []const u8 = &.{},
    /// The networks of the clients. An empty list is every network.
    allowed_source_ip_ranges: []const []const u8 = &.{},
    edge_proxy_mode: ?InferenceEdgeProxyMode = null,

    pub const rules = .{
        .additional_dns = Rule{ .format = .{ .is_valid = domain_name.is_domain_name, .description = "a domain name such as models.example.com, without a dot at its end" } },
        .allowed_source_ip_ranges = Rule.custom,
    };

    fn check(endpoint: InferenceEndpointConfiguration, scope: Scope) Error!void {
        try checks.refuse_repeated(scope, "additional_dns", endpoint.additional_dns);
        try checks.check_count(scope, "allowed_source_ip_ranges", endpoint.allowed_source_ip_ranges.len, limits.inference_networks_max, "networks");
        try block_checks.check_blocks(scope, "allowed_source_ip_ranges", endpoint.allowed_source_ip_ranges, block_checks.check_block);
    }
};

/// The address that clients send their requests to.
pub const InferenceGateway = struct {
    name: []const u8,
    /// Where the deployments behind the gateway can run.
    zones: []const AvailabilityZone,
    auth: InferenceGatewayAuth,
    routing: InferenceGatewayRouting,
    endpoint_configuration: ?InferenceEndpointConfiguration = null,

    pub const rules = .{
        .name = rules_module.hostname_label,
        .zones = Rule{ .non_empty = "the gateway needs a zone" },
    };

    /// The name is a part of the host name of the gateway.
    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(gateway: InferenceGateway, scope: Scope) Error!void {
        try dique.check_text(scope, "name", gateway.name, limits.inference_gateway_name_characters_max);
        try checks.refuse_repeated(scope, "zones", gateway.zones);
        try checks.check_exactly_one(scope.at(.{ .list = "auth" }), gateway.auth, &.{ "coreweave", "weights_and_biases" });
        try checks.check_exactly_one(scope.at(.{ .list = "routing" }), gateway.routing, &.{ "body_based", "header_based", "path_based" });
        if (gateway.endpoint_configuration) |endpoint| try endpoint.check(scope.at(.{ .list = "endpoint_configuration" }));
    }
};
