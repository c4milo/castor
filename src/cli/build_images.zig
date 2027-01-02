//! `castor build`: writes the images that the files declare, and prints the digest of each one.
const std = @import("std");
const castor = @import("castor");
const io_module = @import("io");

const compile_kernels = @import("kernel_builds.zig").compile_kernels;
const Configuration = castor.Configuration;
const DiskBuild = io_module.disk_file.DiskBuild;
const image_layout = io_module.image_layout;
const Io = std.Io;
const IsoBuild = io_module.iso_file.IsoBuild;
const KernelCache = io_module.kernel_cache.KernelCache;
const LayerFiles = io_module.LayerFiles;
const PrivateKey = io_module.PrivateKey;
const signing = @import("signing.zig");
const source_files = io_module.source_files;

pub const Options = struct {
    /// Where to write the images.
    folder: []const u8,
    /// The path of the private key that signs the images with a certificate, or null.
    key: ?[]const u8,
    /// The container program to use, or null for Docker, and then Podman.
    container_program: ?io_module.kernel_cache.ContainerProgram,
};

const Builder = struct {
    gpa: std.mem.Allocator,
    layers: *LayerFiles,
    environment: *const std.process.Environ.Map,
    options: Options,
    output: *Io.Writer,

    /// Writes each image into a folder with its name, and prints its digest and that folder.
    fn write_images(builder: Builder, images: []const castor.Image) !bool {
        for (images) |*image| {
            const path = try builder.path_of(image.declaration.name);
            builder.write_image(image) catch |err| return builder.refuse_image(path, err);
            try builder.show_image(&image.digest.text(), path);
        }
        return true;
    }

    fn write_image(builder: Builder, image: *const castor.Image) !void {
        const io = builder.layers.sources.io;
        // This path comes from the command line, so a symbolic link in it is the choice of the person.
        var images = try Io.Dir.cwd().createDirPathOpen(io, builder.options.folder, .{});
        defer images.close(io);
        var folder = try image_layout.open_folder(io, images, image.declaration.name);
        defer folder.close(io);
        try image_layout.write(builder.layers, image, folder);
    }

    /// Writes each ISO image or disk image as a file, and prints its digest. The folder exists, because each of these images
    /// has an OCI image, which `write_images` wrote there.
    fn write_files(builder: Builder, builds: anytype) !bool {
        const io = builder.layers.sources.io;
        var folder = try Io.Dir.cwd().openDir(io, builder.options.folder, .{});
        defer folder.close(io);
        for (builds) |one| {
            const name = try std.mem.concat(builder.layers.sources.arena, u8, &.{ one.image.declaration.name, @TypeOf(one.image.*).file_extension });
            const path = try builder.path_of(name);
            const digest = one.write(builder.gpa, builder.layers, folder, name) catch |err| return builder.refuse_image(path, err);
            try builder.show_image(&digest.text(), path);
        }
        return true;
    }

    fn path_of(builder: Builder, name: []const u8) ![]const u8 {
        return std.fs.path.join(builder.layers.sources.arena, &.{ builder.options.folder, name });
    }

    /// Shows the image at once, because a large one takes some time.
    fn show_image(builder: Builder, digest: []const u8, path: []const u8) !void {
        try builder.output.print("{s}  {f}\n", .{ digest, visible(path) });
        try builder.output.flush();
    }

    /// Signs the images and compiles their kernels. It fails with `error.Refused` after it has written why to `reason`.
    fn prepare(builder: Builder, isos: []IsoBuild, disks: []DiskBuild, key: *PrivateKey, reason: *Io.Writer) !?KernelCache {
        const layers = builder.layers;
        const options = builder.options;
        if (options.key != null and !signing.needs_key(isos, disks)) {
            try reason.writeAll("the file declares no ISO image, and no disk image with a certificate, so leave out " ++ signing.key_option);
            return error.Refused;
        }
        try (signing.Signing{ .layers = layers, .key_path = options.key, .reason = reason }).sign(isos, disks, key);
        const kernels = try compile_kernels(layers.sources.io, layers.sources.arena, layers.crypto, builder.environment, isos, disks, options.container_program, reason);
        if (kernels != null or options.container_program == null) return kernels;
        try reason.writeAll("no ISO image and no disk image of the file has a linux_kernel, so leave out --container-program");
        return error.Refused;
    }

    fn refuse_image(builder: Builder, path: []const u8, err: anyerror) bool {
        if (err == error.Refused) {
            const refusal = builder.layers.refusal;
            std.debug.print("castor: cannot read {f}: {s}\n", .{ visible(refusal.path), refusal.reason });
        } else std.debug.print("castor: cannot write {f}: {s}\n", .{ visible(path), source_files.reason(err) });
        return false;
    }
};

/// Builds the images, and returns whether all of it was right. It checks the key before the first write, because a build with
/// a wrong key would leave only some of the images.
pub fn build(builder: Builder, configuration: *const Configuration) !bool {
    const layers = builder.layers;
    const arena = layers.sources.arena;
    const isos = try arena.alloc(IsoBuild, configuration.isos.entries.items.len);
    const disks = try arena.alloc(DiskBuild, configuration.disks.entries.items.len);
    for (isos, configuration.isos.entries.items) |*one, *iso| one.* = .{ .image = iso, .signature = undefined };
    for (disks, configuration.disks.entries.items) |*one, *disk| one.* = .{ .image = disk, .signature = null };
    var reason: Io.Writer.Allocating = .init(builder.gpa);
    defer reason.deinit();
    var key: PrivateKey = undefined;
    defer key.wipe();
    var cache = builder.prepare(isos, disks, &key, &reason.writer) catch |err| {
        if (err != error.Refused) return err;
        std.debug.print("castor: {s}\n", .{reason.written()});
        return false;
    };
    defer if (cache) |*kernels| kernels.close();
    if (cache) |*kernels| {
        for (isos) |*iso| iso.kernels = kernels;
        for (disks) |*disk| disk.kernels = kernels;
    }
    return try builder.write_images(configuration.images.entries.items) and try builder.write_files(isos) and try builder.write_files(disks);
}

fn visible(text: []const u8) castor.VisibleText {
    return .{ .text = text };
}
