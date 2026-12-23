//! The objects that hold values for script before they have a wrapper (src/runtime/engines/v8/unwrapped_owners.zig;
//! GitHub #650): the last one noted is a field, those before it that still hold one are in a map.
//!
//! What this file pins:
//! - one object after another, each linked before the next is made, asks for no memory;
//! - each that was noted and still stands is given to the collection, whatever came after it, and is found and taken out
//!   wherever it is; one that is gone is not, though nobody said so;
//! - without memory to move the one before over, nothing changed: the new one is not noted, and the other still is.
//! In a page, what a constructor keeps: tests/html/node650_plain_construct_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const UnwrappedOwners = v8.wrapper_cache_mod.UnwrappedOwners;
const Instance = runtime.Instance;

const State = struct { word: u64 = 0 };
const no_methods = .{};
const vtable: runtime.VTable = .{
    .name = "Node650Owner",
    .deinit = null,
    .methods_ptr = &no_methods,
    .state_size = @sizeOf(State),
    .state_align = @alignOf(State),
};

const Case = struct {
    scope: runtime.BrowserScope,
    owners: UnwrappedOwners = .{},

    fn start(self: *Case) void {
        self.* = .{ .scope = runtime.BrowserScope.init(testing.allocator) };
    }

    fn end(self: *Case) void {
        self.owners.deinit(testing.allocator);
        self.scope.deinit();
    }

    fn make(self: *Case) !*Instance {
        return self.scope.slab.allocWithState(&vtable, State);
    }

    fn traced(self: *Case, instance: *Instance) usize {
        var times: usize = 0;
        var it = self.owners.iterator();
        while (it.next()) |one| times += @intFromBool(one == instance);
        return times;
    }
};

test "one after another, each let go before the next, asks for no memory" {
    var case: Case = undefined;
    case.start();
    defer case.end();
    for (0..200) |_| {
        const one = try case.make();
        defer case.scope.slab.free(one);
        try case.owners.note(testing.failing_allocator, one, false);
        try testing.expectEqual(@as(usize, 1), case.owners.count());
        try testing.expectEqual(@as(usize, 1), case.traced(one));
        try testing.expectEqual(runtime.SlabAllocator.generationOf(one), case.owners.get(one).?);
        case.owners.remove(one);
        try testing.expectEqual(@as(usize, 0), case.owners.count());
        try testing.expectEqual(@as(?u64, null), case.owners.get(one));
    }
}

test "every one noted that still stands is traced, and is found and taken out wherever it is" {
    var case: Case = undefined;
    case.start();
    defer case.end();
    var made: [100]*Instance = undefined;
    for (&made) |*one| {
        one.* = try case.make();
        try case.owners.note(testing.allocator, one.*, false);
    }
    try testing.expectEqual(@as(usize, 100), case.owners.count());
    for (made) |one| {
        try testing.expectEqual(@as(usize, 1), case.traced(one));
        try testing.expect(case.owners.get(one) != null);
    }
    // Every third goes without a word: its storage may be another's by the next collection.
    for (made, 0..) |one, i| if (i % 3 == 0) case.scope.slab.free(one);
    for (made, 0..) |one, i| if (i % 3 != 0) try testing.expectEqual(@as(usize, 1), case.traced(one));
    var it = case.owners.iterator();
    while (it.next()) |one| for (made, 0..) |dead, i| if (i % 3 == 0) try testing.expect(one != dead);
    // The first, one in the middle and the last are taken out alike, and the rest stay.
    for ([_]usize{ 1, 50, 98 }) |i| {
        case.owners.remove(made[i]);
        try testing.expectEqual(@as(?u64, null), case.owners.get(made[i]));
        try testing.expectEqual(@as(usize, 0), case.traced(made[i]));
    }
    for (made, 0..) |one, i| if (i % 3 != 0 and i != 1 and i != 50 and i != 98) try testing.expectEqual(@as(usize, 1), case.traced(one));
    // One noted again after others is one still, and one removal ends it.
    try case.owners.note(testing.allocator, made[2], false);
    try testing.expect(case.traced(made[2]) >= 1);
    case.owners.remove(made[2]);
    try testing.expectEqual(@as(usize, 0), case.traced(made[2]));
    // Those that went are let go of once there are many, by whoever is noted next.
    const others = case.owners.others.count();
    for (0..200) |_| {
        const one = try case.make();
        try case.owners.note(testing.allocator, one, false);
        case.scope.slab.free(one);
    }
    try testing.expect(case.owners.others.count() <= others);
    for (made, 0..) |one, i| if (i % 3 != 0) case.scope.slab.free(one);
}

test "without memory for the one before, the next is not noted and the other still is" {
    var case: Case = undefined;
    case.start();
    defer case.end();
    const first = try case.make();
    defer case.scope.slab.free(first);
    const second = try case.make();
    defer case.scope.slab.free(second);
    try case.owners.note(testing.failing_allocator, first, false);
    try testing.expectError(error.OutOfMemory, case.owners.note(testing.failing_allocator, second, false));
    try testing.expectEqual(@as(usize, 1), case.traced(first));
    try testing.expectEqual(@as(usize, 0), case.traced(second));
    try testing.expectEqual(@as(?u64, null), case.owners.get(second));
    // One that is gone needs no room.
    const gone = try case.make();
    case.owners.remove(first);
    try case.owners.note(testing.failing_allocator, gone, false);
    case.scope.slab.free(gone);
    try case.owners.note(testing.failing_allocator, second, false);
    try testing.expectEqual(@as(usize, 1), case.traced(second));
    case.owners.remove(second);
}
