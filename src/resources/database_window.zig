//! The times when RDS makes a backup, each day, and when it does maintenance, each week. Both are in UTC.
const std = @import("std");

const minutes_per_day = 24 * 60;
const days = [_][]const u8{ "mon", "tue", "wed", "thu", "fri", "sat", "sun" };

/// The shortest window that RDS takes.
pub const minutes_min = 30;

/// A window that starts at a time of the day. A window of maintenance can start on one day and end on another.
pub const Window = struct {
    /// From midnight.
    start: u32,
    minutes: u32,

    /// Reads a backup window, such as `03:00-04:00`. It can go past midnight.
    pub fn parse_daily(text: []const u8) ?Window {
        const first, const last = std.mem.cutScalar(u8, text, '-') orelse return null;
        return between(parse_time(first) orelse return null, parse_time(last) orelse return null, minutes_per_day);
    }

    /// Reads a maintenance window, such as `sun:05:00-sun:06:00`. It can go past the end of the week.
    pub fn parse_weekly(text: []const u8) ?Window {
        const first, const last = std.mem.cutScalar(u8, text, '-') orelse return null;
        return between(parse_day_and_time(first) orelse return null, parse_day_and_time(last) orelse return null, days.len * minutes_per_day);
    }

    fn between(first: u32, last: u32, period: u32) Window {
        return .{ .start = first % minutes_per_day, .minutes = (last + period - first) % period };
    }

    /// Whether a window of each day has a minute that the other window has too, on any day.
    pub fn overlaps(daily: Window, other: Window) bool {
        return minutes_after(daily.start, other.start) < daily.minutes or minutes_after(other.start, daily.start) < other.minutes;
    }

    /// The minutes from one time of the day to the next occurrence of another.
    fn minutes_after(first: u32, second: u32) u32 {
        return (second + minutes_per_day - first) % minutes_per_day;
    }
};

fn parse_day_and_time(text: []const u8) ?u32 {
    const day, const time = std.mem.cutScalar(u8, text, ':') orelse return null;
    const minute = parse_time(time) orelse return null;
    for (days, 0..) |name, index| {
        if (std.ascii.eqlIgnoreCase(day, name)) return @as(u32, @intCast(index)) * minutes_per_day + minute;
    }
    return null;
}

/// The minutes from midnight to a time such as `03:00`.
fn parse_time(text: []const u8) ?u32 {
    if (text.len != 5 or text[2] != ':') return null;
    for ([_]usize{ 0, 1, 3, 4 }) |index| {
        if (!std.ascii.isDigit(text[index])) return null;
    }
    const hour = @as(u32, text[0] - '0') * 10 + (text[1] - '0');
    const minute = @as(u32, text[3] - '0') * 10 + (text[4] - '0');
    return if (hour < 24 and minute < 60) hour * 60 + minute else null;
}

test "the form of a window" {
    try std.testing.expectEqual(Window{ .start = 180, .minutes = 60 }, Window.parse_daily("03:00-04:00").?);
    try std.testing.expectEqual(Window{ .start = 1430, .minutes = 30 }, Window.parse_daily("23:50-00:20").?);
    try std.testing.expectEqual(Window{ .start = 300, .minutes = 60 }, Window.parse_weekly("sun:05:00-sun:06:00").?);
    try std.testing.expectEqual(Window{ .start = 300, .minutes = 60 }, Window.parse_weekly("Sun:05:00-Sun:06:00").?);
    try std.testing.expectEqual(Window{ .start = 1410, .minutes = 60 }, Window.parse_weekly("sun:23:30-mon:00:30").?);
    for ([_][]const u8{ "", "03:00", "3:00-4:00", "24:00-01:00", "03:60-04:00", "03:00-04:00-05:00", "03-00-04:00", "0a:00-04:00" }) |text| try std.testing.expectEqual(null, Window.parse_daily(text));
    for ([_][]const u8{ "", "05:00-06:00", "sunday:05:00-sunday:06:00", "sun:05:00-06:00" }) |text| try std.testing.expectEqual(null, Window.parse_weekly(text));
}

test "a window of each day overlaps a window of each week" {
    const Case = struct { []const u8, []const u8, bool };
    for ([_]Case{
        .{ "03:00-04:00", "sun:05:00-sun:06:00", false },
        .{ "03:00-04:00", "sun:04:00-sun:05:00", false },
        .{ "03:00-04:00", "sun:02:00-sun:03:00", false },
        .{ "03:00-04:00", "sun:03:59-sun:04:29", true },
        .{ "03:00-04:00", "sun:02:31-sun:03:01", true },
        .{ "23:30-00:30", "mon:00:00-mon:00:30", true },
        .{ "03:00-04:00", "sat:23:00-sun:03:30", true },
        // It takes a whole day, so it has every time.
        .{ "03:00-04:00", "sat:05:00-sun:05:00", true },
    }) |case| {
        const daily, const weekly, const expected = case;
        try std.testing.expectEqual(expected, Window.parse_daily(daily).?.overlaps(Window.parse_weekly(weekly).?));
    }
}
