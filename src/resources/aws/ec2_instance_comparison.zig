//! Compares the instances of ec2_instance.zig with those of AWS.
const std = @import("std");
const aws = @import("aws");
const stdx = @import("stdx");
const arn_module = @import("arn.zig");
const comparison = @import("comparison.zig");
const ec2_instance = @import("ec2_instance.zig");
const limits = @import("../../limits.zig");

const Differences = comparison.Differences;
const Encoder = stdx.encoding.base64.Encoder;
const ec2 = aws.ec2;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(Instance);
}

const Instance = struct {
    pub const Declared = ec2_instance.Instance;
    pub const Describe = ec2.DescribeInstances;
    pub const groups = "reservations";
    pub const list = "instances";
    pub const id = "instance_id";
    pub const id_prefix = .i;

    pub fn compare(reader: anytype, differences: Differences, declared: ec2_instance.Instance, actual: anytype) !void {
        try differences.check_id("subnet", reader.id_of(declared.subnet), actual.subnet_id, .replacement);
        if (declared.image) |image| try differences.check_id("image", reader.id_of(image), actual.image_id, .replacement);
        if (declared.image_id) |image_id| try differences.check_text("image_id", image_id, actual.image_id, .replacement);
        try differences.check_text("instance_type", declared.instance_type, actual.instance_type, .while_stopped);
        try differences.check_ids(reader, "security_groups", declared.security_groups, actual.security_groups, .in_place);
        try check_instance_profile(reader, differences, declared, actual.iam_instance_profile);
        // One answer has one attribute.
        const user_data = try describe_attribute(reader, declared, actual.instance_id, .userData);
        try check_user_data(differences, user_data_of(reader, declared), user_data.user_data);
        const termination = try describe_attribute(reader, declared, actual.instance_id, .disableApiTermination);
        const is_protected = (termination.disable_api_termination orelse return error.IncompleteAnswer).value;
        try differences.check_boolean("disable_api_termination", declared.disable_api_termination, is_protected, .in_place);
    }

    /// Keeps the network interface that AWS made with the instance, for the comparison of the elastic IPs.
    pub fn compare_parts(reader: anytype, index: usize, actual: anytype) !void {
        for (actual.network_interfaces) |interface| {
            const attachment = interface.attachment orelse continue;
            // An instance with several network cards can have a device 0 on each one.
            if (attachment.device_index != 0 or (attachment.network_card_index orelse 0) != 0) continue;
            const id_text = try reader.comparison.copy(interface.network_interface_id orelse return error.IncompleteAnswer);
            return reader.comparison.first_interfaces.appendAssumeCapacity(.{ .instance = @intCast(index), .id = id_text });
        }
    }

    fn describe_attribute(reader: anytype, declared: ec2_instance.Instance, instance_id: []const u8, attribute: anytype) !ec2.DescribeInstanceAttribute.Output {
        return reader.call(reader.region_of(declared), ec2.DescribeInstanceAttribute{ .instance_id = instance_id, .attribute = attribute }, reader.comparison.resource_answer);
    }
};

/// The real text, also when the file masks it.
fn user_data_of(reader: anytype, declared: ec2_instance.Instance) []const u8 {
    return reader.resources.masked_texts.text_of(declared.user_data orelse return "");
}

/// Compares the names of the profiles, because AWS gives the instance's profile by its ARN. An account has each name once.
fn check_instance_profile(reader: anytype, differences: Differences, declared: ec2_instance.Instance, actual: anytype) !void {
    const arn = if (actual) |profile| profile.arn orelse return error.IncompleteAnswer else null;
    const handle = declared.iam_instance_profile orelse {
        if (arn != null) try differences.check_id("iam_instance_profile", null, arn, .in_place);
        return;
    };
    const has_same_name = std.ascii.eqlIgnoreCase(reader.resources.get(handle).name, arn_module.name_of(arn orelse ""));
    if (!has_same_name) try differences.check_optional_id("iam_instance_profile", null, arn, .in_place);
}

/// An instance runs new user data only if its image does so at each start. Most images run it at the first start alone.
fn check_user_data(differences: Differences, declared: []const u8, actual: anytype) !void {
    const encoded = if (actual) |attribute| attribute.value orelse "" else "";
    var buffer: [Encoder.encoded_len(limits.user_data_bytes_max, true)]u8 = undefined;
    var encoder: Encoder = undefined;
    // No CPU features: the bytes are few, and the caller does not have to detect the CPU.
    encoder.init(.{}, .{});
    const len = encoder.encode_all(declared, &buffer) catch unreachable;
    if (std.mem.eql(u8, buffer[0..len], encoded)) return;
    try differences.add("user_data", .{ .base64 = try differences.comparison.copy(encoded) }, .while_stopped);
}
