//! `aws_image`: an AMI, which holds a disk image of the files.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const disk_image = @import("../../disk_image.zig");
const FileReader = @import("../../oci_image.zig").FileReader;
const has_pem_text = @import("../../secret_names.zig").has_pem_text;
const keep_file = @import("../../image_scope.zig").keep_file;
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const oci = @import("oci");
const ResourceList = @import("../resource_list.zig").ResourceList;
const scope_module = @import("../scope.zig");
const pem_text_reason = @import("../../system_checks.zig").pem_text_reason;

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
    region: Handle(location.Region),
    disk_image: disk_image.DiskImage,
    /// The path on this computer of a file with the keys for Secure Boot, in the form of the parameter `UefiData`.
    uefi_data: ?[]const u8 = null,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.ami_name_prefix_characters_max, .other_characters = name_characters } },
        .disk_image = Rule.custom,
        .uefi_data = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(image: Image, scope: Scope) Error!void {
        const disk = scope.resources.disks.find(image.disk_image) orelse return scope.refuse("disk_image", "it is not the result of a call of disk_image", .{});
        try image.check_keys(scope, disk);
        const disks = scope.resources.disks;
        if (disks.find_contents(image.disk_image, image.uefi_data) != null) return;
        // The list has a disk only when there is a reader.
        const reader = disks.images.reader.?;
        const uefi_data = if (image.uefi_data) |path| try read_uefi_data(scope, reader, path) else null;
        disks.keep_contents(.{ .disk = image.disk_image, .uefi_data = image.uefi_data, .digest = try hash_contents(scope, reader, disk, uefi_data) });
    }

    /// Without the keys, AWS leaves Secure Boot off and does not say so. Without the signature, nothing would start.
    fn check_keys(image: Image, scope: Scope, disk: *const disk_image.Disk) Error!void {
        const has_certificate = disk.declaration.certificate != null;
        if (has_certificate and image.uefi_data == null) return scope.refuse("disk_image", "the disk image {s} has a certificate, but Secure Boot stays off in an AMI without keys. Give the keys in uefi_data, or give disk_image no certificate", .{image.disk_image.name});
        const path = image.uefi_data orelse return;
        if (has_pem_text(path)) return scope.refuse("uefi_data", pem_text_reason, .{});
        try dique.check_text(scope, "uefi_data", path, limits.image_path_characters_max);
        if (!has_certificate) return scope.refuse("uefi_data", "the disk image {s} has no signature, so Secure Boot would refuse it. Give disk_image a certificate, or leave out uefi_data", .{image.disk_image.name});
    }

    /// The name at AWS. It is only for an image of the list.
    pub fn ami_name(image: Image, resources: *const ResourceList) AmiName {
        const digest = resources.disks.find_contents(image.disk_image, image.uefi_data).?;
        var name: AmiName = .{};
        const text = std.fmt.bufPrint(&name.memory, "{s}-{s}", .{ image.name, digest.hex() }) catch unreachable; // the limit of the name
        name.len = text.len;
        return name;
    }
};

/// The name of an AMI: that of the file, a hyphen, and the digest of what the AMI holds.
pub const AmiName = struct {
    memory: [limits.ami_name_prefix_characters_max + 1 + oci.Digest.hex_len]u8 = undefined,
    len: usize = 0,

    pub fn slice(name: *const AmiName) []const u8 {
        return name.memory[0..name.len];
    }
};

fn read_uefi_data(scope: Scope, reader: FileReader, path: []const u8) Error![]const u8 {
    // A line break can follow the text.
    const file = switch (reader.read_start(reader.context, path, limits.uefi_data_characters_max + 2)) {
        .file => |file| file,
        .refused => |refusal| return refuse_file(scope, "uefi_data", refusal),
    };
    const text = std.mem.trimEnd(u8, file.bytes, "\r\n");
    if (text.len > limits.uefi_data_characters_max or file.size > file.bytes.len) return scope.refuse("uefi_data", "{s} has more than {d} characters", .{ file.path, limits.uefi_data_characters_max });
    if (!is_base64(text)) return scope.refuse("uefi_data", "{s} is not a file with UEFI data in base64. Make the file with uefivars -o aws", .{file.path});
    return text;
}

fn is_base64(text: []const u8) bool {
    const digits = std.mem.trimEnd(u8, text, "=");
    if (digits.len == 0 or text.len % 4 != 0 or text.len - digits.len > 2) return false;
    return dique.text.has_only(digits, std.ascii.isAlphanumeric, "+/");
}

/// The digest of the disk, or of that digest and the keys.
fn hash_contents(scope: Scope, reader: FileReader, disk: *const disk_image.Disk, uefi_data: ?[]const u8) Error!oci.Digest {
    const digest = switch (reader.hash_disk(reader.context, disk)) {
        .descriptor => |descriptor| descriptor.digest,
        .refused => |refusal| return refuse_file(scope, "disk_image", refusal),
    };
    const text = uefi_data orelse return digest;
    var memory: [oci.Digest.text_len + limits.uefi_data_characters_max]u8 = undefined;
    const both = std.fmt.bufPrint(&memory, "{s}{s}", .{ digest.text(), text }) catch unreachable; // the limit of the text
    return oci.Descriptor.of(reader.crypto, both).digest;
}

fn refuse_file(scope: Scope, parameter: []const u8, refusal: FileReader.Refusal) Error {
    keep_file(scope.mistake, refusal.path, refusal.reason);
    return scope.refuse(parameter, "{s}: {s}", .{ refusal.path, refusal.reason });
}
