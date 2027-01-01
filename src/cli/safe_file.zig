//! Changes a file so that nobody sees a part of it, and so that two runs of castor do not change it at the same time. Without the
//! lock, both read the old file, and the one that writes last drops what the other one wrote.
const std = @import("std");

const Io = std.Io;

/// Waits for the lock. The lock ends when the caller closes the file.
pub fn lock(io: Io, path: []const u8) !Io.File {
    while (true) {
        // NFS locks only a file that is open for writing.
        const file = try Io.Dir.cwd().openFile(io, path, .{ .mode = .read_write, .lock = .exclusive });
        errdefer file.close(io);
        const locked = try file.stat(io);
        const current = try Io.Dir.cwd().statFile(io, path, .{});
        if (locked.inode == current.inode) return file;
        // The other run replaced the file while this one waited, so this lock is for the old one.
        file.close(io);
    }
}

/// Writes the text beside the path. The caller then calls `replace`, or `link` for a file that must not exist yet.
pub fn start(io: Io, path: []const u8, text: []const u8, permissions: Io.File.Permissions, replaces: bool) !Io.File.Atomic {
    var file = try Io.Dir.cwd().createFileAtomic(io, path, .{ .permissions = permissions, .replace = replaces });
    errdefer file.deinit(io);
    try file.file.writeStreamingAll(io, text);
    try file.file.sync(io);
    return file;
}
