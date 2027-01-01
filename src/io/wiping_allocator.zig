//! An allocator that writes zero over memory before it frees it. The HTTP client keeps requests and answers in buffers of its
//! own, and they can have a secret key or a token.
const std = @import("std");

const Alignment = std.mem.Alignment;
const Allocator = std.mem.Allocator;

pub const WipingAllocator = struct {
    child: Allocator,

    pub fn allocator(wiping: *WipingAllocator) Allocator {
        return .{ .ptr = wiping, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, length: usize, alignment: Alignment, return_address: usize) ?[*]u8 {
        return child_of(context).rawAlloc(length, alignment, return_address);
    }

    /// Refuses, so that the caller moves the bytes to new memory and frees the old one.
    fn resize(_: *anyopaque, _: []u8, _: Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: Alignment, return_address: usize) void {
        std.crypto.secureZero(u8, memory);
        child_of(context).rawFree(memory, alignment, return_address);
    }

    fn child_of(context: *anyopaque) Allocator {
        const wiping: *WipingAllocator = @ptrCast(@alignCast(context));
        return wiping.child;
    }
};

test "freed memory has no secret" {
    var memory: [64]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&memory);
    var wiping: WipingAllocator = .{ .child = fixed.allocator() };
    const gpa = wiping.allocator();
    var secret = try gpa.dupe(u8, "example-secret");
    secret = try gpa.realloc(secret, 20);
    gpa.free(secret);
    try std.testing.expect(std.mem.find(u8, &memory, "example") == null);
}
