//! Amazon Resource Names, `arn:<partition>:<service>:<region>:<account>:<resource>`.
const std = @import("std");
const aws_region = @import("aws").region;
const dique = @import("dique");

const text_module = dique.text;

pub const Arn = struct {
    partition: []const u8,
    service: []const u8,
    /// Empty for a service without regions, such as IAM.
    region: []const u8,
    /// Empty for a bucket and its objects.
    account: []const u8,
    resource: []const u8,

    /// Null when the text does not have all six fields. AWS completes a shorter ARN with `*`, which can allow more than a
    /// person expects. AWS allows no wildcard in the partition and in the service. The text must be UTF-8 without control
    /// characters, because it goes into JSON.
    pub fn parse(text: []const u8) ?Arn {
        if (text_module.count_characters(text) == null) return null;
        var fields = std.mem.splitScalar(u8, text, ':');
        if (!std.mem.eql(u8, fields.first(), "arn")) return null;
        const arn: Arn = .{
            .partition = fields.next() orelse return null,
            .service = fields.next() orelse return null,
            .region = fields.next() orelse return null,
            .account = fields.next() orelse return null,
            .resource = fields.rest(),
        };
        if (arn.partition.len == 0 or arn.service.len == 0 or arn.resource.len == 0) return null;
        return if (has_wildcard(arn.partition) or has_wildcard(arn.service)) null else arn;
    }

    /// As `parse`, for the name of one thing in a partition that castor knows: no field has a wildcard.
    pub fn parse_exact(text: []const u8) ?Arn {
        const arn = parse(text) orelse return null;
        if (has_wildcard(text) or std.meta.stringToEnum(aws_region.Partition, arn.partition) == null) return null;
        return arn;
    }
};

/// The name at the end of the ARN of a role or an instance profile, such as `arn:aws:iam::111122223333:role/path/web`.
pub fn name_of(arn: []const u8) []const u8 {
    return arn[if (std.mem.findScalarLast(u8, arn, '/')) |slash| slash + 1 else 0..];
}

pub fn has_wildcard(text: []const u8) bool {
    return std.mem.findAny(u8, text, "*?") != null;
}

test "the fields of an ARN" {
    const arn = Arn.parse("arn:aws:iam::111122223333:role/a:b").?;
    try std.testing.expectEqualStrings("iam", arn.service);
    try std.testing.expectEqualStrings("", arn.region);
    try std.testing.expectEqualStrings("111122223333", arn.account);
    try std.testing.expectEqualStrings("role/a:b", arn.resource);
    for ([_][]const u8{ "", "arn", "arn:aws:s3:files", "arn:aws:s3:::", "arn::s3:::files", "arn:aws:s*:::files", "arn:aws:s3:::\n", "urn:aws:s3:::files" }) |text| try std.testing.expectEqual(null, Arn.parse(text));
}

test "an exact ARN has no wildcard" {
    try std.testing.expect(Arn.parse("arn:aws:s3:::files/*") != null);
    for ([_][]const u8{ "arn:aws:s3:::files/*", "arn:awsx:iam::111122223333:root" }) |text| try std.testing.expectEqual(null, Arn.parse_exact(text));
}
