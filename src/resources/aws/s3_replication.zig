//! The replication of a bucket: which new objects S3 copies to other buckets.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const iam = @import("iam.zig");
const kms_key = @import("kms_key.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const object_filter = @import("s3_object_filter.zig");
const s3_bucket = @import("s3_bucket.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Rule = dique.Rule;
const S3Bucket = s3_bucket.S3Bucket;
const Scope = scope_module.Scope;

pub const StorageClass = enum { STANDARD, STANDARD_IA, INTELLIGENT_TIERING, ONEZONE_IA, GLACIER_IR, GLACIER, DEEP_ARCHIVE, REDUCED_REDUNDANCY };

pub const ReplicationDestination = struct {
    bucket: Handle(S3Bucket),
    /// Without it, a copy has the storage class of its object.
    storage_class: ?StorageClass = null,
    /// The ARN of the key for the copies of the objects that a key of KMS encrypts. Without it, S3 does not copy these objects.
    replica_kms_key_id: ?[]const u8 = null,

    pub const rules = .{ .replica_kms_key_id = kms_key.rule };
};

pub const ReplicationRule = struct {
    id: ?[]const u8 = null,
    status: object_filter.RuleStatus = .Enabled,
    /// When two rules copy an object to one bucket, S3 uses the rule with the highest number. Each rule has its own number.
    priority: u32,
    /// The start of the keys of the objects. A rule without a filter is for every object.
    prefix: ?[]const u8 = null,
    /// An object needs all of them.
    tag_filters: scope_module.Tags = scope_module.no_tags,
    delete_marker_replication: object_filter.RuleStatus = .Disabled,
    destination: ReplicationDestination,

    pub const rules = .{
        .id = Rule{ .format = .{ .is_valid = is_id, .description = std.fmt.comptimePrint("an ID of 1 to {d} ASCII characters, without control characters", .{limits.bucket_rule_id_characters_max}) } },
        .priority = Rule{ .range = limits.replication_priority },
        .prefix = object_filter.key_rule,
    };
};

pub fn check_rules(scope: Scope, bucket: S3Bucket) Error!void {
    const list = "replication_rules";
    const rules = bucket.replication_rules;
    if (rules.len == 0) {
        return if (bucket.replication_role == null) {} else scope.refuse("replication_role", "it needs replication_rules", .{});
    }
    const role = scope.resources.get(bucket.replication_role orelse return scope.refuse(list, "they need replication_role, the role that S3 assumes to copy the objects", .{}));
    if (role.account.index != location.of(scope.resources, bucket).account.index) return scope.refuse("replication_role", "{s} is in another account", .{role.name});
    if (bucket.versioning != .Enabled) return scope.refuse(list, "they need versioning = \"Enabled\"", .{});
    try object_filter.check_ids(scope, list, rules);
    for (rules, 0..) |rule, index| {
        const element = scope.at(.{ .list = list, .index = index });
        try object_filter.check_tag_filters(element, rule.tag_filters);
        if (rule.tag_filters.entries.len > 0 and rule.delete_marker_replication == .Enabled) return element.refuse("delete_marker_replication", "S3 does not copy delete markers for a rule with tag_filters", .{});
        try check_destination(element.at(.{ .list = "destination" }), bucket, rule.destination);
        try check_priority(element, rules[0..index], rule);
    }
}

/// `scope` is that of the record.
fn check_destination(scope: Scope, bucket: S3Bucket, destination: ReplicationDestination) Error!void {
    const parameter = "bucket";
    const other = scope.resources.get(destination.bucket);
    // The other account would have to allow it in the policy of its bucket.
    if (location.of(scope.resources, other).account.index != location.of(scope.resources, bucket).account.index) {
        scope.mistake.note.print("castor cannot declare that yet", .{});
        return scope.refuse(parameter, "{s} is in another account. castor cannot declare that yet", .{other.name});
    }
    if (other.versioning != .Enabled) return scope.refuse(parameter, "{s} needs versioning = \"Enabled\"", .{other.name});
    if (bucket.object_lock_configuration != null and other.object_lock_configuration == null) return scope.refuse(parameter, "{s} needs object_lock_configuration, because {s} has it", .{ other.name, bucket.name });
    if (destination.replica_kms_key_id) |key| return check_replica_key(scope, other, key);
    const encryption = bucket.bucket_encryption orelse return;
    if (encryption.sse_algorithm == .AES256) return;
    scope.mistake.note.print("without a key for the copies, S3 does not copy the objects", .{});
    scope.mistake.help.print("Set replica_kms_key_id to the ARN of a key in the region of {s}", .{other.name});
    return scope.fail("it needs replica_kms_key_id, because {s} has the encryption {t}. Without a key for the copies, S3 does not copy the objects", .{ bucket.name, encryption.sse_algorithm });
}

/// S3 takes only an ARN here. `other` is the bucket for the copies.
fn check_replica_key(scope: Scope, other: S3Bucket, key: []const u8) Error!void {
    const parameter = "replica_kms_key_id";
    if (!std.mem.startsWith(u8, key, "arn:")) return scope.refuse(parameter, "\"{s}\" is not an ARN. S3 needs the ARN of the key or of its alias here", .{key});
    try kms_key.check_region(scope, other, parameter, key);
}

fn check_priority(scope: Scope, earlier: []const ReplicationRule, rule: ReplicationRule) Error!void {
    for (earlier, 0..) |other, index| {
        if (other.priority != rule.priority) continue;
        return scope.refuse("priority", "replication_rules[{d}] has the priority {d} already", .{ index, rule.priority });
    }
}

/// S3 takes only ASCII here.
fn is_id(text: []const u8) bool {
    return text.len > 0 and text.len <= limits.bucket_rule_id_characters_max and dique.text.has_only(text, std.ascii.isPrint, "");
}
