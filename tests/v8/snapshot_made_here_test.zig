//! The snapshot that the build's generator wrote is the one that this program's
//! own templates make (GitHub #1816).
//!
//! The generator has no interface's steps in it, so that it is compiled in
//! seconds: a callback that the snapshot names is there an address and nothing
//! else (external_references.zig `names_only`). This program has them all. It
//! makes the snapshot once more, by the same steps (snapshot_maker.zig), and the
//! two are the same bytes. They would not be with a callback in another's place, a
//! template that the generator makes another way, or a stamp of other tables.
//!
//! Nor would they be, now and then, with worker threads (GitHub #2621): V8 gives
//! them a part of each young collection, beside the thread that collects, and
//! where the two overlapped some objects came into the snapshot elsewhere: once
//! in some 400 runs on Linux, and in one of 16 first runs of a new program on a
//! Mac. Nobody holds such an overlap by its order: a worker that did its part
//! wholly before the other thread's, or wholly behind it, gave the usual file. So
//! this counts what the worker threads are given while the snapshot is made, which
//! was something every time, and has to be nothing.
//!
//! In every build of the tests, the thread-checked one too: a program that
//! restored a snapshot of another table would call one callback for another.

const std = @import("std");
const v8 = @import("v8");

test "the snapshot that the build made is the one that this program's templates make" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    // V8 starts here, with the flags it makes a snapshot with: this test is the
    // first and the only one of its process (engine_build.zig `alone`).
    v8.snapshot_loader.initializePlatformForSnapshots();
    try std.testing.expectEqualStrings(v8.snapshot_loader.SNAPSHOT_V8_FLAGS, std.mem.span(v8.ffi.v8_Platform_StartFlags() orelse return error.V8DidNotStart));

    var log: v8.snapshot_maker.Log = .init(allocator);
    defer log.deinit();
    const here = try v8.snapshot_maker.make(allocator, &log);
    defer allocator.free(here);
    try std.testing.expectEqual(0, v8.ffi.v8_test_Platform_GivenToWorkers());

    // The snapshot this build generated (build.zig passes its path).
    const file = try std.Io.Dir.cwd().openFile(io, @import("test_snapshot").path, .{});
    defer file.close(io);
    const built = try allocator.alloc(u8, (try file.stat(io)).size);
    defer allocator.free(built);
    try std.testing.expectEqual(built.len, try file.readPositionalAll(io, built, 0));

    // The stamps first: they say which table differs.
    const stamp_len = v8.snapshot_loader.stamp_len;
    try std.testing.expectEqualDeep(v8.snapshot_loader.splitStamp(built).?.tables, v8.snapshot_loader.splitStamp(here).?.tables);
    try std.testing.expectEqualSlices(u8, built[built.len - stamp_len ..], here[here.len - stamp_len ..]);
    try std.testing.expectEqual(built.len, here.len);
    if (std.mem.indexOfDiff(u8, built, here)) |at| {
        std.debug.print("the build's snapshot and this program's part at byte {d} of {d}\n", .{ at, built.len });
        return error.AnotherSnapshot;
    }
}
