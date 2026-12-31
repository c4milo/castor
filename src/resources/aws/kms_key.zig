//! The name of a key of AWS KMS, as other services take it. castor cannot declare a key yet, so a file gives its name.
const std = @import("std");
const alondra = @import("alondra");
const aws_region = @import("aws").region;
const dique = @import("dique");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const Scope = @import("../scope.zig").Scope;

const text_module = dique.text;

pub const rule: dique.Rule = .{ .format = .{ .is_valid = is_key, .description = "the ID, the ARN or the alias of a KMS key, such as alias/database" } };

fn is_key(text: []const u8) bool {
    if (text.len > limits.kms_key_characters_max) return false;
    if (std.mem.cutPrefix(u8, text, "arn:")) |rest| return is_rest_of_arn(rest);
    return is_alias(text) or is_id(text);
}

/// Refuses a key of another region than `declared`. Only an ARN has a region. The key can be in another account.
pub fn check_region(scope: Scope, declared: anytype, parameter: []const u8, key: ?[]const u8) alondra.Error!void {
    const rest = std.mem.cutPrefix(u8, key orelse return, "arn:") orelse return;
    var fields = std.mem.splitScalar(u8, rest, ':');
    _ = fields.first();
    _ = fields.next();
    const key_region = fields.next().?;
    const region = scope.resources.get(location.of(scope.resources, declared).region.?).name;
    if (!std.mem.eql(u8, key_region, region)) return scope.refuse(parameter, "the key is in {s}, and not in {s}", .{ key_region, region });
}

/// Whether the text is `<partition>:kms:<region>:<account>:` and then `key/` with an ID, or an alias.
fn is_rest_of_arn(text: []const u8) bool {
    var fields = std.mem.splitScalar(u8, text, ':');
    const partition = fields.first();
    if (!std.mem.eql(u8, fields.next() orelse return false, "kms")) return false;
    const region = aws_region.find(fields.next() orelse return false) orelse return false;
    if (!std.mem.eql(u8, partition, @tagName(region.partition))) return false;
    if (!location.is_account_id(fields.next() orelse return false)) return false;
    const name = fields.rest();
    return is_alias(name) or is_id(std.mem.cutPrefix(u8, name, "key/") orelse return false);
}

fn is_alias(text: []const u8) bool {
    const name = std.mem.cutPrefix(u8, text, "alias/") orelse return false;
    return name.len > 0 and text_module.has_only(name, std.ascii.isAlphanumeric, "/_-");
}

/// Whether the text has the form of a UUID, or `mrk-` and 32 digits for a key of several regions.
fn is_id(text: []const u8) bool {
    if (std.mem.cutPrefix(u8, text, "mrk-")) |digits| return digits.len == 32 and text_module.has_only(digits, is_lower_hex, "");
    if (text.len != 36) return false;
    for (text, 0..) |byte, index| {
        const is_hyphen = index == 8 or index == 13 or index == 18 or index == 23;
        if (if (is_hyphen) byte != '-' else !is_lower_hex(byte)) return false;
    }
    return true;
}

fn is_lower_hex(byte: u8) bool {
    return std.ascii.isDigit(byte) or (byte >= 'a' and byte <= 'f');
}

test "the names of keys" {
    const id = "1234abcd-12ab-34cd-56ef-1234567890ab";
    const arn = "arn:aws:kms:us-east-1:222222222222:";
    for ([_][]const u8{ id, "mrk-" ++ "a" ** 32, "alias/database", "alias/aws/rds", arn ++ "key/" ++ id, arn ++ "alias/database" }) |text| try std.testing.expect(is_key(text));
    for ([_][]const u8{ "", "database", "alias/", "alias/a b", id ++ "0", "1234abcd-12ab-34cd-56ef_1234567890ab", "mrk-1", "arn:aws:kms", arn, arn ++ id, "arn:aws-cn:kms:us-east-1:222222222222:key/" ++ id, "arn:aws:s3:us-east-1:222222222222:key/" ++ id, "arn:aws:kms::222222222222:key/" ++ id, "arn:aws:kms:us-east-1:2222:key/" ++ id, "alias/" ++ "a" ** 2048 }) |text| try std.testing.expect(!is_key(text));
}
