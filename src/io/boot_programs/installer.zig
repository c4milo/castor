//! The program that the firmware starts from an ISO image of castor. It copies the system to the disk of the computer, and
//! starts the computer again. It uses the disk drivers of the firmware, so it needs no Linux.
//!
//! It never overwrites data: it writes only where the disk has zeros. The argument `install_on` of the file says which disk gets
//! the system. Without it, the computer must have exactly one disk besides the medium. When a disk has this system already,
//! it starts that. So a computer whose ISO image stays attached does not install again and again.
const std = @import("std");
const builtin = @import("builtin");
const disk_formats = @import("disk");
const firmware = @import("firmware.zig");
const target_disk = @import("target_disk.zig");

const allocate = firmware.allocate;
const BlockIo = uefi.protocol.BlockIo;
const BootServices = uefi.tables.BootServices;
const device_path = disk_formats.device_path;
const DevicePath = uefi.protocol.DevicePath;
const Disk = target_disk.Disk;
const fat = disk_formats.fat;
const File = uefi.protocol.File;
const gpt = disk_formats.gpt;
const print = firmware.print;
const Sha256 = std.crypto.hash.sha2.Sha256;
const uefi = std.os.uefi;
const utf16 = std.unicode.utf8ToUtf16LeStringLiteral;

const disks_max = 64;
/// Of a path. A line of `firmware.print` can have 256 characters.
const path_characters_shown = 160;

const is_amd64 = builtin.cpu.arch == .x86_64;
const system_name: *const fat.Name = if (is_amd64) "BOOTX64 EFI" else "BOOTAA64EFI";
const system_path = if (is_amd64) utf16("\\EFI\\BOOT\\BOOTX64.EFI") else utf16("\\EFI\\BOOT\\BOOTAA64.EFI");
/// src/boot/iso.zig gives the system this name on the medium.
const medium_path = if (is_amd64) utf16("\\EFI\\BOOT\\SYSX64.EFI") else utf16("\\EFI\\BOOT\\SYSAA64.EFI");

/// The protocol of the UEFI specification, section 10.6.2, that writes a path as the messages of the firmware do.
const DevicePathToText = extern struct {
    convert_node: *const anyopaque,
    convert_path: *const fn (*const DevicePath, bool, bool) callconv(uefi.cc) ?[*:0]const u16,

    const guid align(8) = uefi.Guid{ .time_low = 0x8b843e20, .time_mid = 0x8132, .time_high_and_version = 0x4852, .clock_seq_high_and_reserved = 0x90, .clock_seq_low = 0xcc, .node = .{ 0x55, 0x1a, 0x4e, 0x4a, 0x7f, 0x1c } };
};

pub fn main() uefi.Status {
    const services = uefi.system_table.boot_services.?;
    firmware.stop_watchdog(services);
    run(services) catch |err| {
        print("cannot install: {t}", .{err});
        print("nothing changed on the disk", .{});
    };
    return firmware.give_up(services);
}

/// Returns after a message, when the computer does not start the system.
fn run(services: *BootServices) !void {
    const program = (try services.handleProtocol(uefi.protocol.LoadedImage, uefi.handle)).?;
    const digest = (firmware.section(program, ".sha256") orelse return error.NoDigest)[0..32];
    const medium = program.device_handle orelse return error.NoMedium;
    try connect_disks(services);
    const handles = try services.locateHandleBuffer(.{ .by_protocol = &BlockIo.guid }) orelse return error.NoDisk;
    var memory: [disks_max]Disk = undefined;
    const disks = try find_disks(services, handles, medium, &memory);
    for (disks) |*disk| {
        const found = try disk.read_guid() orelse continue;
        if (!std.mem.eql(u8, &found, &gpt.guid_of(digest))) continue;
        return start_system(services, handles, disk, digest) catch |err| {
            print_disk(services, disk);
            return refuse_system(err);
        };
    }
    const disk = choose_disk(services, disks, firmware.section(program, ".disk")) orelse return;
    print_disk(services, disk);
    install(services, disk, medium, digest) catch |err| return refuse_installation(disk, err);
    print("installed. The computer starts again", .{});
    uefi.system_table.runtime_services.resetSystem(.cold, .success, null);
}

/// Makes the firmware find all disks. To start faster, it can leave out those that no boot entry names.
fn connect_disks(services: *BootServices) !void {
    const handles = try services.locateHandleBuffer(.all_handles) orelse return;
    // A handle that is no controller gives an error.
    for (handles) |handle| services.connectController(handle, null, null, true) catch {};
}

/// Returns null after a message, when no disk or more than one is right. `install_on` is the argument of `iso_image`.
fn choose_disk(services: *BootServices, disks: []Disk, install_on: ?[]const u8) ?*Disk {
    if (disks.len == 0) {
        print("found no disk. Nothing changed", .{});
        print("check that the firmware shows the disk. A RAID card can hide it", .{});
        return null;
    }
    const choice = install_on orelse {
        if (disks.len == 1) return &disks[0];
        print("found {d} disks. Without install_on, castor needs exactly one", .{disks.len});
        print_disks(services, disks);
        print("nothing changed. Set install_on of iso_image, and build the image again", .{});
        return null;
    };
    if (std.mem.eql(u8, choice, "smallest_disk")) return smallest_disk(services, disks);
    return disk_in_slot(services, disks, choice);
}

fn smallest_disk(services: *BootServices, disks: []Disk) ?*Disk {
    var memory: [disks_max]device_path.Candidate = undefined;
    for (memory[0..disks.len], disks) |*candidate, *disk| candidate.* = .{ .size = disk.size(), .path = text_of(services, disk.path) };
    if (device_path.smallest(memory[0..disks.len])) |index| {
        if (disks.len > 1) print("found {d} disks. castor installs on the smallest one", .{disks.len});
        return &disks[index];
    }
    print("the firmware gives the smallest disks one path, so castor cannot choose", .{});
    print_disks(services, disks);
    print("nothing changed. Disconnect one of them, and start again", .{});
    return null;
}

fn disk_in_slot(services: *BootServices, disks: []Disk, slot: []const u8) ?*Disk {
    var found: ?*Disk = null;
    var count: usize = 0;
    for (disks) |*disk| {
        if (!device_path.is_in_slot(text_of(services, disk.path), slot)) continue;
        found = disk;
        count += 1;
    }
    if (count == 1) return found;
    if (count == 0) {
        print("no disk is in the slot that install_on names:", .{});
    } else print("{d} disks are in this slot. Add the next part of the path to install_on:", .{count});
    print("{s}", .{slot[0..@min(slot.len, path_characters_shown)]});
    print("the computer has these disks:", .{});
    print_disks(services, disks);
    print("nothing changed. Correct install_on, and build the image again", .{});
    return null;
}

fn print_disks(services: *BootServices, disks: []const Disk) void {
    for (disks) |*disk| print_disk(services, disk);
}

fn print_disk(services: *BootServices, disk: *const Disk) void {
    var text: [path_characters_shown]u8 = undefined;
    print("disk of {d} MiB:", .{disk.size() >> 20});
    // On its own line, a path fits in 80 columns more often, and a person copies it.
    print("{s}", .{write_path(services, disk.path, &text)});
}

/// Writes the path as ASCII.
fn write_path(services: *BootServices, path: *const DevicePath, text: []u8) []const u8 {
    const characters = text_of(services, path);
    const length = @min(characters.len, text.len);
    for (text[0..length], characters[0..length]) |*byte, character| byte.* = std.math.cast(u7, character) orelse '?';
    return text[0..length];
}

/// The path in the text form of the firmware. The short form for a display can leave out the port of a
/// disk. The text is empty when the firmware has no memory or no such protocol.
fn text_of(services: *BootServices, path: *const DevicePath) []const u16 {
    var protocol: ?*const anyopaque = null;
    if (services._locateProtocol(&DevicePathToText.guid, null, &protocol) != .success) return &.{};
    const converter: *const DevicePathToText = @ptrCast(@alignCast(protocol.?));
    return std.mem.span(converter.convert_path(path, false, true) orelse return &.{});
}

fn refuse_system(err: anyerror) void {
    switch (err) {
        error.OtherSystem => {
            print("the disk has the ID of this system, but other bytes", .{});
            print("somebody changed the disk, or it is damaged. castor does not start it", .{});
            print("to install again, first erase the disk. This deletes all its data", .{});
        },
        error.OutOfResources => print("the computer has too little memory to start this system. Add memory", .{}),
        else => print("cannot start the system on the disk: {t}", .{err}),
    }
    print("castor did not change the disk", .{});
}

fn refuse_installation(disk: *const Disk, err: anyerror) void {
    switch (err) {
        error.DiskHasData => print("this disk has data, for example another version of the system", .{}),
        error.DiskTooSmall => print("this disk is too small. Use a larger one, or change install_on", .{}),
        error.MediumIsDamaged => print("the ISO image has wrong bytes. Attach it or copy it again", .{}),
        error.DiskIsDamaged => return print("this disk does not return the bytes that castor wrote. Replace it", .{}),
        else => print("cannot install: {t}", .{err}),
    }
    print("{s}", .{if (disk.is_changed) "castor wrote only where the disk had zeros" else "nothing changed on the disk"});
    if (err == error.DiskHasData) {
        // When the disk for the system is missing, the smallest disk can be one for data.
        print("if this is the right disk, erase all of it. This deletes all its data", .{});
        print("if it is not, change install_on, and build the image again", .{});
    } else if (err == error.MediumIsDamaged and disk.is_changed) {
        print("to install, first erase the whole disk. This deletes all its data", .{});
    } else if (disk.is_changed) print("to repeat, start the computer from the ISO image again", .{});
}

/// Finds each whole disk that can take a system, and that is not the medium with this program.
fn find_disks(services: *BootServices, handles: []const uefi.Handle, medium: uefi.Handle, memory: *[disks_max]Disk) ![]Disk {
    const medium_device = (try services.handleProtocol(DevicePath, medium)).?;
    var count: usize = 0;
    for (handles) |handle| {
        const blocks = (try services.handleProtocol(BlockIo, handle)).?;
        const media = blocks.media;
        if (media.logical_partition or !media.media_present or media.removable_media or media.read_only) continue;
        const device = try services.handleProtocol(DevicePath, handle) orelse continue;
        if (is_on(medium_device, device)) continue;
        if (count == disks_max) return error.TooManyDisks;
        memory[count] = .{ .blocks = blocks, .path = device };
        count += 1;
    }
    return memory[0..count];
}

/// Whether `path` is the device or a partition of it.
fn is_on(path: *const DevicePath, device: *const DevicePath) bool {
    // The last node only ends the path.
    const length = device.size() - @sizeOf(DevicePath);
    const path_bytes: [*]const u8 = @ptrCast(path);
    const device_bytes: [*]const u8 = @ptrCast(device);
    return path.size() >= length and std.mem.eql(u8, path_bytes[0..length], device_bytes[0..length]);
}

/// Copies the system from the medium. The first copy of the partition table comes last, so the disk of an installation that
/// stopped early has no system.
fn install(services: *BootServices, disk: *Disk, medium: uefi.Handle, digest: *const [32]u8) !void {
    const file = try open(services, medium, medium_path);
    const files = [_]fat.File{.{ .folder = .boot, .name = system_name, .size = std.math.cast(u32, try size_of(file)) orelse return error.MediumIsDamaged }};
    const volume: fat.Volume = .init(disk.block_size(), &files);
    if (target_disk.partition_offset + @as(u64, volume.sectors()) * disk.block_size() + target_disk.checked_bytes > disk.size()) return error.DiskTooSmall;
    const table = disk.table(volume.sectors(), gpt.guid_of(digest));
    if (!try disk.has_free_ends(table)) return error.DiskHasData;

    var writer: target_disk.DiskWriter = try .init(disk, table.first_block);
    write_volume(volume, table, &writer.interface, file, digest) catch |err| return if (err == error.WriteFailed) writer.failure orelse err else err;
    // The other clusters are free, so their bytes do not matter.
    try writer.end();
    print("checking the disk", .{});
    try disk.flush();
    try disk.check_digest(table.first_block + volume.first_file_sector(), files[0].size, digest);
    try disk.write_table(table);
}

fn write_volume(volume: fat.Volume, table: gpt.Table, out: *std.Io.Writer, file: *File, digest: *const [32]u8) !void {
    try volume.start(out, std.mem.readInt(u32, digest[0..4], .little), @intCast(table.first_block));
    const size = volume.files[0].size;
    const chunk = try allocate(target_disk.chunk_bytes);
    var sha256: Sha256 = .init(.{});
    var copied: u32 = 0;
    var shown_tenths: u64 = 0;
    print("installing {d} MiB", .{size >> 20});
    while (copied < size) {
        const length = try file.read(chunk[0..@min(chunk.len, size - copied)]);
        if (length == 0) return error.MediumIsDamaged;
        sha256.update(chunk[0..length]);
        try out.writeAll(chunk[0..length]);
        copied += @intCast(length);
        const tenths = @as(u64, copied) * 10 / size;
        if (tenths > shown_tenths) print("{d}%", .{tenths * 10});
        shown_tenths = tenths;
    }
    if (!std.mem.eql(u8, &sha256.finalResult(), digest)) return error.MediumIsDamaged;
    try volume.end_file(out, volume.files[0]);
}

/// Starts the system on the disk. The GUID says only which system the disk should have, so this compares the digest. It
/// starts the bytes that it compared, because the disk could give others the next time.
fn start_system(services: *BootServices, handles: []const uefi.Handle, disk: *const Disk, digest: *const [32]u8) !void {
    const partition = try find_partition(services, handles, disk, &gpt.partition_of(gpt.guid_of(digest)));
    const file = try open(services, partition, system_path);
    const bytes = try allocate(@intCast(try size_of(file)));
    var done: usize = 0;
    print("checking the system on the disk", .{});
    while (done < bytes.len) {
        const length = try file.read(bytes[done..]);
        if (length == 0) return error.OtherSystem;
        done += length;
    }
    var found: [32]u8 = undefined;
    Sha256.hash(bytes, &found, .{});
    if (!std.mem.eql(u8, &found, digest)) return error.OtherSystem;
    print("the disk has this system already, so castor starts it", .{});
    const path = try (try services.handleProtocol(DevicePath, partition)).?.createFileDevicePath(uefi.pool_allocator, system_path);
    const image = try firmware.load(services, @ptrCast(path), bytes);
    // The system needs the memory.
    firmware.free(bytes);
    const result = try services.startImage(image);
    return result.code.err();
}

fn find_partition(services: *BootServices, handles: []const uefi.Handle, disk: *const Disk, guid: *const gpt.Guid) !uefi.Handle {
    for (handles) |handle| {
        const path = try services.handleProtocol(DevicePath, handle) orelse continue;
        if (is_on(path, disk.path) and has_partition(path, guid)) return handle;
    }
    return error.OtherSystem;
}

/// Whether a node of the path is the partition.
fn has_partition(path: *const DevicePath, guid: *const gpt.Guid) bool {
    var node: ?*const DevicePath = path;
    while (node) |current| : (node = current.next()) {
        if (current.type != .media or current.subtype != 1) continue;
        const partition: *const uefi.DevicePath.Media.HardDriveDevicePath = @ptrCast(current);
        if (std.mem.eql(u8, &partition.partition_signature, guid)) return true;
    }
    return false;
}

fn open(services: *BootServices, volume: uefi.Handle, path: [*:0]const u16) !*File {
    const file_system = try services.handleProtocol(uefi.protocol.SimpleFileSystem, volume) orelse return error.NoFileSystem;
    return (try file_system.openVolume()).open(path, .read, .{});
}

fn size_of(file: *File) !u64 {
    // This position means the end of the file.
    try file.setPosition(std.math.maxInt(u64));
    const size = try file.getPosition();
    try file.setPosition(0);
    return size;
}
