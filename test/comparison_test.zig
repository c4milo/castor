//! Compares declared networks with those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const Difference = castor.comparison.Difference;
const ec2 = aws.ec2;
const expect_text = support.expect_text;
const lasting = support.lasting;
const make_gateway = support.make_gateway;
const make_vpc = support.make_vpc;
const named = support.named;
const Test = support.Test;
const testing = std.testing;
const vpc_source = support.vpc_source;

const network_source = vpc_source ++
    \\aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\gateway = aws.internet_gateway(name = "web", region = region)
    \\aws.vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
    \\
;

/// Makes what `network_source` declares, and returns the ID of the VPC.
fn make_network(self: *Test) ![]const u8 {
    const session = self.client.virginia;
    const vpc_id = try make_vpc(session, "10.0.0.0/16");
    _ = try support.make_subnet(session, vpc_id);
    const gateway_id = try make_gateway(session, &named("web"));
    try session.call(ec2.AttachInternetGateway{ .vpc_id = vpc_id, .internet_gateway_id = gateway_id });
    return vpc_id;
}

test "an empty account" {
    const self = try Test.start(network_source ++
        \\bucket = aws.s3_bucket(name = "castor-test", region = region)
    );
    defer self.end();
    try self.compare();
    for (self.states()[0..4]) |state| try testing.expectEqual(.missing, std.meta.activeTag(state));
    try testing.expectEqual(.not_compared, std.meta.activeTag(self.states()[4]));
    try testing.expectEqual(0, self.comparison.undeclared.items.len);
}

test "castor does not compare the resources of IAM and the policy of a bucket" {
    const self = try Test.start(vpc_source ++
        \\github = aws.iam_oidc_provider(name = "github", account = production, url = "https://token.actions.githubusercontent.com")
        \\aws.iam_saml_provider(name = "okta", account = production, saml_metadata_document = "<" * 1000)
        \\bucket = aws.s3_bucket(name = "castor-test", region = region)
        \\aws.s3_bucket_policy(bucket = bucket, statements = [Statement(principals = [Principal(account = production)], actions = ["s3:*"], resources = ["arn:aws:s3:::castor-test"])])
    );
    defer self.end();
    try self.compare();
    for (self.states()[1..]) |state| try testing.expectEqual(.not_compared, std.meta.activeTag(state));
}

test "AWS has what the file declares" {
    const self = try Test.start(network_source);
    defer self.end();
    const vpc_id = try make_network(self);
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
    try testing.expectEqualStrings(vpc_id, self.states()[0].found.id.?);
    try testing.expectEqual(null, self.states()[3].found.id);
    try testing.expectEqual(0, self.comparison.undeclared.items.len);
}

test "another block needs a new VPC" {
    const self = try Test.start(vpc_source);
    defer self.end();
    _ = try make_vpc(self.client.virginia, "10.1.0.0/16");
    try self.compare();
    try testing.expectEqual(1, self.differences(0).len);
    try expect_text("cidr_block", "10.1.0.0/16", .replacement, self.differences(0)[0]);
}

test "the DNS settings of a VPC" {
    const self = try Test.start(vpc_source);
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try make_vpc(session, "10.0.0.0/16");
    try session.call(ec2.ModifyVpcAttribute{ .vpc_id = vpc_id, .attribute = .{ .enable_dns_support = .{ .value = false } } });
    try session.call(ec2.ModifyVpcAttribute{ .vpc_id = vpc_id, .attribute = .{ .enable_dns_hostnames = .{ .value = true } } });
    try self.compare();
    try testing.expectEqualDeep(&[_]Difference{
        .{ .field = "enable_dns_support", .actual = .{ .boolean = false }, .change = .in_place },
        .{ .field = "enable_dns_hostnames", .actual = .{ .boolean = true }, .change = .in_place },
    }, self.differences(0));
}

test "the settings of a subnet" {
    const self = try Test.start(network_source);
    defer self.end();
    const session = self.client.virginia;
    _ = try make_vpc(session, "10.0.0.0/16");
    const other_vpc = lasting(session, (try session.call(ec2.CreateVpc{ .cidr_block = "10.0.0.0/16" })).vpc.vpc_id);
    const subnet_id = lasting(session, (try session.call(ec2.CreateSubnet{ .vpc_id = other_vpc, .cidr_block = "10.0.1.0/24", .availability_zone = "us-east-1b", .tag_specifications = &.{.{ .resource_type = .subnet, .tags = &named("web-a") }} })).subnet.subnet_id);
    try session.call(ec2.ModifySubnetAttribute{ .subnet_id = subnet_id, .attribute = .{ .map_public_ip_on_launch = .{ .value = true } } });
    try self.compare();
    try testing.expectEqual(4, self.differences(1).len);
    try expect_text("vpc", other_vpc, .replacement, self.differences(1)[0]);
    try expect_text("cidr_block", "10.0.1.0/24", .replacement, self.differences(1)[1]);
    try expect_text("availability_zone", "us-east-1b", .replacement, self.differences(1)[2]);
    try testing.expectEqualDeep(Difference{ .field = "map_public_ip_on_launch", .actual = .{ .boolean = true }, .change = .in_place }, self.differences(1)[3]);
}

test "a subnet whose VPC is missing" {
    const self = try Test.start(network_source);
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try make_network(self);
    try session.call(ec2.CreateTags{ .resources = &.{vpc_id}, .tags = &.{.{ .key = "castor:name", .value = "old" }} });
    try self.compare();
    try testing.expectEqual(.missing, std.meta.activeTag(self.states()[0]));
    try expect_text("vpc", vpc_id, .replacement, self.differences(1)[0]);
    try expect_text("vpc", vpc_id, .replacement, self.differences(3)[0]);
}

test "changed tags" {
    const self = try Test.start(vpc_source);
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try make_vpc(session, "10.0.0.0/16");
    try session.call(ec2.CreateTags{ .resources = &.{vpc_id}, .tags = &.{ .{ .key = "Name", .value = "by hand" }, .{ .key = "team", .value = "api" } } });
    try self.compare();
    // castor treats `Name` like any other tag.
    try testing.expectEqual(1, self.differences(0).len);
    const tags = self.differences(0)[0].actual.tags.entries;
    try testing.expectEqual(3, tags.len);
    try testing.expectEqualStrings("team", tags[1].key);
    try testing.expectEqualStrings("api", tags[1].value);
    try testing.expectEqualStrings("Name", tags[2].key);
    try testing.expectEqualStrings("by hand", tags[2].value);
}

test "the tag Name of a file" {
    const self = try Test.start("region = aws.region(account = aws.account(name = \"production\", id = \"111122223333\"), name = \"us-east-1\")\naws.internet_gateway(name = \"web\", region = region, tags = {\"Name\": \"Web gateway\"})");
    defer self.end();
    _ = try make_gateway(self.client.virginia, &.{ .{ .key = "Name", .value = "Web gateway" }, .{ .key = "castor:name", .value = "web" } });
    try self.compare();
    try testing.expectEqual(0, self.differences(0).len);
}

test "a tag that the file does not declare" {
    const self = try Test.start(vpc_source);
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try make_vpc(session, "10.0.0.0/16");
    try session.call(ec2.CreateTags{ .resources = &.{vpc_id}, .tags = &.{.{ .key = "extra", .value = "" }} });
    try self.compare();
    try testing.expectEqual(1, self.differences(0).len);
    try testing.expectEqual(3, self.differences(0)[0].actual.tags.entries.len);
}

test "a VPC with another internet gateway" {
    const self = try Test.start(network_source);
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try make_vpc(session, "10.0.0.0/16");
    _ = try make_gateway(session, &named("web"));
    const other_gateway = try make_gateway(session, &.{.{ .key = "Name", .value = "by hand" }});
    try session.call(ec2.AttachInternetGateway{ .vpc_id = vpc_id, .internet_gateway_id = other_gateway });
    try self.compare();
    try testing.expectEqual(1, self.differences(3).len);
    try expect_text("internet_gateway", other_gateway, .replacement, self.differences(3)[0]);
}

test "an internet gateway of another VPC" {
    const self = try Test.start(network_source);
    defer self.end();
    const session = self.client.virginia;
    _ = try make_vpc(session, "10.0.0.0/16");
    const other_vpc = lasting(session, (try session.call(ec2.CreateVpc{ .cidr_block = "10.9.0.0/16" })).vpc.vpc_id);
    const gateway_id = try make_gateway(session, &named("web"));
    try session.call(ec2.AttachInternetGateway{ .vpc_id = other_vpc, .internet_gateway_id = gateway_id });
    try self.compare();
    try testing.expectEqual(1, self.differences(3).len);
    try expect_text("vpc", other_vpc, .replacement, self.differences(3)[0]);
}

test "an internet gateway without a VPC" {
    const self = try Test.start(network_source);
    defer self.end();
    _ = try make_vpc(self.client.virginia, "10.0.0.0/16");
    _ = try make_gateway(self.client.virginia, &named("web"));
    try self.compare();
    try testing.expectEqual(0, self.differences(2).len);
    try testing.expectEqual(.missing, std.meta.activeTag(self.states()[3]));
}

test "two VPCs with the same name" {
    const self = try Test.start(vpc_source);
    defer self.end();
    const first_id = try make_vpc(self.client.virginia, "10.0.0.0/16");
    const second_id = try make_vpc(self.client.virginia, "10.0.0.0/16");
    try testing.expectError(error.SameNameTwice, self.compare());
    const same_name = self.comparison.same_name.?;
    try testing.expectEqual(0, same_name.index);
    try testing.expectEqualStrings(first_id, same_name.ids[0]);
    try testing.expectEqualStrings(second_id, same_name.ids[1]);
}

test "a VPC that AWS deletes" {
    const self = try Test.start(vpc_source);
    defer self.end();
    const session = self.client.virginia;
    session.service.find(try make_vpc(session, "10.0.0.0/16")).?.state = "deleting";
    try self.compare();
    try testing.expectEqual(.missing, std.meta.activeTag(self.states()[0]));
}

test "a new VPC beside the one that AWS deletes" {
    const self = try Test.start(vpc_source);
    defer self.end();
    const session = self.client.virginia;
    session.service.find(try make_vpc(session, "10.0.0.0/16")).?.state = "deleting";
    const vpc_id = try make_vpc(session, "10.0.0.0/16");
    try self.compare();
    try testing.expectEqualStrings(vpc_id, self.states()[0].found.id.?);
}

test "an internet gateway that AWS detaches, or has detached" {
    for ([_]?[]const u8{ null, "detaching", "detached" }) |state| {
        const self = try Test.start(network_source);
        defer self.end();
        const session = self.client.virginia;
        _ = try make_network(self);
        for (session.service.resources[0..session.service.resources_len]) |*resource| {
            if (resource.type == .@"internet-gateway") resource.state = state;
        }
        try self.compare();
        try testing.expectEqual(.missing, std.meta.activeTag(self.states()[3]));
    }
}

test "an empty token on the last page" {
    const self = try Test.start(vpc_source);
    defer self.end();
    _ = try make_vpc(self.client.virginia, "10.0.0.0/16");
    self.client.virginia.service.has_empty_last_token = true;
    try self.compare();
    try testing.expectEqual(0, self.differences(0).len);
}

test "an answer that never ends" {
    const self = try Test.start(vpc_source);
    defer self.end();
    _ = try make_vpc(self.client.virginia, "10.0.0.0/16");
    self.client.virginia.service.page_max = 0;
    try testing.expectError(error.TooManyPages, self.compare());
}

test "the same name in two regions" {
    const self = try Test.start(vpc_source ++
        \\ireland = aws.region(account = production, name = "eu-west-1")
        \\aws.vpc(name = "web", region = ireland, cidr_block = "10.0.0.0/16", tags = {"team": "web", "stage": "live"})
    );
    defer self.end();
    _ = try make_vpc(self.client.ireland, "10.0.0.0/16");
    try self.compare();
    try testing.expectEqual(.missing, std.meta.activeTag(self.states()[0]));
    try testing.expectEqual(0, self.differences(1).len);
}

test "a resource that no file declares, and one that castor did not make" {
    const self = try Test.start(vpc_source);
    defer self.end();
    const session = self.client.virginia;
    const gateway_id = try make_gateway(session, &named("old"));
    _ = try make_gateway(session, &.{.{ .key = "Name", .value = "by hand" }});
    try self.compare();
    try testing.expectEqual(1, self.comparison.undeclared.items.len);
    const undeclared = self.comparison.undeclared.items[0];
    try testing.expectEqualStrings("aws.internet_gateway", undeclared.function);
    try testing.expectEqualStrings("old", undeclared.name);
    try testing.expectEqualStrings(gateway_id, undeclared.id);
}

test "the second page" {
    const self = try Test.start(network_source);
    defer self.end();
    const session = self.client.virginia;
    _ = try session.call(ec2.CreateVpc{ .cidr_block = "10.3.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &named("old") }} });
    _ = try make_network(self);
    session.service.page_max = 1;
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
    try testing.expectEqual(1, self.comparison.undeclared.items.len);
    try testing.expectEqualStrings("old", self.comparison.undeclared.items[0].name);
}

test {
    _ = @import("adopt_lookup_test.zig");
    _ = @import("adopt_refusal_test.zig");
    _ = @import("adopt_test.zig");
    _ = @import("adoption_test.zig");
    _ = @import("connection_comparison_test.zig");
    _ = @import("comparison_requests_test.zig");
    _ = @import("ec2_image_comparison_test.zig");
    _ = @import("ec2_instance_comparison_test.zig");
    _ = @import("ipv6_network_comparison_test.zig");
    _ = @import("network_controls_comparison_test.zig");
    _ = @import("network_interface_comparison_test.zig");
    _ = @import("private_link_comparison_test.zig");
    _ = @import("route_comparison_test.zig");
    _ = @import("security_group_comparison_test.zig");
    _ = @import("show_comparison_test.zig");
    _ = @import("transit_gateway_route_table_comparison_test.zig");
    _ = @import("volume_comparison_test.zig");
    _ = @import("vpn_comparison_test.zig");
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
}
