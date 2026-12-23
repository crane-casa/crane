//! node650 (GitHub #650): an Event's timeStamp - HR-Time's coarsening and
//! its conversion to milliseconds - in 64-bit arithmetic where the moment
//! fits, with exactly the values the 128-bit arithmetic gave.
//!
//! Measured at main 1054354ee (Linux, release crane, branch stacks): every
//! `new Event('x')` spent about 250 instructions on its time stamp in i128
//! division (compiler-rt's __divti3 and u128_div_rem) and the i128 to f64
//! conversion, for a moment that always fits in 64 bits (a monotonic
//! reading in nanoseconds is about 1e14-1e18; i64 reaches 9.2e18).
//!
//! The reference functions here are the 128-bit forms as they were; every
//! value below, the edges of the 64-bit range and the coarsening grid
//! included, must come out the same.

const std = @import("std");
const hr_time = @import("hr_time");

const testing = std.testing;
const Ns = hr_time.Nanoseconds;

/// HR-Time "coarsen time" as it was: floor onto the resolution's grid, in i128.
fn referenceCoarsen(timestamp_ns: Ns, cross_origin_isolated: bool) Ns {
    const resolution = hr_time.coarsen.getResolution(cross_origin_isolated);
    return @divFloor(timestamp_ns, resolution) * resolution;
}

/// clock.toMilliseconds as it was: whole milliseconds and the rest apart, in i128.
fn referenceToMilliseconds(ns: Ns) f64 {
    const whole: f64 = @floatFromInt(@divFloor(ns, std.time.ns_per_ms));
    const rest: f64 = @floatFromInt(@mod(ns, std.time.ns_per_ms));
    return whole + rest / @as(f64, std.time.ns_per_ms);
}

fn expectSame(ns: Ns) !void {
    for ([_]bool{ false, true }) |coi| {
        try testing.expectEqual(referenceCoarsen(ns, coi), hr_time.coarsenTime(ns, coi));
    }
    try testing.expectEqual(referenceToMilliseconds(ns), hr_time.toMilliseconds(ns));
}

test "node650: coarsening and milliseconds give the 128-bit values at the edges" {
    const max64: Ns = std.math.maxInt(i64);
    const min64: Ns = std.math.minInt(i64);
    const edges = [_]Ns{
        0,                                1,                                 -1,
        124_999,                          125_000,                           125_001,
        -124_999,                         -125_000,                          -125_001,
        15_624,                           15_625,                            15_626,
        999_999,                          1_000_000,                         1_000_001,
        -999_999,                         -1_000_000,                        -1_000_001,
        // A monotonic reading (an uptime of days) and a wall-clock moment
        // (about 1.79e18 ns since the Unix epoch, late 2026), and their
        // difference: the estimated monotonic time of the epoch.
        86_400 * std.time.ns_per_s * 400, 1_790_000_000 * std.time.ns_per_s, -1_790_000_000 * std.time.ns_per_s,
        max64,                            max64 - 1,                         max64 + 1,
        min64,                            min64 + 1,                         min64 - 1,
        max64 * 4,                        min64 * 4,
    };
    for (edges) |ns| try expectSame(ns);
}

test "node650: coarsening and milliseconds give the 128-bit values over a million random moments" {
    var prng = std.Random.DefaultPrng.init(650);
    const random = prng.random();
    for (0..1_000_000) |i| {
        const ns: Ns = switch (i % 4) {
            0 => random.int(i64),
            1 => random.intRangeAtMost(i64, 0, 400 * std.time.ns_per_day),
            2 => random.intRangeAtMost(i64, -1_900_000_000 * std.time.ns_per_s, 1_900_000_000 * std.time.ns_per_s),
            else => @as(Ns, random.int(i64)) * random.intRangeAtMost(i64, 1, 8),
        };
        try expectSame(ns);
    }
}

test "node650: a relative time stamp stays on the grid and never goes back" {
    var prng = std.Random.DefaultPrng.init(6500);
    const random = prng.random();
    for ([_]bool{ false, true }) |coi| {
        const resolution = hr_time.coarsen.getResolution(coi);
        const origin = hr_time.coarsenTime(random.intRangeAtMost(i64, std.time.ns_per_s, 400 * std.time.ns_per_day), coi);
        var moment: Ns = origin;
        var last: f64 = 0;
        for (0..100_000) |_| {
            moment += random.intRangeAtMost(i64, 0, 300_000);
            const relative = hr_time.coarsenTime(moment, coi) - origin;
            try testing.expectEqual(@as(Ns, 0), @mod(relative, resolution));
            const ms = hr_time.toMilliseconds(relative);
            try testing.expect(ms >= last);
            last = ms;
        }
    }
}

/// A clock that reads what it is told.
const ToldClock = struct {
    now: u64,

    fn read(context: ?*anyopaque) callconv(.c) u64 {
        const self: *const ToldClock = @ptrCast(@alignCast(context.?));
        return self.now;
    }
};

test "node650: a moment kept as the nanoseconds since the time origin reads later what it would have read at once" {
    var prng = std.Random.DefaultPrng.init(65000);
    const random = prng.random();
    for ([_]bool{ false, true }) |coi| {
        var clock: ToldClock = .{ .now = random.intRangeAtMost(u64, std.time.ns_per_s, 400 * std.time.ns_per_day) };
        var origin = hr_time.TimeOrigin.initOn(.{ .context = &clock, .monotonic_now = &ToldClock.read }, coi);
        for (0..100_000) |_| {
            clock.now += random.intRangeAtMost(u64, 0, 300_000);
            try testing.expectEqual(origin.currentRelativeTimestampMs(), hr_time.time_origin.relativeMilliseconds(origin.sinceOrigin(), coi));
        }
        // The origin moves, as a navigation moves it: what was kept reads as it did, before the new origin too.
        const at_once = origin.currentRelativeTimestampMs();
        const kept = origin.sinceOrigin();
        for ([_]u64{ clock.now / 2, clock.now + 12_345_678 }) |moment| {
            origin.moveTo(moment);
            try testing.expectEqual(at_once, hr_time.time_origin.relativeMilliseconds(kept, coi));
            try testing.expectEqual(origin.currentRelativeTimestampMs(), hr_time.time_origin.relativeMilliseconds(origin.sinceOrigin(), coi));
        }
    }
}
