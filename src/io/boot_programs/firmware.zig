//! What the EFI programs share: messages, the input in the sections of their own file, and the start of another program.
const std = @import("std");

const uefi = std.os.uefi;
const DevicePath = uefi.protocol.DevicePath;

/// The time to read a message before the firmware goes on, and often clears the screen.
const message_microseconds = 10_000_000;

/// Prints a line on the console of the firmware, which is often a serial port too. A console can have only 80 columns.
pub fn print(comptime format: []const u8, arguments: anytype) void {
    const console = uefi.system_table.con_out orelse return;
    var bytes: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&bytes, "castor: " ++ format ++ "\r\n", arguments) catch return;
    var characters: [bytes.len:0]u16 = undefined;
    for (text, 0..) |byte, index| characters[index] = byte;
    characters[text.len] = 0;
    _ = console.outputString(characters[0..text.len :0]) catch return;
}

/// Gives a person the time to read, and then the firmware goes on with its next boot entry.
pub fn give_up(services: *uefi.tables.BootServices) uefi.Status {
    print("the firmware goes on in {d} seconds", .{message_microseconds / 1_000_000});
    services.stall(message_microseconds) catch {};
    return .load_error;
}

/// The firmware starts the computer again when a program takes five minutes, and a slow virtual CD can need more.
pub fn stop_watchdog(services: *uefi.tables.BootServices) void {
    // Not each firmware has a watchdog.
    services.setWatchdogTimer(0, 0, null) catch {};
}

/// The data of a section of this program. src/boot/iso.zig adds these sections.
pub fn section(program: *const uefi.protocol.LoadedImage, comptime name: []const u8) ?[]const u8 {
    const file = std.coff.Coff.init(program.image_base[0..program.image_size], true) catch return null;
    return file.getSectionData(file.getSectionByName(name) orelse return null);
}

/// Copies a program to where it can run. The firmware needs a path besides the bytes, or it refuses the program.
pub fn load(services: *uefi.tables.BootServices, path: *const DevicePath, bytes: []const u8) !uefi.Handle {
    var image: ?uefi.Handle = null;
    try services._loadImage(false, uefi.handle, path, bytes.ptr, bytes.len, @ptrCast(&image)).err();
    return image.?;
}

/// Allocates memory at the start of a page, because some disks need that.
pub fn allocate(length: usize) ![]u8 {
    const memory = try uefi.system_table.boot_services.?.allocatePages(.any, .loader_data, pages_of(length));
    return std.mem.sliceAsBytes(memory)[0..length];
}

pub fn free(bytes: []u8) void {
    const pages: [*]align(4096) uefi.Page = @ptrCast(@alignCast(bytes.ptr));
    uefi.system_table.boot_services.?.freePages(pages[0..pages_of(bytes.len)]) catch {};
}

fn pages_of(length: usize) usize {
    return std.math.divCeil(usize, length, 4096) catch unreachable;
}
