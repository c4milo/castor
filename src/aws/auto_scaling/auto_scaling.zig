//! Amazon EC2 Auto Scaling.
const types = @import("types.zig");

pub const service = types.service_metadata;

/// Not idempotent: AWS refuses a second group with the same name.
pub const CreateAutoScalingGroup = types.CreateAutoScalingGroup;
pub const DescribeAutoScalingGroups = types.DescribeAutoScalingGroups;
