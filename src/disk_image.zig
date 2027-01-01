//! `disk_image`: a disk with an OCI image and a Linux kernel, for a virtual machine that starts from it. The call checks the
//! kernel and the certificate. `castor build` writes the disk to a file, and `aws.ebs_snapshot` declares a snapshot with it.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const iso_image = @import("iso_image.zig");
const limits = @import("limits.zig");
const Mistake = @import("mistake.zig").Mistake;
const oci = @import("oci");
const oci_image = @import("oci_image.zig");
const pem_text = @import("pem_text.zig");
const system_checks = @import("system_checks.zig");

const Allocator = std.mem.Allocator;
const Error = alondra.Error;
const Scope = @import("image_scope.zig").Scope;
const SignedImage = system_checks.SignedImage;
const has_pem_text = @import("secret_names.zig").has_pem_text;

pub const function = "disk_image";

/// The arguments of `disk_image`.
pub const Declaration = struct {
    name: []const u8,
    image: oci_image.OciImage,
    kernel: system_checks.Kernel,
    cmdline: []const u8 = "",
    /// The path on this computer. Without a certificate, castor does not sign the disk.
    certificate: ?[]const u8 = null,

    fn check(disk: Declaration, scope: Scope) Error!void {
        try disk.check_pem_text(scope);
        if (!oci_image.is_image_name(disk.name)) return scope.refuse("name", oci_image.name_rule, .{ disk.name, limits.image_name_bytes_max });
        try disk.kernel.check(scope, .{ .list = "kernel" });
        if (disk.certificate) |path| try dique.check_text(scope, "certificate", path, limits.image_path_characters_max);
        try system_checks.check_cmdline(scope, disk.cmdline);
    }

    /// The messages of the other checks show these texts, so this check comes before them.
    fn check_pem_text(disk: Declaration, scope: Scope) Error!void {
        if (has_pem_text(disk.name)) return scope.refuse("name", pem_text.name_reason, .{});
        if (disk.kernel.has_pem_path()) return scope.refuse("kernel", pem_text.path_reason, .{});
        if (has_pem_text(disk.certificate orelse "")) return scope.refuse("certificate", pem_text.path_reason, .{});
    }
};

/// What a call of `disk_image` returns.
pub const DiskImage = struct {
    name: []const u8,

    /// `disk_image` checked the name.
    pub const rules = .{ .name = dique.Rule.any };
};

pub const Disk = struct {
    /// What `castor build` adds to the name, for the file.
    pub const file_extension = ".img";

    declaration: Declaration,
    system: system_checks.System,
    /// The digest of the public key in the certificate, if there is one.
    public_key: ?oci.Digest,
    trace: alondra.StackTrace,
};

/// What a snapshot or an AMI holds: a disk, and for an AMI also the keys for Secure Boot.
pub const Contents = struct {
    disk: DiskImage,
    /// The path of the file with the keys. Null for a snapshot, and for an AMI without keys.
    uefi_data: ?[]const u8,
    digest: oci.Digest,
};

/// One for each resource, and one for the resource that is one too many.
const contents_max = limits.resources_max + 1;

/// The disk images that the files declared, in the order of the calls. Their texts belong to the evaluator.
pub const DiskList = struct {
    entries: std.ArrayList(Disk),
    images: *const oci_image.ImageList,
    isos: *const iso_image.IsoList,
    /// What the snapshots and the AMIs of the files hold.
    contents: std.ArrayList(Contents),
    /// What the check that failed knows about the mistake.
    mistake: Mistake = .{},

    pub fn init(gpa: Allocator, images: *const oci_image.ImageList, isos: *const iso_image.IsoList) Allocator.Error!DiskList {
        var entries: std.ArrayList(Disk) = try .initCapacity(gpa, limits.images_max);
        errdefer entries.deinit(gpa);
        return .{ .entries = entries, .images = images, .isos = isos, .contents = try .initCapacity(gpa, contents_max) };
    }

    pub fn deinit(disks: *DiskList, gpa: Allocator) void {
        disks.entries.deinit(gpa);
        disks.contents.deinit(gpa);
        disks.* = undefined;
    }

    /// Forgets the disk images, and keeps the memory.
    pub fn clear(disks: *DiskList) void {
        disks.entries.clearRetainingCapacity();
        disks.contents.clearRetainingCapacity();
        disks.mistake = .{};
    }

    /// Gives the files the function and its type. `disks` must not move.
    pub fn define(disks: *DiskList, evaluator: *alondra.Evaluator) Error!void {
        try evaluator.define_type(DiskImage);
        try evaluator.define_function(function, disks, declare);
    }

    fn declare(disks: *DiskList, evaluator: *alondra.Evaluator, declaration: Declaration) Error!DiskImage {
        const scope: Scope = .{ .evaluator = evaluator, .function = function, .mistake = &disks.mistake };
        try declaration.check(scope);
        try disks.refuse_duplicate(scope, declaration.name);
        if (disks.entries.items.len == limits.images_max) return scope.fail("the files declare more than {d} disk images", .{limits.images_max});
        const image = disks.images.find(declaration.image) orelse return scope.refuse("image", "it is not the result of a call of oci_image", .{});
        // The list has an image only when there is a reader.
        const reader = disks.images.reader.?;
        const system = try system_checks.check_system(scope, reader, image, declaration.kernel, .{ .image = "image", .kernel = "kernel" });
        const public_key = if (declaration.certificate) |path| try system_checks.read_public_key(scope, reader, path) else null;
        if (public_key) |key| {
            if (disks.isos.signed_image() orelse disks.signed_image()) |other| try system_checks.check_same_key(scope, declaration.certificate.?, key, other);
        }
        disks.entries.appendAssumeCapacity(.{ .declaration = declaration, .system = system, .public_key = public_key, .trace = try evaluator.capture_trace() });
        return .{ .name = declaration.name };
    }

    /// The disk that a call returned, or null. The pointer stays valid until `clear`.
    pub fn find(disks: *const DiskList, result: DiskImage) ?*const Disk {
        for (disks.entries.items) |*disk| {
            if (std.mem.eql(u8, disk.declaration.name, result.name)) return disk;
        }
        return null;
    }

    /// The digest of this disk and these keys, or null before `keep_contents`.
    pub fn find_contents(disks: *const DiskList, disk: DiskImage, uefi_data: ?[]const u8) ?oci.Digest {
        for (disks.contents.items) |known| {
            if (!std.mem.eql(u8, known.disk.name, disk.name)) continue;
            if (std.mem.eql(u8, known.uefi_data orelse "", uefi_data orelse "")) return known.digest;
        }
        return null;
    }

    /// Call it at most once for each resource.
    pub fn keep_contents(disks: *DiskList, contents: Contents) void {
        disks.contents.appendAssumeCapacity(contents);
    }

    /// The first disk image with a certificate.
    pub fn signed_image(disks: *const DiskList) ?SignedImage {
        for (disks.entries.items) |*disk| {
            const public_key = disk.public_key orelse continue;
            return .{ .kind = "disk image", .name = disk.declaration.name, .certificate = disk.declaration.certificate.?, .public_key = public_key };
        }
        return null;
    }

    fn refuse_duplicate(disks: *const DiskList, scope: Scope, name: []const u8) Error!void {
        for (disks.entries.items) |*disk| {
            if (std.mem.eql(u8, disk.declaration.name, name)) return scope.refuse_duplicate(&disk.trace);
        }
        for (disks.images.entries.items) |*image| {
            if (oci_image.is_file_of(image.declaration.name, name, Disk.file_extension)) return scope.refuse_same_file(name, Disk.file_extension, &image.trace);
        }
    }
};
