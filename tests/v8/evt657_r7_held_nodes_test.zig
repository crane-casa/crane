//! An object that keeps a node for script holds it by a counted hold and
//! names it to the collector; it writes nothing on its wrapper (GitHub #785:
//! TreeWalker, NodeIterator, Event, Range, StaticRange).
//!
//! They kept each node by an edge between two wrappers, a private property:
//! made again at every step of a traversal, at every move of a range's end and
//! at the end of every dispatch of an event script holds, at 4,500
//! instructions each, and it wrapped a node script had never asked for. What
//! the edge gave script stays, a test for each type:
//! - the node comes back with the same wrapper, the page's own property on
//!   it, through young and full collections with nothing else holding it;
//! - it goes once the object goes, or keeps another node;
//! and what it cost is gone: no edge, no wrapper nobody asked for.
//!
//! A target that is no node (a Window, an EventTarget) is not counted, and
//! keeps its edge.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const fixture = @import("evt657_page.zig");
const ffi = @import("v8").ffi;

/// Four scavenges - an object that survives two is old - then two full
/// collections. No script runs meanwhile, so no WeakRef keeps its target.
fn collect(page: *fixture.Page) !void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const before = ffi.v8_Debug_MinorGCCount(isolate);
    ffi.v8_test_Isolate_MinorGC(isolate, 4);
    try testing.expect(ffi.v8_Debug_MinorGCCount(isolate) >= before + 4);
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
}

/// Whether the page's `globalThis[owner]` keeps something in `slot` by an
/// edge between the two wrappers.
fn hasEdge(page: *fixture.Page, owner: []const u8, slot: engine.TracedSlot) !bool {
    const edge = engine.tracedValue(try fixture.platformObject(page.realm, owner), slot) orelse return false;
    edge.release();
    return true;
}

fn expectNoEdges(page: *fixture.Page, owner: []const u8, slots: []const []const u8) !void {
    for (slots) |name| if (try hasEdge(page, owner, .{ .name = name })) {
        std.debug.print("{s} keeps its {s} by a private property\n", .{ owner, name });
        return error.EdgeDrawn;
    };
}

/// Trees nobody but the object under test will name.
const trees =
    \\globalThis.tree = (name) => {
    \\  const root = document.createElement('section');
    \\  root.innerHTML = '<i></i><b></b><u></u>';
    \\  root.page = name;
    \\  return root;
    \\};
    \\globalThis.weak = {};
    \\'ok'
;

test "evt657 r7: a TreeWalker keeps its root and its current node, their wrappers and the page's properties on them, and draws no edge" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, trees);
    try fixture.ok(page.realm,
        \\globalThis.walker = document.createTreeWalker(tree('root'));
        \\walker.nextNode(); walker.nextNode().page = 'b';
        \\weak.root = new WeakRef(walker.root); weak.current = new WeakRef(walker.currentNode);
        \\'ok'
    );
    try expectNoEdges(&page, "walker", &.{ "root", "currentNode" });
    try collect(&page);
    try fixture.expect(page.realm,
        \\[walker.root.page, walker.currentNode.page, walker.currentNode.localName, walker.root === weak.root.deref(), walker.currentNode === weak.current.deref(), walker.nextNode().localName].join(' ')
    , "root b b true true u");
    // The setter takes a node of any tree; the one it leaves is let go.
    try fixture.ok(page.realm, "walker.currentNode = tree('first'); weak.first = new WeakRef(walker.currentNode); 'ok'");
    try collect(&page);
    try fixture.expect(page.realm, "walker.currentNode === weak.first.deref() && walker.currentNode.page", "first");
    try fixture.ok(page.realm, "walker.currentNode = tree('second'); weak.second = new WeakRef(walker.currentNode); 'ok'");
    try expectNoEdges(&page, "walker", &.{ "root", "currentNode" });
    try collect(&page);
    try fixture.expect(page.realm, "[weak.first.deref(), walker.currentNode === weak.second.deref(), walker.currentNode.page, walker.root.page].join(' ')", " true second root");
    // And everything with the walker.
    try fixture.ok(page.realm, "globalThis.walker = null; 'ok'");
    try collect(&page);
    try fixture.expect(page.realm, "[weak.root, weak.current, weak.second].map((ref) => String(ref.deref())).join(' ')", "undefined undefined undefined");
}

test "evt657 r7: a NodeIterator keeps its root and its reference, and the node its filter removes and the page drops, and draws no edge" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, trees);
    try fixture.ok(page.realm,
        \\globalThis.iterator = document.createNodeIterator(tree('root'));
        \\iterator.nextNode(); iterator.nextNode(); iterator.nextNode().page = 'b';
        \\weak.root = new WeakRef(iterator.root); weak.reference = new WeakRef(iterator.referenceNode);
        \\'ok'
    );
    try expectNoEdges(&page, "iterator", &.{ "root", "reference", "candidate" });
    try collect(&page);
    try fixture.expect(page.realm,
        \\[iterator.root.page, iterator.referenceNode.page, iterator.root === weak.root.deref(), iterator.referenceNode === weak.reference.deref(), iterator.nextNode().localName].join(' ')
    , "root b true true u");
    // A filter that collects, with the candidate's wrapper its own argument's.
    try fixture.expect(page.realm,
        \\const seen = [];
        \\const filtered = document.createNodeIterator(tree('filtered'), NodeFilter.SHOW_ELEMENT, (node) => {
        \\  node.page = (node.page || '') + node.localName;
        \\  TestUtils.gc();
        \\  return node.localName === 'u' ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
        \\});
        \\seen.push(filtered.nextNode().page, filtered.referenceNode.page, filtered.root.page);
        \\seen.join(' ')
    , "u u filteredsection");
    try fixture.ok(page.realm, "globalThis.iterator = null; 'ok'");
    try collect(&page);
    try fixture.expect(page.realm, "[weak.root, weak.reference].map((ref) => String(ref.deref())).join(' ')", "undefined undefined");
}

test "evt657 r7: an event keeps its target and its related target, their wrappers and the page's properties on them, and draws no edge for a node" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, trees);
    try fixture.ok(page.realm,
        \\globalThis.kept = null;
        \\{
        \\  const target = tree('target');
        \\  target.addEventListener('ping', (event) => { kept = event; });
        \\  target.dispatchEvent(new MouseEvent('ping', { relatedTarget: tree('related') }));
        \\  weak.target = new WeakRef(target); weak.related = new WeakRef(kept.relatedTarget);
        \\}
        \\'ok'
    );
    try expectNoEdges(&page, "kept", &.{ "target", "relatedTarget" });
    try collect(&page);
    try fixture.expect(page.realm,
        \\[kept.target.page, kept.srcElement.page, kept.relatedTarget.page, kept.target === weak.target.deref(), kept.relatedTarget === weak.related.deref()].join(' ')
    , "target target related true true");
    // Another dispatch: the event keeps its new target, and the old one goes.
    try fixture.ok(page.realm,
        \\tree('second').dispatchEvent(kept);
        \\weak.second = new WeakRef(kept.target);
        \\'ok'
    );
    try expectNoEdges(&page, "kept", &.{ "target", "relatedTarget" });
    try collect(&page);
    try fixture.expect(page.realm, "[kept.target.page, kept.target === weak.second.deref(), String(weak.target.deref()), kept.relatedTarget.page].join(' ')", "second true undefined related");
    try fixture.ok(page.realm, "globalThis.kept = null; 'ok'");
    try collect(&page);
    try fixture.expect(page.realm, "[weak.second, weak.related].map((ref) => String(ref.deref())).join(' ')", "undefined undefined");
}

test "evt657 r7: a Range keeps the nodes of its two ends, wherever they move, and draws no edge" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, trees);
    try fixture.ok(page.realm,
        \\globalThis.range = new Range();
        \\{
        \\  const root = tree('root');
        \\  root.firstChild.page = 'i'; root.lastChild.page = 'u';
        \\  range.setStart(root.firstChild, 0); range.setEnd(root.lastChild, 0);
        \\  weak.start = new WeakRef(range.startContainer); weak.end = new WeakRef(range.endContainer);
        \\}
        \\'ok'
    );
    try expectNoEdges(&page, "range", &.{ "startContainer", "endContainer" });
    try collect(&page);
    try fixture.expect(page.realm,
        \\[range.startContainer.page, range.endContainer.page, range.startContainer === weak.start.deref(), range.endContainer === weak.end.deref(), range.commonAncestorContainer.page].join(' ')
    , "i u true true root");
    // The tree moves an end: its node is taken out, and its parent is the end.
    try fixture.ok(page.realm, "range.startContainer.remove(); 'ok'");
    try collect(&page);
    try fixture.expect(page.realm, "[range.startContainer.page, range.startOffset, range.endContainer.page, String(weak.start.deref())].join(' ')", "root 0 u undefined");
    // Script moves both, to a tree of their own: the first one goes.
    try fixture.ok(page.realm, "range.selectNodeContents(tree('second')); weak.second = new WeakRef(range.endContainer); 'ok'");
    try expectNoEdges(&page, "range", &.{ "startContainer", "endContainer" });
    try collect(&page);
    try fixture.expect(page.realm, "[range.startContainer.page, range.startContainer === weak.second.deref(), range.endOffset, String(weak.end.deref())].join(' ')", "second true 3 undefined");
    // A range made of it, and the first one gone.
    try fixture.ok(page.realm, "globalThis.copy = range.cloneRange(); globalThis.range = null; 'ok'");
    try collect(&page);
    try fixture.expect(page.realm, "[copy.startContainer.page, copy.endContainer === weak.second.deref()].join(' ')", "second true");
    try fixture.ok(page.realm, "globalThis.copy = null; 'ok'");
    try collect(&page);
    try fixture.expect(page.realm, "String(weak.second.deref())", "undefined");
}

test "evt657 r7: a StaticRange keeps the nodes of its two ends, and draws no edge" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, trees);
    try fixture.ok(page.realm,
        \\{
        \\  const root = tree('root');
        \\  root.lastChild.page = 'u';
        \\  globalThis.fixed = new StaticRange({ startContainer: root, startOffset: 0, endContainer: root.lastChild, endOffset: 0 });
        \\  weak.start = new WeakRef(root); weak.end = new WeakRef(root.lastChild);
        \\}
        \\'ok'
    );
    try expectNoEdges(&page, "fixed", &.{ "startContainer", "endContainer" });
    try collect(&page);
    try fixture.expect(page.realm,
        \\[fixed.startContainer.page, fixed.endContainer.page, fixed.startContainer === weak.start.deref(), fixed.endContainer === weak.end.deref(), fixed.collapsed].join(' ')
    , "root u true true false");
    try fixture.ok(page.realm, "globalThis.fixed = null; 'ok'");
    try collect(&page);
    try fixture.expect(page.realm, "[weak.start, weak.end].map((ref) => String(ref.deref())).join(' ')", "undefined undefined");
}

test "evt657 r7: an event keeps a target that is no node: a window, an EventTarget of the page's" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.weak = {};
        \\{
        \\  const target = new EventTarget();
        \\  target.page = 'target';
        \\  target.addEventListener('ping', (event) => { globalThis.kept = event; });
        \\  target.dispatchEvent(new Event('ping'));
        \\  weak.target = new WeakRef(target);
        \\}
        \\globalThis.page = 'window';
        \\addEventListener('ping', (event) => { globalThis.windows = event; });
        \\dispatchEvent(new Event('ping'));
        \\'ok'
    );
    try collect(&page);
    try fixture.expect(page.realm, "[kept.target.page, kept.target === weak.target.deref(), windows.target.page].join(' ')", "target true window");
    // From a node to a target that is none, and back.
    try fixture.expect(page.realm,
        \\const node = document.createElement('p');
        \\node.page = 'node';
        \\node.dispatchEvent(kept);
        \\kept.target.page
    , "node");
    try collect(&page);
    try fixture.expect(page.realm, "[kept.target.page, String(weak.target.deref())].join(' ')", "node undefined");
    try fixture.ok(page.realm, "const other = new EventTarget(); other.page = 'other'; other.dispatchEvent(kept); 'ok'");
    try collect(&page);
    try fixture.expect(page.realm, "kept.target.page", "other");
    try fixture.ok(page.realm, "globalThis.kept = null; 'ok'");
}

test "evt657 r7: an event script heard makes no wrapper for a target or a related target script never asked for" {
    var page = try fixture.Page.make();
    defer page.end();
    // Two nodes of the parser's, which no script has seen.
    try fixture.ok(page.realm,
        \\globalThis.body = document.body;
        \\body.innerHTML = '<p></p><q></q>';
        \\body.addEventListener('focusin', (event) => { globalThis.kept = event; });
        \\'ok'
    );
    const body = dom.instance_bridge.getNodeBase(try fixture.platformObject(page.realm, "body")) orelse return error.NotANode;
    const target = body.firstChild().?.registeredInstance().?;
    const related = body.firstChild().?.next_sibling.?.registeredInstance().?;
    try testing.expect(!engine.hasWrapper(target) and !engine.hasWrapper(related));
    {
        // As the focus update steps fire one (html/focus.zig).
        const event = try interfaces.FocusEvent.call_constructor(page.realm, runtime.DOMString.initInterned("focusin"), .passed(.{
            .base = .{ .base = .{ .bubbles = true, .composed = true } },
            .relatedTarget = related,
        }));
        const generation = runtime.SlabAllocator.generationOf(event);
        defer event.releaseIfUnwrapped(generation);
        // Nothing of it reaches script yet: a collection now takes no node.
        try collect(&page);
        _ = try dom.fire_event.dispatchTrusted(target, event);
    }
    try testing.expect(!engine.hasWrapper(target));
    try testing.expect(!engine.hasWrapper(related));
    // They are there when script asks.
    try fixture.expect(page.realm, "[kept.type, kept.target.localName, kept.relatedTarget.localName].join(' ')", "focusin p q");
}

test "evt657 r7: an event of the user agent's keeps its related target's wrapper before script hears the event" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.body = document.body;
        \\body.addEventListener('focusin', (event) => { globalThis.kept = event; });
        \\globalThis.gone = document.createElement('q');
        \\gone.page = 'gone';
        \\'ok'
    );
    const event = try interfaces.FocusEvent.call_constructor(page.realm, runtime.DOMString.initInterned("focusin"), .passed(.{
        .base = .{ .base = .{ .bubbles = true, .composed = true } },
        .relatedTarget = try fixture.platformObject(page.realm, "gone"),
    }));
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    // Nothing else names the node now.
    try fixture.dropGlobal(page.realm, "gone");
    try collect(&page);
    _ = try dom.fire_event.dispatchTrusted(try fixture.platformObject(page.realm, "body"), event);
    try fixture.expect(page.realm, "kept.relatedTarget.page", "gone");
    try collect(&page);
    try fixture.expect(page.realm, "kept.relatedTarget.page", "gone");
}
