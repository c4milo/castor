//! The AWS identity that credentials belong to, as `GetCallerIdentity` gives it.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");

const Partition = aws.region.Partition;

/// AWS gives an ARN of at most 2048 characters (STS API Reference, "AssumeRole").
pub const arn_bytes_max = 2048;

/// A text with memory of its own.
pub fn Text(comptime bytes_max: usize) type {
    return struct {
        memory: [bytes_max]u8 = undefined,
        len: usize = 0,

        const Self = @This();

        pub fn set(text: *Self, value: []const u8) error{TextTooLong}!void {
            if (value.len > bytes_max) return error.TextTooLong;
            text.len = value.len;
            @memcpy(text.memory[0..text.len], value);
        }

        pub fn slice(text: *const Self) []const u8 {
            return text.memory[0..text.len];
        }
    };
}

pub const Identity = struct {
    /// The access key that this is the identity of. Empty before the first answer. AWS gives a key of 16 to 128 characters.
    access_key_id: Text(128) = .{},
    arn_text: Text(arn_bytes_max) = .{},

    /// Keeps an answer of AWS. The answer of another program is an error.
    pub fn set(identity: *Identity, access_key_id: []const u8, account: []const u8, arn_text: []const u8) error{InvalidAnswer}!void {
        const parts = Arn.parse(arn_text) orelse return error.InvalidAnswer;
        if (!castor.is_account_id(account) or !std.mem.eql(u8, parts.account, account)) return error.InvalidAnswer;
        // An error leaves both as they are, so that the ARN is always that of the key.
        if (arn_text.len > arn_bytes_max) return error.InvalidAnswer;
        identity.access_key_id.set(access_key_id) catch return error.InvalidAnswer;
        identity.arn_text.set(arn_text) catch unreachable;
    }

    pub fn is_of_key(identity: *const Identity, access_key_id: []const u8) bool {
        return std.mem.eql(u8, identity.access_key_id.slice(), access_key_id);
    }

    /// Only for an identity with an answer.
    pub fn arn(identity: *const Identity) Arn {
        return Arn.parse(identity.arn_text.slice()).?;
    }
};

/// The parts of an ARN such as `arn:aws:sts::123456789012:assumed-role/castor/run-42`.
pub const Arn = struct {
    partition: Partition,
    service: []const u8,
    account: []const u8,
    resource: []const u8,

    pub fn parse(text: []const u8) ?Arn {
        var fields = std.mem.splitScalar(u8, text, ':');
        if (!std.mem.eql(u8, fields.first(), "arn")) return null;
        const partition = std.meta.stringToEnum(Partition, fields.next() orelse return null) orelse return null;
        const service = fields.next() orelse return null;
        // An identity has no region.
        if ((fields.next() orelse return null).len > 0) return null;
        const account = fields.next() orelse return null;
        const resource = fields.rest();
        return if (resource.len == 0) null else .{ .partition = partition, .service = service, .account = account, .resource = resource };
    }

    /// Whether this is a session of the role. The ARN of a session leaves out the path of the role.
    pub fn is_session_of(arn: Arn, account_id: []const u8, role_name: []const u8) bool {
        if (!std.mem.eql(u8, arn.service, "sts") or !std.mem.eql(u8, arn.account, account_id)) return false;
        const session = std.mem.cutPrefix(u8, arn.resource, "assumed-role/") orelse return false;
        const name, _ = std.mem.cutScalar(u8, session, '/') orelse return false;
        return std.mem.eql(u8, name, role_name[if (std.mem.findScalarLast(u8, role_name, '/')) |slash| slash + 1 else 0..]);
    }
};

const testing = std.testing;

test "an ARN is of a session of the role" {
    const arn = Arn.parse("arn:aws:sts::123456789012:assumed-role/castor/run-42").?;
    try testing.expect(arn.is_session_of("123456789012", "castor"));
    try testing.expect(arn.is_session_of("123456789012", "tools/castor"));
    try testing.expect(!arn.is_session_of("222222222222", "castor"));
    try testing.expect(!arn.is_session_of("123456789012", "cast"));
    try testing.expect(!Arn.parse("arn:aws:iam::123456789012:user/castor").?.is_session_of("123456789012", "castor"));
    try testing.expectEqual(Partition.@"aws-cn", Arn.parse("arn:aws-cn:iam::123456789012:root").?.partition);
}

test "an answer that is no identity" {
    var identity: Identity = .{};
    try identity.set("ASIAEXAMPLE", "123456789012", "arn:aws:iam::123456789012:root");
    try testing.expect(identity.is_of_key("ASIAEXAMPLE"));
    for ([_][2][]const u8{
        .{ "123456789012", "example-token" },
        .{ "123456789012", "arn:aws:iam::222222222222:root" },
        .{ "123456789012", "arn:aws:iam::123456789012:" },
        .{ "123456789012", "arn:other:iam::123456789012:root" },
        .{ "123456789012", "arn:aws:iam:us-east-1:123456789012:root" },
        .{ "123456789012", "arn:aws:iam::123456789012:" ++ "a" ** arn_bytes_max },
        .{ "1", "arn:aws:iam::1:root" },
        .{ "", "" },
    }) |answer| try testing.expectError(error.InvalidAnswer, identity.set("ASIAOTHER", answer[0], answer[1]));
    try testing.expectError(error.InvalidAnswer, identity.set("A" ** 129, "222222222222", "arn:aws:iam::222222222222:root"));
    try testing.expect(identity.is_of_key("ASIAEXAMPLE"));
    try testing.expectEqualStrings("arn:aws:iam::123456789012:root", identity.arn_text.slice());
}
