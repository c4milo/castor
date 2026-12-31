//! The start of a unified kernel image, an EFI program with a Linux kernel inside. It starts the kernel in its section
//! `.linux`, with the command line in `.cmdline` and the initramfs in `.initrd`. src/boot/iso.zig adds these sections.
//!
//! One signature covers the whole file, so with Secure Boot on, the firmware refuses a file with another command line or
//! initramfs. The kernel inside has no signature of castor. If it had one, a person could take it out of the file, and start
//! it with a command line and an initramfs of their own.
const std = @import("std");
const firmware = @import("firmware.zig");

const uefi = std.os.uefi;
const DevicePath = uefi.protocol.DevicePath;
const Status = uefi.Status;

/// The protocol of the UEFI specification, section 13.2, through which Linux asks for its initramfs.
const LoadFile2 = extern struct {
    load_file: *const fn (*const LoadFile2, ?*const anyopaque, bool, *usize, ?[*]u8) callconv(uefi.cc) Status,

    const guid align(8) = uefi.Guid{ .time_low = 0x4006c0c1, .time_mid = 0xfcb3, .time_high_and_version = 0x403e, .clock_seq_high_and_reserved = 0x99, .clock_seq_low = 0x6d, .node = .{ 0x4a, 0x6c, 0x87, 0x24, 0xe0, 0x6d } };
};

/// The protocol with which the firmware checks each program before it loads it: `EFI_SECURITY2_ARCH_PROTOCOL` of the UEFI
/// Platform Initialization specification, volume 2.
const Security2 = extern struct {
    check_file: Check,

    const Check = *const fn (*const Security2, ?*const DevicePath, ?*const anyopaque, usize, bool) callconv(uefi.cc) Status;
    pub const guid align(8) = uefi.Guid{ .time_low = 0x94ab2f58, .time_mid = 0x1438, .time_high_and_version = 0x4ef1, .clock_seq_high_and_reserved = 0x91, .clock_seq_low = 0x52, .node = .{ 0x18, 0x94, 0x1a, 0x3a, 0x0e, 0x68 } };
};

/// The device path where Linux looks for that protocol: the vendor media `LINUX_EFI_INITRD_MEDIA_GUID`, and then the end.
const initramfs_path align(8) = [_]u8{ 4, 3, 20, 0, 0x27, 0xe4, 0x68, 0x55, 0xfc, 0x68, 0x3d, 0x4f, 0xac, 0x74, 0xca, 0x55, 0x52, 0x31, 0xcc, 0x68 } ++ end_of_path;
const end_of_path = [_]u8{ 0x7f, 0xff, 4, 0 };

var kernel: []const u8 = undefined;
var initramfs: []const u8 = undefined;
var firmware_check: Security2.Check = undefined;
const initramfs_loader: LoadFile2 = .{ .load_file = load_initramfs };

pub fn main() Status {
    const services = uefi.system_table.boot_services.?;
    firmware.stop_watchdog(services);
    run(services) catch |err| firmware.print("cannot start Linux: {t}. castor changed nothing on the disk", .{err});
    return firmware.give_up(services);
}

fn run(services: *uefi.tables.BootServices) !void {
    const program = (try services.handleProtocol(uefi.protocol.LoadedImage, uefi.handle)).?;
    kernel = firmware.section(program, ".linux") orelse return error.NoKernel;
    const cmdline = firmware.section(program, ".cmdline") orelse return error.NoCommandLine;
    initramfs = firmware.section(program, ".initrd") orelse return error.NoInitramfs;
    var medium: ?uefi.Handle = null;
    try install(services, &medium, &DevicePath.guid, &initramfs_path);
    try install(services, &medium, &LoadFile2.guid, &initramfs_loader);
    const image = try load_kernel(services);
    const options = try uefi.pool_allocator.allocSentinel(u16, cmdline.len, 0);
    // castor allows only ASCII in a command line.
    for (options, cmdline) |*character, byte| character.* = byte;
    const loaded = (try services.handleProtocol(uefi.protocol.LoadedImage, image)).?;
    loaded.load_options = options.ptr;
    loaded.load_options_size = @intCast(@sizeOf(u16) * (options.len + 1));
    firmware.print("starting Linux. If no text follows, check console= in cmdline", .{});
    const result = try services.startImage(image);
    try result.code.err();
    return error.KernelReturned;
}

fn install(services: *uefi.tables.BootServices, handle: *?uefi.Handle, guid: *const uefi.Guid, interface: *const anyopaque) !void {
    try services._installProtocolInterface(@ptrCast(handle), @alignCast(guid), .native, @constCast(interface)).err();
}

/// Loads the kernel from the memory of this program. The firmware checked these bytes already, as a part of this file, so for
/// this one call its check passes them.
fn load_kernel(services: *uefi.tables.BootServices) !uefi.Handle {
    // The place of the kernel in memory.
    var path: [28]u8 align(8) = [_]u8{ 1, 3, 24, 0 } ++ [_]u8{0} ** 20 ++ end_of_path;
    std.mem.writeInt(u32, path[4..8], @intFromEnum(uefi.tables.MemoryType.loader_data), .little);
    std.mem.writeInt(u64, path[8..16], @intFromPtr(kernel.ptr), .little);
    std.mem.writeInt(u64, path[16..24], @intFromPtr(kernel.ptr) + kernel.len, .little);
    // Without this protocol, the firmware refuses the kernel when Secure Boot is on.
    var protocol: ?*const anyopaque = null;
    const status = services._locateProtocol(&Security2.guid, null, &protocol);
    if (status != .success) return firmware.load(services, @ptrCast(&path), kernel);
    const security: *Security2 = @ptrCast(@alignCast(@constCast(protocol.?)));
    firmware_check = security.check_file;
    security.check_file = check_file;
    defer security.check_file = firmware_check;
    return firmware.load(services, @ptrCast(&path), kernel);
}

fn check_file(security: *const Security2, path: ?*const DevicePath, bytes: ?*const anyopaque, size: usize, is_boot_policy: bool) callconv(uefi.cc) Status {
    if (@intFromPtr(bytes) == @intFromPtr(kernel.ptr) and size == kernel.len) return .success;
    return firmware_check(security, path, bytes, size, is_boot_policy);
}

/// Linux calls it twice: without a buffer to learn the size, and then with one.
fn load_initramfs(_: *const LoadFile2, _: ?*const anyopaque, is_boot_policy: bool, size: *usize, buffer: ?[*]u8) callconv(uefi.cc) Status {
    if (is_boot_policy) return .unsupported;
    const has_space = size.* >= initramfs.len;
    size.* = initramfs.len;
    const memory = buffer orelse return .buffer_too_small;
    if (!has_space) return .buffer_too_small;
    @memcpy(memory[0..initramfs.len], initramfs);
    return .success;
}
