//! `aws.StateBucket`: keeps the state of a project in an S3 bucket, so that runs from different copies of the files share one lock.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const path_module = @import("../../path.zig");
const ResourceList = @import("../resource_list.zig").ResourceList;
const s3_bucket = @import("s3_bucket.zig");
const scope_module = @import("../scope.zig");

const text_module = dique.text;

pub const StateBucket = struct {
    /// castor never creates the bucket.
    name: []const u8,
    /// Its account must own the bucket.
    region: alondra.Handle(location.Region),
    /// The start of the keys of all objects that castor writes.
    prefix: []const u8 = "castor",

    pub const rules = .{
        // The certificate of S3 is for names without a dot.
        .name = dique.Rule{ .format = .{ .is_valid = is_name, .description = std.fmt.comptimePrint("the name of a bucket that can have a state: {d} to {d} lowercase letters, digits and hyphens, with a letter or a digit at each end", .{ limits.bucket_name_characters_min, limits.bucket_name_characters_max }) } },
        .prefix = dique.Rule{ .format = .{ .is_valid = is_prefix, .description = std.fmt.comptimePrint("a prefix such as castor or teams/web: {d} letters, digits and the characters - _ . at most, in parts with a slash between them", .{limits.state_prefix_characters_max}) } },
    };
};

pub fn declare(resources: *ResourceList, evaluator: *alondra.Evaluator, bucket: StateBucket) alondra.Error!StateBucket {
    try dique.check(scope_module.Scope.init(resources, evaluator, "aws.StateBucket"), bucket);
    return bucket;
}

fn is_name(text: []const u8) bool {
    return s3_bucket.is_bucket_name(text) and !s3_bucket.is_reserved(text) and std.mem.findScalar(u8, text, '.') == null;
}

fn is_prefix(text: []const u8) bool {
    // Some programs resolve `.` and `..` in a path.
    return text.len <= limits.state_prefix_characters_max and path_module.is_relative(text) and text_module.has_only(text, std.ascii.isAlphanumeric, "-_./");
}

test "the name and the prefix of a bucket for the state" {
    for ([_][]const u8{ "acme-infrastructure", "abc", "acme-111122223333-us-east-1-an" }) |name| try std.testing.expect(is_name(name));
    for ([_][]const u8{ "", "ab", "Acme", "acme.example", "sthree-acme", "acme-" }) |name| try std.testing.expect(!is_name(name));
    for ([_][]const u8{ "castor", "teams/web_1/v1.0", "a" ** limits.state_prefix_characters_max }) |prefix| try std.testing.expect(is_prefix(prefix));
    for ([_][]const u8{ "", "/castor", "castor/", "a//b", "a/../b", ".", "a b", "a" ** (limits.state_prefix_characters_max + 1) }) |prefix| try std.testing.expect(!is_prefix(prefix));
}
