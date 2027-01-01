//! Compares the DHCP options, the network ACLs and the flow logs with those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const change_xml = support.change_xml;
const expect_missing = support.expect_missing;
const expect_text = support.expect_text;
const make_connection = support.make_connection;
const Test = support.Test;
const testing = std.testing;

/// The positions of the resources in `source`.
const options_index = 2;
const options_association_index = 3;
const acl_index = 4;
const web_entry_index = 5;
const ping_entry_index = 6;
const out_entry_index = 7;
const acl_association_index = 8;
const bucket_log_index = 10;
const group_log_index = 12;

const source = support.vpc_source ++
    \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\options = aws.dhcp_options(name = "office", region = region, domain_name = "example.com", domain_name_servers = ["10.0.0.2", "10.0.0.3"], netbios_node_type = 2)
    \\aws.vpc_dhcp_options_association(vpc = web, dhcp_options = options)
    \\acl = aws.network_acl(name = "public", vpc = web)
    \\aws.network_acl_entry(network_acl = acl, rule_number = 100, protocol = "tcp", rule_action = "allow", ipv6_cidr_block = "2001:DB8:0::/32", from_port = 443, to_port = 443)
    \\aws.network_acl_entry(network_acl = acl, rule_number = 110, protocol = "icmp", rule_action = "allow", cidr_block = "10.0.0.0/8", from_port = 8, to_port = -1)
    \\aws.network_acl_entry(network_acl = acl, egress = True, rule_number = 100, protocol = "-1", rule_action = "allow", cidr_block = "0.0.0.0/0")
    \\aws.subnet_network_acl_association(subnet = subnet, network_acl = acl)
    \\logs = aws.s3_bucket(name = "web-logs", region = region)
    \\aws.flow_log(name = "web", vpc = web, traffic_type = "ALL", log_destination = logs)
    \\role = aws.iam_role(name = "Logs", account = production, assume_role_policy = [Statement(actions = ["sts:AssumeRole"], principal_service = "vpc-flow-logs.amazonaws.com")])
    \\aws.flow_log(name = "subnet", subnet = subnet, traffic_type = "REJECT", log_group_name = "web", deliver_logs_permission = role, max_aggregation_interval = 60)
    \\
;

const options_xml = "<dhcpConfigurationSet>" ++
    "<item><key>domain-name</key><valueSet><item><value>{s}</value></item></valueSet></item>" ++
    "<item><key>domain-name-servers</key><valueSet><item><value>{s}</value></item><item><value>10.0.0.3</value></item></valueSet></item>" ++
    "<item><key>netbios-node-type</key><valueSet><item><value>{s}</value></item></valueSet></item></dhcpConfigurationSet>";
const last_entry = "<item><ruleNumber>32767</ruleNumber><protocol>-1</protocol><ruleAction>deny</ruleAction><egress>false</egress><cidrBlock>0.0.0.0/0</cidrBlock></item>";
const web_entry = "<item><ruleNumber>100</ruleNumber><protocol>6</protocol><ruleAction>allow</ruleAction><egress>false</egress><ipv6CidrBlock>2001:db8::/32</ipv6CidrBlock><portRange><from>443</from><to>443</to></portRange></item>";
const ping_entry = "<item><ruleNumber>110</ruleNumber><protocol>1</protocol><ruleAction>allow</ruleAction><egress>false</egress><cidrBlock>10.0.0.0/8</cidrBlock><icmpTypeCode><code>-1</code><type>8</type></icmpTypeCode></item>";
const out_entry = "<item><ruleNumber>100</ruleNumber><protocol>-1</protocol><ruleAction>allow</ruleAction><egress>true</egress><cidrBlock>0.0.0.0/0</cidrBlock></item>";
const acl_xml = "<vpcId>{s}</vpcId><default>{s}</default><entrySet>{s}</entrySet><associationSet><item><networkAclAssociationId>aclassoc-1</networkAclAssociationId><subnetId>{s}</subnetId></item></associationSet>";
const bucket_log_xml = "<resourceId>{s}</resourceId><trafficType>{s}</trafficType><logDestinationType>s3</logDestinationType><logDestination>{s}</logDestination><maxAggregationInterval>{d}</maxAggregationInterval>";
const group_log_xml = "<resourceId>{s}</resourceId><trafficType>REJECT</trafficType><logGroupName>{s}</logGroupName><deliverLogsPermissionArn>{s}</deliverLogsPermissionArn><maxAggregationInterval>60</maxAggregationInterval>";
const bucket_arn = "arn:aws:s3:::web-logs";
const role_arn = "arn:aws:iam::111122223333:role/Logs";

/// The IDs of what the test made at the fake EC2.
const Ids = struct { vpc: []const u8, subnet: []const u8, options: []const u8, acl: []const u8, bucket_log: []const u8, group_log: []const u8 };

/// Makes what `source` declares.
fn make_all(session: *fake.Session) !Ids {
    const vpc = try support.make_vpc(session, "10.0.0.0/16");
    const subnet = try support.make_subnet(session, vpc);
    const options = try make_connection(session, .@"dhcp-options", "office", options_xml, .{ "example.com", "10.0.0.2", "2" });
    session.service.find(vpc).?.dhcp_options_id = options;
    return .{
        .vpc = vpc,
        .subnet = subnet,
        .options = options,
        .acl = try make_connection(session, .@"network-acl", "public", acl_xml, .{ vpc, "false", web_entry ++ ping_entry ++ out_entry ++ last_entry, subnet }),
        .bucket_log = try make_connection(session, .@"vpc-flow-log", "web", bucket_log_xml, .{ vpc, "ALL", bucket_arn, 600 }),
        .group_log = try make_connection(session, .@"vpc-flow-log", "subnet", group_log_xml, .{ subnet, "web", role_arn }),
    };
}

fn start() !struct { *Test, Ids } {
    const self = try Test.start(source);
    errdefer self.end();
    return .{ self, try make_all(self.client.virginia) };
}

/// The one difference of a resource.
fn difference_of(self: *const Test, index: usize) !castor.comparison.Difference {
    try testing.expectEqual(1, self.differences(index).len);
    return self.differences(index)[0];
}

test "AWS has what the file declares" {
    const self, const ids = try start();
    defer self.end();
    try self.compare();
    for (self.states(), 0..) |state, index| switch (state) {
        .not_compared => {},
        .found => |found| testing.expectEqual(0, found.differences.len) catch |failure| {
            std.debug.print("resource {d}: {s}\n", .{ index, found.differences[0].field });
            return failure;
        },
        else => return error.TestUnexpectedResult,
    };
    try testing.expectEqual(0, self.comparison.undeclared.items.len);
    for ([_]struct { usize, []const u8 }{ .{ options_index, ids.options }, .{ acl_index, ids.acl }, .{ acl_association_index, "aclassoc-1" }, .{ bucket_log_index, ids.bucket_log }, .{ group_log_index, ids.group_log } }) |expected| {
        try testing.expectEqualStrings(expected[1], self.states()[expected[0]].found.id.?);
    }
}

test "an empty account" {
    const self = try Test.start(source);
    defer self.end();
    try self.compare();
    for (self.states()) |state| try testing.expect(state == .missing or state == .not_compared);
    for ([_]usize{ options_index, options_association_index, acl_index, web_entry_index, acl_association_index, bucket_log_index }) |index| try expect_missing(self, index);
}

test "other DHCP options" {
    const self, const ids = try start();
    defer self.end();
    const session = self.client.virginia;
    try change_xml(session, ids.options, options_xml, .{ "example.net", "10.0.0.9", "8" });
    session.service.find(ids.vpc).?.dhcp_options_id = "default";
    try self.compare();
    const differences = self.differences(options_index);
    try testing.expectEqual(3, differences.len);
    try expect_text("domain_name", "example.net", .replacement, differences[0]);
    try testing.expectEqualStrings("domain_name_servers", differences[1].field);
    try testing.expectEqualStrings("10.0.0.9", differences[1].actual.ids[0]);
    try testing.expectEqualStrings("10.0.0.3", differences[1].actual.ids[1]);
    try testing.expectEqualStrings("netbios_node_type", differences[2].field);
    try testing.expectEqual(8, differences[2].actual.number);
    try expect_text("dhcp_options", "default", .in_place, try difference_of(self, options_association_index));
}

test "DHCP options that only one side has" {
    const self, const ids = try start();
    defer self.end();
    try change_xml(self.client.virginia, ids.options, "<dhcpConfigurationSet>" ++
        "<item><key>ntp-servers</key><valueSet><item><value>10.0.0.4</value></item></valueSet></item>" ++
        "<item><key>ipv6-address-preferred-lease-time</key><valueSet><item><value>300</value></item></valueSet></item></dhcpConfigurationSet>", .{});
    try self.compare();
    const differences = self.differences(options_index);
    const fields = [_][]const u8{ "domain_name", "domain_name_servers", "ntp_servers", "netbios_node_type", "ipv6_address_preferred_lease_time" };
    try testing.expectEqual(fields.len, differences.len);
    for (fields, differences) |field, difference| try testing.expectEqualStrings(field, difference.field);
    try testing.expectEqual(.none, std.meta.activeTag(differences[0].actual));
    try testing.expectEqual(0, differences[1].actual.ids.len);
    try testing.expectEqual(.none, std.meta.activeTag(differences[3].actual));
    try testing.expectEqual(300, differences[4].actual.number);
}

test "a lease time that is no number" {
    const self, const ids = try start();
    defer self.end();
    try change_xml(self.client.virginia, ids.options, options_xml, .{ "example.com", "10.0.0.2", "two" });
    try testing.expectError(error.IncompleteAnswer, self.compare());
}

test "other entries" {
    const self, const ids = try start();
    defer self.end();
    // The entry 100 has other values, the entry 110 goes in the other direction, and no file declares the entry 120.
    try change_xml(self.client.virginia, ids.acl, acl_xml, .{ "vpc-1", "false", "<item><ruleNumber>100</ruleNumber><protocol>17</protocol><ruleAction>deny</ruleAction><egress>false</egress><cidrBlock>10.0.0.0/8</cidrBlock><portRange><from>53</from><to>54</to></portRange></item>" ++
        "<item><ruleNumber>110</ruleNumber><protocol>1</protocol><ruleAction>allow</ruleAction><egress>true</egress><cidrBlock>10.0.0.0/8</cidrBlock></item>" ++
        "<item><ruleNumber>120</ruleNumber><protocol>50</protocol><ruleAction>allow</ruleAction><egress>false</egress><cidrBlock>10.0.0.0/8</cidrBlock></item>" ++
        "<item><ruleNumber>100</ruleNumber><protocol>50</protocol><ruleAction>allow</ruleAction><egress>true</egress><cidrBlock>0.0.0.0/0</cidrBlock></item>", ids.subnet });
    try self.compare();
    try expect_text("vpc", "vpc-1", .replacement, try difference_of(self, acl_index));
    const differences = self.differences(web_entry_index);
    try testing.expectEqual(6, differences.len);
    try expect_text("protocol", "udp", .in_place, differences[0]);
    try expect_text("rule_action", "deny", .in_place, differences[1]);
    try expect_text("cidr_block", "10.0.0.0/8", .in_place, differences[2]);
    try testing.expectEqualStrings("ipv6_cidr_block", differences[3].field);
    try testing.expectEqual(.none, std.meta.activeTag(differences[3].actual));
    try testing.expectEqual(53, differences[4].actual.number);
    try testing.expectEqual(54, differences[5].actual.number);
    try expect_missing(self, ping_entry_index);
    // castor has no name for the protocol 50.
    try expect_text("protocol", "50", .in_place, try difference_of(self, out_entry_index));
}

test "the ACL of a subnet" {
    // Each subnet without an association of a person has one with the default ACL.
    for ([_]bool{ false, true }) |is_default| {
        const self, const ids = try start();
        defer self.end();
        const session = self.client.virginia;
        try change_xml(session, ids.acl, "<vpcId>{s}</vpcId><default>false</default>", .{ids.vpc});
        const other = session.service.add(.@"network-acl").?;
        try change_xml(session, other.id.slice(), acl_xml, .{ ids.vpc, if (is_default) "true" else "false", last_entry, ids.subnet });
        try self.compare();
        if (is_default) try expect_missing(self, acl_association_index) else try expect_text("network_acl", other.id.slice(), .in_place, try difference_of(self, acl_association_index));
    }
}

test "other flow logs" {
    const self, const ids = try start();
    defer self.end();
    const session = self.client.virginia;
    const other_arn = "arn:aws:s3:::web-logs/folder/";
    try change_xml(session, ids.bucket_log, bucket_log_xml, .{ "vpc-1", "ACCEPT", other_arn, 60 });
    try change_xml(session, ids.group_log, group_log_xml, .{ ids.subnet, "other", "arn:aws:iam::111122223333:role/Other" });
    try self.compare();
    const differences = self.differences(bucket_log_index);
    try testing.expectEqual(4, differences.len);
    try expect_text("vpc", "vpc-1", .replacement, differences[0]);
    try expect_text("traffic_type", "ACCEPT", .replacement, differences[1]);
    try expect_text("log_destination", other_arn, .replacement, differences[2]);
    try testing.expectEqual(60, differences[3].actual.number);
    const group_differences = self.differences(group_log_index);
    try testing.expectEqual(2, group_differences.len);
    try expect_text("log_group_name", "other", .replacement, group_differences[0]);
    try expect_text("deliver_logs_permission", "arn:aws:iam::111122223333:role/Other", .replacement, group_differences[1]);
}

test "a flow log with another kind of destination" {
    const self, const ids = try start();
    defer self.end();
    const session = self.client.virginia;
    try change_xml(session, ids.bucket_log, group_log_xml, .{ ids.vpc, "web", role_arn });
    try change_xml(session, ids.group_log, bucket_log_xml, .{ ids.subnet, "REJECT", bucket_arn, 60 });
    try self.compare();
    for ([_]usize{ bucket_log_index, group_log_index }) |index| {
        var has_none = false;
        for (self.differences(index)) |difference| has_none = has_none or difference.actual == .none;
        try testing.expect(has_none);
    }
}

test "resources that no file declares" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    _ = try make_all(self.client.virginia);
    try self.compare();
    // The subnet, the DHCP options, the ACL and the two flow logs.
    try testing.expectEqual(5, self.comparison.undeclared.items.len);
}
