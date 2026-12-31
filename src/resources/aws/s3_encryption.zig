//! The default encryption of the new objects of a bucket.
const alondra = @import("alondra");
const kms_key = @import("kms_key.zig");
const s3_bucket = @import("s3_bucket.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Scope = scope_module.Scope;

/// `AES256` is SSE-S3, `aws:kms` is SSE-KMS, and `aws:kms:dsse` encrypts twice with a key of KMS.
pub const SseAlgorithm = enum { AES256, @"aws:kms", @"aws:kms:dsse" };

pub const BucketEncryption = struct {
    sse_algorithm: SseAlgorithm,
    /// Without it, S3 uses the key `aws/s3` of the account.
    kms_master_key_id: ?[]const u8 = null,
    /// Whether S3 keeps a key for the bucket for a time, and so calls KMS less often.
    bucket_key_enabled: bool = false,

    pub const rules = .{ .kms_master_key_id = kms_key.rule };

    /// `scope` is that of the record.
    pub fn check(encryption: BucketEncryption, scope: Scope, bucket: s3_bucket.S3Bucket) Error!void {
        const algorithm = encryption.sse_algorithm;
        if (encryption.bucket_key_enabled and algorithm != .@"aws:kms") return scope.refuse("bucket_key_enabled", "it needs sse_algorithm = \"aws:kms\", and not \"{t}\"", .{algorithm});
        if (algorithm == .AES256 and encryption.kms_master_key_id != null) return scope.refuse("kms_master_key_id", "AES256 takes no key of KMS", .{});
        try kms_key.check_region(scope, bucket, "kms_master_key_id", encryption.kms_master_key_id);
    }
};
