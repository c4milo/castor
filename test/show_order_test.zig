//! What `castor apply --dry-run` writes about the order: the resources that each one waits for.
const std = @import("std");
const castor = @import("castor");
const support = @import("comparison_support.zig");

const Test = support.Test;
const testing = std.testing;

fn expect_output(self: *Test, expected: []const u8) !void {
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &output.writer, .mode = .no_color }, .{});
    try testing.expectEqualStrings(expected, output.written());
}

test "resources without a name from one line are one entry with the number of those that are not ready" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\acl = aws_network_acl(name = "web", vpc = web)
        \\def allow(number: int) -> None:
        \\    aws_network_acl_entry(network_acl = acl, rule_number = number, protocol = "-1", rule_action = "allow", cidr_block = "0.0.0.0/0")
        \\    aws_network_acl_entry(network_acl = acl, egress = True, rule_number = number, protocol = "-1", rule_action = "allow", cidr_block = "0.0.0.0/0")
        \\[allow(number) for number in range(1, 5)]
        \\aws_subnet_network_acl_association(subnet = subnet, network_acl = acl)
        \\group = aws_security_group(name = "web", vpc = web, description = "web", ingress = [], egress = [])
        \\aws_instance(name = "web", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    _ = try support.make_subnet(session, vpc_id);
    // The first rule for the traffic to the subnet is there, and three of the four rules for the traffic from it.
    const rule = "<item><ruleNumber>{d}</ruleNumber><protocol>-1</protocol><ruleAction>allow</ruleAction><egress>{}</egress><cidrBlock>0.0.0.0/0</cidrBlock></item>";
    _ = try support.make_connection(session, .@"network-acl", "web", "<vpcId>{s}</vpcId><default>false</default><entrySet>" ++ rule ** 4 ++ "</entrySet>", .{ vpc_id, 1, false, 1, true, 2, true, 3, true });
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &output.writer, .mode = .no_color }, .{});
    const line =
        \\     after 3 aws_network_acl_entry (a.star:7), aws_network_acl_entry (a.star:8),
        \\           aws_subnet_network_acl_association (a.star:10), aws_security_group "web"
        \\
    ;
    errdefer std.debug.print("{s}", .{output.written()});
    try testing.expect(std.mem.find(u8, output.written(), line) != null);
}

test "what each resource waits for" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1b")
        \\gateway = aws_internet_gateway(name = "web", region = region)
        \\aws_vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
        \\aws_nat_gateway(name = "web", subnet = subnet, eip = aws_eip(name = "web", region = region))
        \\logs = aws_s3_bucket(name = "example-logs", region = region)
        \\aws_flow_log(name = "web", vpc = web, traffic_type = "ALL", log_destination = logs)
    );
    defer self.end();
    const session = self.client.virginia;
    _ = try support.make_subnet(session, try support.make_vpc(session, "10.0.0.0/16"));
    // The VPC and the elastic IP are ready. castor cannot know whether the bucket is.
    _ = try support.make_address(session);
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ± aws_subnet web-a  subnet-00000000000000002
        \\     availability_zone  "us-east-1a" → "us-east-1b"  needs a new subnet
        \\
        \\ + aws_internet_gateway web
        \\ + aws_vpc_gateway_attachment web, web
        \\     after aws_internet_gateway "web"
        \\ + aws_nat_gateway web
        \\     after aws_subnet "web-a", aws_vpc_gateway_attachment (a.star:6)
        \\ · aws_s3_bucket example-logs
        \\ + aws_flow_log web
        \\     after aws_s3_bucket "example-logs"
        \\
        \\= 2 the same, ± 1 to replace, + 4 new, · 1 not compared
        \\castor does not show yet which resources inside a replaced one need a replacement too
        \\
    );
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison);
    // A reference to a resource without a name has what identifies it, as in each argument.
    const waits =
        \\"status":"missing","action":"create","after":[{"ref":"aws_subnet","name":"web-a","account":"111122223333","region":"us-east-1"},{"ref":"aws_vpc_gateway_attachment","name":null,"account":"111122223333","region":"us-east-1","vpc":{"ref":"aws_vpc","name":"web","account":"111122223333","region":"us-east-1"},"internet_gateway":{"ref":"aws_internet_gateway","name":"web","account":"111122223333","region":"us-east-1"},"vpn_gateway":null}]
    ;
    try testing.expect(std.mem.find(u8, output.written(), waits) != null);
    try testing.expect(std.mem.find(u8, output.written(), "\"status\":\"different\",\"action\":\"replace\",\"after\":[],") != null);
}

test "with colors, each line of a long order has the side line" {
    const self = try Test.start(support.vpc_source ++
        \\table = aws_route_table(name = "public", vpc = web)
        \\gateway = aws_internet_gateway(name = "web", region = region)
        \\aws_vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
        \\aws_route(route_table = table, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
    );
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &output.writer, .mode = .escape_codes }, .{ .columns = 40 });
    // The colors are not part of this check.
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var parts = std.mem.splitSequence(u8, output.written(), "\x1b[");
    try text.appendSlice(testing.allocator, parts.first());
    while (parts.next()) |part| try text.appendSlice(testing.allocator, part[std.mem.findScalar(u8, part, 'm').? + 1 ..]);
    const lines =
        \\ │   after aws_route_table "public",
        \\ │         aws_internet_gateway "web",
        \\ │         aws_vpc_gateway_attachment (a.star:6)
        \\
    ;
    errdefer std.debug.print("{s}", .{text.items});
    try testing.expect(std.mem.find(u8, text.items, lines) != null);
}
