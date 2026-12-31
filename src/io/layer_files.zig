//! Makes the layer of an image from its files: a tar file that depends only on the paths in the image, on the bytes, and
//! on which files are executable. It leaves out times, owners and every other permission. For an ISO image or a disk
//! image, it writes the same files as an initramfs.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const stdx = @import("stdx");
const hash_disk = @import("disk_file.zig").hash_disk;
const source_files = @import("source_files.zig");

const Allocator = std.mem.Allocator;
const FileReader = castor.FileReader;
const ImageFiles = castor.ImageFiles;
const Io = std.Io;
const SourceFiles = source_files.SourceFiles;

/// The mode of a folder and of an executable file.
const executable_mode = 0o755;
/// The mode of any other file.
const file_mode = 0o644;

const File = ImageFiles.Entry;

pub const LayerFiles = struct {
    /// The paths on this computer start at its folder.
    sources: *const SourceFiles,
    crypto: stdx.crypto.Context,
    /// Why the last call gave `error.Refused`.
    refusal: FileReader.Refusal = undefined,

    pub fn reader(files: *LayerFiles) FileReader {
        return .{ .context = files, .read_program = read_program, .hash_layer = hash_layer, .read_start = read_start, .hash_file = hash_file, .hash_disk = hash_disk, .crypto = files.crypto };
    }

    fn read_program(context: ?*anyopaque, path: []const u8) FileReader.Program {
        const files: *const LayerFiles = @ptrCast(@alignCast(context.?));
        const header = files.read_header(path) catch |err| return .{ .refused = files.explain(path, err) };
        return .{ .file = .{ .path = files.sources.shown_path(path), .header = header } };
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

    fn hash_layer(context: ?*anyopaque, image_files: ImageFiles) FileReader.Layer {
        const files: *LayerFiles = @ptrCast(@alignCast(context.?));
        var buffer: [4096]u8 = undefined;
        var discarding: Io.Writer.Discarding = .init(&buffer);
        return .{ .descriptor = files.write(image_files, &discarding.writer) catch |err| switch (err) {
            error.Refused => return .{ .refused = files.refusal },
            error.WriteFailed => unreachable,
        } };
    }

    /// Writes the layer to `out`, and returns its descriptor. The order of `image_files` does not change the layer.
    pub fn write(files: *LayerFiles, image_files: ImageFiles, out: *Io.Writer) error{ Refused, WriteFailed }!oci.Descriptor {
        var buffer: [64 << 10]u8 = undefined;
        var blob: oci.BlobWriter = .init(files.crypto, out, &buffer);
        var layer: Layer = .{ .tar = .{ .underlying_writer = &blob.hashed.writer } };
        try files.write_entries(image_files, &layer);
        try layer.tar.finishPedantically();
        return blob.finish();
    }

    /// Writes the initramfs of a system: `init_program`, and then the files and the entrypoint of the image.
    pub fn write_initramfs(files: *LayerFiles, image: *const castor.Image, init_program: []const u8, out: *Io.Writer) error{ Refused, WriteFailed }!oci.Descriptor {
        var buffer: [64 << 10]u8 = undefined;
        var blob: oci.BlobWriter = .init(files.crypto, out, &buffer);
        var archive: boot.initramfs.Archive = .{ .out = &blob.hashed.writer };
        try archive.start(init_program, image.declaration.entrypoint);
        try files.write_entries(image.declaration.files, &archive);
        try archive.end();
        return blob.finish();
    }

    /// Writes the files and their folders to a `Layer` or an `initramfs.Archive`, in the order of their paths.
    fn write_entries(files: *LayerFiles, image_files: ImageFiles, archive: anytype) error{ Refused, WriteFailed }!void {
        var memory: [castor.limits.list_elements_max]File = undefined;
        const sorted = memory[0..image_files.entries.len];
        @memcpy(sorted, image_files.entries);
        std.mem.sort(File, sorted, {}, is_before);
        var previous: []const u8 = "/";
        for (sorted) |file| {
            write_folders(archive, previous, file.key) catch |err| return files.refuse(file, err);
            files.write_file(archive, file) catch |err| return files.refuse(file, err);
            previous = file.key;
        }
    }

    fn refuse(files: *LayerFiles, file: File, err: anyerror) error{ Refused, WriteFailed } {
        if (err == error.WriteFailed) return error.WriteFailed;
        return files.refuse_path(file.value, err);
    }

    pub fn explain(files: *const LayerFiles, path: []const u8, err: anyerror) FileReader.Refusal {
        return .{ .path = files.sources.shown_path(path), .reason = source_files.reason(err) };
    }

    fn write_file(files: *const LayerFiles, archive: anytype, image_file: File) !void {
        const io = files.sources.io;
        const file = try files.open(image_file.value);
        defer file.close(io);
        const stat = try file.stat(io);
        var buffer: [64 << 10]u8 = undefined;
        var file_reader = file.reader(io, &buffer);
        archive.write_file(image_file.key[1..], if (is_executable(stat)) executable_mode else file_mode, stat.size, &file_reader.interface) catch |err|
            return if (err == error.ReadFailed) file_reader.err orelse err else err;
    }

    fn open(files: *const LayerFiles, path: []const u8) !Io.File {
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

    fn refuse_path(files: *LayerFiles, path: []const u8, err: anyerror) error{Refused} {
        files.refusal = files.explain(path, err);
        return error.Refused;
    }
};

/// The files of an image as a tar file. It has the same functions as `initramfs.Archive`.
const Layer = struct {
    tar: std.tar.Writer,

    fn write_folder(layer: *Layer, path: []const u8) !void {
        try layer.tar.writeDir(path, .{ .mode = executable_mode });
    }

    fn write_file(layer: *Layer, path: []const u8, mode: u32, size: u64, reader: *Io.Reader) !void {
        try layer.tar.writeFileStream(path, size, reader, .{ .mode = mode });
    }
};

/// Writes each folder of `path` that `previous`, the file before it, is not in. In the order of the paths, the files of one folder
/// follow each other, so this writes each folder once.
fn write_folders(archive: anytype, previous: []const u8, path: []const u8) !void {
    var end: usize = 0;
    while (std.mem.findScalarPos(u8, path, end + 1, '/')) |slash| {
        if (!std.mem.startsWith(u8, previous, path[0 .. slash + 1])) try archive.write_folder(path[1..slash]);
        end = slash;
    }
}

fn is_before(_: void, a: File, b: File) bool {
    return std.mem.lessThan(u8, a.key, b.key);
}

fn is_executable(stat: Io.File.Stat) bool {
    return stat.permissions.toMode() & 0o100 != 0;
}
