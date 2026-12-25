//! The storage of a document's dead elements is its next elements' (GitHub #650; runtime.DeadStorage, dom.prepared_elements).
//!
//! A page that draws a list again for each message drops as many elements as it makes. Their blocks went through the heap
//! each time: 750 of the 2,551 instructions of createElement with the element's death. What this file pins, beside
//! tests/runtime/node650_dead_storage_test.zig:
//! - it engages: past the first collection a page that goes on making and dropping an element asks the heap for few;
//! - the storage goes to an element of the same interface of the same document and to nothing else;
//! - an element made in it is one as any other, whatever was done to the dead one;
//! - it is free memory: neither the DOM's figure nor the count of live objects has it;
//! - it goes: at the next safe point that frees many others if the page made none (a few leave it, ins653_reused_copies_test.zig, and
//!   so does a collection right behind another), when the event loop is idle, at a critical memory-pressure event, and with the document.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const html = @import("html");
const platform = @import("platform");
const give_up = @import("give_up");
const memory_release = h.browser_mod.memory_release;
const prepared_elements = dom.prepared_elements;

/// Elements a round makes and drops.
const round_size = 5000;

fn round(comptime document: []const u8, comptime name: []const u8) []const u8 {
    return "(function () { for (let i = 0; i < 5000; i++) " ++ document ++ ".createElement('" ++ name ++ "'); })();";
}

fn scopeOf(page: h.Page) !*runtime.BrowserScope {
    return runtime.BrowserScope.ofInstance((try page.node("document")).instance());
}

/// The heap's pairs a script asked for.
fn askedOf(scope: *runtime.BrowserScope, page: h.Page, source: []const u8) !usize {
    const before = scope.slab.stats().total_allocated;
    try page.run(source);
    return scope.slab.stats().total_allocated - before;
}

fn openPage() !h.Page {
    const page = try h.Page.open();
    errdefer page.close();
    // The first of each name is made by the steps; the next prepares.
    try page.run("globalThis.inert = document.implementation.createHTMLDocument(''); for (const d of [document, inert]) for (const name of ['div', 'span', 'p']) { d.createElement(name); d.createElement(name); }");
    return page;
}

/// Whether the last safe point put what waits for a document's next elements of some name into the order of its addresses, which one in eight
/// does where most of them lie apart (dead_storage.zig, "SIDE BY SIDE").
fn putInOrder(page: h.Page) bool {
    const queue = (page.browser.event_loop orelse return false).deferred_teardown orelse return false;
    var at = (queue.dead_nodes orelse return false).nodes.first;
    while (at) |one| : (at = one.next_busy) if (one.since_ordered == 0) return true;
    return false;
}

fn engages() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    try testing.expect(try askedOf(scope, page, round("document", "div")) >= round_size);
    var most_asked: usize = 0;
    var ordered = [_]bool{ false, false };
    for (0..10) |i| {
        try page.run("TestUtils.gc();");
        ordered = .{ ordered[1], putInOrder(page) };
        const resting = prepared_elements.resting(scope);
        // The last few a loop made may be named by a register still. The newest thousand of the period before wait on, beside
        // these, once a loop took all that it could.
        errdefer std.debug.print("round {d}: {d} wait, and at most {d} were asked for before; put in order at the last safe points: {any}\n", .{ i, resting, most_asked, ordered });
        try testing.expect(resting >= round_size - 100 and resting <= round_size + 100 + 1040);
        const asked = try askedOf(scope, page, round("document", "div"));
        most_asked = @max(most_asked, asked);
        // All but the newest thousand of the first period were written into dead ones; and once those are old enough, all. But the newest
        // that waited beside others which were put in order go back to the heap at the next safe point, and the round after that asks for
        // as many again.
        try testing.expect(asked <= 1200);
        if (i >= 3 and !ordered[0]) try testing.expect(asked <= 200);
    }
}

test "node650: past the first collection a page that makes and drops an element asks the heap for few" {
    try h.onFreshThread(engages);
}

fn staysInItsKind() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    try page.run(round("document", "div"));
    try page.run("TestUtils.gc();");
    try testing.expect(prepared_elements.resting(scope) >= round_size - 100);
    // Another interface, though its State is the same size, and the same interface in another document.
    try testing.expect(try askedOf(scope, page, round("document", "span")) >= round_size);
    try testing.expect(try askedOf(scope, page, round("inert", "div")) >= round_size);
    try testing.expect(prepared_elements.resting(scope) >= round_size - 100);
    // Text and a clone never take one: they are the heap's.
    try testing.expect(try askedOf(scope, page, "(function () { for (let i = 0; i < 1000; i++) document.createTextNode('t'); })();") >= 1000);
    try testing.expect(try askedOf(scope, page, round("document", "div")) <= 1200);
}

test "node650: a dead element's storage goes to its own interface in its own document alone" {
    try h.onFreshThread(staysInItsKind);
}

fn isWhole() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    // What dies had been anything but new: attributes, a style, children, a listener, a parent, a shadow root.
    try page.run(
        \\globalThis.use = function (d) {
        \\  d.id = 'x' + (d.n = 1); d.className = 'a b'; d.style.color = 'red'; d.textContent = 'text'; d.setAttribute('data-x', '1');
        \\  return d;
        \\};
        \\(function () { for (let i = 0; i < 5000; i++) { const d = document.createElement('div'); if (i % 3 === 0) use(d); if (i % 7 === 0) d.addEventListener('click', () => {}); if (i % 11 === 0) d.attachShadow({ mode: 'open' }); if (i % 5 === 0) { d.append('t'); d.firstChild.remove(); } } })();
        \\TestUtils.gc();
    );
    try testing.expect(prepared_elements.resting(scope) >= 1000);
    const said = try h.engine.evaluateClassicScriptToString(page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 =
        \\(function () {
        \\  const wrong = [], all = [];
        \\  for (let i = 0; i < 3000; i++) {
        \\    const d = document.createElement('div');
        \\    if (d.attributes.length || d.firstChild || d.parentNode || d.isConnected || d.shadowRoot || d.n || d.id || d.className || d.style.cssText || d.ownerDocument !== document || d.outerHTML !== '<div></div>') wrong.push(i);
        \\    all.push(use(d));
        \\  }
        \\  if (new Set(all).size !== 3000) wrong.push('not each its own');
        \\  document.body.append(...all);
        \\  if (document.querySelectorAll('div.a[data-x]').length !== 3000 || document.body.textContent !== 'text'.repeat(3000)) wrong.push('the tree');
        \\  document.body.replaceChildren();
        \\  return wrong.length ? wrong.slice(0, 5).join() : 'ok';
        \\})()
    }, "", null, testing.allocator, .{ .report = ignore });
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("ok", said);
}

fn ignore(_: ?*anyopaque, _: *const h.engine.ErrorInfo) void {}

test "node650: an element made in a dead one's storage is a new element, whatever the dead one was" {
    try h.onFreshThread(isWhole);
}

fn isFreeMemory() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    try page.run("TestUtils.gc(); TestUtils.gc();");
    const held = scope.dom_memory.held();
    const live = scope.slab.stats().currently_allocated;
    const nodes = dom.instance_bridge.entryCount(scope);
    try page.run(round("document", "div"));
    try testing.expect(scope.dom_memory.held() >= held + round_size * 100);
    try page.run("TestUtils.gc();");
    try testing.expect(prepared_elements.resting(scope) >= round_size - 100);
    try testing.expect(scope.dom_memory.held() <= held + 100 * 400);
    try testing.expect(scope.slab.stats().currently_allocated <= live + 200);
    try testing.expect(dom.instance_bridge.entryCount(scope) <= nodes + 100);
}

test "node650: storage that waits is free memory in the DOM's figure and no object in any count" {
    try h.onFreshThread(isFreeMemory);
}

fn goes() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    const loop = page.browser.event_loop orelse return error.NoEventLoop;
    var hold: memory_release.HoldOff = .{};
    // A release of memory is held off throughout: the storage does not wait for one.
    hold.not_before_ns.store(std.math.maxInt(i64) / 2, .release);
    const gate: memory_release.Gate = .{ .hold = &hold };
    // (A critical notice starts one all the same, on a thread that writes into the record when it is done.)
    defer gate.settle();
    loop.memory_gate = gate;

    // The next safe point that frees as many of others, which no storage waits for. Not one of a collection right behind the first.
    try page.run(round("document", "div"));
    try page.run("TestUtils.gc();");
    try testing.expect(prepared_elements.resting(scope) >= round_size - 100);
    try page.run("TestUtils.gc(); TestUtils.gc();");
    try testing.expect(prepared_elements.resting(scope) >= round_size - 100);
    try page.run("document.body.innerHTML = '<b></b>'.repeat(5000); for (const e of document.body.children) e.nodeType; document.body.textContent = ''; TestUtils.gc();");
    try testing.expectEqual(@as(usize, 0), prepared_elements.resting(scope));

    // An idle event loop.
    try page.run(round("document", "div"));
    try page.run("TestUtils.gc();");
    try testing.expect(prepared_elements.resting(scope) >= round_size - 100);
    const deadline: give_up.Deadline = .default();
    while (prepared_elements.resting(scope) != 0) {
        deadline.check("the idle loop to give the storage back") catch return error.NeverGivenBack;
        _ = loop.runOnceBlocking(5);
    }

    // A critical memory-pressure event.
    try page.run(round("document", "div"));
    try page.run("TestUtils.gc();");
    try testing.expect(prepared_elements.resting(scope) >= round_size - 100);
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const event: platform.PlatformEvent = .{ .kind = .memory_pressure, .memory_pressure = .critical };
    platform.adapter.postEvent(html.platform_state.of(realm) orelse return error.NoBrowserPlatform, &event);
    _ = try page.browser.runEventLoopUntilIdle(give_up.hostCall(60_000));
    try testing.expectEqual(@as(usize, 0), prepared_elements.resting(scope));
}

test "node650: storage nobody took goes at the next safe point, on an idle turn and at a critical memory-pressure event" {
    try h.onFreshThread(goes);
}

fn goesWithTheDocument() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    try page.run("globalThis.other = document.implementation.createHTMLDocument(''); other.createElement('div'); other.createElement('div');");
    try page.run(round("other", "div"));
    try page.run("TestUtils.gc();");
    try testing.expect(prepared_elements.resting(scope) >= round_size - 100);
    const before = scope.slab.stats().currently_allocated;
    try page.run("other = null; TestUtils.gc(); TestUtils.gc();");
    try testing.expectEqual(@as(usize, 0), prepared_elements.resting(scope));
    try testing.expect(scope.slab.stats().currently_allocated <= before);
}

test "node650: a document's storage goes with it" {
    try h.onFreshThread(goesWithTheDocument);
}
