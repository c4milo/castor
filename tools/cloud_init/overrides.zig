//! What overrides.zon says about the schema. Each entry must match a part of the schema, so that an old one is found.
const std = @import("std");

pub const Overrides = struct {
    version: []const u8,
    names: []const struct { path: []const u8, name: []const u8 },
    secrets: []const struct { path: []const u8, advice: []const u8 },
    refusals: []const struct { path: []const u8, message: []const u8 },
    required: []const []const u8,
    open: []const []const u8,
    closed: []const []const u8,
    texts: []const []const u8,
    no_dict: []const []const u8,
};

/// The overrides, and the paths of those that the schema has used.
pub const Lookup = struct {
    arena: std.mem.Allocator,
    overrides: Overrides,
    used: std.StringHashMapUnmanaged(void) = .empty,

    pub fn name_of(lookup: *Lookup, path: []const u8) !?[]const u8 {
        for (lookup.overrides.names) |entry| {
            if (std.mem.eql(u8, entry.path, path)) return try lookup.use("name", path, entry.name);
        }
        return null;
    }

    /// The message for a key that castor refuses, unless the schema has it.
    pub fn refusal_of(lookup: *Lookup, path: []const u8) !?[]const u8 {
        for (lookup.overrides.secrets) |entry| {
            if (!std.mem.eql(u8, entry.path, path)) continue;
            const message = try std.fmt.allocPrint(lookup.arena, "it holds a secret, and other people can read user data. {s}", .{entry.advice});
            return try lookup.use("refusal", path, message);
        }
        for (lookup.overrides.refusals) |entry| {
            if (std.mem.eql(u8, entry.path, path)) return try lookup.use("refusal", path, entry.message);
        }
        return null;
    }

    /// Whether the list `kind` has the path.
    pub fn has(lookup: *Lookup, comptime kind: []const u8, path: []const u8) !bool {
        for (@field(lookup.overrides, kind)) |entry| {
            if (std.mem.eql(u8, entry, path)) return (try lookup.use(kind, path, true));
        }
        return false;
    }

    fn use(lookup: *Lookup, kind: []const u8, path: []const u8, result: anytype) !@TypeOf(result) {
        try lookup.used.put(lookup.arena, try std.mem.join(lookup.arena, " ", &.{ kind, path }), {});
        return result;
    }

    pub fn assert_all_used(lookup: *Lookup) !void {
        for (lookup.overrides.names) |entry| try lookup.assert_used("name", entry.path);
        for (lookup.overrides.secrets) |entry| try lookup.assert_used("refusal", entry.path);
        for (lookup.overrides.refusals) |entry| try lookup.assert_used("refusal", entry.path);
        inline for (.{ "required", "open", "closed", "texts", "no_dict" }) |kind| {
            for (@field(lookup.overrides, kind)) |path| try lookup.assert_used(kind, path);
        }
    }

    fn assert_used(lookup: *Lookup, kind: []const u8, path: []const u8) !void {
        if (lookup.used.contains(try std.mem.join(lookup.arena, " ", &.{ kind, path }))) return;
        std.debug.print("overrides.zon: the schema has no place for the {s} of {s}\n", .{ kind, path });
        return error.UnsupportedSchema;
    }
};
