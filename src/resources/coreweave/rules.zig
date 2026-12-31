//! The rules for a text that several arguments of CoreWeave share.
const std = @import("std");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const stdx = @import("stdx");

const Rule = dique.Rule;
const json = stdx.encoding.json;
const text_module = dique.text;

/// For a text whose length CoreWeave does not document.
pub const not_empty: Rule = .{ .format = .{ .is_valid = is_not_empty, .description = "a text with one or more characters, and none of them a control character" } };
pub const url: Rule = .{ .format = .{ .is_valid = is_url, .description = "a URL such as https://example.com" } };
pub const base64: Rule = .{ .format = .{ .is_valid = is_base64, .description = "a text in base 64" } };

/// A label of a host name, which CoreWeave takes for the names of its inference resources.
pub const hostname_label: Rule = .{ .format = .{ .is_valid = is_hostname_label, .description = label_description } };
pub const utc_time: Rule = .{ .format = .{ .is_valid = is_utc_time, .description = "a time in UTC such as 2027-01-01T00:00:00Z" } };
pub const json_object: Rule = .{ .format = .{ .is_valid = is_json_object, .description = "the JSON text of an object" } };
/// The amount of a resource in Kubernetes.
pub const quantity: Rule = .{ .format = .{ .is_valid = is_quantity, .description = "a quantity of Kubernetes such as 500m or 8Gi" } };
/// The name of an object of Kubernetes. RFC 1123.
pub const kubernetes_name: Rule = .{ .format = .{ .is_valid = is_kubernetes_name, .description = "a name of Kubernetes: lowercase letters, digits, hyphens and dots, with a letter or a digit at each end of each part" } };

const label_description = std.fmt.comptimePrint("a name with 1 to {d} letters, digits and hyphens, and a letter or a digit at each end", .{limits.domain_label_characters_max});

/// For a text that can have several lines, such as an expression in CEL.
pub fn not_blank(comptime characters_max: usize) Rule {
    const Check = struct {
        fn is_valid(text: []const u8) bool {
            const characters = std.unicode.utf8CountCodepoints(text) catch return false;
            return characters <= characters_max and std.mem.trim(u8, text, &std.ascii.whitespace).len > 0;
        }
    };
    return .{ .format = .{ .is_valid = Check.is_valid, .description = std.fmt.comptimePrint("a text with {d} characters or fewer, and not only white space", .{characters_max}) } };
}

/// The name of a resource of the telemetry relay.
pub fn slug(comptime characters_max: usize) Rule {
    const Check = struct {
        fn is_valid(text: []const u8) bool {
            if (text.len < limits.telemetry_slug_characters_min or text.len > characters_max) return false;
            return text[0] != '-' and text_module.has_only(text, std.ascii.isAlphanumeric, "-");
        }
    };
    return .{ .format = .{ .is_valid = Check.is_valid, .description = std.fmt.comptimePrint("a slug: {d} to {d} letters, digits and hyphens, with a letter or a digit at the start", .{ limits.telemetry_slug_characters_min, characters_max }) } };
}

/// Whether the text has a character, and none of them is a control character.
pub fn is_not_empty(text: []const u8) bool {
    return (text_module.count_characters(text) orelse 0) > 0;
}

fn is_hostname_label(text: []const u8) bool {
    return text.len <= limits.domain_label_characters_max and has_alphanumeric_ends(text) and text_module.has_only(text, std.ascii.isAlphanumeric, "-");
}

/// Whether the text has a letter or a digit at each end.
pub fn has_alphanumeric_ends(text: []const u8) bool {
    return text.len > 0 and std.ascii.isAlphanumeric(text[0]) and std.ascii.isAlphanumeric(text[text.len - 1]);
}

/// Whether the text has only lowercase letters, digits and hyphens, with a letter or a digit at each end.
pub fn is_lowercase_label(text: []const u8) bool {
    return has_alphanumeric_ends(text) and text_module.has_only(text, text_module.is_lower_or_digit, "-");
}

fn is_kubernetes_name(text: []const u8) bool {
    if (text.len > limits.domain_name_characters_max) return false;
    var parts = std.mem.splitScalar(u8, text, '.');
    while (parts.next()) |part| {
        if (!is_lowercase_label(part)) return false;
    }
    return true;
}

/// Whether the text is a number of Kubernetes with no sign, and with an optional suffix such as `m` or `Gi`, or an exponent.
fn is_quantity(text: []const u8) bool {
    const end = std.mem.findNone(u8, text, "0123456789.") orelse text.len;
    const number = text[0..end];
    if (std.mem.countScalar(u8, number, '.') > 1 or std.mem.trim(u8, number, ".").len == 0) return false;
    const suffix = text[end..];
    if (suffix.len > 1 and (suffix[0] == 'e' or suffix[0] == 'E')) return is_exponent(suffix[1..]);
    return suffix.len == 0 or is_quantity_suffix(suffix);
}

/// Whether the text is a whole number, with or without a sign.
fn is_exponent(text: []const u8) bool {
    const digits = if (text[0] == '+' or text[0] == '-') text[1..] else text;
    return digits.len > 0 and text_module.has_only(digits, std.ascii.isDigit, "");
}

fn is_quantity_suffix(text: []const u8) bool {
    for ([_][]const u8{ "n", "u", "m", "k", "M", "G", "T", "P", "E", "Ki", "Mi", "Gi", "Ti", "Pi", "Ei" }) |suffix| {
        if (std.mem.eql(u8, text, suffix)) return true;
    }
    return false;
}

fn is_json_object(text: []const u8) bool {
    return count_json_tokens(text) != null;
}

/// Whether the text is the JSON of an object without a member.
pub fn is_empty_json_object(text: []const u8) bool {
    return count_json_tokens(text) == 2;
}

/// The tokens of a JSON text, with those that start and end each object. Null when the text is not the JSON of an object.
fn count_json_tokens(text: []const u8) ?usize {
    var decoder: json.Decoder = undefined;
    decoder.init(.text, .target());
    // Nobody reads the strings and the numbers.
    var buffer: [256]u8 = undefined;
    var rest = text;
    var count: usize = 0;
    // A step takes a byte or gives a token, and one more step says that the text is complete.
    for (0..2 * text.len + 2) |_| {
        const progress = decoder.decode(rest, &buffer, .last) catch return null;
        rest = rest[progress.consumed..];
        switch (progress.status) {
            .token => {
                if (count == 0 and progress.kind != .begin_object) return null;
                count += 1;
            },
            .needs_space => {},
            .needs_input => return null,
            .done => return count,
        }
    }
    return null;
}

/// Whether the text has a scheme of HTTP and a host. The rest can be anything but a space.
pub fn is_url(text: []const u8) bool {
    const rest = std.mem.cutPrefix(u8, text, "https://") orelse std.mem.cutPrefix(u8, text, "http://") orelse return false;
    return starts_with_host(rest);
}

/// Whether the part of a URL after `://` has a host and no space.
pub fn starts_with_host(rest: []const u8) bool {
    return is_not_empty(rest) and rest[0] != '/' and std.mem.findScalar(u8, rest, ' ') == null;
}

/// Whether the text is base 64 with its padding. RFC 4648, section 4.
fn is_base64(text: []const u8) bool {
    if (text.len == 0 or text.len % 4 != 0) return false;
    const digits = std.mem.trimEnd(u8, text, "=");
    return text.len - digits.len <= 2 and text_module.has_only(digits, std.ascii.isAlphanumeric, "+/");
}

/// Whether the text is a time of the form `2027-01-01T00:00:00Z`.
fn is_utc_time(text: []const u8) bool {
    const form = "0000-00-00T00:00:00Z";
    if (text.len != form.len) return false;
    for (text, form) |byte, wanted| {
        if (if (wanted == '0') !std.ascii.isDigit(byte) else byte != wanted) return false;
    }
    const year = read_digits(text[0..4]);
    const day = read_digits(text[8..10]);
    return day >= 1 and day <= count_days(year, read_digits(text[5..7])) and read_digits(text[11..13]) < 24 and read_digits(text[14..16]) < 60 and read_digits(text[17..19]) < 60;
}

/// The days of a month in the Gregorian calendar, or 0 when no month has the number.
fn count_days(year: u16, month: u16) u16 {
    const is_leap_year = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0);
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (is_leap_year) 29 else 28,
        else => 0,
    };
}

fn read_digits(digits: []const u8) u16 {
    return std.fmt.parseInt(u16, digits, 10) catch unreachable;
}

test "the texts that the rules allow" {
    for ([_][]const u8{ "https://example.com", "http://10.0.0.1:8080/a?b=c" }) |text| try std.testing.expect(is_url(text));
    for ([_][]const u8{ "", "example.com", "https://", "https:///a", "ftp://example.com", "https://a b", "https://a\n" }) |text| try std.testing.expect(!is_url(text));
    for ([_][]const u8{ "YQ==", "YWI=", "YWJj", "+/+/" }) |text| try std.testing.expect(is_base64(text));
    for ([_][]const u8{ "", "YQ", "Y===", "====", "YW J", "YQ==YWJj", "-_-_" }) |text| try std.testing.expect(!is_base64(text));
    for ([_][]const u8{ "", "a\n", "\xff" }) |text| try std.testing.expect(!is_not_empty(text));
}

test "the times in UTC" {
    for ([_][]const u8{ "2027-01-01T00:00:00Z", "2028-02-29T23:59:59Z", "2000-02-29T00:00:00Z" }) |text| try std.testing.expect(is_utc_time(text));
    for ([_][]const u8{ "", "2027-01-01", "2027-02-29T00:00:00Z", "2100-02-29T00:00:00Z", "2027-04-31T00:00:00Z", "2027-13-01T00:00:00Z", "2027-00-01T00:00:00Z", "2027-01-00T00:00:00Z", "2027-01-01T24:00:00Z", "2027-01-01T00:60:00Z", "2027-01-01T00:00:60Z", "2027-01-01 00:00:00Z", "2027-01-01T00:00:0+Z" }) |text| try std.testing.expect(!is_utc_time(text));
}

test "the quantities, the names and the JSON of Kubernetes" {
    for ([_][]const u8{ "0", "1", "0.5", ".5", "5.", "500m", "8Gi", "1e3", "1E-3", "2E" }) |text| try std.testing.expect(is_quantity(text));
    for ([_][]const u8{ "", ".", "1.2.3", "-1", "8GB", "8gi", "Gi", "1 Gi", "1e", "1e+", "1ex" }) |text| try std.testing.expect(!is_quantity(text));
    for ([_][]const u8{ "a", "gvisor", "kata-qemu.v1" }) |text| try std.testing.expect(is_kubernetes_name(text));
    for ([_][]const u8{ "", "A", "-a", "a-", "a..b", "a.", "a_b", "a" ** 254 }) |text| try std.testing.expect(!is_kubernetes_name(text));
    for ([_][]const u8{ "{}", " {\"a\": [1, {\"b\": null}]}\n" }) |text| try std.testing.expect(is_json_object(text));
    for ([_][]const u8{ "", "[]", "{", "{a: 1}", "{} {}", "{\"a\": " ++ "[" ** 9000 ++ "]" ** 9000 ++ "}" }) |text| try std.testing.expect(!is_json_object(text));
    for ([_][]const u8{ "{}", " { } " }) |text| try std.testing.expect(is_empty_json_object(text));
    for ([_][]const u8{ "", "[]", "{\"" ++ "a" ** 600 ++ "\": 1}" }) |text| try std.testing.expect(!is_empty_json_object(text));
}

test "the labels and the slugs" {
    for ([_][]const u8{ "a", "My-model-1", "a" ** 63 }) |text| try std.testing.expect(is_hostname_label(text));
    for ([_][]const u8{ "", "-a", "a-", "a.b", "a_b", "a" ** 64 }) |text| try std.testing.expect(!is_hostname_label(text));
    const is_slug = slug(5).format.is_valid;
    for ([_][]const u8{ "abc", "A-b-", "12345" }) |text| try std.testing.expect(is_slug(text));
    for ([_][]const u8{ "", "ab", "-abc", "a_b", "123456" }) |text| try std.testing.expect(!is_slug(text));
    const is_not_blank = not_blank(3).format.is_valid;
    for ([_][]const u8{ "a", "a\nb", "\u{e9}\u{e9}\u{e9}" }) |text| try std.testing.expect(is_not_blank(text));
    for ([_][]const u8{ "", " \n", "abcd", "\xff" }) |text| try std.testing.expect(!is_not_blank(text));
}
