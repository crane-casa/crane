//! `document.createElement` answered from the call's own words, and collections (GitHub #650; engines/v8
//! direct_members.zig `tryAnswerMade`).
//!
//! The call has no bracket, and a bracket's end is where an agent frees what a collection found dead. A page that makes
//! and drops elements in a loop reaches no other safe point before its task ends: did the loop's calls ask nothing at their
//! return, every element of it would stay. So the call at whose return something is owed pays it there.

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
const DeferredTeardown = runtime.gc.DeferredTeardown;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

/// The calls the direct path answered so far.
fn direct() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "direct_member_calls")) return c.value;
    return error.SkipZigTest;
}

test "node650: what a young collection found dead is freed at the next createElement, which is direct all the same" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    const made = 1000;
    var before = try direct();
    try ok(page.realm, std.fmt.comptimePrint("for (let i = 0; i < {d}; i++) document.createElement('p'); 'ok'", .{made}));
    try testing.expect(try direct() - before >= made - 10);
    const live = dom.instance_bridge.entryCount(page.browser);

    ffi.v8_test_Isolate_MinorGC(isolateOf(&page), 2);
    // A collection frees nothing itself.
    try testing.expectEqual(live, dom.instance_bridge.entryCount(page.browser));
    try testing.expect(queue.owed.any());

    before = try direct();
    try ok(page.realm, "globalThis.next = document.createElement('p'); next instanceof HTMLParagraphElement ? 'ok' : 'wrong'");
    try testing.expectEqual(before + 1, try direct());
    try testing.expect(dom.instance_bridge.entryCount(page.browser) <= live - made + 20);
    try testing.expect(!queue.owed.finalizers);

    // Paid once: the next owes nothing.
    before = try direct();
    try ok(page.realm, "globalThis.next = document.createElement('p'); next instanceof HTMLParagraphElement ? 'ok' : 'wrong'");
    try testing.expectEqual(before + 1, try direct());
}

test "node650: an element made directly lives as long as script holds it, and its wrapper with it" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "document.createElement('div'); globalThis.kept = Array.from({ length: 200 }, (_, i) => { const e = document.createElement('div'); if (i % 2) e.mark = i; return e; }); 'ok'");
    const live = dom.instance_bridge.entryCount(page.browser);
    for (0..3) |_| {
        ffi.v8_test_Isolate_MinorGC(isolateOf(&page), 2);
        ffi.v8_Isolate_RequestGarbageCollection(isolateOf(&page));
        try testing.expect(dom.instance_bridge.entryCount(page.browser) >= live - 1);
        try ok(page.realm, "kept.every((e, i) => e.localName === 'div' && e.ownerDocument === document && (i % 2 === 0 || e.mark === i)) ? 'ok' : 'lost'");
    }
    // Held by its tree alone, an unmarked one is wrapped again where it is read.
    try ok(page.realm, "kept.reduce((parent, e) => (parent.appendChild(e), e), document.body); kept = null; 'ok'");
    ffi.v8_test_Isolate_MinorGC(isolateOf(&page), 4);
    ffi.v8_Isolate_RequestGarbageCollection(isolateOf(&page));
    try ok(page.realm, "let n = 0, marked = 0; for (let e = document.body.firstChild; e; e = e.firstChild) { n++; if (e.mark) marked++; } n === 200 && marked === 100 ? 'ok' : n + ' ' + marked");
}

test "node650: what a young collection found dead is freed at the next read that makes a wrapper" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    const made = 1000;
    try ok(page.realm, std.fmt.comptimePrint(
        \\globalThis.box = document.createElement('div');
        \\box.innerHTML = '<p></p>'.repeat(8);
        \\for (let i = 0; i < {d}; i++) document.createElement('p');
        \\globalThis.at = box.firstChild; 'ok'
    , .{made}));
    const live = dom.instance_bridge.entryCount(page.browser);

    ffi.v8_test_Isolate_MinorGC(isolateOf(&page), 2);
    try testing.expectEqual(live, dom.instance_bridge.entryCount(page.browser));
    try testing.expect(queue.owed.any());

    // A node with its wrapper is read, and nothing is paid; the next one is given its wrapper, and what is owed is.
    const entries = queue.probe.binding_entries;
    try ok(page.realm, "box.firstChild === at ? 'ok' : 'another object'");
    try testing.expectEqual(entries, queue.probe.binding_entries);
    try testing.expect(queue.owed.any());
    try ok(page.realm, "at = at.nextSibling; at instanceof HTMLParagraphElement ? 'ok' : 'wrong'");
    try testing.expectEqual(entries + 1, queue.probe.binding_entries);
    try testing.expect(dom.instance_bridge.entryCount(page.browser) <= live - made + 20);
    try testing.expect(!queue.owed.finalizers);

    // Paid: with no bracket again.
    try ok(page.realm, "at = at.nextSibling; at instanceof HTMLParagraphElement ? 'ok' : 'wrong'");
    try testing.expectEqual(entries + 1, queue.probe.binding_entries);
}

test "node650: in a Browser that made an isolated world the page's calls stay direct, and what the world makes and reads is its own" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "document.createElement('p'); document.body.innerHTML = '<p></p>'.repeat(30); globalThis.at = document.body.firstChild; 'ok'");
    // DevTools clients make a world on nearly every page they drive.
    const world = try engine.createWorldRealm(page.realm, &.{ .world = 7, .name = "__node650_world__" });

    var before = try direct();
    const entries = queue.probe.binding_entries;
    try ok(page.realm, "for (let i = 0; i < 20; i++) globalThis.made = document.createElement('p'); made instanceof HTMLParagraphElement ? 'ok' : 'wrong'");
    try testing.expectEqual(before + 20, try direct());
    try ok(page.realm, "for (let i = 0; i < 20; i++) at = at.nextSibling; at instanceof HTMLParagraphElement ? 'ok' : 'wrong'");
    try testing.expectEqual(before + 40, try direct());
    try testing.expectEqual(entries, queue.probe.binding_entries);

    // The world's document is another object: what it makes and reads are its world's wrappers. The element that it makes is the generic
    // callback's; the child that nobody has read there gets that world's wrapper in the direct call (GitHub #2148).
    before = try direct();
    try ok(world, "globalThis.made = document.createElement('p'); globalThis.first = document.body.firstChild; made instanceof HTMLParagraphElement && first instanceof HTMLParagraphElement ? 'ok' : 'wrong'");
    try testing.expectEqual(before + 1, try direct());
    try ok(world, "made.mark = first.mark = 'world'; made.ownerDocument === document && document.body.firstChild === first ? 'ok' : 'not its own'");
    try ok(page.realm, "'mark' in document.body.firstChild ? 'the world shows in the page' : 'ok'");
}
