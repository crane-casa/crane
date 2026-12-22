//! `document.createElement` answered from the call's own words, and collections (GitHub #650; engines/v8
//! direct_members.zig `tryAnswerMade`).
//!
//! The call has no bracket, and a bracket's end is where an agent frees what a collection found dead. A page that makes
//! and drops elements in a loop reaches no other safe point before its task ends: were the loop's calls all direct, every
//! element of it would stay. So while anything is owed the generic callback answers, once, and pays it.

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

test "node650: what a young collection found dead is freed at the next createElement, which is not direct" {
    var page = try Page.make();
    defer page.end();
    const queue = engine.deferredTeardownOf(page.agent) orelse return error.NoQueue;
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
    try testing.expectEqual(before, try direct());
    try testing.expect(dom.instance_bridge.entryCount(page.browser) <= live - made + 20);
    try testing.expect(!queue.owed.finalizers);

    // Paid: direct again.
    before = try direct();
    try ok(page.realm, "globalThis.next = document.createElement('p'); next instanceof HTMLParagraphElement ? 'ok' : 'wrong'");
    try testing.expectEqual(before + 1, try direct());
}

test "node650: an element made directly lives as long as script holds it, and its wrapper with it" {
    var page = try Page.make();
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
