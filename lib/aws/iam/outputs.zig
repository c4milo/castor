//! The answers, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
const xml = @import("stdx").encoding.xml;

pub const CreateInstanceProfileResponse = struct {
    instance_profile: InstanceProfile,

    pub const xml_name_style = .pascal_case;
};

pub const CreatePolicyResponse = struct {
    policy: Policy,

    pub const xml_name_style = .pascal_case;
};

pub const CreateRoleResponse = struct {
    role: Role,

    pub const xml_name_style = .pascal_case;
};

pub const GetInstanceProfileResponse = struct {
    instance_profile: InstanceProfile,

    pub const xml_name_style = .pascal_case;
};

pub const GetPolicyResponse = struct {
    policy: Policy,

    pub const xml_name_style = .pascal_case;
};

pub const GetPolicyVersionResponse = struct {
    policy_version: PolicyVersion,

    pub const xml_name_style = .pascal_case;
};

pub const GetRoleResponse = struct {
    role: Role,

    pub const xml_name_style = .pascal_case;
};

pub const GetRolePolicyResponse = struct {
    role_name: []const u8,
    policy_name: []const u8,
    policy_document: []const u8,

    pub const xml_name_style = .pascal_case;
};

pub const ListAttachedRolePoliciesResponse = struct {
    attached_policies: []const AttachedPolicy = &.{},
    is_truncated: ?bool = null,
    marker: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .attached_policies = .{ .item_name = "member" },
    };
};

pub const ListRolePoliciesResponse = struct {
    policy_names: []const []const u8,
    is_truncated: ?bool = null,
    marker: ?[]const u8 = null,

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .policy_names = .{ .item_name = "member" },
    };
};

pub const InstanceProfile = struct {
    path: []const u8,
    instance_profile_name: []const u8,
    arn: []const u8,
    roles: []const Role,
    tags: []const Tag = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .roles = .{ .item_name = "member" },
        .tags = .{ .item_name = "member" },
    };
};

pub const Policy = struct {
    policy_name: ?[]const u8 = null,
    arn: []const u8,
    path: ?[]const u8 = null,
    default_version_id: []const u8,
    tags: []const Tag = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .item_name = "member" },
    };
};

pub const Role = struct {
    path: []const u8,
    role_name: []const u8,
    arn: []const u8,
    assume_role_policy_document: ?[]const u8 = null,
    tags: []const Tag = &.{},

    pub const xml_name_style = .pascal_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .item_name = "member" },
    };
};

pub const PolicyVersion = struct {
    document: []const u8,
    version_id: ?[]const u8 = null,
    is_default_version: ?bool = null,

    pub const xml_name_style = .pascal_case;
};

pub const AttachedPolicy = struct {
    policy_arn: []const u8,

    pub const xml_name_style = .pascal_case;
};

pub const Tag = struct {
    key: []const u8,
    value: []const u8,

    pub const xml_name_style = .pascal_case;
};
