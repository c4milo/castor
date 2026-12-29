//! Compares declared volumes and their attachments with those of the fake EC2.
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

/// The positions of the resources in `source`.
const volume_index = 4;
const attachment_index = 5;

const source = support.vpc_source ++
    \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\server_group = aws_security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [])
    \\server = aws_instance(name = "server", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [server_group])
    \\data = aws_volume(name = "data", region = region, availability_zone = "us-east-1a", size = 100)
    \\aws_volume_attachment(volume = data, instance = server, device = "/dev/sdf")
    \\
;

/// The IDs of what the test made at the fake EC2.
const Ids = struct { subnet: []const u8, group: []const u8, instance: []const u8, volume: []const u8 };

/// Makes the instance and the volume of `source`, without the attachment.
fn make_volume(session: *fake.Session) !Ids {
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const subnet_id = try support.make_subnet(session, vpc_id);
    const group_id = try support.make_group(session, vpc_id, "server", "Test", &named("server"));
    const instance_id = try support.make_instance(session, subnet_id, &.{group_id});
    return .{ .subnet = subnet_id, .group = group_id, .instance = instance_id, .volume = try make_gp3_volume(session, 100, &named("data")) };
}

fn make_gp3_volume(session: *fake.Session, size: i32, tags: []const ec2.Tag) ![]const u8 {
    const output = try session.call(ec2.CreateVolume{ .availability_zone = "us-east-1a", .size = size, .volume_type = .gp3, .encrypted = true, .client_token = "token", .tag_specifications = &.{.{ .resource_type = .volume, .tags = tags }} });
    return lasting(session, output.volume_id);
}

fn attach(session: *fake.Session, volume_id: []const u8, instance_id: []const u8, device: []const u8) !void {
    _ = try session.call(ec2.AttachVolume{ .volume_id = volume_id, .instance_id = instance_id, .device = device });
}

fn make_other_instance(session: *fake.Session, ids: Ids) ![]const u8 {
    const instance_id = try support.make_instance(session, ids.subnet, &.{ids.group});
    try session.call(ec2.CreateTags{ .resources = &.{instance_id}, .tags = &.{.{ .key = "castor:name", .value = "other" }} });
    return instance_id;
}

test "AWS has what the file declares" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_volume(session);
    try attach(session, ids.volume, ids.instance, "/dev/sdf");
    try self.compare();
    try testing.expectEqualDeep(&[_]Difference{}, self.differences(volume_index));
    try testing.expectEqualDeep(&[_]Difference{}, self.differences(attachment_index));
    try testing.expectEqualStrings(ids.volume, self.states()[volume_index].found.id.?);
    try testing.expectEqual(null, self.states()[attachment_index].found.id);
}

test "an empty account" {
    const self = try Test.start(source);
    defer self.end();
    try self.compare();
    try expect_missing(self, volume_index);
    try expect_missing(self, attachment_index);
}

test "each field of a volume" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_volume(session);
    session.service.find(ids.volume).?.availability_zone = .from("us-east-1b");
    session.service.volumes[place_of(session, ids.volume)] = .{ .size = 80, .type = .from("gp2"), .iops = 240, .throughput = null, .encrypted = false };
    try self.compare();
    const differences = self.differences(volume_index);
    try testing.expectEqual(6, differences.len);
    try expect_text("availability_zone", "us-east-1b", .replacement, differences[0]);
    try testing.expectEqualDeep(Difference{ .field = "size", .actual = .{ .number = 80 }, .change = .in_place }, differences[1]);
    try expect_text("volume_type", "gp2", .in_place, differences[2]);
    try testing.expectEqualDeep(&[_]Difference{
        .{ .field = "iops", .actual = .{ .number = 240 }, .change = .in_place },
        .{ .field = "throughput", .actual = .none, .change = .in_place },
        .{ .field = "encrypted", .actual = .{ .boolean = false }, .change = .replacement },
    }, differences[3..]);
}

test "a volume that is larger than the declared one" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_volume(session);
    session.service.volumes[place_of(session, ids.volume)].size = 101;
    try self.compare();
    try testing.expectEqualDeep(&[_]Difference{.{ .field = "size", .actual = .{ .number = 101 }, .change = .replacement }}, self.differences(volume_index));
}

test "the performance of each volume type" {
    const Case = struct { arguments: []const u8, volume_type: ec2.VolumeType, iops: ?i32 = null, throughput: ?i32 = null, differences: usize };
    inline for ([_]Case{
        .{ .arguments = "volume_type = \"gp3\", iops = 4000, throughput = 250", .volume_type = .gp3, .iops = 4000, .throughput = 250, .differences = 0 },
        .{ .arguments = "volume_type = \"gp3\", iops = 4000, throughput = 250", .volume_type = .gp3, .differences = 2 },
        .{ .arguments = "volume_type = \"gp3\"", .volume_type = .gp3, .iops = 4000, .throughput = 250, .differences = 2 },
        .{ .arguments = "volume_type = \"io2\", iops = 500", .volume_type = .io2, .iops = 500, .differences = 0 },
        .{ .arguments = "volume_type = \"gp2\"", .volume_type = .gp2, .differences = 0 },
    }) |case| {
        const self = try Test.start(support.vpc_source ++ "aws_volume(name = \"data\", region = region, availability_zone = \"us-east-1a\", size = 100, " ++ case.arguments ++ ")");
        defer self.end();
        _ = try self.client.virginia.call(ec2.CreateVolume{ .availability_zone = "us-east-1a", .size = 100, .volume_type = case.volume_type, .iops = case.iops, .throughput = case.throughput, .encrypted = true, .client_token = "token", .tag_specifications = &.{.{ .resource_type = .volume, .tags = &named("data") }} });
        try self.compare();
        try testing.expectEqual(case.differences, self.differences(1).len);
    }
}

test "a volume with another instance and another device" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_volume(session);
    const other_instance = try make_other_instance(session, ids);
    try attach(session, ids.volume, other_instance, "/dev/sdg");
    try self.compare();
    try testing.expectEqual(2, self.differences(attachment_index).len);
    try expect_text("instance", other_instance, .replacement, self.differences(attachment_index)[0]);
    try expect_text("device", "/dev/sdg", .replacement, self.differences(attachment_index)[1]);
}

test "a volume without an instance, and the states of an attachment" {
    const Case = struct { ?[]const u8, bool };
    for ([_]Case{ .{ null, false }, .{ "attaching", true }, .{ "busy", false }, .{ "detaching", false }, .{ "detached", false } }) |case| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_volume(session);
        if (case[0]) |state| {
            try attach(session, ids.volume, ids.instance, "/dev/sdf");
            session.service.volumes[place_of(session, ids.volume)].attachment_state = state;
        }
        try self.compare();
        try testing.expectEqual(0, self.differences(volume_index).len);
        try testing.expectEqual(case[1], self.states()[attachment_index] == .found);
    }
}

test "two volumes of one instance" {
    const self = try Test.start(source ++
        \\logs = aws_volume(name = "logs", region = region, availability_zone = "us-east-1a", size = 10)
        \\aws_volume_attachment(volume = logs, instance = server, device = "/dev/sdg")
    );
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_volume(session);
    try attach(session, ids.volume, ids.instance, "/dev/sdf");
    try attach(session, try make_gp3_volume(session, 10, &named("logs")), ids.instance, "/dev/sdg");
    try self.compare();
    for (self.states()[volume_index..]) |state| try testing.expectEqual(0, state.found.differences.len);
}

test "a volume that two instances have" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_volume(session);
    const other_instance = try make_other_instance(session, ids);
    try attach(session, ids.volume, ids.instance, "/dev/sdf");
    session.service.volumes[place_of(session, ids.volume)].other_instance = place_of(session, other_instance);
    try self.compare();
    try testing.expectEqual(0, self.differences(attachment_index).len);
}

test "a volume that failed, and a new one" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_volume(session);
    try attach(session, ids.volume, ids.instance, "/dev/sdf");
    session.service.find(ids.volume).?.state = "error";
    const new_volume = try make_gp3_volume(session, 100, &named("data"));
    try self.compare();
    try testing.expectEqualStrings(new_volume, self.states()[volume_index].found.id.?);
    // Only the failed volume has the attachment.
    try expect_missing(self, attachment_index);
}
