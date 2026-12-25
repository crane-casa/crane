//! An allocator whose memory is what somebody left: every block that it hands
//! out is full of `left`. A decoder that gets its pixels' memory with nothing
//! written to it has to write or clear each byte of it before anybody reads the
//! picture, or a page would read what was in another page's (GitHub #1175).

const std = @import("std");

pub const Used = struct {
    child: std.mem.Allocator,

    pub const left: u8 = 0xc3;

    pub fn allocator(self: *Used) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *Used = @ptrCast(@alignCast(context));
        const memory = self.child.rawAlloc(len, alignment, return_address) orelse return null;
        @memset(memory[0..len], left);
        return memory;
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, return_address: usize) bool {
        const self: *Used = @ptrCast(@alignCast(context));
        if (!self.child.rawResize(memory, alignment, len, return_address)) return false;
        if (len > memory.len) @memset(memory.ptr[memory.len..len], left);
        return true;
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, return_address: usize) ?[*]u8 {
        const self: *Used = @ptrCast(@alignCast(context));
        const moved = self.child.rawRemap(memory, alignment, len, return_address) orelse return null;
        if (len > memory.len) @memset(moved[memory.len..len], left);
        return moved;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        const self: *Used = @ptrCast(@alignCast(context));
        self.child.rawFree(memory, alignment, return_address);
    }
};
