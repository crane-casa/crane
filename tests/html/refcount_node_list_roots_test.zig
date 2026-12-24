//! Refcount step 5h (lane rc5): a live NodeList holds its root - one counted
//! reference for its life (WebKit's LiveNodeList keeps
//! `Ref<ContainerNode> m_ownerNode`, ChildNodeList `Ref<ContainerNode>
//! m_parent`) - and releases it when it is freed; a node's childNodes caches
//! are raw and let a freed list go.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;
const engine = h.engine;
const dom = h.dom;
const Page = h.Page;
const onFreshThread = h.onFreshThread;
const expectCount = h.expectCount;

fn nodeListsCountTheirRoots() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\globalThis.doc = document.implementation.createHTMLDocument('');
        \\doc.body.innerHTML = '<p name=n></p>';
        \\globalThis.owner = document.body.appendChild(document.createElement('section'));
    );
    const doc = try page.node("doc");
    const owner = try page.node("owner");
    try expectCount(1, doc, "the document, before any list");
    try page.run("globalThis.named = doc.getElementsByName('n');");
    try expectCount(2, doc, "the root of a getElementsByName list");
    try page.run("named = null;");
    try page.collect();
    try expectCount(1, doc, "the document, after its list was collected");
    // The list that script reads has no instance (engines/v8/held_objects.zig): it holds the owner's wrapper, and no reference.
    try page.run("globalThis.children = owner.childNodes; owner.childNodes;");
    try expectCount(1, owner, "the owner of the childNodes that script has");
    // Native code's has one, a live list as any other.
    const held = try page.browser.evaluateScript("owner");
    defer held.release();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const instance = engine.convertToPlatformObject(realm, held.borrow()) orelse return error.NotAPlatformObject;
    const interfaces = @import("interfaces");
    try testing.expectEqual(try interfaces.Node.get_childNodes(instance), try interfaces.Node.get_childNodes(instance));
    try expectCount(2, owner, "the owner of the childNodes that native code read twice ([SameObject])");
}

test "a live NodeList takes one counted reference on its root, and releases it" {
    try onFreshThread(nodeListsCountTheirRoots);
}

fn childNodesCacheLetsAFreedListGo() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\globalThis.parent = document.body.appendChild(document.createElement('div'));
        \\parent.append(document.createElement('i'), 'text');
    );
    const held = try page.browser.evaluateScript("parent");
    defer held.release();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const parent = engine.convertToPlatformObject(realm, held.borrow()) orelse return error.NotAPlatformObject;
    const base = dom.instance_bridge.getNodeBase(@ptrCast(parent)) orelse return error.NotANode;

    // A list native code read and never handed to script. Its owner keeps
    // it as a script read would (binding3 item 9h: the generated [SameObject]
    // getter traces the child it caches, dom.same_object_cache): its wrapper
    // owns it, and the walk of the owner's tree names that wrapper in every
    // full collection. A young one drops it, for no script has it to tell it
    // from the next.
    const interfaces = @import("interfaces");
    const list = try interfaces.Node.get_childNodes(parent);
    try testing.expectEqual(list, try interfaces.Node.get_childNodes(parent));
    try expectCount(2, base, "the owner of a childNodes list");
    const generation = runtime.SlabAllocator.generationOf(list);
    // Tens of megabytes of garbage: the young generation is collected more than once.
    try page.run("(() => { let kept; for (let i = 0; i < 3e6; i++) kept = { i }; return kept; })();");
    _ = try page.browser.runEventLoopBlocking(20);
    try testing.expect(runtime.SlabAllocator.generationOf(list) != generation);
    try expectCount(1, base, "the owner, after its list was freed");

    // The owner's caches let the freed list go: a new one answers.
    const again = try interfaces.Node.get_childNodes(parent);
    const next = runtime.SlabAllocator.generationOf(again);
    try testing.expect(next != runtime.SlabAllocator.dead_generation);
    try testing.expectEqual(@as(u32, 2), try interfaces.NodeList.get_length(again));
    try expectCount(2, base, "the owner of the new list");
    try page.collect();
    try testing.expectEqual(next, runtime.SlabAllocator.generationOf(again));
}

test "a node's childNodes caches let a freed list go" {
    try onFreshThread(childNodesCacheLetsAFreedListGo);
}
