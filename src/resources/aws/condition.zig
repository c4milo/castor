//! The conditions of an IAM statement: a dict from an operator to a dict from a key to its values, as in the JSON of IAM.
//! Every operator and every key must hold. One value is enough for a key, but an operator such as `StringNotEquals` holds
//! only when the request has none of them.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const ipv4_block = @import("../ipv4_block.zig");
const record_value = @import("record_value.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Scope = scope_module.Scope;
const text_module = dique.text;

/// From a key, such as `aws:SourceIp`, to its values.
pub const Keys = alondra.Dict([]const u8, []const []const u8);
/// From an operator, such as `StringEquals`, to its keys.
pub const Conditions = alondra.Dict([]const u8, Keys);
pub const no_conditions: Conditions = .{ .entries = &.{} };

const parameter = "conditions";
/// The colons between the six fields of an ARN. The last field can have more.
const arn_colons_min = 5;

pub const Operator = struct {
    /// How a key with several values in the request compares with those in the statement.
    set: ?Set = null,
    comparison: Comparison,
    /// Whether the condition also holds when the request does not have the key.
    if_exists: bool = false,

    pub const Set = enum { ForAnyValue, ForAllValues };

    pub const Comparison = enum {
        StringEquals,
        StringNotEquals,
        StringEqualsIgnoreCase,
        StringNotEqualsIgnoreCase,
        StringLike,
        StringNotLike,
        NumericEquals,
        NumericNotEquals,
        NumericLessThan,
        NumericLessThanEquals,
        NumericGreaterThan,
        NumericGreaterThanEquals,
        DateEquals,
        DateNotEquals,
        DateLessThan,
        DateLessThanEquals,
        DateGreaterThan,
        DateGreaterThanEquals,
        Bool,
        BinaryEquals,
        IpAddress,
        NotIpAddress,
        ArnEquals,
        ArnLike,
        ArnNotEquals,
        ArnNotLike,
        Null,
    };

    /// Reads a name such as `ForAnyValue:StringLikeIfExists`. `Null` asks whether the request has a key, so it takes no other
    /// word.
    pub fn parse(text: []const u8) ?Operator {
        var operator: Operator = .{ .comparison = undefined };
        var name = text;
        if (std.mem.cutScalar(u8, text, ':')) |parts| {
            operator.set = std.meta.stringToEnum(Set, parts[0]) orelse return null;
            name = parts[1];
        }
        if (std.mem.cutSuffix(u8, name, "IfExists")) |rest| {
            operator.if_exists = true;
            name = rest;
        }
        operator.comparison = std.meta.stringToEnum(Comparison, name) orelse return null;
        const is_plain = operator.set == null and !operator.if_exists;
        return if (operator.comparison == .Null and !is_plain) null else operator;
    }
};

pub fn check(scope: Scope, conditions: Conditions) Error!void {
    for (conditions.entries) |entry| {
        const operator = Operator.parse(entry.key) orelse return scope.refuse(parameter, "\"{s}\" is not an operator such as StringEquals or ForAnyValue:StringLikeIfExists", .{entry.key});
        if (entry.value.entries.len == 0) return scope.refuse(parameter, "{s} needs a key", .{entry.key});
        for (entry.value.entries, 0..) |key, index| {
            try check_key(scope, entry.key, key.key, entry.value.entries[0..index]);
            try check_values(scope, operator.comparison, key);
        }
    }
}

fn check_key(scope: Scope, operator: []const u8, key: []const u8, earlier: []const Keys.Entry) Error!void {
    if (!is_key(key)) return scope.refuse(parameter, "\"{s}\" is not a key such as aws:SourceIp", .{key});
    for (earlier) |other| {
        if (std.ascii.eqlIgnoreCase(other.key, key)) return scope.refuse(parameter, "{s} and {s} are the same key in {s}, because AWS ignores the case of a key", .{ other.key, key, operator });
    }
}

fn check_values(scope: Scope, comparison: Operator.Comparison, key: Keys.Entry) Error!void {
    if (key.value.len == 0) return scope.refuse(parameter, "{s} needs a value", .{key.key});
    const format = format_of(comparison);
    for (key.value) |value| {
        if (!format.is_valid(value)) return scope.refuse(parameter, "\"{s}\", a value of {s}, is not {s}", .{ value, key.key, format.description });
    }
}

/// Whether the text has a prefix, a colon and a name. The name of a tag can have spaces: `aws:ResourceTag/cost center`.
fn is_key(text: []const u8) bool {
    if (text_module.count_characters(text) == null) return false;
    const prefix, const name = std.mem.cutScalar(u8, text, ':') orelse return false;
    return prefix.len > 0 and name.len > 0;
}

fn format_of(comparison: Operator.Comparison) dique.Format {
    return switch (comparison) {
        .StringEquals, .StringNotEquals, .StringEqualsIgnoreCase, .StringNotEqualsIgnoreCase, .StringLike, .StringNotLike => .{ .is_valid = is_text, .description = "a text in UTF-8 without control characters" },
        .NumericEquals, .NumericNotEquals, .NumericLessThan, .NumericLessThanEquals, .NumericGreaterThan, .NumericGreaterThanEquals => .{ .is_valid = is_number, .description = "a number such as 10 or 0.5" },
        .DateEquals, .DateNotEquals, .DateLessThan, .DateLessThanEquals, .DateGreaterThan, .DateGreaterThanEquals => .{ .is_valid = is_date, .description = "a date such as 2026-12-30T00:00:00Z, or the seconds since 1970" },
        .Bool, .Null => .{ .is_valid = is_boolean, .description = "\"true\" or \"false\"" },
        .BinaryEquals => .{ .is_valid = is_base64, .description = "a text in base 64" },
        .IpAddress, .NotIpAddress => .{ .is_valid = is_ip_block, .description = "a block such as 203.0.113.0/24 or 2001:db8::/32" },
        .ArnEquals, .ArnLike, .ArnNotEquals, .ArnNotLike => .{ .is_valid = is_arn_pattern, .description = "a complete ARN such as arn:aws:s3:::files" },
    };
}

fn is_text(text: []const u8) bool {
    return text_module.count_characters(text) != null;
}

fn is_boolean(text: []const u8) bool {
    return std.mem.eql(u8, text, "true") or std.mem.eql(u8, text, "false");
}

fn is_number(text: []const u8) bool {
    const digits = std.mem.cutPrefix(u8, text, "-") orelse text;
    const whole, const fraction = std.mem.cutScalar(u8, digits, '.') orelse return is_digits(digits);
    return is_digits(whole) and is_digits(fraction);
}

fn is_digits(text: []const u8) bool {
    return text.len > 0 and text_module.has_only(text, std.ascii.isDigit, "");
}

/// Whether the text is a date in a form of ISO 8601 that the W3C allows, or a number of seconds. A year alone has the form of
/// a number. A fraction of a second can follow the seconds, and a time needs a zone.
fn is_date(text: []const u8) bool {
    if (is_digits(text)) return true;
    const day, const time_and_zone = std.mem.cutScalar(u8, text, 'T') orelse return has_form(text, "0000-00") or has_form(text, "0000-00-00");
    if (!has_form(day, "0000-00-00")) return false;
    const time = without_zone(time_and_zone) orelse return false;
    const seconds, const fraction = std.mem.cutScalar(u8, time, '.') orelse return has_form(time, "00:00") or has_form(time, "00:00:00");
    return has_form(seconds, "00:00:00") and is_digits(fraction);
}

/// Takes `Z`, or a zone such as `+02:00`, from the end of a time.
fn without_zone(text: []const u8) ?[]const u8 {
    if (std.mem.cutSuffix(u8, text, "Z")) |time| return time;
    const sign = std.mem.findAny(u8, text, "+-") orelse return null;
    return if (has_form(text[sign + 1 ..], "00:00")) text[0..sign] else null;
}

/// Whether the text has the form, in which `0` stands for a digit.
fn has_form(text: []const u8, form: []const u8) bool {
    if (text.len != form.len) return false;
    for (text, form) |byte, wanted| {
        const is_wanted = if (wanted == '0') std.ascii.isDigit(byte) else byte == wanted;
        if (!is_wanted) return false;
    }
    return true;
}

fn is_base64(text: []const u8) bool {
    const digits = std.mem.trimEnd(u8, text, "=");
    return text.len > 0 and text.len % 4 == 0 and text.len - digits.len <= 2 and text_module.has_only(digits, std.ascii.isAlphanumeric, "+/");
}

/// Whether the text is an address, with or without the length of a prefix. AWS takes an address alone for a block of one.
fn is_ip_block(text: []const u8) bool {
    const address, const length = std.mem.cutScalar(u8, text, '/') orelse .{ text, "0" };
    if (ipv4_block.is_address(address)) return text_module.parse_number(length, 32) != null;
    return record_value.is_valid(.AAAA, address) and text_module.parse_number(length, 128) != null;
}

/// Each field of the ARN can have wildcards, also the partition. A variable such as `${aws:PrincipalArn}` can stand for any
/// part, so castor does not check a text with one.
fn is_arn_pattern(text: []const u8) bool {
    if (!is_text(text)) return false;
    if (std.mem.find(u8, text, "${") != null) return true;
    return std.mem.startsWith(u8, text, "arn:") and std.mem.countScalar(u8, text, ':') >= arn_colons_min;
}

test "the names of the operators" {
    try std.testing.expectEqual(Operator{ .comparison = .StringEquals }, Operator.parse("StringEquals"));
    try std.testing.expectEqual(Operator{ .set = .ForAllValues, .comparison = .ArnLike, .if_exists = true }, Operator.parse("ForAllValues:ArnLikeIfExists"));
    for (std.enums.values(Operator.Comparison)) |comparison| try std.testing.expectEqual(comparison, Operator.parse(@tagName(comparison)).?.comparison);
    for ([_][]const u8{ "", "stringequals", "IfExists", "StringEqualsIfExistsIfExists", "ForSomeValue:StringEquals", "ForAnyValue:", ":StringEquals", "NullIfExists", "ForAnyValue:Null" }) |text| try std.testing.expectEqual(null, Operator.parse(text));
}

test "the values of the operators" {
    const Case = struct { Operator.Comparison, []const []const u8, []const []const u8 };
    for ([_]Case{
        .{ .StringLike, &.{ "", "a b*", "\u{e9}" }, &.{ "a\n", "\xc3" } },
        .{ .NumericEquals, &.{ "0", "-10", "0.5" }, &.{ "", "-", "1.", ".5", "1e3", "1.2.3" } },
        .{ .DateLessThan, &.{ "2026", "2026-12", "2026-12-30", "1798588800", "2026-12-30T10:00Z", "2026-12-30T10:00:00.5Z", "2026-12-30T10:00:00+02:00", "2026-12-30T10:00-02:00" }, &.{ "", "2026-1", "2026-12-30T10:00", "2026-12T10:00Z", "2026-12-30TZ", "2026-12-30T10:00.5Z", "2026-12-30T10:00:00.Z", "2026-12-30T10:00+02", "30-12-2026" } },
        .{ .Bool, &.{ "true", "false" }, &.{ "True", "", "1" } },
        .{ .Null, &.{"true"}, &.{"null"} },
        .{ .BinaryEquals, &.{ "QmluYXJ5", "YQ==", "YWI=" }, &.{ "", "YQ=", "Y===", "a b=", "====" } },
        .{ .IpAddress, &.{ "203.0.113.0/24", "203.0.113.5", "2001:db8::/32", "2001:db8::1" }, &.{ "", "203.0.113.0/33", "2001:db8::/129", "203.0.113.0/", "203.0.113", "*" } },
        .{ .ArnLike, &.{ "arn:aws:s3:::files", "arn:*:iam::*:role/*", "arn:aws:iam::${aws:PrincipalAccount}:role/a", "${aws:PrincipalArn}" }, &.{ "", "*", "arn:aws:s3:files", "arn:aws:s3:::a\n" } },
    }) |case| {
        const format = format_of(case[0]);
        for (case[1]) |value| {
            errdefer std.debug.print("{t}: {s}\n", .{ case[0], value });
            try std.testing.expect(format.is_valid(value));
        }
        for (case[2]) |value| {
            errdefer std.debug.print("{t}: {s}\n", .{ case[0], value });
            try std.testing.expect(!format.is_valid(value));
        }
    }
}
