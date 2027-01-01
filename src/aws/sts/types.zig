//! The requests, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
const outputs = @import("outputs.zig");

pub const service_metadata = struct {
    /// The first part of the host. It is also the name of the service in a signature.
    pub const endpoint_prefix = "sts";
    pub const api_version = "2011-06-15";
    /// The word before the number of a list element, as in `Tags.member.1.Key`.
    pub const list_member_name: ?[]const u8 = "member";
};

pub const AssumeRole = struct {
    role_arn: []const u8,
    role_session_name: []const u8,

    pub const constraints = .{
        .role_arn = .{ .min = 20, .max = 2048 },
        .role_session_name = .{ .min = 2, .max = 64 },
    };

    pub const service = service_metadata;
    pub const action = "AssumeRole";
    pub const Output = outputs.AssumeRoleResponse;
};

pub const AssumeRoleWithWebIdentity = struct {
    role_arn: []const u8,
    role_session_name: []const u8,
    web_identity_token: []const u8,

    pub const constraints = .{
        .role_arn = .{ .min = 20, .max = 2048 },
        .role_session_name = .{ .min = 2, .max = 64 },
        .web_identity_token = .{ .min = 4, .max = 20000 },
    };

    pub const service = service_metadata;
    pub const action = "AssumeRoleWithWebIdentity";
    pub const Output = outputs.AssumeRoleWithWebIdentityResponse;
};

pub const GetCallerIdentity = struct {
    pub const service = service_metadata;
    pub const action = "GetCallerIdentity";
    pub const Output = outputs.GetCallerIdentityResponse;
};
