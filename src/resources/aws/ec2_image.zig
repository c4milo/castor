//! `aws.image`: an AMI, which AWS makes from a snapshot of the files.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const disk_image = @import("../../disk_image.zig");
const EbsSnapshot = @import("ebs_snapshot.zig").EbsSnapshot;
const FileReader = @import("../../oci_image.zig").FileReader;
const limits = @import("../../limits.zig");
const oci = @import("oci");
const ResourceList = @import("../resource_list.zig").ResourceList;
const scope_module = @import("../scope.zig");
const stdx = @import("stdx");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// What AWS allows in the name of an AMI, besides letters and digits.
const name_characters = "()[] ./-'@_";

/// An `Image` in the API of EC2. Nobody can change what an AMI holds, so another disk needs a new AMI.
pub const Image = struct {
    name: []const u8,
    snapshot: Handle(EbsSnapshot),
    /// The path on this computer of a file with the keys for Secure Boot, in the form of the parameter `UefiData`.
    uefi_data: ?[]const u8 = null,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.ami_name_prefix_characters_max, .other_characters = name_characters } },
        .uefi_data = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "snapshot";
    /// The output shows the result of `computed_text` as a field with this name.
    pub const computed_field = "ami_name";

    pub fn check(image: Image, scope: Scope) Error!void {
        const disks = scope.resources.disks;
        const result = scope.resources.get(image.snapshot).disk_image;
        // The snapshot has checked its disk, and kept the digest.
        const disk = disks.find(result).?;
        try image.check_keys(scope, disk);
        const path = image.uefi_data orelse return;
        if (disks.find_contents(result, path) != null) return;
        const reader = disks.images.reader.?;
        const uefi_data = try read_uefi_data(scope, reader, path);
        disks.keep_contents(.{ .disk = result, .uefi_data = path, .digest = hash_contents(reader.crypto, disks.find_contents(result, null).?, uefi_data) });
    }

    /// Without the keys, AWS leaves Secure Boot off and does not say so. Without the signature, nothing would start.
    fn check_keys(image: Image, scope: Scope, disk: *const disk_image.Disk) Error!void {
        const name = disk.declaration.name;
        const has_certificate = disk.declaration.certificate != null;
        if (has_certificate and image.uefi_data == null) return scope.refuse("snapshot", "the disk image {s} has a certificate, but Secure Boot stays off in an AMI without keys. Give the keys in uefi_data, or give disk_image no certificate", .{name});
        const path = image.uefi_data orelse return;
        try dique.check_text(scope, "uefi_data", path, limits.image_path_characters_max);
        if (!has_certificate) return scope.refuse("uefi_data", "the disk image {s} has no signature, so Secure Boot would refuse it. Give disk_image a certificate, or leave out uefi_data", .{name});
    }

    /// The name at AWS. It is only for an image of the list.
    pub fn computed_text(image: Image, resources: *const ResourceList) AmiName {
        const disk = resources.get(image.snapshot).disk_image;
        const digest = resources.disks.find_contents(disk, image.uefi_data).?;
        var name: AmiName = .{};
        const text = std.fmt.bufPrint(&name.memory, "{s}-{s}", .{ image.name, digest.hex() }) catch unreachable; // the limit of the name
        name.len = text.len;
        return name;
    }

    /// Reads the keys again for the AMI. Null without `uefi_data`. The name of the AMI has a digest of the keys, so castor refuses
    /// other keys than those that the check read.
    pub fn read_keys(image: Image, resources: *const ResourceList) error{KeysChanged}!?[]const u8 {
        const path = image.uefi_data orelse return null;
        const disks = resources.disks;
        const reader = disks.images.reader.?;
        const file = switch (read_text(reader, path)) {
            .file => |file| file,
            .refused => return error.KeysChanged,
        };
        if (file.bytes.len > limits.uefi_data_characters_max) return error.KeysChanged;
        const disk = resources.get(image.snapshot).disk_image;
        const digest = hash_contents(reader.crypto, disks.find_contents(disk, null).?, file.bytes);
        if (!std.meta.eql(digest, disks.find_contents(disk, path).?)) return error.KeysChanged;
        return file.bytes;
    }
};

/// The length of the hyphen and the digest.
pub const name_end_len = 1 + oci.Digest.hex_len;

/// The name of an AMI: that of the file, a hyphen, and the digest of what the AMI holds.
pub const AmiName = struct {
    memory: [limits.ami_name_prefix_characters_max + name_end_len]u8 = undefined,
    len: usize = 0,

    pub fn slice(name: *const AmiName) []const u8 {
        return name.memory[0..name.len];
    }
};

fn read_uefi_data(scope: Scope, reader: FileReader, path: []const u8) Error![]const u8 {
    const file = switch (read_text(reader, path)) {
        .file => |file| file,
        .refused => |refusal| return scope.refuse_file("uefi_data", refusal.path, refusal.reason),
    };
    const text = file.bytes;
    if (text.len > limits.uefi_data_characters_max or file.size > text.len + line_break_bytes_max) return scope.refuse("uefi_data", "{s} has more than {d} characters", .{ file.path, limits.uefi_data_characters_max });
    if (!is_base64(text)) return scope.refuse("uefi_data", "{s} is not a file with UEFI data in base64. Make the file with uefivars -o aws", .{file.path});
    return text;
}

/// The bytes of a line break after the text.
const line_break_bytes_max = 2;

/// Reads the start of the file, without the line break after the text.
fn read_text(reader: FileReader, path: []const u8) FileReader.Start {
    var start = reader.read_start(reader.context, path, limits.uefi_data_characters_max + line_break_bytes_max);
    if (start == .file) start.file.bytes = start.file.bytes[0..std.mem.trimEnd(u8, start.file.bytes, "\r\n").len];
    return start;
}

fn is_base64(text: []const u8) bool {
    const digits = std.mem.trimEnd(u8, text, "=");
    if (digits.len == 0 or text.len % 4 != 0 or text.len - digits.len > 2) return false;
    return dique.text.has_only(digits, std.ascii.isAlphanumeric, "+/");
}

/// The digest of a disk together with the keys.
fn hash_contents(crypto: stdx.crypto.Context, disk: oci.Digest, uefi_data: []const u8) oci.Digest {
    var memory: [oci.Digest.text_len + limits.uefi_data_characters_max]u8 = undefined;
    const both = std.fmt.bufPrint(&memory, "{s}{s}", .{ disk.text(), uefi_data }) catch unreachable; // the limit of the text
    return oci.Descriptor.of(crypto, both).digest;
}
