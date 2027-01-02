//! src/base/sorting.zig, the sorts every module of src/ uses (GitHub #302): the
//! standard library's answers at every length, with no buffer filled for a short
//! list.
const builtin = @import("builtin");
const std = @import("std");
const instruction_count = @import("instruction_count");
const sorting = @import("sorting");
const testing = std.testing;

/// An item whose `index` says where it was, among many with the same `key`.
const Item = struct {
    key: u8,
    index: usize,

    fn byKey(_: void, a: Item, b: Item) bool {
        return a.key < b.key;
    }

    /// The order a stable sort by key gives, as a total order: any sort reaches it.
    fn byKeyThenIndex(_: void, a: Item, b: Item) bool {
        if (a.key != b.key) return a.key < b.key;
        return a.index < b.index;
    }
};

/// How the keys of a list start out.
const Shape = enum { random, ascending, descending, equal };

fn fill(items: []Item, shape: Shape, random: std.Random) void {
    for (items, 0..) |*item, i| item.* = .{ .index = i, .key = switch (shape) {
        .random => random.uintLessThan(u8, 6),
        .ascending => @intCast(i / 3),
        .descending => @intCast((items.len - i) / 3),
        .equal => 1,
    } };
}

/// Lengths on either side of both bounds, and of the standard sorts' own small
/// cases.
const lengths = [_]usize{ 0, 1, 2, 3, 4, 5, 8, 9, 23, 24, 25, 26, 31, 32, 33, 34, 64, 100, 513, 700 };

test "stable gives a stable sort's one answer at every length" {
    var prng = std.Random.DefaultPrng.init(0x302);
    var items: [700]Item = undefined;
    var expected: [700]Item = undefined;
    for (lengths) |len| for (std.enums.values(Shape)) |shape| for (0..4) |_| {
        fill(items[0..len], shape, prng.random());
        @memcpy(expected[0..len], items[0..len]);
        std.sort.heap(Item, expected[0..len], {}, Item.byKeyThenIndex);
        sorting.stable(Item, items[0..len], {}, Item.byKey);
        try testing.expectEqualSlices(Item, expected[0..len], items[0..len]);
    };
}

/// An item of `bytes`, whose first half is its key and whose second one where it was; what it has beside them goes with it.
fn Sized(comptime bytes: usize) type {
    const Part = if (bytes < 8) u16 else u32;
    const beside = bytes - 2 * @sizeOf(Part);
    return extern struct {
        key: Part,
        index: Part,
        rest: [beside]u8,

        const Self = @This();

        fn of(key: usize, index: usize) Self {
            return .{ .key = @intCast(key), .index = @intCast(index), .rest = @splat(@truncate(index)) };
        }

        fn byKey(compared: *usize, a: Self, b: Self) bool {
            compared.* += 1;
            return a.key < b.key;
        }
    };
}

test "stable has equal items in their order whatever their size, in lists that have no room beside them, with no more than two comparisons where a merge has one" {
    var prng = std.Random.DefaultPrng.init(0x2005);
    const random = prng.random();
    inline for (.{ 4, 8, 12, 16, 20, 24, 32, 40, 48, 56, 200, 1024, 2048 }) |bytes| {
        const One = Sized(bytes);
        comptime std.debug.assert(@sizeOf(One) == bytes);
        const items = try testing.allocator.alloc(One, if (bytes > 256) 700 else 5000);
        defer testing.allocator.free(items);
        for ([_]usize{ 33, 40, 65, 255, 257, 700, 5000 }) |len| for (std.enums.values(Shape)) |shape| {
            errdefer std.debug.print("{d} items of {d} bytes, {t}\n", .{ len, bytes, shape });
            if (len > items.len) continue;
            const list = items[0..len];
            for (list, 0..) |*item, i| item.* = .of(switch (shape) {
                .random => random.uintLessThan(usize, 60),
                .ascending => i / 3,
                .descending => (len - i) / 3,
                .equal => 1,
            }, i);
            var compared: usize = 0;
            sorting.stable(One, list, &compared, One.byKey);
            for (list[1..], list[0 .. len - 1]) |*item, *before| {
                try testing.expect(before.key < item.key or before.key == item.key and before.index < item.index);
            }
            for (list) |*item| for (item.rest) |byte| try testing.expectEqual(@as(u8, @truncate(item.index)), byte);
            // (A Debug build asks each comparison the other way around too where it says yes: `less`.)
            try testing.expect(compared <= 4 * len * (std.math.log2_int_ceil(usize, len) + 1));
        };
    }
}

test "unstable gives std.mem.sortUnstable's answer at every length, equal items included" {
    var prng = std.Random.DefaultPrng.init(0x303);
    var items: [700]Item = undefined;
    var expected: [700]Item = undefined;
    for (lengths) |len| for (std.enums.values(Shape)) |shape| for (0..4) |_| {
        fill(items[0..len], shape, prng.random());
        @memcpy(expected[0..len], items[0..len]);
        std.mem.sortUnstable(Item, expected[0..len], {}, Item.byKey);
        sorting.unstable(Item, items[0..len], {}, Item.byKey);
        try testing.expectEqualSlices(Item, expected[0..len], items[0..len]);
    };
}

test "unstableContext sorts whatever its context holds, between its two places" {
    const Columns = struct {
        keys: []u8,
        indexes: []usize,

        pub fn lessThan(self: @This(), a: usize, b: usize) bool {
            return self.keys[a] < self.keys[b];
        }

        pub fn swap(self: @This(), a: usize, b: usize) void {
            std.mem.swap(u8, &self.keys[a], &self.keys[b]);
            std.mem.swap(usize, &self.indexes[a], &self.indexes[b]);
        }
    };
    var prng = std.Random.DefaultPrng.init(0x304);
    const random = prng.random();
    for (lengths) |len| {
        var keys: [702]u8 = undefined;
        var indexes: [702]usize = undefined;
        var before: [702]u8 = undefined;
        for (keys[0 .. len + 2], indexes[0 .. len + 2], before[0 .. len + 2], 0..) |*key, *index, *was, i| {
            key.* = random.uintLessThan(u8, 200);
            was.* = key.*;
            index.* = i;
        }
        // The first and the last place are not the sort's.
        sorting.unstableContext(1, len + 1, Columns{ .keys = keys[0 .. len + 2], .indexes = indexes[0 .. len + 2] });
        try testing.expectEqual(before[0], keys[0]);
        try testing.expectEqual(before[len + 1], keys[len + 1]);
        try testing.expect(std.sort.isSorted(u8, keys[1 .. len + 1], {}, std.sort.asc(u8)));
        for (keys[0 .. len + 2], indexes[0 .. len + 2]) |key, index| try testing.expectEqual(before[index], key);
    }
}

test "both sort at compile time, short lists and long" {
    comptime {
        @setEvalBranchQuota(100_000);
        var short = [_]u8{ 3, 1, 2 };
        sorting.stable(u8, &short, {}, std.sort.asc(u8));
        std.debug.assert(std.mem.eql(u8, &short, &.{ 1, 2, 3 }));
        var long: [40]u8 = undefined;
        for (&long, 0..) |*item, i| item.* = 40 - i;
        sorting.stable(u8, &long, {}, std.sort.asc(u8));
        std.debug.assert(std.sort.isSorted(u8, &long, {}, std.sort.asc(u8)));
        std.mem.reverse(u8, &long);
        sorting.unstable(u8, &long, {}, std.sort.asc(u8));
        std.debug.assert(std.sort.isSorted(u8, &long, {}, std.sort.asc(u8)));
    }
}

/// An item the size a cookie is, where the standard sort's buffer is 100 KB.
const Large = struct {
    key: u64,
    rest: [24]u64 = @splat(0),

    fn less(_: void, a: Large, b: Large) bool {
        return a.key < b.key;
    }
};

/// What std.mem.sort's buffer of these costs a safe build before it sorts.
fn fillBuffer() void {
    var cache: [512]Large = undefined;
    std.mem.doNotOptimizeAway(&cache);
}

fn sortStandard(items: []Large) void {
    items[0].key += 2;
    std.mem.sort(Large, items, {}, Large.less);
}

fn sortStable(items: []Large) void {
    items[0].key += 2;
    sorting.stable(Large, items, {}, Large.less);
}

fn sortUnstable(items: []Large) void {
    items[0].key += 2;
    sorting.unstable(Large, items, {}, Large.less);
}

test "a short list of large items is sorted without filling a buffer" {
    // Two counts side by side: under ThreadSanitizer each load and store of the
    // sort counts its check with it, and the C library's fill has none.
    if (builtin.sanitize_thread) return error.SkipZigTest;
    const buffer = try instruction_count.perCall(50, 3, fillBuffer, .{});
    if (buffer < 3_000) {
        std.debug.print("SKIPPED: this host fills {d} KB in {d} instructions (a string instruction, x86's rep stosb): a count cannot see the fill\n", .{ 512 * @sizeOf(Large) / 1024, buffer });
        return error.SkipZigTest;
    }
    // Two items that change places each time.
    var items = [_]Large{ .{ .key = 0 }, .{ .key = 1 } };
    // The standard sort, for as long as it fills one: when it no longer does,
    // Crane's own sorts have lost their reason.
    try testing.expect(try instruction_count.perCall(50, 3, sortStandard, .{&items}) >= buffer);
    try testing.expect(try instruction_count.perCall(50, 3, sortStable, .{&items}) * 4 < buffer);
    try testing.expect(try instruction_count.perCall(50, 3, sortUnstable, .{&items}) * 4 < buffer);
}

/// An item for 512 of which the standard sort's buffer is 1 MB.
const Huge = struct {
    key: u64,
    rest: [255]u64 = @splat(0),

    /// Keeps in `deepest` how far down the stack a comparison began.
    fn less(deepest: *usize, a: Huge, b: Huge) bool {
        deepest.* = @min(deepest.*, @frameAddress());
        return a.key < b.key;
    }
};

/// The bytes of stack between a sort's caller and its comparisons: its buffer, and the frames.
noinline fn stackBelow(items: []Huge) usize {
    const here = @frameAddress();
    var deepest: usize = here;
    sorting.stable(Huge, items, &deepest, Huge.less);
    return here - deepest;
}

test "a long list of large items is sorted without a buffer for 512 of them (GitHub #2005)" {
    const items = try testing.allocator.alloc(Huge, 40);
    defer testing.allocator.free(items);
    for (items, 0..) |*item, i| item.* = .{ .key = 1000 - i };
    const stack = stackBelow(items);
    errdefer std.debug.print("{d} bytes of stack\n", .{stack});
    try testing.expect(stack > 0);
    try testing.expect(stack < 64 * 1024);
}
