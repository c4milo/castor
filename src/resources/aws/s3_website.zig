//! The website of a bucket: S3 then serves the objects at a second address, its website endpoint.
const std = @import("std");
const aws_region = @import("aws").region;
const dique = @import("dique");
const s3_object_filter = @import("s3_object_filter.zig");

const Rule = dique.Rule;

/// `WebsiteConfiguration` in the API of S3, without its redirects.
pub const WebsiteConfiguration = struct {
    /// The end of the key that S3 gives for a path that ends with `/`. S3 needs one, also when no such object exists.
    index_document: []const u8,
    /// The key of the page for an error.
    error_document: ?[]const u8 = null,

    pub const rules = .{
        .index_document = Rule{ .format = .{ .is_valid = is_index_document, .description = "the name of a page without \"/\", such as index.html" } },
        .error_document = s3_object_filter.key_rule,
    };
};

fn is_index_document(text: []const u8) bool {
    return s3_object_filter.is_key(text) and std.mem.findScalar(u8, text, '/') == null;
}

/// The regions whose website endpoint has a hyphen before the name of the region. Each other region has a dot there. From "Amazon
/// S3 website endpoints" in the AWS General Reference.
const regions_with_hyphen: std.StaticStringMap(void) = .initComptime(.{
    .{"ap-northeast-1"}, .{"ap-southeast-1"}, .{"ap-southeast-2"},
    .{"eu-west-1"},      .{"sa-east-1"},      .{"us-east-1"},
    .{"us-gov-west-1"},  .{"us-west-1"},      .{"us-west-2"},
});

/// The URL of an object.
pub const ObjectUrl = struct {
    bucket: []const u8,
    region: aws_region.Region,
    has_website: bool,
    key: []const u8,

    /// Writes the URL at the website endpoint, which has only http. A bucket without a website has an https URL.
    pub fn format(url: ObjectUrl, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const suffix = url.region.partition.dns_suffix();
        const region = url.region.name;
        if (url.has_website) {
            const separator: u8 = if (regions_with_hyphen.has(region)) '-' else '.';
            return writer.print("http://{s}.s3-website{c}{s}.{s}/{s}", .{ url.bucket, separator, region, suffix, url.key });
        }
        // The certificate of S3 does not match the name of a host with a dot in the name of the bucket.
        if (std.mem.findScalar(u8, url.bucket, '.') != null) return writer.print("https://s3.{s}.{s}/{s}/{s}", .{ region, suffix, url.bucket, url.key });
        return writer.print("https://{s}.s3.{s}.{s}/{s}", .{ url.bucket, region, suffix, url.key });
    }
};

test "the URL of an object" {
    for ([_]struct { []const u8, []const u8, bool, []const u8 }{
        .{ "isos", "us-east-1", true, "http://isos.s3-website-us-east-1.amazonaws.com/web.iso" },
        .{ "isos", "us-gov-west-1", true, "http://isos.s3-website-us-gov-west-1.amazonaws.com/web.iso" },
        .{ "isos", "eu-central-1", true, "http://isos.s3-website.eu-central-1.amazonaws.com/web.iso" },
        .{ "isos", "cn-north-1", true, "http://isos.s3-website.cn-north-1.amazonaws.com.cn/web.iso" },
        .{ "isos.example.com", "eu-central-1", true, "http://isos.example.com.s3-website.eu-central-1.amazonaws.com/web.iso" },
        .{ "isos", "us-east-1", false, "https://isos.s3.us-east-1.amazonaws.com/web.iso" },
        .{ "isos.example.com", "us-east-1", false, "https://s3.us-east-1.amazonaws.com/isos.example.com/web.iso" },
    }) |case| {
        const bucket, const region, const has_website, const expected = case;
        try std.testing.expectFmt(expected, "{f}", .{ObjectUrl{ .bucket = bucket, .region = aws_region.find(region).?, .has_website = has_website, .key = "web.iso" }});
    }
}

test "the endpoints with a hyphen" {
    for ([_][]const u8{ "ap-northeast-1", "ap-southeast-1", "ap-southeast-2", "eu-west-1", "sa-east-1", "us-east-1", "us-gov-west-1", "us-west-1", "us-west-2" }) |name| {
        var expected: [64]u8 = undefined;
        try std.testing.expectFmt(try std.fmt.bufPrint(&expected, "http://isos.s3-website-{s}.amazonaws.com/web.iso", .{name}), "{f}", .{ObjectUrl{ .bucket = "isos", .region = aws_region.find(name).?, .has_website = true, .key = "web.iso" }});
    }
}

test "the index document" {
    for ([_][]const u8{ "index.html", "a b" }) |text| try std.testing.expect(is_index_document(text));
    for ([_][]const u8{ "", "a/index.html", "a\n" }) |text| try std.testing.expect(!is_index_document(text));
}
