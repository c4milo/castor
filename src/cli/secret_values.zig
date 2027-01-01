//! Decrypts the values that `encrypted_secret` names, for the commands that need them. No output has them.
const std = @import("std");
const castor = @import("castor");
const SecretFiles = @import("io").SecretFiles;
const secret_store = @import("secret_store.zig");
const secret_file = @import("secret_file");
const stdx = @import("stdx");
const KeyFile = @import("secret_keys.zig").KeyFile;

const Members = secret_file.Members;
const VisibleText = castor.VisibleText;

pub const SecretValues = struct {
    files: *SecretFiles,
    keys: KeyFile,
    crypto: *const stdx.crypto.Context,
    /// The files that castor decrypted, by their paths.
    decrypted: std.StringArrayHashMapUnmanaged(Members) = .empty,
    /// Why castor cannot decrypt a value, after `error.Refused`.
    reason: []const u8 = "",

    pub fn get(values: *SecretValues, reference: castor.SecretReference) error{ Refused, OutOfMemory }![]const u8 {
        const members = try values.open(reference.file);
        // The check of `encrypted_secret` found an encrypted text here, in the same bytes.
        return secret_file.find(members, reference.names) catch unreachable;
    }

    fn open(values: *SecretValues, path: []const u8) error{ Refused, OutOfMemory }!Members {
        if (values.decrypted.get(path)) |members| return members;
        const arena = values.keys.arena;
        const keys = values.keys.read() catch |err| return values.refuse(err, "read your key", .{});
        var place: []const u8 = "";
        const contents = secret_file.decrypt(arena, values.crypto, keys, values.files.encrypted.get(path).?, &place) catch |err| {
            const shown: VisibleText = .{ .text = values.files.sources.shown_path(path) };
            if (err == error.NotReader) return values.refuse(err, "decrypt {f}", .{shown});
            return values.refuse(err, "decrypt {f} at {f}", .{ shown, VisibleText{ .text = place } });
        };
        try values.decrypted.put(arena, path, contents.values);
        return contents.values;
    }

    fn refuse(values: *SecretValues, err: anyerror, comptime action: []const u8, arguments: anytype) error{ Refused, OutOfMemory } {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        values.reason = try std.fmt.allocPrint(values.keys.arena, "cannot " ++ action ++ ": {s}", arguments ++ .{secret_store.reason(err)});
        return error.Refused;
    }
};
