//! Gives `castor apply` the blocks of the disk images. castor builds each disk once, in a temporary file without a name, so nothing is
//! left after castor ends, also after a crash.
const std = @import("std");
const castor = @import("castor");
const DiskBuild = @import("disk_file.zig").DiskBuild;
const LayerFiles = @import("layer_files.zig").LayerFiles;
const source_files = @import("source_files.zig");

const Allocator = std.mem.Allocator;
const DiskSource = castor.DiskSource;
const Io = std.Io;
const block_bytes = castor.disk_block_bytes;

pub const TemporaryDisks = struct {
    gpa: Allocator,
    layers: *LayerFiles,
    /// One for each of the disks.
    opened: []Opened,
    folder_path: []const u8,
    buffer: *[block_bytes]u8,
    /// The words of the last refusal.
    refusal_buffer: [2048]u8 = undefined,
    refusal_len: usize = 0,

    const Opened = struct { disk: *const castor.Disk, file: Io.File, shape: DiskSource.Shape };

    /// Builds all the disks. `builds` has each one that `source` must give, and castor does not need it later. It fails with `error.Refused` after it has written why to
    /// `reason`.
    pub fn init(gpa: Allocator, layers: *LayerFiles, environment: *const std.process.Environ.Map, builds: []const DiskBuild, reason: *Io.Writer) !TemporaryDisks {
        const buffer = try gpa.create([block_bytes]u8);
        errdefer gpa.destroy(buffer);
        const opened = try gpa.alloc(Opened, builds.len);
        errdefer gpa.free(opened);
        const disks: TemporaryDisks = .{ .gpa = gpa, .layers = layers, .opened = opened, .folder_path = find_folder(environment), .buffer = buffer };
        var built: usize = 0;
        errdefer for (opened[0..built]) |disk| disk.file.close(layers.sources.io);
        for (builds, opened) |one, *disk| {
            disk.* = disks.build(one) catch |err| {
                try disks.write_refusal(reason, one.image.declaration.name, err);
                return error.Refused;
            };
            built += 1;
        }
        return disks;
    }

    pub fn deinit(disks: *TemporaryDisks) void {
        for (disks.opened) |disk| disk.file.close(disks.layers.sources.io);
        disks.gpa.free(disks.opened);
        disks.gpa.destroy(disks.buffer);
        disks.* = undefined;
    }

    /// `disks` must not move after it.
    pub fn source(disks: *TemporaryDisks) DiskSource {
        return .{ .context = disks, .shape = shape_of, .next_block = next_block, .refusal = refusal };
    }

    fn shape_of(context: *anyopaque, disk: *const castor.Disk) DiskSource.Shape {
        const disks: *const TemporaryDisks = @ptrCast(@alignCast(context));
        return disks.find(disk).shape;
    }

    fn build(disks: *const TemporaryDisks, one: DiskBuild) !Opened {
        const io = disks.layers.sources.io;
        const file = try create_file(io, disks.folder_path);
        errdefer file.close(io);
        _ = try one.write_into(disks.gpa, disks.layers, file);
        const size = (try file.stat(io)).size;
        var shape: DiskSource.Shape = .{ .size = size, .data_blocks = 0 };
        for (0..@intCast(@divExact(size, block_bytes))) |index| {
            shape.data_blocks += @intFromBool(try disks.read_block(file, index));
        }
        return .{ .disk = one.image, .file = file, .shape = shape };
    }

    fn next_block(context: *anyopaque, disk: *const castor.Disk, start: u32) DiskSource.Error!?DiskSource.Block {
        const disks: *TemporaryDisks = @ptrCast(@alignCast(context));
        const opened = disks.find(disk);
        for (start..@intCast(@divExact(opened.shape.size, block_bytes))) |index| {
            const has_data = disks.read_block(opened.file, index) catch |err| return disks.refuse(disk, err);
            if (has_data) return .{ .index = @intCast(index), .bytes = disks.buffer };
        }
        return null;
    }

    /// Reads a block into the buffer. Returns whether it has other bytes than zeros.
    fn read_block(disks: *const TemporaryDisks, file: Io.File, index: u64) !bool {
        const len = try file.readPositionalAll(disks.layers.sources.io, disks.buffer, index * block_bytes);
        if (len != block_bytes) return error.EndOfStream;
        return !std.mem.allEqual(u8, disks.buffer, 0);
    }

    fn find(disks: *const TemporaryDisks, disk: *const castor.Disk) Opened {
        for (disks.opened) |opened| if (opened.disk == disk) return opened;
        // The caller of `init` gave each disk that the run needs.
        unreachable;
    }

    fn refuse(disks: *TemporaryDisks, disk: *const castor.Disk, err: anyerror) DiskSource.Error {
        var writer: Io.Writer = .fixed(&disks.refusal_buffer);
        // The name of a disk and each reason are shorter than the memory.
        writer.print("castor cannot read its temporary file of the disk image {s}: {s}", .{ disk.declaration.name, source_files.reason(err) }) catch unreachable;
        disks.refusal_len = writer.end;
        return error.DiskRefused;
    }

    fn write_refusal(disks: *const TemporaryDisks, writer: *Io.Writer, name: []const u8, err: anyerror) Io.Writer.Error!void {
        try writer.print("cannot build the disk image {s}: ", .{name});
        if (err == error.Refused) return writer.print("it cannot read {s}: {s}", .{ disks.layers.refusal.path, disks.layers.refusal.reason });
        try writer.writeAll(source_files.reason(err));
        if (err == error.NoSpaceLeft or err == error.FileNotFound or err == error.AccessDenied) try writer.print(" (in the temporary folder {s})", .{disks.folder_path});
    }

    fn refusal(context: *anyopaque) []const u8 {
        const disks: *const TemporaryDisks = @ptrCast(@alignCast(context));
        return disks.refusal_buffer[0..disks.refusal_len];
    }
};

fn find_folder(environment: *const std.process.Environ.Map) []const u8 {
    const path = environment.get("TMPDIR") orelse "";
    return if (std.fs.path.isAbsolute(path)) path else "/tmp";
}

/// Creates a file that only this user can read, and deletes its name at once.
fn create_file(io: Io, folder_path: []const u8) !Io.File {
    var folder = try Io.Dir.cwd().openDir(io, folder_path, .{});
    defer folder.close(io);
    var random: [16]u8 = undefined;
    try io.randomSecure(&random);
    const name = "castor-disk-" ++ std.fmt.bytesToHex(random, .lower);
    const file = try folder.createFile(io, name, .{ .read = true, .exclusive = true, .permissions = .fromMode(0o600) });
    errdefer file.close(io);
    try folder.deleteFile(io, name);
    return file;
}
