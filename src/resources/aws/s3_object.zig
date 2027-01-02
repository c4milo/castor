//! `aws.s3_object`: an ISO image of the files as an object in a bucket, so that the BMC of a server can read it.
const std = @import("std");
const alondra = @import("alondra");
const aws_region = @import("aws").region;
const dique = @import("dique");
const iso_image = @import("../../iso_image.zig");
const limits = @import("../../limits.zig");
const path = @import("../../path.zig");
const ResourceList = @import("../resource_list.zig").ResourceList;
const s3_bucket = @import("s3_bucket.zig");
const s3_website = @import("s3_website.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

/// How many digits of the digest the key has, to keep the URL short.
const digest_digits = 16;
/// The bytes of a key besides the prefix and the name of the ISO image.
const key_end_len = 1 + digest_digits + iso_image.Iso.file_extension.len;

/// An `Object` in the API of S3. The digest in its key says what the ISO image has, so another image gets another URL.
pub const S3Object = struct {
    bucket: alondra.Handle(s3_bucket.S3Bucket),
    iso_image: iso_image.IsoImage,
    /// The start of the key, such as `iso/`.
    prefix: []const u8 = "",

    pub const rules = .{ .iso_image = Rule.custom, .prefix = Rule.custom };

    pub const key: Key = .{ .fields = &.{ "bucket", "prefix", "iso_image" } };
    pub const parent = "bucket";
    /// The output shows the result of `computed_text` as a field with this name.
    pub const computed_field = "url";

    pub fn check(object: S3Object, scope: Scope) Error!void {
        try object.check_prefix(scope);
        try object.check_encryption(scope);
        const images = scope.resources.disks.images;
        const iso = images.isos.find(object.iso_image) orelse return scope.refuse("iso_image", "it is not the result of a call of iso_image", .{});
        if (iso.contents != null) return;
        // The list has an ISO image only when there is a reader.
        const reader = images.reader.?;
        switch (reader.hash_iso(reader.context, iso)) {
            .descriptor => |descriptor| iso.contents = descriptor.digest,
            .refused => |refusal| return scope.refuse_file("iso_image", refusal.path, refusal.reason),
        }
    }

    /// A BMC gets the URL as it is, so the key has only characters that need no escape.
    fn check_prefix(object: S3Object, scope: Scope) Error!void {
        const prefix = object.prefix;
        if (!is_prefix(prefix)) return scope.refuse("prefix", "\"{s}\" is not a prefix that castor takes, such as iso/. End it with \"/\". Each part has only ASCII letters, digits, \"-\", \".\" and \"_\", and is not \".\" or \"..\"", .{prefix});
        const length = prefix.len + object.iso_image.name.len + key_end_len;
        if (length > limits.object_key_bytes_max) return scope.refuse("prefix", "the key of the object has {d} characters, and the limit is {d}", .{ length, limits.object_key_bytes_max });
    }

    /// S3 gives an object that a key of KMS encrypts only to a request with credentials, and a website has none.
    fn check_encryption(object: S3Object, scope: Scope) Error!void {
        const bucket = scope.resources.get(object.bucket);
        const encryption = bucket.bucket_encryption orelse return;
        if (bucket.website_configuration == null or encryption.sse_algorithm == .AES256) return;
        return scope.refuse("bucket", "{s} has a website and the encryption {t}, so nobody could download the object without credentials. Use AES256", .{ bucket.name, encryption.sse_algorithm });
    }

    /// The URL. It is only for an object of the list.
    pub fn computed_text(object: S3Object, resources: *const ResourceList) Url {
        const bucket = resources.get(object.bucket);
        const contents = resources.disks.images.isos.find(object.iso_image).?.contents.?;
        const start: s3_website.ObjectsUrl = .{
            .bucket = bucket.name,
            .region = aws_region.find(resources.get(bucket.region).name).?,
            .has_website = bucket.website_configuration != null,
        };
        var url: Url = .{};
        // `check_prefix` counted the key, and the start is shorter than `start_len_max`.
        const text = std.fmt.bufPrint(&url.memory, "{f}{s}{s}-{s}{s}", .{ start, object.prefix, object.iso_image.name, contents.hex()[0..digest_digits], iso_image.Iso.file_extension }) catch unreachable;
        url.len = text.len;
        return url;
    }
};

/// A prefix is empty or ends with `/`. Without the `/`, the prefix `w` with the name `eb` would make the key of the name `web`.
fn is_prefix(text: []const u8) bool {
    if (text.len == 0) return true;
    const folder = std.mem.cutSuffix(u8, text, "/") orelse return false;
    // A client removes `.` and `..` from a URL, and then asks for another key.
    return dique.text.has_only(text, std.ascii.isAlphanumeric, "-._/") and path.is_relative(folder);
}

/// The bytes of a URL before the key: the scheme, and the host with a bucket, a region and the domain of a partition.
const start_len_max = limits.bucket_name_characters_max + 128;

pub const Url = struct {
    memory: [start_len_max + limits.object_key_bytes_max]u8 = undefined,
    len: usize = 0,

    pub fn slice(url: *const Url) []const u8 {
        return url.memory[0..url.len];
    }
};
