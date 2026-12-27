//! How old the list of public suffixes is that a release compiles in (GitHub
//! #1627; docs/releasing.md, "The list of public suffixes"). The list decides
//! which hosts are one site, for cookies and for storage, and strangers whose
//! rule is missing count as one. src/url/public_suffix_data.zig says when it was
//! made; the nightly says each night how old that is, and brings a list that is
//! `late` before main. Tests: tests/release/suffix_age_test.zig. std only.

const std = @import("std");
const epoch = std.time.epoch;

/// The list is made anew by hand, before each release of Crane, and late after so
/// many days. The browsers have no common rate: of the 10,637 rules of December 23,
/// 2026 Chrome 160 lacked 369, Firefox 162 123 and Safari 27.3 373 (GitHub #1627).
pub const most_days = 60;

pub const Age = struct {
    /// Since the list was made; 0 on its own day.
    days: i64,
    /// In one line, for the log and for main.
    text: []const u8,

    pub fn late(age: Age) bool {
        return age.days > most_days;
    }
};

/// Of the list whose Zig file is `source`, at `now`, in seconds of the clock.
pub fn of(arena: std.mem.Allocator, source: []const u8, now: i64) !Age {
    const start = "\npub const PSL_VERSION = \"";
    const at = (std.mem.indexOf(u8, source, start) orelse return error.NoVersion) + start.len;
    const made = Date.parse(source[at..@min(at + 10, source.len)]) orelse return error.NoVersion;
    var age: Age = .{ .days = @max(0, @divFloor(now, std.time.s_per_day) - made.day()), .text = undefined };
    age.text = try std.fmt.allocPrint(arena, "The list of public suffixes is of {s} {d}, {d}: {d} day{s} old{s}.", .{
        month_names[made.month - 1],
        made.of_month,
        made.year,
        age.days,
        if (age.days == 1) "" else "s",
        if (age.late()) ". Make it anew (docs/releasing.md, \"The list of public suffixes\")" else "",
    });
    return age;
}

const month_names = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };

const Date = struct {
    year: u16,
    month: u4,
    of_month: u5,

    /// "2026-12-23".
    fn parse(text: []const u8) ?Date {
        if (text.len != 10 or text[4] != '-' or text[7] != '-') return null;
        const date: Date = .{
            .year = std.fmt.parseInt(u16, text[0..4], 10) catch return null,
            .month = std.fmt.parseInt(u4, text[5..7], 10) catch return null,
            .of_month = std.fmt.parseInt(u5, text[8..10], 10) catch return null,
        };
        if (date.year < epoch.epoch_year or date.month < 1 or date.month > 12) return null;
        if (date.of_month < 1 or date.of_month > epoch.getDaysInMonth(date.year, @fromBackingInt(@intCast(date.month)))) return null;
        return date;
    }

    /// Its number from January 1, 1970.
    fn day(date: Date) i64 {
        var number: i64 = date.of_month - 1;
        for (epoch.epoch_year..date.year) |year| number += epoch.getDaysInYear(@intCast(year));
        for (1..date.month) |month| number += epoch.getDaysInMonth(date.year, @fromBackingInt(@intCast(month)));
        return number;
    }
};
