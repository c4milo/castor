//! What `castor adopt` does with resources that it cannot declare, and with answers that change during the run.
const std = @import("std");
const adopt_support = @import("adopt_support.zig");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const make_vpc = adopt_support.make_vpc;
const name_tags = adopt_support.name_tags;
const Run = adopt_support.Run;
const testing = std.testing;

fn expect_detail(self: *Run, id: []const u8, reason: castor.adopt.Reason, detail: []const u8) !void {
    for (self.adopter.draft.resources.items) |*resource| {
        if (!std.mem.eql(u8, resource.id, id)) continue;
        const left_out = resource.left_out orelse return error.TestUnexpectedResult;
        try testing.expectEqual(reason, left_out.reason);
        return testing.expectEqualStrings(detail, left_out.detail);
    }
    return error.TestUnexpectedResult;
}

fn name_of_castor(session: *fake.Session, id: []const u8, name: []const u8) !void {
    try testing.expect(session.service.find(id).?.set_tag("castor:project", "shop"));
    try testing.expect(session.service.find(id).?.set_tag("castor:name", name));
}

test "each resource that a check refuses stays out, and the others stay in" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    // AWS takes this character in a tag, and castor does not.
    const refused = .{ try make_vpc(session, &.{.{ .key = "a", .value = "(" }}), try make_vpc(session, &.{.{ .key = "b", .value = "(" }}) };
    const vpc_id = try make_vpc(session, &name_tags("web"));
    try self.adopt_in_account();
    inline for (refused) |id| try self.expect_left_out(id, .refused);
    try testing.expectEqual(1, self.adopter.draft.order.items.len);
    try self.expect_source(vpc_id);
}

test "a name that a resource of castor has outside the search" {
    // With two such resources, castor cannot tell which one the name means.
    for ([_]usize{ 1, 2 }) |count| {
        const self = try Run.start();
        defer self.end();
        const session = self.client.sessions[0];
        const vpc_id = try make_vpc(session, &name_tags("web"));
        var others: [2][]const u8 = undefined;
        for (others[0..count]) |*other| {
            other.* = try make_vpc(session, &name_tags("other"));
            try name_of_castor(session, other.*, "web");
        }
        try self.adopt(.{ .account_id = "111122223333", .project = "shop", .find = .{ .ids = &.{vpc_id} } });
        try self.expect_left_out(vpc_id, .same_name);
        const other_id = self.adopter.draft.find(vpc_id).?.left_out.?.detail;
        try testing.expect(std.mem.eql(u8, other_id, others[0]) or std.mem.eql(u8, other_id, others[count - 1]));
        try testing.expectEqualStrings("", self.adopter.source);
    }
}

test "the old resource of a replacement stays out" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    try name_of_castor(session, vpc_id, "replaced:web");
    try self.adopt_in_account();
    try expect_detail(self, vpc_id, .managed, "replaced:web");
}

test "a resource with only the tag castor:source stays out" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    try testing.expect(session.service.find(vpc_id).?.set_tag("castor:source", "0" ** 64 ++ "/" ++ "0" ** 64));
    try self.adopt_in_account();
    try expect_detail(self, vpc_id, .managed, vpc_id);
}

test "a load balancer controller owns its groups" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const group_id = try support.make_group(session, try make_vpc(session, &name_tags("web")), "k8s-web", "web", &.{.{ .key = "elbv2.k8s.aws/cluster", .value = "blue" }});
    try self.adopt_in_account();
    try expect_detail(self, group_id, .other_owner, "the AWS Load Balancer Controller of the cluster blue");
}

test "a tag of AWS that castor does not know is a comment" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    try testing.expect(session.service.find(vpc_id).?.set_tag("aws:new-service:id", "1"));
    try self.adopt_in_account();
    try self.expect_source("# castor has no argument for tag aws:new-service:id, which is \"1\".");
}

test "a default VPC with its ID has a comment" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    session.service.find(vpc_id).?.is_default = true;
    try self.adopt(.{ .account_id = "111122223333", .find = .{ .ids = &.{vpc_id} } });
    try self.expect_source("# castor has no argument for isDefault, which is \"true\".");
}

fn vpc_block(comptime block: []const u8, comptime pool: []const u8) []const u8 {
    return "<item><associationId>a-1</associationId><ipv6CidrBlock>" ++ block ++ "</ipv6CidrBlock><ipv6CidrBlockState><state>associated</state></ipv6CidrBlockState><ipv6Pool>" ++ pool ++ "</ipv6Pool></item>";
}

fn subnet_block(comptime block: []const u8) []const u8 {
    return "<item><associationId>b-1</associationId><ipv6CidrBlock>" ++ block ++ "</ipv6CidrBlock><ipv6CidrBlockState><state>associated</state></ipv6CidrBlockState></item>";
}

fn adopt_ipv6_subnet(self: *Run, blocks: []const u8, block: []const u8) !struct { vpc: []const u8, subnet: []const u8 } {
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    session.service.find(vpc_id).?.ipv6_associations = .from(blocks);
    const subnet_id = try adopt_support.make_subnet(session, vpc_id);
    session.service.find(subnet_id).?.ipv6_associations = .from(block);
    try self.adopt_in_account();
    return .{ .vpc = vpc_id, .subnet = subnet_id };
}

test "a subnet has its position in the IPv6 block of its VPC" {
    const self = try Run.start();
    defer self.end();
    _ = try adopt_ipv6_subnet(self, vpc_block("2600:1f16:1:200::/56", "Amazon"), subnet_block("2600:1f16:1:203::/64"));
    try self.expect_source("ipv6_cidr_block_index = 3");
}

test "a subnet in a second IPv6 block of its VPC stays out" {
    inline for (.{ "pool-1", "Amazon" }, .{ "Its block is from the pool pool-1, and castor has only blocks that AWS chooses", "The VPC has another IPv6 block from AWS, and castor gives a VPC only one" }) |pool, detail| {
        const self = try Run.start();
        defer self.end();
        const ids = try adopt_ipv6_subnet(self, comptime vpc_block("2600:1f16:1:200::/56", "Amazon") ++ vpc_block("2001:db8:1:200::/56", pool), subnet_block("2001:db8:1:203::/64"));
        try expect_detail(self, try self.adopter.draft.print("{s} 2001:db8:1:200::/56", .{ids.vpc}), .not_supported, detail);
        try expect_detail(self, ids.subnet, .not_supported, "Its IPv6 block 2001:db8:1:203::/64 is not in the IPv6 block that the code gives the VPC");
        try self.expect_source("amazon_provided_ipv6_cidr_block = True");
    }
}

test "a subnet that AWS could not make does not exist" {
    for ([_][]const u8{ "failed", "failed-insufficient-capacity" }) |state| {
        const self = try Run.start();
        defer self.end();
        const session = self.client.sessions[0];
        const subnet_id = try adopt_support.make_subnet(session, try make_vpc(session, &name_tags("web")));
        session.service.find(subnet_id).?.state = state;
        try self.adopt_in_account();
        try testing.expectEqual(null, self.adopter.draft.find(subnet_id));
    }
}

test "the routes that another resource makes stay out" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    const table_id = try support.make_route_table(session, vpc_id);
    const table = session.service.find(table_id).?;
    table.tags_len = 0;
    const place = support.place_of(session, table_id);
    const routes = &session.service.routes;
    try testing.expect(routes.add_route(.{ .table = place, .destination = .from("10.1.0.0/16"), .target = .{ .network_interface = .from("eni-1") }, .origin = "Advertisement" }));
    try testing.expect(routes.add_route(.{ .table = place, .destination = .from("pl-63a5400a"), .destination_element = "destinationPrefixListId", .target = .{ .gateway = .from("vpce-1") } }));
    try testing.expect(routes.add_route(.{ .table = place, .destination = .from("10.2.0.0/16"), .target = .{ .gateway = .from("vgw-1") }, .origin = "EnableVgwRoutePropagation" }));
    try self.adopt_in_account();
    try expect_detail(self, try self.adopter.draft.print("{s} 10.1.0.0/16", .{table_id}), .other_owner, "a route server of the VPC");
    try expect_detail(self, try self.adopter.draft.print("{s} pl-63a5400a", .{table_id}), .other_owner, "the VPC endpoint vpce-1");
    // `propagatingVgwSet` has the source of the third route, so that one is not in the draft.
    try testing.expectEqual(4, self.adopter.draft.resources.items.len);
}

/// Changes a VPC after castor has read it.
const Changing = struct {
    client: *adopt_support.Client,
    vpc: *fake.Resource,
    is_gone: bool,

    service_error: @FieldType(adopt_support.Client, "service_error") = .{ .code = "" },

    pub fn call(changing: *Changing, account: anytype, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
        // Only the comparison of the new file asks for one VPC by its ID.
        if (@TypeOf(operation) == ec2.DescribeVpcs and operation.filters.len > 0) {
            if (changing.is_gone) changing.vpc.state = "deleted" else changing.vpc.cidr_block = .from("10.9.0.0/16");
        }
        return changing.client.call(account, region, operation, answer);
    }

    pub fn find_unknown(changing: *Changing, list: []const u8, known: []const aws.unknown_elements.KnownElement, context: anytype) !void {
        return changing.client.find_unknown(list, known, context);
    }
};

test "a resource that changes during the run stops it" {
    for ([_]bool{ false, true }) |is_gone| {
        const self = try Run.start();
        defer self.end();
        const session = self.client.sessions[0];
        const vpc_id = try make_vpc(session, &name_tags("web"));
        var client: Changing = .{ .client = &self.client, .vpc = session.service.find(vpc_id).?, .is_gone = is_gone };
        try testing.expectError(error.ChangedAtProvider, self.adopter.run(&client, .{ .account_id = "111122223333" }));
        const mismatch = self.adopter.mismatch.?;
        try testing.expectEqualStrings(vpc_id, mismatch.resource.id);
        if (is_gone) try testing.expectEqual(null, mismatch.field) else try testing.expectEqualStrings("cidr_block", mismatch.field.?);
        try testing.expectEqualStrings("", self.adopter.source);
    }
}

fn expect_report(self: *Run, expected: []const u8) !void {
    const report: castor.AdoptionReport = .{ .adopter = &self.adopter, .search = .ids };
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write(&writer);
    errdefer std.debug.print("{s}\n", .{writer.buffered()});
    try testing.expect(std.mem.endsWith(u8, writer.buffered(), expected));
}

test "what the person can do next" {
    const self = try Run.start();
    defer self.end();
    try self.adopt_in_account();
    try expect_report(self,
        \\0 resources in the code, 0 left out, 0 settings without an argument
        \\castor found no resource for this filter. Check the filter, the credentials and AWS_ENDPOINT_URL
        \\
    );
}

test "many resources with one reason take one line" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    for ([_][]const u8{ "a", "b" }) |name| try name_of_castor(session, try make_vpc(session, &name_tags("other")), name);
    try self.adopt_in_account();
    try expect_report(self,
        \\Left out, because they have a tag of castor, so castor manages them already:
        \\    2 aws.vpc in us-east-1
        \\
        \\To list each resource, run the same command with --json
        \\
        \\0 resources in the code, 2 left out, 0 settings without an argument
        \\castor can adopt none of these resources. The reasons are above
        \\
    );
}

test "the report says what a search of a VPC leaves out" {
    const self = try Run.start();
    defer self.end();
    const vpc_id = try make_vpc(self.client.sessions[0], &name_tags("web"));
    self.client.sessions[1].service.refusal = "UnauthorizedOperation";
    try self.adopt(.{ .account_id = "111122223333", .find = .{ .vpc_ids = &.{vpc_id} } });
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const report: castor.AdoptionReport = .{ .adopter = &self.adopter, .search = .vpcs };
    try report.write(&writer);
    for ([_][]const u8{
        "Not searched:\n    eu-west-1: AWS answered with UnauthorizedOperation\n\n",
        "Not searched: the elastic IPs that no NAT gateway of these VPCs has, because AWS does not say which VPC an elastic IP belongs to\n",
    }) |text| try testing.expect(std.mem.find(u8, writer.buffered(), text) != null);
}
