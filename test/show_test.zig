//! What `castor show` writes for files that are right.
const std = @import("std");
const castor = @import("castor");

fn expect_output(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{});
    defer configuration.deinit(gpa);
    configuration.run("a.star", source) catch {
        std.debug.print("{f}", .{configuration.evaluator.failure});
        return error.TestUnexpectedFailure;
    };
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    try castor.show(&configuration, &output.writer);
    try std.testing.expectEqualStrings(expected, output.written());
}

test "the same DNS name can have two types" {
    try expect_output(
        \\production = aws_account(name = "production", id = "222222222222")
        \\zone = aws_route53_hosted_zone(name = "example.com", account = production)
        \\aws_route53_record_set(hosted_zone = zone, name = "example.com", type = "A", ttl = 60, resource_records = ["192.0.2.1"])
        \\aws_route53_record_set(hosted_zone = zone, name = "example.com", type = "TXT", ttl = 60, resource_records = ['"v=spf1 -all"'])
    ,
        \\aws_route53_hosted_zone "example.com"  # a.star:2
        \\    account = aws_account "production" (222222222222)
        \\
        \\aws_route53_record_set "example.com"  # a.star:3
        \\    hosted_zone      = aws_route53_hosted_zone "example.com"
        \\    type             = "A"
        \\    ttl              = 60
        \\    resource_records = ["192.0.2.1"]
        \\
        \\aws_route53_record_set "example.com"  # a.star:4
        \\    hosted_zone      = aws_route53_hosted_zone "example.com"
        \\    type             = "TXT"
        \\    ttl              = 60
        \\    resource_records = ["\"v=spf1 -all\""]
        \\
        \\3 resources
        \\
    );
}

test "a resource shows the values that it has" {
    try expect_output(
        \\production = aws_account(name = "production", id = "222222222222")
        \\ireland = aws_region(account = production, name = "eu-west-1")
        \\vpc = aws_vpc(name = "a \"b\"", region = ireland, cidr_block = "10.0.0.0/16", tags = {"team": "web"})
        \\aws_security_group(name = "closed", vpc = vpc, description = "closed", ingress = [], egress = [Egress(self = True)])
        \\role = aws_iam_role(
        \\    name = "a",
        \\    account = production,
        \\    assume_role_policy = [Statement(actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")],
        \\    policies = {"all": [Statement(actions = ["*"], resources = ["*"])]},
        \\)
    ,
        \\aws_vpc "a \"b\""  # a.star:3
        \\    region               = aws_region "eu-west-1" in aws_account "production" (222222222222)
        \\    cidr_block           = "10.0.0.0/16"
        \\    enable_dns_support   = True
        \\    enable_dns_hostnames = False
        \\    tags                 = {"team": "web"}
        \\
        \\aws_security_group "closed"  # a.star:4
        \\    vpc         = aws_vpc "a \"b\""
        \\    description = "closed"
        \\    ingress     = []
        \\    egress      = [Egress(self = True)]
        \\
        \\aws_iam_role "a"  # a.star:5
        \\    account            = aws_account "production" (222222222222)
        \\    assume_role_policy = [Statement(effect = "Allow", actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")]
        \\    policies           = {"all": [Statement(effect = "Allow", actions = ["*"], resources = ["*"])]}
        \\
        \\3 resources
        \\
    );
}

test "a reference says its place when its name is not the only one" {
    try expect_output(
        \\account = aws_account(name = "a\" (111111111111)", id = "222222222222")
        \\regions = [aws_region(account = account, name = name) for name in ["eu-west-1", "us-east-1"]]
        \\vpcs = [aws_vpc(name = "main", region = region, cidr_block = "10.0.0.0/16") for region in regions]
        \\aws_route_table(name = "main", vpc = vpcs[1])
    ,
        \\aws_vpc "main"  # a.star:3
        \\    region               = aws_region "eu-west-1" in aws_account "a\" (111111111111)" (222222222222)
        \\    cidr_block           = "10.0.0.0/16"
        \\    enable_dns_support   = True
        \\    enable_dns_hostnames = False
        \\
        \\aws_vpc "main"  # a.star:3
        \\    region               = aws_region "us-east-1" in aws_account "a\" (111111111111)" (222222222222)
        \\    cidr_block           = "10.0.0.0/16"
        \\    enable_dns_support   = True
        \\    enable_dns_hostnames = False
        \\
        \\aws_route_table "main"  # a.star:4
        \\    vpc = aws_vpc "main" in aws_region "us-east-1" in aws_account "a\" (111111111111)" (222222222222)
        \\
        \\3 resources
        \\
    );
}

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
}
