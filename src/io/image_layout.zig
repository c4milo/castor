//! Writes an image as an OCI image layout: a folder with the blobs of the image, and `index.json`, which names it.
const std = @import("std");
const castor = @import("castor");
const oci = @import("oci");
const LayerFiles = @import("layer_files.zig").LayerFiles;

const Dir = std.Io.Dir;

/// Writes the image into `folder`. Each file appears only when it is complete, and `index.json` is the last one. If a build
/// stops early, `index.json` still names the image of the build before, or does not exist after a first build.
pub fn write(files: *LayerFiles, image: *const castor.Image, folder: Dir) !void {
    var memory: [castor.limits.image_documents_bytes]u8 = undefined;
    // The evaluation wrote the same documents.
    const documents = image.write_documents(files.crypto, &memory) catch unreachable;
    const io = files.sources.io;
    try check_is_layout(io, folder);
    // The first file, so that a build after one that stopped early finds a layout.
    try write_file(files, folder, "oci-layout", oci.layout_file);
    var parent = try open_folder(io, folder, oci.blobs_folders[0]);
    defer parent.close(io);
    var blobs = try open_folder(io, parent, oci.blobs_folders[1]);
    defer blobs.close(io);
    try write_layer(files, image, blobs);
    try write_blob(files, blobs, documents.configuration);
    try write_blob(files, blobs, documents.manifest);
    try write_file(files, folder, "manifest.json", documents.docker_manifest);
    try write_file(files, folder, "index.json", documents.index);
}

/// Opens the folder `name` in `parent`, and makes it first when there is none. castor writes nothing through a symbolic
/// link here, because a link in a repository could lead to a folder outside.
pub fn open_folder(io: std.Io, parent: Dir, name: []const u8) !Dir {
    parent.createDir(io, name, .default_dir) catch |err| if (err != error.PathAlreadyExists) return err;
    return parent.openDir(io, name, .{ .follow_symlinks = false, .iterate = true });
}

/// Refuses a folder whose files castor did not write, because the image could replace some of them.
fn check_is_layout(io: std.Io, folder: Dir) !void {
    // An index of castor is shorter. Of a longer one, this reads the start, which has another form.
    var buffer: [1024]u8 = undefined;
    if (folder.readFile(io, "index.json", &buffer)) |index| {
        return if (oci.is_own_index(index)) {} else error.NotImageLayout;
    } else |err| if (err != error.FileNotFound) return err;
    // A build that stopped early leaves a layout with no index.
    if (folder.access(io, "oci-layout", .{})) |_| return else |err| if (err != error.FileNotFound) return err;
    var entries = folder.iterate();
    if (try entries.next(io) != null) return error.NotImageLayout;
}

fn write_layer(files: *LayerFiles, image: *const castor.Image, blobs: Dir) !void {
    const name = image.layer.digest.hex();
    var file = try blobs.createFileAtomic(files.sources.io, &name, .{ .replace = true });
    defer file.deinit(files.sources.io);
    var buffer: [4096]u8 = undefined;
    var writer = file.file.writer(files.sources.io, &buffer);
    const written = files.write(image.declaration.content(), &writer.interface) catch |err| return write_error(&writer, err);
    writer.interface.flush() catch |err| return write_error(&writer, err);
    if (!std.meta.eql(written, image.layer)) return error.FilesChanged;
    try file.replace(files.sources.io);
}

/// The error of the system, when the layer failed because castor could not write it.
fn write_error(writer: *const std.Io.File.Writer, err: anyerror) anyerror {
    return if (err == error.WriteFailed) writer.err orelse err else err;
}

fn write_blob(files: *const LayerFiles, blobs: Dir, bytes: []const u8) !void {
    return write_file(files, blobs, &oci.Descriptor.of(files.crypto, bytes).digest.hex(), bytes);
}

fn write_file(files: *const LayerFiles, folder: Dir, name: []const u8, bytes: []const u8) !void {
    var file = try folder.createFileAtomic(files.sources.io, name, .{ .replace = true });
    defer file.deinit(files.sources.io);
    try file.file.writeStreamingAll(files.sources.io, bytes);
    try file.replace(files.sources.io);
}
