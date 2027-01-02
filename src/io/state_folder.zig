//! Keeps the state of a project in a folder, and lets only one castor use the folder at a time.
const std = @import("std");
const builtin = @import("builtin");
const castor = @import("castor");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const StateFolder = struct {
    io: Io,
    folder: Io.Dir,
    /// The system frees the lock when castor ends, also after a crash.
    lock: Io.File,

    const lock_name = "lock";
    const creates_name = "creates.json";
    /// It is there only while castor writes, or after a crash. Only the castor with the lock uses it.
    const new_creates_name = creates_name ++ ".new";
    /// Each project has a folder in it, so that two projects can share the folder of a `LocalState`.
    const projects_name = "projects";

    /// Makes the folder when there is none, and takes the lock. It fails with `error.Locked` when another castor has it. No folder
    /// and no file of the state can be a symbolic link, because a repository must not make castor write outside its own folder.
    pub fn open(io: Io, root_path: []const u8, path: []const u8, project: []const u8) !StateFolder {
        var folder = try Io.Dir.cwd().openDir(io, root_path, .{ .iterate = true });
        errdefer folder.close(io);
        var parts = std.mem.splitScalar(u8, path, '/');
        while (parts.next()) |part| try enter(io, &folder, part);
        try enter(io, &folder, projects_name);
        try keep_out_of_git(io, folder);
        try enter(io, &folder, project);
        return .{ .io = io, .folder = folder, .lock = try take_lock(io, folder) };
    }

    pub fn close(state: *StateFolder) void {
        state.lock.close(state.io);
        state.folder.close(state.io);
        state.* = undefined;
    }

    /// The text of the last run. It is empty when there was none.
    pub fn read(state: *const StateFolder, arena: Allocator) ![]const u8 {
        const file = state.folder.openFile(state.io, creates_name, .{ .follow_symlinks = false }) catch |err| return if (err == error.FileNotFound) "" else err;
        defer file.close(state.io);
        var buffer: [4096]u8 = undefined;
        var reader = file.reader(state.io, &buffer);
        return reader.interface.allocRemaining(arena, .limited(castor.limits.state_bytes_max)) catch |err| if (err == error.StreamTooLong) error.InvalidState else err;
    }

    pub fn store(state: *StateFolder) castor.open_creates.Store {
        return .{ .context = state, .write = write_erased, .now_s = now_s_erased, .help = help };
    }

    fn write_erased(context: *anyopaque, text: []const u8) error{StateNotWritten}!void {
        const state: *StateFolder = @ptrCast(@alignCast(context));
        state.write(text) catch return error.StateNotWritten;
    }

    fn help(_: *anyopaque) []const u8 {
        return "Look at the free space and the permissions of the folder of LocalState";
    }

    fn now_s_erased(context: *anyopaque) u64 {
        const state: *const StateFolder = @ptrCast(@alignCast(context));
        return unix_s(state.io);
    }

    /// The file has the old text or the new one, also after a crash of the computer.
    fn write(state: *StateFolder, text: []const u8) !void {
        // A crash can have left it. `exclusive` also refuses a symbolic link.
        state.folder.deleteFile(state.io, new_creates_name) catch |err| if (err != error.FileNotFound) return err;
        {
            const file = try state.folder.createFile(state.io, new_creates_name, .{ .exclusive = true });
            defer file.close(state.io);
            try file.writeStreamingAll(state.io, text);
            try sync(state.io, file);
        }
        try state.folder.rename(new_creates_name, state.folder, creates_name, state.io);
        try sync_folder(state.io, state.folder);
    }
};

/// The time in seconds since 1970. It also counts while the computer sleeps.
pub fn unix_s(io: Io) u64 {
    return @intCast(@max(0, Io.Clock.real.now(io).toSeconds()));
}

/// Linux cannot sync a folder that is open without `iterate`.
const open_options: Io.Dir.OpenOptions = .{ .iterate = true, .follow_symlinks = false };

fn take_lock(io: Io, folder: Io.Dir) !Io.File {
    return folder.openFile(io, StateFolder.lock_name, .{ .mode = .read_write, .lock = .exclusive, .lock_nonblocking = true, .follow_symlinks = false }) catch |err| switch (err) {
        error.WouldBlock => error.Locked,
        error.FileNotFound => folder.createFile(io, StateFolder.lock_name, .{ .exclusive = true, .lock = .exclusive, .lock_nonblocking = true }) catch |create_err| switch (create_err) {
            // Another castor has made it since then.
            error.PathAlreadyExists, error.WouldBlock => error.Locked,
            else => create_err,
        },
        else => err,
    };
}

/// Goes down into a folder, and makes it when there is none.
fn enter(io: Io, folder: *Io.Dir, name: []const u8) !void {
    const next = folder.openDir(io, name, open_options) catch |err| switch (err) {
        error.FileNotFound => try make(io, folder.*, name),
        else => return err,
    };
    folder.close(io);
    folder.* = next;
}

fn make(io: Io, parent: Io.Dir, name: []const u8) !Io.Dir {
    // Another castor can make it at the same time.
    parent.createDir(io, name, .fromMode(0o700)) catch |err| if (err != error.PathAlreadyExists) return err;
    try sync_folder(io, parent);
    return parent.openDir(io, name, open_options);
}

fn sync_folder(io: Io, folder: Io.Dir) !void {
    try sync(io, .{ .handle = folder.handle, .flags = .{ .nonblocking = false } });
}

/// Returns when the data is on the disk. On macOS, `fsync` leaves it in the memory of the disk, and not each file system has
/// `F_FULLFSYNC`.
fn sync(io: Io, file: Io.File) !void {
    if (comptime builtin.os.tag.isDarwin()) {
        if (std.c.fcntl(file.handle, std.c.F.FULLFSYNC) == 0) return;
    }
    try file.sync(io);
}

/// An old commit would bring an old state back.
fn keep_out_of_git(io: Io, folder: Io.Dir) !void {
    // After a crash, the file can be empty.
    if (folder.statFile(io, ".gitignore", .{ .follow_symlinks = false })) |found| {
        if (found.size > 0) return;
        folder.deleteFile(io, ".gitignore") catch |err| if (err != error.FileNotFound) return err;
    } else |err| if (err != error.FileNotFound) return err;
    const file = folder.createFile(io, ".gitignore", .{ .exclusive = true }) catch |err| return if (err == error.PathAlreadyExists) {} else err;
    defer file.close(io);
    try file.writeStreamingAll(io, "*\n");
}

const testing = std.testing;

fn open_in(folder: *testing.TmpDir, project: []const u8) !StateFolder {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = buffer[0..try folder.dir.realPath(testing.io, &buffer)];
    return .open(testing.io, path, "state/castor", project);
}

test "only one castor has the state of a project" {
    var folder = testing.tmpDir(.{});
    defer folder.cleanup();
    var state = try open_in(&folder, "shop");
    try testing.expectError(error.Locked, open_in(&folder, "shop"));
    var other = try open_in(&folder, "shop-app");
    other.close();
    state.close();
    state = try open_in(&folder, "shop");
    state.close();
}

test "the next run reads what the last one wrote" {
    var folder = testing.tmpDir(.{});
    defer folder.cleanup();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var state = try open_in(&folder, "shop");
    try testing.expectEqualStrings("", try state.read(arena.allocator()));
    for ([_][]const u8{ "a longer text", "short" }) |text| try state.store().write(&state, text);
    state.close();
    state = try open_in(&folder, "shop");
    defer state.close();
    try testing.expectEqualStrings("short", try state.read(arena.allocator()));
    const ignored = try folder.dir.readFileAlloc(testing.io, "state/castor/projects/.gitignore", arena.allocator(), .limited(16));
    try testing.expectEqualStrings("*\n", ignored);
}

test "a symbolic link in the path is an error" {
    var folder = testing.tmpDir(.{});
    defer folder.cleanup();
    try folder.dir.createDir(testing.io, "other", .default_dir);
    try folder.dir.symLink(testing.io, "other", "state", .{});
    if (open_in(&folder, "shop")) |opened| {
        var state = opened;
        state.close();
        return error.TestExpectedError;
    } else |err| try testing.expect(err == error.SymLinkLoop or err == error.NotDir);
}

test "castor does not follow a symbolic link in the place of a file of the state" {
    for ([_][]const u8{ "lock", "creates.json", "creates.json.new" }) |name| {
        var folder = testing.tmpDir(.{});
        defer folder.cleanup();
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        try folder.dir.writeFile(testing.io, .{ .sub_path = "notes", .data = "mine" });
        var project = try folder.dir.createDirPathOpen(testing.io, "state/castor/projects/shop", .{});
        defer project.close(testing.io);
        try project.symLink(testing.io, "../../../../notes", name, .{});
        if (open_in(&folder, "shop")) |opened| {
            var state = opened;
            defer state.close();
            try testing.expect(!std.mem.eql(u8, name, "lock"));
            if (std.mem.eql(u8, name, "creates.json")) try testing.expectError(error.SymLinkLoop, state.read(arena.allocator()));
            try state.write("new");
            try testing.expectEqualStrings("new", try state.read(arena.allocator()));
        } else |err| {
            try testing.expectEqualStrings("lock", name);
            try testing.expectEqual(error.SymLinkLoop, err);
        }
        try testing.expectEqualStrings("mine", try folder.dir.readFileAlloc(testing.io, "notes", arena.allocator(), .limited(16)));
    }
}

test "a text that is too long is no state" {
    var folder = testing.tmpDir(.{});
    defer folder.cleanup();
    var state = try open_in(&folder, "shop");
    defer state.close();
    const text = try testing.allocator.alloc(u8, castor.limits.state_bytes_max + 1);
    defer testing.allocator.free(text);
    @memset(text, ' ');
    try state.write(text);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.InvalidState, state.read(arena.allocator()));
}
