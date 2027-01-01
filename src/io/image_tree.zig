//! All entries of an image in the order that castor writes them: those of its `rootfs`, with the files of its list in their
//! place. The layer and the initramfs of an image come from the same tree.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const source_files = @import("source_files.zig");
const LayerFiles = @import("layer_files.zig").LayerFiles;

const Allocator = std.mem.Allocator;
const Entry = oci.tar.Entry;
const Io = std.Io;
const limits = castor.limits;

/// The mode of a folder and of an executable file.
pub const executable_mode = 0o755;

/// As Linux.
const links_followed_max = 40;

pub const Node = struct {
    entry: Entry,
    /// The path of the file on this computer. Null for an entry of the `rootfs`.
    source: ?[]const u8 = null,
};

pub const Tree = struct {
    files: *LayerFiles,
    arena: std.heap.ArenaAllocator,
    nodes: std.ArrayList(Node) = .empty,
    /// From each path to its place in `nodes`.
    places: std.StringHashMapUnmanaged(u32) = .empty,
    path_bytes: usize = 0,
    rootfs: ?Io.File = null,
    rootfs_path: []const u8 = "",

    pub const Error = error{Refused};

    /// Reads the entries. `tree` must not move. The caller calls `deinit`, also after an error.
    pub fn init(tree: *Tree, files: *LayerFiles, content: castor.ImageContent) Error!void {
        // An index can have more than 20 MiB, and the memory of `files` stays until the end of castor.
        tree.* = .{ .files = files, .arena = .init(std.heap.page_allocator) };
        if (content.rootfs) |path| {
            tree.rootfs_path = path;
            tree.read_rootfs(path) catch |err| return tree.keep_refusal(path, err);
        }
        for (content.files.entries) |file| tree.add_file(file) catch |err| return tree.keep_refusal(file.value, err);
        for (tree.nodes.items) |*node| try tree.check_folders(node);
        std.mem.sort(Node, tree.nodes.items, {}, is_before);
        for (tree.nodes.items, 0..) |*node, index| tree.places.getPtr(node.entry.path).?.* = @intCast(index);
        tree.join_links() catch |err| return files.refuse_path(tree.rootfs_path, err);
    }

    pub fn deinit(tree: *Tree) void {
        if (tree.rootfs) |file| file.close(tree.files.sources.io);
        tree.arena.deinit();
        tree.* = undefined;
    }

    /// `error.Refused` has its reason already.
    fn keep_refusal(tree: *Tree, path: []const u8, err: anyerror) Error {
        return if (err == error.Refused) error.Refused else tree.files.refuse_path(path, err);
    }

    fn read_rootfs(tree: *Tree, path: []const u8) !void {
        const io = tree.files.sources.io;
        const file = try tree.files.open(path);
        tree.rootfs = file;
        var buffer: [64 << 10]u8 = undefined;
        var file_reader = file.reader(io, &buffer);
        var reader: oci.tar.Reader = .{ .in = &file_reader.interface };
        while (reader.next() catch |err| return tree.explain_tar(&reader, file_reader.err orelse err)) |entry| try tree.add_entry(entry);
    }

    fn explain_tar(tree: *Tree, reader: *const oci.tar.Reader, err: anyerror) anyerror {
        return switch (err) {
            error.EndOfStream => error.TarIsIncomplete,
            error.TarHasCapabilities => tree.refuse("an entry after {s} has file capabilities, and castor cannot keep them. Remove them with setcap -r", reader.path),
            error.TarHasAccessLists => tree.refuse("an entry after {s} has an access control list, and castor cannot keep it. Remove it with setfacl -b", reader.path),
            error.TarHasSparseFile => tree.refuse("the entry after {s} is a sparse file. Make the tar file without the option --sparse", reader.path),
            error.TarHasUnknownEntry => tree.refuse("castor does not know the kind of {s}", reader.path),
            error.TarOwnerTooLarge => tree.refuse(std.fmt.comptimePrint("the owner of {{s}} is larger than {d}", .{oci.tar.owner_max}), reader.path),
            error.TarPathTooLong => tree.refuse(std.fmt.comptimePrint("a path after {{s}} has more than {d} characters", .{limits.image_path_characters_max}), reader.path),
            else => err,
        };
    }

    /// Refuses the `rootfs`, with the path of an entry in the message.
    fn refuse(tree: *Tree, comptime format: []const u8, path: []const u8) Error {
        return tree.refuse_as(tree.rootfs_path, format, .{if (path.len == 0) "the start" else path});
    }

    fn refuse_as(tree: *Tree, path: []const u8, comptime format: []const u8, arguments: anytype) Error {
        const sources = tree.files.sources;
        tree.files.refusal = .{ .path = sources.shown_path(path), .reason = std.fmt.allocPrint(sources.arena, format, arguments) catch "castor needs more memory" };
        return error.Refused;
    }

    fn add_entry(tree: *Tree, found: Entry) !void {
        // The root folder itself.
        if (found.path.len == 0) return;
        if (is_in_mount_folder(found.path)) return;
        try tree.check_path(found.path);
        if (found.kind == .device) return tree.refuse("{s} is a device or a pipe, and an image has none", found.path);
        var entry = found;
        if (entry.kind == .hard_link) {
            const place = tree.places.get(entry.link) orelse return tree.refuse("the hard link {s} leads to a file that is not before it", entry.path);
            const target = tree.nodes.items[place].entry;
            if (target.kind == .folder) return tree.refuse("the hard link {s} leads to a folder", entry.path);
            // Each name of a file is an equal entry until `join_links`.
            entry = target;
            entry.path = found.path;
        }
        if (entry.kind == .symbolic_link and (entry.link.len == 0 or std.mem.findScalar(u8, entry.link, 0) != null)) return tree.refuse("the symbolic link {s} has no path that castor can use", entry.path);
        entry.path = try tree.keep(entry.path);
        if (found.kind == .symbolic_link) entry.link = try tree.keep(entry.link);
        tree.put(.{ .entry = entry }) catch |err| return switch (err) {
            error.PathIsFolder => tree.refuse("{s} is there twice, as a folder and as something else", entry.path),
            else => err,
        };
    }

    fn check_path(tree: *Tree, path: []const u8) !void {
        if (path.len > limits.image_path_characters_max) return tree.refuse(std.fmt.comptimePrint("{{s}} has more than {d} characters", .{limits.image_path_characters_max}), path);
        if (!castor.path.is_relative(path) or std.mem.findScalar(u8, path, 0) != null) return tree.refuse("{s} is not a path that castor can use", path);
        var names = std.mem.splitScalar(u8, path, '/');
        while (names.next()) |name| {
            if (name.len > limits.image_file_name_bytes_max) return tree.refuse(std.fmt.comptimePrint("a part of {{s}} has more than {d} bytes", .{limits.image_file_name_bytes_max}), path);
        }
        if (oci.is_whiteout(path)) return tree.refuse("{s} has a name that removes a file from an image", path);
    }

    fn keep(tree: *Tree, text: []const u8) ![]const u8 {
        tree.path_bytes += text.len;
        if (tree.path_bytes > limits.rootfs_path_bytes_max) return error.TarHasTooManyPathBytes;
        return tree.arena.allocator().dupe(u8, text);
    }

    /// Adds a node, or puts it in the place of one with the same path, as a program that unpacks a tar file does.
    fn put(tree: *Tree, node: Node) !void {
        const arena = tree.arena.allocator();
        const place = try tree.places.getOrPut(arena, node.entry.path);
        if (place.found_existing) {
            const old = &tree.nodes.items[place.value_ptr.*];
            if ((old.entry.kind == .folder) != (node.entry.kind == .folder)) return error.PathIsFolder;
            old.* = node;
            return;
        }
        if (node.source == null and tree.nodes.items.len == limits.rootfs_entries_max) return error.TarHasTooManyEntries;
        place.value_ptr.* = @intCast(tree.nodes.items.len);
        try tree.nodes.append(arena, node);
    }

    fn add_file(tree: *Tree, file: castor.ImageFiles.Entry) !void {
        const entry: Entry = .{ .kind = .file, .path = file.key[1..], .mode = 0 };
        tree.put(.{ .entry = entry, .source = file.value }) catch |err| return switch (err) {
            error.PathIsFolder => tree.refuse_as(file.value, "{s} is a folder in rootfs", .{file.key}),
            else => err,
        };
    }

    /// Refuses an entry below something that is no folder. A folder without an entry is right, and castor adds it.
    fn check_folders(tree: *Tree, node: *const Node) Error!void {
        const path = node.entry.path;
        var end: usize = 0;
        while (std.mem.findScalarPos(u8, path, end, '/')) |slash| : (end = slash + 1) {
            const place = tree.places.get(path[0..slash]) orelse continue;
            const parent = tree.nodes.items[place];
            if (parent.entry.kind == .folder) continue;
            const shown = node.source orelse parent.source orelse tree.rootfs_path;
            if (parent.entry.kind == .symbolic_link) return tree.refuse_as(shown, "/{s} is below /{s}, which rootfs has as a symbolic link to {s}. Use the path of the real folder", .{ path, parent.entry.path, parent.entry.link });
            return tree.refuse_as(shown, "/{s} is a file, and /{s} needs it as a folder", .{ parent.entry.path, path });
        }
    }

    /// Makes one entry of each file with its bytes, and hard links of its other names.
    fn join_links(tree: *Tree) !void {
        const arena = tree.arena.allocator();
        var firsts: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        for (tree.nodes.items, 0..) |*node, index| {
            if (node.source != null or node.entry.kind != .file) continue;
            const first = try firsts.getOrPut(arena, node.entry.offset);
            if (first.found_existing) {
                node.entry.link_number = first.value_ptr.* + 1;
                tree.nodes.items[first.value_ptr.*].entry.links += 1;
            } else first.value_ptr.* = @intCast(index);
        }
        for (tree.nodes.items, 0..) |*node, index| {
            const entry = &node.entry;
            if (entry.link_number > 0) {
                const first = tree.nodes.items[entry.link_number - 1].entry;
                entry.kind = .hard_link;
                entry.link = first.path;
                entry.links = first.links;
                entry.size = 0;
            } else if (entry.links > 1) entry.link_number = @intCast(index + 1);
        }
    }

    /// The first name in the `rootfs` that a system for boot needs for itself.
    pub fn reserved_name(tree: *const Tree) ?[]const u8 {
        for (tree.nodes.items) |*node| {
            if (node.source != null) continue;
            const name = boot.initramfs.reserved_name_of(node.entry.path) orelse continue;
            if (node.entry.kind == .folder and is_mount_folder(node.entry.path)) continue;
            return name;
        }
        return null;
    }

    /// Reads the start of a file of the `rootfs`. Refuses one that is not executable.
    pub fn read_header(tree: *Tree, node: *const Node) Error![]const u8 {
        // The other names of a file have no size.
        const file = if (node.entry.link_number > 0) tree.nodes.items[node.entry.link_number - 1].entry else node.entry;
        if (file.mode & 0o111 == 0) return tree.refuse("{s} is not executable", node.entry.path);
        const sources = tree.files.sources;
        const bytes = sources.arena.alloc(u8, @intCast(@min(file.size, oci.executable.header_bytes))) catch |err| return tree.keep_refusal(tree.rootfs_path, err);
        const length = tree.rootfs.?.readPositionalAll(sources.io, bytes, file.offset) catch |err| return tree.keep_refusal(tree.rootfs_path, err);
        return bytes[0..length];
    }

    /// The file at a path of the image, after its symbolic links. Null when there is none.
    pub fn find_file(tree: *const Tree, path: []const u8) ?*const Node {
        var memory: [2][Io.Dir.max_path_bytes]u8 = undefined;
        var rest: []const u8 = path;
        var followed: usize = 0;
        while (followed <= links_followed_max) : (followed += 1) {
            const found = tree.walk(rest, &memory[followed % 2]) catch return null;
            switch (found) {
                .node => |node| return node,
                .path => |next| rest = next,
            }
        }
        return null;
    }

    const Step = union(enum) { node: *const Node, path: []const u8 };

    /// Goes down a path. At a symbolic link, it writes the path to continue with into `memory`.
    fn walk(tree: *const Tree, path: []const u8, memory: []u8) error{ NoFile, NoSpaceLeft }!Step {
        var folder: [Io.Dir.max_path_bytes]u8 = undefined;
        var length: usize = 0;
        var names = std.mem.tokenizeScalar(u8, path, '/');
        while (names.next()) |name| {
            const parent = length;
            length = try go_down(&folder, length, name);
            // A folder can have no entry of its own.
            const node = &tree.nodes.items[tree.places.get(folder[0..length]) orelse continue];
            if (node.entry.kind == .folder) continue;
            if (node.entry.kind != .symbolic_link) return if (names.peek() == null) .{ .node = node } else error.NoFile;
            const start = if (std.mem.startsWith(u8, node.entry.link, "/")) "" else folder[0..parent];
            return .{ .path = try std.fmt.bufPrint(memory, "{s}/{s}/{s}", .{ start, node.entry.link, names.rest() }) };
        }
        return error.NoFile;
    }
};

fn is_mount_folder(path: []const u8) bool {
    for (boot.initramfs.mount_folders) |folder| {
        if (std.mem.eql(u8, path, folder)) return true;
    }
    return false;
}

/// Linux fills these folders, so castor leaves out what a `rootfs` has in them.
fn is_in_mount_folder(path: []const u8) bool {
    const slash = std.mem.findScalar(u8, path, '/') orelse return false;
    return is_mount_folder(path[0..slash]);
}

/// The order of the paths, where the path of a folder has a slash at its end. A folder then comes before its files, and they
/// follow each other.
fn is_before(_: void, a: Node, b: Node) bool {
    const length = @min(a.entry.path.len, b.entry.path.len);
    return switch (std.mem.order(u8, a.entry.path[0..length], b.entry.path[0..length])) {
        .lt => true,
        .gt => false,
        .eq => {
            const a_byte = byte_at(a.entry, length);
            const b_byte = byte_at(b.entry, length);
            // After the slash, the path of the folder has ended.
            return if (a_byte == b_byte) a.entry.path.len < b.entry.path.len else a_byte < b_byte;
        },
    };
}

/// The byte of the path at `index`, or one that is not in a path after its end.
fn byte_at(entry: Entry, index: usize) u16 {
    if (index < entry.path.len) return @as(u16, entry.path[index]) + 1;
    return if (entry.kind == .folder) '/' + 1 else 0;
}

/// Adds a name to the path of a folder, and returns the new length.
fn go_down(folder: []u8, length: usize, name: []const u8) error{NoSpaceLeft}!usize {
    if (std.mem.eql(u8, name, ".")) return length;
    if (std.mem.eql(u8, name, "..")) return std.mem.findScalarLast(u8, folder[0..length], '/') orelse 0;
    const separator = if (length > 0) "/" else "";
    return length + (try std.fmt.bufPrint(folder[length..], "{s}{s}", .{ separator, name })).len;
}
