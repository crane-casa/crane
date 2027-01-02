//! GitHub #1417: a node's wrapper has no handle of V8's until a collection finds it alive (engines/v8/young_nodes.zig).
//!
//! Until then its anchor has the object's address, and the node's slot leads there. V8 moves objects and lets go of them in its
//! collections, so each of those has to say in time where the object is, or that it is dead. What this file pins:
//! - a wrapper that is dropped young never had a handle, and one that lives gets one, from the first collection that finds it alive;
//! - a wrapper that the page keeps is made in one step as well, though no dead one has left it an anchor;
//! - what V8 marks beside the page's script it links itself, where a thread of its own may see it before it is whole;
//! - what script put on a wrapper outlives every collection while its node is in a tree, and an unchanged one is let go of;
//! - a wrapper that nothing reaches goes young with all that script put on it, when it alone holds its node;
//! - whatever native code does with a young wrapper - a keep, a listener, the end of its node or of its realm, a second world - it is what
//!   it is, and one that has ended reaches no node;
//! - a wrapper that a native algorithm makes in the middle of a collection's business is as good as any;
//! - a wrapper takes the place in V8's table that the last one of its anchor had: a page that makes and drops nodes needs no more places
//!   than it has nodes at once, though no full collection ever comes;
//! - a walk of thousands of steps, chosen by a seed, over all that a page can do to nodes and their wrappers, through young and full
//!   collections and the marking between them, in several agents at once.
//!
//! (An element of a class that the page wrote: tests/html/node650_own_classes_test.zig. No such class runs in the page of this file, whose agent has
//! no host of HTML's behind it.)
//!
//! A Debug build has a weak handle of V8's beside each young wrapper, and compares V8's answer with the adapter's own at every young
//! collection. So every test here fails, and names the place, when a V8 moves an object or lets go of one without the adapter's noticing.

const std = @import("std");
const poisoning = @import("root").poisoning;
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const v8 = @import("v8");
const ffi = v8.ffi;
const layout = v8.v8_layout;
const test_process = @import("test_process.zig");
const page_mod = @import("evt657_page.zig");
const every_allocation = @import("every_allocation.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const DeferredTeardown = runtime.gc.DeferredTeardown;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    std.debug.print("the adapter reports no counter named {s}\n", .{name});
    return error.CounterMissing;
}

/// The object that `source` gives, which script holds.
fn instanceOf(page: *const Page, source: []const u8) !*runtime.Instance {
    const held = try engine.evaluateClassicScript(page.realm, .{ .utf8 = source }, "", null, .{ .report = unreported, .host = null });
    defer held.release();
    return engine.convertToPlatformObject(page.realm, held.value) orelse error.NotAPlatformObject;
}

fn unreported(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

/// One young collection, and no safe point after it.
fn young(page: *const Page) !void {
    const before = try counter("full_gc_count");
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 1);
    try testing.expectEqual(before, try counter("full_gc_count"));
}

fn full(page: *const Page) void {
    ffi.v8_test_Isolate_CollectWithoutDrain(isolateOf(page));
}

fn safePoint(page: *const Page) void {
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
}

/// Nodes of every kind whose wrapper is a copy.
const kinds = [_][]const u8{
    "document.createElement('div')",
    "document.createElement('input')",
    "document.createTextNode('t')",
    "document.createComment('c')",
    "document.createDocumentFragment()",
    "document.createElementNS('http://www.w3.org/2000/svg', 'g')",
    "document.createAttribute('a')",
    "document.createElement('template').content",
    "document.createElement('p').cloneNode()",
};

test "node650: a node's wrapper that is dropped young never had a handle, and one that lives gets it once, from the collection that finds it alive" {
    if (!v8.young_objects.enabled) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    for (kinds) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        var source: [512]u8 = undefined;
        // The first of an interface in a realm is made the long way, and the first after a full collection has a new anchor.
        try ok(page.realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < 400; i++) {s}.nodeType; globalThis.kept = null; 'ok'", .{make}));
        try young(&page);
        try young(&page);
        safePoint(&page);
        const before = try counter("node_wrapper_handles");
        const wraps = try counter("plain_node_wraps");
        try ok(page.realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < 300; i++) {s}.nodeType; 'ok'", .{make}));
        try testing.expect(try counter("plain_node_wraps") >= wraps + 300);
        try young(&page);
        try young(&page);
        // The last few a loop made may be named by a register still.
        const dropped = try counter("node_wrapper_handles") - before;
        errdefer std.debug.print("{d} handles for 300 that were dropped\n", .{dropped});
        try testing.expect(dropped <= 8);

        const kept_before = try counter("node_wrapper_handles");
        try ok(page.realm, try std.fmt.bufPrint(&source, "globalThis.kept = Array.from({{ length: 100 }}, () => {s}); globalThis.first = kept[0]; 'ok'", .{make}));
        try testing.expect(try counter("node_wrapper_handles") - kept_before <= 8);
        try young(&page);
        const lived = try counter("node_wrapper_handles") - kept_before;
        errdefer std.debug.print("{d} handles for 100 that were kept\n", .{lived});
        try testing.expect(lived >= 100 and lived <= 216);
        try young(&page);
        full(&page);
        try young(&page);
        full(&page);
        try testing.expectEqual(lived, try counter("node_wrapper_handles") - kept_before);
        try ok(page.realm, "first === kept[0] && new Set(kept).size === 100 && kept.every((n) => n.nodeType === first.nodeType && n.nodeName === first.nodeName) ? 'ok' : 'they are others now'");
        try ok(page.realm, "kept = null; first = null; 'ok'");
        full(&page);
        safePoint(&page);
    }
}

test "node650: the wrappers of nodes that a page keeps are made in one step each, as those of nodes that it drops: their anchors are made ahead of them, many at once" {
    if (!v8.young_objects.enabled) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    for (kinds ++ .{"new Text('t')"}) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        var source: [512]u8 = undefined;
        // The first of an interface in a realm is made the long way.
        try ok(page.realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < 400; i++) {s}.nodeType; globalThis.kept = []; 'ok'", .{make}));
        // No dropped wrapper has left an anchor.
        full(&page);
        safePoint(&page);
        const before = try counter("node_wraps_by_calls");
        const made = try counter("node_anchors_made");
        try ok(page.realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < 1000; i++) kept.push({s}); 'ok'", .{make}));
        const by_calls = try counter("node_wraps_by_calls") - before;
        errdefer std.debug.print("{d} of 1000 were made by calls of V8's\n", .{by_calls});
        // One for each time that the anchors have run out, and when V8's block for new objects has no room for one more. (Two of these
        // nodes come with another, which has a wrapper too.)
        try testing.expect(by_calls <= 100);
        // No more anchors are made ahead than a few.
        const anchors = try counter("node_anchors_made") - made;
        errdefer std.debug.print("{d} anchors\n", .{anchors});
        try testing.expect(anchors >= 1000 and anchors <= 2 * 1000 + 100);
        try young(&page);
        try ok(page.realm, "new Set(kept).size === 1000 && kept.every((n) => n.nodeName === kept[0].nodeName) ? 'ok' : 'they are others now'");
        full(&page);
        try ok(page.realm, "kept.every((n) => n.nodeName === kept[0].nodeName) ? 'ok' : 'they are others now'");
    }
}

test "node650: the wrappers of nodes that a page keeps are made in one step each while V8 marks, too, and live through that collection and the next" {
    if (!v8.young_objects.enabled) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    // (V8's marking has work left while a round runs.)
    try ok(page.realm, "globalThis.ballast = Array.from({ length: 200000 }, (_, i) => ({ i })); for (let i = 0; i < 400; i++) document.createElement('p').nodeType; 'ok'");
    var marked: usize = 0;
    for (0..6) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        full(&page);
        // Some that dropped wrappers have left, or none.
        if (round % 2 == 1) {
            try ok(page.realm, "for (let i = 0; i < 50; i++) document.createElement('b').nodeType; 'ok'");
            try young(&page);
        }
        safePoint(&page);
        try testing.expect(ffi.v8_test_Isolate_StartIncrementalMarking(isolateOf(&page)));
        const before = try counter("node_wraps_by_calls");
        try ok(page.realm, "globalThis.kept = Array.from({ length: 1000 }, (_, i) => { const p = document.createElement('p'); p.id = 'k' + i; return p; }); 'ok'");
        const by_calls = try counter("node_wraps_by_calls") - before;
        errdefer std.debug.print("{d} of 1000 were made by calls of V8's\n", .{by_calls});
        try testing.expect(by_calls <= 100);
        // (V8 may have ended it by itself.)
        marked += @intFromBool(ffi.v8_test_Isolate_CppHeapIsMarking(isolateOf(&page)));
        for (0..2) |_| {
            full(&page);
            try ok(page.realm, "kept.every((p, i) => p.id === 'k' + i && p.localName === 'p') ? 'ok' : 'lost'");
            // And what comes next takes nothing of theirs.
            try ok(page.realm, "globalThis.more = Array.from({ length: 300 }, (_, i) => { const b = document.createElement('b'); b.id = 'm' + i; return b; }); 'ok'");
            try young(&page);
            try ok(page.realm, "more.every((b, i) => b.id === 'm' + i && b.localName === 'b') && kept.every((p, i) => p.id === 'k' + i && p.localName === 'p') ? 'ok' : 'lost'");
        }
    }
    if (marked == 0) return error.Inconclusive;
}

test "node650: the anchors of nodes that are made one after another lie one after another as well, for a collection reads both in one order" {
    if (!v8.young_objects.enabled) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        // No dropped wrapper has left an anchor: they are made ahead.
        full(&page);
        safePoint(&page);
        try ok(page.realm, "globalThis.root = document.createElement('div'); globalThis.kept = Array.from({ length: 1000 }, () => root.appendChild(document.createElement('p'))); 'ok'");
        const root = dom.instance_bridge.getNodeBase(try instanceOf(&page, "root")) orelse return error.NotANode;
        var before: usize = 0;
        var in_order: usize = 0;
        var node = root.firstChild();
        while (node) |at| : (node = at.next_sibling) {
            var seen: ffi.NodeWrapperProbe = undefined;
            ffi.v8_test_NodeWrapper_Probe(isolateOf(&page), @ptrCast(runtime.lifetime.slotOf(at)), &seen);
            const anchor = @intFromPtr(seen.anchor orelse return error.NoAnchor);
            // The next one of the C++ heap, or the one behind it.
            if (anchor > before and anchor - before <= 2 * 32) in_order += 1;
            before = anchor;
        }
        errdefer std.debug.print("{d} of 1000 have their anchor behind that of the node before\n", .{in_order});
        try testing.expect(in_order >= 900);
    }
}

test "node650: while V8 marks it links the object of a construct call with its node itself, for a thread that marks may come to that object as soon as something leads to it" {
    if (!v8.young_objects.enabled) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.ballast = Array.from({ length: 200000 }, (_, i) => ({ i })); 'ok'");
    var marked: usize = 0;
    for (0..4) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        // Dropped wrappers have left anchors enough for all that follow.
        try ok(page.realm, "for (let i = 0; i < 1000; i++) document.createElement('b').nodeType; 'ok'");
        try young(&page);
        safePoint(&page);
        const calm = try counter("node_wraps_by_calls");
        try ok(page.realm, "for (let i = 0; i < 100; i++) { new Text('t').data; new Comment('c').data; } 'ok'");
        try testing.expect(try counter("node_wraps_by_calls") - calm <= 8);
        try testing.expect(ffi.v8_test_Isolate_StartIncrementalMarking(isolateOf(&page)));
        const before = try counter("node_wraps_by_calls");
        try ok(page.realm, "globalThis.kept = []; for (let i = 0; i < 100; i++) kept.push(new Text('t' + i), new Comment('c' + i)); 'ok'");
        const by_calls = try counter("node_wraps_by_calls") - before;
        // (V8 may have ended it by itself.)
        if (ffi.v8_test_Isolate_CppHeapIsMarking(isolateOf(&page))) {
            marked += 1;
            errdefer std.debug.print("{d} of 200 were linked by V8\n", .{by_calls});
            try testing.expect(by_calls >= 200);
        }
        full(&page);
        try ok(page.realm, "kept.every((n, i) => n.data === (i % 2 ? 'c' : 't') + (i >> 1)) ? 'ok' : 'lost'");
    }
    if (marked == 0) return error.Inconclusive;
}

test "node650: what script put on a node's wrapper stays while the node is in a tree, and a wrapper that nobody changed goes" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm,
        \\const put = {
        \\  property: [(n) => { n.mark = { m: 1 }; }, (n) => n.mark.m === 1],
        \\  symbol: [(n) => { n[Symbol.for('s')] = 2; }, (n) => n[Symbol.for('s')] === 2],
        \\  element: [(n) => { n[3] = 'three'; }, (n) => n[3] === 'three'],
        \\  prototype: [(n) => { Object.setPrototypeOf(n, Object.create(Object.getPrototypeOf(n), { mine: { value: 4 } })); }, (n) => n.mine === 4],
        \\  accessor: [(n) => { Object.defineProperty(n, 'five', { get: () => 5 }); }, (n) => n.five === 5],
        \\  frozen: [(n) => { Object.freeze(n); }, (n) => Object.isFrozen(n)],
        \\  key: [(n) => { keys.set(n, 6); }, (n) => keys.get(n) === 6],
        \\  member: [(n) => { members.add(n); }, (n) => members.has(n)],
        \\};
        \\globalThis.keys = new WeakMap(); globalThis.members = new WeakSet(); globalThis.put = put; globalThis.names = Object.keys(put);
        \\globalThis.root = document.createElement('div'); 'ok'
    );
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try ok(page.realm, "root.textContent = ''; for (let i = 0; i < 40; i++) for (const name of names) { const n = i % 2 ? document.createElement('p') : document.createTextNode('t'); put[name][0](n); root.appendChild(n); root.appendChild(document.createComment('unchanged')); } 'ok'");
        const wrapped = try counter("node_wrappers");
        if (round == 1) try testing.expect(ffi.v8_test_Isolate_StartIncrementalMarking(isolateOf(&page)));
        if (round == 1) full(&page) else try young(&page);
        try young(&page);
        if (round == 2) full(&page);
        // (A full collection keeps the wrappers of a tree that script reaches; a young one lets go of those that nobody changed.)
        if (round == 0) {
            const left = try counter("node_wrappers");
            errdefer std.debug.print("{d} wrappers of nodes, and {d} after a young collection\n", .{ wrapped, left });
            try testing.expect(left <= wrapped - 300);
        }
        try ok(page.realm, "{ let n = root.firstChild, lost = ''; for (let i = 0; i < 40; i++) for (const name of names) { if (!put[name][1](n)) lost += name + ' '; n = n.nextSibling; if (n.data !== 'unchanged') lost += 'the comment '; n = n.nextSibling; } lost || (n === null ? 'ok' : 'another tree') }");
    }
}

test "node650: what script put on a node's wrapper goes with the node in the next young collection, when nothing but the wrapper holds that" {
    // (Without young wrappers V8 judges each by its handle, and one that script has changed waits for a full collection.)
    if (!v8.young_objects.enabled) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.keys = new WeakMap(); 'ok'");
    const changed = [_][]const u8{
        "document.createElement('div').mark = { m: 1 };",
        "document.createTextNode('t')[Symbol.for('s')] = 2;",
        "Object.setPrototypeOf(document.createElement('p'), {});",
        "keys.set(document.createElement('b'), 6);",
        "Object.assign(document.createElement('i'), { mark: 1 }).append('one', 'two');",
    };
    inline for (changed) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        // (What the agent and the realm keep from the first of a kind on is there after the first.)
        try ok(page.realm, make ++ " 'ok'");
        full(&page);
        safePoint(&page);
        const before = try counter("node_wrappers");
        try ok(page.realm, "for (let i = 0; i < 100; i++) { " ++ make ++ " } 'ok'");
        const wrapped = try counter("node_wrappers") - before;
        try young(&page);
        const left = try counter("node_wrappers") - before;
        errdefer std.debug.print("of {d} wrappers {d} lived through a young collection\n", .{ wrapped, left });
        try testing.expect(wrapped >= 100 and left <= 8);
    }
}

test "node650: native code that holds a young wrapper holds it through every collection, and lets it go" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.heard = 0; for (let i = 0; i < 100; i++) document.createElement('div').nodeType; 'ok'");
    try young(&page);
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        // A keep.
        try ok(page.realm, "globalThis.one = document.createElement('div'); 'ok'");
        const instance = try page_mod.platformObject(page.realm, "one");
        engine.keepPlatformObjectAlive(instance);
        try page_mod.dropGlobal(page.realm, "one");
        if (round != 0) try young(&page);
        if (round == 2) full(&page);
        try young(&page);
        try page_mod.setGlobal(page.realm, "one", @ptrCast(try v8.conversions.instanceToV8Checked(isolateOf(&page), instance)));
        try ok(page.realm, "one.mark = 'mine'; one.localName === 'div' ? 'ok' : 'another node'");
        try page_mod.dropGlobal(page.realm, "one");
        try young(&page);
        full(&page);
        try page_mod.setGlobal(page.realm, "one", @ptrCast(try v8.conversions.instanceToV8Checked(isolateOf(&page), instance)));
        try ok(page.realm, "one.mark === 'mine' ? 'ok' : 'another object'");
        engine.releasePlatformObject(instance);
        try page_mod.dropGlobal(page.realm, "one");
        // Listeners, whose callbacks the walk comes to by the wrapper: on a node in a tree that script reaches by its root.
        try ok(page.realm,
            \\globalThis.root = document.createElement('div');
            \\for (let i = 0; i < 100; i++) { const n = root.appendChild(document.createElement('b')); const held = { i }; n.addEventListener('x', () => { heard += held.i; }); }
            \\'ok'
        );
        try young(&page);
        if (round == 1) full(&page);
        try young(&page);
        try ok(page.realm, "heard = 0; for (const n of root.childNodes) n.dispatchEvent(new Event('x')); heard === 4950 ? 'ok' : String(heard)");
    }
}

test "node650: a young wrapper that has to stay from here on, for its node's listener in a tree or because native code keeps the node, gets one handle, the one that it needs" {
    if (!v8.young_objects.enabled) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.heard = () => {}; globalThis.root = document.createElement('div'); for (let i = 0; i < 400; i++) document.createElement('div').nodeType; 'ok'");
    try young(&page);
    try young(&page);
    safePoint(&page);
    {
        const before = try counter("node_wrapper_handles");
        // As a page builds what it shows. In the tree script may come to the node again, and to its listener by the wrapper alone.
        try ok(page.realm, "for (let i = 0; i < 100; i++) { const e = document.createElement('div'); e.addEventListener('x', heard); root.appendChild(e); } 'ok'");
        const made = try counter("node_wrapper_handles") - before;
        errdefer std.debug.print("{d} handles for 100 elements with a listener that went into a tree\n", .{made});
        try testing.expect(made >= 100 and made <= 108);
        // It is the one that every collection after finds.
        try ok(page.realm, "for (const e of root.childNodes) e.mark = 1; 'ok'");
        try young(&page);
        try young(&page);
        full(&page);
        try testing.expectEqual(before + made, try counter("node_wrapper_handles"));
        try ok(page.realm, "[...root.childNodes].every((e) => e.mark === 1) ? 'ok' : 'others'");
    }
    const before = try counter("node_wrapper_handles");
    var instances: [20]*runtime.Instance = undefined;
    for (&instances) |*instance| {
        try ok(page.realm, "globalThis.one = document.createElement('div'); 'ok'");
        instance.* = try page_mod.platformObject(page.realm, "one");
        engine.keepPlatformObjectAlive(instance.*);
    }
    const made = try counter("node_wrapper_handles") - before;
    for (instances) |instance| engine.releasePlatformObject(instance);
    errdefer std.debug.print("{d} handles for 20 elements that native code keeps\n", .{made});
    try testing.expect(made >= 20 and made <= 22);
}

test "node650: a wrapper that a native algorithm makes while V8 collects is as good as any" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try every_allocation.install(page.realm);
    try ok(page.realm,
        \\globalThis.root = document.createElement('div'); for (let i = 0; i < 1000; i++) root.appendChild(document.createElement('i')).title = 't' + i;
        \\globalThis.host = document.createElement('div'); host.attachShadow({ mode: 'open' }).appendChild(document.createElement('slot'));
        \\globalThis.many = '<i></i>'.repeat(1000);
        // Each of `times` calls of `work` finds so much room in V8's young generation that a collection comes in it, and a little later in each.
        \\globalThis.collected = (times, step, work) => {
        \\  for (let r = 0; r < times; r++) {
        \\    if (!leave(r * step)) throw new Error('no room of ' + r * step);
        \\    const last = collections(); work(r);
        \\    if (collections() === last) throw new Error('no collection came in round ' + r);
        \\  }
        \\  return 'ok';
        \\}; 'ok'
    );
    for ([_][]const u8{
        // A thousand wrappers in one call, of nodes that had none, and little else is made: V8 collects in the middle of one.
        "host.innerHTML = many; let all; collected(12, 2400, () => { host.innerHTML = many; all = host.shadowRoot.firstChild.assignedNodes(); if (all.length !== 1000 || new Set(all).size !== 1000 || all[0] !== host.firstChild || all[999] !== host.lastChild) throw new Error('slot'); })",
        "collected(10, 1600, () => { const all = [...root.childNodes]; if (all.length !== 1000 || all[999].title !== 't999') throw new Error('list'); })",
        "collected(12, 1600, () => { const all = root.querySelectorAll('i'); if (all[999] !== root.lastChild || all[0] !== root.firstChild || [...all].some((c) => c.parentNode !== root)) throw new Error('query'); })",
        // A callback of the page's between two of them, which collects.
        "collected(8, 12000, () => { let n = 0; root.childNodes.forEach((c, i) => { if (c.title !== 't' + i) throw new Error('each'); n += [i, [i], { i }].length; }); if (n !== 3000) throw new Error('n'); })",
        "collected(4, 30000, () => { const w = document.createTreeWalker(root, 1, (c) => { new Array(64).fill(c); return 1; }); let n = 0; while (w.nextNode()) if (w.currentNode.title !== 't' + n++) throw new Error('walk'); if (n !== 1000) throw new Error('n'); })",
        // Copies, which a wrapper of the root alone keeps.
        "collected(10, 2400, () => { const copy = root.cloneNode(true); let n = 0; for (const c of copy.childNodes) if (c.title !== 't' + n++) throw new Error('copy'); if (n !== 1000) throw new Error('n'); })",
        // The node an object is made of, and what the call returns, before anything has a handle.
        "let last = null; collected(200, 8, (r) => { for (let i = r * 20; i < r * 20 + 20; i++) { const n = document.createElement('u'); n.append(document.createTextNode('x' + i), last ?? 'none'); last = n.firstChild; if (last.data !== 'x' + i) throw new Error('append'); } })",
    }) |work| {
        errdefer std.debug.print("{s}\n", .{work});
        var source: [512]u8 = undefined;
        try ok(page.realm, try std.fmt.bufPrint(&source, "{{ {s}; }} 'ok'", .{work}));
        safePoint(&page);
    }
}

test "node650: a realm that ends with young wrappers lets go of them, and a member called on one afterwards ends as on a foreign object" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    for ([_]enum { none, short, long, marking }{ .none, .short, .long, .marking }) |collection| {
        errdefer std.debug.print("with {t} collection before the realm's end\n", .{collection});
        const frame = try page.childRealm();
        var ended = false;
        defer if (!ended) engine.destroyWindowRealm(frame, .global_detached);
        try ok(frame, "globalThis.d = new Document(); globalThis.theirs = []; for (let i = 0; i < 300; i++) { theirs.push(d.createElement('p'), d.createTextNode('t' + i)); d.createComment('dropped').data; } theirs.forEach((n, i) => { if (i % 5 === 0) n.mark = i; }); 'ok'");
        const theirs = try page_mod.global(frame, "theirs");
        try page_mod.setGlobal(page.realm, "theirs", theirs);
        ffi.v8_Global_Dispose(theirs);
        switch (collection) {
            .none => {},
            .short => try young(&page),
            .long => full(&page),
            .marking => try testing.expect(ffi.v8_test_Isolate_StartIncrementalMarking(isolateOf(&page))),
        }
        engine.destroyWindowRealm(frame, .global_detached);
        ended = true;
        try ok(page.realm,
            \\globalThis.mine = Array.from({ length: 1000 }, (_, i) => i % 2 ? document.createElement('p') : document.createTextNode('mine'));
            \\// (A node of a realm that ended may live on in the page's hands: it is then what it was.)
            \\globalThis.wrong = 0;
            \\for (let i = 0; i < theirs.length; i++) {
            \\  try { const type = theirs[i].nodeType; if (type !== (i % 2 ? 3 : 1)) wrong++; if (i % 2 && theirs[i].data !== 't' + (i >> 1)) wrong++; } catch (e) { if (e.name !== 'TypeError') throw e; }
            \\}
            \\wrong === 0 ? 'ok' : `${wrong} wrappers of a realm that ended name other nodes`
        );
        if (collection == .marking) full(&page) else try young(&page);
        try ok(page.realm, "theirs.every((n, i) => n.mark === (i % 5 ? undefined : i)) ? 'ok' : 'what was put on them went with their realm'");
        full(&page);
        try ok(page.realm, "mine.every((n, i) => i % 2 ? n.localName === 'p' : n.data === 'mine') ? (theirs = null, mine = null, 'ok') : 'a place answered for another'");
        safePoint(&page);
    }
}

test "node650: a second world comes while wrappers are young, and every node is itself in both" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.kept = Array.from({ length: 200 }, (_, i) => { const p = document.body.appendChild(document.createElement('p')); p.id = 'k' + i; if (i % 2) p.mark = i; return i % 3 ? null : p; }); 'ok'");
    const world = try page.world(7);
    try ok(world, "const all = document.body.childNodes; all.length === 200 && all[7].id === 'k7' && all[7].mark === undefined ? (all[7].mine = 'the other world', 'ok') : 'no'");
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        if (round == 1) full(&page) else try young(&page);
        try ok(page.realm, "kept.every((p, i) => p === null || p === document.body.childNodes[i]) && [...document.body.childNodes].every((p, i) => p.id === 'k' + i && p.mark === (i % 2 ? i : undefined) && p.mine === undefined) ? 'ok' : 'no'");
        try ok(world, "document.body.childNodes[7].mine === 'the other world' && document.body.childNodes[7].id === 'k7' ? 'ok' : 'no'");
        // What the page makes and drops has no handle, as in a page that has one world.
        try ok(page.realm, "for (let i = 0; i < 400; i++) document.createElement('b').nodeType; 'ok'");
        try young(&page);
        try young(&page);
        const before = try counter("node_wrapper_handles");
        try ok(page.realm, "for (let i = 0; i < 200; i++) document.createElement('b').nodeType; 'ok'");
        try young(&page);
        if (v8.young_objects.enabled) try testing.expect(try counter("node_wrapper_handles") - before <= 8);
    }
    // A node that the other world's script alone has keeps what this one's put on it, and the other way round.
    for (0..4) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        for ([_][2]runtime.Context{ .{ page.realm, world }, .{ world, page.realm } }) |of| {
            try ok(page.realm, "document.body.appendChild(document.createElement('b')); 'ok'");
            try ok(of[0], "document.body.lastChild.put = 'here'; 'ok'");
            try ok(of[1], "globalThis.have = document.body.lastChild; 'ok'");
            try ok(page.realm, "document.body.lastChild.remove(); 'ok'");
            if (round % 2 == 0) try young(&page);
            if (round > 1) full(&page);
            try young(&page);
            safePoint(&page);
            try ok(of[1], "have.put === undefined ? (document.body.appendChild(have), have = null, 'ok') : 'the worlds share an object'");
            try ok(of[0], "document.body.lastChild.put === 'here' ? 'ok' : 'lost'");
            try ok(page.realm, "document.body.lastChild.remove(); 'ok'");
        }
    }
}

/// `entryOf(node)`: where V8's table of pointers has the anchor of the node's wrapper.
fn entryOf(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    layout.returnInteger(info, layout.tableEntryOf(layout.heapObjectArgument(info, 0).?) >> 6);
}

test "node650: a wrapper takes the place in the engine's table that the last one of its anchor had" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    {
        const context: *ffi.Context = @ptrCast(@alignCast(page.realm.engine_ctx orelse return error.NoContext));
        ffi.v8_Context_Enter(context);
        defer ffi.v8_Context_Exit(context);
        const function = ffi.v8_Function_NewWithData(context, entryOf, null, 0) orelse return error.NoFunction;
        defer ffi.v8_Value_Dispose(function);
        try page_mod.setGlobal(page.realm, "entryOf", @ptrCast(function));
    }
    // A round's worth: they are there at once, and dropped together.
    const round = "highest = 0; for (let i = 0; i < 4000; i++) highest = Math.max(highest, entryOf(document.createElement('div')));";
    try ok(page.realm, "globalThis.highest = 0; globalThis.most = 0; " ++ round ++ " 'ok'");
    try young(&page);
    safePoint(&page);
    try ok(page.realm, round ++ " most = highest; 'ok'");
    const fulls = try counter("full_gc_count");
    for (0..60) |_| {
        try young(&page);
        safePoint(&page);
        try ok(page.realm, round ++ " highest <= most + 64 ? 'ok' : `${highest} places, and ${most} at first`");
    }
    try testing.expectEqual(fulls, try counter("full_gc_count"));
    // V8's compaction of the table and its sweep, with some that live.
    for (0..4) |i| {
        try ok(page.realm, "globalThis.kept = Array.from({ length: 500 }, (_, i) => { for (let j = 0; j < i % 7; j++) document.createTextNode('d').data; const p = document.createElement('p'); p.id = 'k' + i; return p; }); 'ok'");
        if (i % 2 == 0) try young(&page);
        full(&page);
        try ok(page.realm, "kept.every((p, i) => p.id === 'k' + i && p.localName === 'p') ? 'ok' : 'lost'");
        safePoint(&page);
    }
}

test "node650: wrappers that are made while V8 marks for a full collection live through it when script has them" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 2000; i++) document.createElement('div').nodeType; 'ok'");
    for (0..4) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        if (round % 2 == 0) try young(&page);
        const collections = try counter("full_gc_count");
        try testing.expect(ffi.v8_test_Isolate_StartIncrementalMarking(isolateOf(&page)));
        try ok(page.realm, "globalThis.kept = Array.from({ length: 3000 }, (_, i) => { document.createTextNode('dropped').data; const p = document.createElement('p'); p.id = 'k' + i; if (i % 5 === 0) p.mark = { i }; return p; }); 'ok'");
        // V8 ends what it has begun in place of the next young collection.
        ffi.v8_test_Isolate_MinorGC(isolateOf(&page), 1);
        try testing.expect(try counter("full_gc_count") > collections);
        try ok(page.realm, "kept.every((p, i) => p.id === 'k' + i && (i % 5 || p.mark.i === i)) ? 'ok' : 'lost'");
        try young(&page);
        full(&page);
        try ok(page.realm, "kept.every((p, i) => p.id === 'k' + i && (i % 5 || p.mark.i === i)) ? (kept = null, 'ok') : 'lost'");
        safePoint(&page);
    }
}

/// What a DevTools client hears.
const Client = struct {
    session: *engine.InspectorSession = undefined,
    received: std.ArrayListUnmanaged(u8) = .empty,

    fn hear(host: ?*anyopaque, message: []const u8) void {
        const self: *Client = @ptrCast(@alignCast(host.?));
        self.received.appendSlice(testing.allocator, message) catch {};
    }

    /// `method`, and the engine's tasks until it is answered: V8 takes a snapshot in a task of its own.
    fn ask(self: *Client, page: *const Page, comptime method: []const u8) !void {
        self.received.clearRetainingCapacity();
        engine.inspectorDispatch(self.session, "{\"id\":1,\"method\":" ++ method ++ "}");
        while (std.mem.indexOf(u8, self.received.items, "\"id\":1") == null) if (!engine.runEngineTasks(page.agent)) break;
        errdefer std.debug.print("{s}\n", .{self.received.items[0..@min(self.received.items.len, 600)]});
        try testing.expect(std.mem.indexOf(u8, self.received.items, "\"id\":1") != null and std.mem.indexOf(u8, self.received.items, "\"error\"") == null);
    }
};

/// How many wrappers no collection has seen yet.
fn onTheList(registry: *const v8.node_wrappers.Registry) i64 {
    return @intCast((@intFromPtr(registry.young.next) - @intFromPtr(registry.young.first)) / @sizeOf(*anyopaque));
}

test "node650: the list of an agent's young wrappers is empty behind a full collection, has its places for the next ones, and gives them back when the agent rests" {
    if (!v8.young_objects.enabled) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    const registry = v8.node_wrappers.registryOf(isolateOf(&page)).?;
    for (0..3) |_| {
        try ok(page.realm, "globalThis.kept = []; for (let i = 0; i < 3000; i++) kept.push(document.createElement('div')); 'ok'");
        try testing.expect(try counter("young_wrapper_places") >= 3000);
        full(&page);
        try testing.expectEqual(0, onTheList(registry));
        // (Until the page rests: node650_lists_room_test.zig.)
        try testing.expect(try counter("young_wrapper_places") >= 3000);
        try ok(page.realm, "kept.every((n) => n.localName === 'div') ? 'ok' : 'lost'");
    }
    registry.giveRoomBack();
    try testing.expect(try counter("young_wrapper_places") <= 256);
    // With wrappers on it that no collection has seen it keeps their places.
    try ok(page.realm, "for (let i = 0; i < 1000; i++) kept.push(document.createElement('p')); 'ok'");
    const waiting = onTheList(registry);
    registry.giveRoomBack();
    try testing.expectEqual(waiting, onTheList(registry));
    try testing.expectEqual(@max(256, waiting), try counter("young_wrapper_places"));
    try ok(page.realm, "for (let i = 0; i < 1000; i++) kept.push(document.createElement('b')); 'ok'");
    try young(&page);
    full(&page);
    try ok(page.realm, "kept.map((n) => n.localName).join() === ['div'.concat(',').repeat(3000), 'p,'.repeat(1000), 'b,'.repeat(1000)].join('').slice(0, -1) ? 'ok' : 'lost'");
}

test "node650: a client that has every object counted, or a snapshot taken, finds the young wrappers as they are" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    var client: Client = .{};
    defer client.received.deinit(testing.allocator);
    client.session = try engine.inspectorConnect(page.agent, 1, .{ .context = &client, .send = Client.hear });
    defer engine.inspectorDisconnect(client.session);
    const make = "kept = Array.from({ length: 400 }, (_, i) => { document.createTextNode('dropped').data; const p = document.createElement('p'); p.id = 'k' + i; return p; }); 'ok'";
    const look = "kept.every((p, i) => p.id === 'k' + i && p.localName === 'p') ? 'ok' : 'lost'";
    try ok(page.realm, "globalThis.kept = null; for (let i = 0; i < 2000; i++) document.createElement('div').nodeType; 'ok'");
    try young(&page);
    // Each object that is made is told to the client, so V8 makes every one itself.
    try client.ask(&page, "\"HeapProfiler.startTrackingHeapObjects\",\"params\":{\"trackAllocations\":true}");
    try ok(page.realm, make);
    try young(&page);
    try ok(page.realm, look);
    try client.ask(&page, "\"HeapProfiler.stopTrackingHeapObjects\",\"params\":{\"reportProgress\":false}");
    try ok(page.realm, look);
    // One in so many of them.
    try client.ask(&page, "\"HeapProfiler.startSampling\",\"params\":{\"samplingInterval\":512}");
    try ok(page.realm, make);
    try young(&page);
    try ok(page.realm, look);
    try client.ask(&page, "\"HeapProfiler.stopSampling\"");
    // A snapshot, of wrappers that no collection has seen.
    try ok(page.realm, make);
    try client.ask(&page, "\"HeapProfiler.takeHeapSnapshot\",\"params\":{\"reportProgress\":false}");
    try testing.expect(std.mem.indexOf(u8, client.received.items, "HTMLParagraphElement") != null);
    try ok(page.realm, look);
    try young(&page);
    try ok(page.realm, look);
}

/// One agent on a thread of its own: a page and its frames, which come and go, each with a tree that script makes, moves, changes, drops
/// and looks at, by a seed.
const Agent = struct {
    allocator: std.mem.Allocator,
    seed: u64,
    rounds: u32,
    /// The page gets an isolated world, halfway.
    worlds: bool = false,
    failure: ?anyerror = null,

    const no_hooks: engine.HostHooks = .{};

    const Host = struct {
        fn window(r: runtime.Context, _: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
            const self: *Agent = @ptrCast(@alignCast(host.?));
            return interfaces.Window.init(self.allocator, r) catch null;
        }
    };

    fn run(self: *Agent) void {
        self.steps() catch |err| {
            self.failure = err;
        };
    }

    fn eval(self: *Agent, realm: runtime.Context, source: []const u8) !void {
        const Said = struct {
            count: usize = 0,

            fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
                const said: *@This() = @ptrCast(@alignCast(host.?));
                said.count += 1;
                std.debug.print("reported: {s}\n", .{info.message});
            }
        };
        var said: Said = .{};
        const answer = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, self.allocator, .{ .report = Said.report, .host = &said });
        defer self.allocator.free(answer);
        if (said.count == 0 and std.mem.eql(u8, "ok", answer)) return;
        std.debug.print("seed {d}: {s}\n", .{ self.seed, answer });
        return error.WrongAnswer;
    }

    fn windowRealm(self: *Agent, agent: *engine.Agent, scope: *runtime.BrowserScope, parent: ?runtime.Context) !runtime.Context {
        return engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = self.allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://walk.test",
            .browser_scope = scope,
            .parent = parent,
            .create_global_object = Host.window,
            .host = self,
            .global_this = .new_window_proxy,
        });
    }

    fn steps(self: *Agent) !void {
        var scope = runtime.BrowserScope.init(self.allocator);
        defer scope.deinit();
        var queue = DeferredTeardown.init(self.allocator);
        defer queue.deinit();
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .deferred_teardown = &queue, .allocator = self.allocator });
        defer engine.destroyAgent(agent);
        const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
        const page = try self.windowRealm(agent, &scope, null);
        defer engine.destroyWindowRealm(page, .global_detached);
        try self.eval(page, the_walk);
        var frame: ?runtime.Context = null;
        var world: ?runtime.Context = null;
        var generator = std.Random.DefaultPrng.init(self.seed);
        const random = generator.random();
        for (0..self.rounds) |round| {
            errdefer std.debug.print("seed {d}, round {d}\n", .{ self.seed, round });
            var source: [64]u8 = undefined;
            const realm = if (random.uintLessThan(u8, 3) == 0) frame orelse page else page;
            // In every other round a collection comes in the middle of what the page does, and not behind it alone.
            if (random.boolean()) _ = ffi.v8_test_Isolate_LeaveYoung(isolate, 8 * random.uintLessThan(u32, 8192));
            try self.eval(realm, try std.fmt.bufPrint(&source, "walk({d}, 300)", .{random.int(u31)}));
            switch (random.uintLessThan(u8, 12)) {
                0, 1 => if (frame) |gone| {
                    frame = null;
                    engine.destroyWindowRealm(gone, if (random.boolean()) .navigable_destroyed else .global_detached);
                } else {
                    frame = try self.windowRealm(agent, &scope, page);
                    try self.eval(frame.?, the_walk);
                },
                2 => if (self.worlds and round > self.rounds / 2 and world == null) {
                    world = try engine.createWorldRealm(page, &.{ .world = 1, .name = "the walk's" });
                },
                else => {},
            }
            switch (random.uintLessThan(u8, 10)) {
                0...4 => ffi.v8_test_Isolate_MinorGC(isolate, random.intRangeAtMost(u32, 1, 3)),
                5 => ffi.v8_test_Isolate_CollectWithoutDrain(isolate),
                6 => _ = ffi.v8_test_Isolate_StartIncrementalMarking(isolate),
                else => {},
            }
            if (random.boolean()) _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
            if (random.boolean()) _ = queue.runSlice(DeferredTeardown.slice_budget);
        }
        // The last ones' wrappers are young when their realms end.
    }

    /// `walk(seed, steps)`: trees of a document of the realm's own. Every node has a number, its own in its text or its attribute, and
    /// `known` says of some what else is to be true: a wrapper that script changed is the same one for as long as its node can be reached.
    const the_walk =
        \\(() => {
        \\  const doc = new Document(); const root = doc.appendChild(doc.createElement('root'));
        \\  let s = 0; const upTo = (n) => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return (s >>> 8) % n; };
        \\  let next = 0; const held = new Array(64).fill(null), marks = new WeakMap();
        \\  const fail = (what) => { throw new Error(what); };
        \\  const make = () => {
        \\    const n = next++; let node;
        \\    switch (upTo(5)) {
        \\      case 0: node = doc.createTextNode('n' + n); break;
        \\      case 1: node = doc.createComment('n' + n); break;
        \\      case 2: node = doc.createDocumentFragment(); node.appendChild(doc.createElement('b')).setAttribute('n', String(n)); return node.firstChild;
        \\      case 3: node = doc.createElement('i').cloneNode(); node.setAttribute('n', String(n)); break;
        \\      default: node = doc.createElement('p'); node.setAttribute('n', String(n));
        \\    }
        \\    return node;
        \\  };
        \\  const numberOf = (node) => node.nodeType === 1 ? node.getAttribute('n') : node.data.slice(1);
        \\  const mark = (node) => {
        \\    const n = numberOf(node), kind = upTo(5);
        \\    if (kind !== 1 && kind !== 2) marked.add(n);
        \\    switch (kind) {
        \\      case 0: node.mark = n; break;
        \\      case 1: if (!marks.has(node)) marks.set(node, n); break;
        \\      case 2: node.addEventListener('x', () => { heard = n; }); node.listens = n; break;
        \\      case 3: Object.setPrototypeOf(node, Object.create(Object.getPrototypeOf(node), { mark: { value: n, configurable: true, writable: true } })); break;
        \\      case 4: node.self = node; node.mark = n; break;
        \\    }
        \\  };
        \\  let heard = null; const marked = new Set();
        \\  const check = (node) => {
        \\    const n = numberOf(node);
        \\    if (n === null || n === undefined) fail(`a node without its number: ${node.nodeName}`);
        \\    if (node.mark !== (marked.has(n) ? n : undefined)) fail(`node ${n} is marked ${node.mark}`);
        \\    if (marks.has(node) && marks.get(node) !== n) fail(`node ${n} is the key of ${marks.get(node)}`);
        \\    if (node.self !== undefined && node.self !== node) fail(`node ${n} is another object`);
        \\    if (node.listens !== undefined && !globalThis.silent) { heard = null; node.dispatchEvent(new Event('x')); if (heard !== null && heard !== n) fail(`node ${n} heard ${heard}`); }
        \\    if (node.parentNode && node.parentNode.nodeType === 1 && ![...node.parentNode.childNodes].includes(node)) fail(`node ${n} is not among its parent's`);
        \\  };
        \\  const some = () => { let at = root; for (let d = upTo(6); d > 0 && at.firstChild; d--) { let c = at.childNodes[upTo(at.childNodes.length)]; if (c.nodeType !== 1) return c; at = c; } return at === root ? null : at; };
        \\  globalThis.walk = (seed, steps) => {
        \\    s = seed >>> 0;
        \\    for (let i = 0; i < steps; i++) {
        \\      switch (upTo(11)) {
        \\        case 0: case 1: { const to = some(); (to && to.nodeType === 1 ? to : root).appendChild(make()); break; }
        \\        case 2: held[upTo(held.length)] = make(); break;
        \\        case 3: held[upTo(held.length)] = some(); break;
        \\        case 4: { const node = some(); if (node) node.remove(); break; }
        \\        case 5: { const node = held[upTo(held.length)] ?? some(); if (node) mark(node); break; }
        \\        case 6: { const node = held[upTo(held.length)] ?? some(); if (node) check(node); break; }
        \\        case 7: for (let j = upTo(upTo(8) ? 20 : 200); j >= 0; j--) make().nodeType; break;
        \\        case 8: { const node = held[upTo(held.length)]; const to = some(); if (node && to && to.nodeType === 1 && !node.contains(to)) to.insertBefore(node, to.childNodes[upTo(to.childNodes.length + 1)] ?? null); break; }
        \\        case 9: { let garbage = []; for (let j = upTo(100); j >= 0; j--) garbage.push({ j, a: [j] }); break; }
        \\        case 10: if (root.childNodes.length > 40) { root.textContent = ''; } else { const all = root.getElementsByTagName('p'); for (let j = 0; j < all.length; j++) check(all[j]); } break;
        \\      }
        \\    }
        \\    const walker = doc.createTreeWalker(root); while (walker.nextNode()) check(walker.currentNode);
        \\    for (const node of held) if (node) check(node);
        \\    return 'ok';
        \\  };
        \\  // (No listener is called in a realm whose window shows no document.)
        \\  globalThis.silent = true;
        \\  return 'ok';
        \\})()
    ;
};

test "node650: a walk of thousands of steps makes, moves, changes and drops nodes and their wrappers through young and full collections, frames that come and go and an isolated world, in three agents at once" {
    test_process.start();
    interfaces.process_hooks.startHooksForTest();
    var allocators: [3]poisoning.DebugAllocator(.{}) = @splat(.init);
    var agents: [allocators.len]Agent = undefined;
    var threads: [allocators.len]std.Thread = undefined;
    const seed = testing.random_seed;
    errdefer std.debug.print("the test's seed: {d}\n", .{seed});
    for (&agents, &allocators, 0..) |*agent, *allocator, i| agent.* = .{ .allocator = allocator.allocator(), .seed = @as(u64, seed) +% i * 7919, .rounds = 60, .worlds = i == 0 };
    for (&threads, &agents) |*thread, *agent| thread.* = try std.Thread.spawn(.{ .stack_size = 16 * 1024 * 1024 }, Agent.run, .{agent});
    for (threads) |thread| thread.join();
    for (agents) |agent| if (agent.failure) |err| return err;
    for (&allocators) |*allocator| try testing.expectEqual(.ok, allocator.deinit());
}

test "node650: an agent that ends with young wrappers of nodes, and before any collection, leaves nothing behind" {
    test_process.start();
    interfaces.process_hooks.startHooksForTest();
    var allocator: poisoning.DebugAllocator(.{}) = .init;
    var agent: Agent = .{ .allocator = allocator.allocator(), .seed = 1, .rounds = 1 };
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * 1024 * 1024 }, Agent.run, .{&agent});
    thread.join();
    if (agent.failure) |err| return err;
    try testing.expectEqual(.ok, allocator.deinit());
}
