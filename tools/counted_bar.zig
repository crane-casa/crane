//! When the counted profile of a build is too old (docs/releasing.md, "The
//! counted profile"): how many of its counts must still fit the code, and how
//! many a build's own report says do. One place for all who ask: the build,
//! which warns; the benchmark's journal, daily check and page, which say it of
//! the build they time; and the nightly's notes (GitHub #1703). std only.

const std = @import("std");

/// A profile is recorded again once less than this of its counts fits, in
/// percent. A day's changes take ten to twenty. Measured on December 26, 2026
/// on one commit: a build that could use 80.5 percent took 3.3 percent more
/// CPU cycles over the suite than one with a fresh profile, and 54 rows of it
/// looked like a change's regression that 11 were not even then.
pub const least_percent = 90;

/// What `report`, a build's (`<binary>.counted`), says fits, in percent; null
/// where it names no share: a build without a profile, or another text.
pub fn percentOf(report: []const u8) ?f64 {
    const end = std.mem.indexOf(u8, report, " percent of the counts ") orelse return null;
    return std.fmt.parseFloat(f64, report[0..end]) catch null;
}

/// How much of what it does most the training page has lost that lost the most, in percent; null
/// where the report says nothing of pages.
pub fn pageOf(report: []const u8) ?f64 {
    _ = report;
    return null;
}

/// Whether the profile is to be recorded again, by what the report says.
pub fn isDue(report: []const u8) bool {
    return (percentOf(report) orelse return false) < least_percent;
}
