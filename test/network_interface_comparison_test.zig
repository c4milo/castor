//! Compares declared network interfaces, their attachments and their elastic IPs with those of the fake EC2.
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
const interface_index = 6;
const attachment_index = 7;
const address_index = 8;
const association_index = 9;

const network_source = support.vpc_source ++
    \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\gateway = aws.internet_gateway(name = "web", region = region)
    \\aws.vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
    \\group = aws.security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [])
    \\server = aws.instance(name = "server", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
    \\
;

const source = network_source ++
    \\router = aws.network_interface(name = "router", subnet = subnet, security_groups = [group], description = "Router", private_ip_address = "10.0.0.10", source_dest_check = False)
    \\aws.network_interface_attachment(network_interface = router, instance = server, device_index = 1)
    \\address = aws.eip(name = "web", region = region)
    \\aws.eip_association(eip = address, network_interface = router)
    \\
;

/// The IDs of what the test made at the fake EC2.
const Ids = struct { vpc: []const u8, subnet: []const u8, group: []const u8, instance: []const u8, interface: []const u8, address: []const u8 };

/// Makes the instance, the interface and the address of `source`, and connects none of them.
fn make_interface(session: *fake.Session) !Ids {
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const subnet_id = try support.make_subnet(session, vpc_id);
    const group_id = try support.make_group(session, vpc_id, "server", "Test", &named("server"));
    const instance_id = try support.make_instance(session, subnet_id, &.{group_id});
    const output = try session.call(ec2.CreateNetworkInterface{ .subnet_id = subnet_id, .groups = &.{group_id}, .description = "Router", .private_ip_address = "10.0.0.10", .client_token = "token", .tag_specifications = &.{.{ .resource_type = .@"network-interface", .tags = &named("router") }} });
    const interface_id = lasting(session, output.network_interface.network_interface_id);
    session.service.network_interfaces[place_of(session, interface_id)].source_dest_check = false;
    return .{ .vpc = vpc_id, .subnet = subnet_id, .group = group_id, .instance = instance_id, .interface = interface_id, .address = try support.make_address(session) };
}

fn attach(session: *fake.Session, interface_id: []const u8, instance_id: []const u8) !void {
    const output = try session.call(ec2.AttachNetworkInterface{ .network_interface_id = interface_id, .instance_id = instance_id, .device_index = 1 });
    try testing.expectEqualStrings("eni-attach-1", output.attachment_id);
    session.service.network_interfaces[place_of(session, interface_id)].delete_on_termination = true;
}

fn give_address(session: *fake.Session, ids: Ids) !void {
    _ = try session.call(ec2.AssociateAddress{ .allocation_id = ids.address, .target = .{ .network_interface_id = ids.interface }, .allow_reassociation = false });
}

test "AWS has what the file declares" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_interface(session);
    try attach(session, ids.interface, ids.instance);
    try give_address(session, ids);
    try self.compare();
    for (self.states()[interface_index..], [_][]const u8{ ids.interface, "eni-attach-1", ids.address, "eipassoc-1" }) |state, id| {
        try testing.expectEqualDeep(&[_]Difference{}, state.found.differences);
        try testing.expectEqualStrings(id, state.found.id.?);
    }
}

test "an empty account" {
    const self = try Test.start(source);
    defer self.end();
    try self.compare();
    for (interface_index..association_index + 1) |index| try expect_missing(self, index);
}

test "an interface without an instance and without an address" {
    const self = try Test.start(source);
    defer self.end();
    _ = try make_interface(self.client.virginia);
    try self.compare();
    try testing.expectEqual(0, self.differences(interface_index).len);
    try testing.expectEqual(0, self.differences(address_index).len);
    try expect_missing(self, attachment_index);
    try expect_missing(self, association_index);
}

test "each field of an interface" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_interface(session);
    const other_subnet = lasting(session, (try session.call(ec2.CreateSubnet{ .vpc_id = ids.vpc, .cidr_block = "10.0.1.0/24", .availability_zone = "us-east-1a" })).subnet.subnet_id);
    session.service.find(ids.interface).?.description = .from("By hand");
    try session.call(ec2.CreateTags{ .resources = &.{ids.interface}, .tags = &.{.{ .key = "team", .value = "web" }} });
    const interface = &session.service.network_interfaces[place_of(session, ids.interface)];
    interface.subnet = place_of(session, other_subnet);
    interface.private_ip_address = .from("10.0.1.7");
    interface.source_dest_check = true;
    interface.security_groups[0] = .from("sg-by-hand");
    try self.compare();
    const differences = self.differences(interface_index);
    try testing.expectEqual(6, differences.len);
    try expect_text("subnet", other_subnet, .replacement, differences[0]);
    try testing.expectEqualDeep(Difference{ .field = "security_groups", .actual = .{ .ids = &.{"sg-by-hand"} }, .change = .in_place }, differences[1]);
    try expect_text("description", "By hand", .in_place, differences[2]);
    try expect_text("private_ip_address", "10.0.1.7", .replacement, differences[3]);
    try testing.expectEqualDeep(Difference{ .field = "source_dest_check", .actual = .{ .boolean = true }, .change = .in_place }, differences[4]);
    try testing.expectEqualStrings("tags", differences[5].field);
}

test "an address that AWS chose" {
    const self = try Test.start(network_source ++ "aws.network_interface(name = \"router\", subnet = subnet, security_groups = [group], source_dest_check = False)");
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_interface(session);
    session.service.find(ids.interface).?.description = .from("");
    try self.compare();
    try testing.expectEqual(0, self.differences(interface_index).len);
}

test "each field of an attachment" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_interface(session);
    const other_instance = try support.make_other_instance(session, ids.subnet, ids.group);
    try attach(session, ids.interface, other_instance);
    const interface = &session.service.network_interfaces[place_of(session, ids.interface)];
    interface.device_index = 2;
    interface.delete_on_termination = false;
    try self.compare();
    const differences = self.differences(attachment_index);
    try testing.expectEqual(3, differences.len);
    try expect_text("instance", other_instance, .replacement, differences[0]);
    try testing.expectEqualDeep(&[_]Difference{
        .{ .field = "device_index", .actual = .{ .number = 2 }, .change = .replacement },
        .{ .field = "delete_on_termination", .actual = .{ .boolean = false }, .change = .in_place },
    }, differences[1..]);
}

test "the states of an attachment" {
    const Case = struct { []const u8, bool };
    for ([_]Case{ .{ "attaching", true }, .{ "detaching", false }, .{ "detached", false } }) |case| {
        const self = try Test.start(source);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_interface(session);
        try attach(session, ids.interface, ids.instance);
        session.service.network_interfaces[place_of(session, ids.interface)].attachment_status = case[0];
        try self.compare();
        try testing.expectEqual(case[1], self.states()[attachment_index] == .found);
    }
}

test "an address of another interface" {
    const self = try Test.start(source);
    defer self.end();
    const session = self.client.virginia;
    const ids = try make_interface(session);
    _ = try session.call(ec2.AssociateAddress{ .allocation_id = ids.address, .target = .{ .instance_id = ids.instance }, .allow_reassociation = false });
    try self.compare();
    try testing.expectEqual(0, self.differences(address_index).len);
    try testing.expectEqual(1, self.differences(association_index).len);
    try expect_text("network_interface", "eni-first", .in_place, self.differences(association_index)[0]);
}

test "an address on an interface, without an association in the file" {
    // The interface has an instance or not, and the file gives the address to that instance or to nothing.
    for ([_][]const u8{ "", ", instance = server" }) |argument| for ([_]bool{ true, false }) |is_attached| {
        const text = try std.mem.concat(testing.allocator, u8, &.{ network_source, "aws.network_interface(name = \"router\", subnet = subnet, security_groups = [group])\naws.eip(name = \"web\", region = region", argument, ")\n" });
        defer testing.allocator.free(text);
        const self = try Test.start(text);
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_interface(session);
        if (is_attached) try attach(session, ids.interface, ids.instance);
        try give_address(session, ids);
        try self.compare();
        try testing.expectEqual(1, self.differences(interface_index + 1).len);
        try expect_text("instance", ids.interface, .in_place, self.differences(interface_index + 1)[0]);
    };
}

test "an address on the first interface of its instance, or on one that no file declares" {
    for ([_]bool{ true, false }) |is_first| {
        const self = try Test.start(network_source ++ "aws.eip(name = \"web\", region = region, instance = server)\n");
        defer self.end();
        const session = self.client.virginia;
        const ids = try make_interface(session);
        try attach(session, ids.interface, ids.instance);
        if (is_first) {
            _ = try session.call(ec2.AssociateAddress{ .allocation_id = ids.address, .target = .{ .instance_id = ids.instance }, .allow_reassociation = false });
        } else try give_address(session, ids);
        try self.compare();
        const differences = self.differences(interface_index);
        try testing.expectEqual(@intFromBool(!is_first), differences.len);
        if (!is_first) try expect_text("instance", ids.interface, .in_place, differences[0]);
    }
}
