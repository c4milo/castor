//! `aws.s3_bucket`. A bucket is private: castor blocks public access, unless the file turns a part of the block off.
//! `aws.s3_bucket_policy` can let others in.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const dique = @import("dique");
const iam = @import("iam.zig");
const ipv4_block = @import("../ipv4_block.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const s3_bucket_policy = @import("s3_bucket_policy.zig");
const s3_cors = @import("s3_cors.zig");
const s3_encryption = @import("s3_encryption.zig");
const s3_lifecycle = @import("s3_lifecycle.zig");
const s3_object_filter = @import("s3_object_filter.zig");
const s3_replication = @import("s3_replication.zig");
const s3_website = @import("s3_website.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const text_module = dique.text;

const reserved_prefixes = [_][]const u8{ "xn--", "sthree-", "amzn-s3-demo-" };
const reserved_suffixes = [_][]const u8{ "-s3alias", "--ol-s3", ".mrap", "--x-s3", "--table-s3" };
/// The end of a name that only one account can have, such as `acme-111122223333-us-east-1-an`. S3 creates such a bucket only with a setting
/// that `aws.s3_bucket` does not have yet.
const account_suffix = "-an";

const bucket_name_description = std.fmt.comptimePrint("a bucket name: {d} to {d} lowercase letters, digits, dots and hyphens, with a letter or a digit at each end, and no two dots together", .{ limits.bucket_name_characters_min, limits.bucket_name_characters_max });

pub const Versioning = enum { Enabled, Suspended };

/// Who owns the objects. With `BucketOwnerEnforced`, no access control list has an effect.
pub const ObjectOwnership = enum { BucketOwnerEnforced, BucketOwnerPreferred, ObjectWriter };

/// What S3 refuses or ignores so that a bucket stays private.
pub const PublicAccessBlockConfiguration = struct {
    block_public_acls: bool = true,
    ignore_public_acls: bool = true,
    block_public_policy: bool = true,
    restrict_public_buckets: bool = true,

    /// Whether S3 accepts a bucket policy for everybody, and applies it.
    pub fn allows_public_policy(block: PublicAccessBlockConfiguration) bool {
        return !block.block_public_policy and !block.restrict_public_buckets;
    }
};

/// Where S3 writes a record of each request to the bucket.
pub const LoggingConfiguration = struct {
    destination_bucket: alondra.Handle(S3Bucket),
    /// The start of the keys of the log files.
    log_file_prefix: ?[]const u8 = null,

    pub const rules = .{ .log_file_prefix = s3_object_filter.key_rule };

    /// `scope` is that of the record.
    fn check(logging: LoggingConfiguration, scope: Scope, bucket: S3Bucket) Error!void {
        const parameter = "destination_bucket";
        try checks.check_same_location(scope, bucket, parameter, logging.destination_bucket);
        const other = scope.resources.get(logging.destination_bucket);
        if (other.object_lock_configuration != null) return scope.refuse(parameter, "{s} has object_lock_configuration, and S3 writes no logs to such a bucket", .{other.name});
        // The policy lets S3 write the logs.
        scope.depend_on_all(s3_bucket_policy.S3BucketPolicy, "bucket", logging.destination_bucket);
        const encryption = other.bucket_encryption orelse return;
        if (encryption.sse_algorithm != .AES256) return scope.refuse(parameter, "{s} has the encryption {t}, and a bucket for logs needs AES256", .{ other.name, encryption.sse_algorithm });
    }
};

/// With `COMPLIANCE`, nobody can delete an object before its time, not even the root user.
pub const RetentionMode = enum { GOVERNANCE, COMPLIANCE };

/// How long S3 keeps each new object. Exactly one of `days` and `years` says it.
pub const DefaultRetention = struct {
    mode: RetentionMode,
    days: ?u32 = null,
    years: ?u32 = null,

    pub const rules = .{
        .days = Rule{ .range = limits.object_lock_days },
        .years = Rule{ .range = limits.object_lock_years },
    };
};

/// Lets a person or a rule lock the objects of the bucket. AWS cannot turn it off again.
pub const ObjectLockConfiguration = struct {
    default_retention: ?DefaultRetention = null,
};

/// AWS::S3::Bucket
pub const S3Bucket = struct {
    name: []const u8,
    region: alondra.Handle(location.Region),
    /// Null leaves versioning as AWS has it, which is off for a new bucket.
    versioning: ?Versioning = null,
    /// Null leaves AWS's own default, which is `AES256` with a key of S3.
    bucket_encryption: ?s3_encryption.BucketEncryption = null,
    /// Null is `BucketOwnerEnforced`.
    object_ownership: ?ObjectOwnership = null,
    /// Null blocks all public access.
    public_access_block_configuration: ?PublicAccessBlockConfiguration = null,
    object_lock_configuration: ?ObjectLockConfiguration = null,
    logging_configuration: ?LoggingConfiguration = null,
    lifecycle_rules: []const s3_lifecycle.LifecycleRule = &.{},
    cors_rules: []const s3_cors.CorsRule = &.{},
    /// Null gives the bucket no website endpoint.
    website_configuration: ?s3_website.WebsiteConfiguration = null,
    replication_role: ?alondra.Handle(iam.IamRole) = null,
    replication_rules: []const s3_replication.ReplicationRule = &.{},
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .format = .{ .is_valid = is_bucket_name, .description = bucket_name_description } },
    };

    /// All the accounts and regions of an AWS partition share the names of buckets.
    pub const key: Key = .{ .fields = &.{"name"}, .is_global = true };

    pub fn check(bucket: S3Bucket, scope: Scope) Error!void {
        if (!can_create(bucket.name)) return scope.refuse("name", "S3 reserves names such as \"{s}\"", .{bucket.name});
        if (bucket.bucket_encryption) |encryption| try encryption.check(scope.at(.{ .list = "bucket_encryption" }), bucket);
        if (bucket.object_lock_configuration) |lock| try check_object_lock(scope, lock, bucket.versioning);
        if (bucket.logging_configuration) |logging| try logging.check(scope.at(.{ .list = "logging_configuration" }), bucket);
        try s3_lifecycle.check_rules(scope, bucket.lifecycle_rules, bucket.versioning != null);
        try s3_cors.check_rules(scope, bucket.cors_rules);
        try s3_replication.check_rules(scope, bucket);
    }
};

fn check_object_lock(scope: Scope, lock: ObjectLockConfiguration, versioning: ?Versioning) Error!void {
    const parameter = "object_lock_configuration";
    if (versioning != .Enabled) return scope.refuse(parameter, "it needs versioning = \"Enabled\"", .{});
    const retention = lock.default_retention orelse return;
    if ((retention.days == null) == (retention.years == null)) return scope.at(.{ .list = parameter }).refuse("default_retention", "it needs exactly one of days and years", .{});
}

fn can_create(name: []const u8) bool {
    return !is_reserved(name) and !std.mem.endsWith(u8, name, account_suffix);
}

/// Whether the name looks like an address, or has a start or an end that S3 keeps for itself.
pub fn is_reserved(name: []const u8) bool {
    for (reserved_prefixes) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return true;
    }
    for (reserved_suffixes) |suffix| {
        if (std.mem.endsWith(u8, name, suffix)) return true;
    }
    return ipv4_block.is_address(name);
}

pub fn is_bucket_name(name: []const u8) bool {
    if (name.len < limits.bucket_name_characters_min or name.len > limits.bucket_name_characters_max) return false;
    if (!text_module.has_only(name, text_module.is_lower_or_digit, ".-")) return false;
    if (std.mem.find(u8, name, "..") != null) return false;
    return text_module.is_lower_or_digit(name[0]) and text_module.is_lower_or_digit(name[name.len - 1]);
}

test "each part of the public access block is on by default" {
    try std.testing.expectEqual(PublicAccessBlockConfiguration{ .block_public_acls = true, .ignore_public_acls = true, .block_public_policy = true, .restrict_public_buckets = true }, PublicAccessBlockConfiguration{});
}

test "the names of buckets" {
    for ([_][]const u8{ "abc", "files-us-east.1", "a" ** 63 }) |name| try std.testing.expect(is_bucket_name(name));
    for ([_][]const u8{ "", "ab", "a" ** 64, "Files", "-files", "files-", ".files", "a..b", "a_b" }) |name| try std.testing.expect(!is_bucket_name(name));
}

test "the names that S3 reserves" {
    for ([_][]const u8{ "192.168.5.4", "xn--a", "sthree-a", "amzn-s3-demo-a", "a-s3alias", "a--ol-s3", "a.mrap", "a--x-s3", "a--table-s3", "a-an" }) |name| try std.testing.expect(!can_create(name));
    for ([_][]const u8{ "files", "192.168.5", "japan", "s3-files" }) |name| try std.testing.expect(can_create(name));
    try std.testing.expect(!is_reserved("acme-111122223333-us-east-1-an"));
}
