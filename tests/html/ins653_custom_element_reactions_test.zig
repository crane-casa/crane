//! What a custom element reaction costs while it waits, and what keeps the things it will hand to script (lane ins653,
//! GitHub #653).
//!
//! [CEReactions] queues a reaction for each insertion, removal and attribute change of a custom element, and empties the
//! queue before the call returns, so this work is done once for every change a page makes. A reaction took a block and a
//! strong handle on its callback, and a queued element a strong handle on its wrapper. The standard asks for none of them:
//! the element, its definition and the definition's functions are there already, and that they are not garbage while work
//! waits is one question a collection asks.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");
const runtime = @import("runtime");
const dom = @import("dom");
const h = @import("refcount_holders_helpers.zig");
const bind621_page = @import("bind621_page.zig");

/// The blocks made through `allocator`; the Browser's threads share it.
const Counting = struct {
    child: std.mem.Allocator,
    made: std.atomic.Value(usize) = .init(0),

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, address: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        _ = self.made.fetchAdd(1, .monotonic);
        return self.child.rawAlloc(len, alignment, address);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, address: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        return self.child.rawResize(memory, alignment, len, address);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, address: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        return self.child.rawRemap(memory, alignment, len, address);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, address: usize) void {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.child.rawFree(memory, alignment, address);
    }
};

/// This Browser's own: V8's used global handle bytes of the isolate entered on this thread (its top-level realm keeps it
/// entered here).
fn handleBytes() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| {
        if (std.mem.eql(u8, counter.name, "global_handle_bytes")) return counter.value;
    }
    return error.NoCounter;
}

fn instanceOf(node: *dom.NodeBase) *runtime.Instance {
    return @ptrCast(@alignCast(dom.instance_bridge.getInstance(node).?));
}

/// 1,000 custom elements in a tree no document has, so none has a reaction yet.
const a_thousand =
    \\globalThis.calls = 0;
    \\customElements.define('wait-er', class extends HTMLElement { connectedCallback() { calls += 1; } });
    \\globalThis.tree = new DocumentFragment();
    \\for (let i = 0; i < 1000; i++) tree.appendChild(document.createElement('wait-er'));
    \\0;
;

/// Queued from native code, outside every [CEReactions] scope, the reactions wait in the backup element queue: the
/// checkpoint at the end of the next script invokes them.
fn expectCalls(page: h.Page, comptime calls: []const u8) !void {
    try page.run("0;");
    try page.run("if (calls !== " ++ calls ++ ") throw new Error('calls ' + calls); 0;");
}

fn waitingElementsTakeNoHandle() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(a_thousand);
    const tree = try page.node("tree");
    const before = try handleBytes();
    // The bytes are this page's: a value held is one more.
    const held = try page.browser.evaluateScript("tree");
    const one = try handleBytes() - before;
    held.release();
    try testing.expect(one > 0);

    var child = tree.firstChild();
    while (child) |node| : (child = node.next_sibling) dom.custom_elements.enqueueCallback(instanceOf(node), .connected, .none);
    const taken = @divTrunc(try handleBytes() - before, one);
    if (taken != 0) {
        std.debug.print("1,000 elements with a reaction waiting hold {d} handles\n", .{taken});
        return error.WaitingReactionsTakeHandles;
    }
    try expectCalls(page, "1000");
}

test "a thousand custom elements with a reaction waiting take no engine handle" {
    try h.onFreshThread(waitingElementsTakeNoHandle);
}

fn waitingReactionsTakeNoBlockEach() !void {
    var counting: Counting = .{ .child = testing.allocator };
    const browser = try browser_mod.Browser.init(counting.allocator(), .{ .snapshot_path = "", .enable_test_utils = true });
    const page: h.Page = .{ .browser = browser };
    defer page.close();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
    try page.run(a_thousand);
    const element = instanceOf((try page.node("tree")).firstChild().?);

    const before = counting.made.load(.monotonic);
    for (0..1000) |_| dom.custom_elements.enqueueCallback(element, .connected, .none);
    const made = counting.made.load(.monotonic) - before;
    // The list they are in grows; nothing else is made.
    if (made >= 100) {
        std.debug.print("1,000 reactions waiting for one element are {d} blocks\n", .{made});
        return error.WaitingReactionsTakeBlocks;
    }
    try expectCalls(page, "1000");
}

test "a thousand reactions waiting for one custom element are no block each" {
    try h.onFreshThread(waitingReactionsTakeNoBlockEach);
}

/// Two full collections, which run no script and so no checkpoint: what waits keeps waiting.
fn collectNow(realm: runtime.Context) !void {
    const Collect = struct {
        fn run(data: ?*anyopaque) void {
            const agent: *runtime.Agent = @ptrCast(@alignCast(data.?));
            engine.requestGarbageCollection(agent);
            engine.requestGarbageCollection(agent);
        }
    };
    try engine.runInRealm(realm, Collect.run, realm.agent orelse return error.NoAgent);
}

fn waitingReactionsKeepWhatTheyHandOver() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.seen = [];
        \\customElements.define('kept-one', class extends HTMLElement {
        \\  connectedCallback() { seen.push('connected ' + this.mark + ' ' + (this.constructor === customElements.get('kept-one'))); }
        \\  attributeChangedCallback(name, before, after) { seen.push([name, before, after].join('>')); }
        \\  static observedAttributes = ['title'];
        \\});
        \\globalThis.one = document.createElement('kept-one');
        \\one.mark = 'mine';
        \\{
        \\  // Nothing keeps this registry but the element made with it.
        \\  const own = new CustomElementRegistry();
        \\  own.define('kept-two', class extends HTMLElement { connectedCallback() { seen.push('scoped ' + this.mark); } });
        \\  globalThis.two = document.createElement('kept-two', { customElementRegistry: own });
        \\  two.mark = 'too';
        \\}
        \\0;
    );
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const one = instanceOf(try page.node("one"));
    const two = instanceOf(try page.node("two"));
    const global = try page.browser.evaluateScript("globalThis");
    defer global.release();

    dom.custom_elements.enqueueCallback(one, .connected, .none);
    dom.custom_elements.enqueueCallback(one, .attribute_changed, .{ .attribute_changed = .{ .local_name = "title", .old_value = "before", .new_value = "after", .namespace = null } });
    dom.custom_elements.enqueueCallback(two, .connected, .none);
    // From here on only the reactions that wait have the two elements.
    try engine.setProperty(realm, global.borrow(), "one", .null);
    try engine.setProperty(realm, global.borrow(), "two", .null);
    try collectNow(realm);
    try collectNow(realm);

    try page.run("0;");
    try page.run("if (seen.join() !== 'connected mine true,title>before>after,scoped too') throw new Error(seen.join()); 0;");
}

test "what a waiting reaction will hand to script survives a collection: the element's own object and its class's functions" {
    try h.onFreshThread(waitingReactionsKeepWhatTheyHandOver);
}

test "a lifecycle callback whose arguments are no text is called by one call into the engine" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try bind621_page.Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.heard = [];
        \\customElements.define('x-c', class extends HTMLElement {
        \\  connectedCallback() { heard.push(this === c ? 'in' : 'in?'); return heard; }
        \\  disconnectedCallback() { heard.push('out' + arguments.length); }
        \\  adoptedCallback(from, to) { heard.push(from === doc && to === away ? 'adopted' : 'adopted?'); }
        \\});
        \\globalThis.c = doc.createElement('x-c'); globalThis.away = doc.implementation.createHTMLDocument(''); globalThis.reported = [];
        \\window.onerror = (message) => { reported.push(message); return true; };
        \\'ok'
    );
    const before = try fixture.counter("callback_one_call_invokes");
    try fixture.expectOk("for (let i = 0; i < 50; i++) { el.appendChild(c); el.removeChild(c); } heard.length === 100 && heard.every((x, i) => x === (i % 2 ? 'out0' : 'in')) ? 'ok' : heard.join()");
    try testing.expectEqual(before + 100, try fixture.counter("callback_one_call_invokes"));
    try fixture.expectOk("heard.length = 0; away.adoptNode(c); heard.join() === 'adopted' ? 'ok' : heard.join()");
    try testing.expectEqual(before + 101, try fixture.counter("callback_one_call_invokes"));
    // One that throws is reported for its realm, and the next one runs.
    try fixture.expectOk(
        \\customElements.define('x-t', class extends HTMLElement { connectedCallback() { heard.push('threw'); throw new Error('of a callback'); } disconnectedCallback() { heard.push('gone'); } });
        \\heard.length = 0; const t = doc.createElement('x-t'); el.append(t); t.remove();
        \\heard.join() === 'threw,gone' && reported.length === 1 && reported[0].endsWith('of a callback') ? 'ok' : heard.join() + ' ' + reported.join()
    );
}

test "a lifecycle callback with no argument that a script wrote is called by the short call, and any other as before" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try bind621_page.Fixture.start();
    defer fixture.stop();
    // A function of this realm, one of another, a bound one, a proxy, and two built-in ones that say nothing.
    try fixture.expectOk(
        \\globalThis.heard = [];
        \\globalThis.frame = doc.body.appendChild(doc.createElement('iframe')).contentWindow;
        \\frame.heard = heard;
        \\const define = (name, connected, disconnected) => customElements.define(name, class extends HTMLElement { get connectedCallback() { return connected; } get disconnectedCallback() { return disconnected; } });
        \\const own = function () { heard.push(this.localName + arguments.length); }, gone = function () { heard.push('gone' + arguments.length); };
        \\define('x-own', own, gone);
        \\define('x-frame', frame.eval("(function () { heard.push(this.localName + arguments.length + (globalThis === window && window !== parent)); })"), gone);
        \\define('x-bound', own.bind({ localName: 'bound' }), gone);
        \\define('x-proxy', new Proxy(own, {}), gone);
        \\define('x-builtin', Array.prototype.at, Array.prototype.indexOf);
        \\globalThis.run = (name) => { const c = doc.createElement(name); heard.length = 0; for (let i = 0; i < 50; i++) { el.appendChild(c); el.removeChild(c); } return heard.length + ' ' + [...new Set(heard)].join(); };
        \\'ok'
    );
    for ([_]struct { name: []const u8, heard: []const u8, short: i64 }{
        .{ .name = "x-own", .heard = "100 x-own0,gone0", .short = 100 },
        .{ .name = "x-frame", .heard = "100 x-frame0true,gone0", .short = 100 },
        .{ .name = "x-bound", .heard = "100 bound0,gone0", .short = 50 },
        .{ .name = "x-proxy", .heard = "100 x-proxy0,gone0", .short = 50 },
        .{ .name = "x-builtin", .heard = "0 ", .short = 0 },
    }) |case| {
        const before = try fixture.counter("callback_known_calls");
        errdefer std.debug.print("{s}\n", .{case.name});
        const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ const said = run('{s}'); return said === '{s}' ? 'ok' : said; }})()", .{ case.name, case.heard });
        defer testing.allocator.free(script);
        try fixture.expectOk(script);
        try testing.expectEqual(case.short, try fixture.counter("callback_known_calls") - before);
    }
    // One that throws is reported, one that takes its element out and drops it is over before the next, and one that puts a
    // third in runs its reaction inside its own.
    try fixture.expectOk(
        \\heard.length = 0; globalThis.reported = []; window.onerror = (message) => { reported.push(message); return true; };
        \\customElements.define('x-throws', class extends HTMLElement { connectedCallback() { heard.push('threw'); throw new Error('of a callback'); } disconnectedCallback() { heard.push('left'); } });
        \\customElements.define('x-leaves', class extends HTMLElement { connectedCallback() { heard.push('here'); this.remove(); heard.push(this.isConnected + ''); } disconnectedCallback() { heard.push('left'); } });
        \\customElements.define('x-nests', class extends HTMLElement { connectedCallback() { heard.push('outer'); this.append(doc.createElement('x-leaves')); heard.push('done'); } });
        \\const t = doc.createElement('x-throws'); el.append(t); t.remove();
        \\el.append(doc.createElement('x-leaves'));
        \\el.append(doc.createElement('x-nests')); el.lastChild.remove();
        \\heard.join() === 'threw,left,here,left,false,outer,here,left,false,done' && reported.length === 1 && reported[0].endsWith('of a callback') ? 'ok' : heard.join() + ' ' + reported.join()
    );
}
