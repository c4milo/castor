//! Reads the systems of an ISO image or a disk image for boot, and the certificate and the key that sign them.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const KernelCache = @import("kernel_cache.zig").KernelCache;
const LayerFiles = @import("layer_files.zig").LayerFiles;
const source_files = @import("source_files.zig");

const Io = std.Io;
const Signer = boot.signature.Signer;

/// castor's own programs for the computer that starts the system. The build makes them from src/io/boot_programs/.
const Programs = struct { stub: []const u8, installer: []const u8, init: []const u8 };

pub fn programs_for(architecture: oci.Architecture) Programs {
    return switch (architecture) {
        inline else => |tag| .{
            .stub = @embedFile("stub_" ++ @tagName(tag)),
            .installer = @embedFile("installer_" ++ @tagName(tag)),
            .init = @embedFile("init_" ++ @tagName(tag)),
        },
    };
}

pub fn read_certificate(files: *LayerFiles, path: []const u8) !boot.Certificate {
    const text = try files.read_file(files.sources.arena, path, castor.limits.source_bytes_max);
    return .parse(text, text);
}

/// A certificate, and the key that belongs to it.
pub const Signature = struct {
    certificate: boot.Certificate,
    key: *const boot.PrivateKey,

    /// Checks that the certificate is the one that castor checked before, which has `digest`, and that the key belongs to it. The caller
    /// clears `key_text` and `key`.
    pub fn init(files: *LayerFiles, certificate_path: []const u8, digest: oci.Digest, key_text: []const u8, key: *boot.PrivateKey) !Signature {
        const certificate = try read_certificate(files, certificate_path);
        if (!std.meta.eql(oci.Descriptor.of(files.crypto, certificate.bytes).digest, digest)) return error.CertificateChanged;
        try key.init(files.crypto, key_text, certificate);
        return .{ .certificate = certificate, .key = key };
    }

    pub fn signer(signature: Signature, files: *const LayerFiles, arena: std.mem.Allocator) !Signer {
        return .{
            .crypto = files.crypto,
            .key = signature.key,
            .certificate = signature.certificate,
            .memory = try arena.alloc(u8, Signer.memory_bytes(signature.certificate)),
        };
    }
};

/// Reads the kernel at `path`, and refuses it when castor checked another one before.
fn read_same_kernel(files: *LayerFiles, arena: std.mem.Allocator, path: []const u8, digest: oci.Digest) ![]u8 {
    const kernel = try files.read_file(arena, path, castor.limits.kernel_bytes_max);
    return if (std.meta.eql(oci.Descriptor.of(files.crypto, kernel).digest, digest)) kernel else error.KernelChanged;
}

/// Why castor could not hash a system. The checks of the call read the same files before, so another error than
/// `error.Refused` means that a file changed.
pub fn refusal_of(files: *const LayerFiles, certificate: ?[]const u8, system: castor.Systems.Value, err: anyerror) castor.FileReader.Refusal {
    // For when no single file is known.
    const image: castor.FileReader.Refusal = .{ .path = system.image.declaration.name, .reason = source_files.reason(err) };
    return switch (err) {
        error.Refused => files.refusal,
        error.FilesChanged => image,
        error.InvalidCertificate, error.UnsupportedKey => files.explain(certificate.?, err),
        else => switch (system.kernel) {
            .path => |path| files.explain(path, err),
            .linux_kernel => image,
        },
    };
}

/// Reads the files of each system.
pub const Source = struct {
    files: *LayerFiles,
    systems: castor.Systems,
    /// Null when castor compiled no kernel of the systems.
    kernels: ?*const KernelCache = null,

    /// Checks the files again, because they can change after castor ran the file that names them.
    pub fn read_parts(source: Source, arena: std.mem.Allocator, architecture: oci.Architecture) !boot.unified_kernel.Parts {
        return source.parts_with(architecture, try source.read_kernel(arena, architecture));
    }

    /// The parts of a system for a digest that castor needs before a build. castor has a kernel that it compiles only after
    /// the build, so the digest of its recipe takes its place. A kernel never has these bytes, so a system with the path of a
    /// kernel has another digest.
    pub fn read_unbuilt_parts(source: Source, arena: std.mem.Allocator, architecture: oci.Architecture) !boot.unified_kernel.Parts {
        const kernel = switch (source.systems.get(architecture).?.kernel) {
            .path => try source.read_kernel(arena, architecture),
            .linux_kernel => |kernel| blk: {
                const recipe: castor.KernelRecipe = .{ .kernel = kernel, .architecture = architecture };
                break :blk try arena.dupe(u8, &recipe.digest(source.files.crypto).text());
            },
        };
        return source.parts_with(architecture, kernel);
    }

    fn parts_with(source: Source, architecture: oci.Architecture, kernel: []const u8) !boot.unified_kernel.Parts {
        const files = source.files;
        const system = source.systems.get(architecture).?;
        var buffer: [4096]u8 = undefined;
        var discarding: Io.Writer.Discarding = .init(&buffer);
        const initramfs = try source.write_initramfs(architecture, &discarding.writer);
        // A file that changes after this gives another initramfs when castor writes it.
        const layer = try files.write(system.image.declaration.content(), &discarding.writer);
        if (!std.meta.eql(layer, system.image.layer)) return error.FilesChanged;
        return .{ .architecture = architecture, .stub = programs_for(architecture).stub, .kernel = kernel, .initramfs = initramfs };
    }

    pub fn read_kernel(source: Source, arena: std.mem.Allocator, architecture: oci.Architecture) ![]const u8 {
        const system = source.systems.get(architecture).?;
        const kernel = switch (system.kernel) {
            .path => |path| try read_same_kernel(source.files, arena, path, system.kernel_digest.?),
            .linux_kernel => |kernel| try source.kernels.?.read(arena, .{ .kernel = kernel, .architecture = architecture }),
        };
        // The header can have changed between its check and the digest.
        if (boot.pe.check_kernel(kernel, kernel.len, architecture) != null) return error.KernelChanged;
        return kernel;
    }

    pub fn write_initramfs(source: Source, architecture: oci.Architecture, out: *Io.Writer) !oci.Descriptor {
        return source.files.write_initramfs(source.systems.get(architecture).?.image, programs_for(architecture).init, out);
    }
};
