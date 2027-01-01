//! `castor adopt` with the fake EC2 of two regions: what it finds, and the code that it writes.
const std = @import("std");
const adopt_support = @import("adopt_support.zig");
const aws = @import("aws");
const castor = @import("castor");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const make_network = adopt_support.make_network;
const make_subnet = adopt_support.make_subnet;
const make_vpc = adopt_support.make_vpc;
const name_tags = adopt_support.name_tags;
const Run = adopt_support.Run;
const testing = std.testing;

test "a network becomes code" {
    const self = try Run.start();
    defer self.end();
    _ = try make_network(self.client.sessions[0]);
    try self.adopt(.{ .account_id = "111122223333", .account_name = "production" });
    try testing.expectEqualStrings(
        \\account = aws.account(name = "production", id = "111122223333")
        \\us_east_1 = aws.region(account = account, name = "us-east-1")
        \\
        \\web_vpc = aws.vpc(
        \\    name       = "web",
        \\    region     = us_east_1,
        \\    cidr_block = "10.0.0.0/16",
        \\    tags       = {"Name": "web", "team": "web"},
        \\)
        \\
        \\web_a_subnet = aws.subnet(
        \\    name              = "web-a",
        \\    vpc               = web_vpc,
        \\    cidr_block        = "10.0.0.0/24",
        \\    availability_zone = "us-east-1a",
        \\    tags              = {"Name": "web-a", "team": "web"},
        \\)
        \\
        \\web_internet_gateway = aws.internet_gateway(
        \\    name   = "web",
        \\    region = us_east_1,
        \\    tags   = {"Name": "web", "team": "web"},
        \\)
        \\
        \\aws.vpc_gateway_attachment(vpc = web_vpc, internet_gateway = web_internet_gateway)
        \\
        \\public_route_table = aws.route_table(
        \\    name = "public",
        \\    vpc  = web_vpc,
        \\    tags = {"Name": "public", "team": "web"},
        \\)
        \\
        \\aws.route(
        \\    route_table            = public_route_table,
        \\    destination_cidr_block = "0.0.0.0/0",
        \\    internet_gateway       = web_internet_gateway,
        \\)
        \\
        \\aws.subnet_route_table_association(subnet = web_a_subnet, route_table = public_route_table)
        \\
        \\web_security_group = aws.security_group(
        \\    name        = "web",
        \\    vpc         = web_vpc,
        \\    description = "Web servers",
        \\    ingress     = [Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0")],
        \\    egress      = [Egress(cidr_ip = "0.0.0.0/0")],
        \\    tags        = {"Name": "web", "team": "web"},
        \\)
        \\
        \\# These calls give the IDs of the resources. castor needs them until the first castor apply gives each
        \\# resource its tags castor:project and castor:name. After that, you can delete them.
        \\adopt(resource = web_vpc, id = "vpc-00000000000000001")
        \\adopt(resource = web_a_subnet, id = "subnet-00000000000000003")
        \\adopt(resource = web_internet_gateway, id = "igw-00000000000000004")
        \\adopt(resource = public_route_table, id = "rtb-00000000000000005")
        \\adopt(resource = web_security_group, id = "sg-00000000000000006")
        \\
    , self.adopter.source);
}

test "an empty account has no code" {
    const self = try Run.start();
    defer self.end();
    try self.adopt_in_account();
    try testing.expectEqualStrings("", self.adopter.source);
}

test "a resource of castor stays with its file, and a subnet in it looks it up" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const subnet_id = try make_subnet(session, vpc_id);
    try self.adopt_in_account();
    try self.expect_left_out(vpc_id, .managed);
    try testing.expectEqual(null, self.adopter.draft.find(subnet_id).?.left_out);
    try self.expect_source("aws.data.vpc(");
}

test "a default VPC needs its ID" {
    for ([_]bool{ false, true }) |is_named| {
        const self = try Run.start();
        defer self.end();
        const session = self.client.sessions[0];
        const vpc_id = try make_vpc(session, &name_tags("web"));
        session.service.find(vpc_id).?.is_default = true;
        const ids = [_][]const u8{vpc_id};
        try self.adopt(.{ .account_id = "111122223333", .find = .{ .vpc_ids = if (is_named) &ids else &.{} } });
        if (is_named) try self.expect_source("aws.vpc(") else try self.expect_left_out(vpc_id, .default_vpc);
    }
}

test "a VPC with an ID leaves the others" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const other_id = try make_vpc(session, &name_tags("other"));
    const vpc_id = try make_network(session);
    try self.adopt(.{ .account_id = "111122223333", .find = .{ .vpc_ids = &.{vpc_id} } });
    try testing.expectEqual(null, self.adopter.draft.find(other_id));
    try self.expect_source("web_a_subnet = ");
}

test "an ID that no region has" {
    const self = try Run.start();
    defer self.end();
    try testing.expectError(error.UnknownId, self.adopt(.{ .account_id = "111122223333", .find = .{ .ids = &.{"vpc-0123456789abcdef0"} } }));
    try testing.expectEqualStrings("vpc-0123456789abcdef0", self.adopter.unknown_id);
}

test "a tag and a region narrow the search" {
    const self = try Run.start();
    defer self.end();
    const ids = .{ try make_vpc(self.client.sessions[0], &name_tags("web")), try make_vpc(self.client.sessions[1], &.{.{ .key = "team", .value = "api" }}) };
    // Both services give the first VPC the same ID.
    try testing.expectEqualStrings(ids[0], ids[1]);
    try self.adopt(.{ .account_id = "111122223333", .find = .{ .regions = &.{"eu-west-1"} } });
    try testing.expectEqual(1, self.adopter.draft.resources.items.len);
    try self.expect_source("\"team\": \"api\"");
}

test "two regions in one file" {
    const self = try Run.start();
    defer self.end();
    _ = try make_vpc(self.client.sessions[0], &name_tags("web"));
    const ireland = self.client.sessions[1];
    _ = try support.make_gateway(ireland, &name_tags("other"));
    _ = try make_vpc(ireland, &name_tags("web"));
    try self.adopt_in_account();
    try self.expect_source("eu_west_1 = aws.region(");
    try self.expect_source("us_east_1 = aws.region(");
    try testing.expectEqual(3, self.adopter.draft.order.items.len);
}

test "a region that refuses is not searched, but the others are" {
    const self = try Run.start();
    defer self.end();
    _ = try make_vpc(self.client.sessions[0], &name_tags("web"));
    self.client.sessions[1].service.refusal = "UnauthorizedOperation";
    try self.adopt_in_account();
    try testing.expectEqualStrings("AWS answered with UnauthorizedOperation", self.adopter.draft.regions.items[0].refusal.?);
    try testing.expectEqual(1, self.adopter.draft.order.items.len);
}

test "castor searches only the partition of the account, and the regions that it knows" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    session.service.enabled_regions = &.{ "us-gov-west-1", "us-east-1", "xx-new-1" };
    _ = try make_vpc(session, &name_tags("web"));
    try self.adopt_in_account();
    const regions = self.adopter.draft.regions.items;
    try testing.expectEqual(null, regions[0].refusal);
    try testing.expectEqualStrings("it is in another partition of AWS than the account", regions[1].refusal.?);
    try testing.expectEqualStrings("castor does not know this region", regions[2].refusal.?);
}

test "castor takes the account of the credentials, also for a resource without an owner" {
    const self = try Run.start();
    defer self.end();
    _ = try self.client.sessions[0].call(ec2.AllocateAddress{ .tag_specifications = &.{.{ .resource_type = .@"elastic-ip", .tags = &name_tags("web") }} });
    try self.adopt_in_account();
    try self.expect_source("aws.account(name = \"111122223333\", id = \"111122223333\")");
    try testing.expectEqualStrings("111122223333", self.client.account_id);
}

test "a resource of another account is not in the code" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const shared_id = try make_vpc(session, &name_tags("shared"));
    const own_id = try make_vpc(session, &name_tags("own"));
    session.service.find(shared_id).?.owner_id = "111122223333";
    session.service.find(own_id).?.owner_id = "444455556666";
    try self.adopt(.{ .account_id = "444455556666" });
    try self.expect_left_out(shared_id, .other_account);
    try self.expect_source("own_vpc = ");
}

test "a region that refuses the credentials is not searched, unless the person names it" {
    for ([_][]const []const u8{ &.{}, &.{ "us-east-1", "eu-west-1" } }) |regions| {
        const self = try Run.start();
        defer self.end();
        _ = try make_vpc(self.client.sessions[0], &name_tags("web"));
        self.client.refused_region = "eu-west-1";
        const options: castor.adopt.Options = .{ .account_id = "111122223333", .find = .{ .regions = regions } };
        if (regions.len > 0) {
            try testing.expectError(error.ConnectionFailed, self.adopt(options));
            continue;
        }
        try self.adopt(options);
        try self.expect_source("web_vpc = ");
        try testing.expectEqualStrings("AWS answered with InvalidClientTokenId: wrong", self.adopter.draft.regions.items[0].refusal.?);
    }
}

test "a connection that fails for the whole account stops the search" {
    const self = try Run.start();
    defer self.end();
    self.client.refused_region = "eu-west-1";
    self.client.region_answer = null;
    try testing.expectError(error.ConnectionFailed, self.adopt_in_account());
}

test "a setting without an argument is a comment" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    session.service.find(vpc_id).?.enable_network_address_usage_metrics = true;
    try self.adopt_in_account();
    try self.expect_source("# castor has no argument for enableNetworkAddressUsageMetrics, which is \"true\".");
}

test "the DHCP options that AWS gives each region are no setting" {
    for ([_]?[]const u8{ "ec2.internal", "example.com", null }, [_]bool{ false, true, true }) |domain, is_setting| {
        const self = try Run.start();
        defer self.end();
        const session = self.client.sessions[0];
        const vpc_id = try make_vpc(session, &name_tags("web"));
        // The value `default` says that the VPC has no options.
        session.service.find(vpc_id).?.dhcp_options_id = if (domain) |name| try adopt_support.make_dhcp_options(session, name) else "default";
        try self.adopt_in_account();
        try testing.expectEqual(is_setting, std.mem.find(u8, self.adopter.source, "dhcpOptionsId") != null);
    }
}

test "what CloudFormation made stays with it" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    try testing.expect(session.service.find(vpc_id).?.set_tag("aws:cloudformation:stack-name", "network"));
    try self.adopt_in_account();
    try self.expect_left_out(vpc_id, .other_owner);
}

test "security groups that name each other stay out" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    const ids = .{ try support.make_group(session, vpc_id, "a", "a", &name_tags("a")), try support.make_group(session, vpc_id, "b", "b", &name_tags("b")) };
    inline for (.{ .{ ids[0], ids[1] }, .{ ids[1], ids[0] } }) |pair| {
        _ = try session.call(ec2.AuthorizeSecurityGroupIngress{ .group_id = pair[0], .ip_permissions = &.{.{ .ip_protocol = "tcp", .from_port = 1, .to_port = 1, .peers = .{ .user_id_group_pairs = &.{.{ .group_id = pair[1] }} } }} });
    }
    try self.adopt_in_account();
    try self.expect_left_out(ids[0], .cycle);
    try self.expect_left_out(ids[1], .cycle);
}

test "the report as text and as JSON Lines" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    _ = try make_network(session);
    const default_id = try make_vpc(session, &name_tags("default"));
    session.service.find(default_id).?.is_default = true;
    try self.adopt_in_account();
    const report: castor.AdoptionReport = .{ .adopter = &self.adopter, .search = .ids };
    var buffer: [8192]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write(&writer);
    try testing.expectEqualStrings(
        \\In the code, from us-east-1:
        \\      1 aws.vpc
        \\      1 aws.subnet
        \\      1 aws.internet_gateway
        \\      1 aws.vpc_gateway_attachment
        \\      1 aws.route_table
        \\      1 aws.route
        \\      1 aws.subnet_route_table_association
        \\      1 aws.security_group
        \\
        \\Left out, because they are a default VPC, or subnets that AWS made in one. To adopt them, give the ID of the VPC with --vpc:
        \\    aws.vpc "default" vpc-00000000000000007 in us-east-1
        \\
        \\8 resources in the code, 1 left out, 0 settings without an argument
        \\The code names no project. The file needs a line such as project(name = "shop"), or give --project to this command
        \\Save the code in a file, such as web.star, and then run castor apply --dry-run web.star
        \\
    , writer.buffered());
    writer = .fixed(&buffer);
    try report.write_json(&writer);
    var lines = std.mem.tokenizeScalar(u8, writer.buffered(), '\n');
    var has_code = false;
    while (lines.next()) |line| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, line, .{});
        defer parsed.deinit();
        if (!std.mem.eql(u8, parsed.value.object.get("type").?.string, "code")) continue;
        try testing.expectEqualStrings(self.adopter.source, parsed.value.object.get("text").?.string);
        has_code = true;
    }
    try testing.expect(has_code);
}
