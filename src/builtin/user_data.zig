//! The text that sets up an instance of a cloud. On most Linux images, cloud-init uses it at the first start.
const std = @import("std");

const white_space = &std.ascii.whitespace;

pub const FirstLineMistake = enum { space_before_script, space_after_number_sign };

/// What is wrong with the first line that has text, or null. An unknown first line is no mistake, because an image can
/// have a program other than cloud-init that reads the text.
pub fn first_line_mistake(user_data: []const u8) ?FirstLineMistake {
    // cloud-init also skips white space at the start, and it ignores case.
    const trimmed = std.mem.trimStart(u8, user_data, white_space);
    if (std.mem.startsWith(u8, trimmed, "#!") and trimmed.len < user_data.len) {
        return .space_before_script;
    }
    const line = std.mem.trimEnd(u8, std.mem.sliceTo(trimmed, '\n'), white_space);
    if (!std.mem.startsWith(u8, line, "#")) return null;
    const after_hash = line[1..];
    const word = std.mem.trimStart(u8, after_hash, white_space);
    if (word.len == after_hash.len or !std.ascii.eqlIgnoreCase(word, "cloud-config")) return null;
    return .space_after_number_sign;
}
