//! Finds a setting of a profile in a file of the AWS tools (AWS SDKs and Tools Reference Guide, "Shared config and
//! credentials files").
const std = @import("std");

/// The two files name the section of a profile in two ways.
pub const File = enum {
    /// `~/.aws/credentials`: the section of the profile `web` is `[web]`.
    credentials,
    /// `~/.aws/config`: the section of the profile `web` is `[profile web]`. That of the profile `default` is `[default]` too.
    config,

    fn has_section(file: File, line: []const u8, profile: []const u8) bool {
        if (!std.mem.endsWith(u8, line, "]")) return false;
        const section = line[1 .. line.len - 1];
        if (file == .credentials) return std.mem.eql(u8, section, profile);
        const name = std.mem.cutPrefix(u8, section, "profile ") orelse return std.mem.eql(u8, section, "default") and std.mem.eql(u8, profile, "default");
        return std.mem.eql(u8, std.mem.trim(u8, name, &std.ascii.whitespace), profile);
    }
};

/// The value of the setting `name`, as a slice of `text`, or null when the profile does not have it. The last line with the
/// setting counts. A line that is a comment, or a setting inside another one, has another name.
pub fn find_setting(text: []const u8, file: File, profile: []const u8, name: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    var is_in_profile = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, &std.ascii.whitespace);
        if (std.mem.startsWith(u8, trimmed, "[")) {
            is_in_profile = file.has_section(trimmed, profile);
        } else if (is_in_profile) found = value_of(trimmed, name) orelse found;
    }
    return found;
}

/// Whether the file has a section for the profile.
pub fn has_profile(text: []const u8, file: File, profile: []const u8) bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, &std.ascii.whitespace);
        if (std.mem.startsWith(u8, trimmed, "[") and file.has_section(trimmed, profile)) return true;
    }
    return false;
}

fn value_of(line: []const u8, name: []const u8) ?[]const u8 {
    const key, const value = std.mem.cutScalar(u8, line, '=') orelse return null;
    if (!std.mem.eql(u8, std.mem.trimEnd(u8, key, &std.ascii.whitespace), name)) return null;
    return std.mem.trimStart(u8, value, &std.ascii.whitespace);
}

const testing = std.testing;

test "a setting of a profile in the config file" {
    const text =
        \\[default]
        \\credential_process = first
        \\[profile web]
        \\region = us-east-1
        \\# credential_process = old
        \\credential_process = /opt/tool --name "a b" --x=y
        \\[web]
        \\credential_process = wrong
        \\[profile  spaces ]
        \\credential_process = spaces
    ;
    try testing.expectEqualStrings("first", find_setting(text, .config, "default", "credential_process").?);
    try testing.expectEqualStrings("/opt/tool --name \"a b\" --x=y", find_setting(text, .config, "web", "credential_process").?);
    try testing.expectEqualStrings("spaces", find_setting(text, .config, "spaces", "credential_process").?);
    try testing.expectEqualStrings("wrong", find_setting(text, .credentials, "web", "credential_process").?);
    try testing.expectEqual(null, find_setting(text, .config, "web", "role_arn"));
    try testing.expectEqual(null, find_setting(text, .config, "absent", "region"));
    try testing.expect(has_profile(text, .config, "web"));
    try testing.expect(!has_profile(text, .config, "absent"));
    for ([_][]const u8{ "", "[", "[]", "[profile", "[profile ]" }) |broken| try testing.expect(!has_profile(broken, .config, "web"));
}

test "the last line with a setting counts" {
    try testing.expectEqualStrings("b", find_setting("[a]\nx = a\n[b]\nx = c\n[a]\nx=b\ny = d\n", .credentials, "a", "x").?);
}
