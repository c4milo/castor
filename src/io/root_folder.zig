//! Finds the root folder of the files, and the path of the first file from it. This path says which file declares a resource, so
//! it must be the same on each computer.
const std = @import("std");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const RootFolder = struct {
    /// The absolute path of the folder.
    path: []const u8,
    /// The path of the first file from the folder. Null when the file is not below it.
    file_path: ?[]const u8,
    origin: Origin,

    pub const Origin = enum {
        option,
        /// It is the nearest folder above the file with `.git`.
        git,
        /// No folder above the file has `.git`.
        current_folder,

        /// The words for a message, after the path of the folder.
        pub fn words(origin: Origin) []const u8 {
            return switch (origin) {
                .option => "the folder of --root",
                .git => "the nearest folder above the file with .git",
                .current_folder => "the current folder, because no folder above the file has .git",
            };
        }
    };

    pub const Options = struct {
        /// The folder of the first file.
        folder: Io.Dir,
        file_name: []const u8,
        /// The value of `--root`.
        root: ?[]const u8 = null,
        current_folder: Io.Dir,
    };

    /// `file_path` is null when the file is not below the folder. `arena` keeps the paths. They follow symbolic links, and have
    /// the letter case of the disk, so that one file has one path.
    pub fn find(io: Io, arena: Allocator, options: Options) !RootFolder {
        const real_path = try options.folder.realPathFileAlloc(io, options.file_name, arena);
        const folder_path = std.fs.path.dirname(real_path).?;
        const path, const origin: Origin = if (options.root) |root|
            .{ try options.current_folder.realPathFileAlloc(io, root, arena), .option }
        else if (try find_repository(io, arena, folder_path)) |repository|
            .{ repository, .git }
        else
            .{ try options.current_folder.realPathFileAlloc(io, ".", arena), .current_folder };
        return .{ .path = path, .file_path = path_below(path, real_path), .origin = origin };
    }

    /// In a worktree of Git, `.git` is a file.
    fn find_repository(io: Io, arena: Allocator, folder_path: []const u8) !?[]const u8 {
        var next: ?[]const u8 = folder_path;
        while (next) |path| : (next = std.fs.path.dirname(path)) {
            const git_path = try std.fs.path.join(arena, &.{ path, ".git" });
            Io.Dir.cwd().access(io, git_path, .{}) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            return path;
        }
        return null;
    }

    /// The path of `file` from `root`. Null when it is not below.
    fn path_below(root: []const u8, file: []const u8) ?[]const u8 {
        // Only the root of the disk ends with a slash.
        const rest = std.mem.cutPrefix(u8, file, std.mem.trimEnd(u8, root, "/")) orelse return null;
        return std.mem.cutPrefix(u8, rest, "/");
    }
};

const testing = std.testing;

/// Folders with a file `network.star` in `repository/cells`.
const TestFolders = struct {
    temporary: testing.TmpDir,
    arena: std.heap.ArenaAllocator,

    fn start() !TestFolders {
        var temporary = testing.tmpDir(.{});
        errdefer temporary.cleanup();
        try temporary.dir.createDirPath(testing.io, "repository/cells");
        try temporary.dir.createDirPath(testing.io, "repository-2");
        try temporary.dir.writeFile(testing.io, .{ .sub_path = "repository/cells/network.star", .data = "" });
        return .{ .temporary = temporary, .arena = .init(testing.allocator) };
    }

    fn end(folders: *TestFolders) void {
        folders.arena.deinit();
        folders.temporary.cleanup();
    }

    fn find(folders: *TestFolders, root: ?[]const u8) !RootFolder {
        var folder = try folders.temporary.dir.openDir(testing.io, "repository/cells", .{});
        defer folder.close(testing.io);
        return .find(testing.io, folders.arena.allocator(), .{ .folder = folder, .file_name = "network.star", .root = root, .current_folder = folders.temporary.dir });
    }
};

test "the nearest folder with .git is the root" {
    var folders: TestFolders = try .start();
    defer folders.end();
    try folders.temporary.dir.writeFile(testing.io, .{ .sub_path = "repository/.git", .data = "gitdir: elsewhere" });
    const root = try folders.find(null);
    try testing.expectEqual(.git, root.origin);
    try testing.expectEqualStrings("cells/network.star", root.file_path.?);
    try testing.expectEqualStrings("repository", std.fs.path.basename(root.path));
}

test "--root gives the root" {
    var folders: TestFolders = try .start();
    defer folders.end();
    try folders.temporary.dir.writeFile(testing.io, .{ .sub_path = "repository/.git", .data = "" });
    try testing.expectEqualStrings("repository/cells/network.star", (try folders.find(".")).file_path.?);
    const same = try folders.find("repository/cells");
    try testing.expectEqualStrings("network.star", same.file_path.?);
    try testing.expectEqual(.option, same.origin);
    try testing.expectError(error.FileNotFound, folders.find("absent"));
    // Its name only starts with the name of the folder above the file.
    try testing.expectEqual(null, (try folders.find("repository-2")).file_path);
}

test "the current folder is the root when no folder has .git" {
    var devices = try Io.Dir.cwd().openDir(testing.io, "/dev", .{});
    defer devices.close(testing.io);
    var disk = try Io.Dir.cwd().openDir(testing.io, "/", .{});
    defer disk.close(testing.io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const root = try RootFolder.find(testing.io, arena.allocator(), .{ .folder = devices, .file_name = "null", .current_folder = disk });
    try testing.expectEqual(.current_folder, root.origin);
    try testing.expectEqualStrings("dev/null", root.file_path.?);
}

test "a symbolic link has the path of its file" {
    var folders: TestFolders = try .start();
    defer folders.end();
    var link = try folders.temporary.dir.openDir(testing.io, "repository-2", .{});
    defer link.close(testing.io);
    try link.symLink(testing.io, "../repository/cells/network.star", "link.star", .{});
    const root = try RootFolder.find(testing.io, folders.arena.allocator(), .{ .folder = link, .file_name = "link.star", .root = ".", .current_folder = folders.temporary.dir });
    try testing.expectEqualStrings("repository/cells/network.star", root.file_path.?);
}

test "a path below a folder" {
    for ([_]struct { []const u8, []const u8, ?[]const u8 }{
        .{ "/", "/home/web", "home/web" },
        .{ "/home", "/home/web", "web" },
        .{ "/home", "/homes/web", null },
        .{ "/home/web", "/home", null },
    }) |case| {
        const below = RootFolder.path_below(case[0], case[1]);
        if (case[2]) |expected| try testing.expectEqualStrings(expected, below.?) else try testing.expectEqual(null, below);
    }
}
