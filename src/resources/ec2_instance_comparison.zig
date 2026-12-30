//! Compares the instances of ec2_instance.zig with those of AWS.
const std = @import("std");
const aws = @import("aws");
const stdx = @import("stdx");
const comparison = @import("comparison.zig");
const ec2_instance = @import("ec2_instance.zig");
const limits = @import("../limits.zig");
const security_group_comparison = @import("security_group_comparison.zig");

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

    pub fn compare(reader: anytype, differences: Differences, declared: ec2_instance.Instance, actual: anytype) !void {
        try differences.check_id("subnet", reader.id_of(declared.subnet), actual.subnet_id, .replacement);
        try differences.check_text("image_id", declared.image_id, actual.image_id, .replacement);
        try differences.check_text("instance_type", declared.instance_type, actual.instance_type, .while_stopped);
        try security_group_comparison.check_security_groups(reader, differences, declared.security_groups, actual.security_groups);
        try check_instance_profile(reader, differences, declared, actual.iam_instance_profile);
        // One answer has one attribute.
        const user_data = try describe_attribute(reader, declared, actual.instance_id, .userData);
        try check_user_data(differences, declared.user_data orelse "", user_data.user_data);
        const termination = try describe_attribute(reader, declared, actual.instance_id, .disableApiTermination);
        const is_protected = (termination.disable_api_termination orelse return error.IncompleteAnswer).value;
        try differences.check_boolean("disable_api_termination", declared.disable_api_termination, is_protected, .in_place);
    }

    fn describe_attribute(reader: anytype, declared: ec2_instance.Instance, instance_id: []const u8, attribute: anytype) !ec2.DescribeInstanceAttribute.Output {
        return reader.call(reader.region_of(declared), ec2.DescribeInstanceAttribute{ .instance_id = instance_id, .attribute = attribute }, reader.comparison.resource_answer);
    }
};

/// Compares the names of the profiles, because AWS gives the instance's profile by its ARN. An account has each name once.
fn check_instance_profile(reader: anytype, differences: Differences, declared: ec2_instance.Instance, actual: anytype) !void {
    const arn = if (actual) |profile| profile.arn orelse return error.IncompleteAnswer else null;
    const handle = declared.iam_instance_profile orelse {
        if (arn != null) try differences.check_id("iam_instance_profile", null, arn, .in_place);
        return;
    };
    const has_same_name = std.ascii.eqlIgnoreCase(reader.resources.get(handle).name, name_of(arn orelse ""));
    if (!has_same_name) try differences.check_optional_id("iam_instance_profile", null, arn, .in_place);
}

/// The name at the end of an ARN such as `arn:aws:iam::111122223333:instance-profile/path/web`.
fn name_of(arn: []const u8) []const u8 {
    return arn[if (std.mem.findScalarLast(u8, arn, '/')) |slash| slash + 1 else 0..];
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
