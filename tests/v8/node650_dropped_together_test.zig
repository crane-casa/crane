//! GitHub #650: the nodes of the wrappers a young collection drops are asked
//! together, at its end.
//!
//! A page that makes and drops elements has a hundred thousand of their
//! wrappers dropped by one young collection. V8 names them one at a time, and
//! each was asked on the spot whether its wrapper's reference is the last hold
//! of its tree - every node's lines read from memory, one node after the other -
//! and each that waits for the agent's safe point went to a list that grew as it
//! went: it copied itself a dozen times, and each block it got and gave back was
//! written over by Zig's fill. 24 bytes a node were written as 200.
//!
//! The collection says how many it dropped, so now the slots go to a list of
//! their own, one block; the nodes are read ahead of their turn, and the list of
//! those that wait is asked for once, for as many as there are.
//!
//! What this file pins:
//! - how often a collection asks for memory for its dead, whatever their number;
//! - that none is lost where there are more of them than the last collection
//!   had, or no memory for the list of them.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const Registry = v8.node_wrappers.Registry;
const DeferredTeardown = runtime.gc.DeferredTeardown;

/// The agent's allocator, which counts how often it is asked for a block or for a longer one, and can refuse.
const Counting = struct {
    beneath: std.mem.Allocator,
    asked: usize = 0,
    refuse: bool = false,

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn of(context: *anyopaque) *Counting {
        return @ptrCast(@alignCast(context));
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        of(context).asked += 1;
        if (of(context).refuse) return null;
        return of(context).beneath.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        of(context).asked += 1;
        if (of(context).refuse) return false;
        return of(context).beneath.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        of(context).asked += 1;
        if (of(context).refuse) return null;
        return of(context).beneath.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        of(context).beneath.rawFree(memory, alignment, ret_addr);
    }
};

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

fn registryOf(page: *const Page) !*Registry {
    return v8.node_wrappers.registryOf(isolateOf(page)) orelse error.NoRegistry;
}

/// One young collection, and no safe point after it: what it left to one is recorded when this returns.
fn young(page: *const Page) !void {
    const before = ffi.v8_Debug_MinorGCCount(isolateOf(page));
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 1);
    try testing.expect(ffi.v8_Debug_MinorGCCount(isolateOf(page)) >= before + 1);
}

/// The agent's safe point, and its queue emptied as an idle turn of the event loop empties it.
fn safePoint(page: *const Page) void {
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
    while (ffi.v8_Platform_PumpMessageLoop(isolateOf(page))) {}
    engine.deferredTeardownOf(page.agent).?.drainAll();
}

/// How many `meter`s wait for the safe point.
fn metersThatWait(registry: *const Registry) usize {
    var count: usize = 0;
    for (registry.released.items) |released| {
        if (std.mem.eql(u8, released.instance.vtable.name, "HTMLMeterElement")) count += 1;
    }
    return count;
}

test "node650: a young collection asks for memory for its dead wrappers' nodes twice, however many they are" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.make = (n) => { for (let i = 0; i < n; i++) document.createElement('meter'); return 'ok'; }; make(10)");
    const registry = try registryOf(&page);
    var counting: Counting = .{ .beneath = registry.allocator };
    registry.allocator = counting.allocator();
    defer registry.allocator = counting.beneath;
    // The first collection learns how many there are.
    for ([_]usize{ 1500, 1500, 1500 }, 0..) |many, round| {
        var script: [32]u8 = undefined;
        try ok(page.realm, try std.fmt.bufPrint(&script, "make({d})", .{many}));
        counting.asked = 0;
        try young(&page);
        // A register or two may still name the last ones a loop made.
        try testing.expect(metersThatWait(registry) >= many - 25);
        if (round != 0) try testing.expect(counting.asked <= 2);
        safePoint(&page);
        try testing.expectEqual(@as(usize, 0), registry.released.items.len);
    }
}

test "node650: none of a young collection's dead wrappers is lost where there are more of them than there were, or no memory for a list of them" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm,
        \\globalThis.make = (n) => { for (let i = 0; i < n; i++) document.createElement('meter'); return 'ok'; };
        \\globalThis.list = document.createElement('ul');
        \\for (let i = 0; i < 400; i++) list.appendChild(document.createElement('li'));
        \\make(10)
    );
    const registry = try registryOf(&page);
    try young(&page);
    safePoint(&page);
    // Ten, then two thousand.
    try ok(page.realm, "make(2000)");
    try young(&page);
    try testing.expect(metersThatWait(registry) >= 1975);
    safePoint(&page);

    // Without memory: what only counts goes in place all the same, and what waits has the room the list kept.
    const list = dom.instance_bridge.getNodeBase(try page_mod.platformObject(page.realm, "list")).?;
    try ok(page.realm, "let n = 0; for (let at = list.firstChild; at; at = at.nextSibling) n++; for (let i = 0; i < 40; i++) document.createElement('meter'); n === 400 ? 'ok' : 'read ' + n");
    var counting: Counting = .{ .beneath = registry.allocator, .refuse = true };
    registry.allocator = counting.allocator();
    const lost = registry.lost_releases;
    young(&page) catch |err| {
        registry.allocator = counting.beneath;
        return err;
    };
    registry.allocator = counting.beneath;
    try testing.expectEqual(lost, registry.lost_releases);
    try testing.expect(metersThatWait(registry) >= 15);
    var child = list.firstChild();
    var wrapped: u32 = 0;
    while (child) |item| : (child = item.next_sibling) {
        if (!item.wrapper.isEmpty()) wrapped += 1;
    }
    try testing.expect(wrapped <= 25);
    try testing.expectEqual(1 + wrapped, list.subtree_holds);
    try dom.refcount.verifyTree(list);
    safePoint(&page);
    try dom.refcount.verifyTree(list);
}
