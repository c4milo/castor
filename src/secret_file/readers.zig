//! The people and the programs that can read a file of secrets. Each file has one data key, which encrypts its values. The file
//! has that key once for each reader, encrypted with the public key of the reader.
const std = @import("std");
const stdx = @import("stdx");
const keys = @import("keys.zig");

const Allocator = std.mem.Allocator;
/// The same letters as in the text of a public key, so that a person can compare the two.
const Base64 = std.base64.url_safe_no_pad;
const Context = stdx.crypto.Context;
const Cose = stdx.crypto.cose;
const Hash = stdx.crypto.hash;
const Json = std.json.Value;
const Members = std.json.ObjectMap;
const PrivateKey = keys.PrivateKey;
const PublicKey = keys.PublicKey;
const Xwing = stdx.crypto.xwing;

/// In one file.
pub const readers_max = 64;
/// What a tag covers starts with one of these, so that no encrypted text opens in the place of another one.
const data_key_purpose = "castor data key\x00";
const reader_purpose = "castor reader  \x00";
const purpose_len = data_key_purpose.len;

pub const DataKey = [Cose.program_key_len]u8;
/// Of an encrypted data key.
const data_key_len = Xwing.ciphertext_len + Cose.sealed_len(@sizeOf(DataKey));

pub const Reader = struct {
    public_key: PublicKey,
    /// The ciphertext of X-Wing, and then the data key in COSE, encrypted with the shared secret of that ciphertext.
    data_key: [data_key_len]u8,
    /// An empty message of COSE, encrypted with the data key. It covers the other parts of the reader. Without it, a person who
    /// cannot read the file could add a public key, and castor would later encrypt a new data key for that person.
    tag: [Cose.sealed_len(0)]u8,
};

pub const ParseError = error{ NoReader, TooManyReaders, InvalidReader, OutOfMemory };

pub fn create_data_key(crypto: *const Context) DataKey {
    var data_key: DataKey = undefined;
    crypto.random.bytes(&data_key);
    return data_key;
}

/// Gives the data key to the owner of the public key.
pub fn add(crypto: *const Context, data_key: *const DataKey, public_key: PublicKey) error{WrongPublicKey}!Reader {
    var reader: Reader = .{ .public_key = public_key, .data_key = try encrypt_data_key(crypto, data_key, &public_key), .tag = undefined };
    seal(crypto, &reader.tag, data_key, &covered(crypto, reader_purpose, &public_key, &reader.data_key), "");
    return reader;
}

pub fn encrypt_data_key(crypto: *const Context, data_key: *const DataKey, public_key: *const PublicKey) error{WrongPublicKey}![data_key_len]u8 {
    var encrypted: [data_key_len]u8 = undefined;
    var shared_secret: [Xwing.shared_secret_len]u8 = undefined;
    defer std.crypto.secureZero(u8, &shared_secret);
    crypto.xwing.encapsulate(encrypted[0..Xwing.ciphertext_len], &shared_secret, &public_key.bytes) catch return error.WrongPublicKey;
    seal(crypto, encrypted[Xwing.ciphertext_len..], &shared_secret, &covered(crypto, data_key_purpose, public_key, ""), data_key);
    return encrypted;
}

fn seal(crypto: *const Context, out: []u8, key_bytes: *const DataKey, aad: []const u8, secret: []const u8) void {
    var key = crypto.cose.key_from(key_bytes);
    defer key.wipe();
    // Each length is fixed.
    const sealed = crypto.cose.seal(out, &.{ .key = &key, .aad = aad, .secret = secret }) catch unreachable;
    std.debug.assert(sealed.len == out.len);
}

/// The data key, for the owner of one of the private keys. After `error.ReaderChanged`, `place` has the name of the reader.
pub fn open(crypto: *const Context, private_keys: []const PrivateKey, readers: []const Reader, place: *[]const u8) error{ NotReader, ReaderChanged }!DataKey {
    const data_key = for (private_keys) |*private_key| {
        const public_key = keys.public_key(crypto, private_key);
        const reader = find_key(readers, &public_key) orelse continue;
        place.* = reader.public_key.name;
        break try open_data_key(crypto, private_key, reader);
    } else return error.NotReader;
    for (readers) |*reader| {
        place.* = reader.public_key.name;
        var nothing: [0]u8 = undefined;
        try open_sealed(crypto, &nothing, &data_key, &covered(crypto, reader_purpose, &reader.public_key, &reader.data_key), &reader.tag);
    }
    return data_key;
}

fn open_data_key(crypto: *const Context, private_key: *const PrivateKey, reader: *const Reader) error{ReaderChanged}!DataKey {
    var shared_secret: [Xwing.shared_secret_len]u8 = undefined;
    defer std.crypto.secureZero(u8, &shared_secret);
    crypto.xwing.decapsulate(&shared_secret, reader.data_key[0..Xwing.ciphertext_len], &private_key.bytes) catch return error.ReaderChanged;
    var data_key: DataKey = undefined;
    try open_sealed(crypto, &data_key, &shared_secret, &covered(crypto, data_key_purpose, &reader.public_key, ""), reader.data_key[Xwing.ciphertext_len..]);
    // stdx halts the program for a key of zeros, which a person can write for the public key of another one.
    return if (std.mem.allEqual(u8, &data_key, 0)) error.ReaderChanged else data_key;
}

fn open_sealed(crypto: *const Context, out: []u8, key_bytes: *const DataKey, aad: []const u8, sealed: []const u8) error{ReaderChanged}!void {
    var key = crypto.cose.key_from(key_bytes);
    defer key.wipe();
    const opened = crypto.cose.open(out, &.{ .keys = &.{&key}, .aad = aad, .sealed = sealed }) catch return error.ReaderChanged;
    std.debug.assert(opened.len == out.len);
}

pub fn find_key(readers: []const Reader, public_key: *const PublicKey) ?*const Reader {
    for (readers) |*reader| if (std.mem.eql(u8, &reader.public_key.bytes, &public_key.bytes)) return reader;
    return null;
}

pub fn find_name(readers: []const Reader, name: []const u8) ?*const Reader {
    for (readers) |*reader| if (std.mem.eql(u8, reader.public_key.name, name)) return reader;
    return null;
}

pub fn parse(arena: Allocator, members: Members) ParseError![]const Reader {
    if (members.count() == 0) return error.NoReader;
    if (members.count() > readers_max) return error.TooManyReaders;
    const readers = try arena.alloc(Reader, members.count());
    for (members.keys(), members.values(), readers) |name, member, *reader| {
        if (!keys.is_name(name) or member != .object or member.object.count() != 3) return error.InvalidReader;
        reader.public_key.name = name;
        try decode(&reader.public_key.bytes, member.object.get("public_key"));
        try decode(&reader.data_key, member.object.get("data_key"));
        try decode(&reader.tag, member.object.get("tag"));
    }
    return readers;
}

fn decode(out: []u8, member: ?Json) error{InvalidReader}!void {
    const text = member orelse return error.InvalidReader;
    if (text != .string) return error.InvalidReader;
    const len = Base64.Decoder.calcSizeForSlice(text.string) catch return error.InvalidReader;
    if (len != out.len) return error.InvalidReader;
    Base64.Decoder.decode(out, text.string) catch return error.InvalidReader;
}

pub fn to_json(arena: Allocator, readers: []const Reader) Allocator.Error!Members {
    var members: Members = .empty;
    for (readers) |*reader| {
        var member: Members = .empty;
        try member.put(arena, "public_key", try encode(arena, &reader.public_key.bytes));
        try member.put(arena, "data_key", try encode(arena, &reader.data_key));
        try member.put(arena, "tag", try encode(arena, &reader.tag));
        try members.put(arena, reader.public_key.name, .{ .object = member });
    }
    return members;
}

fn encode(arena: Allocator, bytes: []const u8) Allocator.Error!Json {
    const text = try arena.alloc(u8, Base64.Encoder.calcSize(bytes.len));
    return .{ .string = Base64.Encoder.encode(text, bytes) };
}

/// What a tag covers: its purpose, and the SHA-256 of the public key, the encrypted data key and the name of the reader.
/// `data_key` has the same length each time for one purpose, so no two readers give the same bytes.
fn covered(crypto: *const Context, purpose: *const [purpose_len]u8, public_key: *const PublicKey, data_key: []const u8) [purpose_len + Hash.sha256_len]u8 {
    var parts: [Xwing.encapsulation_key_len + data_key_len + keys.name_max]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&parts);
    // The buffer has space for the longest parts.
    for ([_][]const u8{ &public_key.bytes, data_key, public_key.name }) |part| writer.writeAll(part) catch unreachable;
    var aad: [purpose_len + Hash.sha256_len]u8 = undefined;
    aad[0..purpose_len].* = purpose.*;
    // `init` of stdx made the description of the CPU, so it is right.
    crypto.hash.sha256(aad[purpose_len..], writer.buffered()) catch unreachable;
    return aad;
}
