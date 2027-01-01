//! What the tests of `castor adopt` share: a run with the fake EC2 of two regions, and the resources to find.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const lasting = support.lasting;
const testing = std.testing;

pub const Client = struct {
    sessions: [2]*fake.Session,
    service_error: struct { code: []const u8 } = .{ .code = "" },
    last: *fake.Session = undefined,
    /// The account of the last request.
    account_id: []const u8 = "",
    /// The region that does not accept the credentials.
    refused_region: []const u8 = "",
    /// Null when the failure is for the whole account.
    region_answer: ?[]const u8 = "InvalidClientTokenId: wrong",

    pub fn call(client: *Client, account: castor.AwsAccount, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
        client.account_id = account.id;
        if (std.mem.eql(u8, region, client.refused_region)) return error.ConnectionFailed;
        for (client.sessions) |session| {
            if (!std.mem.eql(u8, session.service.region, region)) continue;
            client.last = session;
            client.service_error.code = session.service.refusal orelse "";
            return session.call_into(operation, answer);
        }
        return error.UnknownRegion;
    }

    pub fn region_refusal(client: *const Client) ?[]const u8 {
        return client.region_answer;
    }

    pub fn find_unknown(client: *Client, list: []const u8, known: []const aws.unknown_elements.KnownElement, context: anytype) !void {
        return aws.unknown_elements.find(client.last.last_body, list, known, .detect(), context);
    }
};

/// One run, with an account to fill first.
pub const Run = struct {
    adopter: castor.adopt.Adopter,
    client: Client,

    pub fn start() !*Run {
        const self = try testing.allocator.create(Run);
        errdefer testing.allocator.destroy(self);
        try self.adopter.init(testing.allocator);
        errdefer self.adopter.deinit(testing.allocator);
        const virginia = try fake.Session.start("us-east-1");
        errdefer virginia.end();
        self.client = .{ .sessions = .{ virginia, try .start("eu-west-1") } };
        return self;
    }

    pub fn end(self: *Run) void {
        for (self.client.sessions) |session| session.end();
        self.adopter.deinit(testing.allocator);
        testing.allocator.destroy(self);
    }

    pub fn adopt(self: *Run, options: castor.adopt.Options) !void {
        try self.adopter.run(&self.client, options);
    }

    pub fn adopt_in_account(self: *Run) !void {
        try self.adopt(.{ .account_id = "111122223333" });
    }

    pub fn expect_left_out(self: *Run, id: []const u8, reason: castor.adopt.Reason) !void {
        const resource = self.adopter.draft.find(id) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(reason, (resource.left_out orelse return error.TestUnexpectedResult).reason);
    }

    pub fn expect_source(self: *Run, text: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{self.adopter.source});
        try testing.expect(std.mem.find(u8, self.adopter.source, text) != null);
    }
};

pub fn name_tags(comptime name: []const u8) [2]ec2.Tag {
    return .{ .{ .key = "Name", .value = name }, .{ .key = "team", .value = "web" } };
}

/// Makes a VPC with the DHCP options that AWS gives its region.
pub fn make_vpc(session: *fake.Session, tags: []const ec2.Tag) ![]const u8 {
    const output = try session.call(ec2.CreateVpc{ .cidr_block = "10.0.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = tags }} });
    const vpc_id = lasting(session, output.vpc.vpc_id);
    const region = session.service.region;
    var buffer: [64]u8 = undefined;
    const domain = if (std.mem.eql(u8, region, "us-east-1")) "ec2.internal" else try std.fmt.bufPrint(&buffer, "{s}.compute.internal", .{region});
    session.service.find(vpc_id).?.dhcp_options_id = try make_dhcp_options(session, domain);
    return vpc_id;
}

pub fn make_subnet(session: *fake.Session, vpc_id: []const u8) ![]const u8 {
    const output = try session.call(ec2.CreateSubnet{ .vpc_id = vpc_id, .cidr_block = "10.0.0.0/24", .availability_zone = "us-east-1a", .tag_specifications = &.{.{ .resource_type = .subnet, .tags = &name_tags("web-a") }} });
    return lasting(session, output.subnet.subnet_id);
}

/// Makes the DHCP options that AWS gives a region, but for the domain.
pub fn make_dhcp_options(session: *fake.Session, domain: []const u8) ![]const u8 {
    return support.make_connection(session, .@"dhcp-options", "default", "<dhcpConfigurationSet><item><key>domain-name</key><valueSet><item><value>{s}</value></item></valueSet></item><item><key>domain-name-servers</key><valueSet><item><value>AmazonProvidedDNS</value></item></valueSet></item></dhcpConfigurationSet>", .{domain});
}

/// Makes a VPC with a subnet, a gateway, a route table and a security group.
pub fn make_network(session: *fake.Session) ![]const u8 {
    const vpc_id = try make_vpc(session, &name_tags("web"));
    const subnet_id = try make_subnet(session, vpc_id);
    const gateway_id = try support.make_gateway(session, &name_tags("web"));
    try session.call(ec2.AttachInternetGateway{ .vpc_id = vpc_id, .internet_gateway_id = gateway_id });
    const table = try session.call(ec2.CreateRouteTable{ .vpc_id = vpc_id, .client_token = "token", .tag_specifications = &.{.{ .resource_type = .@"route-table", .tags = &name_tags("public") }} });
    const table_id = lasting(session, table.route_table.route_table_id);
    _ = try session.call(ec2.CreateRoute{ .route_table_id = table_id, .destination_cidr_block = "0.0.0.0/0", .target = .{ .gateway_id = gateway_id } });
    _ = try session.call(ec2.AssociateRouteTable{ .route_table_id = table_id, .subnet_id = subnet_id });
    const group_id = try support.make_group(session, vpc_id, "web", "Web servers", &name_tags("web"));
    _ = try session.call(ec2.AuthorizeSecurityGroupIngress{ .group_id = group_id, .ip_permissions = &.{.{ .ip_protocol = "tcp", .from_port = 443, .to_port = 443, .peers = .{ .ip_ranges = &.{.{ .cidr_ip = "0.0.0.0/0" }} } }} });
    return vpc_id;
}
