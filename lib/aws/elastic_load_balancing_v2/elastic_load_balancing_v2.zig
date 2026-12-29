//! Elastic Load Balancing v2, for network load balancers.
const types = @import("types.zig");

pub const service = types.service_metadata;

/// Idempotent: a second request with the same settings makes no second listener.
pub const CreateListener = types.CreateListener;
/// Idempotent: a second request with the same settings makes no second load balancer.
pub const CreateLoadBalancer = types.CreateLoadBalancer;
/// Idempotent: a second request with the same settings makes no second target group.
pub const CreateTargetGroup = types.CreateTargetGroup;
pub const ModifyLoadBalancerAttributes = types.ModifyLoadBalancerAttributes;
pub const ModifyTargetGroupAttributes = types.ModifyTargetGroupAttributes;
pub const RegisterTargets = types.RegisterTargets;
