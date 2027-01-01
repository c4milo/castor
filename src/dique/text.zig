//! What the checks ask of a text.
const std = @import("std");

/// Whether each byte is one that `is_wanted` takes, or one of `others`.
pub fn has_only(text: []const u8, comptime is_wanted: fn (u8) bool, others: []const u8) bool {
    for (text) |byte| {
        if (!is_wanted(byte) and std.mem.findScalar(u8, others, byte) == null) return false;
    }
    return true;
}

/// Whether the byte is a letter, a digit or a space. Takes each byte outside ASCII for a part of a letter.
pub fn is_letter_digit_or_space(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == ' ' or !std.ascii.isAscii(byte);
}

pub fn is_lower_or_digit(byte: u8) bool {
    return std.ascii.isLower(byte) or std.ascii.isDigit(byte);
}

/// Reads a decimal number with no sign and no zero in front. Some programs read `010` as eight.
pub fn parse_number(text: []const u8, comptime max: u32) ?u32 {
    if (text.len == 0 or text.len > std.fmt.count("{d}", .{max})) return null;
    if (text.len > 1 and text[0] == '0') return null;
    var number: u64 = 0;
    for (text) |byte| {
        if (!std.ascii.isDigit(byte)) return null;
        number = number * 10 + (byte - '0');
    }
    return if (number <= max) @intCast(number) else null;
}

/// Whether a terminal could obey the character: those below U+0020, and those from U+007F to U+009F.
pub fn is_control(character: u21) bool {
    return character < 0x20 or (character >= 0x7f and character < 0xa0);
}

/// The characters of a text, or null when it is not UTF-8 or has a control character.
pub fn count_characters(text: []const u8) ?usize {
    const view = std.unicode.Utf8View.init(text) catch return null;
    var characters = view.iterator();
    var count: usize = 0;
    while (characters.nextCodepoint()) |character| : (count += 1) {
        if (is_control(character)) return null;
    }
    return count;
}

test "a number is not larger than the limit" {
    const largest = std.math.maxInt(u32);
    try std.testing.expectEqual(100_000, parse_number("100000", 200_000));
    try std.testing.expectEqual(largest, parse_number("4294967295", largest));
    for ([_][]const u8{ "", "010", "1a", "4294967296", "9999999999", "10000000000" }) |text| {
        try std.testing.expectEqual(null, parse_number(text, largest));
    }
}
