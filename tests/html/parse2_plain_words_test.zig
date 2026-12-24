//! What sends a node of a page through its destruction chain (lane parse2, GitHub #680;
//! dom.plain_teardown): anything script, the parser or an algorithm ever added to it, read off the
//! node's own four words. Each case makes the one thing by the path a page makes it, names the
//! word that has to refuse the node - a case fails when its word is left out of the check - and
//! then lets the tree go: every other node of it is freed the plain way, that one is not, and
//! nothing stays behind (a Browser's end is checked by its leak-checking allocator).
//!
//! The engine-less half, with every word and every book: tests/dom/parse2_plain_teardown_test.zig.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const engine = h.engine;
const interfaces = @import("interfaces");
const give_up = @import("give_up");

const plain_teardown = dom.plain_teardown;
const Word = plain_teardown.Word;
const Words = plain_teardown.Words;
const NodeBase = dom.NodeBase;

fn queueOf(page: h.Page) *runtime.gc.DeferredTeardown {
    return &page.browser.agent_host.deferred_teardown;
}

/// Turns of the event loop until the deferred teardown's queue is empty.
fn turnUntilFreed(page: h.Page) !void {
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (queueOf(page).isEmpty()) return;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

fn expectWords(expected: Words, node: *NodeBase, what: []const u8) !void {
    const refused = plain_teardown.refusedBy(node);
    if (refused.eql(expected)) return;
    std.debug.print("{s} refused by:", .{what});
    var it = refused.iterator();
    while (it.next()) |word| std.debug.print(" {s}", .{@tagName(word)});
    std.debug.print("\n", .{});
    return error.WrongWords;
}

fn only(word: Word) Words {
    return .initOne(word);
}

/// `markup`, parsed into a container script keeps; its first element is the node under test.
fn furnish(page: h.Page, comptime markup: []const u8) !*NodeBase {
    try page.run("globalThis.host = document.createElement('div'); host.innerHTML = " ++ markup ++ ";");
    try page.collect();
    try turnUntilFreed(page);
    return (try page.node("host")).firstChild() orelse error.NoChild;
}

/// The container is emptied, and what was in it freed: `nodes` of them, all but `chained` the plain
/// way.
fn dropped(page: h.Page, nodes: usize, chained: usize) !void {
    const host = try page.node("host");
    const books = dom.refcount_teardown.booksOf(host) orelse return error.NoAgent;
    const before = books.*;
    const live = dom.instance_bridge.entryCount(page.browser.scope);
    try page.run("host.textContent = '';");
    try page.collect();
    try turnUntilFreed(page);
    try testing.expectEqual(live - nodes, dom.instance_bridge.entryCount(page.browser.scope));
    try testing.expectEqual(before.freed_nodes + nodes, books.freed_nodes);
    try testing.expectEqual(before.freed_plain + nodes - chained, books.freed_plain);
}

fn nothingAdded() !void {
    const page = try h.Page.open();
    defer page.close();
    const first = try furnish(page, "'<ul class=\"a b\" id=u><li><a href=\"/x\">a link of more than eight</a></li><li>b</li></ul><!--c-->x'");
    try expectWords(.empty, first, "a parsed ul");
    try expectWords(.empty, first.firstChild().?, "its li");
    // ul, li, a, text, li, text; the comment; the text.
    try dropped(page, 8, 0);
}

test "a parsed tree script never reached is freed the plain way, its roots with it" {
    try h.onFreshThread(nothingAdded);
}

fn wrapperSeen() !void {
    const page = try h.Page.open();
    defer page.close();
    const first = try furnish(page, "'<p><b>x</b></p><p><b>y</b></p>'");
    // Script read it once and let it go. Its wrapper lives as long as its tree is held, holding it,
    // and is collected with the tree: nothing of it is left when the node is freed
    // (node650_dead_wrappers_test.zig).
    try page.run("(() => { return host.firstChild.nodeType; })();");
    try expectWords(.initMany(&.{ .slot, .counts }), first, "a p script read");
    try expectWords(.empty, first.firstChild().?, "its b");
    try dropped(page, 6, 0);
}

test "a node that has a wrapper is refused by its slot and its counts, and by neither once it is gone" {
    try h.onFreshThread(wrapperSeen);
}

fn listener() !void {
    const page = try h.Page.open();
    defer page.close();
    const first = try furnish(page, "'<p onclick=\"1\"><b>x</b></p><p><b>y</b></p>'");
    try testing.expect(first.hasEventListenerBlock());
    try expectWords(.empty, first, "a p with an event handler content attribute");
    try dropped(page, 6, 0);
    // With something rare beside it, a name of its own here, all of that is its chain's.
    const named = try furnish(page, "'<iframe onload=\"1\"></iframe><p>y</p>'");
    try testing.expect(named.hasEventListenerBlock());
    try testing.expect(plain_teardown.refusedBy(named).count() != 0);
}

test "a node with an event listener is freed the plain way, and through its chain where more is rare of it" {
    try h.onFreshThread(listener);
}

/// Runs `set_innerHTML(host, "")` in the page's realm: the removal algorithms, with no wrapper of a
/// removed node.
const Emptied = struct {
    host: *runtime.Instance,
    /// The removed node, looked at before a microtask can deliver the record.
    first: *NodeBase,
    words: Words = .empty,
    below: Words = .empty,
    failure: ?anyerror = null,

    fn run(data: ?*anyopaque) void {
        const self: *Emptied = @ptrCast(@alignCast(data.?));
        interfaces.Element.set_innerHTML(self.host, .{ .domstring = runtime.DOMString.initInterned("") }) catch |err| {
            self.failure = err;
        };
        self.words = plain_teardown.refusedBy(self.first);
        self.below = plain_teardown.refusedBy(self.first.firstChild().?);
    }
};

/// A page whose host `options` observes, emptied: what the first removed node was refused by while
/// its record was undelivered, then everything freed.
fn observed(comptime options: []const u8, expected: Words, chained: usize) !void {
    const page = try h.Page.open();
    defer page.close();
    const first = try furnish(page, "'<p><b>x</b></p><p><b>y</b></p>'");
    try page.run("globalThis.seen = 0; globalThis.observer = new MutationObserver(records => { seen += records.length; }); observer.observe(host, " ++ options ++ ");");
    const host = try page.node("host");
    const books = dom.refcount_teardown.booksOf(host) orelse return error.NoAgent;
    const before = books.*;
    const live = dom.instance_bridge.entryCount(page.browser.scope);
    var emptied: Emptied = .{ .host = host.instance(), .first = first };
    try engine.runInRealm(page.browser.getRealm() orelse return error.NoRealm, Emptied.run, &emptied);
    if (emptied.failure) |err| return err;
    if (!emptied.words.eql(expected)) {
        std.debug.print("a removed p of an undelivered record: slot {} rare {} counts {} flags {}\n", .{ emptied.words.contains(.slot), emptied.words.contains(.rare), emptied.words.contains(.counts), emptied.words.contains(.flags) });
        return error.WrongWords;
    }
    try testing.expectEqual(@as(usize, 0), emptied.below.count());
    // The record is delivered and goes, and with it the last hold on the removed nodes.
    _ = try page.browser.runEventLoopBlocking(20);
    try page.run("if (seen != 1) throw new Error('records: ' + seen);");
    try page.collect();
    try turnUntilFreed(page);
    try testing.expectEqual(live - 6, dom.instance_bridge.entryCount(page.browser.scope));
    try testing.expectEqual(before.freed_plain + 6 - chained, books.freed_plain);
}

fn undeliveredRecord() !void {
    // Held by the record alone; once it is delivered and gone nothing marks either p.
    try observed("{ childList: true }", only(.counts), 0);
}

test "a node an undelivered mutation record names is refused by its counts" {
    try h.onFreshThread(undeliveredRecord);
}

fn transientObserver() !void {
    // And, removed under a subtree observer, each has a registered observer of its own, which is all that its rare data has
    // and goes with it (dom.node_rare_data.hasListAlone).
    try observed("{ childList: true, subtree: true }", only(.counts), 0);
}

test "a node with a transient registered observer is freed the plain way" {
    try h.onFreshThread(transientObserver);
}

fn liveRange() !void {
    const page = try h.Page.open();
    defer page.close();
    const first = try furnish(page, "'<p><b>x</b></p><p><b>y</b></p>'");
    const below = first.firstChild().?;
    try page.run("globalThis.range = document.createRange();");
    const range = try page.browser.evaluateScript("range");
    defer range.release();
    const instance = engine.convertToPlatformObject(page.browser.getRealm().?, range.borrow()) orelse return error.NotAPlatformObject;
    try interfaces.Range.call_setStart(@ptrCast(instance), below.instance(), 0);
    try interfaces.Range.call_setEnd(@ptrCast(instance), below.instance(), 1);
    // The range counts the node its boundary points are in, wrapped or not, and makes no wrapper for
    // it (GitHub #785).
    try expectWords(only(.counts), below, "a b two boundary points are in");
    try expectWords(only(.counts), first, "the p above it");
    try expectWords(.empty, first.next_sibling.?, "the p beside it");
    // The range goes on to another node, and the tree goes: nothing in it has anything to say any
    // more.
    try page.run("range.selectNodeContents(document.body);");
    try dropped(page, 6, 0);
}

test "a node a live range's boundary point is in is refused by its counts" {
    try h.onFreshThread(liveRange);
}

fn customElement() !void {
    const page = try h.Page.open();
    defer page.close();
    // One of a name that nobody has defined has nothing more than its name (GitHub #1104).
    const first = try furnish(page, "'<x-y><b>x</b></x-y><p><b>y</b></p>'");
    try expectWords(.empty, first, "an undefined custom element");
    try dropped(page, 6, 0);
    // One whose class threw, which has no definition any more, and one that has its own and the object that its class made.
    try page.run("customElements.define('x-made', class extends HTMLElement {}); customElements.define('x-failed', class extends HTMLElement { constructor() { throw 1; } }); addEventListener('error', (e) => e.preventDefault());");
    const failed = try furnish(page, "'<x-failed></x-failed><x-made></x-made>'");
    try expectWords(only(.flags), failed, "an element whose class threw");
    try expectWords(Words.initMany(&.{ .slot, .rare, .counts, .flags }), failed.next_sibling.?, "a custom element");
    try dropped(page, 2, 2);
}

test "an element in a custom element state goes through its chain, but one that is undefined" {
    try h.onFreshThread(customElement);
}

fn rareData() !void {
    const page = try h.Page.open();
    defer page.close();
    const first = try furnish(page, "'<p><b>x</b></p><p><b>y</b></p>'");
    // Its childNodes, read by an algorithm: the list is kept in the node's rare block.
    const Read = struct {
        fn run(data: ?*anyopaque) void {
            const node: *NodeBase = @ptrCast(@alignCast(data.?));
            _ = interfaces.Node.get_childNodes(node.instance()) catch {};
        }
    };
    try engine.runInRealm(page.browser.getRealm() orelse return error.NoRealm, Read.run, first);
    try testing.expect(plain_teardown.refusedBy(first).contains(.rare));
}

test "a node with a rare block goes through its chain" {
    try h.onFreshThread(rareData);
}

fn sameObject() !void {
    const page = try h.Page.open();
    defer page.close();
    const first = try furnish(page, "'<a rel=help><b>x</b></a><p><b>y</b></p>'");
    try expectWords(.empty, first, "an a");
    // Its relList, read by an algorithm: kept in the element's own State.
    const Read = struct {
        fn run(data: ?*anyopaque) void {
            const node: *NodeBase = @ptrCast(@alignCast(data.?));
            _ = interfaces.HTMLAnchorElement.get_relList(node.instance()) catch {};
        }
    };
    try engine.runInRealm(page.browser.getRealm() orelse return error.NoRealm, Read.run, first);
    try testing.expect(plain_teardown.refusedBy(first).contains(.object));
    try expectWords(.empty, first.next_sibling.?, "the p beside it");
}

test "a node that keeps the object of a [SameObject] attribute goes through its chain" {
    try h.onFreshThread(sameObject);
}

/// `source` run in the page, then what it left collected: how many nodes were freed, and how many of them the plain way.
fn madeAndDropped(page: h.Page, comptime source: []const u8) !struct { usize, usize } {
    const books = dom.refcount_teardown.booksOf(try page.node("host")) orelse return error.NoAgent;
    try page.collect();
    try turnUntilFreed(page);
    const before = books.*;
    try page.run(source);
    try page.collect();
    try turnUntilFreed(page);
    return .{ books.freed_nodes - before.freed_nodes, books.freed_plain - before.freed_plain };
}

fn styleObject() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.host = document.createElement('div');");
    // The object of `element.style` is the engine's alone and dies with the element's wrapper: the element's rare block
    // has its place left, and nothing in it (dom.node_rare_data.isSpent).
    try testing.expectEqual(.{ 60, 60 }, try madeAndDropped(page, "(() => { for (let i = 0; i < 60; i++) document.createElement('i').style; })();"));
    try testing.expectEqual(.{ 60, 60 }, try madeAndDropped(page, "(() => { for (let i = 0; i < 60; i++) document.createElement('i').style.color = 'red'; })();"));
    // Two such objects made a block, with nothing in it once both are gone (dom.node_rare_data.holdsListsAlone).
    try testing.expectEqual(.{ 60, 60 }, try madeAndDropped(page, "(() => { for (let i = 0; i < 60; i++) { const e = document.createElement('i'); e.style; e.classList; } })();"));
    // With an object that has an instance in the block, by the chain.
    const freed, const plain = try madeAndDropped(page, "(() => { for (let i = 0; i < 60; i++) { const e = document.createElement('i'); e.style; e.attributeStyleMap; } })();");
    try testing.expect(freed == 60 and plain == 0);
}

test "an element whose style object went with its wrapper is freed the plain way" {
    try h.onFreshThread(styleObject);
}

fn styleObjectKept() !void {
    const page = try h.Page.open();
    defer page.close();
    const first = try furnish(page, "'<p><b>x</b></p>'");
    try testing.expect(!plain_teardown.refusedBy(first).contains(.rare));
    try page.run("globalThis.kept = host.firstChild.style;");
    try page.collect();
    try testing.expect(plain_teardown.refusedBy(first).contains(.rare));
}

test "a node whose rare block has a style object that lives is refused by the block" {
    try h.onFreshThread(styleObjectKept);
}

fn style() !void {
    const page = try h.Page.open();
    defer page.close();
    // A style attribute's declaration block is made by the element's change steps.
    const first = try furnish(page, "'<p style=\"color: red\"><b>x</b></p><p><b>y</b></p>'");
    try expectWords(.empty, first, "a p with a style attribute");
    try dropped(page, 6, 0);
}

test "an element's style state is released by a plain free" {
    try h.onFreshThread(style);
}

fn auditOnAPage() !void {
    if (!plain_teardown.audits) return;
    const page = try h.Page.open();
    defer page.close();
    const first = try furnish(page, "'a text of the page, longer than the node\\'s own word'");
    const memory = &page.browser.scope.dom_memory;
    const counted = dom.character_data.Data.ofLeaf(first).countedBytes();
    try testing.expect(counted != 0);
    // With its text not released, the chain frees a block of the Browser's heap.
    const differences = plain_teardown.chainDifferences(first);
    try testing.expect(differences.eql(.initMany(&.{ .state, .dom_memory, .freed_block })));
    // The audit put back a head that names the freed block: forget it, and its bytes.
    dom.character_data.Data.ofLeaf(first).reset();
    memory.sub(counted);
    try testing.expectEqual(@as(usize, 0), plain_teardown.chainDifferences(first).count());
}

test "the audit of a page's node names a block its chain would have freed" {
    try h.onFreshThread(auditOnAPage);
}

fn clones() !void {
    const page = try h.Page.open();
    defer page.close();
    // The shape of a list page: a template script holds, cloned and dropped.
    _ = try furnish(page, "'<ul>' + '<li class=\"row\"><a href=\"/item\">an item of the list</a><span>1</span></li>'.repeat(200) + '</ul>'");
    const host = try page.node("host");
    const books = dom.refcount_teardown.booksOf(host) orelse return error.NoAgent;
    const live = dom.instance_bridge.entryCount(page.browser.scope);
    const before = books.*;
    try page.run("(() => { for (let i = 0; i < 20; i++) host.cloneNode(true); })();");
    try page.collect();
    try turnUntilFreed(page);
    try testing.expectEqual(live, dom.instance_bridge.entryCount(page.browser.scope));
    // Each clone: the div, which script held; the ul, and 200 lists of an li, an a and its text, a
    // span and its text.
    const each = 1 + 1 + 200 * 5;
    try testing.expectEqual(before.freed_nodes + 20 * each, books.freed_nodes);
    try testing.expectEqual(before.freed_plain + 20 * each, books.freed_plain);
}

test "a dropped clone goes the plain way, its root, which script held, too" {
    try h.onFreshThread(clones);
}
