//! The temporary credentials of an IAM role.
const std = @import("std");
const limits = @import("limits.zig");
const profile_module = @import("profile.zig");

/// The texts are slices of what the caller gave.
pub const Credentials = struct {
    access_key_id: []const u8,
    secret_access_key: []const u8,
    session_token: []const u8,

    pub const Error = error{
        /// The profile is not there, or does not have both keys.
        CredentialsMissing,
        /// The profile has no session token, so its access key is a long-term one. This library takes only temporary
        /// credentials.
        CredentialsNotTemporary,
        /// The text is longer than `limits.credentials_file_bytes_max`. A part of a file could end inside a session token.
        CredentialsTooLong,
    };

    /// Reads the profile `profile` of a shared credentials file (AWS SDKs and Tools Reference Guide, "Shared config and
    /// credentials files"). `text` is the whole file. It has the secret key, so wipe it after the use.
    ///
    /// Another program can put a new file in the place of the old one before the credentials expire. So read the file again for
    /// each request.
    pub fn parse(text: []const u8, profile: []const u8) Error!Credentials {
        if (text.len > limits.credentials_file_bytes_max) return error.CredentialsTooLong;
        var credentials: Credentials = undefined;
        inline for (comptime std.meta.fieldNames(Credentials)) |field| {
            @field(credentials, field) = profile_module.find_setting(text, .credentials, profile, "aws_" ++ field) orelse "";
        }
        return credentials.check();
    }

    /// Refuses credentials that are not complete, or not temporary.
    pub fn check(credentials: Credentials) Error!Credentials {
        if (credentials.access_key_id.len == 0 or credentials.secret_access_key.len == 0) return error.CredentialsMissing;
        if (credentials.session_token.len == 0) return error.CredentialsNotTemporary;
        return credentials;
    }
};

const testing = std.testing;

test "the credentials are those of the profile" {
    const text =
        \\# written by another program
        \\[other]
        \\aws_access_key_id = ASIAOTHER
        \\aws_secret_access_key = other
        \\aws_session_token = other
        \\[default]
        \\region = us-east-1
        \\aws_access_key_id=ASIAEXAMPLE
        \\  aws_secret_access_key = a/b+c=
        \\#aws_session_token = old
        \\aws_session_token = token==
        \\
        \\[last]
        \\aws_session_token = WRONG
    ;
    const credentials: Credentials = try .parse(text, "default");
    try testing.expectEqualStrings("ASIAEXAMPLE", credentials.access_key_id);
    try testing.expectEqualStrings("a/b+c=", credentials.secret_access_key);
    try testing.expectEqualStrings("token==", credentials.session_token);
    try testing.expectEqualStrings("ASIAOTHER", (try Credentials.parse(text, "other")).access_key_id);
    try testing.expectError(error.CredentialsMissing, Credentials.parse(text, "last"));
    try testing.expectError(error.CredentialsMissing, Credentials.parse(text, "absent"));
}

test "a key that never expires is refused, and so is a file without credentials" {
    const lasting = "[default]\naws_access_key_id = AKIAEXAMPLE\naws_secret_access_key = secret\n";
    try testing.expectError(error.CredentialsNotTemporary, Credentials.parse(lasting, "default"));
    try testing.expectError(error.CredentialsNotTemporary, Credentials.parse(lasting ++ "aws_session_token =\n", "default"));
    const long = "[default]\naws_access_key_id = a\naws_secret_access_key = b\naws_session_token = c\n";
    const longest = long ++ "#" ** (limits.credentials_file_bytes_max - long.len);
    try testing.expectEqualStrings("c", (try Credentials.parse(longest, "default")).session_token);
    try testing.expectError(error.CredentialsTooLong, Credentials.parse(longest ++ "#", "default"));
    for ([_][]const u8{ "[", "[default", "[[default]]\n" ++ long["[default]\n".len..], "", "[default]\n", "[default]\naws_access_key_id = a\naws_session_token = b\n", "[default]\naws_secret_access_key = a\n" }) |text| {
        try testing.expectError(error.CredentialsMissing, Credentials.parse(text, "default"));
    }
}
