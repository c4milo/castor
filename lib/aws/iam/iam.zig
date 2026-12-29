//! AWS Identity and Access Management.
const types = @import("types.zig");

pub const service = types.service_metadata;

pub const Tag = types.Tag;

/// An instance profile has one role at most. AWS refuses a second one.
pub const AddRoleToInstanceProfile = types.AddRoleToInstanceProfile;
pub const AttachRolePolicy = types.AttachRolePolicy;
/// Not idempotent: AWS refuses a second instance profile with the same name.
pub const CreateInstanceProfile = types.CreateInstanceProfile;
/// Not idempotent: AWS refuses a second policy with the same name.
pub const CreatePolicy = types.CreatePolicy;
/// Not idempotent: AWS refuses a second role with the same name.
pub const CreateRole = types.CreateRole;
/// Replaces the inline policy of the role that has the same name.
pub const PutRolePolicy = types.PutRolePolicy;
