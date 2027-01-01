//! Compares the body of each request with the parameters that botocore 1.45.9 writes.
const std = @import("std");
const expect_body = @import("../test_body.zig").expect_body;
const request = @import("../request.zig");
const sts = @import("sts.zig");

test "AssumeRole" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "AssumeRole" },
            .{ .name = "Version", .value = "2011-06-15" },
            .{ .name = "RoleArn", .value = "arn:aws:iam::123456789012:role/castor" },
            .{ .name = "RoleSessionName", .value = "castor" },
        },
        sts.AssumeRole{ .role_arn = "arn:aws:iam::123456789012:role/castor", .role_session_name = "castor" },
    );
}

test "GetCallerIdentity" {
    try expect_body(
        &.{ .{ .name = "Action", .value = "GetCallerIdentity" }, .{ .name = "Version", .value = "2011-06-15" } },
        sts.GetCallerIdentity{},
    );
}

test "AssumeRoleWithWebIdentity" {
    var buffer: [512]u8 = undefined;
    const body = try request.write_unsigned(&buffer, .{ .role_arn = "arn:aws:iam::123456789012:role/ci", .role_session_name = "castor", .web_identity_token = "a.b-c_d" });
    try std.testing.expectEqualStrings("Action=AssumeRoleWithWebIdentity&Version=2011-06-15&RoleArn=arn%3Aaws%3Aiam%3A%3A123456789012%3Arole%2Fci&RoleSessionName=castor&WebIdentityToken=a.b-c_d", body);
    try std.testing.expectError(error.NoSpaceLeft, request.write_unsigned(buffer[0..32], .{ .role_arn = "arn:aws:iam::123456789012:role/ci", .role_session_name = "castor", .web_identity_token = "a.b-c_d" }));
}
