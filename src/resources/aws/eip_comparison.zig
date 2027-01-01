//! Compares the elastic IPs of ec2_instance.zig, and their associations of network_interface.zig, with those of AWS.
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const ec2_instance = @import("ec2_instance.zig");
const network_interface = @import("network_interface.zig");

const Differences = comparison.Differences;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    reader.set_missing(network_interface.EipAssociation);
    try reader.compare_tagged(Eip);
}

pub const Eip = struct {
    pub const Declared = ec2_instance.Eip;
    pub const Describe = aws.ec2.DescribeAddresses;
    pub const list = "addresses";
    pub const id = "allocation_id";
    pub const id_filter = "allocation-id";

    /// Compares only what has the address. When a NAT gateway, a load balancer or a network interface that no file declares has
    /// it, that is no difference here.
    pub fn compare(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        // `compare_parts` compares the network interface.
        if (has_association(reader, declared)) return;
        // `instance` stands for the first network interface of the instance, which no file declares.
        if (text_or_null(actual.network_interface_id)) |interface_id| {
            if (is_declared_interface(reader, interface_id)) return differences.check_id("instance", null, interface_id, .in_place);
        }
        const instance_id = text_or_null(actual.instance_id);
        const handle = declared.instance orelse {
            if (instance_id != null) try differences.check_id("instance", null, instance_id, .in_place);
            return;
        };
        const declared_id = reader.id_of(handle);
        if (instance_id != null and std.mem.eql(u8, declared_id orelse "", instance_id.?)) {
            const interface_id = text_or_null(actual.network_interface_id) orelse return error.IncompleteAnswer;
            if (!try is_first_interface(reader, declared, interface_id)) try differences.check_id("instance", null, interface_id, .in_place);
            return;
        }
        try differences.check_optional_id("instance", declared_id, instance_id, .in_place);
    }

    /// Compares the association that the files declare for the address.
    pub fn compare_parts(reader: anytype, index: usize, actual: anytype) !void {
        const interface_id = text_or_null(actual.network_interface_id) orelse return;
        const part = reader.part_of(network_interface.EipAssociation, index) orelse return;
        const differences = reader.comparison.new_differences();
        try differences.check_id("network_interface", reader.id_of(part.declared.network_interface), interface_id, .in_place);
        const association_id = try reader.comparison.copy(actual.association_id orelse return error.IncompleteAnswer);
        part.state.* = .{ .found = .{ .id = association_id, .differences = differences.all() } };
    }
};

/// Whether the files give the address to a network interface.
fn has_association(reader: anytype, declared: ec2_instance.Eip) bool {
    var associations = reader.resources.all(network_interface.EipAssociation);
    while (associations.next()) |association| {
        if (reader.resources.has_same_key(reader.resources.get(association.eip), declared)) return true;
    }
    return false;
}

/// Whether a network interface is the one that AWS made with its instance.
fn is_first_interface(reader: anytype, address: ec2_instance.Eip, interface_id: []const u8) !bool {
    const output = try reader.call(address.region, aws.ec2.DescribeNetworkInterfaces{ .network_interface_ids = &.{interface_id} }, reader.comparison.resource_answer);
    if (output.network_interfaces.len != 1) return error.IncompleteAnswer;
    const attachment = output.network_interfaces[0].attachment orelse return false;
    return (attachment.device_index orelse return error.IncompleteAnswer) == 0;
}

fn is_declared_interface(reader: anytype, interface_id: []const u8) bool {
    for (reader.resources.entries.items, reader.comparison.states.items) |*entry, state| {
        if (entry.as(network_interface.NetworkInterface) == null or state != .found) continue;
        if (std.mem.eql(u8, state.found.id.?, interface_id)) return true;
    }
    return false;
}

/// For an address that nothing has, some answers have an empty ID.
pub fn text_or_null(text: ?[]const u8) ?[]const u8 {
    return if (std.mem.eql(u8, text orelse "", "")) null else text;
}
