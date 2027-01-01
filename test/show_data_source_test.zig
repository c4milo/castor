//! What castor writes for data sources: `castor show` before it has read them, and `castor apply --dry-run` after that.
const std = @import("std");
const castor = @import("castor");
const ec2 = @import("aws").ec2;
const support = @import("comparison_support.zig");

const Test = support.Test;
const testing = std.testing;

const source =
    \\production = aws_account(name = "production", id = "222222222222")
    \\virginia = aws_region(account = production, name = "us-east-1")
    \\shared = aws.data.vpc(region = virginia, id = "vpc-0123456789abcdef0", cidr_block = "10.0.0.0/16")
    \\near = aws.data.subnet(region = virginia, tags = {"tier": "private"})
    \\aws_subnet(name = "web", vpc = shared, cidr_block = "10.1.0.0/24", availability_zone = "us-east-1a")
    \\group = aws_security_group(name = "web", vpc = shared, description = "web", ingress = [], egress = [])
    \\aws_instance(name = "web", subnet = near, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
;

fn start(configuration: *castor.Configuration) !void {
    try configuration.init(testing.allocator, .{});
    errdefer configuration.deinit(testing.allocator);
    configuration.run("a.star", source) catch {
        std.debug.print("{f}", .{configuration.evaluator.failure});
        return error.TestUnexpectedFailure;
    };
}

test "the text has each data source and each check that waits" {
    var configuration: castor.Configuration = undefined;
    try start(&configuration);
    defer configuration.deinit(testing.allocator);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try testing.expectEqualStrings(
        \\aws.data.vpc "vpc-0123456789abcdef0"  # a.star:3, not read yet
        \\    region     = aws_region "us-east-1" in aws_account "production" (222222222222)
        \\    cidr_block = "10.0.0.0/16"
        \\
        \\aws.data.subnet(tags = {"tier": "private"})  # a.star:4, not read yet
        \\    region            = aws_region "us-east-1" in aws_account "production" (222222222222)
        \\    vpc               = not read yet
        \\    cidr_block        = not read yet
        \\    availability_zone = not read yet
        \\
        \\aws_subnet "web"  # a.star:5
        \\    vpc                             = aws.data.vpc "vpc-0123456789abcdef0"
        \\    cidr_block                      = "10.1.0.0/24"
        \\    availability_zone               = "us-east-1a"
        \\    map_public_ip_on_launch         = False
        \\    assign_ipv6_address_on_creation = False
        \\    not checked yet: cidr_block, which needs cidr_block of aws.data.vpc "vpc-0123456789abcdef0"
        \\    not checked: cidr_block, because castor does not read the other subnets of aws.data.vpc "vpc-0123456789abcdef0"
        \\    not checked yet: cidr_block, which needs cidr_block of aws.data.subnet(tags = {"tier": "private"})
        \\    not checked yet: vpc, which needs owner of aws.data.vpc "vpc-0123456789abcdef0"
        \\
        \\aws_security_group "web"  # a.star:6
        \\    vpc         = aws.data.vpc "vpc-0123456789abcdef0"
        \\    description = "web"
        \\    ingress     = []
        \\    egress      = []
        \\
        \\aws_instance "web"  # a.star:7
        \\    subnet                  = aws.data.subnet(tags = {"tier": "private"})
        \\    image_id                = "ami-0123456789abcdef0"
        \\    instance_type           = "m7a.large"
        \\    security_groups         = [aws_security_group "web"]
        \\    disable_api_termination = False
        \\    not checked yet: security_groups, which needs vpc of aws.data.subnet(tags = {"tier": "private"})
        \\
        \\3 resources and 2 data sources
        \\castor show did not read the data sources. castor apply --dry-run reads them, and does 4 more checks
        \\
    , output.written());
}

test "the JSON has each data source and each check that waits" {
    var configuration: castor.Configuration = undefined;
    try start(&configuration);
    defer configuration.deinit(testing.allocator);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_all(&configuration);
    try testing.expectEqualStrings(
        \\{"type":"data_source","function":"aws.data.vpc","file":"a.star","line":3,"column":22,"provider":"aws","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"},"read":false,"values":{"cidr_block":"10.0.0.0/16"},"unknown":[]}
        \\{"type":"data_source","function":"aws.data.subnet","file":"a.star","line":4,"column":23,"provider":"aws","account":"222222222222","region":"us-east-1","selector":{"tags":{"tier":"private"}},"read":false,"values":{},"unknown":["vpc","cidr_block","availability_zone"]}
        \\{"type":"resource","function":"aws_subnet","name":"web","file":"a.star","line":5,"column":11,"provider":"aws","account":"222222222222","region":"us-east-1","arguments":{"vpc":{"ref":"aws.data.vpc","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"}},"cidr_block":"10.1.0.0/24","availability_zone":"us-east-1a","map_public_ip_on_launch":false,"assign_ipv6_address_on_creation":false},"unchecked":[{"parameter":"cidr_block","needs":"cidr_block","data_source":{"ref":"aws.data.vpc","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"}},"reason":"after_read"},{"parameter":"cidr_block","needs":"subnet","data_source":{"ref":"aws.data.vpc","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"}},"reason":"not_read"},{"parameter":"cidr_block","needs":"cidr_block","data_source":{"ref":"aws.data.subnet","account":"222222222222","region":"us-east-1","selector":{"tags":{"tier":"private"}}},"reason":"after_read"},{"parameter":"vpc","needs":"owner","data_source":{"ref":"aws.data.vpc","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"}},"reason":"after_read"}]}
        \\{"type":"resource","function":"aws_security_group","name":"web","file":"a.star","line":6,"column":27,"provider":"aws","account":"222222222222","region":"us-east-1","arguments":{"vpc":{"ref":"aws.data.vpc","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"}},"description":"web","ingress":[],"egress":[]}}
        \\{"type":"resource","function":"aws_instance","name":"web","file":"a.star","line":7,"column":13,"provider":"aws","account":"222222222222","region":"us-east-1","arguments":{"subnet":{"ref":"aws.data.subnet","account":"222222222222","region":"us-east-1","selector":{"tags":{"tier":"private"}}},"image_id":"ami-0123456789abcdef0","instance_type":"m7a.large","security_groups":[{"ref":"aws_security_group","name":"web","account":"222222222222","region":"us-east-1"}],"disable_api_termination":false},"unchecked":[{"parameter":"security_groups","needs":"vpc","data_source":{"ref":"aws.data.subnet","account":"222222222222","region":"us-east-1","selector":{"tags":{"tier":"private"}}},"reason":"after_read"}]}
        \\{"type":"summary","resources":3,"images":0,"data_sources":2,"unchecked":5}
        \\
    , output.written());
}

fn expect_comparison(self: *Test, text: []const u8, expected: []const u8) !void {
    const output = try show_comparison(self, text, .no_color);
    defer testing.allocator.free(output);
    try testing.expectEqualStrings(expected, output);
}

/// Reads the data sources of the file, runs it again with them, and returns the output of the comparison.
fn show_comparison(self: *Test, text: []const u8, mode: std.Io.Terminal.Mode) ![]u8 {
    var reader: castor.DataSourceReader = try .init(testing.allocator);
    defer reader.deinit(testing.allocator);
    try reader.read(&self.configuration.resources, &self.client);
    try testing.expectEqual(0, reader.problems.items.len);
    self.configuration.reset_with_answers(reader.answers.items);
    try self.configuration.run("a.star", text);
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &output.writer, .mode = mode }, .{});
    return output.toOwnedSlice();
}

const office_tags = [_]ec2.Tag{.{ .key = "team", .value = "office" }};

test "a comparison has each data source, and a rule can name one" {
    const text = support.vpc_source ++
        \\office = aws.data.security_group(region = region, tags = {"team": "office"})
        \\aws_security_group(name = "server", vpc = web, description = "Test", ingress = [Ingress(from_port = 22, to_port = 22, source_security_group = office), Ingress(from_port = 443, to_port = 443, source_security_group = office)], egress = [])
        \\shared = aws.data.vpc(region = region, id = "vpc-00000000000000002")
        \\aws_subnet(name = "web-a", vpc = shared, cidr_block = "10.1.0.0/24", availability_zone = "us-east-1a")
    ;
    const self = try Test.start(text);
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    _ = try session.call(ec2.CreateVpc{ .cidr_block = "10.1.0.0/16" });
    const office = try support.make_group(session, vpc_id, "office", "Office", &office_tags);
    const group = support.place_of(session, try support.make_group(session, vpc_id, "server", "Test", &support.named("server")));
    session.service.rules.remove_egress(group);
    try testing.expect(session.service.rules.add(.{ .group = group, .is_egress = false, .protocol = .from("tcp"), .from_port = 22, .to_port = 22, .peer = .{ .group = .from(office) } }));
    try expect_comparison(self, text,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ← aws.data.security_group  sg-00000000000000003  {"team": "office"}  a.star:4
        \\ ← aws.data.vpc  vpc-00000000000000002  a.star:6
        \\
        \\ ~ aws_security_group server  sg-00000000000000004  a.star:5
        \\     ingress  + tcp 443 aws.data.security_group "sg-00000000000000003"
        \\
        \\ + aws_subnet web-a  a.star:7
        \\     not checked: cidr_block, because castor does not read the other subnets of aws.data.vpc "vpc-00000000000000002"
        \\
        \\= 1 the same, ~ 1 to change, + 1 new
        \\← 2 data sources read, 1 check not done
        \\
    );
}

test "each account and region is in the output when all the resources are the same" {
    const text = support.vpc_source ++
        \\office = aws.data.vpc(region = aws_region(account = production, name = "eu-west-1"), tags = {"team": "office"})
    ;
    const self = try Test.start(text);
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    _ = try self.client.ireland.call(ec2.CreateVpc{ .cidr_block = "10.1.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &office_tags }} });
    try expect_comparison(self, text,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\AWS › production 111122223333 › eu-west-1
        \\
        \\ ← aws.data.vpc  vpc-00000000000000001  {"team": "office"}  a.star:4
        \\
        \\= 1 the same
        \\← 1 data source read
        \\
    );
}

test "a resource that is the same gets no check mark when castor did not do a check" {
    const text =
        \\production = aws_account(name = "production", id = "111122223333")
        \\design = aws.data.vpc(region = aws_region(account = production, name = "us-east-1"), tags = {"team": "diseño"})
        \\aws_subnet(name = "web-a", vpc = design, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    ;
    const self = try Test.start(text);
    defer self.end();
    const session = self.client.virginia;
    const answer = try session.call(ec2.CreateVpc{ .cidr_block = "10.0.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &.{.{ .key = "team", .value = "diseño" }} }} });
    // The next answer takes the memory of this one.
    const vpc_id = try testing.allocator.dupe(u8, answer.vpc.vpc_id);
    defer testing.allocator.free(vpc_id);
    _ = try support.make_subnet(session, vpc_id);
    const output = try show_comparison(self, text, .escape_codes);
    defer testing.allocator.free(output);
    try testing.expect(std.mem.find(u8, output, "✓") == null);
    try testing.expect(std.mem.find(u8, output, "the same") != null);
}
