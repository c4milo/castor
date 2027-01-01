//! Where the first credentials of a run come from. The environment names one source, and castor uses no other one when that
//! source fails, because the credentials of another source can belong to somebody else.
const std = @import("std");
const aws = @import("aws");
const aws_identity = @import("aws_identity.zig");
const credential_process = @import("credential_process.zig");
const stdx = @import("stdx");

const Arn = aws_identity.Arn;
const Credentials = aws.Credentials;
const Io = std.Io;
const file_bytes_max = aws.limits.credentials_file_bytes_max;
const token_bytes_max = aws.limits.web_identity_token_bytes_max;

/// The variable that names the first credentials.
pub const Setting = enum { AWS_ACCESS_KEY_ID, AWS_WEB_IDENTITY_TOKEN_FILE, AWS_SHARED_CREDENTIALS_FILE, AWS_CONFIG_FILE };

pub const WebIdentity = struct { token_path: []const u8, role_arn: []const u8 };

pub const Profile = struct { name: []const u8, credentials_path: ?[]const u8, config_path: ?[]const u8 };

pub const Error = Credentials.Error || credential_process.Error || error{
    /// No variable names credentials.
    NoCredentials,
    /// Only one of `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` has a value.
    EnvironmentIncomplete,
    /// `AWS_WEB_IDENTITY_TOKEN_FILE` has no `AWS_ROLE_ARN`.
    NoRoleArn,
    InvalidRoleArn,
    InvalidRoleSessionName,
    CredentialsUnreadable,
    ConfigUnreadable,
    TokenUnreadable,
    /// The token is longer than AWS takes.
    TokenTooLong,
    /// No file has the profile.
    ProfileMissing,
    /// The profile in the config file has no `credential_process`.
    ProfileWithoutProcess,
};

/// The texts are those of the environment.
pub const Source = union(enum) {
    environment: Credentials,
    web_identity: WebIdentity,
    profile: Profile,

    /// Takes the first source that has a variable. An empty variable counts as one that is not set. castor reads no default file
    /// of the AWS tools, because that file can have credentials of a real account, which an emulator must not get.
    pub fn from_environment(variables: *const std.process.Environ.Map) Error!Source {
        const credentials: Credentials = .{
            .access_key_id = value_of(variables, "AWS_ACCESS_KEY_ID") orelse "",
            .secret_access_key = value_of(variables, "AWS_SECRET_ACCESS_KEY") orelse "",
            .session_token = value_of(variables, "AWS_SESSION_TOKEN") orelse "",
        };
        if (credentials.access_key_id.len > 0 or credentials.secret_access_key.len > 0) {
            if (credentials.access_key_id.len == 0 or credentials.secret_access_key.len == 0) return error.EnvironmentIncomplete;
            return .{ .environment = try credentials.check() };
        }
        if (value_of(variables, "AWS_WEB_IDENTITY_TOKEN_FILE")) |path| {
            const role_arn = value_of(variables, "AWS_ROLE_ARN") orelse return error.NoRoleArn;
            if (!is_role_arn(role_arn)) return error.InvalidRoleArn;
            return .{ .web_identity = .{ .token_path = path, .role_arn = role_arn } };
        }
        return .{ .profile = try profile_of(variables) };
    }
};

fn is_role_arn(text: []const u8) bool {
    const arn = Arn.parse(text) orelse return false;
    return text.len <= aws_identity.arn_bytes_max and std.mem.eql(u8, arn.service, "iam") and std.mem.startsWith(u8, arn.resource, "role/");
}

/// The name that CloudTrail shows for each request with a role. A trust policy or the token of an identity provider can require
/// one.
pub fn role_session_name(variables: *const std.process.Environ.Map) error{InvalidRoleSessionName}![]const u8 {
    const name = value_of(variables, "AWS_ROLE_SESSION_NAME") orelse return "castor";
    if (name.len < 2 or name.len > 64) return error.InvalidRoleSessionName;
    for (name) |character| {
        if (!std.ascii.isAlphanumeric(character) and std.mem.findScalar(u8, "_+=,.@-", character) == null) return error.InvalidRoleSessionName;
    }
    return name;
}

fn profile_of(variables: *const std.process.Environ.Map) error{NoCredentials}!Profile {
    const profile: Profile = .{
        .name = value_of(variables, "AWS_PROFILE") orelse "default",
        .credentials_path = value_of(variables, "AWS_SHARED_CREDENTIALS_FILE"),
        .config_path = value_of(variables, "AWS_CONFIG_FILE"),
    };
    return if (profile.credentials_path == null and profile.config_path == null) error.NoCredentials else profile;
}

fn value_of(variables: *const std.process.Environ.Map, name: []const u8) ?[]const u8 {
    const value = variables.get(name) orelse return null;
    return if (value.len > 0) value else null;
}

/// The memory for the files and for the output of a program. It can have a secret, so the caller wipes it after the use.
pub const Memory = struct {
    /// One byte more than the limit, so that a longer file is an error. A token can have a line end after it.
    file: [@max(file_bytes_max, token_bytes_max + "\r\n".len) + 1]u8,
    process: credential_process.Memory,
    storage: [credential_process.output_bytes_max]u8,
};

pub const Loaded = struct {
    credentials: Credentials,
    expires_at: ?i64 = null,
};

/// The file that castor read last, for a message about it.
pub const Place = struct { setting: Setting, path: ?[]const u8 = null };

/// Reads the credentials of a profile. The profile of the credentials file counts when it has a key. If not, the one of the config
/// file counts. The texts of the result are in `memory`. `place` gets the file of the credentials, or of the error.
pub fn load_profile(io: Io, profile: Profile, memory: *Memory, features: stdx.platform.CpuFeatures, place: *Place) Error!Loaded {
    var is_known = false;
    if (profile.credentials_path) |path| {
        place.* = .{ .setting = .AWS_SHARED_CREDENTIALS_FILE, .path = path };
        const text = try read_file(io, path, memory, error.CredentialsUnreadable);
        if (has_key(text, profile.name)) return .{ .credentials = try .parse(text, profile.name) };
        is_known = aws.profile.has_profile(text, .credentials, profile.name);
        if (profile.config_path == null) return if (is_known) error.CredentialsMissing else error.ProfileMissing;
    }
    const path = profile.config_path.?;
    place.* = .{ .setting = .AWS_CONFIG_FILE, .path = path };
    const text = try read_file(io, path, memory, error.ConfigUnreadable);
    if (!is_known and !aws.profile.has_profile(text, .config, profile.name)) return error.ProfileMissing;
    const command = aws.profile.find_setting(text, .config, profile.name, "credential_process") orelse return error.ProfileWithoutProcess;
    const start = command.ptr - text.ptr;
    const found = try credential_process.run(io, memory.file[start..][0..command.len], credential_process.seconds_max, &memory.process, &memory.storage, features);
    return .{ .credentials = found.credentials, .expires_at = found.expires_at };
}

fn has_key(text: []const u8, profile: []const u8) bool {
    inline for (.{ "aws_access_key_id", "aws_secret_access_key" }) |name| {
        if (aws.profile.find_setting(text, .credentials, profile, name) != null) return true;
    }
    return false;
}

fn read_file(io: Io, path: []const u8, memory: *Memory, unreadable: Error) Error![]const u8 {
    const text = Io.Dir.cwd().readFile(io, path, &memory.file) catch |err| return if (err == error.Canceled) error.Canceled else unreadable;
    return if (text.len > file_bytes_max) error.CredentialsTooLong else text;
}

/// Reads the token of an identity provider, which can be new at each call.
pub fn read_token(io: Io, web_identity: WebIdentity, memory: *Memory) Error![]const u8 {
    const text = Io.Dir.cwd().readFile(io, web_identity.token_path, &memory.file) catch |err| return if (err == error.Canceled) error.Canceled else error.TokenUnreadable;
    const token = std.mem.trim(u8, text, &std.ascii.whitespace);
    if (text.len == memory.file.len or token.len > token_bytes_max) return error.TokenTooLong;
    // AWS takes no shorter token.
    return if (token.len >= 4) token else error.TokenUnreadable;
}

const testing = std.testing;

fn choose(comptime given: []const [2][]const u8) !Source {
    var map: std.process.Environ.Map = .init(testing.allocator);
    defer map.deinit();
    inline for (given) |variable| try map.put(variable[0], variable[1]);
    const source: Source = try .from_environment(&map);
    // The texts of the map end here, so a test looks at the kind alone.
    return switch (source) {
        .environment => .{ .environment = undefined },
        .web_identity => .{ .web_identity = undefined },
        .profile => |profile| .{ .profile = .{ .name = "", .credentials_path = if (profile.credentials_path) |_| "" else null, .config_path = if (profile.config_path) |_| "" else null } },
    };
}

test "the first source with a variable is the only one" {
    const variables = [_][2][]const u8{ .{ "AWS_ACCESS_KEY_ID", "ASIAEXAMPLE" }, .{ "AWS_SECRET_ACCESS_KEY", "example-secret" }, .{ "AWS_SESSION_TOKEN", "example-token" } };
    const token = [_][2][]const u8{ .{ "AWS_WEB_IDENTITY_TOKEN_FILE", "token" }, .{ "AWS_ROLE_ARN", "arn:aws:iam::123456789012:role/ci" } };
    const files = [_][2][]const u8{ .{ "AWS_SHARED_CREDENTIALS_FILE", "credentials" }, .{ "AWS_CONFIG_FILE", "" } };
    try testing.expect(try choose(&(variables ++ token ++ files)) == .environment);
    try testing.expect(try choose(&(token ++ files)) == .web_identity);
    const source = try choose(&files);
    try testing.expect(source.profile.credentials_path != null and source.profile.config_path == null);
    // A source that is not complete is an error, also when the next one is right.
    try testing.expectError(error.CredentialsNotTemporary, choose(&(variables[0..2].* ++ files)));
    try testing.expectError(error.EnvironmentIncomplete, choose(&(variables[0..1].* ++ files)));
    try testing.expectError(error.EnvironmentIncomplete, choose(&(variables[1..3].* ++ files)));
    try testing.expectError(error.NoRoleArn, choose(&(token[0..1].* ++ files)));
    try testing.expectError(error.InvalidRoleArn, choose(&(token[0..1].* ++ .{.{ "AWS_ROLE_ARN", "arn:aws:iam::123456789012:user/ci" }})));
    // castor does not look for the default files of a profile.
    try testing.expectError(error.NoCredentials, choose(&.{.{ "AWS_PROFILE", "web" }}));
    try testing.expectError(error.NoCredentials, choose(&.{}));
}

test "the name of a role session" {
    var map: std.process.Environ.Map = .init(testing.allocator);
    defer map.deinit();
    try testing.expectEqualStrings("castor", try role_session_name(&map));
    try map.put("AWS_ROLE_SESSION_NAME", "run-42@a.b");
    try testing.expectEqualStrings("run-42@a.b", try role_session_name(&map));
    for ([_][]const u8{ "a", "a b", "a/b", "a" ** 65 }) |name| {
        try map.put("AWS_ROLE_SESSION_NAME", name);
        try testing.expectError(error.InvalidRoleSessionName, role_session_name(&map));
    }
}

/// Loads the profile `name` from two files with these texts. A null text is a variable that is not set.
fn load(name: []const u8, credentials: ?[]const u8, config: ?[]const u8, memory: *Memory, setting: *Setting) !Loaded {
    const io = testing.io;
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var paths: [2]?[:0]u8 = .{ null, null };
    defer for (paths) |path| if (path) |one| testing.allocator.free(one);
    for ([_]?[]const u8{ credentials, config }, [_][]const u8{ "credentials", "config" }, &paths) |text, file, *path| {
        try temporary.dir.writeFile(io, .{ .sub_path = file, .data = text orelse continue });
        path.* = try temporary.dir.realPathFileAlloc(io, file, testing.allocator);
    }
    var place: Place = undefined;
    defer setting.* = place.setting;
    return load_profile(io, .{ .name = name, .credentials_path = paths[0], .config_path = paths[1] }, memory, .detect(), &place);
}

const keys = "[web]\naws_access_key_id = ASIAEXAMPLE\naws_secret_access_key = example-secret\naws_session_token = example-token\n[old]\naws_access_key_id = AKIAEXAMPLE\naws_secret_access_key = example-secret\n[ci]\nregion = us-east-1\n";
const config_text = "[profile ci]\ncredential_process = /bin/echo '{\"Version\":1,\"AccessKeyId\":\"ASIAPROCESS\",\"SecretAccessKey\":\"b\",\"SessionToken\":\"c\",\"Expiration\":\"2026-12-31T20:00:00Z\"}'\n[profile sso]\nregion = us-east-1\n[profile old]\ncredential_process = /bin/echo\n";

test "a profile comes from the file that has its keys" {
    const memory = try testing.allocator.create(Memory);
    defer testing.allocator.destroy(memory);
    var setting: Setting = undefined;
    const from_file = try load("web", keys, config_text, memory, &setting);
    try testing.expectEqualStrings("ASIAEXAMPLE", from_file.credentials.access_key_id);
    try testing.expectEqual(Setting.AWS_SHARED_CREDENTIALS_FILE, setting);
    // The credentials file has a section for this profile too, but no key.
    const from_process = try load("ci", keys, config_text, memory, &setting);
    try testing.expectEqualStrings("ASIAPROCESS", from_process.credentials.access_key_id);
    try testing.expectEqual(Setting.AWS_CONFIG_FILE, setting);
    try testing.expectEqual(1_798_747_200, from_process.expires_at);
}

test "a profile without credentials names the file" {
    const memory = try testing.allocator.create(Memory);
    defer testing.allocator.destroy(memory);
    const Case = struct { anyerror, Setting, []const u8, ?[]const u8, ?[]const u8 };
    for ([_]Case{
        // The keys of a profile in the credentials file count, also when they are wrong.
        .{ error.CredentialsNotTemporary, .AWS_SHARED_CREDENTIALS_FILE, "old", keys, config_text },
        .{ error.CredentialsMissing, .AWS_SHARED_CREDENTIALS_FILE, "ci", keys, null },
        .{ error.ProfileMissing, .AWS_SHARED_CREDENTIALS_FILE, "absent", keys, null },
        .{ error.CredentialsTooLong, .AWS_SHARED_CREDENTIALS_FILE, "web", keys ++ "#" ** file_bytes_max, config_text },
        .{ error.ProfileWithoutProcess, .AWS_CONFIG_FILE, "sso", keys, config_text },
        .{ error.ProfileMissing, .AWS_CONFIG_FILE, "absent", keys, config_text },
        .{ error.ProfileMissing, .AWS_CONFIG_FILE, "absent", null, config_text },
    }) |case| {
        var setting: Setting = undefined;
        try testing.expectError(case[0], load(case[2], case[3], case[4], memory, &setting));
        try testing.expectEqual(case[1], setting);
    }
}

test "a token of an identity provider has a limit" {
    const memory = try testing.allocator.create(Memory);
    defer testing.allocator.destroy(memory);
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    const longest = "a" ** token_bytes_max;
    for ([_][]const u8{ longest ++ "\n", "", longest ++ "a", longest ++ "a" ** 9 }, [_]?anyerror{ null, error.TokenUnreadable, error.TokenTooLong, error.TokenTooLong }) |text, failure| {
        try temporary.dir.writeFile(testing.io, .{ .sub_path = "token", .data = text });
        const path = try temporary.dir.realPathFileAlloc(testing.io, "token", testing.allocator);
        defer testing.allocator.free(path);
        const token = read_token(testing.io, .{ .token_path = path, .role_arn = "" }, memory);
        if (failure) |err| try testing.expectError(err, token) else try testing.expectEqual(token_bytes_max, (try token).len);
    }
}
