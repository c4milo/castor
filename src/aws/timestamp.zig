//! Reads the date and the time in an answer, such as when credentials expire.
const std = @import("std");

pub const Error = error{InvalidTimestamp};

const seconds_per_day = 24 * 60 * 60;

/// The seconds since 1970-01-01T00:00:00Z of a text such as `2026-12-31T20:00:00Z` (RFC 3339). It takes an offset such as
/// `+00:00` too, which the AWS CLI writes, and drops the parts of a second.
pub fn parse(text: []const u8) Error!i64 {
    if (text.len < "2026-12-31T20:00:00Z".len) return error.InvalidTimestamp;
    for ([_]usize{ 4, 7, 10, 13, 16 }, "--T::") |index, separator| {
        if (text[index] != separator) return error.InvalidTimestamp;
    }
    const year = try number(text[0..4], 1970, 9999);
    const month = try number(text[5..7], 1, 12);
    const day = try number(text[8..10], 1, 31);
    const hour = try number(text[11..13], 0, 23);
    const minute = try number(text[14..16], 0, 59);
    // A minute can have a leap second.
    const second = try number(text[17..19], 0, 60);
    const time = (hour * 60 + minute) * 60 + second;
    return days_since_1970(year, month, day) * seconds_per_day + time - try offset_seconds(without_fraction(text[19..]));
}

fn number(digits: []const u8, min: i64, max: i64) Error!i64 {
    var value: i64 = 0;
    for (digits) |digit| {
        if (!std.ascii.isDigit(digit)) return error.InvalidTimestamp;
        value = value * 10 + (digit - '0');
    }
    return if (value < min or value > max) error.InvalidTimestamp else value;
}

fn without_fraction(text: []const u8) []const u8 {
    if (text[0] != '.') return text;
    return std.mem.trimStart(u8, text[1..], "0123456789");
}

/// The seconds between the local time of the text and UTC.
fn offset_seconds(text: []const u8) Error!i64 {
    if (std.mem.eql(u8, text, "Z")) return 0;
    if (text.len != "+00:00".len or text[3] != ':') return error.InvalidTimestamp;
    const seconds = (try number(text[1..3], 0, 23) * 60 + try number(text[4..6], 0, 59)) * 60;
    return switch (text[0]) {
        '+' => seconds,
        '-' => -seconds,
        else => error.InvalidTimestamp,
    };
}

/// Counts a year from March, so that the leap day is the last day of a year.
fn days_since_1970(year: i64, month: i64, day: i64) i64 {
    const years = if (month > 2) year else year - 1;
    const months_since_march = @mod(month + 9, 12);
    const day_of_year = @divFloor(153 * months_since_march + 2, 5) + day - 1;
    const leap_days = @divFloor(years, 4) - @divFloor(years, 100) + @divFloor(years, 400);
    const days_before_1970 = 719_468;
    return years * 365 + leap_days + day_of_year - days_before_1970;
}

test "a time in UTC and with an offset" {
    // From `date -u -j -f %Y-%m-%dT%H:%M:%SZ <time> +%s`.
    for ([_]struct { i64, []const u8 }{
        .{ 0, "1970-01-01T00:00:00Z" },
        .{ 951_782_400, "2000-02-29T00:00:00Z" },
        .{ 951_868_800, "2000-03-01T00:00:00Z" },
        .{ 1_798_747_200, "2026-12-31T20:00:00Z" },
        .{ 1_798_747_200, "2026-12-31T20:00:00+00:00" },
        .{ 1_798_747_200, "2026-12-31T21:30:00.123456+01:30" },
        .{ 1_798_747_200, "2026-12-31T15:00:00-05:00" },
        .{ 4_107_542_400, "2100-03-01T00:00:00Z" },
    }) |case| try std.testing.expectEqual(case[0], try parse(case[1]));
}

test "a text that is not a time" {
    for ([_][]const u8{
        "",                           "2026-12-31",           "2026-12-31 20:00:00Z",    "2026-13-31T20:00:00Z",      "2026-12-31T24:00:00Z",
        "2026-12-31T20:00:00",        "2026-12-31T20:00:00+", "2026-12-31T20:00:00.123", "2026-12-31T20:00:00*00:00", "+026-12-31T20:00:00Z",
        "2026-12-31T20:00:00+00:000", "2026-12-31T20:00:0-Z",
    }) |text| try std.testing.expectError(error.InvalidTimestamp, parse(text));
}
