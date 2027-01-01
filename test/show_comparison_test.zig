//! What `castor apply --dry-run` writes for declared resources and those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const place_of = support.place_of;
const Test = support.Test;
const testing = std.testing;

fn expect_output(self: *Test, expected: []const u8) !void {
    try self.compare();
    try expect_shown(self, expected);
}

fn expect_shown(self: *Test, expected: []const u8) !void {
    try expect_shown_with(self, .{}, expected);
}

fn expect_shown_with(self: *Test, options: castor.ComparisonOptions, expected: []const u8) !void {
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &output.writer, .mode = .no_color }, options);
    try testing.expectEqualStrings(expected, output.written());
}

fn expect_lines(self: *Test, expected: []const u8) !void {
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison);
    try testing.expectEqualStrings(expected, output.written());
}

test "resources that are the same, missing, not compared and not declared" {
    const self = try Test.start(support.vpc_source ++
        \\aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\aws_s3_bucket(name = "example-files", region = region)
    );
    defer self.end();
    const session = self.client.virginia;
    _ = try support.make_vpc(session, "10.0.0.0/16");
    // A person can put any character in a tag at AWS, such as one that turns the direction of the text.
    _ = try support.make_gateway(session, &.{.{ .key = "castor:name", .value = "old\u{202e}" }});
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ + aws_subnet web-a
        \\ · aws_s3_bucket example-files
        \\ ? aws_internet_gateway old\xe2\x80\xae  igw-00000000000000002
        \\
        \\= 1 the same, + 1 new, ? 1 not declared, · 1 not compared
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"aws_subnet","name":"web-a","file":"a.star","line":4,"column":11,"provider":"aws","account":"111122223333","region":"us-east-1","status":"missing","action":"create","after":[],"arguments":{"vpc":{"ref":"aws_vpc","name":"web","account":"111122223333","region":"us-east-1"},"cidr_block":"10.0.0.0/24","availability_zone":"us-east-1a","map_public_ip_on_launch":false,"assign_ipv6_address_on_creation":false}}
        \\{"type":"resource","function":"aws_s3_bucket","name":"example-files","file":"a.star","line":5,"column":14,"provider":"aws","account":"111122223333","region":"us-east-1","status":"not_compared","arguments":{"region":{"ref":"aws_region","name":"us-east-1","account":"111122223333"}}}
        \\{"type":"undeclared","provider":"aws","function":"aws_internet_gateway","name":"old\u202e","account":"111122223333","region":"us-east-1","id":"igw-00000000000000002"}
        \\{"type":"summary","create":1,"change":0,"replace":0,"same":1,"different":0,"missing":1,"not_compared":1,"undeclared":1}
        \\
    );
}

test "a resource of CoreWeave beside those of AWS is not compared" {
    const self = try Test.start(support.vpc_source ++
        \\coreweave_object_storage_bucket(name = "files", zone = "US-EAST-04A")
    );
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try expect_output(self,
        \\CoreWeave
        \\
        \\ · coreweave_object_storage_bucket files
        \\
        \\= 1 the same, · 1 not compared
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"coreweave_object_storage_bucket","name":"files","file":"a.star","line":4,"column":32,"provider":"coreweave","zone":"US-EAST-04A","status":"not_compared","arguments":{"zone":"US-EAST-04A"}}
        \\{"type":"summary","create":0,"change":0,"replace":0,"same":1,"different":0,"missing":0,"not_compared":1,"undeclared":0}
        \\
    );
}

/// Each region of both accounts has no resources.
const TwoAccounts = struct {
    session: *fake.Session,

    pub fn call(client: *TwoAccounts, account: anytype, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
        const id = if (std.mem.eql(u8, account.name, "staging")) "444455556666" else "111122223333";
        try testing.expectEqualStrings(id, account.id);
        try testing.expect(std.mem.startsWith(u8, region, "us-"));
        return client.session.call_into(operation, answer);
    }
};

fn expect_parts(self: *Test, options: castor.ComparisonOptions, parts: []const []const u8) !void {
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &output.writer, .mode = .escape_codes }, options);
    for (parts) |part| {
        if (std.mem.find(u8, output.written(), part) != null) continue;
        std.debug.print("{s}\nhas no: {s}\n", .{ output.written(), part });
        return error.TestUnexpectedResult;
    }
}

test "colors add a rule, a side line and a bar, and keep the words" {
    const self = try Test.start(support.vpc_source ++
        \\aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a", map_public_ip_on_launch = True)
        \\aws_eip(name = "web", region = region)
    );
    defer self.end();
    _ = try support.make_subnet(self.client.virginia, try support.make_vpc(self.client.virginia, "10.0.0.0/16"));
    try expect_parts(self, .{}, &.{
        "\x1b[1mproduction\x1b[0m\x1b[2m 111122223333\x1b[0m",
        "\x1b[36mus-east-1\x1b[0m",
        "─\x1b[0m\n",
        "\x1b[33m~\x1b[0m",
        "\x1b[35maws_subnet\x1b[0m",
        "\x1b[33m│\x1b[0m",
        "\x1b[31mFalse\x1b[0m",
        "\x1b[32mTrue\x1b[0m",
        "\x1b[32m+\x1b[0m",
        "━",
        "\x1b[1m1\x1b[0m the same   ",
        "\x1b[1m1\x1b[0m new\n",
    });
}

test "a narrow terminal puts a long change and the counts on more lines" {
    const self = try Test.start(support.vpc_source ++
        \\aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a", map_public_ip_on_launch = True)
        \\aws_eip(name = "web", region = region)
    );
    defer self.end();
    _ = try support.make_subnet(self.client.virginia, try support.make_vpc(self.client.virginia, "10.0.0.0/16"));
    try expect_parts(self, .{ .columns = 30 }, &.{
        "\x1b[31mFalse\x1b[0m\x1b[2m →\x1b[0m\n",
        "\x1b[1m1\x1b[0m to change\n",
    });
}

test "a check mark says that all the resources are the same" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try expect_parts(self, .{}, &.{"\x1b[32m✓\x1b[0m \x1b[1m1\x1b[0m the same\n"});
    // The heading says which account and region castor compared.
    try expect_shown(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\= 1 the same
        \\
    );
}

test "with the option, each resource has its file and line" {
    const self = try Test.start(support.vpc_source ++
        \\table = aws_route_table(name = "public", vpc = web)
        \\gateway = aws_internet_gateway(name = "web", region = region)
        \\aws_vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
        \\aws_route(route_table = table, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
    );
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try self.compare();
    try expect_shown_with(self, .{ .shows_locations = true },
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ + aws_route_table public  a.star:4
        \\ + aws_internet_gateway web  a.star:5
        \\ + aws_vpc_gateway_attachment web, web  a.star:6
        \\     after aws_internet_gateway "web"
        \\ + aws_route public, 0.0.0.0/0  a.star:7
        \\     after aws_route_table "public", aws_internet_gateway "web",
        \\           aws_vpc_gateway_attachment (a.star:6)
        \\
        \\= 1 the same, + 4 new
        \\
    );
}

test "a rule that is the same is not in the output" {
    const self = try Test.start(support.vpc_source ++
        \\office = aws_security_group(name = "office", vpc = web, description = "Test", ingress = [], egress = [])
        \\aws_security_group(name = "server", vpc = web, description = "Test", ingress = [Ingress(ip_protocol = "tcp", from_port = 443, to_port = 443, cidr_ip = "10.0.0.0/8"), Ingress(ip_protocol = "tcp", from_port = 8000, to_port = 8080, source_security_group = office), Ingress(ip_protocol = "-1", self = True)], egress = [])
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const rules = &session.service.rules;
    rules.remove_egress(place_of(session, try support.make_group(session, vpc_id, "office", "Test", &support.named("office"))));
    const group = place_of(session, try support.make_group(session, vpc_id, "server", "Test", &support.named("server")));
    rules.remove_egress(group);
    for ([_][]const u8{ "10.0.0.0/8", "192.0.2.0/24" }) |block| {
        try testing.expect(rules.add(.{ .group = group, .is_egress = false, .protocol = .from("tcp"), .from_port = 443, .to_port = 443, .peer = .{ .block = .from(block) } }));
    }
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws_security_group server  sg-00000000000000003
        \\     ingress  - tcp 443 192.0.2.0/24
        \\              + tcp 8000-8080 aws_security_group "office"
        \\              + all self
        \\
        \\= 2 the same, ~ 1 to change
        \\
    );
}

test "each account and region has a block" {
    const self = try Test.start(
        \\production = aws_account(name = "production", id = "111122223333")
        \\staging = aws_account(name = "staging", id = "444455556666")
        \\coreweave_object_storage_bucket(name = "files", zone = "US-EAST-04A")
        \\[aws_s3_bucket(name = stage + "-" + name, region = aws_region(account = account, name = name)) for stage, account in [("staging", staging), ("production", production)] for name in ["us-west-2", "us-east-1"]]
        \\aws_iam_oidc_provider(name = "github", account = production, url = "https://token.actions.githubusercontent.com")
    );
    defer self.end();
    var client: TwoAccounts = .{ .session = self.client.virginia };
    try self.comparison.run(&self.configuration.resources, &client);
    // The accounts and the regions are in the order in which the files name them. A resource of IAM has no region.
    try expect_shown(self,
        \\AWS › production 111122223333
        \\
        \\ · aws_iam_oidc_provider github
        \\
        \\AWS › production 111122223333 › us-west-2
        \\
        \\ · aws_s3_bucket production-us-west-2
        \\
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ · aws_s3_bucket production-us-east-1
        \\
        \\AWS › staging 444455556666 › us-west-2
        \\
        \\ · aws_s3_bucket staging-us-west-2
        \\
        \\AWS › staging 444455556666 › us-east-1
        \\
        \\ · aws_s3_bucket staging-us-east-1
        \\
        \\CoreWeave
        \\
        \\ · coreweave_object_storage_bucket files
        \\
        \\· 6 not compared
        \\
    );
}

test "masked user data that differs" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\group = aws_security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [])
        \\server = aws_instance(name = "server", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group], user_data = mask("hunter2"), disable_api_termination = True)
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const subnet_id = try support.make_subnet(session, vpc_id);
    const group_id = try support.make_group(session, vpc_id, "server", "Test", &support.named("server"));
    _ = try support.make_instance(session, subnet_id, &.{group_id});
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &output.writer, .mode = .no_color }, .{});
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison);
    const written = output.written();
    try testing.expect(std.mem.find(u8, written, "     user_data             castor does not show it  needs a stopped instance\n") != null);
    try testing.expect(std.mem.find(u8, written, "{\"field\":\"user_data\",\"change\":\"while_stopped\"}") != null);
    // Neither the text of the file nor that of the instance, `#!/bin/sh` and `echo hi`.
    for ([_][]const u8{ "hunter2", "aHVudGVyMg", "/bin/sh", "echo", "IyEvYmlu" }) |text| try testing.expectEqual(null, std.mem.find(u8, written, text));
}

test "a masked value of a resource that castor cannot compare" {
    const self = try Test.start(support.vpc_source ++
        \\group = aws_security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [])
        \\aws_launch_template(name = "server", region = region, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group], user_data = mask("hunter2"))
    );
    defer self.end();
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison);
    try testing.expectEqual(null, std.mem.find(u8, output.written(), "hunter2"));
}

test "each kind of value that differs" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\group = aws_security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [Egress(cidr_ip = "10.0.0.0/8")])
        \\server = aws_instance(name = "server", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.xlarge", security_groups = [group], user_data = "password", disable_api_termination = True)
        \\aws_volume(name = "data", region = region, availability_zone = "us-east-1a", size = 20)
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    try session.call(ec2.CreateTags{ .resources = &.{vpc_id}, .tags = &.{.{ .key = "team", .value = "other" }} });
    const subnet_id = try support.make_subnet(session, vpc_id);
    const group_id = try support.make_group(session, vpc_id, "server", "Test", &support.named("server"));
    const instance_id = try support.make_instance(session, subnet_id, &.{group_id});
    session.service.instances[place_of(session, instance_id)].security_groups[0] = .from("sg-by-hand");
    _ = try session.call(ec2.CreateVolume{ .availability_zone = "us-east-1a", .size = 10, .volume_type = .gp3, .encrypted = true, .client_token = "token", .tag_specifications = &.{.{ .resource_type = .volume, .tags = &support.named("data") }} });
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws_vpc web  vpc-00000000000000001
        \\     tags.team  "other" → "web"
        \\
        \\ ~ aws_security_group server  sg-00000000000000003
        \\     egress  - all 0.0.0.0/0
        \\             + all 10.0.0.0/8
        \\     after aws_vpc "web"
        \\
        \\ ~ aws_instance server  i-00000000000000004
        \\     instance_type         "m7a.large" → "m7a.xlarge"  needs a stopped instance
        \\     security_groups       [sg-by-hand] → [aws_security_group "server"]
        \\     iam_instance_profile  arn:aws:iam::111122223333:instance-profile/Server → None
        \\     user_data             castor does not show it  needs a stopped instance
        \\     after aws_security_group "server"
        \\
        \\ ~ aws_volume data  vol-00000000000000005
        \\     size  10 → 20
        \\
        \\= 1 the same, ~ 4 to change (1 needs a stop)
        \\
    );
    // No line has the user data, in the same way as in the text.
    try expect_lines(self,
        \\{"type":"resource","function":"aws_vpc","name":"web","file":"a.star","line":3,"column":14,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"region":{"ref":"aws_region","name":"us-east-1","account":"111122223333"},"cidr_block":"10.0.0.0/16","enable_dns_support":true,"enable_dns_hostnames":false,"tags":{"team":"web","stage":"live"}},"id":"vpc-00000000000000001","differences":[{"field":"tags","declared":{"team":"web","stage":"live"},"actual":{"stage":"live","team":"other"},"change":"in_place"}]}
        \\{"type":"resource","function":"aws_security_group","name":"server","file":"a.star","line":5,"column":27,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[{"ref":"aws_vpc","name":"web","account":"111122223333","region":"us-east-1"}],"arguments":{"vpc":{"ref":"aws_vpc","name":"web","account":"111122223333","region":"us-east-1"},"description":"Test","ingress":[],"egress":[{"cidr_ip":"10.0.0.0/8","self":false}]},"id":"sg-00000000000000003","differences":[{"field":"egress","declared":[{"cidr_ip":"10.0.0.0/8","self":false}],"actual":[{"id":"sgr-00000000000000001","ip_protocol":"-1","from_port":-1,"to_port":-1,"cidr_ip":"0.0.0.0/0"}],"change":"in_place"}]}
        \\{"type":"resource","function":"aws_instance","name":"server","file":"a.star","line":6,"column":22,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[{"ref":"aws_security_group","name":"server","account":"111122223333","region":"us-east-1"}],"arguments":{"subnet":{"ref":"aws_subnet","name":"web-a","account":"111122223333","region":"us-east-1"},"image_id":"ami-0123456789abcdef0","instance_type":"m7a.xlarge","security_groups":[{"ref":"aws_security_group","name":"server","account":"111122223333","region":"us-east-1"}],"disable_api_termination":true},"id":"i-00000000000000004","differences":[{"field":"instance_type","declared":"m7a.xlarge","actual":"m7a.large","change":"while_stopped"},{"field":"security_groups","declared":[{"ref":"aws_security_group","name":"server","account":"111122223333","region":"us-east-1"}],"actual":["sg-by-hand"],"change":"in_place"},{"field":"iam_instance_profile","declared":null,"actual":"arn:aws:iam::111122223333:instance-profile/Server","change":"in_place"},{"field":"user_data","change":"while_stopped"}]}
        \\{"type":"resource","function":"aws_volume","name":"data","file":"a.star","line":7,"column":11,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"region":{"ref":"aws_region","name":"us-east-1","account":"111122223333"},"availability_zone":"us-east-1a","size":20,"volume_type":"gp3","encrypted":true},"id":"vol-00000000000000005","differences":[{"field":"size","declared":20,"actual":10,"change":"in_place"}]}
        \\{"type":"summary","create":0,"change":4,"replace":0,"same":1,"different":4,"missing":0,"not_compared":0,"undeclared":0}
        \\
    );
}

test "routes to another type of target than the files declare" {
    const self = try Test.start(support.vpc_source ++
        \\gateway = aws_internet_gateway(name = "web", region = region)
        \\aws_vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
        \\table = aws_route_table(name = "private", vpc = web)
        \\[aws_route(route_table = table, destination_cidr_block = block, internet_gateway = gateway) for block in ["0.0.0.0/0", "192.0.2.0/24"]]
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const gateway_id = try support.make_gateway(session, &support.named("web"));
    try session.call(ec2.AttachInternetGateway{ .vpc_id = vpc_id, .internet_gateway_id = gateway_id });
    const table = place_of(session, try support.make_route_table(session, vpc_id));
    const routes = &session.service.routes;
    try testing.expect(routes.add_route(.{ .table = table, .destination = .from("0.0.0.0/0"), .target = .{ .nat_gateway = .from("nat-by-hand") } }));
    try testing.expect(routes.add_route(.{ .table = table, .destination = .from("192.0.2.0/24"), .target = .{ .xml = .from("<carrierGatewayId>cagw-by-hand</carrierGatewayId>") } }));
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws_route private, 0.0.0.0/0
        \\     internet_gateway  nat-by-hand → aws_internet_gateway "web"
        \\
        \\ ~ aws_route private, 192.0.2.0/24
        \\     internet_gateway  cagw-by-hand → aws_internet_gateway "web"
        \\
        \\= 4 the same, ~ 2 to change
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"aws_route","name":null,"file":"a.star","line":7,"column":11,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"route_table":{"ref":"aws_route_table","name":"private","account":"111122223333","region":"us-east-1"},"destination_cidr_block":"0.0.0.0/0","internet_gateway":{"ref":"aws_internet_gateway","name":"web","account":"111122223333","region":"us-east-1"}},"id":null,"differences":[{"field":"internet_gateway","declared":{"ref":"aws_internet_gateway","name":"web","account":"111122223333","region":"us-east-1"},"actual":"nat-by-hand","change":"in_place"}]}
        \\{"type":"resource","function":"aws_route","name":null,"file":"a.star","line":7,"column":11,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"route_table":{"ref":"aws_route_table","name":"private","account":"111122223333","region":"us-east-1"},"destination_cidr_block":"192.0.2.0/24","internet_gateway":{"ref":"aws_internet_gateway","name":"web","account":"111122223333","region":"us-east-1"}},"id":null,"differences":[{"field":"internet_gateway","declared":{"ref":"aws_internet_gateway","name":"web","account":"111122223333","region":"us-east-1"},"actual":"cagw-by-hand","change":"in_place"}]}
        \\{"type":"summary","create":0,"change":2,"replace":0,"same":4,"different":2,"missing":0,"not_compared":0,"undeclared":0}
        \\
    );
}

test "two resources at AWS with the name of one" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    for (0..2) |_| _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try testing.expectError(error.SameNameTwice, self.compare());
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_same_name(&self.configuration, self.comparison.same_name.?, &output.writer);
    try testing.expectEqualStrings("aws_vpc \"web\" is two resources at AWS, vpc-00000000000000001 and vpc-00000000000000002. Remove the tag castor:name from one of them", output.written());
}

test "prefix list entries and rules for ICMP" {
    const self = try Test.start(support.vpc_source ++
        \\aws_prefix_list(name = "offices", region = region, address_family = "IPv4", max_entries = 2, entries = [PrefixListEntry(cidr = "192.0.2.0/24", description = "Lisbon")])
        \\aws_security_group(name = "server", vpc = web, description = "Test", ingress = [Ingress(ip_protocol = "icmp", from_port = -1, to_port = -1, cidr_ip = "10.0.0.0/8")], egress = [])
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const list_id = try support.make_connection(session, .@"prefix-list", "offices", "<addressFamily>IPv4</addressFamily><state>create-complete</state><prefixListName>offices</prefixListName><maxEntries>2</maxEntries>", .{});
    session.service.list_members.add(place_of(session, list_id), "<cidr>192.0.2.0/24</cidr><description>Porto</description>");
    session.service.list_members.add(place_of(session, list_id), "<cidr>198.51.100.0/24</cidr>");
    const group = place_of(session, try support.make_group(session, vpc_id, "server", "Test", &support.named("server")));
    session.service.rules.remove_egress(group);
    try testing.expect(session.service.rules.add(.{ .group = group, .is_egress = false, .protocol = .from("icmp"), .from_port = 8, .to_port = 0, .peer = .{ .block = .from("10.0.0.0/8") } }));
    try testing.expect(session.service.rules.add(.{ .group = group, .is_egress = false, .protocol = .from("icmpv6"), .from_port = -1, .to_port = -1, .peer = .{ .block_ipv6 = .from("::/0") }, .description = .from("All") }));
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws_prefix_list offices  pl-00000000000000002
        \\     entries  - 192.0.2.0/24 "Porto"
        \\              - 198.51.100.0/24
        \\              + 192.0.2.0/24 "Lisbon"
        \\
        \\ ~ aws_security_group server  sg-00000000000000003
        \\     ingress  - icmp type 8 code 0 10.0.0.0/8
        \\              - icmpv6 ::/0 "All"
        \\              + icmp 10.0.0.0/8
        \\
        \\= 1 the same, ~ 2 to change
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"aws_prefix_list","name":"offices","file":"a.star","line":4,"column":16,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"region":{"ref":"aws_region","name":"us-east-1","account":"111122223333"},"address_family":"IPv4","max_entries":2,"entries":[{"cidr":"192.0.2.0/24","description":"Lisbon"}]},"id":"pl-00000000000000002","differences":[{"field":"entries","declared":[{"cidr":"192.0.2.0/24","description":"Lisbon"}],"actual":[{"cidr":"192.0.2.0/24","description":"Porto"},{"cidr":"198.51.100.0/24"}],"change":"in_place"}]}
        \\{"type":"resource","function":"aws_security_group","name":"server","file":"a.star","line":5,"column":19,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"vpc":{"ref":"aws_vpc","name":"web","account":"111122223333","region":"us-east-1"},"description":"Test","ingress":[{"ip_protocol":"icmp","from_port":-1,"to_port":-1,"cidr_ip":"10.0.0.0/8","self":false}],"egress":[]},"id":"sg-00000000000000003","differences":[{"field":"ingress","declared":[{"ip_protocol":"icmp","from_port":-1,"to_port":-1,"cidr_ip":"10.0.0.0/8","self":false}],"actual":[{"id":"sgr-00000000000000001","ip_protocol":"icmp","from_port":8,"to_port":0,"cidr_ip":"10.0.0.0/8"},{"id":"sgr-00000000000000002","ip_protocol":"icmpv6","from_port":-1,"to_port":-1,"cidr_ipv6":"::/0","description":"All"}],"change":"in_place"}]}
        \\{"type":"summary","create":0,"change":2,"replace":0,"same":1,"different":2,"missing":0,"not_compared":0,"undeclared":0}
        \\
    );
}

test "a replacement, a tag on one side and a rule for the group itself" {
    const self = try Test.start(support.vpc_source ++
        \\aws_security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [])
    );
    defer self.end();
    const session = self.client.virginia;
    const tags = [_]ec2.Tag{ .{ .key = "stage", .value = "live" }, .{ .key = "own\"er", .value = "ana" } } ++ support.named("web");
    const vpc = try session.call(ec2.CreateVpc{ .cidr_block = "10.1.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &tags }} });
    const group_id = try support.make_group(session, vpc.vpc.vpc_id, "server", "Test", &support.named("server"));
    const group = place_of(session, group_id);
    session.service.rules.remove_egress(group);
    try testing.expect(session.service.rules.add(.{ .group = group, .is_egress = false, .protocol = .from("-1"), .from_port = -1, .to_port = -1, .peer = .{ .group = .from(group_id) } }));
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ± aws_vpc web  vpc-00000000000000001
        \\     cidr_block   "10.1.0.0/16" → "10.0.0.0/16"  needs a new vpc
        \\     tags.team    None → "web"
        \\     tags.own"er  "ana" → None
        \\
        \\ ~ aws_security_group server  sg-00000000000000002
        \\     ingress  - all self
        \\     after aws_vpc "web"
        \\
        \\~ 1 to change, ± 1 to replace
        \\castor does not show yet which resources inside a replaced one need a replacement too
        \\
    );
}

test "two rules of the file that are one rule at AWS" {
    const list_id = "pl-00000000000000002";
    const self = try Test.start(support.vpc_source ++
        \\offices = aws_prefix_list(name = "offices", region = region, address_family = "IPv4", max_entries = 2, entries = [PrefixListEntry(cidr = "192.0.2.0/24")])
        \\aws_security_group(name = "server", vpc = web, description = "Test", ingress = [Ingress(from_port = 22, to_port = 22, source_prefix_list = offices), Ingress(from_port = 22, to_port = 22, source_prefix_list_id = "
    ++ list_id ++
        \\")], egress = [])
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const id = try support.make_connection(session, .@"prefix-list", "offices", "<addressFamily>IPv4</addressFamily><state>create-complete</state><prefixListName>offices</prefixListName><maxEntries>2</maxEntries>", .{});
    try testing.expectEqualStrings(list_id, id);
    session.service.list_members.add(place_of(session, id), "<cidr>192.0.2.0/24</cidr>");
    const group = place_of(session, try support.make_group(session, vpc_id, "server", "Test", &support.named("server")));
    session.service.rules.remove_egress(group);
    try testing.expect(session.service.rules.add(.{ .group = group, .is_egress = false, .protocol = .from("tcp"), .from_port = 22, .to_port = 22, .peer = .{ .prefix_list = .from(list_id) } }));
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws_security_group server  sg-00000000000000003
        \\     ingress  two rules of the file are the same rule at AWS
        \\
        \\= 2 the same, ~ 1 to change
        \\
    );
}
