//! GitHub #1417: the lists that a page's collections write keep their room while the page works.
//!
//! A full collection writes down each node whose wrapper it found dead (node_wrappers.zig `released`), and the agent has a list of the wrappers
//! that no collection has seen (young_nodes.zig). Both went back to the system behind each collection and were taken again, page by page, in
//! the next, which in a page that keeps its last hundred thousand nodes was as many page faults as all the rest of it. What this file pins:
//! - the next collection writes where the last one wrote;
//! - what a page needs no more goes though it never rests;
//! - a list of the dead of more than half a megabyte goes once they have, and the next is made for as many;
//! - when it rests, all of it goes, and its loop sleeps after that.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const give_up = @import("give_up");
const clock = @import("clock");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const Registry = v8.node_wrappers.Registry;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

fn registryOf(page: *const Page) !*Registry {
    return v8.node_wrappers.registryOf(isolateOf(page)) orelse error.NoRegistry;
}

/// The page makes `count` elements, each in the place of one of its last thousand, and a full collection finds the others.
fn makesAndCollects(page: *Page, count: usize) !void {
    var source: [200]u8 = undefined;
    try ok(page.realm, try std.fmt.bufPrint(&source, "globalThis.kept ??= []; for (let i = 0; i < {d}; i++) kept[i % 1000] = document.createElement('div'); 'ok'", .{count}));
    ffi.v8_Isolate_RequestGarbageCollection(isolateOf(page));
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
    try testing.expectEqual(0, (try registryOf(page)).released.items.len);
}

/// Where the lists are, and how much there is room for.
const Lists = struct {
    released: usize,
    released_room: usize,
    young: usize,
    young_room: usize,

    fn of(page: *const Page) !Lists {
        const registry = try registryOf(page);
        return .{ .released = @intFromPtr(registry.released.items.ptr), .released_room = registry.released.capacity, .young = @intFromPtr(registry.young.first), .young_room = registry.young.room };
    }
};

const many = 20_000;

/// Whether the list of young wrappers is in use: with -Dv8-young-objects=false it stays empty, and has no room to keep.
const young = v8.young_objects.enabled;

test "node650: a collection writes what it finds dead where the one before did" {
    var page = try Page.make();
    defer page.end();
    for (0..3) |_| try makesAndCollects(&page, many);
    const lists = try Lists.of(&page);
    // Two thirds at the least: some of each round's go in a young collection of V8's own.
    try testing.expect(lists.released_room >= many / 3);
    if (young) try testing.expect(lists.young_room >= many / 3);
    for (0..5) |_| {
        try makesAndCollects(&page, many);
        try testing.expectEqual(lists, try Lists.of(&page));
    }
}

test "node650: the room that a page's collections need no more goes though the page never rests" {
    var page = try Page.make();
    defer page.end();
    for (0..3) |_| try makesAndCollects(&page, many);
    try testing.expect((try Lists.of(&page)).released_room >= many / 3);
    // Not behind the first that needs little: the next may be as large as the last.
    try makesAndCollects(&page, 20);
    try testing.expect((try Lists.of(&page)).released_room >= many / 3);
    // counted wait: a round is one more collection that finds twenty dead.
    for (0..60) |_| try makesAndCollects(&page, 20);
    const lists = try Lists.of(&page);
    try testing.expect(lists.released_room < many / 100);
    try testing.expect(lists.young_room < many / 10);
}

test "node650: a long list of the dead goes with them, and the next one is made for as many" {
    var page = try Page.make();
    defer page.end();
    // Three times what half a megabyte has places for.
    const more = 3 * 512 * 1024 / 24;
    for (0..3) |_| {
        try makesAndCollects(&page, more);
        const registry = try registryOf(&page);
        try testing.expect(registry.released.capacity <= 256);
        try testing.expect(registry.released_need >= more / 3);
        // The young wrappers' list is in use whenever the page works, so it stays.
        if (young) try testing.expect(registry.young.room >= more / 3);
    }
}

test "node650: when a page rests its lists have no room, and its loop sleeps" {
    var page = try Page.make();
    defer page.end();
    // counted wait: a round is a page that works and then rests, and the second says that it may do so again.
    for (0..2) |_| {
        for (0..3) |_| try makesAndCollects(&page, many);
        try testing.expect((try Lists.of(&page)).released_room >= many / 3);
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the lists of an agent that rests")) {
            _ = engine.runEngineTasks(page.agent);
            const delay = engine.nextEngineTaskDelay(page.agent) orelse break;
            // (It waits as it is told, and looks every few milliseconds whether V8 has something for it.)
            clock.sleep(@min(delay, 5 * std.time.ns_per_ms));
        } else return error.TheLoopNeverSleeps;
        const lists = try Lists.of(&page);
        try testing.expect(lists.released_room <= many / 100);
        try testing.expect(lists.young_room <= many / 10);
    }
}
