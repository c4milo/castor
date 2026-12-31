//! Writes an ISO image as one file. boot says what the image has.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const LayerFiles = @import("layer_files.zig").LayerFiles;

const Io = std.Io;
pub const PrivateKey = boot.PrivateKey;

/// castor's own programs for the computer that the ISO image starts. The build makes them from src/io/boot_programs/.
const Programs = struct { stub: []const u8, installer: []const u8, init: []const u8 };

fn programs_for(architecture: oci.Architecture) Programs {
    return switch (architecture) {
        inline else => |tag| .{
            .stub = @embedFile("stub_" ++ @tagName(tag)),
            .installer = @embedFile("installer_" ++ @tagName(tag)),
            .init = @embedFile("init_" ++ @tagName(tag)),
        },
    };
}

/// An ISO image to build, with the key that signs it.
pub const IsoBuild = struct {
    iso: *const castor.Iso,
    certificate: boot.Certificate,
    key: *const PrivateKey,

    /// Checks that the key belongs to the certificate. The caller clears `key_text` and `key`.
    pub fn init(files: *LayerFiles, iso: *const castor.Iso, key_text: []const u8, key: *PrivateKey) !IsoBuild {
        const text = try files.read_file(files.sources.arena, iso.declaration.certificate, castor.limits.source_bytes_max);
        const certificate: boot.Certificate = try .parse(text, text);
        try key.init(files.crypto, key_text, certificate);
        return .{ .iso = iso, .certificate = certificate, .key = key };
    }

    /// Writes the file `name` in `folder`, and returns its digest. The file appears only when it is complete.
    pub fn write(build: IsoBuild, gpa: std.mem.Allocator, files: *LayerFiles, folder: Io.Dir, name: []const u8) !oci.Digest {
        const io = files.sources.io;
        // Each kernel can have more than 100 MiB, so its memory is free again before the next ISO image.
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const source: Source = .{ .files = files, .iso = build.iso };
        var memory: [boot.iso.systems_max]boot.iso.SystemParts = undefined;
        var systems: std.ArrayList(boot.iso.SystemParts) = .initBuffer(&memory);
        var declared = build.iso.systems;
        var iterator = declared.iterator();
        while (iterator.next()) |entry| systems.appendAssumeCapacity(try source.read_parts(arena.allocator(), entry.key, entry.value.*));
        const plan: boot.iso.Image = try .init(.{
            .signer = .{
                .crypto = files.crypto,
                .key = build.key,
                .certificate = build.certificate,
                .memory = try arena.allocator().alloc(u8, boot.signature.Signer.memory_bytes(build.certificate)),
            },
            .cmdline = build.iso.declaration.cmdline,
            .systems = systems.items,
        });
        var file = try folder.createFileAtomic(io, name, .{ .replace = true });
        defer file.deinit(io);
        var file_buffer: [64 << 10]u8 = undefined;
        var writer = file.file.writerStreaming(io, &file_buffer);
        var buffer: [64 << 10]u8 = undefined;
        var blob: oci.BlobWriter = .init(files.crypto, &writer.interface, &buffer);
        const descriptor = write_all(&plan, &blob, &writer.interface, source) catch |err| return if (err == error.WriteFailed) writer.err orelse err else err;
        try file.replace(io);
        return descriptor.digest;
    }
};

fn write_all(plan: *const boot.iso.Image, blob: *oci.BlobWriter, file: *Io.Writer, source: Source) !oci.Descriptor {
    try plan.write(&blob.hashed.writer, source);
    const descriptor = try blob.finish();
    try file.flush();
    return descriptor;
}

/// Reads the files of each system for boot.
const Source = struct {
    files: *LayerFiles,
    iso: *const castor.Iso,

    /// Checks the files again, because they can change after castor ran the file that names them.
    fn read_parts(source: Source, arena: std.mem.Allocator, architecture: oci.Architecture, system: castor.Iso.System) !boot.iso.SystemParts {
        const files = source.files;
        var buffer: [4096]u8 = undefined;
        var discarding: Io.Writer.Discarding = .init(&buffer);
        const initramfs = try source.write_initramfs(architecture, &discarding.writer);
        // A file that changes after this gives another initramfs when castor writes it.
        const layer = try files.write(system.image.declaration.files, &discarding.writer);
        if (!std.meta.eql(layer, system.image.layer)) return error.FilesChanged;
        const kernel = try files.read_file(arena, system.kernel, castor.limits.kernel_bytes_max);
        if (boot.pe.check_kernel(kernel, kernel.len, architecture) != null) return error.KernelChanged;
        const programs = programs_for(architecture);
        return .{ .architecture = architecture, .stub = programs.stub, .installer = programs.installer, .kernel = kernel, .initramfs = initramfs };
    }

    pub fn write_initramfs(source: Source, architecture: oci.Architecture, out: *Io.Writer) !oci.Descriptor {
        return source.files.write_initramfs(source.iso.systems.get(architecture).?.image, programs_for(architecture).init, out);
    }
};
