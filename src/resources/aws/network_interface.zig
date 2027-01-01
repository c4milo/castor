//! Elastic network interfaces: `aws.network_interface`, `aws.network_interface_attachment` and `aws.eip_association`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const dique = @import("dique");
const ec2_instance = @import("ec2_instance.zig");
const ipv4_block = @import("../ipv4_block.zig");
const limits = @import("../../limits.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");
const security_group = @import("security_group.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// AWS keeps the first four addresses of a subnet, and the last one.
const first_free_address = 4;

/// AWS::EC2::NetworkInterface
pub const NetworkInterface = struct {
    name: []const u8,
    subnet: Handle(network.Subnet),
    security_groups: []const Handle(security_group.SecurityGroup),
    description: ?[]const u8 = null,
    /// Without it, AWS chooses a free address of the subnet.
    private_ip_address: ?[]const u8 = null,
    /// An instance that sends on the traffic of others, such as a router, needs `False`.
    source_dest_check: bool = true,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        // AWS would use the default group of the VPC, which no file shows.
        .security_groups = Rule{ .non_empty = "a network interface needs a security group" },
        .description = Rule{ .text = .{ .characters_max = limits.network_interface_description_characters_max } },
        .private_ip_address = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "subnet";

    pub fn check(interface: NetworkInterface, scope: Scope) Error!void {
        try checks.check_list_in_vpc(scope, interface, "security_groups", interface.security_groups);
        const address = interface.private_ip_address orelse return;
        try check_private_address(scope, interface.subnet, address);
        var interfaces = scope.resources.all(NetworkInterface);
        while (interfaces.next()) |other| {
            if (other.subnet.index != interface.subnet.index) continue;
            if (std.mem.eql(u8, other.private_ip_address orelse continue, address)) return scope.refuse("private_ip_address", "{s} is the address of the network interface {s}", .{ address, other.name });
        }
        if (data_source.position_of(interface.subnet)) |position| try scope.leave_unchecked("private_ip_address", position, "network_interface", .not_read);
    }
};

fn check_private_address(scope: Scope, subnet: Handle(network.Subnet), text: []const u8) Error!void {
    const parameter = "private_ip_address";
    const address = ipv4_block.parse_address(text) orelse return scope.refuse(parameter, "\"{s}\" is not an IPv4 address such as 10.0.0.10", .{text});
    const block_text = try data_source.value_of(scope, parameter, subnet, "cidr_block") orelse return;
    const block = network.parse_checked(block_text);
    if (!block.contains(.{ .address = address, .prefix_length = 32 })) return scope.refuse(parameter, "{s} is outside {s}, the block of the subnet {s}", .{ text, block_text, scope.resources.get(subnet).name });
    if (address - block.address < first_free_address or address == block.last_address()) return scope.refuse(parameter, "AWS keeps {s}, because it is one of the first four addresses of the subnet, or the last one", .{text});
}

fn check_zones(scope: Scope, interface: NetworkInterface, instance: ec2_instance.Instance) Error!void {
    const zone = try data_source.value_of(scope, "network_interface", interface.subnet, "availability_zone") orelse return;
    const instance_zone = try data_source.value_of(scope, "instance", instance.subnet, "availability_zone") orelse return;
    if (!std.mem.eql(u8, zone, instance_zone)) return scope.refuse("instance", "{s} is in {s}, and the network interface {s} is in {s}", .{ instance.name, instance_zone, interface.name, zone });
}

/// AWS::EC2::NetworkInterfaceAttachment
pub const NetworkInterfaceAttachment = struct {
    network_interface: Handle(NetworkInterface),
    instance: Handle(ec2_instance.Instance),
    device_index: u32,
    /// Whether AWS deletes the network interface when it terminates the instance.
    delete_on_termination: bool = true,

    pub const rules = .{
        .device_index = Rule{ .range = limits.network_interface_device_index },
    };

    pub const key: Key = .{ .fields = &.{"network_interface"} };
    pub const parent = "network_interface";

    pub fn check(attachment: NetworkInterfaceAttachment, scope: Scope) Error!void {
        const interface = scope.resources.get(attachment.network_interface);
        const instance = scope.resources.get(attachment.instance);
        try checks.check_same_location(scope, attachment, "instance", attachment.instance);
        try check_zones(scope, interface, instance);
        if (attachment.device_index == 0) return scope.refuse("device_index", "0 is the network interface that AWS makes with the instance. Use 1 or more", .{});
        var attachments = scope.resources.all(NetworkInterfaceAttachment);
        while (attachments.next()) |other| {
            if (other.instance.index != attachment.instance.index or other.device_index != attachment.device_index) continue;
            const name = scope.resources.get(other.network_interface).name;
            scope.mistake.headline.print("The instance {s} has the network interface {s} at device_index {d} already", .{ instance.name, name, other.device_index });
            return scope.refuse("device_index", "{d} of {s} is the network interface {s} already", .{ other.device_index, instance.name, name });
        }
    }
};

/// AWS::EC2::EIPAssociation. For the first network interface of an instance, `aws.eip` has the argument `instance`.
pub const EipAssociation = struct {
    eip: Handle(ec2_instance.Eip),
    network_interface: Handle(NetworkInterface),

    pub const key: Key = .{ .fields = &.{"eip"} };
    pub const parent = "eip";

    pub fn check(association: EipAssociation, scope: Scope) Error!void {
        try ec2_instance.check_free_address(scope, "eip", association.eip);
        try checks.check_same_location(scope, association, "network_interface", association.network_interface);
        const interface = scope.resources.get(association.network_interface);
        try network.check_internet(scope, "network_interface", interface);
        try network.check_address_zone(scope, "network_interface", interface.subnet);
        // castor gives an interface one private address, and a private address has one elastic IP at most.
        var associations = scope.resources.all(EipAssociation);
        while (associations.next()) |other| {
            if (other.network_interface.index == association.network_interface.index) return scope.refuse("network_interface", "the network interface {s} has the address {s} already", .{ interface.name, scope.resources.get(other.eip).name });
        }
    }
};
