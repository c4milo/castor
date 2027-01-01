//! Compares declared snapshots, AMIs, and the instances that start from them, with those of the fake EC2.
const std = @import("std");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");
const Reader = @import("image_files.zig").Reader;

const Difference = castor.comparison.Difference;
const expect_missing = support.expect_missing;
const expect_text = support.expect_text;
const make_connection = support.make_connection;
const Test = support.Test;
const testing = std.testing;

/// The positions of the resources in the files.
const snapshot_index = 3;
const image_index = 4;
const instance_index = 5;

const source = support.vpc_source ++
    \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\group = aws.security_group(name = "web", vpc = web, description = "Test", ingress = [], egress = [])
    \\files = oci_image(name = "web", files = {"/bin/web": "web"}, architecture = "arm64", entrypoint = ["/bin/web"])
    \\snapshot = aws.ebs_snapshot(name = "web", region = region, disk_image = disk_image(name = "web", image = files, kernel = "kernel"))
    \\image = aws.image(name = "web", snapshot = snapshot)
    \\aws.instance(name = "server", subnet = subnet, image = image, instance_type = "m7g.large", security_groups = [group])
    \\
;

fn start(reader: *Reader) !*Test {
    return Test.start_with(source, .{ .file_reader = reader.file_reader() });
}

/// The name that castor expects at AWS.
fn ami_name(self: *const Test) castor.AmiName {
    const resources = &self.configuration.resources;
    return resources.entries.items[image_index].resource.@"aws.image".computed_text(resources);
}

fn make_image(session: *fake.Session, name: []const u8, state: []const u8) ![]const u8 {
    return make_connection(session, .image, "web", "<name>{s}</name><imageState>{s}</imageState>", .{ name, state });
}

fn make_snapshot(session: *fake.Session, description: []const u8, state: []const u8) ![]const u8 {
    return make_connection(session, .snapshot, "web", "<description>{s}</description><status>{s}</status>", .{ description, state });
}

fn make_instance(session: *fake.Session, image_id: []const u8) !void {
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const group_id = try support.make_group(session, vpc_id, "web", "Test", &support.named("web"));
    const instance_id = try support.make_instance(session, try support.make_subnet(session, vpc_id), &.{group_id});
    session.service.instances[support.place_of(session, instance_id)].image_id = .from(image_id);
}

fn find_image_difference(self: *const Test) ?Difference {
    for (self.differences(instance_index)) |difference| {
        if (std.mem.eql(u8, difference.field, "image")) return difference;
    }
    return null;
}

test "AWS has the AMI that the file declares, and an instance of it" {
    for ([_][]const u8{ "available", "pending", "disabled" }) |state| {
        var reader: Reader = .{};
        const self = try start(&reader);
        defer self.end();
        const session = self.client.virginia;
        const image_id = try make_image(session, ami_name(self).slice(), state);
        try make_instance(session, image_id);
        try self.compare();
        try testing.expectEqualStrings(image_id, self.states()[image_index].found.id.?);
        try testing.expectEqualDeep(&[_]Difference{}, self.differences(image_index));
        try testing.expectEqual(null, find_image_difference(self));
    }
}

test "an empty account, and one with an AMI that failed" {
    for ([_]?[]const u8{ null, "failed", "invalid", "error", "deregistered" }) |state| {
        var reader: Reader = .{};
        const self = try start(&reader);
        defer self.end();
        if (state) |text| _ = try make_image(self.client.virginia, ami_name(self).slice(), text);
        try self.compare();
        try expect_missing(self, image_index);
    }
}

test "an AMI with another disk, and an instance of another AMI" {
    var reader: Reader = .{};
    const self = try start(&reader);
    defer self.end();
    const session = self.client.virginia;
    const old_name = "web-" ++ "0" ** 64;
    _ = try make_image(session, old_name, "available");
    try make_instance(session, "ami-1");
    try self.compare();
    try testing.expectEqual(1, self.differences(image_index).len);
    try expect_text("ami_name", old_name, .replacement, self.differences(image_index)[0]);
    try expect_text("image", "ami-1", .replacement, find_image_difference(self).?);
}

test "an AMI that lost the tag castor:name" {
    var reader: Reader = .{};
    const self = try start(&reader);
    defer self.end();
    const image = self.client.virginia.service.add(.image).?;
    var buffer: [256]u8 = undefined;
    image.xml = .from(try std.fmt.bufPrint(&buffer, "<name>{s}</name><imageState>available</imageState>", .{ami_name(self).slice()}));
    try testing.expect(image.set_tag("castor:project", "shop"));
    try self.compare();
    try testing.expectEqual(1, self.differences(image_index).len);
    try testing.expectEqualStrings("castor:name", self.differences(image_index)[0].field);
}

test "the new AMI and the old one both have the tag" {
    var reader: Reader = .{};
    const self = try start(&reader);
    defer self.end();
    const session = self.client.virginia;
    _ = try make_image(session, "web-" ++ "0" ** 64, "available");
    _ = try make_image(session, ami_name(self).slice(), "available");
    try testing.expectError(error.SameNameTwice, self.compare());
    try testing.expectEqual(image_index, self.comparison.same_name.?.index);
}

/// The digest of another disk.
const old_description = "sha256:" ++ "0" ** 64;

test "AWS has the snapshot that the file declares, or one with another disk, or one that failed" {
    for ([_][]const u8{ "completed", "pending" }) |state| {
        var reader: Reader = .{};
        const self = try start(&reader);
        defer self.end();
        const resources = &self.configuration.resources;
        const description = resources.entries.items[snapshot_index].resource.@"aws.ebs_snapshot".computed_text(resources);
        const snapshot_id = try make_snapshot(self.client.virginia, description.slice(), state);
        try self.compare();
        try testing.expectEqualStrings(snapshot_id, self.states()[snapshot_index].found.id.?);
        try testing.expectEqualDeep(&[_]Difference{}, self.differences(snapshot_index));
    }
    var reader: Reader = .{};
    const self = try start(&reader);
    defer self.end();
    const failed_id = try make_snapshot(self.client.virginia, old_description, "error");
    try self.compare();
    try expect_missing(self, snapshot_index);
    try support.change_xml(self.client.virginia, failed_id, "<description>{s}</description><status>completed</status>", .{old_description});
    self.comparison.clear();
    try self.compare();
    try testing.expectEqual(1, self.differences(snapshot_index).len);
    try expect_text("description", old_description, .replacement, self.differences(snapshot_index)[0]);
}

test "castor skips the backups of a volume, which have the tags of the volume" {
    var reader: Reader = .{};
    const self = try start(&reader);
    defer self.end();
    const session = self.client.virginia;
    for ([_][]const u8{ "web", "db" }) |name| {
        _ = try make_connection(session, .snapshot, name, "<description>This snapshot is created by the AWS Backup service.</description><status>completed</status>", .{});
        _ = try make_connection(session, .snapshot, name, "<status>completed</status>", .{});
    }
    try self.compare();
    try expect_missing(self, snapshot_index);
    try testing.expectEqual(0, self.comparison.undeclared.items.len);
    const snapshot_id = try make_snapshot(session, old_description, "completed");
    self.comparison.clear();
    try self.compare();
    try testing.expectEqualStrings(snapshot_id, self.states()[snapshot_index].found.id.?);
}

test "castor skips the AMIs that AWS Backup makes of an instance, which have the tags of the instance" {
    var reader: Reader = .{};
    const self = try start(&reader);
    defer self.end();
    const session = self.client.virginia;
    for ([_][]const u8{ "web", "server" }) |name| {
        for ([_][]const u8{ "AwsBackup_i-0123456789abcdef0_cb0c8a4e-0f4a-4d0c-9d55-2f1c0f6f1a11", "backup" }) |backup_name| {
            _ = try make_connection(session, .image, name, "<name>{s}</name><imageState>available</imageState>", .{backup_name});
        }
        _ = try make_connection(session, .image, name, "<imageState>available</imageState>", .{});
    }
    try self.compare();
    try expect_missing(self, image_index);
    try testing.expectEqual(0, self.comparison.undeclared.items.len);
    const image_id = try make_image(session, ami_name(self).slice(), "available");
    self.comparison.clear();
    try self.compare();
    try testing.expectEqualStrings(image_id, self.states()[image_index].found.id.?);
}
