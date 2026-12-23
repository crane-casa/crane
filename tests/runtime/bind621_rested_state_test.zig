//! Lane bind621 (GitHub #621): what an object that is no node leaves reads as a freed block does, whatever its State's size.
//!
//! The State's block is written over as it goes to rest (SlabAllocator.restObject): up to 256 bytes of it in line, and from 128 on in two
//! halves that overlap. Every byte of it, and none beside it.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const heap = runtime.heap;
const SlabAllocator = runtime.SlabAllocator;

const no_methods = .{};
const written = 0x5555_5555_5555_5555;

/// Of objects made one after another, whose States are of `count` words, one goes to rest.
fn rest(comptime count: usize, config: heap.Config) !void {
    const State = struct { words: [count]u64 };
    const vtable: *const runtime.VTable = comptime &.{ .name = "Bind621Rested", .deinit = null, .methods_ptr = &no_methods, .state_size = @sizeOf(State), .state_align = @alignOf(State) };
    var scope = runtime.BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try scope.heapEngine();
    engine.configureForTest(config);
    engine.checks = .report;

    var all: [9]*runtime.Instance = undefined;
    for (&all) |*instance| {
        instance.* = try scope.slab.allocWithState(vtable, State);
        const state: *State = @ptrCast(@alignCast(instance.*.state));
        state.words = @splat(written);
        try testing.expectEqual(null, instance.*.engineWord().*);
    }
    const one = all[4];
    const words = &@as(*const State, @ptrCast(@alignCast(one.state))).words;
    const block = SlabAllocator.restObject(one, engine, vtable);
    const left: u64 = if (config.fill == .zero) 0 else 0xdddd_dddd_dddd_dddd;
    for (words) |word| try testing.expectEqual(left, word);
    for (all, 0..) |instance, at| if (at != 4) {
        for (@as(*const State, @ptrCast(@alignCast(instance.state))).words) |word| try testing.expectEqual(written, word);
        try testing.expectEqual(null, instance.engineWord().*);
    };

    SlabAllocator.endObjectRest(one, vtable, block);
    for (all, 0..) |instance, at| if (at != 4) SlabAllocator.markTornDown(instance);
    SlabAllocator.freeTornDownObjects(&all);
    try testing.expectEqual(null, engine.takeViolation());
}

test "a State that goes to rest is written over whole, and nothing beside it" {
    inline for ([_]usize{ 1, 2, 7, 13, 14, 15, 16, 17, 21, 24, 27, 28, 29, 30, 31, 32, 33, 45, 62, 64, 100 }) |count| {
        errdefer std.debug.print("a State of {d} words\n", .{count});
        for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| try rest(count, config);
    }
}
