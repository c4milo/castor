//! Compares declared security groups and their rules with those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const expect_text = support.expect_text;
const lasting = support.lasting;
const named = support.named;
const Test = support.Test;
const testing = std.testing;

/// The positions of the groups in `source`.
const proxy_index = 1;
const server_index = 2;

const source = support.vpc_source ++
    \\proxy = aws_security_group(name = "proxy", vpc = web, description = "The proxy", ingress = [
    \\    Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0", description = "HTTPS & more"),
    \\    Ingress(ip_protocol = "-1", self = True),
    \\], egress = [Egress(cidr_ip = "0.0.0.0/0")])
    \\aws_security_group(name = "server", vpc = web, description = "The server", ingress = [
    \\    Ingress(from_port = 5432, to_port = 5433, source_security_group = proxy),
    \\], egress = [Egress(from_port = 443, to_port = 443, destination_security_group = proxy)])
    \\
;

const https: ec2.IpPermission = .{ .ip_protocol = "tcp", .from_port = 443, .to_port = 443, .peers = .{ .ip_ranges = &.{.{ .cidr_ip = "0.0.0.0/0", .description = "HTTPS & more" }} } };

fn make_group(session: *fake.Session, vpc_id: []const u8, name: []const u8, description: []const u8, tags: []const ec2.Tag) ![]const u8 {
    const output = try session.call(ec2.CreateSecurityGroup{ .group_name = name, .vpc_id = vpc_id, .description = description, .tag_specifications = &.{.{ .resource_type = .@"security-group", .tags = tags }} });
    return lasting(session, output.group_id);
}

/// The IDs of what the test made at the fake EC2.
const Ids = struct { vpc: []const u8, proxy: []const u8, server: []const u8 };

/// Makes what `source` declares. The rules are in another order, and the group that a rule names is the second one.
fn make_groups(session: *fake.Session) !Ids {
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const server = try make_group(session, vpc_id, "server", "The server", &named("server"));
    session.service.rules.remove_egress(1);
    const proxy = try make_group(session, vpc_id, "proxy", "The proxy", &named("proxy"));
    try allow(session, server, .{ .ip_protocol = "tcp", .from_port = 5432, .to_port = 5433, .peers = .{ .user_id_group_pairs = &.{.{ .group_id = proxy }} } });
    _ = try session.call(ec2.AuthorizeSecurityGroupEgress{ .group_id = server, .ip_permissions = &.{.{ .ip_protocol = "tcp", .from_port = 443, .to_port = 443, .peers = .{ .user_id_group_pairs = &.{.{ .group_id = proxy }} } }} });
    try allow(session, proxy, .{ .ip_protocol = "-1", .peers = .{ .user_id_group_pairs = &.{.{ .group_id = proxy }} } });
    try allow(session, proxy, https);
    return .{ .vpc = vpc_id, .proxy = proxy, .server = server };
}

fn allow(session: *fake.Session, group_id: []const u8, permission: ec2.IpPermission) !void {
    _ = try session.call(ec2.AuthorizeSecurityGroupIngress{ .group_id = group_id, .ip_permissions = &.{permission} });
}

/// The rules at AWS, when they are the only difference of the group.
fn different_rules(self: *const Test, index: usize, field: []const u8) ![]const castor.comparison.SecurityGroupRule {
    try testing.expectEqual(1, self.differences(index).len);
    try testing.expectEqualStrings(field, self.differences(index)[0].field);
    try testing.expectEqual(.in_place, self.differences(index)[0].change);
    return self.differences(index)[0].actual.security_group_rules;
}

test "AWS has what the file declares" {
    const self = try Test.start(source);
    defer self.end();
    const ids = try make_groups(self.client.virginia);
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
    try testing.expectEqualStrings(ids.proxy, self.states()[proxy_index].found.id.?);
    // The memory of equal rules is free again.
    try testing.expectEqual(0, self.comparison.security_group_rules.items.len);
}

test "one rule on each page" {
    const self = try Test.start(source);
    defer self.end();
    _ = try make_groups(self.client.virginia);
    self.client.virginia.service.page_max = 1;
    try self.compare();
    for (self.states()) |state| try testing.expectEqual(0, state.found.differences.len);
}

test "the fields that need a new group" {
    const self = try Test.start(support.vpc_source ++
        \\aws_security_group(name = "proxy", vpc = web, description = "The proxy", ingress = [], egress = [Egress(cidr_ip = "0.0.0.0/0")])
    );
    defer self.end();
    const session = self.client.virginia;
    _ = try support.make_vpc(session, "10.0.0.0/16");
    const other_vpc = lasting(session, (try session.call(ec2.CreateVpc{ .cidr_block = "10.9.0.0/16" })).vpc.vpc_id);
    _ = try make_group(session, other_vpc, "Proxy", "Old", &named("Proxy"));
    try self.compare();
    // AWS ignores the case of a group's name, so castor finds `Proxy` for `proxy`.
    try testing.expectEqual(4, self.differences(1).len);
    try expect_text("name", "Proxy", .replacement, self.differences(1)[0]);
    try expect_text("description", "Old", .replacement, self.differences(1)[1]);
    try expect_text("vpc", other_vpc, .replacement, self.differences(1)[2]);
    try expect_text("name", "Proxy", .in_place, self.differences(1)[3]);
}

test "a rule that the file does not declare" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_groups(session);
    try allow(session, ids.server, .{ .ip_protocol = "tcp", .from_port = 22, .to_port = 22, .peers = .{ .ip_ranges = &.{.{ .cidr_ip = "0.0.0.0/0", .description = "SSH" }} } });
    try self.compare();
    const rules = try different_rules(self, server_index, "ingress");
    try testing.expectEqual(2, rules.len);
    try testing.expectEqualStrings("0.0.0.0/0", rules[1].peer);
    try testing.expectEqualStrings("SSH", rules[1].description);
    try testing.expectEqual(22, rules[1].from_port.?);
    try testing.expectEqual(0, self.differences(proxy_index).len);
}

test "the outgoing rule that AWS gives a new group" {
    const self = try Test.start(support.vpc_source ++
        \\aws_security_group(name = "server", vpc = web, description = "The server", ingress = [], egress = [])
    );
    defer self.end();
    const session = self.client.virginia;
    _ = try make_group(session, try support.make_vpc(session, "10.0.0.0/16"), "server", "The server", &named("server"));
    try self.compare();
    const rules = try different_rules(self, 1, "egress");
    try testing.expectEqual(1, rules.len);
    try testing.expectEqualStrings("-1", rules[0].ip_protocol);
}

test "each field of a rule" {
    const changes = [_]fake.SecurityGroupRule{
        .{ .group = 0, .is_egress = false, .protocol = .from("udp"), .from_port = 443, .to_port = 443, .peer = .{ .block = .from("0.0.0.0/0") }, .description = .from("HTTPS & more") },
        .{ .group = 0, .is_egress = false, .protocol = .from("tcp"), .from_port = 442, .to_port = 443, .peer = .{ .block = .from("0.0.0.0/0") }, .description = .from("HTTPS & more") },
        .{ .group = 0, .is_egress = false, .protocol = .from("tcp"), .from_port = 443, .to_port = 444, .peer = .{ .block = .from("0.0.0.0/0") }, .description = .from("HTTPS & more") },
        .{ .group = 0, .is_egress = false, .protocol = .from("tcp"), .from_port = 443, .to_port = 443, .peer = .{ .block_ipv6 = .from("::/0") }, .description = .from("HTTPS & more") },
        .{ .group = 0, .is_egress = false, .protocol = .from("tcp"), .from_port = 443, .to_port = 443, .peer = .{ .group = .from("sg-1") }, .description = .from("HTTPS & more") },
        .{ .group = 0, .is_egress = false, .protocol = .from("tcp"), .from_port = 443, .to_port = 443, .peer = .{ .block = .from("0.0.0.0/0") } },
    };
    for (changes) |change| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        _ = try make_groups(session);
        // The rule for HTTPS is the last one.
        const rule = &session.service.rules.rules[session.service.rules.len - 1];
        const group = rule.group;
        rule.* = change;
        rule.group = group;
        try self.compare();
        const rules = try different_rules(self, proxy_index, "ingress");
        try testing.expectEqual(2, rules.len);
    }
}

test "a rule for a group that AWS does not have" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_groups(session);
    try session.call(ec2.CreateTags{ .resources = &.{ids.proxy}, .tags = &.{.{ .key = "castor:name", .value = "old" }} });
    try self.compare();
    try testing.expectEqual(.missing, std.meta.activeTag(self.states()[proxy_index]));
    try testing.expectEqual(2, self.differences(server_index).len);
    for (self.differences(server_index)) |difference| try testing.expectEqualStrings(ids.proxy, difference.actual.security_group_rules[0].peer);
}

test "rules and tags that differ" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_groups(session);
    try session.call(ec2.CreateTags{ .resources = &.{ids.server}, .tags = &.{.{ .key = "Name", .value = "by hand" }} });
    session.service.rules.len = 0;
    try self.compare();
    try testing.expectEqual(3, self.differences(server_index).len);
    try expect_text("name", "by hand", .in_place, self.differences(server_index)[0]);
    try testing.expectEqual(0, self.differences(server_index)[1].actual.security_group_rules.len);
    try testing.expectEqual(2, self.differences(proxy_index).len);
    try testing.expectEqualStrings("egress", self.differences(proxy_index)[1].field);
}
