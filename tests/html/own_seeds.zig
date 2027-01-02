//! Where the random pages of a test begin that has them by number. Each run has its own ones: its seed says where they begin.
//!
//! A test whose forty pages are the same in every run has seen forty pages. One of ten that are the run's own sees three thousand on a day, for a
//! fourth of the work. Its failure names the page, and the launcher's `--seed` gives the run again.
const std = @import("std");

/// The number of a test's first page. `salt` is the test's own, so that no two have the same pages.
pub fn first(salt: u64) u32 {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ salt);
    return prng.random().intRangeAtMost(u32, 1, 1_000_000);
}
