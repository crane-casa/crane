//! A node's registration of a MutationObserver, whichever of the two goes first (GitHub #650, [ruling node650-56]).
//!
//! DOM 4.3 gives a node a list of its registered observers. Most observers are registered on one node, so an observer's
//! first registration is part of the block it makes when it begins to observe, and every other one is a block of the node's.
//! The node links both kinds alike. So an observer that ends takes its own out of the list of a node that lives, and a
//! node that ends hands an observer that lives its own back, for the next node.
//!
//! A Debug build's heap poisons what it frees (runtime/heap, 0xDD): a list that linked a registration of an observer that
//! is gone, or an observer that reached a node that is gone, reads that.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const loop_settle = @import("loop_settle.zig");
const Fixture = bind621_page.Fixture;

/// The platform object the page's global `name` is, BORROWED.
fn named(fixture: *Fixture, comptime name: []const u8) !*runtime.Instance {
    const realm = try fixture.realm();
    const held = try engine.evaluateClassicScript(realm, .{ .utf8 = name }, "", null, .{ .report = bind621_page.ignoreReport });
    defer held.release();
    return engine.convertToPlatformObject(realm, held.value) orelse error.NotAPlatformObject;
}

/// How many registrations `node` lists.
fn listed(node: *runtime.Instance) usize {
    var entries = dom.instance_bridge.getNodeBase(node).?.registeredObservers();
    var count: usize = 0;
    while (entries.next()) |_| count += 1;
    return count;
}

const Options = @typeInfo(@TypeOf(interfaces.MutationObserver.call_observe)).@"fn".param_types[2].?;
const attributes: @FieldType(Options, "value") = .{ .attributes = true };

test "an observer that ends while its nodes live takes its registrations out of their lists" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const realm = try fixture.realm();
    const first = try named(&fixture, "el");
    const second = try named(&fixture, "span");
    const third = try named(&fixture, "text");
    // One script holds stands between them in the list, so each end takes a link from the middle.
    try fixture.expectOk("globalThis.heard = []; globalThis.kept = new MutationObserver((records) => { for (const r of records) heard.push(r.attributeName); }); kept.observe(el, { attributes: true }); 'ok'");
    for (0..3) |_| {
        var made: [3]*runtime.Instance = undefined;
        for (&made) |*observer| {
            // Never wrapped: its maker's to free, whenever that is.
            observer.* = try interfaces.MutationObserver.init(realm.allocator, realm);
            for ([_]*runtime.Instance{ first, second, third }) |node| try interfaces.MutationObserver.call_observe(observer.*, node, .{ .was_passed = true, .value = attributes });
        }
        try testing.expectEqual(@as(usize, 4), listed(first));
        try testing.expectEqual(@as(usize, 3), listed(second));
        for ([_]usize{ 1, 0, 2 }, [_]usize{ 3, 2, 1 }) |which, left| {
            made[which].releaseIfUnwrapped(runtime.SlabAllocator.generationOf(made[which]));
            try testing.expectEqual(left, listed(first));
            try testing.expectEqual(left - 1, listed(third));
        }
        // The heap gives their blocks out again, written over.
        try fixture.expectOk("for (let i = 0; i < 200; i++) { const o = new MutationObserver(() => {}); o.observe(span, { attributes: true }); o.disconnect(); } 'ok'");
        try testing.expectEqual(@as(usize, 0), listed(second));
        try fixture.expectOk("el.setAttribute('title', 'changed'); 'ok'");
        try loop_settle.settle(fixture.browser);
    }
    try fixture.expectOk("heard.join() === 'title,title,title' ? 'ok' : heard.join()");
}

test "a node that ends while its observer lives hands it its registration back, and the next node takes it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.heard = [];
        \\globalThis.many = Array.from({ length: 5 }, (_, i) => new MutationObserver((records) => { for (const r of records) heard.push(i + r.target.localName); }));
        \\'ok'
    );
    for (0..3) |_| {
        // First on a node that goes, then on two that stay; and one on the node that goes last of all.
        try fixture.expectOk(
            \\(() => {
            \\  const gone = document.createElement('p');
            \\  for (const o of many) { o.disconnect(); o.observe(gone, { attributes: true }); o.observe(el, { attributes: true }); o.observe(span, { attributes: true }); }
            \\})(); 'ok'
        );
        try testing.expectEqual(@as(usize, 5), listed(try named(&fixture, "el")));
        try fixture.collect();
        try loop_settle.settle(fixture.browser);
        try fixture.expectOk("heard.length = 0; el.setAttribute('title', 'a'); span.setAttribute('title', 'a'); 'ok'");
        try loop_settle.settle(fixture.browser);
        try fixture.expectOk("heard.join() === '0div,0span,1div,1span,2div,2span,3div,3span,4div,4span' ? 'ok' : heard.join()");
        // Another node: the place the dead one left is taken again, and disconnect() leaves every list empty.
        try fixture.expectOk("globalThis.next = document.createElement('b'); heard.length = 0; for (const o of many) o.observe(next, { attributes: true }); next.id = 'n'; 'ok'");
        try loop_settle.settle(fixture.browser);
        try fixture.expectOk("heard.join() === '0b,1b,2b,3b,4b' ? 'ok' : heard.join()");
        try fixture.expectOk("for (const o of many) o.disconnect(); 'ok'");
        for ([_]*runtime.Instance{ try named(&fixture, "el"), try named(&fixture, "span"), try named(&fixture, "next") }) |node| try testing.expectEqual(@as(usize, 0), listed(node));
    }
}

test "a page that ends with observers and nodes of every age between them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // Older than its node, younger, and registered on a node that is older with one that is younger after it: the final
    // sweep of a Browser frees nodes and observers in no order.
    try fixture.expectOk(
        \\globalThis.all = [];
        \\for (let i = 0; i < 200; i++) {
        \\  const old = document.createElement('p'), o = new MutationObserver(() => {}), young = document.createElement('b');
        \\  const [first, second] = i % 2 ? [old, young] : [young, old];
        \\  o.observe(first, { attributes: true, subtree: true }); if (i % 3) o.observe(second, { attributes: true }); if (i % 5 === 0) o.observe(el, { childList: true });
        \\  // A record queued and a transient copy, never delivered.
        \\  if (i % 7 === 0) { first.append(document.createElement('i')); first.firstChild.remove(); first.id = 'x'; }
        \\  all.push(i % 4 ? o : first, i % 4 ? first : second);
        \\}
        \\'ok'
    );
}
