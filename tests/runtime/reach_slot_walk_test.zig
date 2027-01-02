//! What a walk of a Browser's objects costs (GitHub #2661). Each Browser's end walks them, for what is still there: of a page whose objects have gone that is a
//! few among thousands of free places, and each place was asked by itself.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const instruction_count = @import("instruction_count");
const BrowserScope = runtime.BrowserScope;
const heap = runtime.heap;

const no_methods = .{};
const vtable: runtime.VTable = .{ .name = "Walked", .deinit = null, .methods_ptr = &no_methods };

/// Which places of a span have an object, by the words of the heap's map: 32 places each.
const Shape = struct {
    says: []const u8,
    has: *const fn (place: usize, last: usize) bool,

    fn first(place: usize, _: usize) bool {
        return place == 0;
    }
    fn lastOne(place: usize, last: usize) bool {
        return place == last;
    }
    fn firstOfEachWord(place: usize, _: usize) bool {
        return place % 32 == 0;
    }
    fn lastOfEachWord(place: usize, _: usize) bool {
        return place % 32 == 31;
    }
    fn bothSidesOfABorder(place: usize, _: usize) bool {
        return place == 31 or place == 32 or place == 63 or place == 64;
    }
    fn everyOtherWord(place: usize, _: usize) bool {
        return place / 32 % 2 == 1;
    }
    fn allButABorder(place: usize, _: usize) bool {
        return place != 31 and place != 32;
    }
    fn mixed(place: usize, _: usize) bool {
        return (place * 2654435761) >> 7 & 3 == 0;
    }
    fn every(_: usize, _: usize) bool {
        return true;
    }
    fn none(_: usize, _: usize) bool {
        return false;
    }
};

const shapes = [_]Shape{
    .{ .says = "the first place alone", .has = Shape.first },
    .{ .says = "the last place alone", .has = Shape.lastOne },
    .{ .says = "the first place of each word", .has = Shape.firstOfEachWord },
    .{ .says = "the last place of each word", .has = Shape.lastOfEachWord },
    .{ .says = "the places on both sides of a border", .has = Shape.bothSidesOfABorder },
    .{ .says = "full words and empty ones in turn", .has = Shape.everyOtherWord },
    .{ .says = "all but the two at a border", .has = Shape.allButABorder },
    .{ .says = "mixed words", .has = Shape.mixed },
    .{ .says = "every place", .has = Shape.every },
    .{ .says = "no place", .has = Shape.none },
};

test "a walk finds the objects at the first, the last and every border place of a word of the heap's map, in full, empty and mixed words" {
    const places = heap.span_bytes / heap.instance_slot_bytes;
    for (shapes) |shape| {
        errdefer std.debug.print("{s}\n", .{shape.says});
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try scope.heapEngine();
        // Two spans and a half, each place of the first two with an object.
        const made = try testing.allocator.alloc(*runtime.Instance, 2 * places + places / 2);
        defer testing.allocator.free(made);
        for (made) |*instance| instance.* = try scope.slab.alloc(&vtable);
        var expected: std.ArrayList(usize) = .empty;
        defer expected.deinit(testing.allocator);
        for (made) |instance| {
            const address = @intFromPtr(instance);
            if (shape.has(address % heap.span_bytes / heap.instance_slot_bytes, places - 1)) try expected.append(testing.allocator, address) else scope.slab.free(instance);
        }
        defer for (expected.items) |address| scope.slab.free(@ptrFromInt(address));
        // (What was freed rests until the next purge: that is no object either.)
        engine.purge();
        var found: std.ArrayList(usize) = .empty;
        defer found.deinit(testing.allocator);
        var slots = engine.instanceSlots();
        while (slots.next()) |slot| {
            // Within a span from its first place on.
            const address = @intFromPtr(slot);
            if (found.items.len != 0 and found.items[found.items.len - 1] / heap.span_bytes == address / heap.span_bytes) try testing.expect(found.items[found.items.len - 1] < address);
            try found.append(testing.allocator, address);
        }
        for ([_][]usize{ expected.items, found.items }) |list| std.mem.sortUnstable(usize, list, {}, std.sort.asc(usize));
        try testing.expectEqualSlices(usize, expected.items, found.items);
        // The shape was there to be found, at both ends of a span.
        if (shape.has == Shape.every) {
            var ends: [2]usize = .{ 0, 0 };
            for (found.items) |address| for (&ends, [_]usize{ 0, places - 1 }) |*end, place| {
                end.* += @intFromBool(address % heap.span_bytes / heap.instance_slot_bytes == place);
            };
            try testing.expect(ends[0] >= 2 and ends[1] >= 2);
        }
    }
}

fn walkAll(engine: *heap.Engine, found: *usize) void {
    found.* = 0;
    var slots = engine.instanceSlots();
    while (slots.next() != null) found.* += 1;
}

test "a walk of the objects costs little for each place that is free" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try scope.heapEngine();
    const count = 20_000;
    const made = try testing.allocator.alloc(*runtime.Instance, count);
    defer testing.allocator.free(made);
    for (made) |*instance| instance.* = try scope.slab.alloc(&vtable);
    // One is left in each five hundred, so that no span of theirs is empty.
    for (made, 0..) |instance, i| if (i % 500 != 0) scope.slab.free(instance);
    defer for (made, 0..) |instance, i| if (i % 500 == 0) scope.slab.free(instance);
    // The fewest of several walks. macOS counts the kernel's work for the process too: of one and the same walk, 317,000 instructions, 13,000 to 15,000 are
    // more where another program has its turn meanwhile, and 7,000 where a page is touched for the first time, which the first walk does (GitHub #2682).
    var found: usize = 0;
    const each = try instruction_count.perCall(1, 20, walkAll, .{ engine, &found }) / count;
    try testing.expectEqual(count / 500, found);
    errdefer std.debug.print("{d} instructions for each place\n", .{each});
    // (Of a Debug program: 15.8 on macOS, arm64, and 81 when each place was asked by itself. The limit is between the two, with room for another compiler.)
    try testing.expect(each <= instruction_count.budget(24));
}
