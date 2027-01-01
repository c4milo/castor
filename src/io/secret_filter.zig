//! Finds a credential in a text of a service, also when the service wrote it in another form.
const std = @import("std");

/// A part of a secret with this length counts as the secret. A shorter one tells too little, and a common word can have it.
pub const part_characters = 16;

/// Whether the text has a part of one of the secrets. An error of a service can repeat the request, where the characters
/// `/`, `+` and `=` of a token are `%2F`, `%2B` and `%3D`. The text can also have a line break inside the token, or only its start.
pub fn has_secret(text: []const u8, secrets: []const []const u8) bool {
    for (secrets) |secret| {
        if (secret.len == 0) continue;
        if (std.mem.find(u8, text, secret) != null or has_part(text, secret)) return true;
    }
    return false;
}

fn has_part(text: []const u8, secret: []const u8) bool {
    var window: [part_characters]u8 = undefined;
    const size = @min(secret.len, part_characters);
    var len: usize = 0;
    var characters: Characters = .{ .rest = text };
    while (characters.next()) |character| {
        if (len == size) {
            @memmove(window[0 .. size - 1], window[1..size]);
            len -= 1;
        }
        window[len] = character;
        len += 1;
        if (len == size and std.mem.find(u8, secret, window[0..size]) != null) return true;
    }
    return false;
}

/// The characters of a text without what an encoding adds: `%2F` is `/`, and `%252F` too. It leaves out white space, and the
/// backslash that JSON can write before a slash.
const Characters = struct {
    rest: []const u8,

    fn next(characters: *Characters) ?u8 {
        while (characters.rest.len > 0) {
            const character = characters.take();
            if (character != '\\' and !std.ascii.isWhitespace(character)) return character;
        }
        return null;
    }

    fn take(characters: *Characters) u8 {
        const first = characters.rest[0];
        characters.rest = characters.rest[1..];
        if (first != '%') return first;
        // The percent sign of another escape can be an escape too.
        while (std.mem.startsWith(u8, characters.rest, "25")) characters.rest = characters.rest[2..];
        if (characters.rest.len < 2) return first;
        const byte = std.fmt.parseInt(u8, characters.rest[0..2], 16) catch return first;
        characters.rest = characters.rest[2..];
        return byte;
    }
};

test "a secret counts in each form that a service can write" {
    const token = "IQoJexample/EN+abcdefgh==";
    for ([_][]const u8{
        "bad IQoJexample/EN+abcdefgh==",
        "bad IQoJexample%2FEN%2Babcdefgh%3D%3D",
        "bad IQoJexample%2fEN%2babcdefgh%3d%3d",
        "bad IQoJexample%252FEN%252Babcdefgh",
        "bad IQoJexample/EN+ab",
        "bad ple/EN+abcdefgh== of the request",
        "bad IQoJexample/\n    EN+abcdefgh==",
        "bad IQoJexample\\/EN+abcdefgh==",
    }) |text| try std.testing.expect(has_secret(text, &.{ "other-secret", token }));
    for ([_][]const u8{ "", "%", "%2", "%zz", "the clock is wrong", "bad IQoJexample", "100% of the requests" }) |text| {
        try std.testing.expect(!has_secret(text, &.{ "", token }));
    }
}

test "a short secret counts only as a whole" {
    try std.testing.expect(has_secret("key a%2Fb.", &.{"a/b"}));
    try std.testing.expect(!has_secret("key a/c", &.{"a/b"}));
}
