//! Reads the body of a request, as a service does. It shares no code with the writer in `query.zig`.
const std = @import("std");
const limits = @import("limits.zig");

pub const Form = struct {
    body: []const u8,

    /// A byte can become three in a form, such as `%20`.
    pub const Buffer = [limits.text_bytes_max * 3]u8;

    /// Whether each value has at most `text_bytes_max` bytes after it is decoded. Call `get` only when this is true.
    pub fn fits(form: Form) bool {
        var pairs = std.mem.splitScalar(u8, form.body, '&');
        while (pairs.next()) |pair| {
            const value = (std.mem.cut(u8, pair, "=") orelse continue)[1];
            if (value.len > @sizeOf(Buffer) or value.len -| 2 * std.mem.countScalar(u8, value, '%') > limits.text_bytes_max) return false;
        }
        return true;
    }

    /// The value of a parameter, decoded in `buffer`. Null when the body does not have it.
    pub fn get(form: Form, buffer: *Buffer, comptime name: []const u8, numbers: anytype) ?[]const u8 {
        var name_buffer: [128]u8 = undefined;
        const wanted = std.fmt.bufPrint(&name_buffer, name, numbers) catch return null;
        var pairs = std.mem.splitScalar(u8, form.body, '&');
        while (pairs.next()) |pair| {
            const key, const value = std.mem.cut(u8, pair, "=") orelse continue;
            if (std.mem.eql(u8, key, wanted)) return decode(buffer, value);
        }
        return null;
    }

    fn decode(buffer: *Buffer, text: []const u8) []const u8 {
        @memcpy(buffer[0..text.len], text);
        return std.Uri.percentDecodeInPlace(buffer[0..text.len]);
    }
};

test "the size of a decoded value" {
    const longest = "%C3%A9" ** (limits.text_bytes_max / 2);
    try std.testing.expect((Form{ .body = "Action&Name=" ++ longest }).fits());
    try std.testing.expect(!(Form{ .body = "Action&Name=" ++ longest ++ "a" }).fits());
}

test "a value is decoded, and a name is compared whole" {
    const form: Form = .{ .body = "Tag.1.Key=a%26b&Tag.11.Key=c&Empty=" };
    var buffer: Form.Buffer = undefined;
    try std.testing.expectEqualStrings("a&b", form.get(&buffer, "Tag.{d}.Key", .{1}).?);
    try std.testing.expectEqualStrings("c", form.get(&buffer, "Tag.{d}.Key", .{11}).?);
    try std.testing.expectEqualStrings("", form.get(&buffer, "Empty", .{}).?);
    try std.testing.expectEqual(null, form.get(&buffer, "Key", .{}));
}
