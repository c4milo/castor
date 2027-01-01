//! Writes an ISO image as one file. boot says what the image has.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const KernelCache = @import("kernel_cache.zig").KernelCache;
const LayerFiles = @import("layer_files.zig").LayerFiles;
const system_files = @import("system_files.zig");

const Io = std.Io;

/// An ISO image to build, with the key that signs it.
pub const IsoBuild = struct {
    image: *const castor.Iso,
    signature: system_files.Signature,
    /// Has each kernel that castor compiled for the ISO image. Null when it needs none.
    kernels: ?*const KernelCache = null,

    /// Writes the file `name` in `folder`, and returns its digest. The file appears only when it is complete.
    pub fn write(build: IsoBuild, gpa: std.mem.Allocator, files: *LayerFiles, folder: Io.Dir, name: []const u8) !oci.Digest {
        const io = files.sources.io;
        // Each kernel can have more than 100 MiB, so its memory is free again before the next ISO image.
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const source: system_files.Source = .{ .files = files, .systems = build.image.systems, .kernels = build.kernels };
        var memory: [boot.iso.systems_max]boot.iso.SystemParts = undefined;
        var systems: std.ArrayList(boot.iso.SystemParts) = .initBuffer(&memory);
        var declared = build.image.systems;
        var iterator = declared.iterator();
        while (iterator.next()) |entry| systems.appendAssumeCapacity(.{
            .kernel = try source.read_parts(arena.allocator(), entry.key),
            .installer = system_files.programs_for(entry.key).installer,
        });
        const plan: boot.iso.Image = try .init(.{
            .signer = try build.signature.signer(files, arena.allocator()),
            .cmdline = build.image.declaration.cmdline,
            .install_on = build.image.declaration.install_on,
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

fn write_all(plan: *const boot.iso.Image, blob: *oci.BlobWriter, file: *Io.Writer, source: system_files.Source) !oci.Descriptor {
    try plan.write(&blob.hashed.writer, source);
    const descriptor = try blob.finish();
    try file.flush();
    return descriptor;
}
