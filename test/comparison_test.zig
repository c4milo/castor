//! Compares declared networks with those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");

const Difference = castor.comparison.Difference;
const State = castor.comparison.State;
const ec2 = aws.ec2;
const testing = std.testing;

const vpc_source =
    \\production = aws_account(name = "production", id = "111122223333")
    \\region = aws_region(account = production, name = "us-east-1")
    \\web = aws_vpc(name = "web", region = region, cidr_block = "10.0.0.0/16", tags = {"team": "web", "stage": "live"})
    \\
;
const network_source = vpc_source ++
    \\aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\gateway = aws_internet_gateway(name = "web", region = region)
    \\aws_vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
    \\
;

/// Runs a file, and compares what it declares with the services.
const Test = struct {
    configuration: castor.Configuration,
    comparison: castor.Comparison,
    client: Client,

    /// Has the fake EC2 of each region.
    const Client = struct {
        virginia: *fake.Session,
        ireland: *fake.Session,

        pub fn call(client: *Client, account: anytype, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
            try testing.expectEqualStrings("111122223333", account.id);
            for ([_]*fake.Session{ client.virginia, client.ireland }) |session| {
                if (std.mem.eql(u8, session.service.region, region)) return session.call_into(operation, answer);
            }
            return error.UnknownRegion;
        }
    };

    fn start(source: []const u8) !*Test {
        const gpa = testing.allocator;
        const self = try gpa.create(Test);
        errdefer gpa.destroy(self);
        try self.configuration.init(gpa, .{});
        errdefer self.configuration.deinit(gpa);
        self.configuration.run("a.star", source) catch {
            std.debug.print("{f}", .{self.configuration.evaluator.failure});
            return error.TestUnexpectedFailure;
        };
        self.comparison = try .init(gpa);
        errdefer self.comparison.deinit(gpa);
        const virginia = try fake.Session.start("us-east-1");
        errdefer virginia.end();
        self.client = .{ .virginia = virginia, .ireland = try .start("eu-west-1") };
        return self;
    }

    fn end(self: *Test) void {
        const gpa = testing.allocator;
        self.client.virginia.end();
        self.client.ireland.end();
        self.comparison.deinit(gpa);
        self.configuration.deinit(gpa);
        gpa.destroy(self);
    }

    fn compare(self: *Test) !void {
        // The results must not point into the answers.
        defer {
            @memset(self.comparison.page_answer, 0xaa);
            @memset(self.comparison.resource_answer, 0xaa);
        }
        try self.comparison.run(&self.configuration.resources, &self.client);
    }

    fn states(self: *const Test) []const State {
        return self.comparison.states.items;
    }

    fn differences(self: *const Test, index: usize) []const Difference {
        return self.states()[index].found.differences;
    }

    /// Makes what `network_source` declares, and returns the ID of the VPC.
    fn make_network(self: *Test) ![]const u8 {
        const session = self.client.virginia;
        const vpc_id = try make_vpc(session, "10.0.0.0/16");
        _ = try session.call(ec2.CreateSubnet{ .vpc_id = vpc_id, .cidr_block = "10.0.0.0/24", .availability_zone = "us-east-1a", .tag_specifications = &.{.{ .resource_type = .subnet, .tags = &named("web-a") }} });
        const gateway_id = try make_gateway(session, &named("web"));
        try session.call(ec2.AttachInternetGateway{ .vpc_id = vpc_id, .internet_gateway_id = gateway_id });
        return vpc_id;
    }
};

fn named(comptime name: []const u8) [2]ec2.Tag {
    return .{ .{ .key = "Name", .value = name }, .{ .key = "castor:name", .value = name } };
}

/// Makes the VPC of `vpc_source`. The tags are in another order than in the file.
fn make_vpc(session: *fake.Session, cidr_block: []const u8) ![]const u8 {
    const tags = [_]ec2.Tag{ .{ .key = "stage", .value = "live" }, .{ .key = "team", .value = "web" } } ++ named("web");
    const output = try session.call(ec2.CreateVpc{ .cidr_block = cidr_block, .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &tags }} });
    return lasting(session, output.vpc.vpc_id);
}

fn make_gateway(session: *fake.Session, tags: []const ec2.Tag) ![]const u8 {
    const output = try session.call(ec2.CreateInternetGateway{ .tag_specifications = &.{.{ .resource_type = .@"internet-gateway", .tags = tags }} });
    return lasting(session, output.internet_gateway.internet_gateway_id);
}

/// The ID in the memory of the service, because the next answer replaces the last one.
fn lasting(session: *fake.Session, id: []const u8) []const u8 {
    return session.service.find(id).?.id.slice();
}

fn expect_text(field: []const u8, text: []const u8, change: castor.comparison.Change, difference: Difference) !void {
    try testing.expectEqualStrings(field, difference.field);
    try testing.expectEqual(change, difference.change);
    switch (difference.actual) {
        .text, .id => |actual| try testing.expectEqualStrings(text, actual),
        else => return error.TestUnexpectedResult,
    }
}

test "an empty account" {
    const self = try Test.start(network_source ++
        \\bucket = aws_s3_bucket(name = "castor-test", region = region)
    );
    defer self.end();
    try self.compare();
    for (self.states()[0..4]) |state| try testing.expectEqual(.missing, std.meta.activeTag(state));
    try testing.expectEqual(.not_compared, std.meta.activeTag(self.states()[4]));
    try testing.expectEqual(0, self.comparison.undeclared.items.len);
}

test "AWS has what the file declares" {
    const self = try Test.start(network_source);
    defer self.end();
    const vpc_id = try self.make_network();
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
    const vpc_id = try self.make_network();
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
    try testing.expectEqual(2, self.differences(0).len);
    try expect_text("name", "by hand", .in_place, self.differences(0)[0]);
    const tags = self.differences(0)[1].actual.tags.entries;
    try testing.expectEqual(2, tags.len);
    try testing.expectEqualStrings("team", tags[1].key);
    try testing.expectEqualStrings("api", tags[1].value);
}

test "a resource without the tag of the console" {
    const self = try Test.start("region = aws_region(account = aws_account(name = \"production\", id = \"111122223333\"), name = \"us-east-1\")\naws_internet_gateway(name = \"web\", region = region)");
    defer self.end();
    _ = try make_gateway(self.client.virginia, &.{.{ .key = "castor:name", .value = "web" }});
    try self.compare();
    try testing.expectEqual(1, self.differences(0).len);
    try expect_text("name", "", .in_place, self.differences(0)[0]);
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
        _ = try self.make_network();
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
        \\ireland = aws_region(account = production, name = "eu-west-1")
        \\aws_vpc(name = "web", region = ireland, cidr_block = "10.0.0.0/16", tags = {"team": "web", "stage": "live"})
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
    try testing.expectEqualStrings("aws_internet_gateway", undeclared.function);
    try testing.expectEqualStrings("old", undeclared.name);
    try testing.expectEqualStrings(gateway_id, undeclared.id);
}

test "the second page" {
    const self = try Test.start(network_source);
    defer self.end();
    const session = self.client.virginia;
    _ = try session.call(ec2.CreateVpc{ .cidr_block = "10.3.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &named("old") }} });
    _ = try self.make_network();
    session.service.page_max = 1;
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
    try testing.expectEqual(1, self.comparison.undeclared.items.len);
    try testing.expectEqualStrings("old", self.comparison.undeclared.items[0].name);
}

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
}
