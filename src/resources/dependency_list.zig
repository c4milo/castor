//! What each resource waits for: the earlier resources that must be ready at the provider before castor creates or changes
//! this one. A resource can wait only for earlier ones, so no two of them can wait for each other.
const std = @import("std");
const alondra = @import("alondra");
const limits = @import("../limits.zig");
const Secret = @import("../builtin/encrypted_secret.zig").Secret;
const resource_list = @import("resource_list.zig");
const resource_module = @import("resource.zig");

const Allocator = std.mem.Allocator;

pub const DependencyList = struct {
    /// The dependencies of the resource that castor checks now. A set, because a check can find the same one again.
    of_checked_resource: std.StaticBitSet(limits.resources_max) = .initEmpty(),
    /// The dependencies of the resources before it, one resource after the other. Each is a position in the `ResourceList`.
    of_earlier_resources: std.ArrayList(u32),

    pub fn init(gpa: Allocator) Allocator.Error!DependencyList {
        return .{ .of_earlier_resources = try .initCapacity(gpa, limits.dependencies_max) };
    }

    pub fn deinit(list: *DependencyList, gpa: Allocator) void {
        list.of_earlier_resources.deinit(gpa);
        list.* = undefined;
    }

    pub fn clear(list: *DependencyList) void {
        list.of_checked_resource = .initEmpty();
        list.of_earlier_resources.clearRetainingCapacity();
    }

    pub fn add(list: *DependencyList, index: u32) void {
        // castor only reads a data source, so it is ready.
        if (index >= resource_list.first_data_source) return;
        list.of_checked_resource.set(index);
    }

    /// Adds each resource that the value names, also inside its lists, dicts and records.
    pub fn add_handles(list: *DependencyList, value: anytype) void {
        const Type = @TypeOf(value);
        if (Type == []const u8) return;
        switch (@typeInfo(Type)) {
            .optional => if (value) |inner| list.add_handles(inner),
            .pointer => for (value) |item| list.add_handles(item),
            .@"struct" => list.add_fields(value),
            else => {},
        }
    }

    fn add_fields(list: *DependencyList, value: anytype) void {
        const Type = @TypeOf(value);
        if (@hasDecl(Type, "is_handle")) {
            // castor does not create a secret, and its index counts only secrets.
            if (comptime Type == alondra.Handle(Secret)) return;
            // An account or a region is no resource, and castor does not create it.
            if (comptime resource_module.is_resource(resource_list.Target(Type))) list.add(value.index);
            return;
        }
        inline for (@typeInfo(Type).@"struct".fields) |field| list.add_handles(@field(value, field.name));
    }

    /// The positions for the resource that castor checks now, in the order of the files. The next resource starts with
    /// none. Null when the list has no space for them.
    pub fn finish(list: *DependencyList) ?[]const u32 {
        const start = list.of_earlier_resources.items.len;
        if (list.of_checked_resource.count() > limits.dependencies_max - start) return null;
        var found = list.of_checked_resource.iterator(.{});
        while (found.next()) |index| list.of_earlier_resources.appendAssumeCapacity(@intCast(index));
        list.of_checked_resource = .initEmpty();
        return list.of_earlier_resources.items[start..];
    }
};

test "the positions have the order of the files, and none is there twice" {
    var list: DependencyList = try .init(std.testing.allocator);
    defer list.deinit(std.testing.allocator);
    for ([_]u32{ 7, 2, 7, 4095 }) |index| list.add(index);
    try std.testing.expectEqualSlices(u32, &.{ 2, 7, 4095 }, list.finish().?);
    try std.testing.expectEqualSlices(u32, &.{}, list.finish().?);
}

test "a list without space" {
    var list: DependencyList = try .init(std.testing.allocator);
    defer list.deinit(std.testing.allocator);
    list.of_earlier_resources.appendNTimesAssumeCapacity(0, limits.dependencies_max - 1);
    list.add(1);
    list.add(2);
    try std.testing.expectEqual(null, list.finish());
    list.clear();
    list.add(1);
    try std.testing.expectEqualSlices(u32, &.{1}, list.finish().?);
}
