//! Reads the time of a server in the header `date` of its answer.
const std = @import("std");
const aws = @import("aws");

const months = "JanFebMarAprMayJunJulAugSepOctNovDec";

/// The seconds since 1970 of a text such as `Fri, 01 Jan 2027 20:00:00 GMT` (RFC 9110, section 5.6.7), or null for another form.
pub fn parse(text: []const u8) ?i64 {
    const form = "Fri, 01 Jan 2027 20:00:00 GMT";
    if (text.len != form.len or !std.mem.endsWith(u8, text, " GMT")) return null;
    const month = std.mem.find(u8, months, text[8..11]) orelse return null;
    if (month % 3 != 0) return null;
    var buffer: ["2027-01-01T20:00:00Z".len]u8 = undefined;
    const time = std.fmt.bufPrint(&buffer, "{s}-{d:0>2}-{s}T{s}Z", .{ text[12..16], month / 3 + 1, text[5..7], text[17..25] }) catch unreachable;
    return aws.timestamp.parse(time) catch null;
}

test "the date of an answer" {
    try std.testing.expectEqual(1_798_833_600, parse("Fri, 01 Jan 2027 20:00:00 GMT"));
    try std.testing.expectEqual(784_111_777, parse("Sun, 06 Nov 1994 08:49:37 GMT"));
    for ([_][]const u8{ "", "Fri, 01 Jan 2027 20:00:00 UTC", "Fri, 01 anF 2027 20:00:00 GMT", "Fri, 0x Jan 2027 20:00:00 GMT", "2027-01-01T20:00:00Z" }) |text| {
        try std.testing.expectEqual(null, parse(text));
    }
}
