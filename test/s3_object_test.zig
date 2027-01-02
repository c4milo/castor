//! `aws.s3_object`: the message for each mistake, and the URL that `castor show` prints.
const std = @import("std");
const castor = @import("castor");

const expect_failure = @import("image_files.zig").expect_failure;
const Reader = @import("image_files.zig").Reader;
const testing = std.testing;

const start =
    \\web = oci_image(name = 'web', files = {'/bin/web': 'web'}, architecture = 'arm64', entrypoint = ['/bin/web'])
    \\iso = iso_image(name = 'web', images = [web], kernels = {'arm64': 'kernel'}, certificate = 'certificate')
    \\account = aws.account(name = 'a', id = '111122223333')
    \\region = aws.region(account = account, name = 'us-east-1')
    \\
;
const website = "website_configuration = WebsiteConfiguration(index_document = 'index.html')";

/// A bucket with the name `isos` and these other arguments.
inline fn bucket_with(comptime arguments: []const u8) []const u8 {
    return start ++ "isos = aws.s3_bucket(name = 'isos', region = region, " ++ arguments ++ ")\n";
}

const object = "aws.s3_object(bucket = isos, iso_image = iso)\n";

inline fn object_at(comptime prefix: []const u8) []const u8 {
    return bucket_with(website) ++ "aws.s3_object(bucket = isos, iso_image = iso, prefix = " ++ prefix ++ ")\n";
}

test "the mistakes in an object" {
    var reader: Reader = .{};
    const no_prefix = " is not a prefix that castor takes, such as iso/. End it with \"/\". Each part has only ASCII letters, digits, \"-\", \".\" and \"_\", and is not \".\" or \"..\"";
    const encrypted = bucket_with(website ++ ", bucket_encryption = BucketEncryption(sse_algorithm = 'aws:kms')");
    const encrypted_twice = bucket_with(website ++ ", bucket_encryption = BucketEncryption(sse_algorithm = 'aws:kms:dsse')");
    for ([_][2][]const u8{
        .{ bucket_with(website) ++ "aws.s3_object(bucket = isos, iso_image = IsoImage(name = 'other'))", "aws.s3_object: for parameter iso_image: it is not the result of a call of iso_image" },
        .{ object_at("'/iso/'"), "aws.s3_object: for parameter prefix: \"/iso/\"" ++ no_prefix },
        .{ object_at("'iso//'"), "aws.s3_object: for parameter prefix: \"iso//\"" ++ no_prefix },
        .{ object_at("'../'"), "aws.s3_object: for parameter prefix: \"../\"" ++ no_prefix },
        .{ object_at("'iso/./'"), "aws.s3_object: for parameter prefix: \"iso/./\"" ++ no_prefix },
        .{ object_at("'a b/'"), "aws.s3_object: for parameter prefix: \"a b/\"" ++ no_prefix },
        .{ object_at("'a?b/'"), "aws.s3_object: for parameter prefix: \"a?b/\"" ++ no_prefix },
        // The key has 24 characters besides the prefix: web, a hyphen, 16 digits and .iso.
        .{ object_at("'a' * 1000 + '/'"), "aws.s3_object: for parameter prefix: the key of the object has 1025 characters, and the limit is 1024" },
        .{ encrypted_twice ++ object, "aws.s3_object: for parameter bucket: isos has a website and the encryption aws:kms:dsse, so nobody could download the object without credentials. Use AES256" },
        .{ encrypted ++ object, "aws.s3_object: for parameter bucket: isos has a website and the encryption aws:kms, so nobody could download the object without credentials. Use AES256" },
        .{ bucket_with(website) ++ object ++ object, "aws.s3_object: a.star:6:14 already declares one with the same bucket and iso_image" },
    }) |case| try expect_failure(case[0], &reader, case[1]);
    reader = .{ .iso_refusal = .{ .path = "kernel", .reason = "the kernel changed while castor ran" } };
    try expect_failure(bucket_with(website) ++ object, &reader, "aws.s3_object: for parameter iso_image: kernel: the kernel changed while castor ran");
}

/// Checks the URLs of the objects of `source`, in their order.
fn expect_urls(source: []const u8, expected: []const []const u8) !void {
    var reader: Reader = .{};
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader(), .needs_project = false });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", source);
    try testing.expectEqual(1, reader.iso_hashes); // also for two objects with one ISO image
    var count: usize = 0;
    for (configuration.resources.entries.items) |entry| {
        if (entry.resource != .@"aws.s3_object") continue;
        try testing.expectEqualStrings(expected[count], entry.resource.@"aws.s3_object".computed_text(&configuration.resources).slice());
        count += 1;
    }
    try testing.expectEqual(expected.len, count);
}

test "the URL of an object has the digest of the ISO image" {
    // The start of the SHA-256 of "web", because the reader of these tests hashes only the name of an ISO image.
    const digits = "4b5e57f6eb2f42b9";
    const site = "http://isos.s3-website-us-east-1.amazonaws.com/";
    try expect_urls(bucket_with(website) ++ object ++ "aws.s3_object(bucket = isos, iso_image = iso, prefix = 'iso/')\n", &.{ site ++ "web-" ++ digits ++ ".iso", site ++ "iso/web-" ++ digits ++ ".iso" });
    try expect_urls(bucket_with("") ++ object, &.{"https://isos.s3.us-east-1.amazonaws.com/web-" ++ digits ++ ".iso"});
    // Without a website, a program with credentials can read the object.
    try expect_urls(bucket_with("bucket_encryption = BucketEncryption(sse_algorithm = 'aws:kms')") ++ object, &.{"https://isos.s3.us-east-1.amazonaws.com/web-" ++ digits ++ ".iso"});
    try expect_urls(bucket_with(website) ++ "aws.s3_object(bucket = isos, iso_image = iso, prefix = 'a' * 999 + '/')\n", &.{site ++ "a" ** 999 ++ "/web-" ++ digits ++ ".iso"});
}
