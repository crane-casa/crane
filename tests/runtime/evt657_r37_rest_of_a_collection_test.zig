//! Lane evt657 round 37 (GitHub #947): the dead of one collection that end right before the next one's leave their storage too.
//!
//! What a collection finds dead ends in slices of half a millisecond between a page's calls, and what those had no time for ends at
//! the first safe point after the next collection, right before that one's own dead (v8_wrapper.cpp drainFinalizers, "THE BOUND").
//! Each leaves its storage to the page's next objects of its kind (runtime.DeadStorage, runtime.DeadObjectStorage); but the opening
//! for the next collection's gave the heap back all that waited, what had come a moment before among it: where the slices end
//! little, as in a Debug build or beside other programs, the page asked the heap for nearly every object.
//!
//! The safe points are made by hand here, with no clock in them.

const std = @import("std");
const runtime = @import("runtime");
const testing = std.testing;
const SlabAllocator = runtime.SlabAllocator;
const heap = runtime.heap;

const Words = struct {
    pub const counted_node = true;
    pub const heap_kind: heap.NodeKind = .element;
    words: [14]u64 = @splat(0),
};
const Node = struct {
    const State = struct { _embedded: Words };
    const Storage = runtime.DeadStorage;
    const vtable: runtime.VTable = .{ .name = "Evt657Rest", .deinit = null, .methods_ptr = &.{}, .counted = &runtime.lifetime.node, .state_size = @sizeOf(State), .state_align = @alignOf(State) };
    const free = SlabAllocator.freeTornDown;

    fn open(storage: *Storage, dead: usize) void {
        storage.openFor(dead, dead);
    }
};
const Object = struct {
    const State = struct { words: [20]u64 = @splat(0) };
    const Storage = runtime.DeadObjectStorage;
    const vtable: runtime.VTable = .{ .name = "Evt657RestObject", .deinit = null, .methods_ptr = &.{}, .state_size = @sizeOf(State), .state_align = @alignOf(State) };
    const free = SlabAllocator.freeTornDownObjects;

    fn open(storage: *Storage, dead: usize) void {
        storage.open(dead);
    }
};

const many = 8000;

fn Page(comptime Kind: type) type {
    return struct {
        const Self = @This();
        scope: runtime.BrowserScope,
        storage: Kind.Storage,

        fn start(self: *Self, config: heap.Config) !void {
            self.scope = .init(testing.allocator);
            errdefer self.scope.deinit();
            (try self.scope.heapEngine()).configureForTest(config);
            self.storage = .init(testing.allocator, &self.scope.slab, &Kind.vtable);
        }

        fn end(self: *Self) !void {
            self.storage.letGo();
            const live = self.scope.slab.stats().currently_allocated;
            self.scope.deinit();
            try testing.expectEqual(@as(usize, 0), live);
        }

        /// The page makes `into`: how many were written where a dead one was.
        fn make(self: *Self, into: []*runtime.Instance) !usize {
            var again: usize = 0;
            for (into) |*inst| {
                if (self.storage.take(Kind.State)) |taken| {
                    inst.* = taken;
                    again += 1;
                } else inst.* = try self.scope.slab.allocWithState(&Kind.vtable, Kind.State);
                const state: *Kind.State = @ptrCast(@alignCast(inst.*.state));
                try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(state), 0) and SlabAllocator.generationOf(inst.*) != SlabAllocator.dead_generation);
                @memset(std.mem.asBytes(state), 0x5a);
            }
            return again;
        }

        /// A slice ends `dead`: how many left their storage here.
        fn endThem(self: *Self, dead: []const *runtime.Instance) usize {
            var kept: usize = 0;
            for (dead) |inst| {
                SlabAllocator.markTornDown(inst);
                if (self.storage.keep(inst)) kept += 1 else Kind.free(&.{inst});
            }
            self.storage.close();
            return kept;
        }
    };
}

test "evt657 r37: what is left of a collection's dead when the next one's begin to end is written again" {
    inline for (.{ Node, Object }) |Kind| for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var page: Page(Kind) = undefined;
        try page.start(config);
        var ended = false;
        defer if (!ended) page.end() catch {};
        var first: [many]*runtime.Instance = undefined;
        var second: [many]*runtime.Instance = undefined;
        var third: [many]*runtime.Instance = undefined;
        // The newest, which are never issued, and those that fill no run.
        const young = page.storage.leastAge() + Kind.Storage.run_length;
        try testing.expectEqual(@as(usize, 0), try page.make(&first));
        // The first collection: its safe point ends some of its dead, and the page goes on.
        Kind.open(&page.storage, many);
        try testing.expectEqual(@as(usize, 3000), page.endThem(first[0..3000]));
        try testing.expect(try page.make(&second) >= 3000 - young);
        // The safe point after the next one: first the rest of the first one's dead, then some of its own.
        page.storage.openMore();
        try testing.expectEqual(@as(usize, 5000), page.endThem(first[3000..]));
        Kind.open(&page.storage, many);
        try testing.expectEqual(@as(usize, 100), page.endThem(second[0..100]));
        // What the page makes next is written where those were, and the newest are not among them.
        const again = try page.make(&third);
        errdefer std.debug.print("{s}: {d} of {d} written again\n", .{ Kind.vtable.name, again, many });
        try testing.expect(again >= 5100 - young);
        for (second[0..100]) |newest| for (third[0..again]) |made| try testing.expect(newest != made);
        Kind.open(&page.storage, 2 * many);
        _ = page.endThem(second[100..]);
        page.storage.openMore();
        _ = page.endThem(&third);
        ended = true;
        try page.end();
    };
}

test "evt657 r37: slices that leave a page's storage nothing leave the count of what it made" {
    var page: Page(Node) = undefined;
    try page.start(heap.Config.production);
    var ended = false;
    defer if (!ended) page.end() catch {};
    var busy: Node.Storage.Busy = .{};
    page.storage.busy = &busy;
    var made: [many]*runtime.Instance = undefined;
    // The dead of a collection before end a few at a time while the page makes these, and none was the page's.
    for (0..4) |quarter| {
        _ = try page.make(made[quarter * many / 4 ..][0 .. many / 4]);
        busy.openMore();
        if (quarter < 3) busy.closeForNow() else busy.close();
    }
    // The next collection finds all of them dead: as many stay as it made.
    busy.openFor(many, many);
    try testing.expectEqual(@as(usize, many), page.endThem(&made));
    ended = true;
    try page.end();
}

test "evt657 r37: what a page did not take of the dead before goes back to the heap once it made as few in three periods" {
    inline for (.{ Node, Object }) |Kind| {
        var page: Page(Kind) = undefined;
        try page.start(heap.Config.production);
        var ended = false;
        defer if (!ended) page.end() catch {};
        var first: [many]*runtime.Instance = undefined;
        var second: [1200]*runtime.Instance = undefined;
        _ = try page.make(&first);
        Kind.open(&page.storage, many);
        try testing.expectEqual(@as(usize, many - 500), page.endThem(first[0 .. many - 500]));
        try testing.expectEqual(@as(usize, many - 500), page.storage.waiting());
        // It makes few from here: most of what waits is what it did not take.
        try testing.expectEqual(@as(usize, second.len), try page.make(&second));
        page.storage.openMore();
        try testing.expectEqual(@as(usize, 500), page.endThem(first[many - 500 ..]));
        // (It made as many as wait only two collections ago: they stay for it.)
        for (0..2) |_| {
            Kind.open(&page.storage, second.len);
            _ = page.endThem(&second);
            try testing.expect(page.storage.waiting() >= many - 500);
            try testing.expectEqual(@as(usize, second.len), try page.make(&second));
        }
        Kind.open(&page.storage, second.len);
        _ = page.endThem(&second);
        try testing.expect(page.storage.waiting() <= second.len + page.storage.leastAge() + 2 * Kind.Storage.run_length);
        ended = true;
        try page.end();
    }
}
