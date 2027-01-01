//! GitHub #650: a plain node's wrapper is made in one entry into V8.
//!
//! What a wrapper of a node needs is known before the node is asked for: its
//! interface's template, its realm's prepared object of it, the agent's
//! registry. The binding found each again for every wrapper - the realm twice
//! by an agent's hash table, a context id and a realm's hash table, the
//! interface by five compares of its name, "is it wrapped already" three
//! times - and made and gave back a strong handle: 3,185 instructions of
//! which V8's own part is 356 (Chrome's whole wrap: 561).
//!
//! Now the first wrap of an interface in a realm leaves a note beside the
//! realm's prepared object, and every later node of that interface takes one
//! path of a few compares and one call. `plain_node_wraps` counts them.
//!
//! What this file pins:
//! - which kinds take it, and that script cannot tell the first wrapper of a
//!   kind, made the long way, from the others;
//! - every case that must keep the long way, or its realm's own objects: an
//!   isolated world's wrapper and DevTools' world's, a frame's node, a node
//!   of a template's inert document, an adopted one, documents, constructors'
//!   receivers, a node something waits for (a pending-activity keep, an edge
//!   drawn before the wrap, values kept for script), an agent that runs no
//!   more script, a realm that ended.
//!
//! Custom elements, in each of their states, are tests/html/
//! node650_upgraded_wrapper_test.zig's: these pages have no definitions.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const v8 = @import("v8");
const ffi = v8.ffi;
const test_process = @import("test_process.zig");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

/// The adapter's counter `name` (the page's isolate is the current one).
fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    std.debug.print("the adapter reports no counter named {s}\n", .{name});
    return error.CounterMissing;
}

fn entries() !i64 {
    return counter("plain_node_wraps");
}

/// Young collections, and the agent's safe point after them: every wrapper
/// script changed nothing on and holds nowhere is dropped.
fn dropWrappers(page: *const Page) !void {
    const before = try counter("full_gc_count");
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 4);
    while (ffi.v8_Platform_PumpMessageLoop(isolateOf(page))) {}
    try testing.expectEqual(before, try counter("full_gc_count"));
}

fn fullGC(page: *const Page) void {
    ffi.v8_Isolate_RequestGarbageCollection(isolateOf(page));
    ffi.v8_Isolate_RequestGarbageCollection(isolateOf(page));
}

/// `script` run in `realm` ("ok" its answer): the wraps that took the one
/// entry meanwhile.
fn entriesOf(realm: runtime.Context, script: []const u8) !i64 {
    const before = try entries();
    try ok(realm, script);
    return try entries() - before;
}

/// Script's helpers in a realm: `same(list, proto)` says whether every object
/// of `list` is another one of the same kind as the first, to script. It puts
/// none of them in a Set: an object with an identity hash is one script
/// changed, and V8 keeps it through a young collection.
const helpers =
    \\globalThis.same = (list, proto) => {
    \\  const facts = (o) => [Object.getPrototypeOf(o) === proto, Object.isExtensible(o), Reflect.ownKeys(o).length, Object.prototype.toString.call(o), typeof o, o.nodeType, o.nodeName, o.localName, o.isConnected].join();
    \\  for (const [i, o] of list.entries()) {
    \\    if (Object.getPrototypeOf(o) !== proto) return 'another prototype: ' + Object.prototype.toString.call(o);
    \\    if (facts(o) !== facts(list[0])) return 'differs: ' + facts(o) + ' from ' + facts(list[0]);
    \\    if (list.indexOf(o) !== i) return 'one object twice';
    \\  }
    \\  return 'ok';
    \\};
    \\'ok'
;

/// A node native code makes in the page's document and holds by its born
/// reference (the test claims it: refcount.claimCreatorReference).
fn nativeDiv(page: *Page) !*runtime.Instance {
    const document = try page_mod.platformObject(page.realm, "document");
    const div = try interfaces.Document.call_createElementNS(document, runtime.DOMString.initInterned("http://www.w3.org/1999/xhtml"), runtime.DOMString.initInterned("div"), .{ .was_passed = false, .value = undefined });
    _ = dom.refcount.claimCreatorReference(baseOf(div));
    return div;
}

fn letGo(node: *runtime.Instance) void {
    dom.refcount.holderDeref(baseOf(node));
}

fn baseOf(node: *runtime.Instance) *dom.NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

// ---- Which nodes take it -----------------------------------------------------

const Kind = struct {
    /// What makes one, `i` its number.
    make: []const u8,
    interface: []const u8,
};

const kinds = [_]Kind{
    .{ .make = "document.createElement('meter')", .interface = "HTMLMeterElement" },
    .{ .make = "document.createElement('form')", .interface = "HTMLFormElement" },
    .{ .make = "document.createElement('select')", .interface = "HTMLSelectElement" },
    .{ .make = "document.createElement('dialog')", .interface = "HTMLDialogElement" },
    // Before the template: a template's contents are one, and get their wrapper with it.
    .{ .make = "document.createDocumentFragment()", .interface = "DocumentFragment" },
    .{ .make = "document.createElement('template')", .interface = "HTMLTemplateElement" },
    .{ .make = "document.createElement('blorp')", .interface = "HTMLUnknownElement" },
    .{ .make = "document.createElementNS('http://www.w3.org/2000/svg', 'circle')", .interface = "SVGCircleElement" },
    .{ .make = "document.createElementNS('http://www.w3.org/1998/Math/MathML', 'mi')", .interface = "MathMLElement" },
    .{ .make = "document.createElementNS('urn:x', 'any')", .interface = "Element" },
    .{ .make = "document.createTextNode('t')", .interface = "Text" },
    .{ .make = "document.createComment('c')", .interface = "Comment" },
    .{ .make = "document.createAttribute('a')", .interface = "Attr" },
    .{ .make = "document.createProcessingInstruction('p', 'd')", .interface = "ProcessingInstruction" },
    .{ .make = "document.implementation.createDocumentType('n', '', '')", .interface = "DocumentType" },
    .{ .make = "document.createElement('section').attachShadow({ mode: 'open' })", .interface = "ShadowRoot" },
};

test "node650: a kind's first node in a realm is wrapped the long way, every later one in one entry, and script cannot tell them apart" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, helpers);
    var short: usize = 0;
    for (kinds) |kind| {
        const make = try std.fmt.allocPrint(testing.allocator, "globalThis.made = Array.from({{ length: 10 }}, (_, i) => {s}); same(made, {s}.prototype)", .{ kind.make, kind.interface });
        defer testing.allocator.free(make);
        const taken = try entriesOf(page.realm, make);
        // (A shadow root's kind makes its host too: another nine.)
        const expected: i64 = if (std.mem.eql(u8, kind.interface, "ShadowRoot")) 18 else 9;
        if (taken == expected) continue;
        short += 1;
        std.debug.print("{s}: {d} of ten took the one entry, not {d}\n", .{ kind.interface, taken, expected });
    }
    try testing.expectEqual(@as(usize, 0), short);
}

test "node650: a node wrapped in one entry is one object to script, lives with its tree, and is wrapped again after a young collection took its wrapper" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, helpers);
    try ok(page.realm, "globalThis.list = document.body.appendChild(document.createElement('ul')); list.innerHTML = '<li></li>'.repeat(100); 'ok'");
    const read =
        \\{ const all = []; for (let e = list.firstChild; e; e = e.nextSibling) all.push(e);
        \\  globalThis.verdict = all.length !== 100 ? 'read ' + all.length : same(all, HTMLLIElement.prototype) !== 'ok' ? same(all, HTMLLIElement.prototype)
        \\    : all.some((e, i) => e !== list.childNodes[i] || e.parentNode !== list || e.nextSibling !== (all[i + 1] ?? null)) ? 'another object for one node' : 'ok'; }
        \\verdict
    ;
    try testing.expectEqual(@as(i64, 99), try entriesOf(page.realm, read));
    try dropWrappers(&page);
    // Every one again, the first too: its interface is known by now.
    try testing.expectEqual(@as(i64, 100), try entriesOf(page.realm, read));
    // An object script changed is that node's as long as the tree is there.
    try ok(page.realm, "list.childNodes[41].mark = 'here'; list.childNodes[42].addEventListener('x', () => { globalThis.heard = true; }); 'ok'");
    try dropWrappers(&page);
    fullGC(&page);
    try ok(page.realm, "list.childNodes[42].dispatchEvent(new Event('x')); list.childNodes[41].mark === 'here' && heard === true ? 'ok' : 'lost'");
}

// ---- Which keep the long way, and whose objects they are ----------------------

fn worldKeepsItsOwn(universal: bool) !void {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, helpers);
    const world = try engine.createWorldRealm(page.realm, &.{ .world = 7, .name = "__node650_world__", .universal_access = universal });
    try ok(world, helpers);
    try ok(page.realm, "document.body.innerHTML = '<p></p>'.repeat(20); 'ok'");
    const read =
        \\{ const all = []; for (let e = document.body.firstChild; e; e = e.nextSibling) all.push(e);
        \\  globalThis.all = all; }
        \\all.length !== 20 ? 'read ' + all.length : same(all, HTMLParagraphElement.prototype)
    ;
    // The world's wrappers are its cache's records, none of them the node's.
    try testing.expectEqual(@as(i64, 0), try entriesOf(world, read));
    try ok(world, "all.forEach((e, i) => { e.mark = 'world ' + i; }); 'ok'");
    // The page's own, in one entry though its Browser has a world.
    try testing.expectEqual(@as(i64, 19), try entriesOf(page.realm, read));
    try ok(page.realm, "all.some((e) => 'mark' in e) ? 'the world shows in the page' : (all.forEach((e, i) => { e.mark = 'page ' + i; }), 'ok')");
    try testing.expectEqual(@as(i64, 0), try entriesOf(world, read));
    fullGC(&page);
    try ok(world, "all.every((e, i) => e.mark === 'world ' + i && e === document.body.childNodes[i]) ? 'ok' : 'the world lost its own'");
    try ok(page.realm, "all.every((e, i) => e.mark === 'page ' + i && e === document.body.childNodes[i]) ? 'ok' : 'the page lost its own'");
}

test "node650: a node that has its wrapper is answered by it, and nothing is looked up" {
    var page = try Page.make();
    defer page.end();
    // An element of a kind the realm wrapped before, a text, the first and only one of its kind, and the document.
    try ok(page.realm, "document.createElement('p'); globalThis.p = document.createElement('p'); globalThis.t = document.createTextNode('t'); globalThis.m = document.createElement('meter'); globalThis.d = document; 'ok'");
    const cache = v8.wrapper_cache_mod.cacheOf(try page_mod.platformObject(page.realm, "p")).?;
    for ([_][]const u8{ "p", "t", "m", "d" }) |name| {
        const node = try page_mod.platformObject(page.realm, name);
        const wrapper = try v8.conversions.instanceToV8Checked(isolateOf(&page), node);
        const made = try entries();
        const met = cache.nodes_met_for_test;
        for (0..100) |_| try testing.expectEqual(wrapper, try v8.conversions.instanceToV8Checked(isolateOf(&page), node));
        errdefer std.debug.print("{s}: {d} of 100 were looked up\n", .{ name, cache.nodes_met_for_test - met });
        try testing.expectEqual(met, cache.nodes_met_for_test);
        try testing.expectEqual(made, try entries());
    }
    // Script reads the same objects.
    try ok(page.realm, "document.body.append(p); document.body.firstChild === p && p.parentNode === document.body && p.ownerDocument === d ? 'ok' : 'no'");
}

test "node650: an isolated world's wrapper of a node is its world's, and the page's beside it takes the one entry" {
    try worldKeepsItsOwn(false);
}

test "node650: DevTools' world, which reaches every origin, keeps its own wrappers as any world does" {
    try worldKeepsItsOwn(true);
}

/// Script of the page that reads a tree of another realm's by the page's own
/// getters.
const read_across =
    \\{ const get = (name) => Object.getOwnPropertyDescriptor(Node.prototype, name).get;
    \\  const first = get('firstChild'), next = get('nextSibling'), all = [];
    \\  for (let e = first.call(root); e; e = next.call(e)) all.push(e);
    \\  globalThis.all = all; }
;

fn giveTo(realm: runtime.Context, name: []const u8, from: runtime.Context, theirs: []const u8) !void {
    const value = try page_mod.global(from, theirs);
    defer ffi.v8_Global_Dispose(value);
    try page_mod.setGlobal(realm, name, value);
}

test "node650: a frame's node read by the page's script is the frame's object, whichever realm wrapped its kind before" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, helpers);
    const frame = try page.frameRealm();
    // The page knows the kind; the frame's realm does not yet.
    try ok(page.realm, "globalThis.mine = Array.from({ length: 10 }, () => document.createElement('p')); same(mine, HTMLParagraphElement.prototype)");
    try ok(frame, "globalThis.d = new Document(); globalThis.root = d.createElementNS('http://www.w3.org/1999/xhtml', 'div');" ++
        "for (let i = 0; i < 10; i++) root.appendChild(d.createElementNS('http://www.w3.org/1999/xhtml', 'q'));" ++
        "globalThis.proto = HTMLQuoteElement.prototype; 'ok'");
    try dropWrappers(&page);
    try giveTo(page.realm, "root", frame, "root");
    try giveTo(page.realm, "theirs", frame, "proto");
    // The frame's realm made its own ten: known there, by its own table.
    try testing.expectEqual(@as(i64, 10), try entriesOf(page.realm, read_across ++
        "\nHTMLQuoteElement.prototype === theirs ? 'one realm' : all.length !== 10 ? 'read ' + all.length : same(all, theirs)"));
    // And a kind only the page has wrapped is new to the frame's realm.
    try ok(frame, "root.textContent = ''; root.innerHTML = '<p></p>'.repeat(10); globalThis.proto = HTMLParagraphElement.prototype; 'ok'");
    try giveTo(page.realm, "theirs", frame, "proto");
    try testing.expectEqual(@as(i64, 9), try entriesOf(page.realm, read_across ++ "\nsame(all, theirs)"));
}

test "node650: a node of a template's inert document is an object of the page's realm" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, helpers);
    try ok(page.realm, "globalThis.t = document.createElement('template'); t.innerHTML = '<p></p>'.repeat(10); globalThis.root = t.content; 'ok'");
    // (And the inert document, which is asked for.)
    try testing.expectEqual(@as(i64, 10), try entriesOf(page.realm, read_across ++
        "\nroot.ownerDocument === document ? 'not inert' : all.length !== 10 ? 'read ' + all.length : same(all, HTMLParagraphElement.prototype)"));
    // Cloned from there into the page's document.
    try testing.expectEqual(@as(i64, 11), try entriesOf(page.realm, "root = document.importNode(t.content, true); 'ok'") +
        try entriesOf(page.realm, read_across ++ "\nall.some((e) => e.ownerDocument !== document) ? 'not adopted' : same(all, HTMLParagraphElement.prototype)"));
}

test "node650: the nodes of a subtree adopted from a frame are all objects of one realm, however each was wrapped" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, helpers);
    const frame = try page.frameRealm();
    try ok(frame, "globalThis.d = new Document(); globalThis.root = d.createElementNS('http://www.w3.org/1999/xhtml', 'div');" ++
        "root.innerHTML = '<p></p>'.repeat(10); 'ok'");
    try giveTo(page.realm, "root", frame, "root");
    const taken = try entriesOf(page.realm, "document.adoptNode(root); " ++ read_across ++
        "\nall.length !== 10 ? 'read ' + all.length : all.some((e) => e.ownerDocument !== document) ? 'not adopted' : same(all, Object.getPrototypeOf(all[0]))");
    try testing.expectEqual(@as(i64, 9), taken);
}

test "node650: a document's wrapper is a copy, `location` with it, and the long way's when an element of it has a name" {
    var page = try Page.make();
    defer page.end();
    try testing.expectEqual(@as(i64, 0), try entriesOf(page.realm, "globalThis.docs = Array.from({ length: 10 }, (_, i) => new DOMParser().parseFromString('<title>t' + i + '</title><form name=f' + i + '></form>', 'text/html'));" ++
        "docs.every((d, i) => Object.hasOwn(d, 'location') && d['f' + i] !== undefined && Object.getPrototypeOf(d) === Object.getPrototypeOf(docs[0])) ? 'ok' : 'a document without its own members'") -
        // (Each document's named form is a node like any other.)
        9);
    const without = "docs.every((d) => Object.hasOwn(d, 'location') && d.location === null && Object.keys(d).join() === 'location' && Object.getPrototypeOf(d) === Object.getPrototypeOf(docs[0])) ? 'ok' : 'a document without its location'";
    try testing.expectEqual(@as(i64, 10), try entriesOf(page.realm, "globalThis.docs = Array.from({ length: 10 }, () => new DOMParser().parseFromString('<p id=f></p>', 'text/html')); docs.some((d) => 'f' in d) ? 'an ID is no name' : " ++ without));
    // (The first of an interface is made the long way.)
    try testing.expectEqual(@as(i64, 9), try entriesOf(page.realm, "globalThis.docs = Array.from({ length: 10 }, () => document.implementation.createDocument(null, null)); docs.some((d) => !(d instanceof XMLDocument)) ? 'no XML document' : " ++ without));
}

test "node650: a constructor's receiver is the object V8 made for it" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, helpers);
    // The kinds are known: the entry is there to be taken by mistake.
    try ok(page.realm, "for (let i = 0; i < 2; i++) { document.createTextNode('a'); document.createComment('b'); document.createDocumentFragment(); } 'ok'");
    try testing.expectEqual(@as(i64, 0), try entriesOf(page.realm, "class T extends Text {} class C extends Comment {} " ++
        "const texts = Array.from({ length: 10 }, () => new Text('x')), subs = Array.from({ length: 10 }, () => new T('x')), comments = Array.from({ length: 10 }, () => new C('x'));" ++
        "[same(texts, Text.prototype), same(subs, T.prototype), same(comments, C.prototype), same(Array.from({ length: 10 }, () => new DocumentFragment()), DocumentFragment.prototype)].find((v) => v !== 'ok') ?? 'ok'"));
}

test "node650: a node kept for pending activity before script saw it is wrapped the long way, and its wrapper stays while it is kept" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 3; i++) document.createElement('div'); 'ok'");
    const kept = try nativeDiv(&page);
    defer letGo(kept);
    const other = try nativeDiv(&page);
    defer letGo(other);
    try engine.keepPlatformObjectAliveChecked(kept);
    const before = try entries();
    for ([_]*runtime.Instance{ kept, other }, [_][]const u8{ "kept", "other" }) |node, name| {
        const held = try engine.retainValue(page.realm, .{ .instance = node });
        defer held.release();
        try page_mod.setGlobal(page.realm, name, @ptrCast(@alignCast(held.value.handle.ptr)));
    }
    try testing.expectEqual(@as(i64, 1), try entries() - before);
    try ok(page.realm, "kept.mark = 'kept'; other.mark = 'other'; delete globalThis.kept; delete globalThis.other; 'ok'");
    fullGC(&page);
    // The keep's root held one; nothing held the other.
    try testing.expect(engine.hasWrapper(kept));
    try testing.expect(!engine.hasWrapper(other));
    engine.releasePlatformObject(kept);
    fullGC(&page);
    try testing.expect(!engine.hasWrapper(kept));
}

test "node650: an edge drawn from a node before script saw it is on its wrapper" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 3; i++) document.createElement('div'); 'ok'");
    const owner = try nativeDiv(&page);
    defer letGo(owner);
    const child = try nativeDiv(&page);
    defer letGo(child);
    // The child is a node, as the owner is, because nodes take the short way;
    // the edge is drawn once and ends with the test.
    try engine.traceChildChecked(owner, child, .{ .name = "node650_one_entry", .to_node = .written_once });
    const before = try entries();
    {
        const held = try engine.retainValue(page.realm, .{ .instance = owner });
        defer held.release();
        try page_mod.setGlobal(page.realm, "owner", @ptrCast(@alignCast(held.value.handle.ptr)));
    }
    try testing.expectEqual(@as(i64, 0), try entries() - before);
    // Nothing but the edge from the owner's wrapper holds the child's.
    try testing.expect(engine.hasWrapper(child));
    fullGC(&page);
    try testing.expect(engine.hasWrapper(child));
    try ok(page.realm, "delete globalThis.owner; 'ok'");
    fullGC(&page);
    try testing.expect(!engine.hasWrapper(child));
}

test "node650: a node below another that keeps values for script before it has a wrapper gets one young collections keep" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 3; i++) document.createElement('b'); 'ok'");
    // Children removed under an observer of their subtree: a transient registered
    // observer is on each, and script never saw one.
    try ok(page.realm, "globalThis.root = document.createElement('div'); root.innerHTML = '<b></b><b></b>'; globalThis.other = document.createElement('p'); 'ok'");
    const root = baseOf(try page_mod.platformObject(page.realm, "root"));
    const alone = root.firstChild().?;
    const below = alone.next_sibling.?;
    for ([_]*dom.NodeBase{ alone, below }) |node| dom.refcount.holderRef(node);
    defer for ([_]*dom.NodeBase{ alone, below }) |node| dom.refcount.holderDeref(node);
    try ok(page.realm, "globalThis.mo = new MutationObserver(() => {}); mo.observe(root, { childList: true, subtree: true }); root.textContent = ''; 'ok'");
    // The engine puts one of them below another node.
    _ = try dom.mutation.append(below, baseOf(try page_mod.platformObject(page.realm, "other")));

    const before = try entries();
    for ([_]*dom.NodeBase{ alone, below }, [_][]const u8{ "alone", "below" }) |node, name| {
        try testing.expect(!engine.hasWrapper(node.instance()));
        const held = try engine.retainValue(page.realm, .{ .instance = node.instance() });
        defer held.release();
        try page_mod.setGlobal(page.realm, name, @ptrCast(@alignCast(held.value.handle.ptr)));
    }
    // The one below another takes the long way.
    try testing.expect(try entries() - before <= 1);
    try ok(page.realm, "const right = alone.localName === 'b' && other.firstChild === below; delete globalThis.alone; delete globalThis.below; right ? 'ok' : 'other nodes'");
    try dropWrappers(&page);
    // The walk of a tree begins at its root, whether that has a wrapper or not, and comes to what is below it by the
    // wrappers there (dom.wrapper_tracing.stay; GitHub #947).
    try testing.expect(!engine.hasWrapper(alone.instance()));
    try testing.expect(engine.hasWrapper(below.instance()));
}

const BareWindow = struct {
    fn create(r: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
        return interfaces.Window.init(testing.allocator, r) catch null;
    }
};

test "node650: no node is wrapped once its agent runs no more script, whatever its realm knows" {
    test_process.start();
    const own_runtime = test_process.OwnRuntime.begin(testing.allocator);
    defer own_runtime.end();
    // An agent of the test's own, whose window shows no document: the end of
    // its wrappers comes before its realm's here, and ends every keep.
    const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .allocator = testing.allocator });
    defer engine.destroyAgent(agent);
    const realm = try engine.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = agent,
        .allocator = testing.allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://node650.test",
        .create_global_object = BareWindow.create,
    });
    defer engine.destroyWindowRealm(realm, .global_detached);
    const xhtml = "http://www.w3.org/1999/xhtml";
    try ok(realm, "globalThis.d = new Document(); for (let i = 0; i < 3; i++) d.createElementNS('" ++ xhtml ++ "', 'div'); 'ok'");
    const document = try page_mod.platformObject(realm, "d");
    const div = try interfaces.Document.call_createElementNS(document, runtime.DOMString.initInterned(xhtml), runtime.DOMString.initInterned("div"), .{ .was_passed = false, .value = undefined });
    _ = dom.refcount.claimCreatorReference(baseOf(div));
    defer letGo(div);
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
    const entered = ffi.v8_Isolate_GetCurrent() != isolate;
    if (entered) ffi.v8_Isolate_Enter(isolate);
    defer if (entered) ffi.v8_Isolate_Exit(isolate);
    // The kind is known: only the agent's end stands in the way.
    const before = try entries();
    {
        const held = try engine.retainValue(realm, .{ .instance = div });
        held.release();
    }
    try testing.expectEqual(@as(i64, 1), try entries() - before);
    engine.releaseNodeWrappers(agent);
    try testing.expect(!engine.hasWrapper(div));
    const answer = try v8.conversions.instanceToV8Checked(isolate, div);
    try testing.expect(ffi.v8_Value_IsUndefined(answer));
    ffi.v8_Value_Dispose(answer);
    try testing.expectEqual(@as(i64, 1), try entries() - before);
    try testing.expect(!engine.hasWrapper(div));
}

test "node650: a node whose realm has ended is wrapped in the realm that reads it" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, helpers);
    const frame = try page.realmWith(.{});
    var ended = false;
    defer if (!ended) engine.destroyWindowRealm(frame, .global_detached);
    try ok(frame, "globalThis.d = new Document(); globalThis.root = d.createElementNS('http://www.w3.org/1999/xhtml', 'div');" ++
        "root.innerHTML = '<p></p>'.repeat(10); for (let i = 0; i < 3; i++) root.childNodes[i]; 'ok'");
    try giveTo(page.realm, "root", frame, "root");
    engine.destroyWindowRealm(frame, .global_detached);
    ended = true;
    // The frame's table went with its realm: these are the page's.
    const before = try entries();
    try ok(page.realm, read_across ++ "\nall.length !== 10 ? 'read ' + all.length : same(all.slice(3), HTMLParagraphElement.prototype)");
    try testing.expectEqual(@as(i64, 0), try entries() - before);
}
