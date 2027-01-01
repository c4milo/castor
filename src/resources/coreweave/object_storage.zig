//! CoreWeave AI Object Storage: `coreweave.object_storage_bucket`, `coreweave.object_storage_bucket_versioning` and
//! `coreweave.object_storage_bucket_lifecycle_configuration`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("../checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");
const AvailabilityZone = @import("zone.zig").AvailabilityZone;

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const text_module = dique.text;

const reserved_prefixes = [_][]const u8{ "xn--", "cw-", "vip-", "zonal-", "log-stitcher-ch-" };
const reserved_name = "int";

const bucket_name_description = std.fmt.comptimePrint("a bucket name: {d} to {d} lowercase letters, digits and hyphens, with a letter or a digit at each end", .{ limits.object_storage_bucket_name_characters_min, limits.object_storage_bucket_name_characters_max });

pub const ObjectStorageBucket = struct {
    name: []const u8,
    zone: AvailabilityZone,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .format = .{ .is_valid = is_bucket_name, .description = bucket_name_description } },
    };

    /// All the organizations and zones share the names of buckets.
    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(bucket: ObjectStorageBucket, scope: Scope) Error!void {
        try check_tags(scope, bucket.tags);
        if (is_reserved(bucket.name)) return scope.refuse("name", "CoreWeave reserves names such as \"{s}\"", .{bucket.name});
        if (!bucket.zone.has_object_storage()) return scope.refuse("zone", "{t} is not a zone that castor knows to have AI Object Storage, such as US-EAST-04A", .{bucket.zone});
    }
};

/// Checks the tags of a bucket. CoreWeave documents their number, and no limit for their texts.
fn check_tags(scope: Scope, tags: Tags) Error!void {
    try checks.check_count(scope, "tags", tags.entries.len, limits.bucket_tags_max, "tags");
    try check_tag_texts(scope, tags);
}

fn check_tag_texts(scope: Scope, tags: Tags) Error!void {
    for (tags.entries) |tag| {
        try checks.check_key(scope, "tags", tag.key);
        if (text_module.count_characters(tag.value) == null) return scope.refuse("tags", "the value of {s} has a control character, or is not UTF-8", .{tag.key});
    }
}

pub const ObjectStorageVersioningStatus = enum { Enabled, Suspended };

/// Whether a bucket keeps the old versions of its objects.
pub const ObjectStorageBucketVersioning = struct {
    bucket: Handle(ObjectStorageBucket),
    status: ObjectStorageVersioningStatus,

    pub const key: Key = .{ .fields = &.{"bucket"} };
    pub const parent = "bucket";
};

/// The objects that a rule applies to. An object must match each field that has a value.
pub const ObjectStorageLifecycleFilter = struct {
    /// The start of the key of the object, such as `logs/`.
    prefix: ?[]const u8 = null,
    tags: Tags = scope_module.no_tags,
    /// In bytes. The rule does not apply to an object of this size.
    object_size_greater_than: ?u64 = null,
    object_size_less_than: ?u64 = null,

    pub const rules = .{
        .prefix = Rule.custom,
        .object_size_greater_than = Rule.any,
        .object_size_less_than = Rule.any,
    };

    fn check(filter: ObjectStorageLifecycleFilter, scope: Scope) Error!void {
        // Every key starts with an empty text, so a mistake in a function could delete all the objects.
        if (filter.prefix) |prefix| if (prefix.len == 0) return scope.refuse("prefix", "an empty text matches every object. Leave prefix out if you want that", .{});
        try check_tag_texts(scope, filter.tags);
        const greater = filter.object_size_greater_than orelse return;
        const less = filter.object_size_less_than orelse return;
        if (less -| greater <= 1) return scope.refuse("object_size_less_than", "no size is greater than {d} and less than {d}", .{ greater, less });
    }
};

/// When a rule deletes the current version of an object.
pub const ObjectStorageLifecycleExpiration = struct {
    /// The days after someone wrote the object.
    days: ?u32 = null,
    /// Such as `2027-01-01T00:00:00Z`. The rule deletes also the objects that someone writes after that date.
    date: ?[]const u8 = null,
    /// Deletes a delete marker that has no older version.
    expired_object_delete_marker: bool = false,

    pub const rules = .{
        .days = Rule.any,
        .date = rules_module.utc_time,
    };

    fn check(expiration: ObjectStorageLifecycleExpiration, scope: Scope) Error!void {
        const has_time = expiration.days != null or expiration.date != null;
        if (expiration.expired_object_delete_marker and has_time) return scope.refuse("expired_object_delete_marker", "it cannot stand beside days or date", .{});
        if (!expiration.expired_object_delete_marker and !has_time) return scope.fail("it needs days, date or expired_object_delete_marker", .{});
    }
};

/// When a rule deletes the old versions of an object.
pub const ObjectStorageNoncurrentVersionExpiration = struct {
    /// The days after a newer version replaced this one.
    noncurrent_days: u32,
    /// How many of the newest old versions stay.
    newer_noncurrent_versions: ?u32 = null,

    pub const rules = .{ .noncurrent_days = Rule.any, .newer_noncurrent_versions = Rule.any };
};

pub const ObjectStorageAbortIncompleteMultipartUpload = struct {
    days_after_initiation: u32,

    pub const rules = .{ .days_after_initiation = Rule.any };
};

pub const ObjectStorageLifecycleRuleStatus = enum { Enabled, Disabled };

pub const ObjectStorageLifecycleRule = struct {
    id: ?[]const u8 = null,
    status: ObjectStorageLifecycleRuleStatus,
    /// `ObjectStorageLifecycleFilter()` is every object of the bucket.
    filter: ObjectStorageLifecycleFilter,
    expiration: ?ObjectStorageLifecycleExpiration = null,
    noncurrent_version_expiration: ?ObjectStorageNoncurrentVersionExpiration = null,
    abort_incomplete_multipart_upload: ?ObjectStorageAbortIncompleteMultipartUpload = null,

    pub const rules = .{
        .id = Rule{ .text = .{ .characters_max = limits.lifecycle_rule_id_characters_max } },
    };

    fn check(rule: ObjectStorageLifecycleRule, scope: Scope) Error!void {
        try rule.filter.check(scope.at(.{ .list = "filter" }));
        if (rule.expiration) |expiration| try expiration.check(scope.at(.{ .list = "expiration" }));
        const has_action = rule.expiration != null or rule.noncurrent_version_expiration != null or rule.abort_incomplete_multipart_upload != null;
        if (!has_action) return scope.fail("the rule needs expiration, noncurrent_version_expiration or abort_incomplete_multipart_upload", .{});
    }
};

/// What CoreWeave deletes from a bucket by itself. A bucket has one configuration with all its rules.
pub const ObjectStorageBucketLifecycleConfiguration = struct {
    bucket: Handle(ObjectStorageBucket),
    rule: []const ObjectStorageLifecycleRule,

    pub const rules = .{ .rule = Rule{ .non_empty = "the configuration needs a rule" } };

    pub const key: Key = .{ .fields = &.{"bucket"} };
    pub const parent = "bucket";

    pub fn check(configuration: ObjectStorageBucketLifecycleConfiguration, scope: Scope) Error!void {
        for (configuration.rule, 0..) |rule, index| try rule.check(scope.at(.{ .list = "rule", .index = index }));
        try checks.refuse_repeated_field(scope, "rule", configuration.rule, "id");
    }
};

fn is_bucket_name(name: []const u8) bool {
    if (name.len < limits.object_storage_bucket_name_characters_min or name.len > limits.object_storage_bucket_name_characters_max) return false;
    return rules_module.is_lowercase_label(name);
}

fn is_reserved(name: []const u8) bool {
    for (reserved_prefixes) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return true;
    }
    return std.mem.eql(u8, name, reserved_name);
}

test "the names of buckets" {
    for ([_][]const u8{ "abc", "1-a", "a" ** 63 }) |name| try std.testing.expect(is_bucket_name(name));
    for ([_][]const u8{ "", "ab", "a" ** 64, "Files", "-files", "files-", "a.b", "a_b" }) |name| try std.testing.expect(!is_bucket_name(name));
    for ([_][]const u8{ "xn--a", "cw-a", "vip-a", "zonal-a", "log-stitcher-ch-a", "int" }) |name| try std.testing.expect(is_reserved(name));
    for ([_][]const u8{ "cwa", "integration", "a-cw-" }) |name| try std.testing.expect(!is_reserved(name));
}
