//! disk: the formats of a disk that UEFI firmware can start: a GUID partition table, a FAT32 volume and an ISO 9660 image.
//! castor uses them to write an ISO image, and the installer in that image uses them to write a disk. This library does no
//! I/O, and it writes each format from its first byte to its last.
pub const device_path = @import("device_path.zig");
pub const fat = @import("fat.zig");
pub const gpt = @import("gpt.zig");
pub const iso9660 = @import("iso9660.zig");

test {
    _ = device_path;
    _ = fat;
    _ = gpt;
    _ = iso9660;
}
