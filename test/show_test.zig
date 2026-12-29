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
    try castor.show(&configuration.resources, &output.writer);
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
        \\    hosted_zone = aws_route53_hosted_zone "example.com"
        \\    type = "A"
        \\    ttl = 60
        \\    resource_records = ["192.0.2.1"]
        \\
        \\aws_route53_record_set "example.com"  # a.star:4
        \\    hosted_zone = aws_route53_hosted_zone "example.com"
        \\    type = "TXT"
        \\    ttl = 60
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
        \\    region = aws_region "eu-west-1" in aws_account "production" (222222222222)
        \\    cidr_block = "10.0.0.0/16"
        \\    enable_dns_support = True
        \\    enable_dns_hostnames = False
        \\    tags = {"team": "web"}
        \\
        \\aws_security_group "closed"  # a.star:4
        \\    vpc = aws_vpc "a \"b\""
        \\    description = "closed"
        \\    ingress = []
        \\    egress = [Egress(self = True)]
        \\
        \\aws_iam_role "a"  # a.star:5
        \\    account = aws_account "production" (222222222222)
        \\    assume_role_policy = [Statement(effect = "Allow", actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")]
        \\    policies = {"all": [Statement(effect = "Allow", actions = ["*"], resources = ["*"])]}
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
        \\    region = aws_region "eu-west-1" in aws_account "a\" (111111111111)" (222222222222)
        \\    cidr_block = "10.0.0.0/16"
        \\    enable_dns_support = True
        \\    enable_dns_hostnames = False
        \\
        \\aws_vpc "main"  # a.star:3
        \\    region = aws_region "us-east-1" in aws_account "a\" (111111111111)" (222222222222)
        \\    cidr_block = "10.0.0.0/16"
        \\    enable_dns_support = True
        \\    enable_dns_hostnames = False
        \\
        \\aws_route_table "main"  # a.star:4
        \\    vpc = aws_vpc "main" in aws_region "us-east-1" in aws_account "a\" (111111111111)" (222222222222)
        \\
        \\3 resources
        \\
    );
}

test "a NAT gateway can take the traffic to a whole subnet" {
    try expect_output(
        \\account = aws_account(name = "a", id = "222222222222")
        \\region = aws_region(account = account, name = "eu-west-1")
        \\vpc = aws_vpc(name = "a", region = region, cidr_block = "10.0.0.0/16")
        \\subnet = aws_subnet(name = "a", vpc = vpc, cidr_block = "10.0.0.0/24", availability_zone = "eu-west-1a")
        \\gateway = aws_internet_gateway(name = "a", region = region)
        \\aws_vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
        \\nat = aws_nat_gateway(name = "a", subnet = subnet, eip = aws_eip(name = "a", region = region))
        \\routes = aws_route_table(name = "a", vpc = vpc)
        \\aws_route(route_table = routes, destination_cidr_block = "10.0.0.0/24", nat_gateway = nat)
    ,
        \\aws_vpc "a"  # a.star:3
        \\    region = aws_region "eu-west-1" in aws_account "a" (222222222222)
        \\    cidr_block = "10.0.0.0/16"
        \\    enable_dns_support = True
        \\    enable_dns_hostnames = False
        \\
        \\aws_subnet "a"  # a.star:4
        \\    vpc = aws_vpc "a"
        \\    cidr_block = "10.0.0.0/24"
        \\    availability_zone = "eu-west-1a"
        \\    map_public_ip_on_launch = False
        \\
        \\aws_internet_gateway "a"  # a.star:5
        \\    region = aws_region "eu-west-1" in aws_account "a" (222222222222)
        \\
        \\aws_vpc_gateway_attachment  # a.star:6
        \\    vpc = aws_vpc "a"
        \\    internet_gateway = aws_internet_gateway "a"
        \\
        \\aws_eip "a"  # a.star:7
        \\    region = aws_region "eu-west-1" in aws_account "a" (222222222222)
        \\
        \\aws_nat_gateway "a"  # a.star:7
        \\    subnet = aws_subnet "a"
        \\    eip = aws_eip "a"
        \\
        \\aws_route_table "a"  # a.star:8
        \\    vpc = aws_vpc "a"
        \\
        \\aws_route  # a.star:9
        \\    route_table = aws_route_table "a"
        \\    destination_cidr_block = "10.0.0.0/24"
        \\    nat_gateway = aws_nat_gateway "a"
        \\
        \\8 resources
        \\
    );
}

test "an HTTP health check each 6 seconds needs no timeout" {
    try expect_output(
        \\account = aws_account(name = "a", id = "222222222222")
        \\region = aws_region(account = account, name = "eu-west-1")
        \\vpc = aws_vpc(name = "a", region = region, cidr_block = "10.0.0.0/16")
        \\aws_target_group(name = "a", vpc = vpc, protocol = "TCP", port = 80, health_check_protocol = "HTTP", health_check_interval_seconds = 6)
    ,
        \\aws_vpc "a"  # a.star:3
        \\    region = aws_region "eu-west-1" in aws_account "a" (222222222222)
        \\    cidr_block = "10.0.0.0/16"
        \\    enable_dns_support = True
        \\    enable_dns_hostnames = False
        \\
        \\aws_target_group "a"  # a.star:4
        \\    vpc = aws_vpc "a"
        \\    protocol = "TCP"
        \\    port = 80
        \\    health_check_protocol = "HTTP"
        \\    health_check_interval_seconds = 6
        \\
        \\2 resources
        \\
    );
}
