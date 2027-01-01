//! Reads the files of a configuration. A file loads another one by its path from the folder of the first file.
const std = @import("std");
const alondra = @import("alondra");
const castor = @import("castor");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const SourceFiles = struct {
    io: Io,
    /// Keeps each source until the program ends.
    arena: Allocator,
    folder: Io.Dir,
    /// The path of `folder` on the command line, for messages.
    folder_path: []const u8,
    /// The text of each Starlark file of the run.
    sources: std.ArrayList([]const u8) = .empty,
    /// The path of each one. A second run gets the text of the first, also when the file changed.
    paths: std.ArrayList([]const u8) = .empty,
    /// Why the last `load` failed, or null.
    refusal: ?Refusal = null,

    /// alondra says only that there is no such module, so castor adds this.
    pub const Refusal = struct { path: []const u8, reason: []const u8 };
    pub const ReadError = Io.Dir.ReadFileAllocError;

    pub fn read(files: *const SourceFiles, path: []const u8) ReadError![]const u8 {
        return files.folder.readFileAlloc(files.io, path, files.arena, .limited(castor.limits.source_bytes_max + 1));
    }

    /// Reads a Starlark file, and keeps it in `sources`.
    pub fn read_source(files: *SourceFiles, path: []const u8) ReadError![]const u8 {
        for (files.paths.items, files.sources.items) |known, source| {
            if (std.mem.eql(u8, known, path)) return source;
        }
        const source = try files.read(path);
        // The path of a `load` is in the memory of the run, which the next one takes.
        try files.paths.append(files.arena, try files.arena.dupe(u8, path));
        try files.sources.append(files.arena, source);
        return source;
    }

    pub fn loader(files: *SourceFiles) alondra.Loader {
        return .{ .context = files, .find = find };
    }

    /// Returns null when castor cannot load the file, and keeps the reason.
    fn find(context: ?*anyopaque, path: []const u8) ?[]const u8 {
        const files: *SourceFiles = @ptrCast(@alignCast(context.?));
        files.check_path(path) catch |err| return files.refuse(path, err);
        return files.read_source(path) catch |err| files.refuse(path, err);
    }

    fn refuse(files: *SourceFiles, path: []const u8, err: anyerror) ?[]const u8 {
        files.refusal = .{ .path = files.shown_path(path), .reason = reason(err) };
        return null;
    }

    /// The path for a message. It starts at the current folder, so that a person can use it in a shell. A path that castor
    /// refuses for its form stays as it is.
    pub fn shown_path(files: *const SourceFiles, path: []const u8) []const u8 {
        if (!castor.path.is_relative(path) or std.mem.eql(u8, files.folder_path, ".")) return path;
        return std.fs.path.join(files.arena, &.{ files.folder_path, path }) catch path;
    }

    /// Refuses a path that could lead out of the folder, or that is another way to write a path. alondra runs a file once for
    /// each path, and a second run would declare its resources again.
    pub fn check_path(files: *const SourceFiles, path: []const u8) !void {
        if (!castor.path.is_relative(path)) return error.NotRelativePath;
        var folder_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        const folder = folder_buffer[0..try files.folder.realPath(files.io, &folder_buffer)];
        var file_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        const file = file_buffer[0..try files.folder.realPathFile(files.io, path, &file_buffer)];
        // Only the root folder ends with a slash.
        const in_folder = std.mem.cutPrefix(u8, file, std.mem.trimEnd(u8, folder, "/")) orelse return error.SymbolicLinkOnPath;
        if (in_folder.len == 0 or in_folder[0] != '/' or !std.mem.eql(u8, in_folder[1..], path)) return error.SymbolicLinkOnPath;
    }
};

/// The words for the error of a file.
pub fn reason(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "there is no such file",
        error.AccessDenied, error.PermissionDenied => "the system does not allow it",
        error.ReadOnlyFileSystem => "the disk is read-only",
        error.NotDir => "a part of the path is a file or a symbolic link, and not a folder",
        error.IsDir => "it is a folder",
        error.NotExecutable => "it is not executable. Run chmod +x on it",
        error.NotFile => "it is not a file",
        error.EndOfStream => "it changed while castor read it",
        error.NoSpaceLeft => "no space is left on the disk",
        error.NotRelativePath => "write a relative path from the folder of the file that you give to castor, with no \".\", no \"..\" and no slash at the end",
        error.FilesChanged => "the files of the image changed while castor ran",
        error.SigningFailed => "the signature is wrong. Build it again",
        // The header of a tar file has 11 octal digits for the size.
        error.OctalOverflow => "a file of an image must be smaller than 8 GiB",
        // castor read the certificate before, and it was right.
        error.InvalidCertificate, error.UnsupportedKey => "the certificate changed while castor ran",
        error.KernelChanged => "the kernel changed while castor ran",
        error.NotImageLayout => "the folder has files that castor did not write. Choose another folder, or empty this one",
        error.SymbolicLinkOnPath => "a symbolic link is on the path",
        error.ResultTooLong => std.fmt.comptimePrint("the result would have more than {d} bytes", .{castor.limits.source_bytes_max}),
        error.TooManyFiles => std.fmt.comptimePrint("it has more than {d} .star files", .{castor.limits.folder_files_max}),
        error.TarIsCompressed => "it is compressed. Decompress it first",
        error.NotTar => "it is not a tar file",
        error.TarIsIncomplete => "its end is missing. Make it again",
        error.TarHeaderTooLong => "it has an entry with too many attributes",
        error.TarHasTooManyEntries => std.fmt.comptimePrint("it has more than {d} entries", .{castor.limits.rootfs_entries_max}),
        error.TarHasTooManyPathBytes => std.fmt.comptimePrint("its paths have more than {d} MiB together", .{castor.limits.rootfs_path_bytes_max >> 20}),
        error.NotJsonObject => "it must be one JSON object, with a member for each argument",
        error.NumberTooLarge => "a number is too large",
        error.NestedTooDeep => std.fmt.comptimePrint("it nests more than {d} deep", .{castor.limits.arguments_depth_max}),
        error.StreamTooLong => std.fmt.comptimePrint("it has more than {d} bytes", .{castor.limits.source_bytes_max}),
        else => @errorName(err),
    };
}

test "a path has no symbolic link" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try temporary.dir.writeFile(io, .{ .sub_path = "a.star", .data = "" });
    try temporary.dir.symLink(io, "a.star", "link.star", .{});
    try temporary.dir.symLink(io, ".", "folder", .{});
    const files: SourceFiles = .{ .io = io, .arena = arena.allocator(), .folder = temporary.dir, .folder_path = "." };
    try files.check_path("a.star");
    for ([_][]const u8{ "link.star", "folder/a.star" }) |path| try std.testing.expectError(error.SymbolicLinkOnPath, files.check_path(path));
}

test "a symbolic link cannot lead to a folder whose name starts with the name of this one" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try temporary.dir.createDirPath(io, "app-secret");
    try temporary.dir.writeFile(io, .{ .sub_path = "app-secret/key", .data = "" });
    var folder = try temporary.dir.createDirPathOpen(io, "app", .{});
    defer folder.close(io);
    try folder.symLink(io, "../app-secret", "-secret", .{});
    const files: SourceFiles = .{ .io = io, .arena = arena.allocator(), .folder = folder, .folder_path = "app" };
    try std.testing.expectError(error.SymbolicLinkOnPath, files.check_path("-secret/key"));
}
