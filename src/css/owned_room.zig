//! The memory of a value that is made once, shared by count and freed whole
//! (GitHub #918): a write of a style makes one, and the next write frees it.
//!
//! `WithItems`: a value and its items - a shadow list, a filter - in one block.
//!
//! `Room`: a value that hands out memory while it is made - a calculation's tree
//! (math_values.Expression), a value with var() in it (pending_values.Pending) -
//! and the first bytes it hands out, in one block; more follow only when that is
//! full. std's ArenaAllocator does the same for any owner, with a block of its own
//! for the first byte and, since Zig 0.17, with atomic counters: a tenth of what
//! the parse of `calc(100% - 10px)` took, for a value that one thread makes.
//!
//! `Scratch`: what a parse needs until its value is made, on the stack.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

/// Memory for a `T`, for the caller to write whole: std's `create` fills what it
/// gives first, in every safe build. `destroy` or `Allocator.destroy` frees it.
pub fn create(comptime T: type, allocator: Allocator) Allocator.Error!*T {
    const memory = allocator.rawAlloc(@sizeOf(T), .of(T), @returnAddress()) orelse return error.OutOfMemory;
    return @ptrCast(@alignCast(memory));
}

/// The end of `create`'s memory (`giveBack`).
pub fn destroy(comptime T: type, allocator: Allocator, given: *T) void {
    giveBack(allocator, std.mem.asBytes(given), .of(T));
}

/// Frees `memory`. std's `free` writes a pattern over it first, in every safe
/// build, and the engine's heap writes zeros over that: a freed object is
/// overwritten there whoever frees it, and found so when it is given again
/// (runtime.heap `cacheFree`, `cacheAlloc`). A Debug build, whose tests run on
/// other allocators, does as std does.
pub fn giveBack(allocator: Allocator, memory: []u8, alignment: Alignment) void {
    if (builtin.mode == .debug) @memset(memory, undefined);
    allocator.rawFree(memory, alignment, @returnAddress());
}

/// A `T` and items of its own behind it, one block of memory.
pub fn WithItems(comptime T: type, comptime Item: type) type {
    return struct {
        const start = std.mem.alignForward(usize, @sizeOf(T), @alignOf(Item));
        const alignment: Alignment = .fromByteUnits(@max(@alignOf(T), @alignOf(Item)));

        /// Memory for a `T` and `count` items, for the caller to write.
        pub fn create(allocator: Allocator, count: usize) Allocator.Error!struct { *T, []Item } {
            // std's `create` and `alloc` fill what they give, in every safe build.
            const memory = allocator.rawAlloc(start + count * @sizeOf(Item), alignment, @returnAddress()) orelse return error.OutOfMemory;
            const items: [*]Item = @ptrCast(@alignCast(memory + start));
            return .{ @ptrCast(@alignCast(memory)), items[0..count] };
        }

        /// The items behind `owner`, which has `count` of them.
        pub fn itemsOf(owner: *T, count: usize) []Item {
            const memory: [*]u8 = @ptrCast(owner);
            const items: [*]Item = @ptrCast(@alignCast(memory + start));
            return items[0..count];
        }

        /// The memory of `owner` and its `count` items, whose own were let go.
        pub fn destroy(allocator: Allocator, owner: *T, count: usize) void {
            const memory: [*]u8 = @ptrCast(owner);
            allocator.rawFree(memory[0 .. start + count * @sizeOf(Item)], alignment, @returnAddress());
        }
    };
}

/// What a text gives a declaration that has a `T` already: another, one reference,
/// the caller's; or the one it has, which nobody else has a reference to, with what
/// the text says `written` over it, or the `same` as it was.
///
/// A script that animates writes the last frame's functions with other numbers. To
/// ask for the new value's memory and to give back the old one's was a sixth of such
/// a write of a transform (GitHub #918).
pub fn Over(comptime T: type) type {
    return union(enum) { new: *T, written, same };
}

/// A `T` on the stack for its caller to write before it is read: `undefined`, which a
/// ReleaseSafe build fills with a pattern first, 300 to 800 bytes at each write of a
/// style that a parse needs some of. Runtime safety is off for this declaration only
/// (the user's approval, 2026-11-06, as in interface.zig's supportedByList); what uses
/// the memory keeps every check. A Debug build fills it.
pub fn unfilled(comptime T: type) T {
    @setRuntimeSafety(builtin.mode == .debug);
    return undefined;
}

/// Memory for the lists and texts of one parse: the first `bytes` on the stack,
/// the rest the general allocator's.
pub fn Scratch(comptime bytes: usize) type {
    return struct {
        room: [bytes]u8 align(16),
        first: std.heap.BufferFirstAllocator,

        pub fn init() @This() {
            return unfilled(@This());
        }

        /// Called once; this stays where it is while the allocator is in use.
        pub fn over(self: *@This(), general: Allocator) Allocator {
            self.first = .init(&self.room, general);
            return self.first.allocator();
        }
    };
}

/// Only the last allocation can grow, shrink or be given back; every other byte
/// stays until the owner goes. A list grown in it is grown where it is.
pub const Room = struct {
    backing: Allocator,
    /// The free bytes of the newest block.
    at: usize,
    end: usize,
    /// The bytes of the owner's own block.
    first: usize,
    /// The other blocks, newest first.
    more: ?*Block = null,

    const Block = struct { next: ?*Block, size: usize };

    /// Memory for a `T` with `bytes` of room behind it, and that room, which
    /// the owner keeps in a field and nowhere else (`allocator` names its address).
    pub fn create(comptime T: type, backing: Allocator, bytes: usize) Allocator.Error!struct { *T, Room } {
        comptime std.debug.assert(@alignOf(T) <= @alignOf(usize) * 2);
        const size = @sizeOf(T) + bytes;
        // std's `create` fills what it gives, in every safe build.
        const memory = backing.rawAlloc(size, .of(T), @returnAddress()) orelse return error.OutOfMemory;
        const start = @intFromPtr(memory);
        return .{ @ptrCast(@alignCast(memory)), .{ .backing = backing, .at = start + @sizeOf(T), .end = start + size, .first = size } };
    }

    /// Free `owner`, whose room this is, and all that was allocated in it.
    pub fn destroy(self: Room, comptime T: type, owner: *T) void {
        var next = self.more;
        while (next) |block| {
            next = block.next;
            self.backing.rawFree(bytesOf(block, block.size), .of(Block), @returnAddress());
        }
        self.backing.rawFree(bytesOf(owner, self.first), .of(T), @returnAddress());
    }

    /// Good while the owner is, wherever it stays.
    pub fn allocator(self: *Room) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn bytesOf(pointer: *anyopaque, size: usize) []u8 {
        return @as([*]u8, @ptrCast(pointer))[0..size];
    }

    fn alloc(context: *anyopaque, len: usize, alignment: Alignment, address: usize) ?[*]u8 {
        const self: *Room = @ptrCast(@alignCast(context));
        const start = alignment.forward(self.at);
        if (start > self.end or self.end - start < len) return self.allocInNew(len, alignment, address);
        self.at = start + len;
        return @ptrFromInt(start);
    }

    /// `alloc` in a block of its own, twice the size of the one before it, with
    /// what is left of that one unused.
    noinline fn allocInNew(self: *Room, len: usize, alignment: Alignment, address: usize) ?[*]u8 {
        const before = if (self.more) |block| block.size else self.first;
        const needed = std.math.add(usize, len, @sizeOf(Block) + alignment.toByteUnits()) catch return null;
        const size = @max(needed, before *| 2);
        const memory = self.backing.rawAlloc(size, .of(Block), address) orelse return null;
        const block: *Block = @ptrCast(@alignCast(memory));
        block.* = .{ .next = self.more, .size = size };
        self.more = block;
        self.end = @intFromPtr(memory) + size;
        const start = alignment.forward(@intFromPtr(memory) + @sizeOf(Block));
        self.at = start + len;
        return @ptrFromInt(start);
    }

    fn resize(context: *anyopaque, memory: []u8, _: Alignment, new_len: usize, _: usize) bool {
        const self: *Room = @ptrCast(@alignCast(context));
        const start = @intFromPtr(memory.ptr);
        if (start + memory.len != self.at) return new_len <= memory.len;
        if (new_len > self.end - start) return false;
        self.at = start + new_len;
        return true;
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, address: usize) ?[*]u8 {
        return if (resize(context, memory, alignment, new_len, address)) memory.ptr else null;
    }

    fn free(context: *anyopaque, memory: []u8, _: Alignment, _: usize) void {
        const self: *Room = @ptrCast(@alignCast(context));
        const start = @intFromPtr(memory.ptr);
        if (start + memory.len == self.at) self.at = start;
    }
};

const testing = std.testing;

const Owner = struct {
    room: Room,
    count: u32 = 0,

    fn create(backing: Allocator, bytes: usize) Allocator.Error!*Owner {
        const self, const room = try Room.create(Owner, backing, bytes);
        self.* = .{ .room = room };
        return self;
    }

    fn destroy(self: *Owner) void {
        self.room.destroy(Owner, self);
    }
};

test "a value and its items are one block, whatever their alignments are" {
    const Listed = struct { count: u8 };
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    inline for (.{ u8, u32, u128 }) |Item| {
        const Block = WithItems(Listed, Item);
        for (0..4) |count| {
            const before = counting.allocations;
            const owner, const items = try Block.create(counting.allocator(), count);
            owner.* = .{ .count = 7 };
            for (items, 0..) |*item, i| item.* = @intCast(i);
            try testing.expectEqual(@as(u8, 7), owner.count);
            for (items, 0..) |item, i| try testing.expectEqual(@as(Item, @intCast(i)), item);
            try testing.expectEqual(before + 1, counting.allocations);
            Block.destroy(counting.allocator(), owner, count);
        }
    }
}

test "what fits on the stack asks for no memory" {
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    var scratch: Scratch(64) = .init();
    const allocator = scratch.over(counting.allocator());
    const text = try allocator.dupe(u8, "blur(4px)");
    defer allocator.free(text);
    try testing.expectEqual(@as(usize, 0), counting.allocations);
    const more = try allocator.dupe(u8, &@as([200]u8, @splat('x')));
    defer allocator.free(more);
    try testing.expectEqual(@as(usize, 1), counting.allocations);
    try testing.expectEqualStrings("blur(4px)", text);
}

test "an owner and what fits in its room are one block, and the rest follows in others" {
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    const owner = try Owner.create(counting.allocator(), 256);
    defer owner.destroy();
    const room = owner.room.allocator();
    const numbers = try room.alloc(u64, 8);
    for (numbers, 0..) |*number, i| number.* = i;
    const byte = try room.create(u8);
    byte.* = 7;
    const wide = try room.create(u128);
    wide.* = 9;
    try testing.expectEqual(@as(usize, 1), counting.allocations);
    // Past it: a block of its own, for what comes after too.
    const many = try room.alloc(u32, 100);
    @memset(many, 3);
    const after = try room.alloc(u8, 40);
    @memset(after, 4);
    try testing.expectEqual(@as(usize, 2), counting.allocations);
    for (numbers, 0..) |number, i| try testing.expectEqual(i, number);
    try testing.expect(byte.* == 7 and wide.* == 9 and many[99] == 3);
    _ = &owner.count;
}

test "a list that grows in a room grows where it is, and gives back what it does not use" {
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    const owner = try Owner.create(counting.allocator(), 1024);
    defer owner.destroy();
    const room = owner.room.allocator();
    var list: std.ArrayList(u32) = .empty;
    try list.append(room, 0);
    const start = list.items.ptr;
    for (1..100) |i| try list.append(room, @intCast(i));
    try testing.expectEqual(start, list.items.ptr);
    const free_after = blk: {
        const own = try list.toOwnedSlice(room);
        try testing.expectEqual(@as(usize, 100), own.len);
        try testing.expectEqual(start, own.ptr);
        break :blk owner.room.at;
    };
    try testing.expectEqual(@intFromPtr(start) + 100 * @sizeOf(u32), free_after);
    // Whatever is not the last stays: a shorter one is let be, a longer one moves.
    const first = try room.alloc(u8, 10);
    const second = try room.alloc(u8, 10);
    try testing.expect(room.resize(first, 5));
    try testing.expect(!room.resize(first, 20));
    room.free(second);
    try testing.expectEqual(second.ptr, (try room.alloc(u8, 3)).ptr);
    try testing.expectEqual(@as(usize, 1), counting.allocations);
}

test "a room without memory leaves nothing behind" {
    const Steps = struct {
        fn run(backing: Allocator) !void {
            const owner = try Owner.create(backing, 32);
            defer owner.destroy();
            const room = owner.room.allocator();
            for (1..8) |i| {
                const text = try room.alloc(u8, i * 40);
                @memset(text, 'x');
            }
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Steps.run, .{});
}
