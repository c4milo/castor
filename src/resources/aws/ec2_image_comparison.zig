//! Compares the AMIs of ec2_image.zig with those of AWS.
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const ec2_image = @import("ec2_image.zig");
const oci = @import("oci");

const Differences = comparison.Differences;
const ec2 = aws.ec2;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(Image);
}

pub const Image = struct {
    pub const Declared = ec2_image.Image;
    pub const Describe = ec2.DescribeImages;
    /// castor compares only the AMIs that the account owns. Without `include_disabled`, a disabled one would be missing.
    pub const request: Describe = .{ .owners = &.{"self"}, .include_disabled = true };
    pub const list = "images";
    pub const id = "image_id";
    pub const id_prefix = .ami;
    pub const failed_states: []const []const u8 = &.{ "invalid", "deregistered", "failed", "error" };

    /// The name in the files is the one at AWS without the hyphen and the digest.
    pub fn own_name(actual: anytype) ?[]const u8 {
        const name = actual.name orelse return null;
        return if (name.len > ec2_image.name_end_len) name[0 .. name.len - ec2_image.name_end_len] else name;
    }

    /// AWS Backup copies the tags of an instance to the AMI that it makes. Only an AMI of a disk image has a digest at the end
    /// of its name.
    pub fn is_from_castor(actual: anytype) bool {
        const name: []const u8 = actual.name orelse return false;
        const hyphen = std.mem.findScalarLast(u8, name, '-') orelse return false;
        return oci.Digest.is_hex(name[hyphen + 1 ..]);
    }

    /// The name of an AMI has the digest of what it holds, and nobody can change that. Another snapshot with the same disk
    /// gives the same AMI, so castor does not compare the ID of the snapshot.
    pub fn compare(reader: anytype, differences: Differences, declared: ec2_image.Image, actual: anytype) !void {
        const ami_name = declared.computed_text(reader.resources);
        try differences.check_text(Declared.computed_field, ami_name.slice(), actual.name, .replacement);
    }
};
