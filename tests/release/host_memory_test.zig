//! tools/release/host_memory.zig: what a host has left for one more build,
//! and what the builds under way hold of theirs. The schedule asks before a
//! build starts (tools/release/phases.zig); the texts here are the ones that
//! the nightly's two hosts gave on 2026-12-24.

const std = @import("std");
const testing = std.testing;
const memory = @import("release_phases").memory;

test "Linux: what a new program can have, which is more than what lies unused" {
    const text =
        \\MemTotal:       128694820 kB
        \\MemFree:         1224952 kB
        \\MemAvailable:   72145364 kB
        \\Buffers:          537196 kB
        \\Cached:         90815824 kB
        \\
    ;
    try testing.expectEqual(@as(?u64, 70454), memory.inMeminfo(text));
    try testing.expectEqual(@as(?u64, null), memory.inMeminfo("MemTotal: 128694820 kB\n"));
    try testing.expectEqual(@as(?u64, null), memory.inMeminfo(""));
}

test "macOS: the free and the inactive pages, as the pool's ledger counts them" {
    const text =
        \\Mach Virtual Memory Statistics: (page size of 16384 bytes)
        \\Pages free:                                  2205747.
        \\Pages active:                                 488023.
        \\Pages inactive:                              1141211.
        \\Pages speculative:                             19671.
        \\Pages wired down:                             213243.
        \\"Translation faults":                    11838476630.
        \\
    ;
    try testing.expectEqual(@as(?u64, 52296), memory.inVmStat(text));
    try testing.expectEqual(@as(?u64, null), memory.inVmStat("Pages free: 12.\n"));
    try testing.expectEqual(@as(?u64, null), memory.inVmStat(""));
}

test "a build holds what its process and everything that it started hold, and nothing of anybody else's" {
    // The tool (100), two of its `zig build` (200, 300), the first one's
    // compile (210) and that one's linker (211); another job's compile (999).
    const processes =
        \\    1     0   1200
        \\  211   210   2048
        \\  100     1   5120
        \\  200   100  10240
        \\  210   200 17000448
        \\  300   100  10240
        \\  999     1 30000000
        \\
    ;
    var held: [4]u64 = undefined;
    try memory.held(testing.allocator, processes, &.{ 200, 300, 0, 4711 }, &held);
    try testing.expectEqualSlices(u64, &.{ 16614, 10, 0, 0 }, &held);
}

test "the host that this runs on answers: what is free, and what this process holds" {
    var held: [2]u64 = undefined;
    const free = try memory.now(testing.allocator, testing.io, &.{ std.c.getpid(), 0 }, &held);
    try testing.expect(free > 0);
    try testing.expect(held[0] > 0);
    try testing.expectEqual(@as(u64, 0), held[1]);
}
