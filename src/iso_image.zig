//! `iso_image`: an ISO image that installs an OCI image and a Linux kernel on the disk of a computer. It can have a system for
//! each architecture. The call checks the kernels and the certificate. The private key is no part of the declaration, so
//! `castor build` gets it apart.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const DiskList = @import("disk_image.zig").DiskList;
const limits = @import("limits.zig");
const Mistake = @import("mistake.zig").Mistake;
const oci = @import("oci");
const oci_image = @import("oci_image.zig");
const system_checks = @import("system_checks.zig");

const Allocator = std.mem.Allocator;
const Error = alondra.Error;
const Scope = @import("image_scope.zig").Scope;
const SignedImage = system_checks.SignedImage;
const has_pem_text = @import("secret_names.zig").has_pem_text;

pub const function = "iso_image";

pub const Kernel = system_checks.Kernel;

/// The arguments of `iso_image`.
pub const Declaration = struct {
    name: []const u8,
    /// One for each architecture.
    images: []const oci_image.OciImage,
    /// From each architecture to its kernel.
    kernels: alondra.Dict([]const u8, Kernel),
    cmdline: []const u8 = "",
    /// The path on this computer.
    certificate: []const u8,
    /// `smallest_disk`, or the slot of the disk as the firmware writes it, such as `PciRoot(0x0)/Pci(0x2,0x0)`. Null for a
    /// computer with one disk. src/io/boot_programs/installer.zig reads it.
    install_on: ?[]const u8 = null,

    fn check(iso: Declaration, scope: Scope) Error!void {
        try iso.check_pem_text(scope);
        if (!oci_image.is_image_name(iso.name)) return scope.refuse("name", oci_image.name_rule, .{ iso.name, limits.image_name_bytes_max });
        if (iso.images.len == 0) return scope.refuse("images", "the list is empty", .{});
        for (iso.kernels.entries) |kernel| {
            if (std.meta.stringToEnum(oci.Architecture, kernel.key) == null) return scope.refuse("kernels", "\"{s}\" is not an architecture. Use \"amd64\" or \"arm64\"", .{kernel.key});
            try kernel.value.check(scope, .{ .list = "kernels", .key = kernel.key });
        }
        try dique.check_text(scope, "certificate", iso.certificate, limits.image_path_characters_max);
        try system_checks.check_cmdline(scope, iso.cmdline);
        if (iso.install_on) |disk| try check_install_on(scope, disk);
    }

    fn check_install_on(scope: Scope, disk: []const u8) Error!void {
        try dique.check_text(scope, "install_on", disk, limits.image_path_characters_max);
        if (!std.mem.eql(u8, disk, "smallest_disk") and !is_slot(disk)) return scope.refuse("install_on", "\"{s}\" is not a disk that the installer can find. Use \"smallest_disk\", or the slot as the installer shows it, such as \"PciRoot(0x0)/Pci(0x2,0x0)\"", .{disk});
    }

    /// The messages of the other checks show these texts, so this check comes before them.
    fn check_pem_text(iso: Declaration, scope: Scope) Error!void {
        const reason = system_checks.pem_text_reason;
        if (has_pem_text(iso.name)) return scope.refuse("name", system_checks.pem_name_reason, .{});
        if (has_pem_text(iso.certificate)) return scope.refuse("certificate", reason, .{});
        if (has_pem_text(iso.install_on orelse "")) return scope.refuse("install_on", "it has the text of a PEM file. Give \"smallest_disk\" or a slot", .{});
        for (iso.kernels.entries) |kernel| {
            if (has_pem_text(kernel.key) or kernel.value.has_pem_path()) return scope.refuse("kernels", reason, .{});
        }
    }

    fn kernel_for(iso: Declaration, architecture: oci.Architecture) ?Kernel {
        for (iso.kernels.entries) |kernel| {
            if (std.mem.eql(u8, kernel.key, @tagName(architecture))) return kernel.value;
        }
        return null;
    }
};

/// What a call of `iso_image` returns.
pub const IsoImage = struct { name: []const u8 };

pub const Iso = struct {
    /// What `castor build` adds to the name, for the file.
    pub const file_extension = ".iso";

    declaration: Declaration,
    systems: Systems,
    /// The digest of the public key in the certificate.
    public_key: oci.Digest,
    trace: alondra.StackTrace,

    /// What a computer of each architecture installs.
    pub const Systems = system_checks.Systems;
};

/// The ISO images that the files declared, in the order of the calls. Their texts belong to the evaluator.
pub const IsoList = struct {
    entries: std.ArrayList(Iso),
    images: *const oci_image.ImageList,
    disks: *const DiskList,
    /// What the check that failed knows about the mistake.
    mistake: Mistake = .{},

    pub fn init(gpa: Allocator, images: *const oci_image.ImageList, disks: *const DiskList) Allocator.Error!IsoList {
        return .{ .entries = try .initCapacity(gpa, limits.images_max), .images = images, .disks = disks };
    }

    pub fn deinit(isos: *IsoList, gpa: Allocator) void {
        isos.entries.deinit(gpa);
        isos.* = undefined;
    }

    /// Forgets the ISO images, and keeps the memory.
    pub fn clear(isos: *IsoList) void {
        isos.entries.clearRetainingCapacity();
        isos.mistake = .{};
    }

    /// Gives the files the function and its type. `isos` must not move.
    pub fn define(isos: *IsoList, evaluator: *alondra.Evaluator) Error!void {
        try evaluator.define_type(IsoImage);
        try evaluator.define_function(function, isos, declare);
    }

    fn declare(isos: *IsoList, evaluator: *alondra.Evaluator, declaration: Declaration) Error!IsoImage {
        const scope: Scope = .{ .evaluator = evaluator, .function = function, .mistake = &isos.mistake };
        try declaration.check(scope);
        try isos.refuse_duplicate(scope, declaration.name);
        if (isos.entries.items.len == limits.images_max) return scope.fail("the files declare more than {d} ISO images", .{limits.images_max});
        const systems = try isos.find_systems(scope, declaration);
        const public_key = try system_checks.read_public_key(scope, isos.images.reader.?, declaration.certificate);
        if (isos.signed_image() orelse isos.disks.signed_image()) |other| try system_checks.check_same_key(scope, declaration.certificate, public_key, other);
        isos.entries.appendAssumeCapacity(.{ .declaration = declaration, .systems = systems, .public_key = public_key, .trace = try evaluator.capture_trace() });
        return .{ .name = declaration.name };
    }

    /// The first of the ISO images. Each one has a certificate.
    pub fn signed_image(isos: *const IsoList) ?SignedImage {
        if (isos.entries.items.len == 0) return null;
        const first = &isos.entries.items[0];
        return .{ .kind = "ISO image", .name = first.declaration.name, .certificate = first.declaration.certificate, .public_key = first.public_key };
    }

    fn refuse_duplicate(isos: *const IsoList, scope: Scope, name: []const u8) Error!void {
        for (isos.entries.items) |*iso| {
            if (std.mem.eql(u8, iso.declaration.name, name)) return scope.refuse_duplicate(&iso.trace);
        }
        for (isos.images.entries.items) |*image| {
            if (oci_image.is_file_of(image.declaration.name, name, Iso.file_extension)) return scope.refuse_same_file(name, Iso.file_extension, &image.trace);
        }
    }

    fn find_systems(isos: *const IsoList, scope: Scope, declaration: Declaration) Error!Iso.Systems {
        var systems: Iso.Systems = .{};
        for (declaration.images) |result| {
            const image = isos.images.find(result) orelse return scope.refuse("images", "an item is not the result of a call of oci_image", .{});
            const architecture = image.declaration.architecture;
            if (systems.get(architecture)) |other| return scope.refuse("images", "{s} and {s} are both for {t}. Give one image for each architecture", .{ other.image.declaration.name, result.name, architecture });
            const kernel = declaration.kernel_for(architecture) orelse return scope.refuse("kernels", "there is no kernel for {t}, the architecture of the image {s}", .{ architecture, result.name });
            // The list has an image only when there is a reader.
            systems.put(architecture, try system_checks.check_system(scope, isos.images.reader.?, image, kernel, .{ .image = "images", .kernel = "kernels" }));
        }
        for (declaration.kernels.entries) |kernel| {
            if (!systems.contains(std.meta.stringToEnum(oci.Architecture, kernel.key).?)) return refuse_unused(scope, kernel.key, kernel.value);
        }
        return systems;
    }
};

/// Whether the text has the form of a device path of UEFI: nodes such as `Pci(0x2,0x0)`, with "/" between them. An argument of
/// a node can have a "/" too, so this checks only the start and the end.
fn is_slot(text: []const u8) bool {
    const name_end = std.mem.findScalar(u8, text, '(') orelse return false;
    if (name_end == 0 or !dique.text.has_only(text[0..name_end], std.ascii.isAlphanumeric, "")) return false;
    return dique.text.has_only(text, std.ascii.isPrint, "") and text[text.len - 1] == ')';
}

fn refuse_unused(scope: Scope, architecture: []const u8, kernel: Kernel) Error {
    switch (kernel) {
        .path => |path| return system_checks.refuse_kernel(scope, "kernels", path, "the kernel {s} is for {s}, but no image has that architecture", .{ path, architecture }),
        .linux_kernel => return scope.refuse("kernels", "castor would compile a kernel for {s}, but no image has that architecture", .{architecture}),
    }
}
