//! The forms of texts that the schema of cloud-init asks for.
const std = @import("std");
const calendar = @import("../../calendar.zig");
const dique = @import("dique");
const Form = @import("constraint.zig").Form;

const has_only = dique.text.has_only;

/// The longest name in DNS, as text.
const hostname_characters_max = 253;

pub fn has_form(text: []const u8, form: Form) bool {
    return switch (form) {
        .uri => is_url(text),
        .hostname => text.len > 0 and text.len <= hostname_characters_max and has_only(text, std.ascii.isAlphanumeric, "-._:"),
        .date => is_date(text),
        .size => is_size(text),
        .tags => is_tag_list(text),
        .word => text.len > 0 and has_only(text, std.ascii.isAlphanumeric, "_"),
        .repository_id => text.len > 0 and has_only(text, is_repository_byte, ""),
        .not_empty => text.len > 0,
    };
}

/// For the message `"x" is not ...`.
pub fn description_of(form: Form) []const u8 {
    return switch (form) {
        .uri => "a URL such as https://example.com/a",
        .hostname => "a host name or an IP address",
        .date => "a date such as 2027-01-31",
        .size => "a size such as 512M or 2G",
        .tags => "a list of tags such as web,east. A tag has letters, digits, hyphens and underscores",
        .word => "a name of letters, digits and underscores",
        .repository_id => "an ID of letters, digits and characters such as - and _",
        .not_empty => "a name",
    };
}

/// A scheme, `://` and more. cloud-init and the package managers put values into a URL, as for `$releasever`, so this does
/// not check the rest.
fn is_url(text: []const u8) bool {
    const end = std.mem.find(u8, text, "://") orelse return false;
    const scheme = text[0..end];
    if (scheme.len == 0 or !std.ascii.isAlphabetic(scheme[0]) or !has_only(scheme, std.ascii.isAlphanumeric, "+-.")) return false;
    for (text) |byte| {
        if (byte <= ' ' or byte == 0x7f) return false;
    }
    return text.len > end + "://".len;
}

fn is_date(text: []const u8) bool {
    if (text.len != "2027-01-31".len or text[4] != '-' or text[7] != '-') return false;
    for ([_][]const u8{ text[0..4], text[5..7], text[8..10] }) |digits| {
        if (!has_only(digits, std.ascii.isDigit, "")) return false;
    }
    const year = std.fmt.parseInt(u16, text[0..4], 10) catch unreachable;
    const month = std.fmt.parseInt(u8, text[5..7], 10) catch unreachable;
    const day = std.fmt.parseInt(u8, text[8..10], 10) catch unreachable;
    if (year == 0 or day == 0) return false;
    return day <= calendar.count_days(year, month);
}

/// Digits with one point at most, and then a unit.
fn is_size(text: []const u8) bool {
    if (text.len < 2 or std.mem.findScalar(u8, "BKMGT", text[text.len - 1]) == null) return false;
    const number = text[0 .. text.len - 1];
    if (!std.ascii.isDigit(number[number.len - 1])) return false;
    return has_only(number, std.ascii.isDigit, ".") and std.mem.countScalar(u8, number, '.') <= 1;
}

fn is_tag_list(text: []const u8) bool {
    var tags = std.mem.splitScalar(u8, text, ',');
    while (tags.next()) |tag| {
        if (tag.len == 0 or !has_only(tag, std.ascii.isAlphanumeric, "-_")) return false;
    }
    return true;
}

/// The schema allows each character from the space to the underscore, and the small letters.
fn is_repository_byte(byte: u8) bool {
    return (byte >= ' ' and byte <= '_') or std.ascii.isLower(byte);
}

const Case = struct { Form, []const u8 };

test "a text has the form" {
    for ([_]Case{
        .{ .uri, "https://example.com/$releasever/" }, .{ .uri, "file:///srv/repo" },
        .{ .hostname, "0.pool.ntp.org" },              .{ .hostname, "2001:db8::1" },
        .{ .date, "2028-02-29" },                      .{ .date, "2000-02-29" },
        .{ .size, "2G" },                              .{ .size, "1.5G" },
        .{ .size, ".5G" },                             .{ .tags, "web,east-1" },
        .{ .word, "gpgcheck" },                        .{ .repository_id, "epel testing/[8]" },
        .{ .not_empty, " " },
    }) |case| try std.testing.expect(has_form(case[1], case[0]));
}

test "a text does not have the form" {
    for ([_]Case{
        .{ .uri, "example.com" },   .{ .uri, "://example.com" }, .{ .uri, "https://" },
        .{ .uri, "1a://b" },        .{ .uri, "https://a b" },    .{ .hostname, "" },
        .{ .hostname, "a/b" },      .{ .hostname, "a" ** 254 },  .{ .date, "2027-02-29" },
        .{ .date, "1900-02-29" },   .{ .date, "2027-04-31" },    .{ .date, "2027-13-01" },
        .{ .date, "2027-00-01" },   .{ .date, "2027-01-00" },    .{ .date, "0000-01-01" },
        .{ .date, "2027/01/01" },   .{ .date, "2027-1-1" },      .{ .date, "+027-01-01" },
        .{ .size, "G" },            .{ .size, "2" },             .{ .size, "1.2.3G" },
        .{ .size, "2.G" },          .{ .size, "2g" },            .{ .tags, "web,,east" },
        .{ .tags, "" },             .{ .word, "gpg-check" },     .{ .word, "" },
        .{ .repository_id, "a|b" }, .{ .repository_id, "" },     .{ .not_empty, "" },
    }) |case| try std.testing.expect(!has_form(case[1], case[0]));
}
