//! Reads and writes one encrypted file for the commands of `castor secrets`.
const std = @import("std");
const castor = @import("castor");
const safe_file = @import("safe_file.zig");
const secret_file = @import("secret_file");
const secret_files = @import("io").secret_files;
const stdx = @import("stdx");
const KeyFile = @import("secret_keys.zig").KeyFile;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Key = secret_file.Key;
const Members = secret_file.Members;
const VisibleText = castor.VisibleText;

/// An encrypted file, and what is in it.
pub const Opened = struct {
    text: []const u8,
    encrypted: Members,
    values: Members,
};

pub const SecretStore = struct {
    io: Io,
    arena: Allocator,
    crypto: *const stdx.crypto.Context,
    key_file: KeyFile,
    /// The path of the encrypted file on the command line.
    path: []const u8,

    /// Before castor asks for a value, so that nobody writes one that castor cannot encrypt.
    pub fn read_keys(store: SecretStore) error{ Refused, OutOfMemory }![]const Key {
        return store.key_file.read() catch |err| {
            const path = if (store.key_file.has_variable()) "CASTOR_SECRETS_KEY" else store.key_file.path() catch "the file of your keys";
            return if (err == error.NoKey) store.refuse("use", err) else refuse_file("read", path, err);
        };
    }

    /// Decrypts the file. Returns null when there is no such file.
    pub fn open(store: SecretStore, keys: []const Key) error{ Refused, OutOfMemory }!?Opened {
        const text = store.read_text() catch |err| {
            if (err != error.FileNotFound) return store.refuse("read", err);
            try store.check_folder();
            return null;
        };
        const encrypted = secret_file.parse_encrypted(store.arena, text) catch |err| return store.refuse("read", err);
        var place: []const u8 = "";
        const values = secret_file.decrypt(store.arena, store.crypto, keys, encrypted, &place) catch |err| return refuse_value(store.path, place, err);
        return .{ .text = text, .encrypted = encrypted, .values = values };
    }

    fn check_folder(store: SecretStore) error{ Refused, OutOfMemory }!void {
        const folder = std.fs.path.dirname(store.path) orelse return;
        Io.Dir.cwd().access(store.io, folder, .{}) catch |err| return store.refuse("write", if (err == error.FileNotFound) error.NoFolder else err);
    }

    pub const Change = struct {
        keys: []const Key,
        values: Members,
        /// The file before the change, or null for a new one.
        opened: ?*const Opened,
        /// Whether a value that did not change gets a new encrypted text too.
        encrypts_all: bool = false,
    };

    /// Encrypts the values and replaces the file. A person never sees a file that is not complete.
    pub fn save(store: SecretStore, change: Change) error{ Refused, OutOfMemory }!void {
        const earlier: ?secret_file.Earlier = if (change.opened) |old| .{ .values = old.values, .encrypted = old.encrypted } else null;
        const text = secret_file.encrypt(store.arena, store.crypto, &change.keys[0], change.values, if (change.encrypts_all) null else earlier) catch |err| return store.refuse("write", err);
        store.check_text(text, change.keys) catch |err| return store.refuse("write", err);
        (if (change.opened) |old| store.replace(text, old.text) else store.create(text)) catch |err| return store.refuse("write", err);
    }

    /// A text that castor cannot decrypt would replace all the secrets in the file.
    fn check_text(store: SecretStore, text: []const u8, keys: []const Key) !void {
        if (text.len > castor.limits.secret_file_bytes_max) return error.StreamTooLong;
        var place: []const u8 = "";
        _ = try secret_file.decrypt(store.arena, store.crypto, keys, try secret_file.parse_encrypted(store.arena, text), &place);
    }

    fn read_text(store: SecretStore) ![]const u8 {
        return Io.Dir.cwd().readFileAlloc(store.io, store.path, store.arena, .limited(castor.limits.secret_file_bytes_max + 1));
    }

    fn create(store: SecretStore, text: []const u8) !void {
        var file = try safe_file.start(store.io, store.path, text, .default_file, false);
        defer file.deinit(store.io);
        // It fails when another program made the file in the meantime.
        try file.link(store.io);
    }

    fn replace(store: SecretStore, text: []const u8, old: []const u8) !void {
        // The new file goes to where a symbolic link leads, so that the link stays.
        const path = try Io.Dir.cwd().realPathFileAlloc(store.io, store.path, store.arena);
        const locked = try safe_file.lock(store.io, path);
        defer locked.close(store.io);
        var file = try safe_file.start(store.io, path, text, (try locked.stat(store.io)).permissions, true);
        defer file.deinit(store.io);
        // Last, because a program such as git does not wait for the lock.
        if (!std.mem.eql(u8, try store.read_text(), old)) return error.ChangedMeanwhile;
        try file.replace(store.io);
    }

    /// Whether the file is still the same as when castor read it. It is also different when castor cannot read it any more.
    pub fn is_same(store: SecretStore, opened: ?*const Opened) error{OutOfMemory}!bool {
        const text = store.read_text() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileNotFound => return opened == null,
            else => return false,
        };
        return if (opened) |old| std.mem.eql(u8, text, old.text) else false;
    }

    pub fn refuse(store: SecretStore, action: []const u8, err: anyerror) error{ Refused, OutOfMemory } {
        return refuse_file(action, store.path, err);
    }
};

/// Says why castor cannot do this with the file.
pub fn refuse_file(action: []const u8, path: []const u8, err: anyerror) error{ Refused, OutOfMemory } {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    std.debug.print("castor: cannot {s} {f}: {s}\n", .{ action, VisibleText{ .text = path }, reason(err) });
    return error.Refused;
}

/// Says why castor cannot decrypt the value at these names.
fn refuse_value(path: []const u8, names: []const u8, err: anyerror) error{ Refused, OutOfMemory } {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    std.debug.print("castor: cannot decrypt {f} at {f}: {s}\n", .{ VisibleText{ .text = path }, VisibleText{ .text = names }, reason(err) });
    return error.Refused;
}

pub fn reason(err: anyerror) []const u8 {
    return switch (err) {
        error.LongLine => std.fmt.comptimePrint("it has more than {d} bytes, and a terminal can cut it. Give the value through a pipe, or use castor secrets edit", .{castor.limits.secret_line_bytes_max}),
        error.SeveralLines => "it has more than one line. Give the value through a pipe, or use castor secrets edit",
        error.NoKey => "you have no key. To get the one of your team, ask a person who has it. To make a new one, run castor secrets keygen",
        error.NotKey => "it has a line that is no key and no comment. A key starts with CASTOR-SECRETS-KEY-",
        error.OtherKey => "this value has another key than yours. Ask a person who can read it for the key",
        error.Changed => "somebody changed or moved this value without the key. Restore it from git, or delete it from the file and set it again",
        error.LongValue => std.fmt.comptimePrint("a value has more than {d} bytes", .{stdx.crypto.cose.secret_len_max}),
        error.ChangedMeanwhile => "another program changed it at the same time. castor did not write your change",
        error.PathAlreadyExists => "another program made it at the same time, or it is a symbolic link to a file that does not exist. castor wrote nothing",
        error.KeyInPath => "CASTOR_SECRETS_KEY_FILE has a key and not a path. Put the key into CASTOR_SECRETS_KEY",
        error.EmptyKeyFile => "it has no key. Write the key of your team into it. Or delete it, and make a new key with castor secrets keygen",
        error.LongKeyFile => std.fmt.comptimePrint("it has more than {d} bytes. Delete the keys that no file needs", .{castor.limits.secret_key_file_bytes_max}),
        error.FileLocksUnsupported => "its file system has no locks. Move it to another disk",
        error.NoFolder => "its folder does not exist",
        error.NoHomeFolder => "set HOME or CASTOR_SECRETS_KEY_FILE",
        error.NoEditor => "set EDITOR to a program that changes the file. Or use castor secrets set, which needs no editor",
        error.EditorFailed => "the editor failed. Set EDITOR to another one",
        else => secret_files.file_reason(err),
    };
}
