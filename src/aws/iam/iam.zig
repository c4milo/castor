//! AWS Identity and Access Management.
//!
//! A policy document in an answer is URL-encoded, as RFC 3986 says.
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
/// Gives the profile with its role.
pub const GetInstanceProfile = types.GetInstanceProfile;
/// Gives no document. `GetPolicyVersion` gives it.
pub const GetPolicy = types.GetPolicy;
pub const GetPolicyVersion = types.GetPolicyVersion;
/// Gives the role with its trust policy.
pub const GetRole = types.GetRole;
/// Gives an inline policy.
pub const GetRolePolicy = types.GetRolePolicy;
/// Lists the managed policies of a role.
pub const ListAttachedRolePolicies = types.ListAttachedRolePolicies;
/// Lists the names of a role's inline policies.
pub const ListRolePolicies = types.ListRolePolicies;
/// Replaces the inline policy of the role that has the same name.
pub const PutRolePolicy = types.PutRolePolicy;
