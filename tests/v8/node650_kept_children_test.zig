//! Lane node650 (GitHub #945): the objects of `element.classList`, `relList`, `part`, `attributes`, `dataset`, `childNodes` and
//! `children` have no native half, and their element keeps each by a droppable hold of the agent's hold slab, as it keeps its `style`
//! (src/runtime/engines/v8/held_objects.zig, "Kept objects"; tests/v8/bst598_kept_objects_test.zig). An element with one of the
//! eight has its hold in its own word, one with more in its rare block. (Nodes that are no elements have the last two:
//! tests/html/sel667_kept_child_lists_test.zig.)
//!
//! What must hold, for each of them, in each order that the element's wrapper and its objects can die in:
//! - the object keeps the element;
//! - the element keeps the object while script could tell it from another: by a property, a private field, a prototype, a key in
//!   a WeakMap, a WeakRef;
//! - one that script could not tell from the next goes in a young collection, and the next read makes another in its cell;
//! - an element and its objects that nothing reaches go together, and every hold is given back.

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
const Field = dom.node_rare_data.Field;

const Kind = struct {
    attribute: []const u8,
    interface: []const u8,
    field: Field,
    /// An HTML element that has the attribute, and what makes one of each family that does.
    tag: []const u8 = "i",
    makes: []const []const u8 = &.{ "doc.createElement('div')", "doc.createElementNS('http://www.w3.org/2000/svg', 'g')", "doc.createElementNS('http://www.w3.org/1998/Math/MathML', 'mi')" },
    /// A change made through `object`, one of this kind that is all the page has of its element, and what `element` says then.
    change: []const u8,
    /// Its hold is the element's own word while the element has nothing else (dom.node_rare_data `lone_holds`).
    alone: bool = true,
};
const kinds = [_]Kind{
    .{ .attribute = "classList", .interface = "DOMTokenList", .field = .class_list_object, .change = "object.add('y'), element.className === 'y'" },
    .{ .attribute = "attributes", .interface = "NamedNodeMap", .field = .attributes_object, .change = "object.removeNamedItem('id').value === 'x' && element.id === ''" },
    .{ .attribute = "dataset", .interface = "DOMStringMap", .field = .dataset_object, .change = "object.y = 1, element.getAttribute('data-y') === '1'" },
    .{ .attribute = "relList", .interface = "DOMTokenList", .field = .own_list_object, .tag = "a", .makes = &.{ "doc.createElement('a')", "doc.createElement('area')", "doc.createElement('link')", "doc.createElement('form')", "doc.createElementNS('http://www.w3.org/2000/svg', 'a')" }, .change = "object.add('y'), element.rel === 'y'" },
    .{ .attribute = "part", .interface = "DOMTokenList", .field = .part_object, .change = "object.add('y'), element.getAttribute('part') === 'y'" },
    // A node's lists of its children, which say what the tree is (lane sel667).
    .{ .attribute = "childNodes", .interface = "NodeList", .field = .child_nodes_object, .change = "element.append('t'), object.length === 1 && object[0] === element.firstChild" },
    .{ .attribute = "children", .interface = "HTMLCollection", .field = .children_object, .change = "element.append('t', doc.createElement('i')), object.length === 1 && object.item(0) === element.lastChild" },
    // The lists that one kind of element has, each in the word that is for what is of one kind of element (lane ins653, GitHub #963).
    .{ .attribute = "rows", .interface = "HTMLCollection", .field = .own_list_object, .tag = "table", .makes = &.{ "doc.createElement('table')", "doc.createElement('tbody')" }, .change = "element.append('t', doc.createElement('tr')), object.length === 1 && object[0] === element.lastChild" },
    .{ .attribute = "cells", .interface = "HTMLCollection", .field = .own_list_object, .tag = "tr", .makes = &.{"doc.createElement('tr')"}, .change = "element.append('t', doc.createElement('td')), object.length === 1 && object.item(0) === element.lastChild" },
    .{ .attribute = "tBodies", .interface = "HTMLCollection", .field = .more_list_object, .tag = "table", .makes = &.{"doc.createElement('table')"}, .change = "element.append(doc.createElement('tr'), doc.createElement('tbody')), object.length === 1 && object[0] === element.lastChild", .alone = false },
    .{ .attribute = "labels", .interface = "NodeList", .field = .own_list_object, .tag = "input", .makes = &.{ "doc.createElement('input')", "doc.createElement('button')", "doc.createElement('meter')", "doc.createElement('output')", "doc.createElement('progress')", "doc.createElement('select')", "doc.createElement('textarea')" }, .change = "doc.createElement('label').append(element), object.length === 1 && object[0] === element.parentNode" },
};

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
        const realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = std.heap.c_allocator, .from_snapshot = false, .timer = null, .origin = "https://node650.test", .create_global_object = WindowHost.createGlobalObject });
        const page: Page = .{ .agent = agent, .realm = realm, .queue = queue };
        errdefer page.close();
        // One of each made before anything is counted, and kept: the realm's prepared objects, the agent's hold slab.
        try page.run("globalThis.doc = new Document().implementation.createHTMLDocument(''); globalThis.first = doc.createElement('a'); [first.classList, first.attributes, first.dataset, first.style, first.part, first.relList, first.childNodes, first.children]; globalThis.MARK = Symbol('mark');");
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

    /// `run` and `expect` of `source` with every `@` in it the attribute of `kind`, and every `%` the name of an element that has it.
    fn runFor(self: Page, comptime kind: Kind, comptime source: []const u8) !void {
        try self.run(comptime of(kind, source));
    }

    fn expectFor(self: Page, comptime kind: Kind, comptime source: []const u8) !void {
        try self.expect(comptime of(kind, source));
    }

    /// The instance of the node `source` evaluates to.
    fn node(self: Page, source: []const u8) !*runtime.Instance {
        const held = try self.evaluate(source);
        defer held.release();
        return engine.convertToPlatformObject(self.realm, held.value) orelse error.NotAPlatformObject;
    }

    fn hasInstance(self: Page, source: []const u8) !bool {
        const held = try self.evaluate(source);
        defer held.release();
        return engine.convertToPlatformObject(self.realm, held.value) != null;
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
    /// another thread holds what its function names (GitHub #838).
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

fn of(comptime kind: Kind, comptime source: []const u8) []const u8 {
    @setEvalBranchQuota(100_000);
    comptime {
        var result: []const u8 = "";
        for (source) |c| result = result ++ if (c == '@') kind.attribute else if (c == '%') kind.tag else &[_]u8{c};
        return result;
    }
}

/// The hold `element` keeps `kind`'s object by, or null.
fn holdOf(element: *runtime.Instance, comptime kind: Kind) ?engine.TracedHold {
    const base = dom.instance_bridge.getNodeBase(element) orelse return null;
    return .{ .handle = dom.node_rare_data.get(base.rare, kind.field) orelse return null };
}

fn blockBytes(element: *runtime.Instance) usize {
    return dom.instance_bridge.getNodeBase(element).?.rare.blockBytes();
}

test "node650 kept: each is one object with no instance, whatever family the element is of, and alone it takes no block" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    inline for (kinds) |kind| {
        inline for (kind.makes) |make| {
            errdefer std.debug.print("{s} of {s}\n", .{ kind.attribute, make });
            try page.run("globalThis.e = " ++ make ++ ";");
            const element = try page.node("e");
            try testing.expect(holdOf(element, kind) == null);
            const before = page.holds();
            try testing.expect(!try page.hasInstance(comptime of(kind, "e.@")));
            try testing.expectEqual(before + 1, page.holds());
            try testing.expect(!holdOf(element, kind).?.isEmpty());
            try testing.expectEqual(kind.alone, blockBytes(element) == 0);
            try page.expect("e." ++ kind.attribute ++ " === e." ++ kind.attribute ++ " && e." ++ kind.attribute ++ " instanceof " ++ kind.interface ++
                " && Object.getPrototypeOf(e." ++ kind.attribute ++ ") === " ++ kind.interface ++ ".prototype");
            try testing.expectEqual(before + 1, page.holds());
            // Two elements' are two objects.
            try page.expect("e." ++ kind.attribute ++ " !== " ++ make ++ "." ++ kind.attribute);
        }
    }
    // The eight of one element: one hold each, in its block, and none is another's.
    const before = page.holds();
    try page.run("globalThis.eight = (e) => [e.dataset, e.style, e.children, e.classList, e.attributes, e.relList, e.childNodes, e.part]; globalThis.e = doc.createElement('a'); globalThis.all = eight(e);");
    try testing.expectEqual(before + 8, page.holds());
    try testing.expect(blockBytes(try page.node("e")) > 0);
    try page.expect("new Set(all).size === 8 && all.every((o, i) => o === eight(e)[i])");
}

test "node650 kept: one script cannot tell from the next goes in a young collection, and the next takes its cell" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    inline for (kinds) |kind| {
        errdefer std.debug.print("{s}\n", .{kind.attribute});
        try page.runFor(kind, "globalThis.div = doc.createElement('%'); div.setAttribute('class', 'a'); div.setAttribute('data-x', '1'); div.@;");
        const element = try page.node("div");
        const hold = holdOf(element, kind).?;
        const before = page.holds();
        try testing.expect(!hold.isEmpty());
        try page.minorGC();
        try testing.expect(hold.isEmpty());
        try testing.expectEqual(before, page.holds());
        // What it says is the element's, and the next object reads it.
        try page.expectFor(kind, "div.@ !== null && div.classList.contains('a') && div.dataset.x === '1' && div.attributes.length === 2");
        try testing.expectEqual(hold.handle, holdOf(element, kind).?.handle);
        try testing.expect(!hold.isEmpty());
        // While a variable has it, it stays.
        try page.runFor(kind, "globalThis.kept = div.@;");
        try page.minorGC();
        try page.expectFor(kind, "div.@ === kept");
        page.fullGC();
        try page.expectFor(kind, "div.@ === kept");
        try page.run("delete globalThis.kept; delete globalThis.div;");
        page.fullGC();
    }
}

test "node650 kept: what tells the object from another is there after every collection" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    try page.run("globalThis.Stamp = class extends (function (o) { return o; }) { #of; constructor(o, v) { super(o); this.#of = v; } static read(o) { return #of in o ? o.#of : 'none'; } };");
    inline for (kinds) |kind| {
        errdefer std.debug.print("{s}\n", .{kind.attribute});
        // On elements that the page reaches only from their tree, and on one that it has.
        try page.runFor(kind,
            \\doc.body.replaceChildren(...Array.from({ length: 6 }, () => doc.createElement('%')));
            \\{
            \\  const p = doc.body.childNodes;
            \\  p[0].@[MARK] = 'expando';
            \\  Object.setPrototypeOf(p[1].@, null);
            \\  globalThis.keys = new WeakMap(); keys.set(p[2].@, 'key');
            \\  globalThis.map = new Map(); new WeakSet([p[3].@]);
            \\  globalThis.ref = new WeakRef(p[4].@);
            \\  new Stamp(p[5].@, 'private');
            \\  globalThis.alone = doc.createElement('%'); alone.@[MARK] = 'alone';
            \\}
        );
        for (0..4) |round| {
            errdefer std.debug.print("round {d}\n", .{round});
            if (round & 1 == 1) page.fullGC() else try page.minorGC();
            try page.expectFor(kind, "doc.body.childNodes[0].@[MARK] === 'expando'");
            try page.expectFor(kind, "Object.getPrototypeOf(doc.body.childNodes[1].@) === null");
            try page.expectFor(kind, "keys.get(doc.body.childNodes[2].@) === 'key'");
            // A WeakRef never answers another object than the attribute does.
            try page.expectFor(kind, "ref.deref() === undefined || ref.deref() === doc.body.childNodes[4].@");
            try page.expectFor(kind, "Stamp.read(doc.body.childNodes[5].@) === 'private'");
            try page.expectFor(kind, "alone.@[MARK] === 'alone'");
        }
    }
}

test "node650 kept: a WeakRef's object is the attribute's for as long as its element lives" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    inline for (kinds) |kind| {
        errdefer std.debug.print("{s}\n", .{kind.attribute});
        try page.runFor(kind, "globalThis.div = doc.createElement('%'); globalThis.ref = new WeakRef(div.@);");
        for (0..4) |round| {
            errdefer std.debug.print("round {d}\n", .{round});
            if (round & 1 == 1) page.fullGC() else try page.minorGC();
            try page.expectFor(kind, "ref.deref() === div.@");
        }
        try page.run("delete globalThis.div;");
        page.fullGC();
        page.fullGC();
        try page.expect("ref.deref() === undefined");
    }
}

test "node650 kept: the object keeps its element" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    inline for (kinds) |kind| {
        errdefer std.debug.print("{s}\n", .{kind.attribute});
        try page.runFor(kind, "(() => { const e = doc.createElement('%'); e.id = 'x'; globalThis.object = e.@; globalThis.ref = new WeakRef(e); })();");
        for (0..3) |round| {
            if (round == 1) page.fullGC() else try page.minorGC();
            try page.expectFor(kind, "ref.deref() instanceof HTMLElement && ref.deref().@ === object && ref.deref().id === 'x'");
        }
        try page.expect("((element) => (" ++ kind.change ++ "))(ref.deref())");
        try page.run("delete globalThis.object;");
        page.fullGC();
        try page.expect("ref.deref() === undefined");
    }
}

/// Elements whose objects were read, dropped as `make` has it: every cell is given back once they are collected.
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

test "node650 kept: an element and its objects nothing reaches go together, in the collection that takes the element's wrapper" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    inline for (kinds) |kind| {
        errdefer std.debug.print("{s}\n", .{kind.attribute});
        // Both new, alone in the element's word and with another in its block.
        try expectAllGiven(page, comptime of(kind, "for (let i = 0; i < 50; i++) doc.createElement('%').@;"), .young);
        try expectAllGiven(page, comptime of(kind, "for (let i = 0; i < 50; i++) { const e = doc.createElement('%'); e.@; e.style; }"), .young);
        // The object changed: a root of young collections, until a full one.
        try expectAllGiven(page, comptime of(kind, "for (let i = 0; i < 50; i++) doc.createElement('%').@[MARK] = i;"), .full);
        // The element's wrapper changed, not the object.
        try expectAllGiven(page, comptime of(kind, "for (let i = 0; i < 50; i++) { const e = doc.createElement('%'); e.mine = i; e.@; }"), .full);
        // Each kept by the other: a cycle, and one through a second object of the element.
        try expectAllGiven(page, comptime of(kind, "for (let i = 0; i < 50; i++) { const e = doc.createElement('%'); e.@[MARK] = e; e.mine = e.@; e.style.mine = e.@; }"), .full);
        // In a tree with the others, and with a listener, whose block came first.
        try expectAllGiven(page, comptime of(kind, "(() => { const root = doc.createElement('div'); for (let i = 0; i < 50; i++) root.appendChild(doc.createElement('%')).@[MARK] = i; })();"), .full);
        try expectAllGiven(page, comptime of(kind, "for (let i = 0; i < 50; i++) { const e = doc.createElement('%'); e.addEventListener('x', () => {}); e.@; }"), .full);
    }
}

test "node650 kept: the object goes before its element's wrapper, and after it was made old" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    inline for (kinds) |kind| {
        errdefer std.debug.print("{s}\n", .{kind.attribute});
        // The object first, in a young collection; then the element.
        const before = page.holds();
        try page.runFor(kind, "globalThis.div = doc.createElement('%'); div.@;");
        try page.minorGC();
        try testing.expect(holdOf(try page.node("div"), kind).?.isEmpty());
        try page.run("delete globalThis.div;");
        page.fullGC();
        try testing.expectEqual(before, page.holds());
        // Both old: two collections with both reached, then neither.
        try page.runFor(kind, "globalThis.div = doc.createElement('%'); globalThis.object = div.@;");
        try page.minorGC();
        try page.minorGC();
        try page.run("delete globalThis.div; delete globalThis.object;");
        page.fullGC();
        try testing.expectEqual(before, page.holds());
        // The object old, its element's wrapper asked for by nothing but it.
        try page.runFor(kind, "globalThis.object = doc.createElement('%').@;");
        try page.minorGC();
        try page.minorGC();
        try page.run("delete globalThis.object;");
        page.fullGC();
        try testing.expectEqual(before, page.holds());
    }
}

test "node650 kept: a full collection that takes the object and leaves the element leaves it no handle" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    inline for (kinds) |kind| {
        errdefer std.debug.print("{s}\n", .{kind.attribute});
        try page.runFor(kind, "globalThis.div = doc.createElement('%'); globalThis.object = div.@; object[MARK] = 1; div.classList.add('a'); div.dataset.x = 1;");
        // Native code alone holds the element from here.
        const element = try page.node("div");
        const base = dom.instance_bridge.getNodeBase(element).?;
        dom.refcount.holderRef(base);
        defer dom.refcount.holderDeref(base);
        const hold = holdOf(element, kind).?;
        try page.minorGC();
        try page.run("delete globalThis.div; delete globalThis.object;");
        page.fullGC();
        try testing.expect(hold.isEmpty());
        try testing.expect(!engine.hasWrapper(element));
        // Handed out again, it has an object again, in the same cell.
        {
            const global = try page.evaluate("globalThis");
            defer global.release();
            try engine.setProperty(page.realm, global.borrow(), "back", .{ .instance = element });
        }
        try page.expectFor(kind, "back.@[MARK] === undefined && back.@ === back.@ && back.classList.contains('a') && back.dataset.x === '1' && back.attributes.length === 2");
        try testing.expectEqual(hold.handle, holdOf(element, kind).?.handle);
        try testing.expect(!hold.isEmpty());
        try page.run("delete globalThis.back;");
        page.fullGC();
    }
}

test "node650 kept: more objects than a chunk of the slab holds, dropped in one young collection, each empty their own cell" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    const count = 2 * ffi.v8_test_TracedHolds_ChunkCells() + 100;
    var buffer: [512]u8 = undefined;
    const before = page.holds();
    // Every element has the three, whose cells lie side by side.
    try page.run(try std.fmt.bufPrint(&buffer, "globalThis.all = Array.from({{ length: {d} }}, () => doc.createElement('i')); for (const e of all) [e.classList, e.attributes, e.dataset]; for (let i = 0; i < all.length; i += 7) {{ all[i].classList[MARK] = i; all[i].dataset[MARK] = -i; }}", .{count}));
    try testing.expectEqual(before + 3 * count, page.holds());
    try page.minorGC();
    try page.minorGC();
    // Those that script can tell stayed, every other cell is empty, and each is still its element's.
    try page.expect("all.every((e, i) => e.classList[MARK] === (i % 7 ? undefined : i) && e.dataset[MARK] === (i % 7 ? undefined : -i) && e.attributes[MARK] === undefined)");
    try testing.expectEqual(before + 3 * count, page.holds());
    try page.run("delete globalThis.all;");
    page.fullGC();
    try testing.expectEqual(before, page.holds());
}

test "node650 kept: an element whose realm ended keeps the objects it had, and the agent's end takes what is left" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    // Left alive for the realm's and the agent's end: an object that a page has, one with a property, one nobody has.
    inline for (kinds) |kind| try page.runFor(kind, "(globalThis.kept ??= []).push(doc.createElement('%').@); (globalThis.divs ??= []).push(doc.createElement('%')); divs.at(-1).@[MARK] = 1; doc.createElement('%').@;");
}
