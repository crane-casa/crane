//! GitHub #650: a wrapper V8 drops in a young collection gives its node's
//! reference back in that collection, in place.
//!
//! A wrapper holds one counted reference on its node. A collection may free
//! nothing and run nothing, so each reference of a dead wrapper was recorded -
//! 24 bytes on a list - and let go at the agent's next safe point: 87
//! instructions to record it and 266 to let it go, of the 4,650 one wrapper
//! and its death cost (Chrome: 860). But nearly every such reference frees
//! nothing. The node has another, or its tree another held node: then letting
//! go is one count down, and, where the node's own hold ends, one word down at
//! the ancestor something else keeps (dom.refcount, NodeBase.subtree_holds).
//! That much the collection does itself, on the agent's thread, as WebKit's
//! finalizer drops the `Ref` its wrapper owned.
//!
//! What this file pins:
//! - where something else holds the tree, nothing waits for the safe point;
//! - the last hold of a tree does wait, with every count as it was: a
//!   collection flags no tree, queues none and frees none;
//! - a document's wrapper waits: a document let go has work to do;
//! - a FULL collection records every wrapper it finds dead, whatever holds the
//!   tree: which trees die with them is decided from all of them
//!   (dom.dying_trees);
//! - after thousands of insertions, moves and removals with collections in
//!   between, every count is what its definition says.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const refcount = dom.refcount;
const NodeBase = dom.NodeBase;
const Registry = v8.node_wrappers.Registry;
const SlabAllocator = runtime.SlabAllocator;
const DeferredTeardown = runtime.gc.DeferredTeardown;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

fn registryOf(page: *const Page) !*Registry {
    return v8.node_wrappers.registryOf(isolateOf(page)) orelse error.NoRegistry;
}

fn baseOf(node: *runtime.Instance) *NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

fn named(page: *Page, name: []const u8) !*NodeBase {
    return baseOf(try page_mod.platformObject(page.realm, name));
}

/// Young collections and no safe point after them: what they left to one is
/// still recorded when this returns.
fn young(page: *const Page) !void {
    const before = ffi.v8_Debug_MinorGCCount(isolateOf(page));
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 2);
    try testing.expect(ffi.v8_Debug_MinorGCCount(isolateOf(page)) >= before + 2);
}

/// The agent's safe point: every recorded reference goes. Then its queue, as an
/// idle turn of the event loop empties it: the trees that left with no hold are
/// freed.
fn safePoint(page: *const Page) void {
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
    while (ffi.v8_Platform_PumpMessageLoop(isolateOf(page))) {}
    engine.deferredTeardownOf(page.agent).?.drainAll();
}

/// Whether a dead wrapper's reference on `node` waits for the safe point.
fn waits(registry: *const Registry, node: *NodeBase) bool {
    for (registry.released.items) |released| if (released.target == @as(*anyopaque, @ptrCast(node))) return true;
    return false;
}

/// V8's finding that `node`'s wrapper, which script holds nowhere, is
/// unreachable and unmodified. In a young collection of its own, as V8 finds
/// it: what a collection drops it owes the agent's safe point once, and the
/// one before may have been paid. The collection finds the wrapper itself, or
/// - an older one - is told of it right after.
fn drop(page: *const Page, node: *NodeBase) !void {
    const before = ffi.v8_Debug_MinorGCCount(isolateOf(page));
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 1);
    try testing.expect(ffi.v8_Debug_MinorGCCount(isolateOf(page)) > before);
    if (node.wrapper.isEmpty()) return;
    try testing.expect(ffi.v8_test_NodeWrapper_DropAsYoung(isolateOf(page), @ptrCast(&node.wrapper)));
    try testing.expect(node.wrapper.isEmpty());
}

test "node650: a wrapper a young collection drops gives its reference back in that collection, where something else holds the tree" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.list = document.createElement('ul'); for (let i = 0; i < 500; i++) list.appendChild(document.createElement('li')); 'ok'");
    const list = try named(&page, "list");
    try young(&page);
    const registry = try registryOf(&page);
    var gone: u32 = 0;
    var kept: u32 = 0;
    var child = list.firstChild();
    while (child) |item| : (child = item.next_sibling) {
        // The last few a loop made may be named by a register still.
        if (!item.wrapper.isEmpty()) {
            kept += 1;
            continue;
        }
        gone += 1;
        try testing.expectEqual(@as(u32, 0), refcount.count(item));
        try testing.expectEqual(@as(u32, 0), item.subtree_holds);
        try testing.expect(!waits(registry, item));
    }
    try testing.expect(gone >= 475);
    // The list: itself, and each item whose wrapper lives.
    try testing.expectEqual(1 + kept, list.subtree_holds);
    try refcount.verifyTree(list);

    // Every item is wrapped again, and answers.
    try ok(page.realm, "let n = 0; for (let at = list.firstChild; at; at = at.nextSibling) if (at.parentNode === list && at.localName === 'li') n++; n === 500 ? 'ok' : 'read ' + n");
    try refcount.verifyTree(list);
}

test "node650: a reference beside the wrapper's keeps the node: the wrapper's goes in place, and the node with the last" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    const document = try page_mod.platformObject(page.realm, "document");
    const div = try interfaces.Document.call_createElementNS(document, runtime.DOMString.initInterned("http://www.w3.org/1999/xhtml"), runtime.DOMString.initInterned("div"), .{ .was_passed = false, .value = undefined });
    const node = baseOf(div);
    // The test's, the one the node was born with.
    try testing.expect(refcount.claimCreatorReference(node));
    const generation = SlabAllocator.generationOf(div);
    const wrapper = try engine.retainValue(page.realm, .{ .instance = div });
    try testing.expectEqual(@as(u32, 2), refcount.count(node));
    wrapper.release();
    const registry = try registryOf(&page);
    try drop(&page, node);
    try testing.expectEqual(@as(u32, 1), refcount.count(node));
    try testing.expectEqual(@as(u32, 1), node.subtree_holds);
    try testing.expect(!waits(registry, node));
    refcount.holderDeref(node);
    safePoint(&page);
    try testing.expect(SlabAllocator.generationOf(div) != generation);
}

test "node650: the last hold of a tree waits for the agent's safe point, with every count as it was" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm,
        \\globalThis.leaf = (() => {
        \\  const top = document.createElement('div');
        \\  const middle = top.appendChild(document.createElement('p'));
        \\  return middle.appendChild(document.createElement('b'));
        \\})();
        \\'ok'
    );
    const registry = try registryOf(&page);
    const leaf = try named(&page, "leaf");
    const middle = leaf.parent_node.?;
    const top = middle.parent_node.?;
    // The two above it: their references go in place, the leaf keeps the tree.
    if (!middle.wrapper.isEmpty()) try drop(&page, middle);
    if (!top.wrapper.isEmpty()) try drop(&page, top);
    safePoint(&page);
    for ([_]*NodeBase{ middle, top }) |above| try testing.expectEqual(@as(u32, 0), refcount.count(above));
    for ([_]*NodeBase{ leaf, middle, top }) |node| try testing.expectEqual(@as(u32, 1), node.subtree_holds);

    const top_instance = top.registeredInstance().?;
    const generation = SlabAllocator.generationOf(top_instance);
    try ok(page.realm, "globalThis.leaf = null; 'ok'");
    try drop(&page, leaf);
    // The collection changed no count, and nothing is garbage yet.
    try testing.expect(waits(registry, leaf));
    try testing.expectEqual(@as(u32, 1), refcount.count(leaf));
    for ([_]*NodeBase{ leaf, middle, top }) |node| try testing.expectEqual(@as(u32, 1), node.subtree_holds);
    try testing.expect(!top.rc_flags.garbage);
    safePoint(&page);
    try testing.expect(!waits(registry, leaf));
    try testing.expect(SlabAllocator.generationOf(top_instance) != generation);
}

test "node650: lone nodes wait, each the last hold of its tree, and are freed at the safe point" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 300; i++) document.createElement('meter'); 'ok'");
    const registry = try registryOf(&page);
    try young(&page);
    var instances: [300]*runtime.Instance = undefined;
    var generations: [300]u64 = undefined;
    var count: usize = 0;
    for (registry.released.items) |released| {
        if (!std.mem.eql(u8, released.instance.vtable.name, "HTMLMeterElement")) continue;
        const node: *NodeBase = @ptrCast(@alignCast(released.target));
        try testing.expectEqual(@as(u32, 1), refcount.count(node));
        try testing.expectEqual(@as(u32, 1), node.subtree_holds);
        try testing.expect(!node.rc_flags.garbage);
        instances[count] = released.instance;
        generations[count] = released.generation;
        count += 1;
    }
    try testing.expect(count >= 285);
    safePoint(&page);
    for (instances[0..count], generations[0..count]) |instance, generation| try testing.expect(SlabAllocator.generationOf(instance) != generation);
}

test "node650: a document's wrapper gives its reference back at the safe point, whatever else holds the document" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.other = new Document(); 'ok'");
    const registry = try registryOf(&page);
    const other = try named(&page, "other");
    refcount.holderRef(other);
    const count = refcount.count(other);
    try ok(page.realm, "globalThis.other = null; 'ok'");
    try drop(&page, other);
    try testing.expect(waits(registry, other));
    try testing.expectEqual(count, refcount.count(other));
    safePoint(&page);
    try testing.expectEqual(count - 1, refcount.count(other));
    refcount.holderDeref(other);
}

test "node650: a full collection records every wrapper it finds dead, held tree or not" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.list = document.createElement('ul'); for (let i = 0; i < 200; i++) list.appendChild(document.createElement('li')); 'ok'");
    const list = try named(&page, "list");
    const registry = try registryOf(&page);
    // The walk keeps every wrapper of a tree script reaches, so the tree has
    // to be let go: a counted hold keeps it here.
    refcount.holderRef(list);
    defer refcount.holderDeref(list);
    try ok(page.realm, "globalThis.list = null; 'ok'");
    ffi.v8_test_Isolate_CollectWithoutDrain(isolateOf(&page));
    var recorded: u32 = 0;
    var child = list.firstChild();
    while (child) |item| : (child = item.next_sibling) {
        if (!item.wrapper.isEmpty()) continue;
        try testing.expect(waits(registry, item));
        try testing.expectEqual(@as(u32, 1), refcount.count(item));
        recorded += 1;
    }
    try testing.expect(recorded >= 190);
    try testing.expectEqual(@as(u32, 1 + 200), list.subtree_holds);
    safePoint(&page);
    try testing.expectEqual(1 + 200 - recorded, list.subtree_holds);
    try refcount.verifyTree(list);
}

/// What a document's counts of its detached trees are by their definition,
/// from the live nodes themselves.
const Trees = struct {
    document: *runtime.Instance,
    all: u32 = 0,
    held: u32 = 0,
    wrong: u32 = 0,

    fn visit(self: *Trees, node: *NodeBase) void {
        if (node.documentInstance() != self.document or node.parent_node != null or node.rc_flags.hosted) return;
        self.all += 1;
        if (node.subtree_holds != 0) self.held += 1;
        refcount.verifyTree(node) catch {
            self.wrong += 1;
        };
    }
};

test "node650: every count is what its definition says after thousands of changes with collections between them" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm,
        \\globalThis.held = [];
        \\globalThis.churn = (rounds, seed) => {
        \\  let x = seed >>> 0 || 1;
        \\  const below = (n) => { x ^= x << 13; x >>>= 0; x ^= x >>> 17; x ^= x << 5; x >>>= 0; return x % n; };
        \\  const main = document.body.appendChild(document.createElement('main'));
        \\  const pick = () => {
        \\    let at = main;
        \\    for (let down = below(7); down > 0 && at.firstChild; down--) {
        \\      at = at.firstChild;
        \\      for (let along = below(4); along > 0 && at.nextSibling; along--) at = at.nextSibling;
        \\    }
        \\    return at;
        \\  };
        \\  for (let i = 0; i < rounds; i++) {
        \\    const at = pick();
        \\    switch (below(9)) {
        \\      case 0: case 1: if (at.nodeType === 1) at.appendChild(document.createElement('div')).appendChild(document.createElement('b')); break;
        \\      case 2: if (at !== main) at.remove(); break;
        \\      case 3: { const to = pick(); if (at !== main && to.nodeType === 1 && !at.contains(to)) to.appendChild(at); break; }
        \\      case 4: held[below(24)] = at; break;
        \\      case 5: if (at !== main && at.nodeType === 1) at.innerHTML = '<i><u>x</u></i><s></s>'; break;
        \\      case 6: held[below(24)]?.remove(); break;
        \\      case 7: { const old = held[below(24)]; if (old && !old.contains(at) && at.nodeType === 1) at.appendChild(old); break; }
        \\      default: for (const node of document.body.getElementsByTagName('*')) node.nodeType;
        \\    }
        \\    // Enough of a young generation's worth that one is collected every hundred rounds or so.
        \\    for (let k = 0; k < 6; k++) new Array(4000).fill(i);
        \\  }
        \\  return 'ok';
        \\};
        \\'ok'
    );
    const before = ffi.v8_test_NodeWrappers_Dropped(isolateOf(&page));
    const document = try page_mod.platformObject(page.realm, "document");
    var seed: [64]u8 = undefined;
    for (0..4) |round| {
        const script = try std.fmt.bufPrint(&seed, "churn(1000, {d})", .{(std.testing.random_seed +% round) | 1});
        try ok(page.realm, script);
        try young(&page);
        try refcount.verifyTree(baseOf(document));
        var trees: Trees = .{ .document = document };
        dom.instance_bridge.visitNodes(page.browser, std.math.maxInt(usize), &trees, Trees.visit);
        try testing.expectEqual(@as(u32, 0), trees.wrong);
        const counts = refcount.documentCounts(document).?;
        try testing.expectEqual(trees.all, counts.foreign_roots);
        try testing.expectEqual(trees.held, counts.foreign_holds);
        safePoint(&page);
        try refcount.verifyTree(baseOf(document));
    }
    const dropped = ffi.v8_test_NodeWrappers_Dropped(isolateOf(&page)) - before;
    std.debug.print("node650 fact: {d} wrappers dropped by young collections over 4,000 changes (seed 0x{x})\n", .{ dropped, std.testing.random_seed });
    try testing.expect(dropped > 1000);
}
