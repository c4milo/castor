//! Reads and writes one encrypted file for the commands of `castor secrets`.
const std = @import("std");
const castor = @import("castor");
const safe_file = @import("safe_file.zig");
const secret_file = @import("secret_file");
const secret_files = @import("io").secret_files;
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const PrivateKey = secret_file.PrivateKey;
const Members = secret_file.Members;
const VisibleText = castor.VisibleText;

/// An encrypted file, and what is in it.
pub const Opened = struct {
    /// Null for a file that does not exist yet.
    text: ?[]const u8,
    encrypted: Members,
    contents: secret_file.Contents,
};

pub const SecretStore = struct {
    io: Io,
    arena: Allocator,
    crypto: *const stdx.crypto.Context,
    /// The private keys of the person, with the current one first.
    keys: []const PrivateKey,
    /// The path of the encrypted file on the command line.
    path: []const u8,

    /// Decrypts the file. When there is no such file, it returns a new one that only this person can read.
    pub fn open(store: SecretStore) error{ Refused, OutOfMemory }!Opened {
        const text = store.read_text() catch |err| {
            if (err != error.FileNotFound) return store.refuse("read", err);
            try store.check_folder();
            const contents = secret_file.create(store.arena, store.crypto, &store.keys[0]) catch |other| return store.refuse("write", other);
            return .{ .text = null, .encrypted = .empty, .contents = contents };
        };
        return store.open_text(text);
    }

    /// Decrypts a file that must exist.
    pub fn open_existing(store: SecretStore) error{ Refused, OutOfMemory }!Opened {
        return store.open_text(store.read_text() catch |err| return store.refuse("read", err));
    }

    fn open_text(store: SecretStore, text: []const u8) error{ Refused, OutOfMemory }!Opened {
        const file = secret_file.parse_encrypted(store.arena, text) catch |err| return store.refuse("read", err);
        var place: []const u8 = "";
        const contents = secret_file.decrypt(store.arena, store.crypto, store.keys, file, &place) catch |err| return refuse_value(store.path, place, err);
        return .{ .text = text, .encrypted = file.secrets, .contents = contents };
    }

    fn check_folder(store: SecretStore) error{ Refused, OutOfMemory }!void {
        const folder = std.fs.path.dirname(store.path) orelse return;
        Io.Dir.cwd().access(store.io, folder, .{}) catch |err| return store.refuse("write", if (err == error.FileNotFound) error.NoFolder else err);
    }

    /// Encrypts the contents and replaces the file. A person never sees a file that is not complete.
    pub fn save(store: SecretStore, old: *const Opened, contents: *const secret_file.Contents) error{ Refused, OutOfMemory }!void {
        // A value can keep its encrypted text only under the same data key.
        const has_same_key = std.mem.eql(u8, &old.contents.data_key, &contents.data_key);
        const earlier: ?secret_file.Earlier = if (has_same_key) .{ .values = old.contents.values, .encrypted = old.encrypted } else null;
        const text = secret_file.encrypt(store.arena, store.crypto, contents, earlier) catch |err| return store.refuse("write", err);
        store.check_text(text) catch |err| return store.refuse("write", switch (err) {
            error.NotReader, error.NoReader => error.LosesAccess,
            else => err,
        });
        (if (old.text) |old_text| store.replace(text, old_text) else store.create(text)) catch |err| return store.refuse("write", err);
    }

    /// A text that this person cannot decrypt would replace all the secrets in the file.
    fn check_text(store: SecretStore, text: []const u8) !void {
        if (text.len > castor.limits.secret_file_bytes_max) return error.StreamTooLong;
        var place: []const u8 = "";
        _ = try secret_file.decrypt(store.arena, store.crypto, store.keys, try secret_file.parse_encrypted(store.arena, text), &place);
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
    pub fn is_same(store: SecretStore, opened: *const Opened) error{OutOfMemory}!bool {
        const text = store.read_text() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileNotFound => return opened.text == null,
            else => return false,
        };
        return if (opened.text) |old| std.mem.eql(u8, text, old) else false;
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

/// Says why castor cannot decrypt the value or the reader at these names.
fn refuse_value(path: []const u8, names: []const u8, err: anyerror) error{ Refused, OutOfMemory } {
    if (err == error.OutOfMemory or err == error.NotReader) return refuse_file("decrypt", path, err);
    std.debug.print("castor: cannot decrypt {f} at {f}: {s}\n", .{ VisibleText{ .text = path }, VisibleText{ .text = names }, reason(err) });
    return error.Refused;
}

pub const name_rule = std.fmt.comptimePrint("A name has {d} characters at most. They are letters, digits and . _ - @, and the first one is no -", .{secret_file.keys.name_max});

pub fn reason(err: anyerror) []const u8 {
    return switch (err) {
        error.LongLine => std.fmt.comptimePrint("it has more than {d} bytes, and a terminal can cut it. Give the value through a pipe, or use castor secrets edit", .{castor.limits.secret_line_bytes_max}),
        error.SeveralLines => "it has more than one line. Give the value through a pipe, or use castor secrets edit",
        error.NoKey => "you have no key. Make one with castor secrets keygen",
        error.NotKey => "it has a line that is no private key and no comment. A private key starts with " ++ PrivateKey.prefix,
        error.NotPublicKey => "it is not one public key. A public key starts with " ++ secret_file.PublicKey.prefix,
        error.PrivateKeyGiven => "it has a private key, which only its owner can have. Ask the owner for the output of castor secrets public-key",
        error.InvalidOwner => "a key needs a space and the name of its owner after it. " ++ name_rule,
        error.WrongPublicKey => "no private key belongs to this public key. Ask its owner for the output of castor secrets public-key",
        error.NotReader => "you are not one of its readers. Give the output of castor secrets public-key to a reader, who then runs castor secrets add-reader, or castor secrets replace-reader if you had another key",
        error.LosesAccess => "you could not read it afterwards. Another reader must make this change",
        error.ReaderChanged => "a person who cannot read the file added or changed this reader. Restore the file from git",
        error.Changed => "a person who cannot read the file changed or moved this value. Restore it from git, or delete it from the file and set it again",
        error.LongValue => std.fmt.comptimePrint("a value has more than {d} bytes", .{stdx.crypto.cose.secret_len_max}),
        error.ChangedMeanwhile => "another program changed it at the same time. castor did not write your change",
        error.PathAlreadyExists => "another program made it at the same time, or it is a symbolic link to a file that does not exist. castor wrote nothing",
        error.KeyInPath => "CASTOR_SECRETS_KEY_FILE has a key and not a path. Put the key into CASTOR_SECRETS_KEY",
        error.EmptyKeyFile => "it has no key. Delete it, and make a key with castor secrets keygen",
        error.EmptyKeyVariable => "it has no key. Copy the whole key file into it, with its line breaks",
        error.LongKeyFile => std.fmt.comptimePrint("it has more than {d} bytes. Delete the keys that no file needs", .{castor.limits.secret_key_file_bytes_max}),
        error.FileLocksUnsupported => "its file system has no locks. Move it to another disk",
        error.NoFolder => "its folder does not exist",
        error.NoHomeFolder => "set HOME or CASTOR_SECRETS_KEY_FILE",
        error.NoEditor => "set EDITOR to a program that changes the file. Or use castor secrets set, which needs no editor",
        error.EditorFailed => "the editor failed. Set EDITOR to another one",
        else => secret_files.file_reason(err),
    };
}
