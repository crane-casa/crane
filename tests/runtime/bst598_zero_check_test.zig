//! A block that somebody writes into after it was freed is told of when it is issued again (runtime/heap/root.zig, "zero on free,
//! verified on issue"), whatever its size and wherever the byte is. The check reads 64 bytes a time, then 16, then the last 16
//! with some of those again (GitHub #918), so each size here has another way through it, and each byte is tried.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const BrowserScope = runtime.BrowserScope;
const heap = runtime.heap;

const none: ?heap.Violation = null;

/// Each size up to 64 bytes, each eighth up to an ElementStyle with its first declaration's place, and some large ones.
const sizes = blk: {
    var all: [64 + 32 + 4]usize = undefined;
    for (0..64) |i| all[i] = i + 1;
    for (0..32) |i| all[64 + i] = 72 + 8 * i;
    all[96..].* = .{ 504, 512, 1000, 1024 };
    break :blk all;
};

test "bst598 zero check: one byte written anywhere into a freed block is seen when the block is issued again" {
    if (BrowserScope.Heap.profile == .pointer32) return error.SkipZigTest;
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try scope.heapEngine();
        engine.configureForTest(config);
        engine.checks = .report;
        for (sizes) |size| {
            const block = try engine.allocSatellite(size, 8, @returnAddress());
            // Nothing written: nothing told.
            engine.freeSatellite(block, size, 8);
            engine.returnClaims();
            try testing.expectEqual(block, try engine.allocSatellite(size, 8, @returnAddress()));
            try testing.expectEqual(none, engine.takeViolation());
            for (0..size) |at| {
                engine.freeSatellite(block, size, 8);
                block[at] ^= 0x10;
                engine.returnClaims();
                try testing.expectEqual(block, try engine.allocSatellite(size, 8, @returnAddress()));
                if (engine.takeViolation() != .write_after_free) {
                    std.debug.print("a block of {d} bytes: byte {d} was written and nobody saw it\n", .{ size, at });
                    return error.WriteAfterFreeNotSeen;
                }
                try testing.expect(std.mem.allEqual(u8, block[0..size], 0));
            }
            engine.freeSatellite(block, size, 8);
        }
    }
}
