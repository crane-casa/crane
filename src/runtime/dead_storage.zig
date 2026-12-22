//! The storage of dead objects of one type, kept for the next ones of it (GitHub #650). A stub: nothing is kept.

const std = @import("std");
const Instance = @import("instance.zig").Instance;
const VTable = @import("instance.zig").VTable;
const SlabAllocator = @import("slab_allocator.zig").SlabAllocator;

pub const DeadStorage = struct {
    pub fn init(_: std.mem.Allocator, _: *SlabAllocator, _: *const VTable) DeadStorage {
        return .{};
    }

    pub fn leastAge(_: *const DeadStorage) u32 {
        return 0;
    }

    pub fn waiting(_: *const DeadStorage) usize {
        return 0;
    }

    pub fn take(_: *DeadStorage, comptime _: type) ?*Instance {
        return null;
    }

    pub fn open(_: *DeadStorage, _: usize) void {}

    pub fn keep(_: *DeadStorage, _: *Instance) bool {
        return false;
    }

    pub fn close(_: *DeadStorage) void {}

    pub fn letGo(_: *DeadStorage) void {}
};
