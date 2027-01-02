//! What the tests of the comparison share: a file to run, and the fake EC2 of two regions.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");

const Difference = castor.comparison.Difference;
const State = castor.comparison.State;
const ec2 = aws.ec2;
const testing = std.testing;

pub const vpc_source =
    \\production = aws.account(name = "production", id = "111122223333")
    \\region = aws.region(account = production, name = "us-east-1")
    \\web = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16", tags = {"team": "web", "stage": "live"})
    \\
;

/// A transit gateway with the defaults of castor and AWS.
pub const transit_gateway_xml = "<state>available</state><options><amazonSideAsn>64512</amazonSideAsn><defaultRouteTableAssociation>enable</defaultRouteTableAssociation><defaultRouteTablePropagation>enable</defaultRouteTablePropagation></options>";

/// Runs a file, and compares what it declares with the services.
pub const Test = struct {
    configuration: castor.Configuration,
    comparison: castor.Comparison,
    client: Client,
    /// The file with its project.
    source: []const u8,

    /// Has the fake EC2 of each region.
    const Client = struct {
        virginia: *fake.Session,
        ireland: *fake.Session,
        /// The operation of each request, such as `DescribeVpcs`. It has no more than the first ones.
        actions: [64][]const u8 = undefined,
        requests: usize = 0,
        /// Whether the service leaves each VPC out of its answers, as AWS can do with a new one.
        hides_vpcs: bool = false,

        pub fn call(client: *Client, account: anytype, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
            try testing.expectEqualStrings("111122223333", account.id);
            if (client.requests < client.actions.len) client.actions[client.requests] = @TypeOf(operation).action;
            client.requests += 1;
            for ([_]*fake.Session{ client.virginia, client.ireland }) |session| {
                if (std.mem.eql(u8, session.service.region, region)) {
                    var output = try session.call_into(operation, answer);
                    if (@TypeOf(operation) == ec2.DescribeVpcs and client.hides_vpcs) output.vpcs = &.{};
                    return output;
                }
            }
            return error.UnknownRegion;
        }
    };

    pub fn start(source: []const u8) !*Test {
        return start_with(source, .{});
    }

    /// As `start`, for a file with images.
    pub fn start_with(source: []const u8, options: castor.Configuration.Options) !*Test {
        const gpa = testing.allocator;
        const self = try gpa.create(Test);
        errdefer gpa.destroy(self);
        // At the end, the line changes no position.
        self.source = try std.mem.concat(gpa, u8, &.{ source, "\nproject(name = \"shop\")\n" });
        errdefer gpa.free(self.source);
        try self.configuration.init(gpa, options);
        errdefer self.configuration.deinit(gpa);
        self.configuration.run("a.star", self.source) catch {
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

    pub fn end(self: *Test) void {
        const gpa = testing.allocator;
        self.client.virginia.end();
        self.client.ireland.end();
        self.comparison.deinit(gpa);
        self.configuration.deinit(gpa);
        gpa.free(self.source);
        gpa.destroy(self);
    }

    pub fn compare(self: *Test) !void {
        // The results must not point into the answers.
        defer {
            @memset(self.comparison.page_answer, 0xaa);
            @memset(self.comparison.resource_answer, 0xaa);
        }
        try self.comparison.run(&self.configuration.resources, &self.client);
    }

    /// How many requests of the comparison had this operation.
    pub fn count_requests(self: *const Test, action: []const u8) usize {
        std.debug.assert(self.client.requests <= self.client.actions.len);
        var total: usize = 0;
        for (self.client.actions[0..self.client.requests]) |sent| total += @intFromBool(std.mem.eql(u8, sent, action));
        return total;
    }

    pub fn states(self: *const Test) []const State {
        return self.comparison.states.items;
    }

    pub fn differences(self: *const Test, index: usize) []const Difference {
        return self.states()[index].found.differences;
    }
};

/// The tags that castor gives a resource of the project of `Test.start`.
pub fn named(comptime name: []const u8) [2]ec2.Tag {
    return .{ .{ .key = "castor:project", .value = "shop" }, .{ .key = "castor:name", .value = name } };
}

/// Makes the VPC of `vpc_source`. The tags are in another order than in the file.
pub fn make_vpc(session: *fake.Session, cidr_block: []const u8) ![]const u8 {
    const tags = [_]ec2.Tag{ .{ .key = "stage", .value = "live" }, .{ .key = "team", .value = "web" } } ++ named("web");
    const output = try session.call(ec2.CreateVpc{ .cidr_block = cidr_block, .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &tags }} });
    return lasting(session, output.vpc.vpc_id);
}

/// Makes the subnet `web-a` of 10.0.0.0/24.
pub fn make_subnet(session: *fake.Session, vpc_id: []const u8) ![]const u8 {
    const output = try session.call(ec2.CreateSubnet{ .vpc_id = vpc_id, .cidr_block = "10.0.0.0/24", .availability_zone = "us-east-1a", .tag_specifications = &.{.{ .resource_type = .subnet, .tags = &named("web-a") }} });
    return lasting(session, output.subnet.subnet_id);
}

pub fn make_gateway(session: *fake.Session, tags: []const ec2.Tag) ![]const u8 {
    const output = try session.call(ec2.CreateInternetGateway{ .tag_specifications = &.{.{ .resource_type = .@"internet-gateway", .tags = tags }} });
    return lasting(session, output.internet_gateway.internet_gateway_id);
}

pub fn make_group(session: *fake.Session, vpc_id: []const u8, name: []const u8, description: []const u8, tags: []const ec2.Tag) ![]const u8 {
    const output = try session.call(ec2.CreateSecurityGroup{ .group_name = name, .vpc_id = vpc_id, .description = description, .tag_specifications = &.{.{ .resource_type = .@"security-group", .tags = tags }} });
    return lasting(session, output.group_id);
}

/// Makes the elastic IP `web`.
pub fn make_address(session: *fake.Session) ![]const u8 {
    const output = try session.call(ec2.AllocateAddress{ .tag_specifications = &.{.{ .resource_type = .@"elastic-ip", .tags = &named("web") }} });
    return lasting(session, output.allocation_id);
}

/// Makes an instance of the image `ami-0123456789abcdef0` with the name `server`.
pub fn make_instance(session: *fake.Session, subnet_id: []const u8, group_ids: []const []const u8) ![]const u8 {
    const output = try session.call(ec2.RunInstances{ .image_id = "ami-0123456789abcdef0", .instance_type = "m7a.large", .min_count = 1, .max_count = 1, .subnet_id = subnet_id, .security_group_ids = group_ids, .iam_instance_profile = .{ .name = "Server" }, .user_data = .{ .bytes = "#!/bin/sh\necho hi" }, .metadata_options = .{ .http_tokens = .required }, .disable_api_termination = true, .client_token = "token", .tag_specifications = &.{.{ .resource_type = .instance, .tags = &named("server") }} });
    return lasting(session, output.instances[0].instance_id);
}

/// Makes an instance as `make_instance` does, with the name `other`.
pub fn make_other_instance(session: *fake.Session, subnet_id: []const u8, group_id: []const u8) ![]const u8 {
    const instance_id = try make_instance(session, subnet_id, &.{group_id});
    try session.call(ec2.CreateTags{ .resources = &.{instance_id}, .tags = &.{.{ .key = "castor:name", .value = "other" }} });
    return instance_id;
}

/// Makes a resource that the fake EC2 has no request for. `format` and `arguments` give its XML without the ID and the tags.
pub fn make_connection(session: *fake.Session, resource_type: fake.ResourceType, name: []const u8, comptime format: []const u8, arguments: anytype) ![]const u8 {
    const resource = session.service.add(resource_type).?;
    var buffer: [1024]u8 = undefined;
    resource.xml = .from(try std.fmt.bufPrint(&buffer, format, arguments));
    try testing.expect(resource.set_tag("castor:project", "shop"));
    try testing.expect(resource.set_tag("castor:name", name));
    return resource.id.slice();
}

/// Makes a route table with the name `private`.
pub fn make_route_table(session: *fake.Session, vpc_id: []const u8) ![]const u8 {
    const output = try session.call(ec2.CreateRouteTable{ .vpc_id = vpc_id, .client_token = "token", .tag_specifications = &.{.{ .resource_type = .@"route-table", .tags = &named("private") }} });
    return lasting(session, output.route_table.route_table_id);
}

/// Replaces the XML of a resource.
pub fn change_xml(session: *fake.Session, id: []const u8, comptime format: []const u8, arguments: anytype) !void {
    var buffer: [1024]u8 = undefined;
    session.service.find(id).?.xml = .from(try std.fmt.bufPrint(&buffer, format, arguments));
}

/// The place of a resource in the memory of the service.
pub fn place_of(session: *fake.Session, id: []const u8) usize {
    const resource = session.service.find(id).?;
    return resource - @as([*]const @TypeOf(resource.*), &session.service.resources);
}

/// The ID in the memory of the service, because the next answer replaces the last one.
pub fn lasting(session: *fake.Session, id: []const u8) []const u8 {
    return session.service.find(id).?.id.slice();
}

pub fn expect_missing(self: *const Test, index: usize) !void {
    try testing.expectEqual(.missing, std.meta.activeTag(self.states()[index]));
}

pub fn expect_text(field: []const u8, text: []const u8, change: castor.comparison.Change, difference: Difference) !void {
    try testing.expectEqualStrings(field, difference.field);
    try testing.expectEqual(change, difference.change);
    switch (difference.actual) {
        .text, .id => |actual| try testing.expectEqualStrings(text, actual),
        else => return error.TestUnexpectedResult,
    }
}

/// Compares, and checks the text of `castor apply --dry-run`.
pub fn expect_output(self: *Test, expected: []const u8) !void {
    try self.compare();
    try expect_shown(self, expected);
}

/// Checks the text of a comparison that ran already.
pub fn expect_shown(self: *Test, expected: []const u8) !void {
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &output.writer, .mode = .no_color }, .{});
    try testing.expectEqualStrings(expected, output.written());
}

/// Checks the JSON of a comparison that ran already.
pub fn expect_lines(self: *Test, expected: []const u8) !void {
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison, .{});
    try testing.expectEqualStrings(expected, output.written());
}
