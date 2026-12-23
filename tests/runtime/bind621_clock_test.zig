//! Lane bind621 (GitHub #621): the process's monotonic clock in 64 bits (clock.monotonicNow), which every event's time stamp reads.
const std = @import("std");
const clock = @import("clock");

test "monotonicNow is monotonicNanos, in 64 bits" {
    const before = clock.monotonicNanos();
    const now = clock.monotonicNow();
    const after = clock.monotonicNanos();
    try std.testing.expect(before <= now and now <= after);
}
