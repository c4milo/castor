//! Mistakes with private hosted zones, and how castor shows one beside a public zone.
const std = @import("std");
const castor = @import("castor");
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

/// A VPC that can have a private zone, and one of another region.
const networks =
    \\web = aws_vpc(name = "web", region = virginia, cidr_block = "10.2.0.0/16", enable_dns_hostnames = True)
    \\far = aws_vpc(name = "far", region = ireland, cidr_block = "10.3.0.0/16", enable_dns_hostnames = True)
    \\
;

inline fn zone(comptime vpcs: []const u8) []const u8 {
    return "aws_route53_hosted_zone(name = 'example.com', account = production" ++ vpcs ++ ")\n";
}

test "private hosted zones" {
    const needs_dns = " needs enable_dns_support = True and enable_dns_hostnames = True for a private zone";
    try expect_failures(&.{
        .{ zone(", vpcs = [vpc]"), "aws_route53_hosted_zone: for parameter vpcs[0]: the VPC a" ++ needs_dns },
        .{ "silent = aws_vpc(name = 'silent', region = virginia, cidr_block = '10.2.0.0/16', enable_dns_support = False)\n" ++ zone(", vpcs = [silent]"), "aws_route53_hosted_zone: for parameter vpcs[0]: the VPC silent" ++ needs_dns },
        .{ networks ++ "other = aws_vpc(name = 'other', region = aws_region(account = test, name = 'us-east-1'), cidr_block = '10.4.0.0/16', enable_dns_hostnames = True)\n" ++ zone(", vpcs = [web, other]"), "aws_route53_hosted_zone: for parameter vpcs[1]: the VPC other is in another account. AWS needs an authorization for it, which castor does not have" },
        .{ networks ++ zone(", vpcs = [web, far, web]"), "aws_route53_hosted_zone: for parameter vpcs[2]: the list has it already" },
        .{ networks ++ zone(", vpcs = [web]") ++ zone(", vpcs = [web]"), "aws_route53_hosted_zone: for parameter vpcs[0]: the VPC web has a private zone with the name example.com already" },
        .{ networks ++ zone(", vpcs = [web]") ++ zone(", vpcs = [far, web]"), "aws_route53_hosted_zone: for parameter vpcs[1]: the VPC web has a private zone with the name example.com already" },
        .{ zone("") ++ zone(""), "aws_route53_hosted_zone: a.star:22:24 already declares one with the same name" },
        .{ networks ++ "aws_route53_hosted_zone(name = 'com', account = production, vpcs = [web])", "aws_route53_hosted_zone: for parameter name: com is a top-level domain, which cannot be a zone at AWS" },
    });
    try expect_success(networks ++ zone("") ++ zone(", vpcs = [web]") ++ zone(", vpcs = [far]"));
    try expect_success(networks ++ zone(", vpcs = [web, far]") ++ "aws_route53_hosted_zone(name = 'db.example.com', account = production, vpcs = [web])");
}

test "the number of VPCs in a hosted zone" {
    const many = "networks = [aws_vpc(name = 'n%d' % i, region = virginia, cidr_block = '10.2.0.0/16', enable_dns_hostnames = True) for i in range({d})]\n" ++
        "aws_route53_hosted_zone(name = 'example.com', account = production, vpcs = networks)";
    try expect_success(std.fmt.comptimePrint(many, .{300}));
    try support.expect_failure(std.fmt.comptimePrint(many, .{301}), "aws_route53_hosted_zone: for parameter vpcs: 301 VPCs are more than 300");
}

test "a reference to a private zone names its VPCs" {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{});
    defer configuration.deinit(gpa);
    try configuration.run("a.star",
        \\account = aws_account(name = "production", id = "222222222222")
        \\web = aws_vpc(name = "web", region = aws_region(account = account, name = "eu-west-1"), cidr_block = "10.0.0.0/16", enable_dns_hostnames = True)
        \\zones = [aws_route53_hosted_zone(name = "example.com", account = account, vpcs = vpcs) for vpcs in [[], [web]]]
        \\[aws_route53_record_set(hosted_zone = zone, name = "example.com", type = "A", ttl = 60, resource_records = ["192.0.2.1"]) for zone in zones]
    );
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try castor.show(&configuration, .{ .writer = &text.writer, .mode = .no_color });
    const public = "hosted_zone      = aws_route53_hosted_zone \"example.com\" in aws_account \"production\" (222222222222)";
    try expect_part(text.written(), public ++ "\n");
    try expect_part(text.written(), public ++ " with vpcs = [aws_vpc \"web\"]\n");

    text.clearRetainingCapacity();
    const json: castor.JsonShow = .{ .writer = &text.writer, .folder_path = "." };
    try json.show_all(&configuration);
    const reference = "\"hosted_zone\":{\"ref\":\"aws_route53_hosted_zone\",\"name\":\"example.com\",\"account\":\"222222222222\"";
    try expect_part(text.written(), reference ++ "}");
    try expect_part(text.written(), reference ++ ",\"vpcs\":[{\"ref\":\"aws_vpc\",\"name\":\"web\",\"account\":\"222222222222\",\"region\":\"eu-west-1\"}]}");
}

fn expect_part(text: []const u8, part: []const u8) !void {
    if (std.mem.find(u8, text, part) != null) return;
    std.debug.print("no {s} in:\n{s}\n", .{ part, text });
    return error.TestExpectedPart;
}
