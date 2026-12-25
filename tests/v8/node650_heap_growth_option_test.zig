//! How far V8 lets a heap grow between two full collections has a ceiling that is a V8 BUILD option, `-Dv8-heap-growth-ceiling=<percent>`
//! (src/runtime/engines/v8/heap_growth.zig; declared by engine_build.zig).
//!
//! V8 16.0 takes the limit of a heap from the square root of its allocation speed times its size (src/heap/heap-controller.cc
//! ComputeSqrtLimit), and holds it to four times what lived after the last full collection. V8 15.7 held a heap of the size that Crane
//! allows an agent to 1.75 times. A page that makes much and keeps it for a while comes to the ceiling at once, and held twice the memory
//! with V8 16.0's. The default is Crane's, 200 percent: one constant with its table in heap_growth.zig, and a build can say another. That
//! is what these tests hold:
//!
//!   - one constant decides what a build that does not say gets;
//!   - each value is one flag, spelled as V8 16.0.141.32 spells it;
//!   - what the build was given is what V8 is started with - once, at run time and at snapshot generation alike;
//!   - and a heap has its next full collection before it holds more than that.

const std = @import("std");
const testing = std.testing;
const v8 = @import("v8");
const ffi = v8.ffi;
const loader = v8.snapshot_loader;
const Page = @import("evt657_page.zig").Page;
const ok = @import("evt657_page.zig").ok;

/// How often `needle` occurs in `text`.
fn occurrences(text: []const u8, needle: []const u8) usize {
    var count: usize = 0;
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, text, from, needle)) |at| {
        count += 1;
        from = at + needle.len;
    }
    return count;
}

test "each value of -Dv8-heap-growth-ceiling is one V8 flag, and V8's own ceiling is none" {
    if (!@hasDecl(v8, "heap_growth")) return error.TheAdapterHasNoHeapGrowthOption;
    if (@hasDecl(v8, "heap_growth")) {
        const flagFor = v8.heap_growth.flagFor;
        try testing.expectEqualStrings("", flagFor(null));
        // V8's is a factor, with a point; the build's a whole number of percent.
        try testing.expectEqualStrings(" --sqrt-allocation-limits-max-growing-factor=1.10", flagFor(110));
        try testing.expectEqualStrings(" --sqrt-allocation-limits-max-growing-factor=2.00", flagFor(200));
        try testing.expectEqualStrings(" --sqrt-allocation-limits-max-growing-factor=4.05", flagFor(405));
    }
}

test "how far a heap may grow is one constant, and what the build was given is what V8 starts with, once" {
    if (!@hasDecl(v8, "heap_growth")) return error.TheAdapterHasNoHeapGrowthOption;
    if (@hasDecl(v8, "heap_growth")) {
        const heap_growth = v8.heap_growth;
        // [ruling node650-93]: twice what lives.
        try testing.expectEqual(@as(?u16, 200), heap_growth.default_ceiling);
        try testing.expectEqualStrings(comptime heap_growth.flagFor(heap_growth.requested_ceiling orelse heap_growth.default_ceiling), heap_growth.flag);
        const measurement = loader.measurement_v8_flags;
        for ([_][]const u8{ loader.RUNTIME_V8_FLAGS, loader.SNAPSHOT_V8_FLAGS }) |flags| {
            // The product's part of the set: the measurement flags are last.
            const product = if (measurement.len != 0) flags[0..std.mem.lastIndexOf(u8, flags, measurement).?] else flags;
            try testing.expectEqual(@as(usize, 1), occurrences(product, heap_growth.flag));
            try testing.expectEqual(@as(usize, 1), occurrences(product, "sqrt-allocation-limits"));
            // Before a flag whose effect a test sees (bind621_polymorphic_reads_test.zig): V8 stops at the first that it does not know.
            try testing.expect(std.mem.indexOf(u8, product, heap_growth.flag).? < std.mem.indexOf(u8, product, "--max-valid-polymorphic-map-count").?);
        }
    }
}

/// V8's full collections of the page's agent so far.
fn fullCollections(page: *const Page) u64 {
    var count: u64 = 0;
    var longest: u64 = 0;
    var most: u64 = 0;
    ffi.v8_Debug_FullGCPauses(@ptrCast(@alignCast(page.agent)), &count, &longest, &most);
    return count;
}

/// Keep 4 MB more at a time, until V8 has had a full collection of its own or the page holds `most`: what it holds then, in MB.
fn keepUntilCollected(page: *Page, held: usize, most: usize) !usize {
    const before = fullCollections(page);
    var now = held;
    while (now < most and fullCollections(page) == before) : (now += 4) try ok(page.realm, "keep(4)");
    return now;
}

test "a heap that keeps all that it makes has its next full collection long before it holds four times as much" {
    // (Another build's ceiling is its own.)
    if (@hasDecl(v8, "heap_growth")) if (v8.heap_growth.requested_ceiling != null) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    // 64 arrays of small integers to a megabyte, four bytes each.
    try ok(page.realm, "globalThis.kept = []; globalThis.keep = (mb) => { for (let i = 0; i < mb * 64; i++) kept.push(new Array(4096).fill(i)); return 'ok'; }; 'ok'");
    // V8's first: it begins every heap with a limit of 32 MB. From what it finds alive, which is all, V8 takes the next one.
    const first = try keepUntilCollected(&page, 0, 128);
    try testing.expect(first < 128);
    // Twice that, and V8's young generation above it. (Then V8 marks, and ends that when the heap is half of the limit over it.) With
    // V8's own ceiling the next comes at four times and the same above it, for a page that makes them as fast as this one does.
    const most = 3 * first + 12;
    const second = try keepUntilCollected(&page, first, most);
    errdefer std.debug.print("a full collection with {d} MB kept, and none until {d}\n", .{ first, second });
    try testing.expect(second < most);
}
