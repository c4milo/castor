//! Makes the layer of an image from its `rootfs` and its files: a tar file without times. A file of this computer gives only
//! its bytes, and whether it is executable. An entry of the `rootfs` keeps its owner and its permissions too. For an ISO image
//! or a disk image, castor writes the same entries as a compressed initramfs.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const stdx = @import("stdx");
const hash_disk = @import("disk_file.zig").hash_disk;
const hash_iso = @import("iso_file.zig").hash_iso;
const image_tree = @import("image_tree.zig");
const source_files = @import("source_files.zig");

const Allocator = std.mem.Allocator;
const FileReader = castor.FileReader;
const ImageContent = castor.ImageContent;
const Io = std.Io;
const SourceFiles = source_files.SourceFiles;
const Tree = image_tree.Tree;

const executable_mode = image_tree.executable_mode;
/// The mode of any other file.
const file_mode = 0o644;
/// Compresses an initramfs. Its bytes do not depend on the computer. It is large, about 4 MiB.
const Compressor = stdx.compress.zstd.IoWriter(.{});

pub const LayerFiles = struct {
    /// The paths on this computer start at its folder.
    sources: *const SourceFiles,
    crypto: stdx.crypto.Context,
    /// Why the last call gave `error.Refused`.
    refusal: FileReader.Refusal = undefined,

    pub fn reader(files: *LayerFiles) FileReader {
        return .{ .context = files, .read_program = read_program, .hash_layer = hash_layer, .read_start = read_start, .hash_file = hash_file, .hash_disk = hash_disk, .hash_iso = hash_iso, .crypto = files.crypto };
    }

    fn read_program(context: ?*anyopaque, content: ImageContent, path: []const u8) FileReader.Program {
        const files: *LayerFiles = @ptrCast(@alignCast(context.?));
        var tree: Tree = undefined;
        defer tree.deinit();
        tree.init(files, content) catch return .{ .refused = files.refusal };
        const node = tree.find_file(path) orelse return .missing;
        const source = node.source orelse {
            const header = tree.read_header(node) catch return .{ .refused = files.refusal };
            // The message then names the program and not the tar file.
            return .{ .file = .{ .path = path, .header = header } };
        };
        const header = files.read_header(source) catch |err| return .{ .refused = files.explain(source, err) };
        return .{ .file = .{ .path = files.sources.shown_path(source), .header = header } };
    }

    fn read_start(context: ?*anyopaque, path: []const u8, bytes_max: usize) FileReader.Start {
        const files: *const LayerFiles = @ptrCast(@alignCast(context.?));
        const start = files.read_bytes(files.sources.arena, path, bytes_max) catch |err| return .{ .refused = files.explain(path, err) };
        return .{ .file = .{ .path = files.sources.shown_path(path), .bytes = start.bytes, .size = start.size } };
    }

    fn hash_file(context: ?*anyopaque, path: []const u8) FileReader.Layer {
        const files: *const LayerFiles = @ptrCast(@alignCast(context.?));
        return .{ .descriptor = files.read_digest(path) catch |err| return .{ .refused = files.explain(path, err) } };
    }

    /// Hashes a file without its bytes in memory, because a kernel can have more than 100 MiB.
    fn read_digest(files: *const LayerFiles, path: []const u8) !oci.Descriptor {
        const io = files.sources.io;
        const file = try files.open(path);
        defer file.close(io);
        var discard_buffer: [64]u8 = undefined;
        var discarding: Io.Writer.Discarding = .init(&discard_buffer);
        var blob_buffer: [64 << 10]u8 = undefined;
        var blob: oci.BlobWriter = .init(files.crypto, &discarding.writer, &blob_buffer);
        var file_buffer: [4096]u8 = undefined;
        var file_reader = file.reader(io, &file_buffer);
        _ = file_reader.interface.streamRemaining(&blob.hashed.writer) catch |err|
            return if (err == error.ReadFailed) file_reader.err orelse err else err;
        return blob.finish();
    }

    fn hash_layer(context: ?*anyopaque, content: ImageContent) FileReader.ImageLayer {
        const files: *LayerFiles = @ptrCast(@alignCast(context.?));
        var tree: Tree = undefined;
        defer tree.deinit();
        tree.init(files, content) catch return .{ .refused = files.refusal };
        var buffer: [4096]u8 = undefined;
        var discarding: Io.Writer.Discarding = .init(&buffer);
        const descriptor = files.write_layer(&tree, &discarding.writer) catch |err| switch (err) {
            error.Refused => return .{ .refused = files.refusal },
            error.WriteFailed => unreachable,
        };
        return .{ .layer = .{ .descriptor = descriptor, .reserved_name = tree.reserved_name() } };
    }

    /// Writes the layer to `out`, and returns its descriptor. The order of the files in `content` does not change the layer.
    pub fn write(files: *LayerFiles, content: ImageContent, out: *Io.Writer) error{ Refused, WriteFailed }!oci.Descriptor {
        var tree: Tree = undefined;
        defer tree.deinit();
        try tree.init(files, content);
        return files.write_layer(&tree, out);
    }

    fn write_layer(files: *LayerFiles, tree: *Tree, out: *Io.Writer) error{ Refused, WriteFailed }!oci.Descriptor {
        var buffer: [64 << 10]u8 = undefined;
        var blob: oci.BlobWriter = .init(files.crypto, out, &buffer);
        var layer: oci.tar.Writer = .{ .out = &blob.hashed.writer };
        try files.write_entries(tree, &layer);
        try layer.finish();
        return blob.finish();
    }

    /// Writes the initramfs of a system, compressed with zstd: `init_program`, and then the files and the entrypoint of the image.
    pub fn write_initramfs(files: *LayerFiles, image: *const castor.Image, init_program: []const u8, out: *Io.Writer) error{ Refused, WriteFailed }!oci.Descriptor {
        var tree: Tree = undefined;
        defer tree.deinit();
        try tree.init(files, image.declaration.content());
        var buffer: [64 << 10]u8 = undefined;
        var blob: oci.BlobWriter = .init(files.crypto, out, &buffer);
        const compressor = tree.arena.allocator().create(Compressor) catch |err| return files.refuse_path(image.declaration.name, err);
        var compressor_buffer: [64 << 10]u8 = undefined;
        compressor.init(&blob.hashed.writer, &compressor_buffer, files.crypto.features);
        var archive: boot.initramfs.Archive = .{ .out = &compressor.interface };
        try archive.start(init_program, image.declaration.entrypoint);
        try files.write_entries(&tree, &archive);
        try archive.end();
        try compressor.finish();
        return blob.finish();
    }

    /// Writes the entries and their folders to an `oci.tar.Writer` or an `initramfs.Archive`, in the order of the tree.
    fn write_entries(files: *LayerFiles, tree: *Tree, archive: anytype) error{ Refused, WriteFailed }!void {
        var buffer: [64 << 10]u8 = undefined;
        var rootfs: ?Io.File.Reader = if (tree.rootfs) |file| file.reader(files.sources.io, &buffer) else null;
        var previous: oci.tar.Entry = .{ .kind = .folder, .path = "", .mode = executable_mode };
        for (tree.nodes.items) |*node| {
            write_folders(archive, previous, node.entry.path) catch |err| return files.refuse(node.source orelse tree.rootfs_path, err);
            if (node.source) |source| {
                files.write_file(archive, node.entry, source) catch |err| return files.refuse(source, err);
            } else write_rootfs_entry(archive, node.entry, &rootfs.?) catch |err| return files.refuse(tree.rootfs_path, err);
            previous = node.entry;
        }
    }

    fn refuse(files: *LayerFiles, path: []const u8, err: anyerror) error{ Refused, WriteFailed } {
        if (err == error.WriteFailed) return error.WriteFailed;
        return files.refuse_path(path, err);
    }

    pub fn explain(files: *const LayerFiles, path: []const u8, err: anyerror) FileReader.Refusal {
        return .{ .path = files.sources.shown_path(path), .reason = source_files.reason(err) };
    }

    fn write_file(files: *const LayerFiles, archive: anytype, entry: oci.tar.Entry, path: []const u8) !void {
        const io = files.sources.io;
        const file = try files.open(path);
        defer file.close(io);
        const stat = try file.stat(io);
        var buffer: [64 << 10]u8 = undefined;
        var file_reader = file.reader(io, &buffer);
        var found = entry;
        found.mode = if (is_executable(stat)) executable_mode else file_mode;
        found.size = stat.size;
        archive.write_entry(found, &file_reader.interface) catch |err| return if (err == error.ReadFailed) file_reader.err orelse err else err;
    }

    pub fn open(files: *const LayerFiles, path: []const u8) !Io.File {
        try files.sources.check_path(path);
        const folder = files.sources.folder;
        // To open a pipe would wait for its other end.
        const stat = try folder.statFile(files.sources.io, path, .{ .follow_symlinks = false });
        if (stat.kind == .directory) return error.IsDir;
        if (stat.kind != .file) return error.NotFile;
        return folder.openFile(files.sources.io, path, .{ .follow_symlinks = false });
    }

    fn read_header(files: *const LayerFiles, path: []const u8) ![]const u8 {
        const start = try files.read_bytes(files.sources.arena, path, oci.executable.header_bytes);
        return if (start.is_executable) start.bytes else error.NotExecutable;
    }

    const Start = struct { bytes: []u8, size: u64, is_executable: bool };

    /// Reads the first bytes of a file.
    fn read_bytes(files: *const LayerFiles, arena: Allocator, path: []const u8, bytes_max: usize) !Start {
        const io = files.sources.io;
        const file = try files.open(path);
        defer file.close(io);
        const stat = try file.stat(io);
        const bytes = try arena.alloc(u8, @intCast(@min(stat.size, bytes_max)));
        return .{ .bytes = bytes[0..try file.readPositionalAll(io, bytes, 0)], .size = stat.size, .is_executable = is_executable(stat) };
    }

    /// Reads a whole file that `iso_image` or `disk_image` names.
    pub fn read_file(files: *LayerFiles, arena: Allocator, path: []const u8, bytes_max: u64) error{Refused}![]u8 {
        const start = files.read_bytes(arena, path, @intCast(bytes_max)) catch |err| return files.refuse_path(path, err);
        // castor checked the size when it ran the file.
        return if (start.size <= bytes_max) start.bytes else files.refuse_path(path, error.EndOfStream);
    }

    pub fn refuse_path(files: *LayerFiles, path: []const u8, err: anyerror) error{Refused} {
        files.refusal = files.explain(path, err);
        return error.Refused;
    }
};

fn write_rootfs_entry(archive: anytype, entry: oci.tar.Entry, rootfs: *Io.File.Reader) !void {
    if (entry.kind != .file) return archive.write_entry(entry, null);
    try rootfs.seekTo(entry.offset);
    archive.write_entry(entry, &rootfs.interface) catch |err| return if (err == error.ReadFailed) rootfs.err orelse err else err;
}

/// Writes each folder of `path` that `previous`, the entry before it, is not in, for the folders without an entry of their own.
/// In the order of the tree, the files of one folder follow each other, so this writes each folder once.
fn write_folders(archive: anytype, previous: oci.tar.Entry, path: []const u8) !void {
    var start: usize = 0;
    while (std.mem.findScalarPos(u8, path, start, '/')) |slash| : (start = slash + 1) {
        const folder = path[0..slash];
        if (!is_in_folder(previous, folder)) try archive.write_entry(.{ .kind = .folder, .path = folder, .mode = executable_mode }, null);
    }
}

/// Whether the entry is the folder, or below it.
fn is_in_folder(entry: oci.tar.Entry, folder: []const u8) bool {
    const rest = std.mem.cutPrefix(u8, entry.path, folder) orelse return false;
    return if (rest.len == 0) entry.kind == .folder else rest[0] == '/';
}

fn is_executable(stat: Io.File.Stat) bool {
    return stat.permissions.toMode() & 0o100 != 0;
}
