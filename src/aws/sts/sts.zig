//! AWS Security Token Service. It says who the credentials belong to, and gives the temporary credentials of a role.
const types = @import("types.zig");

pub const service = types.service_metadata;

/// Gives credentials of a role. The caller must have the permission, and the role must trust the caller. The answer has a
/// secret key and a session token, so wipe the memory of the answer and the body of the response after the use.
pub const AssumeRole = types.AssumeRole;
/// Does the same for the token of an identity provider that speaks OpenID Connect. The request has no signature:
/// `aws.write_unsigned` writes it.
pub const AssumeRoleWithWebIdentity = types.AssumeRoleWithWebIdentity;
/// Gives the account and the ARN of the credentials. It needs no permission.
pub const GetCallerIdentity = types.GetCallerIdentity;
