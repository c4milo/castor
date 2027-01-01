//! What `castor adopt` does with the resources that the found ones refer to, and that the filter does not let through.
const std = @import("std");
const adopt_support = @import("adopt_support.zig");
const aws = @import("aws");
const castor = @import("castor");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const make_subnet = adopt_support.make_subnet;
const make_vpc = adopt_support.make_vpc;
const name_tags = adopt_support.name_tags;
const Run = adopt_support.Run;
const testing = std.testing;

fn adopt_ids(self: *Run, ids: []const []const u8) !void {
    try self.adopt(.{ .account_id = "111122223333", .find = .{ .regions = &.{"us-east-1"}, .ids = ids } });
}

test "the code of a subnet looks up its VPC" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const subnet_id = try make_subnet(session, try make_vpc(session, &name_tags("web")));
    try adopt_ids(self, &.{subnet_id});
    try testing.expectEqualStrings(
        \\account = aws.account(name = "111122223333", id = "111122223333")
        \\us_east_1 = aws.region(account = account, name = "us-east-1")
        \\
        \\vpc_00000000000000001 = aws.data.vpc(region = us_east_1, id = "vpc-00000000000000001")
        \\
        \\web_a_subnet = aws.subnet(
        \\    name              = "web-a",
        \\    vpc               = vpc_00000000000000001,
        \\    cidr_block        = "10.0.0.0/24",
        \\    availability_zone = "us-east-1a",
        \\    tags              = {"Name": "web-a", "team": "web"},
        \\)
        \\
        \\# These calls give the IDs of the resources. castor needs them until the first castor apply gives each
        \\# resource its tags castor:project and castor:name. After that, you can delete them.
        \\adopt(resource = web_a_subnet, id = "subnet-00000000000000003")
        \\
    , self.adopter.source);
    try testing.expectEqual(1, self.adopter.draft.resources.items.len);
}

test "a group looks up the group of a rule, and the VPC of both" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    const client_id = try support.make_group(session, vpc_id, "client", "Clients", &name_tags("client"));
    const server_id = try support.make_group(session, vpc_id, "server", "Servers", &name_tags("server"));
    _ = try session.call(ec2.AuthorizeSecurityGroupIngress{ .group_id = server_id, .ip_permissions = &.{.{ .ip_protocol = "tcp", .from_port = 443, .to_port = 443, .peers = .{ .user_id_group_pairs = &.{.{ .group_id = client_id }} } }} });
    try adopt_ids(self, &.{server_id});
    try testing.expectEqual(2, self.adopter.draft.lookups.items.len);
    try self.expect_source("aws.data.security_group(");
    try self.expect_source("source_security_group = sg_");
}

test "a VPC that the code adopts is the VPC of a subnet that it looks up" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    const subnet_id = try make_subnet(session, vpc_id);
    const gateway_id = try support.make_gateway(session, &name_tags("web"));
    try session.call(ec2.AttachInternetGateway{ .vpc_id = vpc_id, .internet_gateway_id = gateway_id });
    const address = try session.call(ec2.AllocateAddress{ .tag_specifications = &.{.{ .resource_type = .@"elastic-ip", .tags = &name_tags("nat") }} });
    const address_id = support.lasting(session, address.allocation_id);
    const nat = try session.call(ec2.CreateNatGateway{ .subnet_id = subnet_id, .allocation_id = address_id, .client_token = "nat", .tag_specifications = &.{.{ .resource_type = .natgateway, .tags = &name_tags("nat") }} });
    const nat_id = support.lasting(session, nat.nat_gateway.nat_gateway_id);
    const table = try session.call(ec2.CreateRouteTable{ .vpc_id = vpc_id, .client_token = "table", .tag_specifications = &.{.{ .resource_type = .@"route-table", .tags = &name_tags("private") }} });
    const table_id = support.lasting(session, table.route_table.route_table_id);
    _ = try session.call(ec2.CreateRoute{ .route_table_id = table_id, .destination_cidr_block = "0.0.0.0/0", .target = .{ .nat_gateway_id = nat_id } });
    try adopt_ids(self, &.{ vpc_id, gateway_id, address_id, nat_id, table_id });
    try self.expect_source("aws.data.subnet(");
    try self.expect_source("nat_gateway            = nat_nat_gateway");
}

test "castor attaches nothing to a VPC that it looks up" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    const gateway_id = try support.make_gateway(session, &name_tags("web"));
    try session.call(ec2.AttachInternetGateway{ .vpc_id = vpc_id, .internet_gateway_id = gateway_id });
    try adopt_ids(self, &.{gateway_id});
    try self.expect_source("aws.internet_gateway(");
    try testing.expectEqual(null, std.mem.find(u8, self.adopter.source, "aws.vpc_gateway_attachment"));
    const attachment = self.adopter.draft.resources.items[1];
    try testing.expectEqual(.needs, attachment.left_out.?.reason);
    try testing.expectEqualStrings(vpc_id, attachment.left_out.?.detail);
}

test "a subnet in a VPC of CloudFormation looks it up" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const vpc_id = try make_vpc(session, &name_tags("web"));
    try testing.expect(session.service.find(vpc_id).?.set_tag("aws:cloudformation:stack-name", "network"));
    _ = try make_subnet(session, vpc_id);
    try self.adopt_in_account();
    try self.expect_left_out(vpc_id, .other_owner);
    try self.expect_source("aws.data.vpc(");
}

test "the subnets that AWS made in a default VPC stay with it" {
    for ([_]bool{ false, true }) |is_named| {
        const self = try Run.start();
        defer self.end();
        const session = self.client.sessions[0];
        const vpc_id = try make_vpc(session, &name_tags("web"));
        const subnet_id = try make_subnet(session, vpc_id);
        for ([_][]const u8{ vpc_id, subnet_id }) |id| session.service.find(id).?.is_default = true;
        const ids = [_][]const u8{vpc_id};
        try self.adopt(.{ .account_id = "111122223333", .find = .{ .vpc_ids = if (is_named) &ids else &.{} } });
        if (is_named) try self.expect_source("aws.subnet(") else try self.expect_left_out(subnet_id, .default_vpc);
        try testing.expectEqual(0, self.adopter.draft.lookups.items.len);
    }
}

test "a VPC with the tag of castor and the name of an adopted one" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const managed_id = try make_vpc(session, &name_tags("other"));
    try testing.expect(session.service.find(managed_id).?.set_tag("castor:project", "shop"));
    try testing.expect(session.service.find(managed_id).?.set_tag("castor:name", "web"));
    const subnet_id = try make_subnet(session, managed_id);
    const vpc_id = try make_vpc(session, &name_tags("web"));
    const ids = [_][]const u8{ vpc_id, subnet_id };
    try self.adopt(.{ .account_id = "111122223333", .project = "shop", .find = .{ .regions = &.{"us-east-1"}, .ids = &ids } });
    try self.expect_left_out(vpc_id, .same_name);
    try testing.expectEqualStrings(managed_id, self.adopter.draft.find(vpc_id).?.left_out.?.detail);
    try self.expect_source("project(name = \"shop\")\n");
    try self.expect_source("aws.subnet(");
}

test "another project can have the name of an adopted VPC" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const managed_id = try make_vpc(session, &name_tags("other"));
    try testing.expect(session.service.find(managed_id).?.set_tag("castor:project", "blog"));
    try testing.expect(session.service.find(managed_id).?.set_tag("castor:name", "web"));
    const vpc_id = try make_vpc(session, &name_tags("web"));
    try self.adopt(.{ .account_id = "111122223333", .project = "shop", .find = .{ .regions = &.{"us-east-1"}, .ids = &.{ managed_id, vpc_id } } });
    try testing.expectEqual(null, self.adopter.draft.find(vpc_id).?.left_out);
    try self.expect_left_out(managed_id, .managed);
    const report: castor.AdoptionReport = .{ .adopter = &self.adopter, .search = .ids };
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write(&writer);
    try testing.expect(std.mem.find(u8, writer.buffered(), ": castor:project is \"blog\", and its name there is \"web\"\n") != null);
    try testing.expect(std.mem.find(u8, writer.buffered(), "names no project") == null);
    writer = .fixed(&buffer);
    try report.write_json(&writer);
    try testing.expect(std.mem.find(u8, writer.buffered(), "\"project\":\"blog\"") != null);
}

/// Hides the VPCs from the lookups, or refuses them.
const Hiding = struct {
    client: *adopt_support.Client,
    is_refused: bool,
    service_error: @FieldType(adopt_support.Client, "service_error") = .{ .code = "" },

    pub fn call(hiding: *Hiding, account: anytype, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
        if (@TypeOf(operation) == ec2.DescribeVpcs) {
            hiding.service_error.code = "UnauthorizedOperation";
            return if (hiding.is_refused) error.ServiceError else .{ .vpcs = &.{} };
        }
        return hiding.client.call(account, region, operation, answer);
    }

    pub fn find_unknown(hiding: *Hiding, list: []const u8, known: []const aws.unknown_elements.KnownElement, context: anytype) !void {
        return hiding.client.find_unknown(list, known, context);
    }
};

test "a VPC that castor cannot look up" {
    for ([_]bool{ false, true }) |is_refused| {
        const self = try Run.start();
        defer self.end();
        const session = self.client.sessions[0];
        const vpc_id = try make_vpc(session, &name_tags("web"));
        const subnet_id = try make_subnet(session, vpc_id);
        var client: Hiding = .{ .client = &self.client, .is_refused = is_refused };
        const options: castor.adopt.Options = .{ .account_id = "111122223333", .find = .{ .regions = &.{"us-east-1"}, .ids = &.{subnet_id} } };
        if (is_refused) {
            try testing.expectError(error.MissingPermission, self.adopter.run(&client, options));
            try testing.expectEqualStrings("ec2:DescribeVpcs", self.adopter.missing_permission);
        } else {
            try self.adopter.run(&client, options);
            try self.expect_left_out(subnet_id, .needs);
            try testing.expectEqualStrings(vpc_id, self.adopter.draft.find(subnet_id).?.left_out.?.detail);
        }
        try testing.expectEqualStrings("", self.adopter.source);
    }
}

test "the report names what castor looks up" {
    const self = try Run.start();
    defer self.end();
    const session = self.client.sessions[0];
    const subnet_id = try make_subnet(session, try make_vpc(session, &name_tags("web")));
    try adopt_ids(self, &.{subnet_id});
    const report: castor.AdoptionReport = .{ .adopter = &self.adopter, .search = .ids };
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write(&writer);
    try testing.expectEqualStrings(
        \\In the code, from us-east-1:
        \\      1 aws.subnet
        \\
        \\In the code as data sources, because the resources refer to them. castor does not change them:
        \\    aws.data.vpc vpc-00000000000000001 in us-east-1
        \\
        \\1 resource in the code, 0 left out, 0 settings without an argument
        \\The code names no project. The file needs a line such as project(name = "shop"), or give --project to this command
        \\Save the code in a file, such as web.star, and then run castor apply --dry-run web.star
        \\
    , writer.buffered());
    writer = .fixed(&buffer);
    try report.write_json(&writer);
    try testing.expect(std.mem.find(u8, writer.buffered(), "{\"type\":\"looked_up\",\"function\":\"aws.data.vpc\",\"region\":\"us-east-1\",\"id\":\"vpc-00000000000000001\",\"variable\":\"vpc_00000000000000001\"}\n") != null);
}
