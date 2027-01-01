//! What CoreWeave does with a bucket besides keeping its objects: `coreweave.object_storage_bucket_settings` and
//! `coreweave.object_storage_bucket_inventory`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("../checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const object_storage = @import("object_storage.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

/// Without a value for an argument, castor leaves that setting as it is.
pub const ObjectStorageBucketSettings = struct {
    bucket: alondra.Handle(object_storage.ObjectStorageBucket),
    audit_logging_enabled: ?bool = null,
    /// The most bytes of the storage class STANDARD in the bucket. 0 refuses each new object of that class.
    capacity_cap_bytes: ?u64 = null,
    /// Whether CoreWeave moves the objects that nobody reads to the storage class STANDARD_IA.
    archive_enabled: ?bool = null,
    archive_after_last_access_days: ?u32 = null,
    metadata_table_enabled: ?bool = null,

    pub const rules = .{
        .capacity_cap_bytes = Rule.any,
        .archive_after_last_access_days = Rule{ .range = limits.one_or_more },
    };

    pub const key: Key = .{ .fields = &.{"bucket"} };
    pub const parent = "bucket";

    pub fn check(settings: ObjectStorageBucketSettings, scope: Scope) Error!void {
        const is_archived = settings.archive_enabled orelse false;
        const has_days = settings.archive_after_last_access_days != null;
        if (is_archived and !has_days) return scope.refuse("archive_enabled", "it needs archive_after_last_access_days", .{});
        if (!is_archived and has_days) return scope.refuse("archive_after_last_access_days", "it needs archive_enabled = True", .{});
    }
};

pub const ObjectStorageInventoryVersions = enum { All, Current };

pub const ObjectStorageInventoryFrequency = enum { Daily, Weekly };

pub const ObjectStorageInventoryFormat = enum { CSV, TSV, JSON, ORC, Parquet };

/// A column of the report. The bucket and the key of the object are always there.
pub const ObjectStorageInventoryField = enum { Size, LastModifiedDate, LastAccessedDate, StorageClass, ETag, IsMultipartUploaded, EncryptionStatus, ChecksumAlgorithm };

/// Where CoreWeave writes the reports.
pub const ObjectStorageInventoryDestination = struct {
    /// It can be the bucket of the inventory.
    bucket: alondra.Handle(object_storage.ObjectStorageBucket),
    format: ObjectStorageInventoryFormat,
    /// The start of the key of each report, such as `inventory/`.
    prefix: ?[]const u8 = null,

    pub const rules = .{ .prefix = rules_module.not_empty };
};

/// A report with the list of the objects in a bucket.
pub const ObjectStorageBucketInventory = struct {
    name: []const u8,
    bucket: alondra.Handle(object_storage.ObjectStorageBucket),
    enabled: bool = true,
    included_object_versions: ObjectStorageInventoryVersions,
    /// The start of the keys of the objects in the report. Without one, the report has every object.
    prefix: ?[]const u8 = null,
    frequency: ObjectStorageInventoryFrequency,
    optional_fields: []const ObjectStorageInventoryField = &.{},
    destination: ObjectStorageInventoryDestination,

    pub const rules = .{ .name = rules_module.not_empty, .prefix = rules_module.not_empty };

    pub const key: Key = .{ .fields = &.{ "bucket", "name" } };
    pub const parent = "bucket";

    pub fn check(inventory: ObjectStorageBucketInventory, scope: Scope) Error!void {
        try checks.refuse_repeated(scope, "optional_fields", inventory.optional_fields);
        var count: usize = 1;
        var others = scope.resources.all(ObjectStorageBucketInventory);
        while (others.next()) |other| count += @intFromBool(other.bucket.index == inventory.bucket.index);
        try checks.check_count(scope, "bucket", count, limits.bucket_inventories_max, "inventories");
    }
};
