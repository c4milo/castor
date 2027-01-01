//! Reads what the program of the setting `credential_process` prints, and splits the setting into its arguments (AWS SDKs
//! and Tools Reference Guide, "Process credential provider").
const std = @import("std");
const stdx = @import("stdx");
const Credentials = @import("credentials.zig").Credentials;
const timestamp = @import("timestamp.zig");

const CpuFeatures = stdx.platform.CpuFeatures;
const json = stdx.encoding.json;

pub const Expiring = struct {
    credentials: Credentials,
    /// The seconds since 1970-01-01T00:00:00Z. Null when the program does not say when they expire.
    expires_at: ?i64,
};

pub const Error = Credentials.Error || error{
    /// The text is not the JSON object of version 1, or a member has a form that the document of AWS does not have.
    InvalidProcessOutput,
};

/// Reads the JSON object that the program printed. The texts are slices of `text` or of `storage`. Both can have the secret
/// key, so wipe them after the use. `storage` needs the length of `text` at most.
pub fn parse(text: []const u8, storage: []u8, features: CpuFeatures) Error!Expiring {
    const version = try find(text, "Version", storage, features) orelse return error.InvalidProcessOutput;
    if (version != .number or !std.mem.eql(u8, version.number, "1")) return error.InvalidProcessOutput;
    var rest = storage;
    var credentials: Credentials = undefined;
    inline for (.{ "access_key_id", "secret_access_key", "session_token" }, .{ "AccessKeyId", "SecretAccessKey", "SessionToken" }) |field, name| {
        @field(credentials, field) = try find_text(text, name, &rest, features) orelse "";
    }
    const expiration = try find_text(text, "Expiration", &rest, features);
    return .{
        .credentials = try credentials.check(),
        .expires_at = if (expiration) |time| timestamp.parse(time) catch return error.InvalidProcessOutput else null,
    };
}

fn find(text: []const u8, name: []const u8, storage: []u8, features: CpuFeatures) error{InvalidProcessOutput}!?json.Member {
    return json.find_member(text, name, storage, features) catch error.InvalidProcessOutput;
}

/// Copies the text to the start of `rest`, and takes that part away from `rest`, because the next search uses it.
fn find_text(text: []const u8, name: []const u8, rest: *[]u8, features: CpuFeatures) error{InvalidProcessOutput}!?[]const u8 {
    const value = switch (try find(text, name, rest.*, features) orelse return null) {
        .string => |string| string,
        else => return error.InvalidProcessOutput,
    };
    if (value.len > rest.len) return error.InvalidProcessOutput;
    const copy = rest.*[0..value.len];
    @memmove(copy, value);
    rest.* = rest.*[value.len..];
    return copy;
}

pub const SplitError = error{
    /// The command is empty, or a quote in it has no end.
    InvalidCommand,
    TooManyArguments,
};

/// Splits a command into its arguments at the spaces outside quotes. A quote is `"` or `'`, and nothing else has a meaning:
/// no variable, no `~`, no backslash. No shell reads the command. The arguments are parts of `command`, which this changes.
pub fn split_command(command: []u8, arguments: [][]const u8) SplitError![]const []const u8 {
    var read: usize = 0;
    for (0..arguments.len) |count| {
        skip_spaces(command, &read);
        if (read == command.len) return if (count == 0) error.InvalidCommand else arguments[0..count];
        arguments[count] = try take_argument(command, &read);
    }
    skip_spaces(command, &read);
    return if (read == command.len) arguments else error.TooManyArguments;
}

fn skip_spaces(command: []const u8, read: *usize) void {
    while (read.* < command.len and is_space(command[read.*])) read.* += 1;
}

/// Moves the bytes of the argument over its quotes.
fn take_argument(command: []u8, read: *usize) error{InvalidCommand}![]const u8 {
    const start = read.*;
    var end = start;
    var quote: ?u8 = null;
    while (read.* < command.len) : (read.* += 1) {
        const byte = command[read.*];
        if (quote == null and is_space(byte)) break;
        if (quote == byte) {
            quote = null;
        } else if (quote == null and (byte == '"' or byte == '\'')) {
            quote = byte;
        } else {
            command[end] = byte;
            end += 1;
        }
    }
    return if (quote == null) command[start..end] else error.InvalidCommand;
}

fn is_space(byte: u8) bool {
    return byte == ' ' or byte == '\t';
}

const testing = std.testing;

fn expect_error(expected: Error, text: []const u8) !void {
    var storage: [512]u8 = undefined;
    try testing.expectError(expected, parse(text, &storage, .detect()));
}

test "the credentials of a program" {
    var storage: [512]u8 = undefined;
    const text =
        \\{"Version": 1, "AccessKeyId": "ASIAEXAMPLE", "SecretAccessKey": "a\/b", "SessionToken": "t\u003d",
        \\ "Expiration": "2026-12-31T20:00:00+00:00", "AccountId": "123456789012"}
    ;
    const found = try parse(text, &storage, .detect());
    try testing.expectEqualStrings("ASIAEXAMPLE", found.credentials.access_key_id);
    try testing.expectEqualStrings("a/b", found.credentials.secret_access_key);
    try testing.expectEqualStrings("t=", found.credentials.session_token);
    try testing.expectEqual(1_798_747_200, found.expires_at);
    const lasting = try parse("{\"Version\":1,\"AccessKeyId\":\"a\",\"SecretAccessKey\":\"b\",\"SessionToken\":\"c\"}", &storage, .detect());
    try testing.expectEqual(null, lasting.expires_at);
}

test "output that is not valid credentials" {
    try expect_error(error.InvalidProcessOutput, "");
    try expect_error(error.InvalidProcessOutput, "Login first");
    try expect_error(error.InvalidProcessOutput, "{\"AccessKeyId\":\"a\",\"SecretAccessKey\":\"b\",\"SessionToken\":\"c\"}");
    try expect_error(error.InvalidProcessOutput, "{\"Version\":2,\"AccessKeyId\":\"a\",\"SecretAccessKey\":\"b\",\"SessionToken\":\"c\"}");
    try expect_error(error.InvalidProcessOutput, "{\"Version\":1,\"AccessKeyId\":1,\"SecretAccessKey\":\"b\",\"SessionToken\":\"c\"}");
    try expect_error(error.InvalidProcessOutput, "{\"Version\":1,\"AccessKeyId\":\"a\",\"SecretAccessKey\":\"b\",\"SessionToken\":\"c\",\"Expiration\":\"soon\"}");
    try expect_error(error.CredentialsNotTemporary, "{\"Version\":1,\"AccessKeyId\":\"a\",\"SecretAccessKey\":\"b\"}");
    try expect_error(error.CredentialsMissing, "{\"Version\":1,\"SessionToken\":\"c\"}");
}

fn expect_arguments(expected: []const []const u8, comptime command: []const u8) !void {
    var text = command[0..].*;
    var arguments: [4][]const u8 = undefined;
    const found = try split_command(&text, &arguments);
    try testing.expectEqual(expected.len, found.len);
    for (expected, found) |one, other| try testing.expectEqualStrings(one, other);
}

test "the arguments of a command" {
    try expect_arguments(&.{ "aws", "configure", "export-credentials" }, "aws  configure\texport-credentials ");
    try expect_arguments(&.{ "/a b/tool", "--name=it's", "", "$HOME;ls" }, "\"/a b/tool\" --name=\"it's\" '' $HOME;ls");
    var arguments: [1][]const u8 = undefined;
    for ([_][]const u8{ "", "  ", "a \"b", "'" }) |text| {
        var buffer: [8]u8 = undefined;
        @memcpy(buffer[0..text.len], text);
        var many: [4][]const u8 = undefined;
        try testing.expectError(error.InvalidCommand, split_command(buffer[0..text.len], &many));
    }
    var two = "a b".*;
    try testing.expectError(error.TooManyArguments, split_command(&two, &arguments));
}
