//! The arena that a layout works in: `std.heap.ArenaAllocator` for one thread.
//!
//! Zig's own may be used by several threads at once, so each allocation is an atomic
//! add, and a compare-and-swap for what the alignment left over. A layout makes a
//! hundred small lists for one appended row, all on the thread of its document: with
//! these the arena took 13 % of its instructions. Here an allocation is a comparison
//! and an addition.
//!
//! What it has of the other one it does alike: what was allocated last can be made
//! longer and be freed, everything else is freed by `reset` and `deinit`, and a reset
//! that keeps memory keeps it in one piece.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

/// A list with nothing in it and room for `n`, in the memory of `allocator`, an arena.
///
/// (A list that asks for its room has each byte of it written first, in a release build too, for one that reads what nobody wrote to be seen by that: three thousand bytes for the lines of each
/// paragraph. A Debug build, which is where that is looked for, has it here as well.)
pub fn list(comptime T: type, allocator: Allocator, n: usize) Allocator.Error!std.ArrayList(T) {
    if (builtin.mode == .debug) return .initCapacity(allocator, n);
    const memory = allocator.rawAlloc(n * @sizeOf(T), .of(T), @returnAddress()) orelse return error.OutOfMemory;
    return .initBuffer(@as([*]T, @ptrCast(@alignCast(memory)))[0..n]);
}

pub const Arena = struct {
    /// Where its memory comes from.
    child: Allocator,
    /// The address of the first byte that is free, and that behind the last one, in `first`.
    at: usize = 0,
    end: usize = 0,
    /// The newest piece of memory, and through it those before.
    first: ?*Piece = null,

    pub const ResetMode = std.heap.ArenaAllocator.ResetMode;

    /// The head of a piece of `size` bytes, itself among them.
    const Piece = struct {
        next: ?*Piece,
        size: usize,

        fn begins(self: *const Piece) usize {
            return @intFromPtr(self) + @sizeOf(Piece);
        }

        fn bytes(self: *Piece) []align(@alignOf(Piece)) u8 {
            return @as([*]align(@alignOf(Piece)) u8, @ptrCast(self))[0..self.size];
        }
    };

    pub fn init(child: Allocator) Arena {
        return .{ .child = child };
    }

    pub fn deinit(self: *Arena) void {
        self.freeAll();
        self.* = undefined;
    }

    pub fn allocator(self: *Arena) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    /// How many bytes it has, in use or not.
    pub fn queryCapacity(self: *const Arena) usize {
        var out: usize = 0;
        var piece = self.first;
        while (piece) |own| : (piece = own.next) out += own.size - @sizeOf(Piece);
        return out;
    }

    /// Everything that was allocated is freed. Whether it keeps as much memory as `mode` says: if there is none to be had for that, it has none.
    pub fn reset(self: *Arena, mode: ResetMode) bool {
        const first = self.first orelse return true;
        const most = switch (mode) {
            .free_all => 0,
            .retain_capacity => std.math.maxInt(usize),
            .retain_with_limit => |limit| limit,
        };
        if (first.next == null and first.size - @sizeOf(Piece) <= most) {
            // (Who still reads what was in it finds nothing there.)
            if (builtin.mode == .debug) @memset(@as([*]u8, @ptrFromInt(first.begins()))[0 .. self.at - first.begins()], undefined);
            self.at = first.begins();
            return true;
        }
        const kept = @min(self.queryCapacity(), most);
        self.freeAll();
        if (kept == 0) return true;
        self.add(kept) orelse return false;
        return true;
    }

    fn freeAll(self: *Arena) void {
        var piece = self.first;
        while (piece) |own| {
            piece = own.next;
            self.child.rawFree(own.bytes(), .of(Piece), @returnAddress());
        }
        self.first = null;
        self.at = 0;
        self.end = 0;
    }

    /// Another piece, with room for `size` bytes behind its head.
    fn add(self: *Arena, size: usize) ?void {
        const whole = std.math.add(usize, size, @sizeOf(Piece)) catch return null;
        const memory = self.child.rawAlloc(whole, .of(Piece), @returnAddress()) orelse return null;
        const piece: *Piece = @ptrCast(@alignCast(memory));
        piece.* = .{ .next = self.first, .size = whole };
        self.first = piece;
        self.at = piece.begins();
        self.end = @intFromPtr(memory) + whole;
    }

    fn alloc(context: *anyopaque, len: usize, alignment: Alignment, _: usize) ?[*]u8 {
        const self: *Arena = @ptrCast(@alignCast(context));
        const at = alignment.forward(self.at);
        if (at > self.end or len > self.end - at) return self.allocElsewhere(len, alignment);
        self.at = at + len;
        return @ptrFromInt(at);
    }

    /// The same where the newest piece has no room for it: in another one, half as large again as that is.
    noinline fn allocElsewhere(self: *Arena, len: usize, alignment: Alignment) ?[*]u8 {
        const before = if (self.first) |piece| piece.size else 0;
        const least = std.math.add(usize, len, alignment.toByteUnits()) catch return null;
        self.add(@max(least, 64) +| before / 2 * 3) orelse self.add(least) orelse return null;
        const at = alignment.forward(self.at);
        self.at = at + len;
        return @ptrFromInt(at);
    }

    fn resize(context: *anyopaque, memory: []u8, _: Alignment, len: usize, _: usize) bool {
        const self: *Arena = @ptrCast(@alignCast(context));
        const begins = @intFromPtr(memory.ptr);
        // (What is not the last one stays as long as it is, and nobody hears of it if less is asked for.)
        if (begins + memory.len != self.at) return len <= memory.len;
        if (len > self.end - begins) return false;
        self.at = begins + len;
        return true;
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: Alignment, len: usize, address: usize) ?[*]u8 {
        return if (resize(context, memory, alignment, len, address)) memory.ptr else null;
    }

    fn free(context: *anyopaque, memory: []u8, _: Alignment, _: usize) void {
        const self: *Arena = @ptrCast(@alignCast(context));
        const begins = @intFromPtr(memory.ptr);
        if (begins + memory.len == self.at) self.at = begins;
    }
};
