//! Lane lean1 (GitHub #617): the agent-ownership check (isolate_ownership.zig)
//! runs in every safe build, but each check is COUNTED only in a Debug build -
//! the bug-finding run, whose Crane modules are Debug, and the tests, whose
//! "0 violations" needs its denominator. A release build counted every check
//! too: a locked add on one process-wide cache line at every wrap (every
//! `list[i]`, every getter returning a node), which several Browsers'
//! threads wrote at once. There it counts the violations it finds alone.
//!
//! tests/AGENTS.md "Comptime predicates": the build-mode rule is pinned for
//! every mode, not only the one this test is built in.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const v8 = @import("v8");

const ownership = v8.isolate_ownership;

test "each ownership check is counted in a Debug build only" {
    try testing.expect(ownership.countsChecksIn(.debug));
    try testing.expect(!ownership.countsChecksIn(.safe));
    try testing.expect(!ownership.countsChecksIn(.fast));
    try testing.expect(!ownership.countsChecksIn(.small));
    try testing.expectEqual(builtin.mode == .debug, ownership.counts_checks);
}

test "a violation found where checks are not counted is counted alone" {
    const violations_before = ownership.violations();
    const checks_before = ownership.checks();
    ownership.countViolation();
    const violations_added = ownership.violations() - violations_before;
    const checks_added = ownership.checks() - checks_before;
    // Give back what the test took: the counters are the process's.
    ownership.uncountForTest(0, 1);
    // Another thread may count meanwhile: at least this one, and no check.
    try testing.expect(violations_added >= 1);
    if (!ownership.counts_checks) try testing.expectEqual(@as(usize, 0), checks_added);
}
