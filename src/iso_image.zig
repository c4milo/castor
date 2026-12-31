//! `iso_image`: an ISO image that installs an OCI image and a Linux kernel on the disk of a computer. It can have a system for
//! each architecture. The call checks the kernels and the certificate. The private key is no part of the declaration, so
//! `castor build` gets it apart.
const std = @import("std");
const alondra = @import("alondra");
const boot = @import("boot");
const dique = @import("dique");
const limits = @import("limits.zig");
const Mistake = @import("mistake.zig").Mistake;
const oci = @import("oci");
const oci_image = @import("oci_image.zig");

const Allocator = std.mem.Allocator;
const Error = alondra.Error;
const FileReader = oci_image.FileReader;
const Image = oci_image.Image;
const Scope = @import("image_scope.zig").Scope;
const has_pem_text = @import("secret_names.zig").has_pem_text;

pub const function = "iso_image";

/// The arguments of `iso_image`.
pub const Declaration = struct {
    name: []const u8,
    /// One for each architecture.
    images: []const oci_image.OciImage,
    /// From each architecture to the path of its kernel on this computer.
    kernels: alondra.Dict([]const u8, []const u8),
    cmdline: []const u8 = "",
    /// The path on this computer.
    certificate: []const u8,

    fn check(iso: Declaration, scope: Scope) Error!void {
        try iso.check_pem_text(scope);
        if (!oci_image.is_image_name(iso.name)) return scope.refuse("name", oci_image.name_rule, .{ iso.name, limits.image_name_bytes_max });
        if (iso.images.len == 0) return scope.refuse("images", "the list is empty", .{});
        for (iso.kernels.entries) |kernel| {
            if (std.meta.stringToEnum(oci.Architecture, kernel.key) == null) return scope.refuse("kernels", "\"{s}\" is not an architecture. Use \"amd64\" or \"arm64\"", .{kernel.key});
            try dique.check_text(scope, "kernels", kernel.value, limits.image_path_characters_max);
        }
        try dique.check_text(scope, "certificate", iso.certificate, limits.image_path_characters_max);
        if (iso.cmdline.len > limits.kernel_cmdline_characters_max) return scope.refuse("cmdline", "{d} characters are more than {d}", .{ iso.cmdline.len, limits.kernel_cmdline_characters_max });
        for (iso.cmdline) |byte| {
            if (!std.ascii.isPrint(byte)) return scope.refuse("cmdline", "it can have only printable ASCII characters, on one line", .{});
        }
    }

    /// The messages of the other checks show these texts, so this check comes before them.
    fn check_pem_text(iso: Declaration, scope: Scope) Error!void {
        const reason = "it has the text of a PEM file. Give the path of the file";
        if (has_pem_text(iso.name)) return scope.refuse("name", "it has the text of a PEM file. Give a name such as web-server", .{});
        if (has_pem_text(iso.certificate)) return scope.refuse("certificate", reason, .{});
        for (iso.kernels.entries) |kernel| {
            if (has_pem_text(kernel.key) or has_pem_text(kernel.value)) return scope.refuse("kernels", reason, .{});
        }
    }

    fn kernel_for(iso: Declaration, architecture: oci.Architecture) ?[]const u8 {
        for (iso.kernels.entries) |kernel| {
            if (std.mem.eql(u8, kernel.key, @tagName(architecture))) return kernel.value;
        }
        return null;
    }
};

/// What a call of `iso_image` returns.
pub const IsoImage = struct { name: []const u8 };

pub const Iso = struct {
    declaration: Declaration,
    systems: Systems,
    /// The digest of the public key in the certificate.
    public_key: oci.Digest,
    trace: alondra.StackTrace,

    pub const Systems = std.EnumMap(oci.Architecture, System);

    /// What a computer of one architecture installs.
    pub const System = struct {
        image: *const Image,
        /// The path of its kernel on this computer.
        kernel: []const u8,
    };
};

/// The ISO images that the files declared, in the order of the calls. Their texts belong to the evaluator.
pub const IsoList = struct {
    entries: std.ArrayList(Iso),
    images: *const oci_image.ImageList,
    /// What the check that failed knows about the mistake.
    mistake: Mistake = .{},

    pub fn init(gpa: Allocator, images: *const oci_image.ImageList) Allocator.Error!IsoList {
        return .{ .entries = try .initCapacity(gpa, limits.images_max), .images = images };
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
        const public_key = try read_public_key(scope, isos.images.reader.?, declaration.certificate);
        if (isos.entries.items.len > 0) {
            const other = &isos.entries.items[0];
            if (!std.meta.eql(other.public_key, public_key)) return scope.refuse("certificate", "{s} and {s}, the certificate of the ISO image {s}, are for different private keys. Use certificates for the same key, or put the ISO images in different files", .{ declaration.certificate, other.declaration.certificate, other.declaration.name });
        }
        isos.entries.appendAssumeCapacity(.{ .declaration = declaration, .systems = systems, .public_key = public_key, .trace = try evaluator.capture_trace() });
        return .{ .name = declaration.name };
    }

    fn refuse_duplicate(isos: *const IsoList, scope: Scope, name: []const u8) Error!void {
        for (isos.entries.items) |*iso| {
            if (std.mem.eql(u8, iso.declaration.name, name)) return scope.refuse_duplicate(&iso.trace);
        }
        for (isos.images.entries.items) |*image| {
            if (oci_image.is_iso_file(image.declaration.name, name)) return scope.refuse_same_file(name, &image.trace);
        }
    }

    fn find_systems(isos: *const IsoList, scope: Scope, declaration: Declaration) Error!Iso.Systems {
        var systems: Iso.Systems = .{};
        for (declaration.images) |result| {
            const image = isos.images.find(result) orelse return scope.refuse("images", "an item is not the result of a call of oci_image", .{});
            const architecture = image.declaration.architecture;
            if (systems.get(architecture)) |other| return scope.refuse("images", "{s} and {s} are both for {t}. Give one image for each architecture", .{ other.image.declaration.name, result.name, architecture });
            const kernel = declaration.kernel_for(architecture) orelse return scope.refuse("kernels", "there is no kernel for {t}, the architecture of the image {s}", .{ architecture, result.name });
            try check_files(scope, image);
            // The list has an image only when there is a reader.
            try check_kernel(scope, isos.images.reader.?, kernel, image);
            systems.put(architecture, .{ .image = image, .kernel = kernel });
        }
        for (declaration.kernels.entries) |kernel| {
            if (!systems.contains(std.meta.stringToEnum(oci.Architecture, kernel.key).?)) return refuse_kernel(scope, kernel.value, "the kernel {s} is for {s}, but no image has that architecture", .{ kernel.value, kernel.key });
        }
        return systems;
    }
};

/// Refuses an image with a file where the system needs one of its own.
fn check_files(scope: Scope, image: *const Image) Error!void {
    for (image.declaration.files.entries) |file| {
        const name = boot.initramfs.reserved_name(file.key) orelse continue;
        return scope.refuse("images", "{s} has the file {s}, but castor needs the path /{s} for the start of the system", .{ image.declaration.name, file.key, name });
    }
}

fn check_kernel(scope: Scope, reader: FileReader, path: []const u8, image: *const Image) Error!void {
    const file = switch (reader.read_start(reader.context, path, boot.pe.header_bytes_max)) {
        .file => |file| file,
        .refused => |refusal| {
            scope.mistake.value = path;
            return scope.refuse_file("kernels", refusal.path, refusal.reason);
        },
    };
    const architecture = image.declaration.architecture;
    if (boot.pe.check_kernel(file.bytes, file.size, architecture)) |problem| switch (problem) {
        .compressed => return refuse_kernel(scope, path, "{s} is compressed with gzip, and UEFI cannot start it. Decompress it first", .{file.path}),
        .no_efi_stub => return refuse_kernel(scope, path, "{s} is not a Linux kernel that UEFI can start. It needs an EFI stub (CONFIG_EFI_STUB)", .{file.path}),
        .other_architecture => return refuse_kernel(scope, path, "{s} is not a kernel for {t}, the architecture of the image {s}", .{ file.path, architecture, image.declaration.name }),
        // Some distributions put the kernel into a section of another EFI program, whose version is 0.
        .no_initramfs => return refuse_kernel(scope, path, "{s} cannot take an initramfs from castor. If it is older than Linux 5.8, use a newer one. If it is an EFI program with the kernel inside, copy its section .linux with objcopy", .{file.path}),
        .incomplete => return refuse_kernel(scope, path, "{s} is not complete: its end is missing. Copy it again", .{file.path}),
    };
    if (file.size > limits.kernel_bytes_max) return refuse_kernel(scope, path, "{s} has more than {d} MiB", .{ file.path, limits.kernel_bytes_max >> 20 });
    // The files take a little less space in the system than in the layer of the image.
    if (file.size + image.layer.size > limits.system_bytes_max) return scope.refuse("images", "the files of {s} and its kernel have more than {d} MiB together, and the system must fit in memory", .{ image.declaration.name, limits.system_bytes_max >> 20 });
}

/// Refuses one path of the kernels, so that castor can show where the file has it.
fn refuse_kernel(scope: Scope, path: []const u8, comptime format: []const u8, arguments: anytype) Error {
    scope.mistake.value = path;
    return scope.refuse("kernels", format, arguments);
}

/// Checks the certificate, and returns the digest of its public key.
fn read_public_key(scope: Scope, reader: FileReader, path: []const u8) Error!oci.Digest {
    const file = switch (reader.read_start(reader.context, path, limits.source_bytes_max)) {
        .file => |file| file,
        .refused => |refusal| return scope.refuse_file("certificate", refusal.path, refusal.reason),
    };
    const Certificate = boot.Certificate;
    // The certificate is shorter than its text, so it can take the place of the text.
    const certificate = Certificate.parse(file.bytes, file.bytes) catch |err| return switch (err) {
        error.InvalidCertificate => scope.refuse("certificate", "{s} is not a certificate in PEM form", .{file.path}),
        error.UnsupportedKey => scope.refuse("certificate", "{s} needs an RSA key of 2048, 3072 or 4096 bits with the public exponent 65537", .{file.path}),
    };
    return oci.Descriptor.of(reader.crypto, certificate.modulus).digest;
}
