//! A key that encrypts and decrypts files of secrets. Each person and each program that reads a file has the same one.
const std = @import("std");
const stdx = @import("stdx");

const Base64 = std.base64.url_safe_no_pad;
const Key = @This();

const len = stdx.crypto.cose.program_key_len;
/// It says what the text is, to a person and to a program that searches a repository for keys.
pub const prefix = "CASTOR-SECRETS-KEY-";
pub const text_len = prefix.len + Base64.Encoder.calcSize(len);

bytes: [len]u8,

pub fn create(crypto: *const stdx.crypto.Context) Key {
    var key: Key = undefined;
    crypto.random.bytes(&key.bytes);
    return key;
}

pub fn parse(text: []const u8) error{NotKey}!Key {
    if (text.len != text_len or !std.mem.startsWith(u8, text, prefix)) return error.NotKey;
    var key: Key = undefined;
    Base64.Decoder.decode(&key.bytes, text[prefix.len..]) catch return error.NotKey;
    // Everybody can guess a key of zeros, and stdx halts the program for it.
    return if (std.mem.allEqual(u8, &key.bytes, 0)) error.NotKey else key;
}

pub fn to_text(key: *const Key) [text_len]u8 {
    var text: [text_len]u8 = undefined;
    text[0..prefix.len].* = prefix.*;
    _ = Base64.Encoder.encode(text[prefix.len..], &key.bytes);
    return text;
}

test "a key is the same after it was text" {
    const key: Key = .{ .bytes = @splat(0xA5) };
    const text = key.to_text();
    try std.testing.expectEqualStrings("CASTOR-SECRETS-KEY-paWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaU", &text);
    try std.testing.expectEqual(key, try parse(&text));
}

test "a text that is no key" {
    const zeros: Key = .{ .bytes = @splat(0) };
    for ([_][]const u8{ "", prefix, "castor", &zeros.to_text(), prefix ++ "+" ** 43, prefix ++ "A" ** 42, prefix ++ "A" ** 44 }) |text| {
        try std.testing.expectError(error.NotKey, parse(text));
    }
}
