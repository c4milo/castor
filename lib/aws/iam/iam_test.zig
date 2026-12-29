//! Compares the body of each request with the parameters that botocore 1.45.9 writes.
const expect_body = @import("../test_body.zig").expect_body;
const iam = @import("iam.zig");

test "AddRoleToInstanceProfile" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AddRoleToInstanceProfile" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "InstanceProfileName", .value = "web" },
            .{ .name = "RoleName", .value = "web" },
        },
        iam.AddRoleToInstanceProfile{ .instance_profile_name = "web", .role_name = "web" },
    );
}

test "AttachRolePolicy" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AttachRolePolicy" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "RoleName", .value = "web" },
            .{ .name = "PolicyArn", .value = "arn:aws:iam::aws:policy/ReadOnlyAccess" },
        },
        iam.AttachRolePolicy{ .role_name = "web", .policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess" },
    );
}

test "CreateInstanceProfile" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateInstanceProfile" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "InstanceProfileName", .value = "web" },
            .{ .name = "Tags.member.1.Key", .value = "Name" },
            .{ .name = "Tags.member.1.Value", .value = "web" },
        },
        iam.CreateInstanceProfile{ .instance_profile_name = "web", .tags = &.{.{ .key = "Name", .value = "web" }} },
    );
}

test "CreatePolicy" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreatePolicy" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "PolicyName", .value = "files" },
            .{ .name = "PolicyDocument", .value = "{\"Version\":\"2012-10-17\"}" },
            .{ .name = "Tags.member.1.Key", .value = "Name" },
            .{ .name = "Tags.member.1.Value", .value = "web" },
        },
        iam.CreatePolicy{ .policy_name = "files", .policy_document = "{\"Version\":\"2012-10-17\"}", .tags = &.{.{ .key = "Name", .value = "web" }} },
    );
}

test "CreateRole" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "CreateRole" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "RoleName", .value = "web" },
            .{ .name = "AssumeRolePolicyDocument", .value = "{}" },
            .{ .name = "MaxSessionDuration", .value = "3600" },
            .{ .name = "Tags.member.1.Key", .value = "Name" },
            .{ .name = "Tags.member.1.Value", .value = "web" },
            .{ .name = "Tags.member.2.Key", .value = "team" },
            .{ .name = "Tags.member.2.Value", .value = "" },
        },
        iam.CreateRole{ .role_name = "web", .assume_role_policy_document = "{}", .max_session_duration = 3600, .tags = &.{ .{ .key = "Name", .value = "web" }, .{ .key = "team", .value = "" } } },
    );
}

test "PutRolePolicy" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "PutRolePolicy" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "RoleName", .value = "web" },
            .{ .name = "PolicyName", .value = "files" },
            .{ .name = "PolicyDocument", .value = "{}" },
        },
        iam.PutRolePolicy{ .role_name = "web", .policy_name = "files", .policy_document = "{}" },
    );
}

test "the requests that read" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "GetInstanceProfile" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "InstanceProfileName", .value = "web" },
        },
        iam.GetInstanceProfile{ .instance_profile_name = "web" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "GetPolicy" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "PolicyArn", .value = "arn:aws:iam::123456789012:policy/files" },
        },
        iam.GetPolicy{ .policy_arn = "arn:aws:iam::123456789012:policy/files" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "GetPolicyVersion" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "PolicyArn", .value = "arn:aws:iam::123456789012:policy/files" },
            .{ .name = "VersionId", .value = "v1" },
        },
        iam.GetPolicyVersion{ .policy_arn = "arn:aws:iam::123456789012:policy/files", .version_id = "v1" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "GetRole" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "RoleName", .value = "web" },
        },
        iam.GetRole{ .role_name = "web" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "GetRolePolicy" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "RoleName", .value = "web" },
            .{ .name = "PolicyName", .value = "files" },
        },
        iam.GetRolePolicy{ .role_name = "web", .policy_name = "files" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "ListAttachedRolePolicies" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "RoleName", .value = "web" },
            .{ .name = "Marker", .value = "abc" },
        },
        iam.ListAttachedRolePolicies{ .role_name = "web", .marker = "abc" },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "ListRolePolicies" },
            .{ .name = "Version", .value = "2010-05-08" },
            .{ .name = "RoleName", .value = "web" },
            .{ .name = "MaxItems", .value = "100" },
        },
        iam.ListRolePolicies{ .role_name = "web", .max_items = 100 },
    );
}
