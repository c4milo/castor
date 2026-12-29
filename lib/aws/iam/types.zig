//! The requests, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
pub const service_metadata = struct {
    /// The first part of the host. It is also the name of the service in a signature.
    pub const endpoint_prefix = "iam";
    pub const api_version = "2010-05-08";
    /// The word before the number of a list element, as in `Tags.member.1.Key`.
    pub const list_member_name = "member";
};

pub const AddRoleToInstanceProfile = struct {
    instance_profile_name: []const u8,
    role_name: []const u8,

    pub const constraints = .{
        .instance_profile_name = .{ .min = 1, .max = 128 },
        .role_name = .{ .min = 1, .max = 64 },
    };

    pub const service = service_metadata;
    pub const action = "AddRoleToInstanceProfile";
};

pub const AttachRolePolicy = struct {
    role_name: []const u8,
    policy_arn: []const u8,

    pub const constraints = .{
        .role_name = .{ .min = 1, .max = 64 },
        .policy_arn = .{ .min = 20, .max = 2048 },
    };

    pub const service = service_metadata;
    pub const action = "AttachRolePolicy";
};

pub const CreateInstanceProfile = struct {
    instance_profile_name: []const u8,
    path: ?[]const u8 = null,
    tags: []const Tag = &.{},

    pub const constraints = .{
        .instance_profile_name = .{ .min = 1, .max = 128 },
        .path = .{ .min = 1, .max = 512 },
        .tags = .{ .min = 0, .max = 50 },
    };

    pub const service = service_metadata;
    pub const action = "CreateInstanceProfile";
};

pub const CreatePolicy = struct {
    policy_name: []const u8,
    path: ?[]const u8 = null,
    policy_document: []const u8,
    description: ?[]const u8 = null,
    tags: []const Tag = &.{},

    pub const constraints = .{
        .policy_name = .{ .min = 1, .max = 128 },
        .path = .{ .min = 1, .max = 512 },
        .policy_document = .{ .min = 1, .max = 131072 },
        .description = .{ .min = 0, .max = 1000 },
        .tags = .{ .min = 0, .max = 50 },
    };

    pub const service = service_metadata;
    pub const action = "CreatePolicy";
};

pub const CreateRole = struct {
    path: ?[]const u8 = null,
    role_name: []const u8,
    assume_role_policy_document: []const u8,
    description: ?[]const u8 = null,
    max_session_duration: ?i32 = null,
    max_signin_session_duration: ?i32 = null,
    permissions_boundary: ?[]const u8 = null,
    tags: []const Tag = &.{},

    pub const constraints = .{
        .path = .{ .min = 1, .max = 512 },
        .role_name = .{ .min = 1, .max = 64 },
        .assume_role_policy_document = .{ .min = 1, .max = 131072 },
        .description = .{ .min = 0, .max = 1000 },
        .max_session_duration = .{ .min = 3600, .max = 43200 },
        .max_signin_session_duration = .{ .min = 3600, .max = 7776000 },
        .permissions_boundary = .{ .min = 20, .max = 2048 },
        .tags = .{ .min = 0, .max = 50 },
    };

    pub const service = service_metadata;
    pub const action = "CreateRole";
};

pub const GetInstanceProfile = struct {
    instance_profile_name: []const u8,

    pub const constraints = .{
        .instance_profile_name = .{ .min = 1, .max = 128 },
    };

    pub const service = service_metadata;
    pub const action = "GetInstanceProfile";
};

pub const GetPolicy = struct {
    policy_arn: []const u8,

    pub const constraints = .{
        .policy_arn = .{ .min = 20, .max = 2048 },
    };

    pub const service = service_metadata;
    pub const action = "GetPolicy";
};

pub const GetPolicyVersion = struct {
    policy_arn: []const u8,
    version_id: []const u8,

    pub const constraints = .{
        .policy_arn = .{ .min = 20, .max = 2048 },
    };

    pub const service = service_metadata;
    pub const action = "GetPolicyVersion";
};

pub const GetRole = struct {
    role_name: []const u8,

    pub const constraints = .{
        .role_name = .{ .min = 1, .max = 64 },
    };

    pub const service = service_metadata;
    pub const action = "GetRole";
};

pub const GetRolePolicy = struct {
    role_name: []const u8,
    policy_name: []const u8,

    pub const constraints = .{
        .role_name = .{ .min = 1, .max = 64 },
        .policy_name = .{ .min = 1, .max = 128 },
    };

    pub const service = service_metadata;
    pub const action = "GetRolePolicy";
};

pub const ListAttachedRolePolicies = struct {
    role_name: []const u8,
    path_prefix: ?[]const u8 = null,
    marker: ?[]const u8 = null,
    max_items: ?i32 = null,

    pub const constraints = .{
        .role_name = .{ .min = 1, .max = 64 },
        .path_prefix = .{ .min = 1, .max = 512 },
        .marker = .{ .min = 1, .max = 320 },
        .max_items = .{ .min = 1, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "ListAttachedRolePolicies";
};

pub const ListRolePolicies = struct {
    role_name: []const u8,
    marker: ?[]const u8 = null,
    max_items: ?i32 = null,

    pub const constraints = .{
        .role_name = .{ .min = 1, .max = 64 },
        .marker = .{ .min = 1, .max = 320 },
        .max_items = .{ .min = 1, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "ListRolePolicies";
};

pub const PutRolePolicy = struct {
    role_name: []const u8,
    policy_name: []const u8,
    policy_document: []const u8,

    pub const constraints = .{
        .role_name = .{ .min = 1, .max = 64 },
        .policy_name = .{ .min = 1, .max = 128 },
        .policy_document = .{ .min = 1, .max = 131072 },
    };

    pub const service = service_metadata;
    pub const action = "PutRolePolicy";
};

pub const Tag = struct {
    key: []const u8,
    value: []const u8,

    pub const constraints = .{
        .key = .{ .min = 1, .max = 128 },
        .value = .{ .min = 0, .max = 256 },
    };
};
