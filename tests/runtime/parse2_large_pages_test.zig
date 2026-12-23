//! parse2 (GitHub #832): a span of the heap is 16 KiB on every target. It was the largest page the target may run with,
//! 64 KiB on arm64 Linux, where nearly every machine has pages of 4 KiB: four times the memory waited there, and one live
//! block kept four times as much from going back (parse2_spans_by_need_test.zig N5 found it).
//!
//! A system whose page is larger than a span - arm64 Linux with 64 KiB pages - still has to work, and to get memory back:
//!
//! - P1: every range the heap asks that system for is whole pages, whatever is made and freed: nodes, States, side blocks,
//!   general blocks of every size, runs of several spans and huge blocks, made again after their spans went back;
//! - P2: an emptied span's page goes back with the last span of it that empties, and not before; a run's whole pages go at
//!   once;
//! - P3: the bug-finding heap, which makes an emptied span inaccessible, leaves one alone that shares its page.
//!
//! The system here is the real platform, which says that its page is 64 KiB: a range that is not whole pages of that size
//! stops the test. P1 to P3 run where a system may have such a page, on arm64 Linux: the start of a super page is whole
//! pages of the largest its target may have, and no more (browser_heap.super_page_guard_bytes).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const runtime = @import("runtime");
const BrowserScope = runtime.BrowserScope;
const heap = runtime.heap;

const KiB: usize = 1024;
const large_page: usize = 64 * KiB;
const spans_a_page: usize = large_page / heap.span_bytes;

const LargePages = struct {
    pub const capabilities = platform.capabilities;
    pub const AddressLabel = platform.AddressLabel;
    pub const AddressRange = platform.AddressRange;
    pub const PageAccess = platform.PageAccess;
    pub const BrowserPlatform = platform.BrowserPlatform;

    /// The bytes given back since the test last set it to 0.
    var given_back: usize = 0;

    fn whole(range: AddressRange, offset: usize, length: usize) void {
        if ((range.base + offset) % large_page != 0 or length % large_page != 0 or length == 0)
            std.debug.panic("a range of {d} bytes at {x}: not whole pages of 64 KiB", .{ length, range.base + offset });
    }

    pub fn pageSize() usize {
        return large_page;
    }
    pub fn reserveAddressSpace(size: usize, alignment: usize, alignment_offset: usize, label: AddressLabel) !AddressRange {
        return platform.reserveAddressSpace(size, alignment, alignment_offset, label);
    }
    pub fn labelAddressSpace(range: AddressRange, offset: usize, length: usize, label: AddressLabel) void {
        platform.labelAddressSpace(range, offset, length, label);
    }
    pub fn commitPages(range: AddressRange, offset: usize, length: usize) !void {
        whole(range, offset, length);
        return platform.commitPages(range, offset, length);
    }
    pub fn decommitPages(range: AddressRange, offset: usize, length: usize) !void {
        whole(range, offset, length);
        given_back += length;
        return platform.decommitPages(range, offset, length);
    }
    pub fn protectPages(range: AddressRange, offset: usize, length: usize, access: PageAccess) !void {
        whole(range, offset, length);
        return platform.protectPages(range, offset, length, access);
    }
    pub fn releaseAddressSpace(range: AddressRange) void {
        platform.releaseAddressSpace(range);
    }
    pub fn fillRandom(bytes: []u8) void {
        platform.fillRandom(bytes);
    }
    pub fn fillBrowserRandom(browser: *BrowserPlatform, bytes: []u8) bool {
        return platform.fillBrowserRandom(browser, bytes);
    }
};

/// The engine of `scope`'s heap, on the system with large pages.
fn largePageEngine(scope: *BrowserScope, config: heap.Config) !*heap.Engine {
    if (platform.capabilities.address_space == .unsupported or BrowserScope.Heap.profile == .pointer32) return error.SkipZigTest;
    if (std.heap.page_size_max < large_page) return error.SkipZigTest;
    try scope.reserveHeap(LargePages, null);
    const engine = try scope.heapEngine();
    if (!engine.heap.general_pools) return error.SkipZigTest;
    engine.configureForTest(config);
    return engine;
}

/// A State that fills a span.
const Big = struct { words: [heap.span_bytes / 8]u64 = @splat(0) };
const Small = struct { words: [14]u64 = @splat(0) };

test "a span is 16 KiB on every target, and a super page's guard is whole pages of the largest page it may run with" {
    try testing.expectEqual(16 * KiB, heap.span_bytes);
    try testing.expectEqual(@as(u64, 0), BrowserScope.Heap.super_page_guard_bytes % std.heap.page_size_max);
    try testing.expectEqual(@as(u64, 0), BrowserScope.Heap.super_page_guard_bytes % heap.span_bytes);
    try testing.expectEqual(16 * KiB * KiB, heap.empty_waiting_max);
}

const Kind = enum { bytes, objects };
const General = struct { kind: Kind, memory: []u8, mark: u8 };

/// Blocks of every size in both general partitions, and States of two sizes, made, written, freed in another order.
fn churn(scope: *BrowserScope, engine: *heap.Engine, random: std.Random) !void {
    var made: std.ArrayListUnmanaged(General) = .empty;
    defer made.deinit(testing.allocator);
    var states: std.ArrayListUnmanaged(*Small) = .empty;
    defer states.deinit(testing.allocator);
    var bigs: std.ArrayListUnmanaged(*Big) = .empty;
    defer bigs.deinit(testing.allocator);
    engine.beginTask();
    for (0..3_000) |i| {
        const size = switch (random.uintLessThan(u8, 40)) {
            0 => 1 + random.uintLessThan(usize, 300 * KiB),
            1 => 1 + random.uintLessThan(usize, 60 * KiB),
            else => 1 + random.uintLessThan(usize, 4 * KiB),
        };
        const kind: Kind = if (random.boolean()) .bytes else .objects;
        const memory = (try engine.allocGeneral(if (kind == .bytes) .bytes else .objects, size, if (kind == .bytes) 1 else 8, @returnAddress()))[0..size];
        const mark = random.int(u8);
        @memset(memory, mark);
        try made.append(testing.allocator, .{ .kind = kind, .memory = memory, .mark = mark });
        try states.append(testing.allocator, try scope.arena.create(Small));
        if (i % 40 == 0) try bigs.append(testing.allocator, try scope.arena.create(Big));
    }
    // Huge blocks: whole super pages of their own, their last page partly used.
    for ([_]usize{ 2 * KiB * KiB + 5, 5 * KiB * KiB + 100 * KiB }) |size| {
        const memory = (try engine.allocGeneral(.bytes, size, 1, @returnAddress()))[0..size];
        @memset(memory, 7);
        try made.append(testing.allocator, .{ .kind = .bytes, .memory = memory, .mark = 7 });
    }
    random.shuffle(General, made.items);
    for (made.items) |block| {
        for (block.memory) |byte| if (byte != block.mark) return error.SomebodyElseWroteIt;
        engine.freeGeneral(block.memory.ptr, block.memory.len, if (block.kind == .bytes) 1 else 8);
    }
    for (states.items) |state| {
        try testing.expectEqual(@as(u64, 0), state.words[3]);
        scope.arena.destroy(Small, state);
    }
    for (bigs.items) |big| {
        try testing.expectEqual(@as(u64, 0), big.words[big.words.len - 1]);
        scope.arena.destroy(Big, big);
    }
    engine.endTask();
}

test "P1: a system with pages of 64 KiB is asked for whole pages alone, through every kind of block, given back and made again" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.bug_finding }) |config| {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try largePageEngine(&scope, config);
        var prng: std.Random.DefaultPrng = .init(testing.random_seed);
        LargePages.given_back = 0;
        var now: u32 = 1_000;
        for (0..4) |_| {
            engine.setNow(now);
            try churn(&scope, engine, prng.random());
            // An idle turn past the age: what is empty goes.
            now += 10 * heap.decommit_age_ms;
            engine.setNow(now);
            _ = engine.decommitAged(now, heap.decommit_age_ms, std.math.maxInt(usize));
        }
        try testing.expect(LargePages.given_back > 0);
        try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
    }
}

test "P2: an emptied span's page goes back with the last of its spans, and a run's whole pages at once" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try largePageEngine(&scope, heap.Config.production);
    engine.setNow(1_000);
    var bigs: [6 * spans_a_page]*Big = undefined;
    for (&bigs) |*big| big.* = try scope.arena.create(Big);
    // Those of one page, whose spans are beside each other.
    const page = for (bigs) |big| {
        const at = @intFromPtr(big);
        if (at % large_page != 0) continue;
        var there: usize = 0;
        for (bigs) |other| there += @intFromBool(@intFromPtr(other) -% at < large_page);
        if (there == spans_a_page) break at;
    } else return error.NoWholePage;

    LargePages.given_back = 0;
    var now: u32 = 1_000;
    var left: usize = spans_a_page;
    for (bigs) |big| {
        if (@intFromPtr(big) -% page >= large_page) continue;
        scope.arena.destroy(Big, big);
        left -= 1;
        now += 10 * heap.decommit_age_ms;
        engine.setNow(now);
        _ = engine.decommitAged(now, heap.decommit_age_ms, std.math.maxInt(usize));
        try testing.expectEqual(if (left == 0) large_page else 0, LargePages.given_back);
    }

    // Two pages and a half in one run: at least one page is wholly its own.
    const run = try engine.allocGeneral(.bytes, 10 * heap.span_bytes, 1, @returnAddress());
    @memset(run[0 .. 10 * heap.span_bytes], 1);
    LargePages.given_back = 0;
    engine.freeGeneral(run, 10 * heap.span_bytes, 1);
    now += 10 * heap.decommit_age_ms;
    engine.setNow(now);
    _ = engine.decommitAged(now, heap.decommit_age_ms, std.math.maxInt(usize));
    try testing.expect(LargePages.given_back >= large_page);
    // And it is there again.
    const again = try engine.allocGeneral(.bytes, 10 * heap.span_bytes, 1, @returnAddress());
    @memset(again[0 .. 10 * heap.span_bytes], 2);
    engine.freeGeneral(again, 10 * heap.span_bytes, 1);

    for (bigs) |big| if (@intFromPtr(big) -% page >= large_page) scope.arena.destroy(Big, big);
}

test "P3: the bug-finding heap leaves an emptied span that shares its page accessible, and makes another of it" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    scope.arena.poison_freed = true;
    scope.arena.quarantine_freed = true;
    const engine = try largePageEngine(&scope, heap.Config.bug_finding);
    var bigs: [4 * spans_a_page]*Big = undefined;
    for (&bigs) |*big| big.* = try scope.arena.create(Big);
    const kept = bigs[bigs.len - 1];
    kept.words[5] = 5;
    for (bigs[0 .. bigs.len - 1]) |big| scope.arena.destroy(Big, big);
    try testing.expectEqual(@as(usize, 0), engine.stats().objects.spans_retired);
    try testing.expectEqual(@as(u64, 5), kept.words[5]);
    for (bigs[0 .. bigs.len - 1]) |*big| {
        big.* = try scope.arena.create(Big);
        big.*.words[0] = 1;
    }
    try testing.expectEqual(@as(u64, 5), kept.words[5]);
    for (bigs) |big| scope.arena.destroy(Big, big);
    try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
}
