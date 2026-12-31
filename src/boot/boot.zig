//! boot: makes an ISO image that installs a system on a disk, and a disk image that has the system already. The system is one EFI program with a Linux
//! kernel, its command line, and the files of an OCI image as an initramfs. This library does no I/O.
pub const Certificate = @import("Certificate.zig");
pub const disk_image = @import("disk_image.zig");
pub const initramfs = @import("initramfs.zig");
pub const iso = @import("iso.zig");
pub const pe = @import("pe.zig");
pub const PrivateKey = @import("PrivateKey.zig");
pub const signature = @import("signature.zig");
pub const unified_kernel = @import("unified_kernel.zig");

test {
    // `-Dtest-filter` can leave out every test that uses this function, and stdx needs it to link.
    _ = &@import("stdx").crypto.init;
    _ = Certificate;
    _ = @import("der.zig");
    _ = disk_image;
    _ = initramfs;
    _ = iso;
    _ = pe;
    _ = PrivateKey;
    _ = signature;
    _ = unified_kernel;
}
