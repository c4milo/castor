//! The calendar. The lint keeps all of `std.time` out of `src/`, because it has the clock.

/// The days of a month in the Gregorian calendar, or 0 when no month has the number.
pub fn count_days(year: u16, month: u16) u16 {
    const is_leap_year = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0);
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (is_leap_year) 29 else 28,
        else => 0,
    };
}
