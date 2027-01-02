//! Reads an object or a file of the state, which is JSON with the number of its format.
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || error{ InvalidState, NewerState };

/// castor refuses a text with a larger number than `format`, because a newer castor wrote it.
pub fn parse(comptime Document: type, gpa: Allocator, text: []const u8, format: u64) Error!std.json.Parsed(Document) {
    // Another format can have other members.
    const version = std.json.parseFromSlice(struct { format: u64 }, gpa, text, .{ .ignore_unknown_fields = true }) catch |err| return refuse(err);
    defer version.deinit();
    if (version.value.format > format) return error.NewerState;
    return std.json.parseFromSlice(Document, gpa, text, .{ .allocate = .alloc_always }) catch |err| return refuse(err);
}

fn refuse(err: anyerror) Error {
    return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidState;
}
