//! The certificate of a secure listener. castor cannot declare a certificate, so a file gives its ARN.
const std = @import("std");
const alondra = @import("alondra");
const Arn = @import("arn.zig").Arn;
const aws_region = @import("aws").region;
const dique = @import("dique");
const location = @import("location.zig");
const Scope = @import("../scope.zig").Scope;

const text_module = dique.text;

pub const rule: dique.Rule = .{ .format = .{ .is_valid = is_certificate, .description = "the ARN of a certificate of ACM or IAM, such as arn:aws:acm:us-east-1:111122223333:certificate/12345678-1234-1234-1234-123456789012" } };

/// Refuses a certificate of ACM in another region than `declared`. IAM has no regions.
pub fn check_region(scope: Scope, declared: anytype, certificate_arn: []const u8) alondra.Error!void {
    const certificate_region = parse(certificate_arn).?.region;
    if (certificate_region.len == 0) return;
    const region = location.region_name_of(scope, declared);
    if (!std.mem.eql(u8, certificate_region, region)) return scope.refuse("certificate_arn", "the certificate is in {s}, and not in {s}", .{ certificate_region, region });
}

fn is_certificate(text: []const u8) bool {
    return parse(text) != null;
}

/// Reads `arn:<partition>:acm:<region>:<account>:certificate/<ID>`, or
/// `arn:<partition>:iam::<account>:server-certificate/<path and name>`.
fn parse(text: []const u8) ?Arn {
    const arn = Arn.parse_exact(text) orelse return null;
    if (!location.is_account_id(arn.account)) return null;
    if (std.mem.eql(u8, arn.service, "iam")) {
        return if (arn.region.len == 0 and has_name(arn.resource, "server-certificate/", "/+=,.@_-")) arn else null;
    }
    const region = aws_region.find(arn.region) orelse return null;
    const is_right = std.mem.eql(u8, arn.service, "acm") and std.mem.eql(u8, arn.partition, @tagName(region.partition));
    return if (is_right and has_name(arn.resource, "certificate/", "-")) arn else null;
}

fn has_name(text: []const u8, prefix: []const u8, others: []const u8) bool {
    const name = std.mem.cutPrefix(u8, text, prefix) orelse return false;
    return name.len > 0 and text_module.has_only(name, std.ascii.isAlphanumeric, others);
}

test "a certificate is in ACM or in IAM" {
    for ([_][]const u8{ "arn:aws:acm:us-east-1:111122223333:certificate/1234-abcd", "arn:aws-us-gov:acm:us-gov-west-1:111122223333:certificate/a", "arn:aws:iam::111122223333:server-certificate/web", "arn:aws:iam::111122223333:server-certificate/teams/web" }) |text| try std.testing.expect(is_certificate(text));
    for ([_][]const u8{ "", "web", "arn:aws:acm", "arn:aws:acm:us-east-1", "arn:aws:acm:us-east-1:1:certificate/a", "arn:aws-cn:acm:us-east-1:111122223333:certificate/a", "arn:aws:acm:nowhere:111122223333:certificate/a", "arn:aws:acm:us-east-1:111122223333:certificate/", "arn:aws:acm:us-east-1:111122223333:other/a", "arn:aws:kms:us-east-1:111122223333:certificate/a", "arn:aws:iam:us-east-1:111122223333:server-certificate/web", "arn:other:iam::111122223333:server-certificate/web", "arn:aws:iam::111122223333:user/web" }) |text| try std.testing.expect(!is_certificate(text));
}
