//! secret_file: reads and writes a JSON file of secrets, which each of its readers opens with a private key of their own. Each
//! name stays readable, and each value is encrypted on its own in COSE (RFC 9052). The tag of a value also covers the names
//! that lead to it, so nobody can move a value to another name. It knows nothing about castor, and does no I/O: the caller
//! gives the texts, the keys and the crypto context.
const std = @import("std");
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const Base64 = std.base64.standard;
const Context = stdx.crypto.Context;
const Cose = stdx.crypto.cose;
const Json = std.json.Value;

pub const keys = @import("keys.zig");
pub const readers = @import("readers.zig");
pub const PrivateKey = keys.PrivateKey;
pub const PublicKey = keys.PublicKey;
pub const Reader = readers.Reader;
pub const Members = std.json.ObjectMap;

/// The names that can lead to one value.
pub const depth_max = 32;
/// An encrypted value starts with this. The rest is the message of COSE in base64.
const marker = "cose:";
/// The two members of a file.
const readers_name = "readers";
const secrets_name = "secrets";
/// What the tag of a value covers starts with this, so that no other text of the file opens in its place.
const purpose = "castor secret";

pub const ParseError = error{
    NotJson,
    DuplicateName,
    TooDeep,
    /// A name is empty, or it has the character that separates the names for the tag.
    InvalidName,
    /// The names that lead to a value are longer than COSE of stdx takes.
    LongNames,
    /// A value is no object and no string.
    NotText,
    EmptyValue,
    /// An object below the first one has no members. No tag covers its name, so anybody can add one.
    EmptyObject,
    OutOfMemory,
};

pub const ReadError = ParseError || readers.ParseError || error{
    /// The object has other members than the readers and the secrets.
    NotSecretFile,
    NotEncrypted,
};

pub const DecryptError = error{
    /// The file has the public key of none of the private keys.
    NotReader,
    /// Somebody who cannot read the file added or changed a reader.
    ReaderChanged,
    /// Somebody who cannot read the file changed a value, or moved it to another name.
    Changed,
    OutOfMemory,
};

pub const EncryptError = error{ LongValue, OutOfMemory };

/// An encrypted file.
pub const File = struct {
    readers: []const Reader,
    secrets: Members,
};

/// What is in a file, for a person who can read it.
pub const Contents = struct {
    readers: []const Reader,
    data_key: readers.DataKey,
    values: Members,
};

/// Reads an encrypted file. It needs no key.
pub fn parse_encrypted(arena: Allocator, text: []const u8) ReadError!File {
    const members = try parse_json(arena, text);
    const readers_member = members.get(readers_name) orelse return error.NotSecretFile;
    const secrets_member = members.get(secrets_name) orelse return error.NotSecretFile;
    if (members.count() != 2 or readers_member != .object or secrets_member != .object) return error.NotSecretFile;
    try check(secrets_member.object);
    try check_encrypted(secrets_member.object);
    return .{ .readers = try readers.parse(arena, readers_member.object), .secrets = secrets_member.object };
}

fn check_encrypted(members: Members) error{NotEncrypted}!void {
    for (members.values()) |member| switch (member) {
        .object => |inner| try check_encrypted(inner),
        else => if (!std.mem.startsWith(u8, member.string, marker)) return error.NotEncrypted,
    };
}

/// Reads the text of a JSON object that has only objects and strings.
pub fn parse(arena: Allocator, text: []const u8) ParseError!Members {
    const members = try parse_json(arena, text);
    try check(members);
    return members;
}

fn parse_json(arena: Allocator, text: []const u8) error{ NotJson, DuplicateName, OutOfMemory }!Members {
    const json = std.json.parseFromSliceLeaky(Json, arena, text, .{ .duplicate_field_behavior = .@"error" }) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.DuplicateField => error.DuplicateName,
        else => error.NotJson,
    };
    return if (json == .object) json.object else error.NotJson;
}

/// Checks the names and the values before `encrypt`.
pub fn check(members: Members) ParseError!void {
    return check_members(members, purpose.len + 1, 1);
}

/// `aad_len` counts the bytes of `Path` above these members.
fn check_members(members: Members, aad_len: usize, depth: usize) ParseError!void {
    if (depth > depth_max) return error.TooDeep;
    if (depth > 1 and members.count() == 0) return error.EmptyObject;
    for (members.keys(), members.values()) |name, member| {
        if (name.len == 0 or std.mem.findScalar(u8, name, 0) != null) return error.InvalidName;
        const len = aad_len + name.len + 1;
        if (len > Cose.aad_len_max) return error.LongNames;
        switch (member) {
            .object => |inner| try check_members(inner, len, depth + 1),
            .string => |value| if (value.len == 0) return error.EmptyValue,
            else => return error.NotText,
        }
    }
}

/// The encrypted or the plain text at the end of the names, one for each level.
pub fn find(values: Members, names: []const []const u8) error{ NoSuchName, NotOneValue }![]const u8 {
    std.debug.assert(names.len > 0);
    var members = values;
    for (names[0 .. names.len - 1]) |name| {
        const member = members.get(name) orelse return error.NoSuchName;
        if (member != .object) return error.NoSuchName;
        members = member.object;
    }
    const member = members.get(names[names.len - 1]) orelse return error.NoSuchName;
    return if (member == .object) error.NotOneValue else member.string;
}

/// Decrypts every value of a file from `parse_encrypted`. After an error, `place` has the names that lead to the reader or to
/// the value, with a dot between them.
pub fn decrypt(arena: Allocator, crypto: *const Context, private_keys: []const PrivateKey, file: File, place: *[]const u8) DecryptError!Contents {
    var reader: []const u8 = "";
    const data_key = readers.open(crypto, private_keys, file.readers, &reader) catch |err| {
        place.* = try std.fmt.allocPrint(arena, readers_name ++ ".{s}", .{reader});
        return err;
    };
    var key = crypto.cose.key_from(&data_key);
    defer key.wipe();
    var path: Path = .{};
    return .{ .readers = file.readers, .data_key = data_key, .values = try decrypt_members(arena, crypto, &key, file.secrets, &path, place) };
}

fn decrypt_members(arena: Allocator, crypto: *const Context, key: *const Cose.Key, encrypted: Members, path: *Path, place: *[]const u8) DecryptError!Members {
    var values: Members = .empty;
    for (encrypted.keys(), encrypted.values()) |name, member| {
        const len = path.enter(name);
        defer path.len = len;
        try values.put(arena, name, switch (member) {
            .object => |inner| .{ .object = try decrypt_members(arena, crypto, key, inner, path, place) },
            else => .{ .string = open(arena, crypto, key, member.string, path.aad()) catch |err| {
                place.* = try path.names(arena);
                return err;
            } },
        });
    }
    return values;
}

fn open(arena: Allocator, crypto: *const Context, key: *const Cose.Key, text: []const u8, aad: []const u8) error{ Changed, OutOfMemory }![]const u8 {
    const encoded = text[marker.len..];
    const sealed = try arena.alloc(u8, Base64.Decoder.calcSizeForSlice(encoded) catch return error.Changed);
    Base64.Decoder.decode(sealed, encoded) catch return error.Changed;
    const value = crypto.cose.open(try arena.alloc(u8, sealed.len), &.{ .keys = &.{key}, .aad = aad, .sealed = sealed }) catch |err| return switch (err) {
        error.UnknownKey, error.UnknownFormat, error.Auth => error.Changed,
        // The buffer is longer than the value, and `parse` checked the names.
        error.NoSpaceLeft, error.Invalid => unreachable,
    };
    return if (value.len > 0 and std.unicode.utf8ValidateSlice(value)) value else error.Changed;
}

/// The contents of a new file, which only the owner of this key can read.
pub fn create(arena: Allocator, crypto: *const Context, key: *const PrivateKey) error{ WrongPublicKey, OutOfMemory }!Contents {
    return with_readers(arena, crypto, .empty, &.{keys.public_key(crypto, key)});
}

/// These values for these readers, with a new data key. A reader of an older file cannot read the new one with its data key.
pub fn with_readers(arena: Allocator, crypto: *const Context, values: Members, public_keys: []const PublicKey) error{ WrongPublicKey, OutOfMemory }!Contents {
    const data_key = readers.create_data_key(crypto);
    const added = try arena.alloc(Reader, public_keys.len);
    for (public_keys, added) |public_key, *reader| reader.* = try readers.add(crypto, &data_key, public_key);
    return .{ .readers = added, .data_key = data_key, .values = values };
}

/// The secrets of a file before a change.
pub const Earlier = struct {
    values: Members,
    encrypted: Members,
};

/// Encrypts the values, and returns the text of the file. A value that is the same as in `earlier` keeps its encrypted text, so
/// that git shows only the names whose values changed. The data key must then be the same too. Without `earlier`, each value
/// gets a new text.
pub fn encrypt(arena: Allocator, crypto: *const Context, contents: *const Contents, earlier: ?Earlier) EncryptError![]const u8 {
    var key = crypto.cose.key_from(&contents.data_key);
    defer key.wipe();
    var path: Path = .{};
    var file: Members = .empty;
    try file.put(arena, readers_name, .{ .object = try readers.to_json(arena, contents.readers) });
    try file.put(arena, secrets_name, .{ .object = try encrypt_members(arena, crypto, &key, contents.values, earlier, &path) });
    return to_text(arena, file);
}

fn encrypt_members(arena: Allocator, crypto: *const Context, key: *const Cose.Key, values: Members, earlier: ?Earlier, path: *Path) EncryptError!Members {
    var encrypted: Members = .empty;
    for (values.keys(), values.values()) |name, member| {
        const len = path.enter(name);
        defer path.len = len;
        try encrypted.put(arena, name, switch (member) {
            .object => |inner| .{ .object = try encrypt_members(arena, crypto, key, inner, earlier_members(earlier, name), path) },
            else => .{ .string = unchanged(earlier, name, member.string) orelse try seal(arena, crypto, key, member.string, path.aad()) },
        });
    }
    return encrypted;
}

fn earlier_members(earlier: ?Earlier, name: []const u8) ?Earlier {
    const members = earlier orelse return null;
    const values = members.values.get(name) orelse return null;
    return if (values == .object) .{ .values = values.object, .encrypted = members.encrypted.get(name).?.object } else null;
}

/// The encrypted text of a value that did not change.
fn unchanged(earlier: ?Earlier, name: []const u8, value: []const u8) ?[]const u8 {
    const members = earlier orelse return null;
    const old = members.values.get(name) orelse return null;
    return if (old == .string and std.mem.eql(u8, old.string, value)) members.encrypted.get(name).?.string else null;
}

fn seal(arena: Allocator, crypto: *const Context, key: *const Cose.Key, value: []const u8, aad: []const u8) EncryptError![]const u8 {
    if (value.len > Cose.secret_len_max) return error.LongValue;
    const buffer = try arena.alloc(u8, Cose.sealed_len(value.len));
    // The lengths are right: the line above and `check` checked them.
    const sealed = crypto.cose.seal(buffer, &.{ .key = key, .aad = aad, .secret = value }) catch unreachable;
    const text = try arena.alloc(u8, marker.len + Base64.Encoder.calcSize(sealed.len));
    text[0..marker.len].* = marker.*;
    _ = Base64.Encoder.encode(text[marker.len..], sealed);
    return text;
}

/// Writes a JSON object as the text of a file.
pub fn to_text(arena: Allocator, members: Members) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "{f}\n", .{std.json.fmt(Json{ .object = members }, .{ .whitespace = .indent_2 })});
}

/// The purpose and the names that lead to a value, each with a zero byte after it. No name has one, so no two places have
/// the same bytes.
const Path = struct {
    buffer: [Cose.aad_len_max]u8 = (purpose ++ "\x00").* ++ @as([Cose.aad_len_max - purpose.len - 1]u8, @splat(0)),
    len: usize = purpose.len + 1,

    /// Goes to a member, and returns the length before. `check` made sure that the names fit.
    fn enter(path: *Path, name: []const u8) usize {
        const len = path.len;
        @memcpy(path.buffer[len..][0..name.len], name);
        path.buffer[len + name.len] = 0;
        path.len = len + name.len + 1;
        return len;
    }

    fn aad(path: *const Path) []const u8 {
        return path.buffer[0..path.len];
    }

    /// For a message. At least one name is in the path.
    fn names(path: *const Path, arena: Allocator) Allocator.Error![]const u8 {
        const text = try arena.dupe(u8, path.buffer[purpose.len + 1 .. path.len - 1]);
        std.mem.replaceScalar(u8, text, 0, '.');
        return text;
    }
};

test {
    // stdx's C code links only together with its Zig part. `-Dtest-filter` can leave out every test that uses that part.
    _ = &stdx.crypto.init;
    _ = keys;
    _ = readers;
}
