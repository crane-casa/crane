//! A page of memory that a block is the first of comes from the system once (GitHub #2281).
//!
//! A block is read when it is given out, to see that nobody wrote to it since it was free (heap/root.zig). In memory that nobody has written to that read has the
//! system put a page of zeros there, and the first write of its owner another one: 4,330 of the 31,537 page faults until a recorded page of a code host has
//! loaded. Now the page is written to first, with 0 in the place of 0. So the first test counts the page faults; the others hold what the read is for: a byte that
//! somebody wrote where nobody should have is found when the block is given out, whichever way it came back, and also in one that never was anybody's.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const BrowserScope = runtime.BrowserScope;
const heap = runtime.heap;

const page = 4096;

/// A scope whose heap has the production configuration, which fills with zeros, in this build with the checks on.
fn productionEngine(scope: *BrowserScope) !*heap.Engine {
    const engine = try scope.heapEngine();
    if (!engine.heap.general_pools) return error.SkipZigTest;
    engine.configureForTest(heap.Config.production);
    return engine;
}

fn faults() u64 {
    return @intCast(std.posix.getrusage(std.posix.rusage.SELF).minflt);
}

test "a page of new memory is entered into the kernel for once, though its blocks are read before they are written" {
    // An arm64 processor says of a compare and exchange that it read, and Linux answers a read with the page of zeros (4 KB pages there; a Mac's are larger).
    if (builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    // The thread checker keeps memory of its own for each page: its faults would be counted (7,572 for 1,024 pages).
    if (builtin.sanitize_thread) return error.SkipZigTest;
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionEngine(&scope);
    const cache = try engine.attachAgent();
    defer engine.detachAgent(cache);
    const allocator = cache.allocator();
    const size = 512;
    const count = 8 * 1024;
    var blocks: [count][*]u8 = undefined;
    // (The place for their addresses is on the stack, and is there now.)
    @memset(&blocks, undefined);
    const before = faults();
    for (&blocks) |*block| {
        block.* = allocator.rawAlloc(size, .@"8", @returnAddress()) orelse return error.OutOfMemory;
        @memset(block.*[0..size], 1);
    }
    const taken = faults() - before;
    for (blocks) |block| allocator.rawFree(block[0..size], .@"8", @returnAddress());
    const pages = count * size / page;
    if (taken > pages + pages / 4) std.debug.print("{d} page faults for {d} pages of blocks\n", .{ taken, pages });
    try testing.expect(taken <= pages + pages / 4);
}

/// The ways of a freed block back to who asks for one.
const Way = enum {
    /// Through the stack of the agent that freed it.
    own_stack,
    /// Its agent's stack was full, and gave the half of it that was there longest back to their spans.
    overflow,
    /// Its agent ended, and another one has it.
    another_agent,
    /// Each block of its span came back, and the span is used again.
    whole_span,
    /// Its span waited, and its pages went to the system before it was used again.
    from_the_system,
};

/// Of the class of `size`: as many as fill some spans, so that one is given back whole.
fn many(size: usize) usize {
    return 256 * 1024 / size;
}

/// Whether a byte written `at` bytes into a block of `size` bytes, after it was freed and went `way`, is found when a block is given out there again.
fn isFound(way: Way, size: usize, at: usize) !bool {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionEngine(&scope);
    engine.checks = .report;
    defer engine.checks = .panic;
    engine.setNow(1_000);
    var cache = try engine.attachAgent();
    defer engine.detachAgent(cache);
    const blocks = try testing.allocator.alloc([*]u8, many(size));
    defer testing.allocator.free(blocks);
    const take = struct {
        fn one(from: *heap.AgentCache, bytes: usize) ![*]u8 {
            const block = from.allocator().rawAlloc(bytes, .@"8", @returnAddress()) orelse return error.OutOfMemory;
            @memset(block[0..bytes], 0xab);
            return block;
        }
    }.one;
    for (blocks) |*block| block.* = try take(cache, size);
    // One in the middle, in whose page others are, and which begins a page where one of its size does.
    const written = blk: {
        for (blocks[blocks.len / 2 ..]) |block| if (@intFromPtr(block) % page == 0) break :blk block;
        break :blk blocks[blocks.len / 2];
    };
    const give = struct {
        fn back(to: *heap.AgentCache, block: [*]u8, bytes: usize) void {
            to.allocator().rawFree(block[0..bytes], .@"8", @returnAddress());
        }
    }.back;
    var left = blocks.len;
    switch (way) {
        .own_stack => {
            give(cache, written, size);
            left -= 1;
        },
        // It goes first, and all of the others behind it.
        .overflow => {
            give(cache, written, size);
            for (blocks) |block| if (block != written) give(cache, block, size);
            left = 0;
        },
        .another_agent, .whole_span, .from_the_system => {
            for (blocks) |block| give(cache, block, size);
            left = 0;
            engine.detachAgent(cache);
            if (way == .from_the_system) {
                _ = engine.decommitAged(100_000, 0, std.math.maxInt(usize));
                if (engine.spanStateOf(written) != .decommitted) return error.SpanStays;
            }
            cache = try engine.attachAgent();
        },
    }
    if (engine.takeViolation() != null) return error.FoundTooSoon;
    written[at] = 0x40;
    // Every block that is there again, until it is this one.
    var again: std.ArrayList([*]u8) = .empty;
    defer again.deinit(testing.allocator);
    defer for (again.items) |block| give(cache, block, size);
    defer if (left != 0) for (blocks) |block| if (block != written) give(cache, block, size);
    for (0..blocks.len) |_| {
        const block = cache.allocator().rawAlloc(size, .@"8", @returnAddress()) orelse return error.OutOfMemory;
        try again.append(testing.allocator, block);
        const is_told = engine.takeViolation() == .write_after_free;
        if (block != written) {
            if (is_told) return error.AnotherBlockTold;
            continue;
        }
        for (block[0..size]) |byte| if (byte != 0) return error.NotZero;
        return is_told;
    }
    return error.NeverGivenOut;
}

test "a byte written into a freed block is found when the block is given out again, on each way back and wherever it is" {
    var missed: usize = 0;
    for (std.enums.values(Way)) |way| for ([_]usize{ 64, 512, 1024 }) |size| {
        for ([_]usize{ 0, 7, 8, size / 2, size - 1 }) |at| {
            errdefer std.debug.print("{t}, {d} bytes, the one at {d}\n", .{ way, size, at });
            if (try isFound(way, size, at)) continue;
            missed += 1;
            std.debug.print("not found: {t}, {d} bytes, the one at {d}\n", .{ way, size, at });
        }
    };
    try testing.expectEqual(@as(usize, 0), missed);
}

test "bytes written past the end of a block into a new one beside it are found when that one is given out" {
    for ([_]usize{ 64, 512 }) |size| {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try productionEngine(&scope);
        engine.checks = .report;
        defer engine.checks = .panic;
        const cache = try engine.attachAgent();
        defer engine.detachAgent(cache);
        const allocator = cache.allocator();
        // Up to the last block of a page: the one behind it, in a page that nobody has had, begins with what is written.
        var blocks: std.ArrayList([*]u8) = .empty;
        defer blocks.deinit(testing.allocator);
        defer for (blocks.items) |block| allocator.rawFree(block[0..size], .@"8", @returnAddress());
        var beside: ?[*]u8 = null;
        while (true) {
            const block = allocator.rawAlloc(size, .@"8", @returnAddress()) orelse return error.OutOfMemory;
            try blocks.append(testing.allocator, block);
            if (block == beside) break;
            try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
            if (beside != null or (@intFromPtr(block) + size) % page != 0) continue;
            beside = block + size;
            for (block[size .. size + 8]) |*byte| byte.* = 0x41;
        }
        try testing.expectEqual(@as(?heap.Violation, .write_after_free), engine.takeViolation());
    }
}
