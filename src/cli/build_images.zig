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
const LayerFiles = io_module.LayerFiles;
const PrivateKey = io_module.PrivateKey;
const Signature = io_module.system_files.Signature;
const source_files = io_module.source_files;

pub const key_option = "--secure-boot-key";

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

    fn refuse_image(builder: Builder, path: []const u8, err: anyerror) bool {
        if (err == error.Refused) {
            const refusal = builder.layers.refusal;
            std.debug.print("castor: cannot read {f}: {s}\n", .{ visible(refusal.path), refusal.reason });
        } else std.debug.print("castor: cannot write {f}: {s}\n", .{ visible(path), source_files.reason(err) });
        return false;
    }

    /// Checks that the key belongs to the certificate of an image, or prints what is wrong.
    fn sign_with(builder: Builder, signed: Signed, key_text: []const u8, key: *PrivateKey) ?Signature {
        return Signature.init(builder.layers, signed.certificate, key_text, key) catch |err| {
            refuse_signature(builder.layers, signed, builder.options.key.?, err);
            return null;
        };
    }
};

/// A file that castor signs.
const Signed = struct {
    name: []const u8,
    extension: []const u8,
    certificate: []const u8,

    fn of(image: anytype) ?Signed {
        const certificate: ?[]const u8 = image.declaration.certificate;
        return .{ .name = image.declaration.name, .extension = @TypeOf(image.*).file_extension, .certificate = certificate orelse return null };
    }

    fn first(configuration: *const Configuration) ?Signed {
        for (configuration.isos.entries.items) |*iso| return .of(iso);
        for (configuration.disks.entries.items) |*disk| return Signed.of(disk) orelse continue;
        return null;
    }
};

/// Builds the images, and returns whether all of it was right. It checks the key before the first write, because a build with
/// a wrong key would leave only some of the images.
pub fn build(builder: Builder, configuration: *const Configuration) !bool {
    const layers = builder.layers;
    const arena = layers.sources.arena;
    const isos = try arena.alloc(IsoBuild, configuration.isos.entries.items.len);
    const disks = try arena.alloc(DiskBuild, configuration.disks.entries.items.len);
    // The certificates have the same key, so each image uses this one.
    var key: PrivateKey = undefined;
    defer key.wipe();
    if (!try prepare(builder, configuration, isos, disks, &key)) return false;
    var cache = compile_kernels(layers.sources.io, arena, layers.crypto, builder.environment, configuration, builder.options.container_program) catch return false;
    defer if (cache) |*kernels| kernels.close();
    if (cache) |*kernels| {
        for (isos) |*iso| iso.kernels = kernels;
        for (disks) |*disk| disk.kernels = kernels;
    }
    return try builder.write_images(configuration.images.entries.items) and try builder.write_files(isos) and try builder.write_files(disks);
}

/// Fills the lists of the images to build. Returns whether the key is right, after it has printed what is wrong.
fn prepare(builder: Builder, configuration: *const Configuration, isos: []IsoBuild, disks: []DiskBuild, key: *PrivateKey) !bool {
    const layers = builder.layers;
    for (disks, configuration.disks.entries.items) |*one, *disk| one.* = .{ .image = disk, .signature = null };
    const signed = Signed.first(configuration) orelse {
        if (builder.options.key == null) return true;
        std.debug.print("castor: the file declares no ISO image, and no disk image with a certificate, so leave out {s}\n", .{key_option});
        return false;
    };
    const key_path = builder.options.key orelse {
        std.debug.print("castor: {f}{s} needs the private key of the certificate {f}. Give its path with {s} <key file>\n", .{ visible(signed.name), signed.extension, visible(layers.sources.shown_path(signed.certificate)), key_option });
        return false;
    };
    const key_memory = try layers.sources.arena.alloc(u8, castor.limits.source_bytes_max);
    defer std.crypto.secureZero(u8, key_memory);
    const key_text = Io.Dir.cwd().readFile(layers.sources.io, key_path, key_memory) catch |err| return refuse_key(key_path, source_files.reason(err));
    for (isos, configuration.isos.entries.items) |*one, *iso| {
        one.* = .{ .image = iso, .signature = builder.sign_with(Signed.of(iso).?, key_text, key) orelse return false };
    }
    for (disks) |*one| {
        one.signature = builder.sign_with(Signed.of(one.image) orelse continue, key_text, key) orelse return false;
    }
    return true;
}

fn visible(text: []const u8) castor.VisibleText {
    return .{ .text = text };
}

fn refuse_key(path: []const u8, reason: []const u8) bool {
    std.debug.print("castor: cannot sign with {f}: {s}\n", .{ visible(path), reason });
    return false;
}

fn refuse_signature(layers: *const LayerFiles, signed: Signed, path: []const u8, err: anyerror) void {
    const certificate = visible(layers.sources.shown_path(signed.certificate));
    switch (err) {
        error.InvalidKey => _ = refuse_key(path, "it has no complete PRIVATE KEY block in PEM form. To convert an RSA key, run openssl pkey -in <key file> -out <new file>"),
        error.EncryptedKey => _ = refuse_key(path, "a password protects it, and castor cannot ask for one"),
        error.OtherKey => std.debug.print("castor: cannot sign {f}{s} with {f}: it is not the RSA private key of the certificate {f}\n", .{ visible(signed.name), signed.extension, visible(path), certificate }),
        else => std.debug.print("castor: cannot sign {f}{s}: the certificate {f} changed while castor ran\n", .{ visible(signed.name), signed.extension, certificate }),
    }
}
