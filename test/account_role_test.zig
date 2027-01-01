//! The role that castor assumes in an account.
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

inline fn account(comptime role_name: []const u8) []const u8 {
    return "aws.account(name = 'x', id = '444444444444', role_name = " ++ role_name ++ ")";
}

const no_role_name = " is not the name of a role, such as castor, or deploy/castor for one with the path /deploy/";

test "the name of a role" {
    inline for (.{ "", "/castor", "castor/", "a b", "arn:aws:iam::444444444444:role/castor", "a b/castor", "é" }) |name| {
        try expect_failures(&.{.{ account("'" ++ name ++ "'"), "aws.account: for parameter role_name: \"" ++ name ++ "\"" ++ no_role_name }});
    }
    try expect_failures(&.{
        .{ account("'a' * 65"), "aws.account: for parameter role_name: \"" ++ "a" ** 65 ++ "\"" ++ no_role_name },
        .{ account("'a' * 511 + '/b'"), "aws.account: for parameter role_name: \"" ++ "a" ** 511 ++ "/b\"" ++ no_role_name },
    });
    // The path is /aaa/, and AWS takes 512 characters.
    inline for (.{ "'a' * 64", "'a' * 510 + '/b'", "'deploy/eu/castor'", "'_+=,.@-'" }) |name| try expect_success(account(name));
}

test "an account has one role" {
    try expect_failures(&.{
        .{ "aws.account(name = 'production', id = '222222222222', role_name = 'castor')", "aws.account: for parameter role_name: another call gives the account production no role" },
        .{ account("'castor'") ++ "\n" ++ account("'other'"), "aws.account: for parameter role_name: another call gives the account x castor" },
        .{ account("'castor'") ++ "\naws.account(name = 'x', id = '444444444444')", "aws.account: for parameter role_name: another call gives the account x castor" },
    });
    try expect_success(account("'castor'") ++ "\n" ++ account("'castor'"));
}
