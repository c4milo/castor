//! The storage of an RDS database, and what AWS allows for it. The numbers are those for PostgreSQL, MySQL and MariaDB.
//! Other engines have different limits.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const iops_limits = @import("iops_limits.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Range = dique.Range;
const Scope = scope_module.Scope;

pub const StorageType = enum { gp2, gp3, io1, io2 };

const Allowed = struct {
    /// In GiB.
    size: Range,
    /// Null when the type does not take the argument `iops`.
    iops: ?iops_limits.Iops = null,
};

const size_max: u32 = 65_536;

const allowed: std.EnumArray(StorageType, Allowed) = .init(.{
    .gp2 = .{ .size = .{ .min = 20, .max = size_max } },
    .gp3 = .{ .size = .{ .min = 20, .max = size_max }, .iops = .{ .range = .{ .min = 12_000, .max = 64_000 }, .per_gib = 500, .is_required = false } },
    .io1 = .{ .size = .{ .min = 100, .max = size_max }, .iops = .{ .range = .{ .min = 1_000, .max = 256_000 }, .per_gib = 50, .is_required = true } },
    .io2 = .{ .size = .{ .min = 100, .max = size_max }, .iops = .{ .range = .{ .min = 1_000, .max = 256_000 }, .per_gib = 1_000, .is_required = true } },
});

/// From this size, RDS spreads a gp3 database over several volumes. Only then does it take `iops` and `storage_throughput`.
const gp3_striped_size_min: u32 = 400;
/// In MiB per second.
const throughput_range: Range = .{ .min = 500, .max = 4_000 };
/// The IOPS that gp3 needs for each MiB per second.
const iops_per_throughput: u32 = 4;
/// The most GiB for each of the IOPS of io1 and io2.
const gib_per_iops_max: u32 = 2;

/// The arguments of an `aws.db_instance` about its storage.
pub const Storage = struct {
    type: StorageType,
    size: u32,
    size_max: ?u32,
    iops: ?u32,
    throughput: ?u32,

    pub fn check(storage: Storage, scope: Scope) Error!void {
        try dique.check_range(scope, "allocated_storage", storage.size, allowed.get(storage.type).size);
        try storage.check_size_max(scope);
        try storage.check_iops(scope);
        try storage.check_throughput(scope);
    }

    fn check_size_max(storage: Storage, scope: Scope) Error!void {
        const most = storage.size_max orelse return;
        // AWS needs 10% more than the size that the database starts with.
        const least = std.math.divCeil(u32, storage.size * 11, 10) catch unreachable;
        if (most < least) return scope.refuse("max_allocated_storage", "{d} is less than {d}, which is 10% more than allocated_storage", .{ most, least });
        if (most > size_max) return scope.refuse("max_allocated_storage", "{d} is more than {d}", .{ most, size_max });
    }

    fn check_iops(storage: Storage, scope: Scope) Error!void {
        const of_type = allowed.get(storage.type).iops;
        if (storage.iops != null and of_type != null) try storage.check_striped(scope, "iops");
        try iops_limits.check(scope, storage.type, storage.size, storage.iops, of_type);
        if (storage.type != .io1 and storage.type != .io2) return;
        // The ratio must hold also when RDS has enlarged the storage.
        const size = storage.size_max orelse storage.size;
        const least = std.math.divCeil(u32, size, gib_per_iops_max) catch unreachable;
        if (storage.iops.? < least) return scope.refuse("iops", "{d} is less than {d}, the least for {d} GiB of {t}", .{ storage.iops.?, least, size, storage.type });
    }

    fn check_throughput(storage: Storage, scope: Scope) Error!void {
        const throughput = storage.throughput orelse return;
        if (storage.type != .gp3) return scope.refuse_with_headline("storage_throughput", "Only the type gp3 takes storage_throughput", "only the type gp3 takes it", .{});
        try storage.check_striped(scope, "storage_throughput");
        try dique.check_range(scope, "storage_throughput", throughput, throughput_range);
        const iops = storage.iops orelse allowed.get(.gp3).iops.?.range.min;
        const needed = throughput * iops_per_throughput;
        if (iops < needed) return scope.refuse("storage_throughput", "{d} needs an iops of {d} or more, and the database has {d}", .{ throughput, needed, iops });
    }

    fn check_striped(storage: Storage, scope: Scope, parameter: []const u8) Error!void {
        if (storage.type != .gp3 or storage.size >= gp3_striped_size_min) return;
        scope.mistake.headline.print("gp3 takes {s} only from {d} GiB, and the database has {d} GiB", .{ parameter, gp3_striped_size_min, storage.size });
        return scope.refuse(parameter, "gp3 takes it only from {d} GiB, and the database has {d}", .{ gp3_striped_size_min, storage.size });
    }
};
