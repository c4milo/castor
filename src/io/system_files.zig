//! Reads the systems of an ISO image or a disk image for boot, and the certificate and the key that sign them.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const LayerFiles = @import("layer_files.zig").LayerFiles;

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

    /// Checks that the key belongs to the certificate. The caller clears `key_text` and `key`.
    pub fn init(files: *LayerFiles, certificate_path: []const u8, key_text: []const u8, key: *boot.PrivateKey) !Signature {
        const certificate = try read_certificate(files, certificate_path);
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

/// Reads the files of each system.
pub const Source = struct {
    files: *LayerFiles,
    systems: castor.Systems,

    /// Checks the files again, because they can change after castor ran the file that names them.
    pub fn read_parts(source: Source, arena: std.mem.Allocator, architecture: oci.Architecture) !boot.unified_kernel.Parts {
        const files = source.files;
        const system = source.systems.get(architecture).?;
        var buffer: [4096]u8 = undefined;
        var discarding: Io.Writer.Discarding = .init(&buffer);
        const initramfs = try source.write_initramfs(architecture, &discarding.writer);
        // A file that changes after this gives another initramfs when castor writes it.
        const layer = try files.write(system.image.declaration.content(), &discarding.writer);
        if (!std.meta.eql(layer, system.image.layer)) return error.FilesChanged;
        const kernel = try files.read_file(arena, system.kernel, castor.limits.kernel_bytes_max);
        const digest = oci.Descriptor.of(files.crypto, kernel).digest;
        if (!std.meta.eql(digest, system.kernel_digest)) return error.KernelChanged;
        // The header can have changed between its check and the digest.
        if (boot.pe.check_kernel(kernel, kernel.len, architecture) != null) return error.KernelChanged;
        return .{ .architecture = architecture, .stub = programs_for(architecture).stub, .kernel = kernel, .initramfs = initramfs };
    }

    pub fn write_initramfs(source: Source, architecture: oci.Architecture, out: *Io.Writer) !oci.Descriptor {
        return source.files.write_initramfs(source.systems.get(architecture).?.image, programs_for(architecture).init, out);
    }
};
