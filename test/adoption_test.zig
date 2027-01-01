//! `adopt` in a file: its mistakes, and how a comparison finds the resource before it has a tag.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const mistakes = @import("mistake_support.zig");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const expect_text = support.expect_text;
const lasting = support.lasting;
const Test = support.Test;
const testing = std.testing;

/// The first ID that the fake EC2 gives a VPC.
const first_vpc_id = "vpc-00000000000000001";
const source = support.vpc_source ++ "adopt(resource = web, id = \"" ++ first_vpc_id ++ "\")\n";
const other_tags = [_]ec2.Tag{.{ .key = "team", .value = "api" }};

fn make_untagged_vpc(self: *Test, tags: []const ec2.Tag) ![]const u8 {
    const session = self.client.virginia;
    const output = try session.call(ec2.CreateVpc{ .cidr_block = "10.0.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = tags }} });
    return lasting(session, output.vpc.vpc_id);
}

const declared_tags = [_]ec2.Tag{ .{ .key = "stage", .value = "live" }, .{ .key = "team", .value = "web" } };

test "mistakes in a call of adopt" {
    try mistakes.expect_failures(&.{
        .{ "adopt(resource = vpc, id = 'subnet-0123456789abcdef0')", "adopt: for parameter id: \"subnet-0123456789abcdef0\" is not an ID such as vpc-0123456789abcdef0" },
        .{ "adopt(resource = vpc, id = 'vpc-0123')", "adopt: for parameter id: \"vpc-0123\" is not an ID such as vpc-0123456789abcdef0" },
        .{ "adopt(resource = gateway, id = '')", "adopt: for parameter id: \"\" is not an ID such as igw-0123456789abcdef0" },
        .{ "adopt(resource = vpc, id = 'vpc-0123456789abcdef0')\nadopt(resource = vpc, id = 'vpc-0123456789abcdef1')", "adopt: for parameter resource: a.star:22:6 adopts it already" },
        .{ "adopt(resource = vpc, id = 'vpc-0123456789abcdef0')\nadopt(resource = other_vpc, id = 'vpc-0123456789abcdef0')", "adopt: for parameter id: a.star:22:6 gives vpc-0123456789abcdef0 to another resource already" },
        .{ "adopt(resource = aws.data.vpc(region = virginia, id = 'vpc-0123456789abcdef0'), id = 'vpc-0123456789abcdef0')", "adopt: for parameter resource: castor only reads the result of a data source, and adopt needs a resource that the files declare" },
    });
}

test "a file can adopt each type that has tags" {
    try mistakes.expect_success(
        \\adopt(resource = subnet, id = "subnet-0123456789abcdef0")
        \\adopt(resource = gateway, id = "igw-0123456789abcdef0")
        \\adopt(resource = routes, id = "rtb-01234567")
        \\adopt(resource = group, id = "sg-0123456789abcdef0")
        \\address = aws.eip(name = "a", region = virginia)
        \\adopt(resource = address, id = "eipalloc-0123456789abcdef0")
        \\adopt(resource = aws.nat_gateway(name = "a", subnet = subnet, eip = address), id = "nat-0123456789abcdef0")
        \\adopt(resource = aws.egress_only_internet_gateway(name = "a", vpc = vpc), id = "eigw-0123456789abcdef0")
    );
}

test "an adopted resource differs only in the tag of castor" {
    const self = try Test.start(source);
    defer self.end();
    try testing.expectEqualStrings(first_vpc_id, try make_untagged_vpc(self, &declared_tags));
    try self.compare();
    const found = self.states()[0].found;
    try testing.expectEqualStrings(first_vpc_id, found.id.?);
    try testing.expectEqual(1, found.differences.len);
    try testing.expectEqualStrings("castor:name", found.differences[0].field);
    try testing.expectEqual(.none, std.meta.activeTag(found.differences[0].actual));
    try testing.expectEqual(.in_place, found.differences[0].change);
    try support.expect_shown(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws.vpc web  vpc-00000000000000001  a.star:3
        \\     castor:name  None → "web"
        \\
        \\~ 1 to change
        \\
    );
}

test "the call does nothing when the resource has the tag" {
    const self = try Test.start(source);
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try self.compare();
    try testing.expectEqual(0, self.differences(0).len);
}

test "other fields of an adopted resource differ too" {
    const self = try Test.start(source);
    defer self.end();
    _ = try make_untagged_vpc(self, &other_tags);
    try self.compare();
    try testing.expectEqual(2, self.differences(0).len);
    try testing.expectEqualStrings("tags", self.differences(0)[1].field);
}

test "a subnet finds the VPC that a file adopts" {
    const self = try Test.start(source ++
        \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\gateway = aws.egress_only_internet_gateway(name = "web", vpc = web)
        \\adopt(resource = gateway, id = "eigw-00000000000000003")
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try make_untagged_vpc(self, &declared_tags);
    _ = try support.make_subnet(session, vpc_id);
    const gateway = session.service.add(.@"egress-only-internet-gateway").?;
    var buffer: [128]u8 = undefined;
    gateway.xml = .from(try std.fmt.bufPrint(&buffer, "<attachmentSet><item><state>attached</state><vpcId>{s}</vpcId></item></attachmentSet>", .{vpc_id}));
    try self.compare();
    try testing.expectEqual(0, self.differences(1).len);
    // EC2 has no filter for the ID of such a gateway.
    try testing.expectEqual(1, self.differences(2).len);
}

fn expect_refusal(self: *Test, expected: []const u8) !void {
    try testing.expectError(error.AdoptionRefused, self.compare());
    var buffer: [512]u8 = undefined;
    var output: std.Io.Writer = .fixed(&buffer);
    try castor.show_refused_adoption(&self.configuration, self.comparison.refused_adoption.?, &output);
    try testing.expectEqualStrings(expected, output.buffered());
}

test "an ID that AWS does not have" {
    const self = try Test.start(source);
    defer self.end();
    try expect_refusal(self, "a.star:4:6 adopts vpc-00000000000000001 as aws.vpc \"web\", but the region has no such resource with this ID");
}

test "a resource that AWS deletes cannot be adopted" {
    const self = try Test.start(source);
    defer self.end();
    self.client.virginia.service.find(try make_untagged_vpc(self, &other_tags)).?.state = "deleting";
    try expect_refusal(self, "a.star:4:6 adopts vpc-00000000000000001 as aws.vpc \"web\", but the region has no such resource with this ID");
}

test "a resource with another name of castor" {
    const self = try Test.start(source);
    defer self.end();
    _ = try make_untagged_vpc(self, &support.named("api"));
    try expect_refusal(self, "a.star:4:6 adopts vpc-00000000000000001 as aws.vpc \"web\", but its tag castor:name is \"api\". Another configuration can manage it");
}

test "another resource with the name" {
    const self = try Test.start(source);
    defer self.end();
    _ = try make_untagged_vpc(self, &other_tags);
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try expect_refusal(self, "a.star:4:6 adopts vpc-00000000000000001 as aws.vpc \"web\", but vpc-00000000000000002 has the tag castor:name with this name already");
}

test "show writes the ID of an adopted resource" {
    const self = try Test.start(source);
    defer self.end();
    var buffer: [2048]u8 = undefined;
    var output: std.Io.Writer = .fixed(&buffer);
    try castor.show(&self.configuration, .{ .writer = &output, .mode = .no_color });
    try testing.expect(std.mem.find(u8, output.buffered(), "\"" ++ first_vpc_id ++ "\"\n") != null);
    output.end = 0;
    const json: castor.JsonShow = .{ .writer = &output, .folder_path = "." };
    try json.show_all(&self.configuration);
    try testing.expect(std.mem.find(u8, output.buffered(), "\"adopt\":\"" ++ first_vpc_id ++ "\"}\n") != null);
}
