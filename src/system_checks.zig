//! What `iso_image` and `disk_image` both check: the command line, the kernel and the files of a system, and the certificate.
const std = @import("std");
const alondra = @import("alondra");
const boot = @import("boot");
const limits = @import("limits.zig");
const oci = @import("oci");
const oci_image = @import("oci_image.zig");

const Error = alondra.Error;
const FileReader = oci_image.FileReader;
const Image = oci_image.Image;
const Scope = @import("image_scope.zig").Scope;

/// A Linux kernel, and the image whose files it starts with.
pub const System = struct {
    image: *const Image,
    /// The path of its kernel on this computer.
    kernel: []const u8,
    /// The digest of the kernel when castor checked it. `castor build` refuses a kernel with another one.
    kernel_digest: oci.Digest,
};

pub const Systems = std.EnumMap(oci.Architecture, System);

/// The names of the parameters that have the image and the kernel.
pub const Parameters = struct { image: []const u8, kernel: []const u8 };

/// An image with a certificate. `castor build` signs all of them with one key.
pub const SignedImage = struct {
    /// Such as `ISO image`.
    kind: []const u8,
    name: []const u8,
    /// The path of the certificate.
    certificate: []const u8,
    /// The digest of the public key in the certificate.
    public_key: oci.Digest,
};

pub const pem_text_reason = "it has the text of a PEM file. Give the path of the file";
pub const pem_name_reason = "it has the text of a PEM file. Give a name such as web-server";

pub fn check_cmdline(scope: Scope, cmdline: []const u8) Error!void {
    if (cmdline.len > limits.kernel_cmdline_characters_max) return scope.refuse("cmdline", "{d} characters are more than {d}", .{ cmdline.len, limits.kernel_cmdline_characters_max });
    for (cmdline) |byte| {
        if (!std.ascii.isPrint(byte)) return scope.refuse("cmdline", "it can have only printable ASCII characters, on one line", .{});
    }
}

/// Refuses a certificate for another key than that of `other`, an image before this one.
pub fn check_same_key(scope: Scope, certificate: []const u8, public_key: oci.Digest, other: SignedImage) Error!void {
    if (std.meta.eql(other.public_key, public_key)) return;
    return scope.refuse("certificate", "{s} and {s}, the certificate of the {s} {s}, are for different private keys. Use certificates for the same key, or put the images in different files", .{ certificate, other.certificate, other.kind, other.name });
}

/// Returns the system of an image and the kernel at `path`. Refuses one that castor cannot start.
pub fn check_system(scope: Scope, reader: FileReader, image: *const Image, path: []const u8, parameters: Parameters) Error!System {
    try check_files(scope, image, parameters.image);
    try check_kernel(scope, reader, image, path, parameters);
    return switch (reader.hash_file(reader.context, path)) {
        .descriptor => |kernel| .{ .image = image, .kernel = path, .kernel_digest = kernel.digest },
        .refused => |refusal| refuse_kernel_file(scope, parameters.kernel, path, refusal),
    };
}

/// Refuses an image with a file where the system needs one of its own.
fn check_files(scope: Scope, image: *const Image, parameter: []const u8) Error!void {
    if (image.reserved_name) |name| return scope.refuse(parameter, "the rootfs of the OCI image {s} has /{s}, but castor needs this path for the start of the system", .{ image.declaration.name, name });
    for (image.declaration.files.entries) |file| {
        const name = boot.initramfs.reserved_name(file.key) orelse continue;
        return scope.refuse(parameter, "the OCI image {s} has the file {s}, but castor needs the path /{s} for the start of the system", .{ image.declaration.name, file.key, name });
    }
}

fn check_kernel(scope: Scope, reader: FileReader, image: *const Image, path: []const u8, parameters: Parameters) Error!void {
    const parameter = parameters.kernel;
    const file = switch (reader.read_start(reader.context, path, boot.pe.header_bytes_max)) {
        .file => |file| file,
        .refused => |refusal| return refuse_kernel_file(scope, parameter, path, refusal),
    };
    const architecture = image.declaration.architecture;
    if (boot.pe.check_kernel(file.bytes, file.size, architecture)) |problem| switch (problem) {
        .compressed => return refuse_kernel(scope, parameter, path, "{s} is compressed with gzip, and UEFI cannot start it. Decompress it first", .{file.path}),
        .no_efi_stub => return refuse_kernel(scope, parameter, path, "{s} is not a Linux kernel that UEFI can start. It needs an EFI stub (CONFIG_EFI_STUB)", .{file.path}),
        .other_architecture => return refuse_kernel(scope, parameter, path, "{s} is not a kernel for {t}, the architecture of the image {s}", .{ file.path, architecture, image.declaration.name }),
        // Some distributions put the kernel into a section of another EFI program, whose version is 0.
        .no_initramfs => return refuse_kernel(scope, parameter, path, "{s} cannot take an initramfs from castor. If it is older than Linux 5.8, use a newer one. If it is an EFI program with the kernel inside, copy its section .linux with objcopy", .{file.path}),
        .incomplete => return refuse_kernel(scope, parameter, path, "{s} is not complete: its end is missing. Copy it again", .{file.path}),
    };
    if (file.size > limits.kernel_bytes_max) return refuse_kernel(scope, parameter, path, "{s} has more than {d} MiB", .{ file.path, limits.kernel_bytes_max >> 20 });
    // The files take a little less space in the system than in the layer of the image.
    if (file.size + image.layer.size > limits.system_bytes_max) return scope.refuse(parameters.image, "the files of {s} and its kernel have more than {d} MiB together, and the system must fit in memory", .{ image.declaration.name, limits.system_bytes_max >> 20 });
}

fn refuse_kernel_file(scope: Scope, parameter: []const u8, path: []const u8, refusal: FileReader.Refusal) Error {
    scope.mistake.value = path;
    return scope.refuse_file(parameter, refusal.path, refusal.reason);
}

/// Refuses the path of a kernel, so that castor can show where the file has it.
pub fn refuse_kernel(scope: Scope, parameter: []const u8, path: []const u8, comptime format: []const u8, arguments: anytype) Error {
    scope.mistake.value = path;
    return scope.refuse(parameter, format, arguments);
}

/// Checks the certificate, and returns the digest of its public key.
pub fn read_public_key(scope: Scope, reader: FileReader, path: []const u8) Error!oci.Digest {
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
