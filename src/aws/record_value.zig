//! The values of a DNS record, in the notation of a zone file (RFC 1035, section 5).
const std = @import("std");
const dique = @import("dique");
const ipv4_block = @import("ipv4_block.zig");
const limits = @import("../limits.zig");

const ipv6_groups = 8;
const text_module = dique.text;

pub const RecordType = enum { A, AAAA, CAA, CNAME, MX, NS, SRV, TXT };

pub fn is_valid(record_type: RecordType, value: []const u8) bool {
    return switch (record_type) {
        .A => ipv4_block.is_address(value),
        .AAAA => parse_ipv6_address(value) != null,
        .CAA => is_caa(value),
        .MX => has_numbers_and_host(value, 1),
        .SRV => has_numbers_and_host(value, 3),
        .CNAME, .NS => is_host_name(value),
        .TXT => is_quoted_text(value),
    };
}

/// A right value, for a message.
pub fn example(record_type: RecordType) []const u8 {
    return switch (record_type) {
        .A => "192.0.2.1",
        .AAAA => "2001:db8::1",
        .CAA => "0 issue \"letsencrypt.org\"",
        .CNAME => "www.example.com",
        .MX => "10 mail.example.com",
        .NS => "ns1.example.com",
        .SRV => "10 5 5060 sip.example.com",
        .TXT => "\"v=spf1 -all\"",
    };
}

/// Whether the value is numbers of 16 bits and then a host. The host `.` says that there is none: RFC 7505 for MX, and
/// RFC 2782 for SRV.
fn has_numbers_and_host(value: []const u8, numbers: usize) bool {
    var parts = std.mem.tokenizeScalar(u8, value, ' ');
    for (0..numbers) |_| _ = text_module.parse_number(parts.next() orelse return false, limits.record_number_max) orelse return false;
    const host = parts.next() orelse return false;
    return parts.next() == null and (std.mem.eql(u8, host, ".") or is_host_name(host));
}

/// Whether the value is a number, a word and a text in quotes. RFC 8659, section 4.1.1.
fn is_caa(value: []const u8) bool {
    var parts = std.mem.tokenizeScalar(u8, value, ' ');
    _ = text_module.parse_number(parts.next() orelse return false, limits.record_flags_max) orelse return false;
    if (!text_module.has_only(parts.next() orelse return false, std.ascii.isAlphanumeric, "")) return false;
    const text = parts.rest();
    return std.mem.startsWith(u8, text, "\"") and find_closing_quote(text) == text.len - 1;
}

/// Whether the text is a domain name, with or without the dot of the root at its end.
fn is_host_name(text: []const u8) bool {
    return is_domain_name(std.mem.cutSuffix(u8, text, ".") orelse text);
}

pub fn is_domain_name(name: []const u8) bool {
    if (name.len > limits.domain_name_characters_max) return false;
    var labels = std.mem.splitScalar(u8, name, '.');
    while (labels.next()) |label| {
        if (label.len == 0 or label.len > limits.domain_label_characters_max) return false;
        if (label[0] == '-' or label[label.len - 1] == '-') return false;
        if (!text_module.has_only(label, std.ascii.isAlphanumeric, "-_")) return false;
    }
    return true;
}

/// The eight groups of an address such as `2001:db8::1` (RFC 4291, section 2.2), without an IPv4 address in it. Null when
/// the text is no such address.
fn parse_ipv6_address(text: []const u8) ?[ipv6_groups]u16 {
    var address: [ipv6_groups]u16 = @splat(0);
    const gap = std.mem.find(u8, text, "::") orelse {
        const count = read_groups(text, &address) orelse return null;
        return if (count == ipv6_groups) address else null;
    };
    const before = read_groups(text[0..gap], &address) orelse return null;
    var last: [ipv6_groups]u16 = undefined;
    const after = read_groups(text[gap + 2 ..], &last) orelse return null;
    if (before + after >= ipv6_groups) return null;
    @memcpy(address[ipv6_groups - after ..], last[0..after]);
    return address;
}

/// Reads groups of one to four hexadecimal digits, and returns their count. Null when one of them is something else, or when
/// there are too many.
fn read_groups(text: []const u8, groups: *[ipv6_groups]u16) ?usize {
    if (text.len == 0) return 0;
    var parts = std.mem.splitScalar(u8, text, ':');
    var count: usize = 0;
    while (parts.next()) |part| : (count += 1) {
        if (count == ipv6_groups or part.len == 0 or part.len > 4) return null;
        if (!text_module.has_only(part, std.ascii.isHex, "")) return null;
        groups[count] = std.fmt.parseInt(u16, part, 16) catch return null;
    }
    return count;
}

/// Whether two values are the same for AWS. Both must be valid. One IPv6 address can have several notations.
pub fn is_equivalent(record_type: RecordType, a: []const u8, b: []const u8) bool {
    if (record_type != .AAAA) return std.mem.eql(u8, a, b);
    return std.mem.eql(u16, &parse_ipv6_address(a).?, &parse_ipv6_address(b).?);
}

/// Whether the value is one or more texts in quotes, with or without spaces between them. `\` escapes the character after it. Route
/// 53 takes a character outside ASCII only as three octal digits after `\`.
fn is_quoted_text(value: []const u8) bool {
    var rest = value;
    while (rest.len > 0) {
        if (rest[0] != '"') return false;
        const end = find_closing_quote(rest) orelse return false;
        rest = std.mem.trimStart(u8, rest[end + 1 ..], " ");
    }
    return value.len > 0;
}

fn find_closing_quote(text: []const u8) ?usize {
    var index: usize = 1;
    var characters: usize = 0;
    while (index < text.len) : (index += 1) {
        if (!std.ascii.isPrint(text[index])) return null;
        if (text[index] == '"') return if (characters <= limits.record_string_characters_max) index else null;
        if (text[index] == '\\') index += if (starts_with_octal(text[index + 1 ..])) 3 else 1;
        characters += 1;
    }
    return null;
}

fn starts_with_octal(text: []const u8) bool {
    return text.len >= 3 and std.mem.findNone(u8, text[0..3], "01234567") == null;
}

test "the example of each type is right" {
    for (std.enums.values(RecordType)) |record_type| try std.testing.expect(is_valid(record_type, example(record_type)));
}

test "the values of a record" {
    const Case = struct { RecordType, []const u8, bool };
    for ([_]Case{
        .{ .A, "192.0.2", false },
        .{ .AAAA, "192.0.2.1", false },
        .{ .AAAA, "::", true },
        .{ .AAAA, "1:2:3:4:5:6:7:8", true },
        .{ .AAAA, "1:2:3:4:5:6:7", false },
        .{ .AAAA, "1:2:3:4:5:6:7::8", false },
        .{ .AAAA, "1::2::3", false },
        .{ .AAAA, "12345::", false },
        .{ .AAAA, "g::", false },
        .{ .CNAME, "a b", false },
        .{ .MX, "mail.example.com", false },
        .{ .CNAME, "a..b", false },
        .{ .CNAME, "https://example.com/", false },
        .{ .CNAME, "WWW.example.com.", true },
        .{ .NS, ".", false },
        .{ .MX, "10", false },
        .{ .MX, "+10 mail.example.com", false },
        .{ .MX, "65535 mail.example.com", true },
        .{ .MX, "65536 mail.example.com", false },
        .{ .MX, "10 mail.example.com mail.example.com", false },
        .{ .MX, "0 .", true },
        .{ .SRV, "10 5 sip.example.com", false },
        .{ .CAA, "0 issue", false },
        .{ .CAA, "0 issue letsencrypt.org", false },
        .{ .CAA, "0 is-sue \"letsencrypt.org\"", false },
        .{ .CAA, "255 issue \";\"", true },
        .{ .CAA, "256 issue \";\"", false },
        .{ .TXT, "v=spf1 -all", false },
        .{ .TXT, "\"a", false },
        .{ .TXT, "\"a\" \"b\"", true },
        .{ .TXT, "\"a\" b", false },
        .{ .TXT, "\"a\\\"b\"", true },
        .{ .TXT, "\"a\\\"", false },
        .{ .CAA, "0 issue \"a\" \"b\"", false },
        .{ .CAA, "0 issue \"a\" ", false },
        .{ .TXT, "\"é\"", false },
        .{ .TXT, "\"" ++ "\\303" ** 255 ++ "\"", true },
        .{ .TXT, "\"" ++ "\\303" ** 256 ++ "\"", false },
        .{ .TXT, "\"" ++ "a" ** 255 ++ "\"", true },
        .{ .TXT, "\"" ++ "a" ** 256 ++ "\"", false },
    }) |case| {
        errdefer std.debug.print("{t}: {s}\n", .{ case[0], case[1] });
        try std.testing.expectEqual(case[2], is_valid(case[0], case[1]));
    }
}

test "domain names" {
    for ([_][]const u8{ "example.com", "Example.com", "a.b-c.example.com", "_acme-challenge.example.com", "a" ** 63 ++ ".com" }) |name| try std.testing.expect(is_domain_name(name));
    for ([_][]const u8{ "", ".", "example.com.", "a..com", "-a.com", "a-.com", "a b.com", "*.com", "a" ** 64 ++ ".com" }) |name| try std.testing.expect(!is_domain_name(name));
}

test "one IPv6 address in several notations" {
    for ([_][]const u8{ "2001:DB8::1", "2001:0db8:0:0:0:0:0:1", "2001:db8:0::0:1" }) |text| try std.testing.expect(is_equivalent(.AAAA, "2001:db8::1", text));
    for ([_][]const u8{ "2001:db8::", "2001:db8:1::", "::1" }) |text| try std.testing.expect(!is_equivalent(.AAAA, "2001:db8::1", text));
}
