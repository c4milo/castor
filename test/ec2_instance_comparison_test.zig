//! Compares declared instances and elastic IPs with those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const Difference = castor.comparison.Difference;
const ec2 = aws.ec2;
const expect_missing = support.expect_missing;
const expect_text = support.expect_text;
const lasting = support.lasting;
const named = support.named;
const place_of = support.place_of;
const Test = support.Test;
const testing = std.testing;

/// The positions of the resources in the files.
const instance_index = 8;
const address_index = 9;

const network_source = support.vpc_source ++
    \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\gateway = aws.internet_gateway(name = "web", region = region)
    \\aws.vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
    \\proxy = aws.security_group(name = "proxy", vpc = web, description = "Test", ingress = [], egress = [])
    \\monitored = aws.security_group(name = "monitored", vpc = web, description = "Test", ingress = [], egress = [])
    \\role = aws.iam_role(name = "Server", account = production, assume_role_policy = [Statement(actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")])
    \\profile = aws.iam_instance_profile(name = "Server", role = role)
    \\
;

const source = network_source ++
    \\server = aws.instance(name = "server", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large",
    \\    security_groups = [proxy, monitored], iam_instance_profile = profile, user_data = "#!/bin/sh\necho hi", disable_api_termination = True)
    \\aws.eip(name = "web", region = region, instance = server)
    \\
;

/// As `source`, with only what an instance needs, and an address without an instance.
const plain_source = network_source ++
    \\aws.instance(name = "server", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [proxy])
    \\aws.eip(name = "web", region = region)
    \\
;

/// The IDs of what the test made at the fake EC2.
const Ids = struct { vpc: []const u8, subnet: []const u8, proxy: []const u8, monitored: []const u8, instance: []const u8, address: []const u8 };

/// Makes the network, the groups, the instance and the address of `source`, but does not give the address to the instance.
/// The instance has its groups in another order than the file.
fn make_server(session: *fake.Session) !Ids {
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const subnet_id = try support.make_subnet(session, vpc_id);
    const proxy = try support.make_group(session, vpc_id, "proxy", "Test", &named("proxy"));
    const monitored = try support.make_group(session, vpc_id, "monitored", "Test", &named("monitored"));
    const instance_id = try support.make_instance(session, subnet_id, &.{ monitored, proxy });
    return .{ .vpc = vpc_id, .subnet = subnet_id, .proxy = proxy, .monitored = monitored, .instance = instance_id, .address = try support.make_address(session) };
}

fn give_address(session: *fake.Session, address_id: []const u8, instance_id: []const u8) !void {
    _ = try session.call(ec2.AssociateAddress{ .allocation_id = address_id, .target = .{ .instance_id = instance_id }, .allow_reassociation = false });
}

test "AWS has what the file declares" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_server(session);
    try give_address(session, ids.address, ids.instance);
    try self.compare();
    try testing.expectEqualDeep(&[_]Difference{}, self.differences(instance_index));
    try testing.expectEqualDeep(&[_]Difference{}, self.differences(address_index));
    try testing.expectEqualStrings(ids.instance, self.states()[instance_index].found.id.?);
    try testing.expectEqualStrings(ids.address, self.states()[address_index].found.id.?);
}

test "castor compares the real text of masked user data" {
    const user_data = "user_data = \"#!/bin/sh\\necho hi\"";
    const before, const after = comptime std.mem.cut(u8, source, user_data).?;
    const Case = struct { source: []const u8, is_same: bool };
    for ([_]Case{
        .{ .source = before ++ "user_data = mask(\"#!/bin/sh\\necho hi\")" ++ after, .is_same = true },
        .{ .source = before ++ "user_data = mask(\"#!/bin/sh\\necho hunter2\")" ++ after, .is_same = false },
    }) |case| {
        const self = try Test.start(case.source);
        defer self.end();
        _ = try make_server(self.client.virginia);
        try self.compare();
        const differences = self.differences(instance_index);
        try testing.expectEqual(@intFromBool(!case.is_same), differences.len);
        if (!case.is_same) try testing.expectEqualStrings("user_data", differences[0].field);
    }
}

test "an empty account" {
    const self = try Test.start(source);
    defer self.end();
    try self.compare();
    try expect_missing(self, instance_index);
    try expect_missing(self, address_index);
}

test "each field of an instance" {
    const self = try Test.start(plain_source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_server(session);
    const other_subnet = lasting(session, (try session.call(ec2.CreateSubnet{ .vpc_id = ids.vpc, .cidr_block = "10.0.1.0/24", .availability_zone = "us-east-1a" })).subnet.subnet_id);
    const instance = &session.service.instances[place_of(session, ids.instance)];
    instance.subnet = place_of(session, other_subnet);
    instance.image_id = .from("ami-1");
    instance.type = .from("m7a.xlarge");
    try self.compare();
    const differences = self.differences(instance_index);
    try testing.expectEqual(7, differences.len);
    try expect_text("subnet", other_subnet, .replacement, differences[0]);
    try expect_text("image_id", "ami-1", .replacement, differences[1]);
    try expect_text("instance_type", "m7a.xlarge", .while_stopped, differences[2]);
    try testing.expectEqualDeep(Difference{ .field = "security_groups", .actual = .{ .ids = &.{ ids.monitored, ids.proxy } }, .change = .in_place }, differences[3]);
    try expect_text("iam_instance_profile", "arn:aws:iam::111122223333:instance-profile/Server", .in_place, differences[4]);
    try testing.expectEqualDeep(Difference{ .field = "user_data", .actual = .{ .base64 = "IyEvYmluL3NoCmVjaG8gaGk=" }, .change = .while_stopped }, differences[5]);
    try testing.expectEqualDeep(Difference{ .field = "disable_api_termination", .actual = .{ .boolean = true }, .change = .in_place }, differences[6]);
}

test "an instance without a profile, user data and protection from termination" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const instance = &session.service.instances[place_of(session, (try make_server(session)).instance)];
    instance.profile_arn = null;
    instance.user_data = null;
    instance.disable_api_termination = false;
    try self.compare();
    try testing.expectEqualDeep(&[_]Difference{
        .{ .field = "iam_instance_profile", .actual = .none, .change = .in_place },
        .{ .field = "user_data", .actual = .{ .base64 = "" }, .change = .while_stopped },
        .{ .field = "disable_api_termination", .actual = .{ .boolean = false }, .change = .in_place },
    }, self.differences(instance_index));
}

test "the security groups of an instance" {
    const counts = [_]usize{ 1, 2, 3 };
    for (counts) |count| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_server(session);
        // One declared group, one more that is not declared, and then the other declared one.
        const instance = &session.service.instances[place_of(session, ids.instance)];
        instance.security_groups[0..3].* = .{ .from(ids.proxy), .from("sg-by-hand"), .from(ids.monitored) };
        instance.security_groups_len = count;
        try self.compare();
        try testing.expectEqual(1, self.differences(instance_index).len);
        try testing.expectEqual(count, self.differences(instance_index)[0].actual.ids.len);
        try testing.expectEqualStrings(ids.proxy, self.differences(instance_index)[0].actual.ids[0]);
    }
}

test "the name of an instance profile" {
    const Case = struct { arn: []const u8, is_same: bool };
    for ([_]Case{
        .{ .arn = "arn:aws:iam::111122223333:instance-profile/path/server", .is_same = true },
        .{ .arn = "arn:aws:iam::111122223333:instance-profile/server/other", .is_same = false },
        .{ .arn = "arn:aws:iam::111122223333:instance-profile/web-server", .is_same = false },
    }) |case| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        session.service.instances[place_of(session, (try make_server(session)).instance)].profile_arn = .from(case.arn);
        try self.compare();
        try testing.expectEqual(case.is_same, self.differences(instance_index).len == 0);
        if (!case.is_same) try expect_text("iam_instance_profile", case.arn, .in_place, self.differences(instance_index)[0]);
    }
}

test "an instance that AWS terminates, and a new one" {
    for ([_][]const u8{ "shutting-down", "terminated" }) |state| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_server(session);
        session.service.find(ids.instance).?.state = state;
        const new_instance = try support.make_instance(session, ids.subnet, &.{ ids.proxy, ids.monitored });
        session.service.find(new_instance).?.state = "stopped";
        try self.compare();
        try testing.expectEqualStrings(new_instance, self.states()[instance_index].found.id.?);
    }
}

test "an address that its declared instance does not have yet" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    _ = try make_server(session);
    try self.compare();
    try testing.expectEqualDeep(&[_]Difference{.{ .field = "instance", .actual = .none, .change = .in_place }}, self.differences(address_index));
}

test "an address of another instance" {
    // The second file declares no instance for the address.
    for ([_][]const u8{ source, plain_source }) |text| {
        const self = try Test.start(text);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_server(session);
        const other_instance = lasting(session, (try session.call(ec2.RunInstances{ .image_id = "ami-1", .instance_type = "m7a.large", .min_count = 1, .max_count = 1, .subnet_id = ids.subnet, .security_group_ids = &.{ids.proxy}, .metadata_options = .{ .http_tokens = .required }, .client_token = "token" })).instances[0].instance_id);
        try give_address(session, ids.address, other_instance);
        try self.compare();
        try testing.expectEqual(1, self.differences(address_index).len);
        try expect_text("instance", other_instance, .in_place, self.differences(address_index)[0]);
    }
}

test "an instance without user data" {
    for ([_]bool{ true, false }) |has_empty_user_data| {
        const self = try Test.start(plain_source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_server(session);
        const instance = &session.service.instances[place_of(session, ids.instance)];
        instance.user_data = null;
        instance.has_empty_user_data = has_empty_user_data;
        try self.compare();
        for (self.differences(instance_index)) |difference| try testing.expect(!std.mem.eql(u8, difference.field, "user_data"));
    }
}

test "an address for which the file declares no instance" {
    const self = try Test.start(plain_source);
    defer self.end();
    _ = try make_server(self.client.virginia);
    try self.compare();
    try testing.expectEqual(0, self.differences(address_index).len);
}
