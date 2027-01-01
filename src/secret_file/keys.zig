//! The two keys of a person or a program that reads files of secrets. The public key encrypts, and everybody can have it. The
//! private key decrypts, and stays with its owner. Both are keys of X-Wing, which combines ML-KEM-768 and X25519.
const std = @import("std");
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const Base64 = std.base64.url_safe_no_pad;
const Context = stdx.crypto.Context;
const Xwing = stdx.crypto.xwing;

/// The characters in the name of an owner.
pub const name_max = 64;

pub const PrivateKey = NamedKey("CASTOR-SECRETS-PRIVATE-KEY-", Xwing.decapsulation_key_len);
pub const PublicKey = NamedKey("CASTOR-SECRETS-PUBLIC-KEY-", Xwing.encapsulation_key_len);

/// A key and the name of its owner. As text, it is one line with a space between the two.
fn NamedKey(comptime text_prefix: []const u8, comptime len: usize) type {
    return struct {
        const Key = @This();

        /// It says what the text is, to a person and to a program that searches a repository for keys.
        pub const prefix = text_prefix;

        bytes: [len]u8,
        name: []const u8,

        pub fn parse(text: []const u8) error{ NotKey, InvalidOwner }!Key {
            if (!std.mem.startsWith(u8, text, prefix)) return error.NotKey;
            const end = std.mem.findAny(u8, text, " \t") orelse text.len;
            const encoded = text[prefix.len..end];
            if (encoded.len != comptime Base64.Encoder.calcSize(len)) return error.NotKey;
            var key: Key = .{ .bytes = undefined, .name = std.mem.trimStart(u8, text[end..], " \t") };
            Base64.Decoder.decode(&key.bytes, encoded) catch return error.NotKey;
            // Everybody can guess a key of zeros.
            if (std.mem.allEqual(u8, &key.bytes, 0)) return error.NotKey;
            return if (is_name(key.name)) key else error.InvalidOwner;
        }

        pub fn to_text(key: *const Key, arena: Allocator) Allocator.Error![]const u8 {
            var encoded: [Base64.Encoder.calcSize(len)]u8 = undefined;
            return std.mem.concat(arena, u8, &.{ prefix, Base64.Encoder.encode(&encoded, &key.bytes), " ", key.name });
        }
    };
}

/// A name can go into a message, a shell command and the name of a file as it is.
pub fn is_name(name: []const u8) bool {
    if (name.len == 0 or name.len > name_max or name[0] == '-') return false;
    for (name) |character| switch (character) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '_', '-', '@' => {},
        else => return false,
    };
    return true;
}

pub fn create(crypto: *const Context, name: []const u8) PrivateKey {
    std.debug.assert(is_name(name));
    var key: PrivateKey = .{ .bytes = undefined, .name = name };
    var public: [Xwing.encapsulation_key_len]u8 = undefined;
    crypto.xwing.generate_key(&key.bytes, &public);
    return key;
}

pub fn public_key(crypto: *const Context, key: *const PrivateKey) PublicKey {
    var public: PublicKey = .{ .bytes = undefined, .name = key.name };
    crypto.xwing.encapsulation_key(&public.bytes, &key.bytes);
    return public;
}

test "the texts that are no key" {
    const key = PrivateKey.prefix ++ "paWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaU";
    const right = try PrivateKey.parse(key ++ " ana@example.com");
    try std.testing.expectEqual(@as([32]u8, @splat(0xA5)), right.bytes);
    try std.testing.expectEqualStrings("ana@example.com", right.name);
    for ([_][]const u8{ "", PrivateKey.prefix, key[0 .. key.len - 1], key ++ "A ana", PrivateKey.prefix ++ "+" ** 43 ++ " ana", PrivateKey.prefix ++ "A" ** 43 ++ " ana" }) |text| {
        try std.testing.expectError(error.NotKey, PrivateKey.parse(text));
    }
    for ([_][]const u8{ "", " ", " ana b", " -ana", " caf\xC3\xA9", " a/b", " " ++ "a" ** 65 }) |end| {
        var buffer: [256]u8 = undefined;
        try std.testing.expectError(error.InvalidOwner, PrivateKey.parse(try std.fmt.bufPrint(&buffer, "{s}{s}", .{ key, end })));
    }
}
