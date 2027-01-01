//! Compares the network interfaces of network_interface.zig and their attachments with those of AWS.
const aws = @import("aws");
const comparison = @import("comparison.zig");
const resource_state = @import("resource_state.zig");
const network_interface = @import("network_interface.zig");

const Differences = comparison.Differences;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    reader.set_missing(network_interface.NetworkInterfaceAttachment);
    try reader.compare_tagged(NetworkInterface);
}

const NetworkInterface = struct {
    pub const Declared = network_interface.NetworkInterface;
    pub const Describe = aws.ec2.DescribeNetworkInterfaces;
    pub const list = "network_interfaces";
    pub const id = "network_interface_id";
    pub const id_prefix = .eni;
    pub const tags = "tag_set";

    pub fn compare(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        try differences.check_id("subnet", reader.id_of(declared.subnet), actual.subnet_id, .replacement);
        try differences.check_ids(reader, "security_groups", declared.security_groups, actual.groups, .in_place);
        try differences.check_text("description", declared.description orelse "", actual.description orelse "", .in_place);
        // Without a declared address, any address is right.
        if (declared.private_ip_address) |address| try differences.check_text("private_ip_address", address, actual.private_ip_address, .replacement);
        try differences.check_boolean("source_dest_check", declared.source_dest_check, actual.source_dest_check, .in_place);
    }

    /// Compares the attachment that the files declare for the network interface.
    pub fn compare_parts(reader: anytype, index: usize, actual: anytype) !void {
        const attachment = actual.attachment orelse return;
        if (resource_state.is_detached(attachment.status)) return;
        const part = reader.part_of(network_interface.NetworkInterfaceAttachment, index) orelse return;
        const differences = reader.comparison.new_differences();
        // AWS gives no instance when one of its services has the network interface.
        try differences.check_optional_id("instance", reader.id_of(part.declared.instance), attachment.instance_id, .replacement);
        try differences.check_number("device_index", part.declared.device_index, attachment.device_index, .replacement);
        try differences.check_boolean("delete_on_termination", part.declared.delete_on_termination, attachment.delete_on_termination, .in_place);
        part.state.* = .{ .found = .{ .id = try reader.comparison.copy(attachment.attachment_id), .differences = differences.all() } };
    }
};
