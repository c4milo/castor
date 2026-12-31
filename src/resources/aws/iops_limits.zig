//! The check of the argument `iops`, for a volume of EC2 and for a database of RDS.
const alondra = @import("alondra");
const dique = @import("dique");
const Scope = @import("../scope.zig").Scope;

/// What AWS allows for a type of storage.
pub const Iops = struct {
    range: dique.Range,
    /// The most for each GiB. A small volume can have `range.min` in any case.
    per_gib: u32,
    is_required: bool = false,
};

/// Checks `iops` for `size` GiB of storage. `allowed` is null when the type does not take the argument.
pub fn check(scope: Scope, storage_type: anytype, size: u32, iops: ?u32, allowed: ?Iops) alondra.Error!void {
    const of_type = allowed orelse {
        if (iops == null) return;
        scope.mistake.headline.print("The type {t} takes no iops", .{storage_type});
        return scope.refuse("iops", "the type {t} does not take it", .{storage_type});
    };
    const present = iops orelse {
        if (!of_type.is_required) return;
        return scope.fail("missing argument for iops, which the type {t} needs", .{storage_type});
    };
    try dique.check_range(scope, "iops", present, of_type.range);
    const most = @max(of_type.range.min, size * of_type.per_gib);
    if (present > most) return scope.refuse("iops", "{d} is more than {d}, the most for {d} GiB of {t}", .{ present, most, size, storage_type });
}
