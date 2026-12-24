//! Lane node650 (GitHub #650): a wrapper its cache holds strongly - an
//! observer from its first observe to its disconnect - has a strong handle in
//! a place of its isolate's that its record names (v8_wrapper.cpp
//! StrongWrappers). It was a node of a hash map: a malloc, two look-ups and a
//! free for each observe and disconnect.
//!
//! Pinned here: what is held survives a full collection and is collected
//! after its hold; places are reused, and given back with the last hold; and
//! the record's own stamp, whose word the place's number takes, is back when
//! the hold ends. How much a hold costs is the instruction pair's to say
//! (observers.resize-construct).
//!
//! An observer that has no anchor yet (young_objects.zig) is held by the weak
//! handle it has or gets then, which is made strong: node650_young_objects_test.zig.
//! The pages here give each its anchor from the start.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");
const settled_from_the_start = @import("settled_from_the_start.zig");

const Cell = v8.wrapper_cache_mod.Cell;

const Strong = struct { held: u64, places: u64 };

fn strong() Strong {
    var places: u64 = 0;
    const held = ffi.v8_test_WrapperCells_Strong(ffi.v8_Isolate_GetCurrent().?, &places);
    return .{ .held = held, .places = places };
}

/// The cache's record of `globalThis[name]`'s wrapper: a traced record's
/// handle is its own address (`Cell.handle`).
fn cellOf(page: *fixture.Page, name: []const u8) !*Cell {
    const instance = try fixture.platformObject(page.realm, name);
    const cache: *v8.wrapper_cache_mod.WrapperCache = @ptrCast(@alignCast(page.realm.getV8WrapperCacheStorage().?));
    const handle = cache.get(instance) orelse return error.NoWrapper;
    const cell: *Cell = @ptrCast(@alignCast(handle));
    try testing.expect(cell.instance == instance);
    try testing.expect(!cell.bits.boxed and !cell.bits.weak_handle);
    return cell;
}

test "node650: observers are held while they observe, their places are reused, and the last hold gives them back" {
    var page = try fixture.Page.make();
    defer page.end();
    settled_from_the_start.from(page.realm);
    const before = strong();
    try fixture.ok(page.realm,
        \\globalThis.refs = [];
        \\globalThis.make = (n) => {
        \\  for (let i = 0; i < n; i++) {
        \\    const o = new ResizeObserver(() => {});
        \\    o.observe(document.body);
        \\    refs.push(new WeakRef(o));
        \\  }
        \\};
        \\make(300);
        \\'ok'
    );
    const all = strong();
    try testing.expectEqual(before.held + 300, all.held);
    try fixture.ok(page.realm, "TestUtils.gc(); TestUtils.gc(); 'ok'");
    // Every one of them is alive: nothing but its observing keeps it.
    try fixture.expect(page.realm, "String(refs.filter((r) => r.deref()).length)", "300");
    // Every third one stops; as many new ones take their places.
    try fixture.ok(page.realm, "refs.forEach((r, i) => { if (i % 3 === 0) r.deref().disconnect(); }); refs = refs.filter((_, i) => i % 3 !== 0); 'ok'");
    try testing.expectEqual(before.held + 200, strong().held);
    try testing.expectEqual(all.places, strong().places);
    try fixture.ok(page.realm, "make(100); 'ok'");
    try testing.expectEqual(before.held + 300, strong().held);
    try testing.expectEqual(all.places, strong().places);
    try fixture.ok(page.realm, "TestUtils.gc(); TestUtils.gc(); 'ok'");
    try fixture.expect(page.realm, "String(refs.filter((r) => r.deref()).length)", "300");
    // All stop, the last first.
    try fixture.ok(page.realm, "refs.reverse().forEach((r) => r.deref().disconnect()); 'ok'");
    try testing.expectEqual(before.held, strong().held);
    if (before.held == 0) try testing.expectEqual(@as(u64, 0), strong().places);
    try fixture.ok(page.realm, "TestUtils.gc(); TestUtils.gc(); 'ok'");
    try fixture.expect(page.realm, "String(refs.filter((r) => r.deref()).length)", "0");
}

test "node650: one observer that starts and stops a thousand times takes one place" {
    var page = try fixture.Page.make();
    defer page.end();
    settled_from_the_start.from(page.realm);
    try fixture.ok(page.realm, "globalThis.o = new ResizeObserver(() => {}); o.observe(document.body); 'ok'");
    const one = strong();
    try fixture.ok(page.realm, "for (let i = 0; i < 1000; i++) { o.disconnect(); o.observe(document.body); } 'ok'");
    try testing.expectEqual(one.held, strong().held);
    try testing.expectEqual(one.places, strong().places);
    try fixture.ok(page.realm, "o.disconnect(); 'ok'");
}

test "node650: a record's stamp waits in its handle's place and is back when the hold ends" {
    var page = try fixture.Page.make();
    defer page.end();
    settled_from_the_start.from(page.realm);
    try fixture.ok(page.realm, "globalThis.o = new ResizeObserver(() => {}); globalThis.p = new ResizeObserver(() => {}); 'ok'");
    const first = try cellOf(&page, "o");
    const second = try cellOf(&page, "p");
    first.fresh = 0;
    second.fresh = 1;
    try fixture.ok(page.realm, "o.observe(document.body); p.observe(document.body); 'ok'");
    try testing.expect(first.bits.strong and second.bits.strong);
    // Two records held at once name two places, whatever their stamps were.
    try testing.expect(first.fresh != second.fresh);
    try fixture.ok(page.realm, "o.disconnect(); 'ok'");
    try testing.expectEqual(@as(u32, 0), first.fresh);
    // The other's hold stands: a collection keeps it with nothing else that does.
    try fixture.ok(page.realm, "globalThis.ref = new WeakRef(p); delete globalThis.p; 'ok'");
    try fixture.ok(page.realm, "TestUtils.gc(); TestUtils.gc(); 'ok'");
    try fixture.expect(page.realm, "ref.deref().disconnect(); 'ended'", "ended");
    try testing.expectEqual(@as(u32, 1), second.fresh);
    second.fresh = 0;
}
