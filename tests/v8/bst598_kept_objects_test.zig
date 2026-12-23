//! Lane bst598 (GitHub #764): `element.style`'s object has no native half, and its element keeps it - by a droppable hold of
//! the agent's hold slab, in one word of the node's rare data (src/runtime/engines/v8/held_objects.zig, "Kept objects").
//!
//! What must hold, in each order the two objects of a pair - the element's wrapper and the style object - can die in:
//! - the style object keeps the element: a page that has only `element.style` can go on using it;
//! - the element keeps the style object while script could tell it from another: what a page put on it is there at the next
//!   read, whatever collections ran;
//! - one that script could not tell from the next goes in a young collection, and the next read makes another in the same
//!   cell;
//! - an element and its style object nothing reaches go together, in the collection that takes the element's wrapper;
//! - a full collection that takes the object without the element leaves the element no handle V8 freed.

const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const v8 = @import("v8");
const ffi = v8.ffi;

const DeferredTeardown = runtime.gc.DeferredTeardown;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn reporter(self: *Reports) engine.Reporter {
        return .{ .report = report, .host = self };
    }
};

const Page = struct {
    agent: *engine.Agent,
    realm: runtime.Context,
    queue: *DeferredTeardown,

    fn open(queue: *DeferredTeardown) !Page {
        test_process.start();
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .host = null, .deferred_teardown = queue, .allocator = std.heap.c_allocator });
        errdefer engine.destroyAgent(agent);
        const realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = std.heap.c_allocator, .from_snapshot = false, .timer = null, .origin = "https://bst598.test", .create_global_object = WindowHost.createGlobalObject });
        const page: Page = .{ .agent = agent, .realm = realm, .queue = queue };
        errdefer page.close();
        // One of each made before anything is counted: the realm's prepared objects, the agent's hold slab.
        try page.run("globalThis.doc = new Document().implementation.createHTMLDocument(''); globalThis.first = doc.createElement('p'); first.style.color;");
        return page;
    }

    fn close(self: Page) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
        engine.destroyAgent(self.agent);
    }

    fn isolate(self: Page) *ffi.Isolate {
        return @ptrCast(@alignCast(self.agent));
    }

    fn evaluate(self: Page, source: []const u8) !engine.Owned {
        var reports: Reports = .{};
        const held = try engine.evaluateClassicScript(self.realm, .{ .utf8 = source }, "", null, reports.reporter());
        errdefer held.release();
        if (reports.count != 0) {
            std.debug.print("script: {s}\n", .{source});
            return error.Threw;
        }
        return held;
    }

    fn run(self: Page, source: []const u8) !void {
        (try self.evaluate(source)).release();
    }

    /// `source` evaluates to true.
    fn expect(self: Page, source: []const u8) !void {
        const held = try self.evaluate(source);
        defer held.release();
        if (!engine.toBoolean(self.realm, held.value)) {
            std.debug.print("does not hold: {s}\n", .{source});
            return error.TestExpectedTrue;
        }
    }

    /// The instance of the node `source` evaluates to.
    fn node(self: Page, source: []const u8) !*runtime.Instance {
        const held = try self.evaluate(source);
        defer held.release();
        return engine.convertToPlatformObject(self.realm, held.value) orelse error.NotAPlatformObject;
    }

    fn isHeldObject(self: Page, source: []const u8) !bool {
        const held = try self.evaluate(source);
        defer held.release();
        const entered = self.enter();
        defer self.leave(entered);
        return engine.objectKind(self.realm, held.value) == .platform_object;
    }

    fn enter(self: Page) bool {
        const entered = ffi.v8_Isolate_GetCurrent() != self.isolate();
        if (entered) ffi.v8_Isolate_Enter(self.isolate());
        return entered;
    }

    fn leave(self: Page, entered: bool) void {
        if (entered) ffi.v8_Isolate_Exit(self.isolate());
    }

    /// Full collections, their releases drained and the garbage trees freed. No compile of V8's is under way in them: one on
    /// another thread holds the function it compiles and what that names, through as many collections as it takes - every
    /// element of `globalThis.all`, which a test had let go of the line before (GitHub #838 was the same).
    fn fullGC(self: Page) void {
        self.finishCompiles();
        ffi.v8_Isolate_RequestGarbageCollection(self.isolate());
        ffi.v8_Isolate_RequestGarbageCollection(self.isolate());
        self.pump();
        self.queue.drainAll();
    }

    fn finishCompiles(self: Page) void {
        const entered = self.enter();
        defer self.leave(entered);
        ffi.v8_test_Isolate_FinishConcurrentCompiles(self.isolate());
    }

    /// Young collections, the agent's safe point and its queue. No compile of V8's either (`fullGC`).
    fn minorGC(self: Page) !void {
        self.finishCompiles();
        const entered = self.enter();
        defer self.leave(entered);
        const before = ffi.v8_Debug_MinorGCCount(self.isolate());
        ffi.v8_test_Isolate_MinorGC(self.isolate(), 4);
        try testing.expect(ffi.v8_Debug_MinorGCCount(self.isolate()) >= before + 4);
        self.pump();
        self.queue.drainAll();
    }

    fn pump(self: Page) void {
        const entered = self.enter();
        defer self.leave(entered);
        while (ffi.v8_Platform_PumpMessageLoop(self.isolate())) {}
    }

    /// The agent's traced holds: cells in use.
    fn holds(self: Page) u64 {
        var live: u64 = 0;
        ffi.v8_test_TracedHolds_Stats(self.isolate(), &live, null, null);
        return live;
    }
};

/// The hold `element` keeps its style object by, or null.
fn holdOf(element: *runtime.Instance) ?engine.TracedHold {
    const node = dom.instance_bridge.getNodeBase(element) orelse return null;
    return .{ .handle = dom.node_rare_data.get(node.rare, .style_object) orelse return null };
}

test "bst598 kept: an element's style is one object with no instance, whatever family the element is of" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    try page.run(
        \\globalThis.html = doc.createElement('div');
        \\globalThis.svg = doc.createElementNS('http://www.w3.org/2000/svg', 'g');
        \\globalThis.math = doc.createElementNS('http://www.w3.org/1998/Math/MathML', 'mi');
    );
    for ([_][]const u8{ "html", "svg", "math" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        const element = try page.node(name);
        try testing.expect(holdOf(element) == null);
        var buffer: [512]u8 = undefined;
        const before = page.holds();
        try testing.expect(try page.isHeldObject(try std.fmt.bufPrint(&buffer, "{s}.style", .{name})));
        try testing.expectEqual(before + 1, page.holds());
        try testing.expect(!holdOf(element).?.isEmpty());
        try page.expect(try std.fmt.bufPrint(&buffer, "{0s}.style === {0s}.style && {0s}.style instanceof CSSStyleProperties && Object.getPrototypeOf({0s}.style) === CSSStyleProperties.prototype", .{name}));
        try page.expect(try std.fmt.bufPrint(&buffer, "{0s}.style.color = 'red', {0s}.getAttribute('style') === 'color: red;' && {0s}.style.color === 'red' && {0s}.style.length === 1 && {0s}.style[0] === 'color'", .{name}));
        try testing.expectEqual(before + 1, page.holds());
        // An element's rare block has one word for it, and nothing else of its.
        try testing.expect(dom.node_rare_data.keptGet(dom.instance_bridge.getNodeBase(element).?.rare, .style) == null);
        try testing.expect(dom.node_rare_data.keptGet(dom.instance_bridge.getNodeBase(element).?.rare, .inline_style) == null);
    }
    try testing.expectEqual(@as(usize, 16), dom.node_rare_data.of(try page.node("html")).blockBytes());
    // Two elements' are two objects.
    try page.expect("html.style !== svg.style && html.style !== doc.createElement('div').style");
}

test "bst598 kept: one script cannot tell from the next goes in a young collection, and the next takes its cell" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    try page.run("globalThis.div = doc.createElement('div'); div.style.color = 'red';");
    const element = try page.node("div");
    const hold = holdOf(element).?;
    const before = page.holds();
    try testing.expect(!hold.isEmpty());
    try page.minorGC();
    try testing.expect(hold.isEmpty());
    try testing.expectEqual(before, page.holds());
    // The element's declarations are its own, and the next object reads them.
    try page.expect("div.style.color === 'red'");
    try testing.expectEqual(hold.handle, holdOf(element).?.handle);
    try testing.expect(!hold.isEmpty());
    try testing.expectEqual(before, page.holds());
    // While a variable has it, it stays.
    try page.run("globalThis.kept = div.style;");
    try page.minorGC();
    try page.expect("div.style === kept");
    page.fullGC();
    try page.expect("div.style === kept && kept.color === 'red'");
}

test "bst598 kept: what a page put on the object is there after every collection, whatever else reaches it" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    // On an element in a tree the page reaches only from the document, and on one it has.
    try page.run(
        \\doc.body.innerHTML = '<p></p><p></p><p></p><p></p>';
        \\const p = doc.body.childNodes;
        \\p[0].style.mine = 'expando';
        \\Object.setPrototypeOf(p[1].style, null);
        \\globalThis.keys = new WeakMap(); keys.set(p[2].style, 'key');
        \\p[3].style[-1] = 'element';
        \\globalThis.alone = doc.createElement('i'); alone.style.mine = 'alone';
    );
    for (0..3) |round| {
        if (round == 1) page.fullGC() else try page.minorGC();
        errdefer std.debug.print("round {d}\n", .{round});
        try page.expect("doc.body.childNodes[0].style.mine === 'expando'");
        try page.expect("Object.getPrototypeOf(doc.body.childNodes[1].style) === null");
        try page.expect("keys.get(doc.body.childNodes[2].style) === 'key'");
        try page.expect("doc.body.childNodes[3].style[-1] === 'element'");
        try page.expect("alone.style.mine === 'alone'");
    }
}

test "bst598 kept: the object keeps its element" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    try page.run("(() => { const e = doc.createElement('i'); e.id = 'x'; globalThis.style = e.style; globalThis.ref = new WeakRef(e); })();");
    for (0..3) |round| {
        if (round == 1) page.fullGC() else try page.minorGC();
        try page.expect("ref.deref() instanceof HTMLElement && ref.deref().style === style");
        try page.expect("style.color = 'red', style.cssText === 'color: red;' && ref.deref().getAttribute('style') === 'color: red;'");
    }
}

/// Elements whose styles were read, dropped as `drop` has it: every cell is given back once they are collected.
fn expectAllGiven(page: Page, make: []const u8, comptime collect: enum { young, full }) !void {
    const before = page.holds();
    errdefer std.debug.print("{s}: {d} holds before, {d} now\n", .{ make, before, page.holds() });
    try page.run(make);
    try testing.expect(page.holds() > before);
    switch (collect) {
        .young => try page.minorGC(),
        .full => page.fullGC(),
    }
    try testing.expectEqual(before, page.holds());
}

test "bst598 kept: an element and its object nothing reaches go together, in the collection that takes the element's wrapper" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    // Both new.
    try expectAllGiven(page, "for (let i = 0; i < 50; i++) doc.createElement('i').style;", .young);
    // The object changed: a root of young collections, until a full one.
    try expectAllGiven(page, "for (let i = 0; i < 50; i++) doc.createElement('i').style.mine = i;", .full);
    // The element's wrapper changed, not the object.
    try expectAllGiven(page, "for (let i = 0; i < 50; i++) { const e = doc.createElement('i'); e.mine = i; e.style; }", .full);
    // Each kept by the other's expando: a cycle.
    try expectAllGiven(page, "for (let i = 0; i < 50; i++) { const e = doc.createElement('i'); e.style.mine = e; e.mine = e.style; }", .full);
    // In a tree with the others.
    try expectAllGiven(page, "(() => { const root = doc.createElement('div'); for (let i = 0; i < 50; i++) root.appendChild(doc.createElement('i')).style.mine = i; })();", .full);
}

test "bst598 kept: the object goes before its element's wrapper, and after it was made old" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    // The object first, in a young collection; then the element.
    const before = page.holds();
    try page.run("globalThis.div = doc.createElement('div'); div.style;");
    try page.minorGC();
    try testing.expect(holdOf(try page.node("div")).?.isEmpty());
    try page.run("delete globalThis.div;");
    page.fullGC();
    try testing.expectEqual(before, page.holds());
    // Both old: two collections with both reached, then neither.
    try page.run("globalThis.div = doc.createElement('div'); globalThis.style = div.style;");
    try page.minorGC();
    try page.minorGC();
    try page.run("delete globalThis.div; delete globalThis.style;");
    page.fullGC();
    try testing.expectEqual(before, page.holds());
    // The object old, its element's wrapper asked for by nothing but it.
    try page.run("globalThis.style = doc.createElement('div').style;");
    try page.minorGC();
    try page.minorGC();
    try page.run("delete globalThis.style;");
    page.fullGC();
    try testing.expectEqual(before, page.holds());
}

test "bst598 kept: a full collection that takes the object and leaves the element leaves it no handle" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    try page.run("globalThis.div = doc.createElement('div'); globalThis.style = div.style; style.mine = 1; style.color = 'red';");
    // Native code alone holds the element from here.
    const element = try page.node("div");
    const node = dom.instance_bridge.getNodeBase(element).?;
    dom.refcount.holderRef(node);
    defer dom.refcount.holderDeref(node);
    const hold = holdOf(element).?;
    try page.minorGC();
    try page.run("delete globalThis.div; delete globalThis.style;");
    page.fullGC();
    try testing.expect(hold.isEmpty());
    try testing.expect(!engine.hasWrapper(element));
    // Handed out again, it has a style object again, in the same cell.
    {
        const global = try page.evaluate("globalThis");
        defer global.release();
        try engine.setProperty(page.realm, global.borrow(), "back", .{ .instance = element });
    }
    try page.expect("back.style.mine === undefined && back.style.color === 'red' && back.style === back.style");
    try testing.expectEqual(hold.handle, holdOf(element).?.handle);
    try testing.expect(!hold.isEmpty());
}

test "bst598 kept: more objects than a chunk of the slab holds, dropped in one young collection, each empty their own cell" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    const count = 2 * ffi.v8_test_TracedHolds_ChunkCells() + 100;
    var buffer: [256]u8 = undefined;
    const before = page.holds();
    try page.run(try std.fmt.bufPrint(&buffer, "globalThis.all = Array.from({{ length: {d} }}, () => doc.createElement('i')); for (const e of all) e.style; for (let i = 0; i < all.length; i += 7) all[i].style.mine = i;", .{count}));
    try testing.expectEqual(before + count, page.holds());
    try page.minorGC();
    try page.minorGC();
    // Those with an expando stayed, every other cell is empty, and each is still its element's.
    try page.expect("all.every((e, i) => i % 7 ? e.style.mine === undefined : e.style.mine === i)");
    try testing.expectEqual(before + count, page.holds());
    try page.run("delete globalThis.all;");
    page.fullGC();
    try testing.expectEqual(before, page.holds());
}

test "bst598 kept: an element whose realm ended keeps the object it had, and the agent's end takes what is left" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    // Left alive for the realm's and the agent's end: an object a page has, one with an expando, one nobody has.
    try page.run("globalThis.kept = doc.createElement('i').style; globalThis.div = doc.createElement('div'); div.style.mine = 1; doc.createElement('b').style;");
}
