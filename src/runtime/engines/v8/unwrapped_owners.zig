//! The objects of a realm that hold values for script (engine.TracedHold) before they have a wrapper (lane rc9): every full
//! collection traces them from here, until the first wrap or their teardown (wrapper_cache.noteUnwrappedTracedOwner).
//!
//! Nearly always there is one, and for the length of a call: `new CustomEvent('x', { detail })` keeps its detail, and the
//! binding links the object once the constructor has returned. So the last one noted is a field here, and only those noted
//! before it that still hold something are in the map: a constructor put a key and took it out again, 280 instructions of
//! its call (GitHub #650).

const std = @import("std");
const runtime = @import("runtime");
const tombstones = @import("webidl").utils.tombstones;
/// Hashed under a seed of its own (infra.address_map).
const address_map = @import("infra").address_map;

pub const UnwrappedOwners = struct {
    last: ?Owner = null,
    others: Others = .empty,
    /// Bounds the tombstones the removals leave in `others`.
    guard: tombstones.TombstoneGuard = .{},
    /// `others` is searched for owners that went without a word (`prune`) once it has this many, then twice what that left:
    /// a net, for an owner's teardown says it goes.
    watermark: usize = least_watermark,

    /// An object and its slab generation when it was noted.
    pub const Owner = struct {
        instance: *runtime.Instance,
        generation: u64,

        fn isGone(self: Owner) bool {
            return runtime.SlabAllocator.generationOf(self.instance) != self.generation or runtime.instance_lifecycle.isCleanupStarted(self.instance);
        }
    };

    const Others = address_map.AddressHashMapUnmanaged(*runtime.Instance, u64);
    const least_watermark = 64;

    pub fn deinit(self: *UnwrappedOwners, allocator: std.mem.Allocator) void {
        self.others.deinit(allocator);
        self.* = .{};
    }

    /// How many there are; one noted again after others may count twice.
    pub inline fn count(self: *const UnwrappedOwners) usize {
        return @intFromBool(self.last != null) + self.others.count();
    }

    /// The generation `instance` was noted with, or null.
    pub inline fn get(self: *const UnwrappedOwners, instance: *runtime.Instance) ?u64 {
        if (self.last) |last| if (last.instance == instance) return last.generation;
        return if (self.others.count() == 0) null else self.others.get(instance);
    }

    /// `instance` holds a value from here. The one noted before it moves over if it still holds one: without memory for
    /// that nothing changed, and `instance` is not noted. `walked`: something walks the realm's records, so `others` may
    /// grow but is not rebuilt in place.
    pub inline fn note(self: *UnwrappedOwners, allocator: std.mem.Allocator, instance: *runtime.Instance, walked: bool) error{OutOfMemory}!void {
        if (self.last) |last| if (last.instance != instance) try self.moveOver(allocator, last, walked);
        self.last = .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) };
    }

    noinline fn moveOver(self: *UnwrappedOwners, allocator: std.mem.Allocator, owner: Owner, walked: bool) error{OutOfMemory}!void {
        if (owner.isGone()) return;
        self.prune();
        if (!walked) self.guard.beforeInsert(&self.others);
        try self.others.put(allocator, owner.instance, owner.generation);
    }

    /// `instance` has a wrapper, which traces what it holds, or holds nothing more.
    pub inline fn remove(self: *UnwrappedOwners, instance: *runtime.Instance) void {
        if (self.last) |last| if (last.instance == instance) {
            self.last = null;
        };
        if (self.others.count() != 0 and self.others.remove(instance)) self.guard.noteRemoval(&self.others);
    }

    fn prune(self: *UnwrappedOwners) void {
        if (self.others.count() < self.watermark) return;
        var it = self.others.iterator();
        while (it.next()) |entry| {
            if (!(Owner{ .instance = entry.key_ptr.*, .generation = entry.value_ptr.* }).isGone()) continue;
            self.others.removeByPtr(entry.key_ptr);
            self.guard.noteRemoval(&self.others);
        }
        self.watermark = @max(least_watermark, self.others.count() *| 2);
    }

    /// Those whose values a collection has to trace: the ones that still stand. Nothing may be noted or removed meanwhile.
    pub fn iterator(self: *const UnwrappedOwners) Iterator {
        return .{ .last = self.last, .others = self.others.iterator() };
    }

    pub const Iterator = struct {
        last: ?Owner,
        others: Others.Iterator,

        pub fn next(self: *Iterator) ?*runtime.Instance {
            if (self.last) |last| {
                self.last = null;
                if (!last.isGone()) return last.instance;
            }
            while (self.others.next()) |entry| {
                const owner: Owner = .{ .instance = entry.key_ptr.*, .generation = entry.value_ptr.* };
                if (!owner.isGone()) return owner.instance;
            }
            return null;
        }
    };
};

// Tests: tests/v8/node650_unwrapped_owners_test.zig, tests/v8/rc10_unwrapped_owner_oom_test.zig.
