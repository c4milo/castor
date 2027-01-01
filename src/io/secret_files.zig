//! Checks the files of `encrypted_secret`. It needs no key, because the names in such a file are not encrypted.
const std = @import("std");
const castor = @import("castor");
const secret_file = @import("secret_file");
const source_files = @import("source_files.zig");

const Allocator = std.mem.Allocator;
const Refusal = castor.SecretReader.Refusal;
const SecretReference = castor.SecretReference;
const SourceFiles = source_files.SourceFiles;

pub const SecretFiles = struct {
    /// The paths start at its folder.
    sources: *const SourceFiles,
    /// The files that castor read, by their paths. It copies each path, because a second run of the file frees the first one.
    encrypted: std.StringArrayHashMapUnmanaged(secret_file.File) = .empty,

    pub fn reader(files: *SecretFiles) castor.SecretReader {
        return .{ .context = files, .check = check };
    }

    fn check(context: ?*anyopaque, reference: SecretReference) ?Refusal {
        const files: *SecretFiles = @ptrCast(@alignCast(context.?));
        const file = files.open(reference.file) catch |err| return files.explain_file(reference.file, err);
        _ = secret_file.find(file.secrets, reference.names) catch |err| return files.explain_names(reference, err);
        return null;
    }

    /// Reads each file once.
    fn open(files: *SecretFiles, path: []const u8) !secret_file.File {
        if (files.encrypted.get(path)) |file| return file;
        const arena = files.sources.arena;
        try files.sources.check_path(path);
        const text = try files.sources.folder.readFileAlloc(files.sources.io, path, arena, .limited(castor.limits.secret_file_bytes_max + 1));
        const file = try secret_file.parse_encrypted(arena, text);
        try files.encrypted.put(arena, try arena.dupe(u8, path), file);
        return file;
    }

    fn explain_file(files: *const SecretFiles, path: []const u8, err: anyerror) Refusal {
        const text = files.print("{s}: {s}", .{ files.sources.shown_path(path), file_reason(err) });
        return .{ .parameter = .file, .reason = text, .help = switch (err) {
            error.NotEncrypted, error.NotSecretFile => "Write each value into a new file with castor secrets set",
            error.FileNotFound => "Make it with castor secrets set",
            else => null,
        } };
    }

    fn explain_names(files: *const SecretFiles, reference: SecretReference, err: error{ NoSuchName, NotOneValue }) Refusal {
        const path = files.sources.shown_path(reference.file);
        const names = std.mem.join(files.sources.arena, ".", reference.names) catch return out_of_memory;
        return .{ .parameter = .names, .reason = switch (err) {
            error.NoSuchName => files.print("{s} has no value at {s}", .{ path, names }),
            error.NotOneValue => files.print("{s} has more names below {s}. Add the names that lead to one value", .{ path, names }),
        } };
    }

    fn print(files: *const SecretFiles, comptime format: []const u8, arguments: anytype) []const u8 {
        return std.fmt.allocPrint(files.sources.arena, format, arguments) catch out_of_memory.reason;
    }
};

comptime {
    // castor can name each value that such a file can have.
    std.debug.assert(secret_file.depth_max == castor.limits.secret_key_names_max);
    std.debug.assert(secret_file.readers.readers_max == castor.limits.secret_readers_max);
}

const out_of_memory: Refusal = .{ .parameter = .file, .reason = "the computer has no memory left" };

/// The words for an error of a file of secrets.
pub fn file_reason(err: anyerror) []const u8 {
    return switch (err) {
        error.NotJson => "it is not one correct JSON object",
        error.DuplicateName => "an object has two members with the same name",
        error.TooDeep => std.fmt.comptimePrint("more than {d} names lead to a value", .{secret_file.depth_max}),
        error.InvalidName => "a name is empty, or it has the character U+0000",
        error.LongNames => "the names that lead to a value have more than about 1000 bytes together",
        error.NotText => "a value is not a string. Write a number or a boolean as a string",
        error.EmptyValue => "a value is empty",
        error.EmptyObject => "a name has no value below it. Delete the name",
        error.NotEncrypted => "a value in it is not encrypted",
        error.NotSecretFile => "it is no file of castor secrets. Such a file has the two members readers and secrets",
        error.NoReader => "it has no reader",
        error.TooManyReaders => std.fmt.comptimePrint("it has more than {d} readers", .{secret_file.readers.readers_max}),
        error.InvalidReader => "a reader in it is not correct. Restore the file from git",
        error.StreamTooLong => std.fmt.comptimePrint("it has more than {d} bytes", .{castor.limits.secret_file_bytes_max}),
        error.OutOfMemory => out_of_memory.reason,
        else => source_files.reason(err),
    };
}
