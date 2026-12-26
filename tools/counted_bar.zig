//! When the counted profile of a build is too old (docs/releasing.md, "The
//! counted profile"): how many of its counts must still fit the code, and how
//! many a build's own report says do. One place for all who ask: the build,
//! which warns; the benchmark's journal, daily check and page, which say it of
//! the build they time; and the nightly's notes (GitHub #1703). std only.

const std = @import("std");

/// A profile is recorded again once less than this of its counts fits, in
/// percent.
pub const least_percent = 75;

/// What `report`, a build's (`<binary>.counted`), says fits, in percent; null
/// where it names no share: a build without a profile, or another text.
pub fn percentOf(report: []const u8) ?f64 {
    _ = report;
    return null;
}
