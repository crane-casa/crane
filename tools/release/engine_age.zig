//! Whether the V8 that a release links still gets repairs, and how many it
//! lacks (GitHub #1354; docs/releasing.md, "Which V8, and how old"): decisions
//! over two public answers, so each is a test (tests/release/engine_age_test.zig).
//! `crane_release engine-age` fetches the two and says the verdict, and the
//! nightly asks each night and brings one that is `late` before main.
//!
//! A page needs nothing but its own script to reach V8, and a flaw there is
//! public with the change that repairs it. A branch of V8 is repaired for as long
//! as Chrome ships it: two or three weeks for most, eight for that of an EXTENDED
//! STABLE milestone, which is every fourth (156, 160, 164). So Crane links the V8
//! of an extended stable milestone and moves on when the next one is out.
//!
//! std only.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The most days that a patch of the branch may be out before the archives are
/// built again with it: what it repairs is public from its first day, and to
/// build them is a night's work.
pub const most_days_behind = 14;
/// So many days before the branch ends it is time to build the next one.
pub const notice_days = 28;

/// V8's own four numbers.
pub const Version = struct {
    major: u32,
    minor: u32,
    build: u32,
    patch: u32,

    /// "16.0.141.32", and "16.0.141.32-1", as the archives of it are named.
    pub fn parse(text: []const u8) ?Version {
        const numbers = text[0 .. std.mem.indexOfScalar(u8, text, '-') orelse text.len];
        var parts: [4]u32 = undefined;
        var fields = std.mem.splitScalar(u8, numbers, '.');
        for (&parts) |*part| part.* = std.fmt.parseInt(u32, fields.next() orelse return null, 10) catch return null;
        if (fields.next() != null) return null;
        return .{ .major = parts[0], .minor = parts[1], .build = parts[2], .patch = parts[3] };
    }

    /// The Chrome that ships it: V8 16.0 is Chrome 160's.
    pub fn milestone(v: Version) u32 {
        return v.major * 10 + v.minor;
    }

    pub fn format(v: Version, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{d}.{d}.{d}.{d}", .{ v.major, v.minor, v.build, v.patch });
    }
};

/// The Chrome whose first stable release ends the repairs of `milestone`'s V8:
/// the next extended stable one, or for any other milestone the one after it.
pub fn endsWith(milestone: u32) u32 {
    return if (milestone % 4 == 0) milestone + 4 else milestone + 1;
}

/// Where V8's log of a branch is asked for, the newest change first.
pub fn logUrl(arena: Allocator, ours: Version) ![]const u8 {
    return std.fmt.allocPrint(arena, "https://chromium.googlesource.com/v8/v8/+log/refs/branch-heads/{d}.{d}?format=JSON&n=200", .{ ours.major, ours.minor });
}

/// Where Chrome's schedule of a milestone is asked for.
pub fn scheduleUrl(arena: Allocator, milestone: u32) ![]const u8 {
    return std.fmt.allocPrint(arena, "https://chromiumdash.appspot.com/fetch_milestone_schedule?mstone={d}", .{milestone});
}

/// A day, by its number from January 1, 1970.
pub const Day = struct {
    number: i64,

    fn of(year: i64, month: u32, day: u32) Day {
        // (Howard Hinnant's days_from_civil: a year that starts in March has its leap day last.)
        const y = if (month <= 2) year - 1 else year;
        const era = @divFloor(y, 400);
        const year_of_era = y - era * 400;
        const from_march: i64 = if (month > 2) month - 3 else month + 9;
        const day_of_year = @divFloor(153 * from_march + 2, 5) + day - 1;
        const day_of_era = year_of_era * 365 + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100) + day_of_year;
        return .{ .number = era * 146097 + day_of_era - 719468 };
    }

    pub fn ofSeconds(seconds: i64) Day {
        return .{ .number = @divFloor(seconds, std.time.s_per_day) };
    }

    /// "March 2, 2027".
    pub fn format(day: Day, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const z = day.number + 719468;
        const era = @divFloor(z, 146097);
        const day_of_era = z - era * 146097;
        const year_of_era = @divFloor(day_of_era - @divFloor(day_of_era, 1460) + @divFloor(day_of_era, 36524) - @divFloor(day_of_era, 146096), 365);
        const day_of_year = day_of_era - (365 * year_of_era + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100));
        const from_march = @divFloor(5 * day_of_year + 2, 153);
        const date = day_of_year - @divFloor(153 * from_march + 2, 5) + 1;
        const month: usize = @intCast(if (from_march < 10) from_march + 2 else from_march - 10);
        const year = year_of_era + era * 400 + @as(i64, if (month < 2) 1 else 0);
        try writer.print("{s} {d}, {d}", .{ month_names[month], date, year });
    }
};
const month_names = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };

/// The day of "Wed Dec 23 13:30:52 2026", as V8's log has it.
fn dayOfLog(text: []const u8) ?Day {
    var fields = std.mem.tokenizeScalar(u8, text, ' ');
    _ = fields.next() orelse return null;
    const month_text = fields.next() orelse return null;
    const day_text = fields.next() orelse return null;
    _ = fields.next() orelse return null;
    const year_text = fields.next() orelse return null;
    for (month_names, 1..) |name, month| {
        if (!std.mem.eql(u8, name[0..3], month_text)) continue;
        return .of(std.fmt.parseInt(i64, year_text, 10) catch return null, @intCast(month), std.fmt.parseInt(u32, day_text, 10) catch return null);
    }
    return null;
}

/// The day of "2027-03-02T00:00:00", as Chrome's schedule has it.
fn dayOfSchedule(text: []const u8) ?Day {
    if (text.len < 10 or text[4] != '-' or text[7] != '-') return null;
    return .of(
        std.fmt.parseInt(i64, text[0..4], 10) catch return null,
        std.fmt.parseInt(u32, text[5..7], 10) catch return null,
        std.fmt.parseInt(u32, text[8..10], 10) catch return null,
    );
}

/// What the branch has that `ours` lacks.
pub const Missing = struct {
    /// The newest patch of the branch: ours, when we have it.
    newest: Version,
    /// The first that we lack, and the day it came.
    since: ?struct { version: Version, day: Day } = null,
};

/// From V8's log of the branch of `ours`: each patch is a change whose message
/// begins "Version 16.0.141.33".
pub fn missingOf(arena: Allocator, ours: Version, log: []const u8) !Missing {
    const Answer = struct {
        log: []const struct {
            message: []const u8,
            committer: struct { time: []const u8 },
        },
    };
    // (Googlesource writes a line before its JSON that no script can be made of.)
    const json = log[std.mem.indexOfScalar(u8, log, '{') orelse return error.NoLog ..];
    const answer = try std.json.parseFromSliceLeaky(Answer, arena, json, .{ .ignore_unknown_fields = true });
    var missing: Missing = .{ .newest = ours };
    var seen = false;
    for (answer.log) |change| {
        const first = change.message[0 .. std.mem.indexOfScalar(u8, change.message, '\n') orelse change.message.len];
        if (!std.mem.startsWith(u8, first, "Version ")) continue;
        const version = Version.parse(std.mem.trim(u8, first["Version ".len..], " \r")) orelse continue;
        if (version.milestone() != ours.milestone() or version.build != ours.build) continue;
        seen = true;
        if (version.patch <= ours.patch) continue;
        if (version.patch > missing.newest.patch) missing.newest = version;
        if (missing.since == null or version.patch < missing.since.?.version.patch) {
            missing.since = .{ .version = version, .day = dayOfLog(change.committer.time) orelse return error.NoDay };
        }
    }
    // An answer that names no patch of this branch says nothing about it.
    if (!seen) return error.NoPatch;
    return missing;
}

/// The day of `milestone`'s first stable release, from Chrome's schedule.
pub fn stableDayOf(arena: Allocator, milestone: u32, schedule: []const u8) !Day {
    const Answer = struct { mstones: []const struct { mstone: u32, stable_date: []const u8 } };
    const answer = try std.json.parseFromSliceLeaky(Answer, arena, schedule, .{ .ignore_unknown_fields = true });
    for (answer.mstones) |one| {
        if (one.mstone == milestone) return dayOfSchedule(one.stable_date) orelse error.NoDay;
    }
    return error.NoMilestone;
}

/// What is to be done about it.
pub const Verdict = enum {
    /// The newest of a branch that goes on.
    newest,
    /// Patches are missing, none for long.
    lacks,
    /// The branch ends within `notice_days`: time to build the next.
    ending,
    /// The first missing patch has been out for more than `most_days_behind`
    /// days, or the branch gets no more.
    late,
};

pub fn judge(missing: Missing, ends: Day, today: Day) Verdict {
    if (today.number >= ends.number) return .late;
    if (missing.since) |since| if (today.number - since.day.number > most_days_behind) return .late;
    if (ends.number - today.number <= notice_days) return .ending;
    return if (missing.since == null) .newest else .lacks;
}

/// The verdict, and what is to be done, in one line.
pub fn say(arena: Allocator, ours: Version, missing: Missing, ends: Day, today: Day) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.print("V8 {f} (Chrome {d}'s) ", .{ ours, ours.milestone() });
    if (missing.since) |since| {
        const lacks = missing.newest.patch - ours.patch;
        const days = today.number - since.day.number;
        try w.print("lacks {d} patch{s} of its branch: the first came {d} day{s} ago, the newest is {f}. ", .{ lacks, if (lacks == 1) "" else "es", days, if (days == 1) "" else "s", missing.newest });
    } else try w.writeAll("is the newest of its branch. ");
    const next = endsWith(ours.milestone());
    if (today.number >= ends.number) {
        try w.print("The branch has had no repairs since Chrome {d} came out on {f}.", .{ next, ends });
    } else {
        try w.print("The branch gets repairs until Chrome {d} is out on {f}.", .{ next, ends });
    }
    switch (judge(missing, ends, today)) {
        .newest, .lacks => {},
        .ending => try w.print(" Time to build V8 {d}.{d}.", .{ next / 10, next % 10 }),
        .late => if (today.number >= ends.number) try w.print(" Build V8 {d}.{d}.", .{ next / 10, next % 10 }) else try w.print(" Build {f}.", .{missing.newest}),
    }
    return out.toOwnedSlice();
}
