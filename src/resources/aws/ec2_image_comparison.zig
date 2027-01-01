//! Compares the AMIs of ec2_image.zig with those of AWS.
const aws = @import("aws");
const comparison = @import("comparison.zig");
const ec2_image = @import("ec2_image.zig");

const Differences = comparison.Differences;
const ec2 = aws.ec2;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(Image);
}

const Image = struct {
    pub const Declared = ec2_image.Image;
    pub const Describe = ec2.DescribeImages;
    /// castor compares only the AMIs that the account owns. Without `include_disabled`, a disabled one would be missing.
    pub const request: Describe = .{ .owners = &.{"self"}, .include_disabled = true };
    pub const list = "images";
    pub const id = "image_id";
    pub const id_prefix = .ami;
    pub const failed_states: []const []const u8 = &.{ "invalid", "deregistered", "failed", "error" };

    /// The name of an AMI has the digest of what it holds, and nobody can change that.
    pub fn compare(reader: anytype, differences: Differences, declared: ec2_image.Image, actual: anytype) !void {
        const ami_name = declared.ami_name(reader.resources);
        try differences.check_text("ami_name", ami_name.slice(), actual.name, .replacement);
    }
};
