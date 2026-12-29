//! `aws_s3_bucket`. A new bucket is private at AWS, and castor has no way to make one public.
const std = @import("std");
const alondra = @import("alondra");
const ipv4_block = @import("ipv4_block.zig");
const limits = @import("../limits.zig");
const location = @import("location.zig");
const scope_module = @import("scope.zig");

const Error = alondra.Error;
const Key = scope_module.Key;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

const reserved_prefixes = [_][]const u8{ "xn--", "sthree-", "amzn-s3-demo-" };
const reserved_suffixes = [_][]const u8{ "-s3alias", "--ol-s3", ".mrap", "--x-s3", "--table-s3", "-an" };

pub const Versioning = enum { Enabled, Suspended };

/// AWS::S3::Bucket
pub const S3Bucket = struct {
    name: []const u8,
    region: alondra.Handle(location.AwsRegion),
    /// Null leaves versioning as AWS has it, which is off for a new bucket.
    versioning: ?Versioning = null,
    tags: Tags = scope_module.no_tags,

    /// All the accounts and regions of an AWS partition share the names of buckets.
    pub const key: Key = .{ .fields = &.{"name"}, .is_global = true };

    pub fn check(bucket: S3Bucket, scope: Scope) Error!void {
        if (!is_bucket_name(bucket.name)) {
            return scope.refuse("name", "\"{s}\" is not a bucket name: {d} to {d} lowercase letters, digits, dots and hyphens, with a letter or a digit at each end, and no two dots together", .{ bucket.name, limits.bucket_name_characters_min, limits.bucket_name_characters_max });
        }
        if (is_reserved(bucket.name)) return scope.refuse("name", "S3 reserves names such as \"{s}\"", .{bucket.name});
        try scope.check_tags(bucket.tags);
    }
};

/// Whether the name looks like an address, or has a start or an end that S3 keeps for itself.
fn is_reserved(name: []const u8) bool {
    for (reserved_prefixes) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return true;
    }
    for (reserved_suffixes) |suffix| {
        if (std.mem.endsWith(u8, name, suffix)) return true;
    }
    return ipv4_block.is_address(name);
}

fn is_bucket_name(name: []const u8) bool {
    if (name.len < limits.bucket_name_characters_min or name.len > limits.bucket_name_characters_max) return false;
    for (name) |byte| {
        if (!is_end_character(byte) and byte != '.' and byte != '-') return false;
    }
    if (std.mem.find(u8, name, "..") != null) return false;
    return is_end_character(name[0]) and is_end_character(name[name.len - 1]);
}

fn is_end_character(byte: u8) bool {
    return std.ascii.isLower(byte) or std.ascii.isDigit(byte);
}

test "the names of buckets" {
    for ([_][]const u8{ "abc", "files-us-east.1", "a" ** 63 }) |name| try std.testing.expect(is_bucket_name(name));
    for ([_][]const u8{ "", "ab", "a" ** 64, "Files", "-files", "files-", ".files", "a..b", "a_b" }) |name| try std.testing.expect(!is_bucket_name(name));
}

test "the names that S3 reserves" {
    for ([_][]const u8{ "192.168.5.4", "xn--a", "sthree-a", "amzn-s3-demo-a", "a-s3alias", "a--ol-s3", "a.mrap", "a--x-s3", "a--table-s3", "a-an" }) |name| try std.testing.expect(is_reserved(name));
    for ([_][]const u8{ "files", "192.168.5", "japan", "s3-files" }) |name| try std.testing.expect(!is_reserved(name));
}
