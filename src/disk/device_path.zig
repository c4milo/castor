//! The text that firmware writes for a device path of UEFI, such as `PciRoot(0x0)/Pci(0x2,0x0)/NVMe(0x1,00-00-00-00-00-00-00-00)`.
//! Each node is a step from the processor to the device.
const std = @import("std");

/// Whether the device is in the slot, which has the first nodes of its path. The last node of an NVMe disk has its own
/// number, so a new disk in the same slot has another path. The case of a letter does not matter, because some programs write `0x1f`
/// and others `0x1F`.
pub fn is_in_slot(path: []const u16, slot: []const u8) bool {
    if (path.len < slot.len) return false;
    for (path[0..slot.len], slot) |character, byte| {
        const other = std.math.cast(u7, character) orelse return false;
        if (std.ascii.toLower(other) != std.ascii.toLower(byte)) return false;
    }
    return path.len == slot.len or path[slot.len] == '/';
}

/// A disk that can get the system.
pub const Candidate = struct {
    /// In bytes.
    size: u64,
    path: []const u16,

    fn order(candidate: Candidate, other: Candidate) std.math.Order {
        const sizes = std.math.order(candidate.size, other.size);
        return if (sizes == .eq) std.mem.order(u16, candidate.path, other.path) else sizes;
    }
};

/// The index of the smallest disk, and of equal ones the first by its path, because the firmware can find the disks in another
/// order at each start. Null when two such disks have the same path. There is at least one candidate.
pub fn smallest(candidates: []const Candidate) ?usize {
    var found: usize = 0;
    var is_unique = true;
    for (candidates[1..], 1..) |candidate, index| switch (candidate.order(candidates[found])) {
        .lt => {
            found = index;
            is_unique = true;
        },
        .eq => is_unique = false,
        .gt => {},
    };
    return if (is_unique) found else null;
}

test "the paths decide between the smallest disks" {
    const text = std.unicode.utf8ToUtf16LeStringLiteral;
    const first: Candidate = .{ .size = 1, .path = text("Pci(0x1,0x0)") };
    const second: Candidate = .{ .size = 1, .path = text("Pci(0x2,0x0)") };
    const large: Candidate = .{ .size = 2, .path = text("Pci(0x0,0x0)") };
    try std.testing.expectEqual(0, smallest(&.{large}));
    try std.testing.expectEqual(1, smallest(&.{ large, first, second }));
    try std.testing.expectEqual(2, smallest(&.{ large, second, first }));
    try std.testing.expectEqual(2, smallest(&.{ second, second, first }));
    try std.testing.expectEqual(2, smallest(&.{ large, large, second }));
    try std.testing.expectEqual(null, smallest(&.{ first, large, first }));
}

test "a slot has the first nodes of a path" {
    const path = std.unicode.utf8ToUtf16LeStringLiteral("PciRoot(0x0)/Pci(0x1F,0x0)/NVMe(0x1,AA-00)");
    for ([_][]const u8{ "PciRoot(0x0)", "PciRoot(0x0)/Pci(0x1F,0x0)", "pciroot(0x0)/pci(0x1f,0x0)", "PciRoot(0x0)/Pci(0x1F,0x0)/NVMe(0x1,AA-00)" }) |slot| {
        try std.testing.expect(is_in_slot(path, slot));
    }
    for ([_][]const u8{ "", "PciRoot(0x0)/", "PciRoot(0x0)/Pci(0x1", "PciRoot(0x0)/Pci(0x1,0x0)", "Pci(0x1F,0x0)", "PciRoot(0x0)/Pci(0x1F,0x0)/NVMe(0x1,AA-00)/HD(1)" }) |slot| {
        try std.testing.expect(!is_in_slot(path, slot));
    }
    try std.testing.expect(!is_in_slot(&.{0xe9}, "i"));
}
