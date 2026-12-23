//! A DOMRectList's rects, natively (CSSOM View 6's getClientRects steps
//! 2-3; GitHub #309's "traced entries", #511).
//!
//! - A DOMRectList is filled only through its hook (dom.rect_lists), by the
//!   member that makes it: Element.getClientRects with a renderer.
//! - It makes a DOMRect of a rect when it is asked for it, once (GitHub #968).
//! - It never frees a DOMRect: those it made are its wrapper's edges' to keep,
//!   and their own wrappers' to free - FileList's lifetime, as Blink's
//!   DOMRectList traces its `HeapVector<Member<DOMRect>>`.
//!
//! RED before #511 (main c850e01ad): there is no dom.rect_lists, and the
//! DOMRectList kept bare pointers no edge held.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const testing = std.testing;

const World = struct {
    ctx_data: runtime.ContextData,

    fn ctx(self: *World) runtime.Context {
        return &self.ctx_data;
    }
};

fn openWorld() !*World {
    // The hooks this test's objects reach (no Browser here: crane.Process is not started).
    interfaces.process_hooks.startHooksForTest();
    runtime.initializeRuntime(testing.allocator);
    const world = try testing.allocator.create(World);
    world.* = .{ .ctx_data = try runtime.ContextData.init(testing.allocator, .{}) };
    return world;
}

fn closeWorld(world: *World) void {
    world.ctx_data.deinit();
    testing.allocator.destroy(world);
    runtime.deinitializeRuntime();
}

fn isLive(instance: *runtime.Instance, generation: u64) bool {
    return runtime.SlabAllocator.generationOf(instance) == generation and !runtime.instance_lifecycle.isCleanedUp(instance);
}

test "a DOMRectList answers a DOMRect of each rect it was given, the same one each time, and null past its end" {
    const world = try openWorld();
    defer closeWorld(world);
    const list = try interfaces.DOMRectList.init(testing.allocator, world.ctx());
    // An element with no box: the empty list.
    try testing.expectEqual(@as(u32, 0), try interfaces.DOMRectList.get_length(list));
    try testing.expect((try interfaces.DOMRectList.call_item(list, 0)) == null);

    try dom.rect_lists.fill(list, &.{ .{ .x = 1, .y = 2, .width = 3, .height = 4 }, .{ .x = 5, .y = 6, .width = 0, .height = 0 }, .{ .x = 7, .y = 8, .width = 9, .height = 1 } });
    try testing.expectEqual(@as(u32, 3), try interfaces.DOMRectList.get_length(list));
    const b = (try interfaces.DOMRectList.call_item(list, 1)).?;
    defer runtime.Instance.deinit(b);
    const a = (try interfaces.DOMRectList.call_item(list, 0)).?;
    defer runtime.Instance.deinit(a);
    try testing.expect(a != b);
    try testing.expectEqual(a, (try interfaces.DOMRectList.call_item(list, 0)).?);
    try testing.expectEqual(b, (try interfaces.DOMRectList.call_item(list, 1)).?);
    try testing.expect((try interfaces.DOMRectList.call_item(list, 3)) == null);
    try testing.expectEqual(@as(f64, 5), try interfaces.DOMRect.get_x(b));
    try testing.expectEqual(@as(f64, 4), try interfaces.DOMRect.get_height(a));
    const a_generation = runtime.SlabAllocator.generationOf(a);
    const b_generation = runtime.SlabAllocator.generationOf(b);

    // The list's end frees no DOMRect: each is its own wrapper's.
    runtime.Instance.deinit(list);
    try testing.expect(isLive(a, a_generation));
    try testing.expect(isLive(b, b_generation));
}
