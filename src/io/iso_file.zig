//! Writes an ISO image as one file, and hashes one for its key in a bucket. boot says what the image has.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const KernelCache = @import("kernel_cache.zig").KernelCache;
const LayerFiles = @import("layer_files.zig").LayerFiles;
const system_files = @import("system_files.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const SystemsMemory = [boot.iso.systems_max]boot.iso.SystemParts;

/// An ISO image to build, with the key that signs it.
pub const IsoBuild = struct {
    image: *const castor.Iso,
    signature: system_files.Signature,
    /// Has each kernel that castor compiled for the ISO image. Null when it needs none.
    kernels: ?*const KernelCache = null,

    /// Writes the file `name` in `folder`, and returns its digest. The file appears only when it is complete.
    pub fn write(build: IsoBuild, gpa: Allocator, files: *LayerFiles, folder: Io.Dir, name: []const u8) !oci.Digest {
        const io = files.sources.io;
        // Each kernel can have more than 100 MiB, so its memory is free again before the next ISO image.
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const source: system_files.Source = .{ .files = files, .systems = build.image.systems, .kernels = build.kernels };
        var memory: SystemsMemory = undefined;
        var systems: std.ArrayList(boot.iso.SystemParts) = .initBuffer(&memory);
        var declared = build.image.systems;
        var iterator = declared.iterator();
        while (iterator.next()) |entry| systems.appendAssumeCapacity(system_of(entry.key, try source.read_parts(arena.allocator(), entry.key)));
        const signer = try build.signature.signer(files, arena.allocator());
        const plan = try plan_iso(files, build.image, build.signature.certificate, signer, systems.items);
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

fn write_all(plan: *const boot.iso.Image, blob: *oci.BlobWriter, file: *Io.Writer, source: system_files.Source) !oci.Descriptor {
    try plan.write(&blob.hashed.writer, source);
    const descriptor = try blob.finish();
    try file.flush();
    return descriptor;
}

fn system_of(architecture: oci.Architecture, kernel: boot.unified_kernel.Parts) boot.iso.SystemParts {
    return .{ .kernel = kernel, .installer = system_files.programs_for(architecture).installer };
}

fn plan_iso(files: *const LayerFiles, iso: *const castor.Iso, certificate: boot.Certificate, signer: ?boot.signature.Signer, systems: []const boot.iso.SystemParts) !boot.iso.Image {
    return .init(.{
        .crypto = files.crypto,
        .certificate = certificate.bytes,
        .signer = signer,
        .cmdline = iso.declaration.cmdline,
        .install_on = iso.declaration.install_on,
        .systems = systems,
    });
}

/// The function `hash_iso` of a `castor.FileReader`.
pub fn hash_iso(context: ?*anyopaque, iso: *const castor.Iso) castor.FileReader.Layer {
    const files: *LayerFiles = @ptrCast(@alignCast(context.?));
    var systems = iso.systems;
    var iterator = systems.iterator();
    // The system that a failure is about. An ISO image has one at least.
    var system = iterator.next().?.value.*;
    const descriptor = write_hash(files, iso, &system) catch |err| return .{ .refused = system_files.refusal_of(files, iso.declaration.certificate, system, err) };
    return .{ .descriptor = descriptor };
}

fn write_hash(files: *LayerFiles, iso: *const castor.Iso, current: *castor.Systems.Value) !oci.Descriptor {
    // The memory of `files` stays until the end of castor, and each kernel can have more than 100 MiB.
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const source: system_files.Source = .{ .files = files, .systems = iso.systems };
    var memory: SystemsMemory = undefined;
    var systems: std.ArrayList(boot.iso.SystemParts) = .initBuffer(&memory);
    var declared = iso.systems;
    var iterator = declared.iterator();
    while (iterator.next()) |entry| {
        current.* = entry.value.*;
        systems.appendAssumeCapacity(system_of(entry.key, try source.read_unbuilt_parts(arena.allocator(), entry.key)));
    }
    const plan = try plan_iso(files, iso, try system_files.read_certificate(files, iso.declaration.certificate), null, systems.items);
    var discard_buffer: [64]u8 = undefined;
    var discarding: Io.Writer.Discarding = .init(&discard_buffer);
    var buffer: [64 << 10]u8 = undefined;
    var blob: oci.BlobWriter = .init(files.crypto, &discarding.writer, &buffer);
    return write_all(&plan, &blob, &discarding.writer, source);
}
