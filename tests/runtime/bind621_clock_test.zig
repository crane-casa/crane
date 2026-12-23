//! Lane bind621 (GitHub #621): the process's monotonic clock in 64 bits (clock.monotonicNow), which every event's time stamp reads
//! through the platform.
const std = @import("std");
const clock = @import("clock");

test "monotonicNow is monotonicNanos, in 64 bits" {
    // wall-clock: lower bound: a later read of the same clock says no earlier moment.
    const before = clock.monotonicNanos();
    const now = clock.monotonicNow();
    // wall-clock: lower bound: as above.
    const after = clock.monotonicNanos();
    try std.testing.expect(before <= now and now <= after);
}
