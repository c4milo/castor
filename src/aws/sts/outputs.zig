//! The answers, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
const xml = @import("stdx").encoding.xml;

pub const AssumeRoleResponse = struct {
    credentials: Credentials,
    assumed_role_user: AssumedRoleUser,

    pub const xml_name_style = .pascal_case;
};

pub const AssumeRoleWithWebIdentityResponse = struct {
    credentials: Credentials,
    assumed_role_user: AssumedRoleUser,

    pub const xml_name_style = .pascal_case;
};

pub const GetCallerIdentityResponse = struct {
    account: []const u8,
    arn: []const u8,

    pub const xml_name_style = .pascal_case;
};

pub const Credentials = struct {
    access_key_id: []const u8,
    secret_access_key: []const u8,
    session_token: []const u8,
    expiration: []const u8,

    pub const xml_name_style = .pascal_case;
};

pub const AssumedRoleUser = struct {
    arn: []const u8,

    pub const xml_name_style = .pascal_case;
};
