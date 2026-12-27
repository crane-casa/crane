//! The memory of the C decoders that take no allocator of their caller's
//! ([ruling img171-1]): their malloc, calloc and free (codec_memory.h) are the
//! functions here, and take each block from the allocator of the decode that
//! runs on this thread. So a page's picture is decoded in its Browser's memory
//! and under its limits, and a test sees a block that is left, and fails any
//! one of them.
//!
//! A block says whose it is, so one that is freed when its decode is over, or
//! below another decode, goes back to where it came from.

const std = @import("std");

/// One decode's memory. `begin` before the library is called, `end` after:
///
///     var memory: CodecMemory = .{ .allocator = allocator };
///     memory.begin();
///     defer memory.end();
pub const CodecMemory = struct {
    allocator: std.mem.Allocator,
    /// An allocation failed: what the library answers is no word of the file.
    failed: bool = false,
    /// Whose decode ran on this thread before: one below another leaves the
    /// outer one's as it was.
    outer: ?*CodecMemory = null,
    /// The adapter's own word for where its library is left when there is no
    /// memory (codec_memory.h).
    escape: ?*anyopaque = null,

    pub fn begin(self: *CodecMemory) void {
        self.outer = of_this_call;
        of_this_call = self;
    }

    pub fn end(self: *CodecMemory) void {
        of_this_call = self.outer;
    }
};

// per-thread: a call-stack extent - the memory of the C decoder that runs on this thread's stack now, whose library asks for a block with no word of whose it is; set by `CodecMemory.begin` for the length of one call of it and put back by `end`, and null wherever no decoder runs.
threadlocal var of_this_call: ?*CodecMemory = null;

/// What stands before a block that a library was given.
const Header = struct {
    allocator: std.mem.Allocator,
    /// The allocation: its length, and how far into it the block is.
    len: usize,
    offset: usize,
};

/// malloc's: a block fits any type.
const block_alignment = 16;

/// `size` bytes for a library, the block at a multiple of `alignment`. The
/// allocation is asked for as bytes are, not as what holds pointers, for it is
/// what a page's file says that fills it (the heap's two partitions:
/// kit/brotli's own memory has the reasons), and with `rawAlloc`, which writes
/// nothing to it.
fn allocate(size: usize, alignment: usize) ?*anyopaque {
    const memory = of_this_call orelse return null;
    const taken = add: {
        const with_header = std.math.add(usize, size, @sizeOf(Header) + alignment) catch break :add null;
        const bytes = memory.allocator.rawAlloc(with_header, .@"1", @returnAddress()) orelse break :add null;
        break :add bytes[0..with_header];
    } orelse {
        memory.failed = true;
        return null;
    };
    const start = @intFromPtr(taken.ptr);
    const block = std.mem.alignForward(usize, start + @sizeOf(Header), alignment);
    headerOf(block).* = .{ .allocator = memory.allocator, .len = taken.len, .offset = block - start };
    return @ptrFromInt(block);
}

/// The header of the block at `block`, which is aligned as a header is.
fn headerOf(block: usize) *Header {
    return @ptrFromInt(block - @sizeOf(Header));
}

comptime {
    std.debug.assert(@alignOf(Header) <= block_alignment and @sizeOf(Header) % @alignOf(Header) == 0);
}

export fn crane_codec_malloc(size: usize) callconv(.c) ?*anyopaque {
    return allocate(size, block_alignment);
}

export fn crane_codec_calloc(count: usize, size: usize) callconv(.c) ?*anyopaque {
    const memory = of_this_call orelse return null;
    const total = std.math.mul(usize, count, size) catch {
        memory.failed = true;
        return null;
    };
    const block = allocate(total, block_alignment) orelse return null;
    @memset(@as([*]u8, @ptrCast(block))[0..total], 0);
    return block;
}

/// The bytes that both have stay as they are; without memory the old block does.
export fn crane_codec_realloc(old: ?*anyopaque, size: usize) callconv(.c) ?*anyopaque {
    const block = allocate(size, block_alignment) orelse return null;
    const at = @intFromPtr(old orelse return block);
    const header = headerOf(at);
    const kept = @min(size, header.len - header.offset);
    @memcpy(@as([*]u8, @ptrCast(block))[0..kept], @as([*]const u8, @ptrFromInt(at))[0..kept]);
    crane_codec_free(old);
    return block;
}

export fn crane_codec_free(block: ?*anyopaque) callconv(.c) void {
    const at = @intFromPtr(block orelse return);
    const header = headerOf(at).*;
    const start: [*]u8 = @ptrFromInt(at - header.offset);
    header.allocator.rawFree(start[0..header.len], .@"1", @returnAddress());
}

/// `crane_codec_free`, for a file that an encoder made (image_codecs.h).
export fn crane_codec_give_back(block: ?*anyopaque) callconv(.c) void {
    crane_codec_free(block);
}

export fn crane_codec_escape_to(jump: ?*anyopaque) callconv(.c) void {
    if (of_this_call) |memory| memory.escape = jump;
}

export fn crane_codec_escape() callconv(.c) ?*anyopaque {
    return if (of_this_call) |memory| memory.escape else null;
}

/// An allocator for one decode whose library may be left in the middle of its
/// work: no more than `left` bytes at a time, and whatever is still out at the
/// end is given back by `deinit`.
pub const Bounded = struct {
    child: std.mem.Allocator,
    left: usize,
    /// More was asked for than there was left: the file is at fault.
    exceeded: bool = false,
    /// There was no memory for what was left: the machine is.
    refused: bool = false,
    blocks: std.DoublyLinkedList = .{},

    const Block = struct {
        node: std.DoublyLinkedList.Node = .{},
        len: usize,

        fn all(self: *Block) []align(@alignOf(Block)) u8 {
            return @as([*]align(@alignOf(Block)) u8, @ptrCast(self))[0..self.len];
        }
    };

    pub fn allocator(self: *Bounded) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    pub fn deinit(self: *Bounded) void {
        while (self.blocks.pop()) |node| self.child.rawFree(Block.all(@fieldParentPtr("node", node)), .of(Block), @returnAddress());
        self.* = undefined;
    }

    /// (Of the smallest alignment alone, which is what `allocate` asks for.)
    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *Bounded = @ptrCast(@alignCast(context));
        if (alignment.toByteUnits() > @alignOf(Block)) return null;
        const with_block = std.math.add(usize, len, @sizeOf(Block)) catch std.math.maxInt(usize);
        if (with_block > self.left) {
            self.exceeded = true;
            return null;
        }
        const bytes = self.child.rawAlloc(with_block, .of(Block), return_address) orelse {
            self.refused = true;
            return null;
        };
        self.left -= with_block;
        const block: *Block = @ptrCast(@alignCast(bytes));
        block.* = .{ .len = with_block };
        self.blocks.append(&block.node);
        return bytes + @sizeOf(Block);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(context: *anyopaque, memory: []u8, _: std.mem.Alignment, return_address: usize) void {
        const self: *Bounded = @ptrCast(@alignCast(context));
        const block: *Block = @ptrCast(@alignCast(memory.ptr - @sizeOf(Block)));
        self.blocks.remove(&block.node);
        self.left += block.len;
        self.child.rawFree(block.all(), .of(Block), return_address);
    }
};

const testing = std.testing;

test "a bounded memory gives no more than it has, counts what comes back, and leaves nothing out" {
    var bounded: Bounded = .{ .child = testing.allocator, .left = 1000 };
    const allocator = bounded.allocator();
    const one = allocator.rawAlloc(400, .@"1", 0).?;
    try testing.expect(!bounded.exceeded);
    try testing.expectEqual(null, allocator.rawAlloc(600, .@"1", 0));
    try testing.expect(bounded.exceeded and !bounded.refused);
    const left = bounded.left;
    _ = allocator.rawAlloc(100, .@"1", 0).?;
    allocator.rawFree(one[0..400], .@"1", 0);
    const again = allocator.rawAlloc(left, .@"1", 0).?;
    @memset(again[0..left], 0xff);
    try testing.expectEqual(null, allocator.rawAlloc(std.math.maxInt(usize), .@"1", 0));
    // Two are still out: `testing.allocator` says if they stay.
    bounded.deinit();
    // The machine's own refusal is not the bound's.
    var none: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    var other: Bounded = .{ .child = none.allocator(), .left = 1000 };
    defer other.deinit();
    try testing.expectEqual(null, other.allocator().rawAlloc(10, .@"1", 0));
    try testing.expect(other.refused and !other.exceeded);
}

test "a library's block comes from the decode's allocator, any size and count of them, and zeroed where that is asked" {
    var memory: CodecMemory = .{ .allocator = testing.allocator };
    memory.begin();
    defer memory.end();
    for ([_]usize{ 0, 1, 15, 16, 17, 4096, 100_000 }) |size| {
        const block = crane_codec_malloc(size).?;
        try testing.expect(std.mem.isAligned(@intFromPtr(block), block_alignment));
        @memset(@as([*]u8, @ptrCast(block))[0..size], 0xff);
        crane_codec_free(block);
        const zeroed: [*]u8 = @ptrCast(crane_codec_calloc(size, 3).?);
        try testing.expect(std.mem.allEqual(u8, zeroed[0 .. size * 3], 0));
        crane_codec_free(zeroed);
    }
    crane_codec_free(null);
    const short: [*]u8 = @ptrCast(crane_codec_realloc(null, 3).?);
    short[0..3].* = "abc".*;
    const long: [*]u8 = @ptrCast(crane_codec_realloc(short, 5000).?);
    try testing.expectEqualStrings("abc", long[0..3]);
    const cut: [*]u8 = @ptrCast(crane_codec_realloc(long, 2).?);
    try testing.expectEqualStrings("ab", cut[0..2]);
    try testing.expectEqual(null, crane_codec_realloc(cut, std.math.maxInt(usize)));
    try testing.expect(memory.failed);
    memory.failed = false;
    crane_codec_free(cut);
    try testing.expectEqual(null, crane_codec_calloc(std.math.maxInt(usize), 2));
    try testing.expect(memory.failed);
}

test "a decode below another has its own memory, the outer one's stands after it, and a late free finds its owner" {
    var outer_counts: testing.FailingAllocator = .init(testing.allocator, .{});
    var inner_counts: testing.FailingAllocator = .init(testing.allocator, .{});
    var outer: CodecMemory = .{ .allocator = outer_counts.allocator() };
    var kept: ?*anyopaque = null;
    {
        outer.begin();
        defer outer.end();
        const before = crane_codec_malloc(10).?;
        {
            var inner: CodecMemory = .{ .allocator = inner_counts.allocator() };
            inner.begin();
            defer inner.end();
            kept = crane_codec_malloc(20);
            crane_codec_free(before);
        }
        try testing.expectEqual(@as(usize, 1), outer_counts.deallocations);
        const after = crane_codec_malloc(30).?;
        try testing.expectEqual(@as(usize, 2), outer_counts.allocations);
        crane_codec_free(after);
    }
    // No decode runs: nothing to ask, and what is still out goes home.
    try testing.expectEqual(null, crane_codec_malloc(1));
    crane_codec_free(kept);
    try testing.expectEqual(@as(usize, 1), inner_counts.allocations);
    try testing.expectEqual(@as(usize, 1), inner_counts.deallocations);
    try testing.expectEqual(@as(usize, 2), outer_counts.deallocations);
}

test "an allocation that fails is the decode's to know" {
    var none: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    var memory: CodecMemory = .{ .allocator = none.allocator() };
    memory.begin();
    defer memory.end();
    try testing.expectEqual(null, crane_codec_malloc(64));
    try testing.expect(memory.failed);
}
