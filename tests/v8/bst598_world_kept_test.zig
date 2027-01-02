//! Lane bst598 (GitHub #2148): what a node keeps for an isolated world - the object of its `children`, `childNodes`, `classList`, `style`,
//! `dataset`, `attributes` and the others that have no native half - is held by the record of that world's wrapper of the node
//! (src/runtime/engines/v8/held_objects.zig, "Isolated worlds"; wrapper_cache.zig `Cell.kept`), as the page's is by the node's rare data.
//!
//! What must hold, in each order that the three can die in - the object, that world's wrapper of the node, the page's:
//! - it costs the page nothing: no wrapper of the node there, no instance, no hidden property;
//! - the object keeps its node, and the node what a script of the world has put on the object, whatever collections ran;
//! - one that no script could tell from the next goes in a young collection, and the next read takes its hold again;
//! - a record whose wrapper went gives its holds back, and so does a world that ends with its page;
//! - the page's own object of the same attribute is another one, and neither has what the other's script wrote;
//! - code that V8 has compiled answers as the interpreter does.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

const DeferredTeardown = runtime.gc.DeferredTeardown;
const expect = fixture.expect;
const ok = fixture.ok;

/// Every kind of kept object that one of these elements has: the element, the attribute.
const attributes = [_][2][]const u8{
    .{ "div", "children" }, .{ "div", "childNodes" }, .{ "div", "classList" }, .{ "div", "style" }, .{ "div", "dataset" },  .{ "div", "attributes" },
    .{ "div", "part" },     .{ "table", "rows" },     .{ "table", "tBodies" }, .{ "row", "cells" }, .{ "link", "relList" }, .{ "input", "labels" },
};

const markup =
    \\document.body.innerHTML = `<div id=div class='a b' style='color: red' data-x=1><i id=one name=first></i>text<b id=two></b></div>
    \\<table id=table><tbody><tr id=row><td>1<td>2</table><a id=link rel=next></a><label for=input>l</label><input id=input>`; 'ok'
;
const names = "for (const name of ['div', 'one', 'two', 'table', 'row', 'link', 'input']) globalThis[name] = document.getElementById(name); 'ok'";

/// A page, and an isolated world of it that has its elements in variables.
const Both = struct {
    page: fixture.Page,
    world: runtime.Context,
    queue: *DeferredTeardown,

    fn open(queue: *DeferredTeardown) !Both {
        var both: Both = .{ .page = try fixture.Page.makeWithQueue(.{}, queue), .world = undefined, .queue = queue };
        errdefer both.page.end();
        both.world = try both.page.world(1);
        try ok(both.page.realm, markup);
        try ok(both.world, names);
        return both;
    }

    fn close(self: *Both) void {
        self.page.end();
    }

    fn isolate(self: *const Both) *ffi.Isolate {
        return @ptrCast(@alignCast(self.page.agent));
    }

    /// Whether `globalThis.x`, `source` of `realm`, is a platform object with no instance.
    fn isHeld(realm: runtime.Context, source: []const u8) !bool {
        var buffer: [128]u8 = undefined;
        try ok(realm, try std.fmt.bufPrint(&buffer, "globalThis.x = {s}; 'ok'", .{source}));
        const value = try fixture.global(realm, "x");
        defer ffi.v8_Global_Dispose(value);
        const held = ffi.v8_Object_HeldInstance(ffi.v8_Isolate_GetCurrent().?, @ptrCast(value)) != null;
        try ok(realm, "delete globalThis.x; 'ok'");
        return held;
    }

    /// Full collections, with no compile of V8's under way that holds what it names, their releases drained and the garbage trees freed.
    fn fullGC(self: *const Both) void {
        ffi.v8_test_Isolate_FinishConcurrentCompiles(self.isolate());
        for (0..2) |_| ffi.v8_Isolate_RequestGarbageCollection(self.isolate());
        self.settle();
    }

    /// Young collections, the agent's safe point and its queue.
    fn minorGC(self: *const Both) !void {
        ffi.v8_test_Isolate_FinishConcurrentCompiles(self.isolate());
        const before = ffi.v8_Debug_MinorGCCount(self.isolate());
        ffi.v8_test_Isolate_MinorGC(self.isolate(), 4);
        try testing.expect(ffi.v8_Debug_MinorGCCount(self.isolate()) >= before + 4);
        self.settle();
    }

    fn settle(self: *const Both) void {
        while (ffi.v8_Platform_PumpMessageLoop(self.isolate())) {}
        self.queue.drainAll();
    }

    /// The agent's traced holds: cells in use.
    fn holds(self: *const Both) u64 {
        var live: u64 = 0;
        ffi.v8_test_TracedHolds_Stats(self.isolate(), &live, null, null);
        return live;
    }

    /// How many hidden properties the adapter has written to tie an object to one that keeps it for script.
    fn hiddenEdges(self: *const Both) u64 {
        return ffi.v8_Isolate_GetSameObjectEdgeWrites(self.isolate());
    }
};

test "bst598: what a node keeps for an isolated world has no instance, and costs the page nothing" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var both = try Both.open(&queue);
    defer both.close();
    for (attributes) |row| {
        errdefer std.debug.print("{s}.{s}\n", .{ row[0], row[1] });
        var buffer: [256]u8 = undefined;
        const read = try std.fmt.bufPrint(buffer[0..64], "{s}.{s}", .{ row[0], row[1] });
        const before = both.holds();
        const edges = both.hiddenEdges();
        try testing.expect(try Both.isHeld(both.world, read));
        try testing.expectEqual(before + 1, both.holds());
        try testing.expectEqual(edges, both.hiddenEdges());
        try expect(both.world, try std.fmt.bufPrint(buffer[64..], "globalThis.x = {0s}; [x === {0s}, x === {0s}, typeof x].join()", .{read}), "true,true,object");
        try testing.expectEqual(before + 1, both.holds());
        // No wrapper of the page's, and nothing in the node's own rare data.
        const node = dom.instance_bridge.getNodeBase(try fixture.platformObject(both.world, row[0])) orelse return error.NoNode;
        try testing.expect(node.wrapper.isEmpty());
        inline for (dom.node_rare_data.object_holds) |field| try testing.expect(dom.node_rare_data.get(node.rare, field) == null);
    }
    // They are of the world's interfaces.
    try expect(both.world, "[div.children instanceof HTMLCollection, div.childNodes instanceof NodeList, div.classList instanceof DOMTokenList, div.style instanceof CSSStyleProperties, div.dataset instanceof DOMStringMap, div.attributes instanceof NamedNodeMap].join()", "true,true,true,true,true,true");
}

test "bst598: what a script of a world has put on such an object stays as long as the node, whichever collections come, and the page sees none of it" {
    // The world reads first, or the page does, each through the document and with no variable that has the element.
    for ([_]bool{ true, false }) |world_first| {
        errdefer std.debug.print("the world first: {}\n", .{world_first});
        var queue = DeferredTeardown.init(testing.allocator);
        defer queue.deinit();
        var both = try Both.open(&queue);
        defer both.close();
        try ok(both.world, "for (const name of ['div', 'one', 'two', 'table', 'row', 'link', 'input']) delete globalThis[name]; globalThis.keys = new WeakMap(); 'ok'");
        const realms = if (world_first) [2]runtime.Context{ both.world, both.page.realm } else [2]runtime.Context{ both.page.realm, both.world };
        var buffer: [512]u8 = undefined;
        for (attributes) |row| for (realms) |realm| try ok(realm, try std.fmt.bufPrint(&buffer, "document.getElementById('{s}').{s}.mark = '{s}'; 'ok'", .{ row[0], row[1], if (realm == both.world) "world" else "page" }));
        for (attributes, 0..) |row, i| try ok(both.world, try std.fmt.bufPrint(&buffer, "keys.set(document.getElementById('{s}').{s}, {d}); 'ok'", .{ row[0], row[1], i }));
        for (0..4) |round| {
            errdefer std.debug.print("round {d}\n", .{round});
            if (round % 2 == 1) both.fullGC() else try both.minorGC();
            for (attributes, 0..) |row, i| {
                errdefer std.debug.print("{s}.{s}\n", .{ row[0], row[1] });
                for (realms) |realm| try expect(realm, try std.fmt.bufPrint(&buffer, "document.getElementById('{s}').{s}.mark", .{ row[0], row[1] }), if (std.mem.eql(u8, row[1], "dataset")) (if (realm == realms[1]) realmName(&both, realm) else realmName(&both, realms[1])) else realmName(&both, realm));
                try expect(both.world, try std.fmt.bufPrint(&buffer, "String(keys.get(document.getElementById('{s}').{s}))", .{ row[0], row[1] }), try std.fmt.bufPrint(buffer[400..], "{d}", .{i}));
            }
        }
    }
}

/// (A name on a dataset is an attribute of the element, which every world has: the last who wrote it.)
fn realmName(both: *const Both, realm: runtime.Context) []const u8 {
    return if (realm == both.world) "world" else "page";
}

test "bst598: one that no script could tell from the next goes in a young collection, and the next read takes its hold again" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var both = try Both.open(&queue);
    defer both.close();
    try ok(both.world, "div.children; div.classList; 'ok'");
    const before = both.holds();
    const made = try objectsMade(&both);
    try both.minorGC();
    // The next reads make two again, in the places of the others.
    try expect(both.world, "[div.children.length, div.classList.length, div.children === div.children].join()", "2,2,true");
    if (builtin.mode == .debug) try testing.expectEqual(made + 2, try objectsMade(&both));
    try testing.expectEqual(before, both.holds());
    // One that a variable has stays, and is what the element answers.
    try ok(both.world, "globalThis.kept = div.children; 'ok'");
    for (0..3) |round| {
        if (round == 1) both.fullGC() else try both.minorGC();
        try expect(both.world, "[div.children === kept, kept.length].join()", "true,2");
    }
}

/// How many kept objects the agent has made; 0 in a build that does not count them.
fn objectsMade(both: *Both) !i64 {
    return v8.protocol_agents.ReadPathCounts.valueOf((try both.page.record()).read_path_counts.kept_objects_made);
}

test "bst598: such an object keeps its node, and the holds go with the world's wrapper of it" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var both = try Both.open(&queue);
    defer both.close();
    const start = both.holds();
    // Alone in the world, with nothing but the object of one of its attributes.
    try ok(both.world, "(() => { const e = document.createElement('p'); e.id = 'alone'; e.innerHTML = '<i></i>'; globalThis.list = e.children; globalThis.ref = new WeakRef(e); })(); 'ok'");
    for (0..3) |round| {
        if (round == 1) both.fullGC() else try both.minorGC();
        try expect(both.world, "[ref.deref().children === list, list.length, list[0].parentNode === ref.deref(), ref.deref().id].join()", "true,1,true,alone");
    }
    try ok(both.world, "delete globalThis.list; 'ok'");
    both.fullGC();
    both.fullGC();
    try expect(both.world, "String(ref.deref())", "undefined");
    try testing.expectEqual(start, both.holds());
    // Elements that nothing reaches any more: with their objects as they were made, with something on the object, on the element, on each the
    // other, and in a tree together.
    for ([_][]const u8{
        "for (let i = 0; i < 50; i++) { const e = document.createElement('i'); e.children; e.classList; e.style; }",
        "for (let i = 0; i < 50; i++) document.createElement('i').children.mine = i;",
        "for (let i = 0; i < 50; i++) { const e = document.createElement('i'); e.mine = i; e.children; e.attributes; }",
        "for (let i = 0; i < 50; i++) { const e = document.createElement('i'); e.children.mine = e; e.mine = e.children; }",
        "(() => { const root = document.createElement('div'); for (let i = 0; i < 50; i++) root.appendChild(document.createElement('i')).classList.mine = i; })();",
    }) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        var buffer: [256]u8 = undefined;
        try ok(both.world, try std.fmt.bufPrint(&buffer, "{s} 'ok'", .{make}));
        try testing.expect(both.holds() >= start + 50);
        both.fullGC();
        try testing.expectEqual(start, both.holds());
    }
}

test "bst598: a world that ends gives back what its nodes kept, and the page keeps its own" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var both = try Both.open(&queue);
    defer both.close();
    // A second world, whose wrappers are of the same nodes.
    const other = try both.page.world(2);
    try ok(other, names);
    var buffer: [256]u8 = undefined;
    for (attributes) |row| for ([_]runtime.Context{ both.world, other, both.page.realm }, 0..) |realm, i| try ok(realm, try std.fmt.bufPrint(&buffer, "document.getElementById('{s}').{s}.mark = {d}; 'ok'", .{ row[0], row[1], i }));
    for ([_]runtime.Context{ both.world, other, both.page.realm }, 0..) |realm, i| {
        try expect(realm, "[document.getElementById('div').children.mark, document.getElementById('row').cells.mark, document.getElementById('div').style.mark].join()", try std.fmt.bufPrint(&buffer, "{0d},{0d},{0d}", .{i}));
    }
    // (The page's end is the worlds' too, and the test's allocator says what is left.)
}

test "bst598: what is asked of one is answered with the world's own objects" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var both = try Both.open(&queue);
    defer both.close();
    // The page has wrappers of them all.
    try ok(both.page.realm, names);
    const world = both.world;
    try expect(world, "[div.children[0] === one, div.children.item(1) === two, div.children.namedItem('first') === one, div.children.first === one, div.children.two === two, div.children[2], div.children.item(2), div.children.nobody].join()", "true,true,true,true,true,,,");
    try expect(world, "[div.childNodes[0] === one, div.childNodes[1].data, div.childNodes.item(2) === two, div.childNodes.length].join()", "true,text,true,3");
    try expect(world, "const seen = []; div.childNodes.forEach((n, i, list) => seen.push(n === div.childNodes[i], list === div.childNodes)); seen.join()", "true,true,true,true,true,true");
    try expect(world, "[[...div.children].every((e, i) => e === div.children[i]), Array.from(div.children)[1] === two, [...div.childNodes].length, Object.keys(div.children).join(' '), [...div.childNodes.entries()].map(([i, n]) => i + n.nodeName).join(' ')].join()", "true,true,3,0 1,0I 1#text 2B");
    try expect(world, "[div.attributes[0] === div.getAttributeNode('id'), div.attributes.id === div.getAttributeNode('id'), div.attributes.getNamedItem('class').value, div.attributes.item(9), 'data-x' in div.attributes].join()", "true,true,a b,,true");
    try expect(world, "[table.rows[0] === row, table.tBodies[0] === row.parentNode, row.cells[1].textContent, input.labels[0] === document.querySelector('label'), link.relList[0], link.relList.contains('next')].join()", "true,true,2,true,next,true");
    // What they change is the element, which every world reads.
    try ok(world, "div.classList.add('c'); div.classList.remove('a'); div.classList.toggle('d'); div.classList.replace('b', 'e'); div.style.color = 'blue'; div.style.setProperty('margin-left', '4px'); div.dataset.y = '2'; delete div.dataset.x; 'ok'");
    try ok(world, "const n = document.createAttribute('n'); n.value = '7'; div.attributes.setNamedItem(n); div.attributes.n === n ? 'ok' : 'another'");
    try ok(world, "div.children[0].remove(); div.children.length === 1 && div.children[0] === two ? 'ok' : 'not live'");
    try expect(both.page.realm, "[div.className, div.getAttribute('style'), div.dataset.y, div.dataset.x, div.getAttribute('n'), div.children.length].join()", "e c d,color: blue; margin-left: 4px;,2,,7,1");
    // A member of theirs refuses what is none of them, and takes one with an instance.
    try expect(world, "const get = Object.getOwnPropertyDescriptor(HTMLCollection.prototype, 'length').get; let said; try { get.call(div.classList); } catch (e) { said = e.name; } [said, get.call(div.children), get.call(document.getElementsByTagName('td'))].join()", "TypeError,1,2");
    try expect(world, "let refused; try { structuredClone(div.children); } catch (e) { refused = e.name; } refused", "DataCloneError");
}

test "bst598: one that reaches another world's script is that world's own there, and the same that its script reads" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var both = try Both.open(&queue);
    defer both.close();
    try ok(both.page.realm, names);
    const realms = [_]runtime.Context{ both.page.realm, both.world };
    for (realms) |realm| try ok(realm, "document.body.addEventListener('hand', (event) => { globalThis.got = event.detail; }); 'ok'");
    var buffer: [256]u8 = undefined;
    for (attributes) |row| for (realms) |from| {
        errdefer std.debug.print("{s}.{s}, from the {s}\n", .{ row[0], row[1], realmName(&both, from) });
        try ok(from, try std.fmt.bufPrint(&buffer, "document.body.dispatchEvent(new CustomEvent('hand', {{ detail: {s}.{s} }})); 'ok'", .{ row[0], row[1] }));
        for (realms) |to| {
            try expect(to, try std.fmt.bufPrint(&buffer, "[got === {0s}.{1s}, Object.getPrototypeOf(got) === Object.getPrototypeOf({0s}.{1s})].join()", .{ row[0], row[1] }), "true,true");
            try ok(to, "delete globalThis.got; 'ok'");
        }
    };
}

test "bst598: code that V8 has compiled answers for one as the interpreter does" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var both = try Both.open(&queue);
    defer both.close();
    // (V8's optimizing compiler has each of the two functions after some ten thousand turns.)
    try ok(both.world,
        \\globalThis.lists = [div.children, div.childNodes, div.classList, table.rows];
        \\globalThis.ask = (list) => { let sum = 0; for (let i = 0; i < 25000; i++) sum += list.length; return sum; };
        \\globalThis.first = (list) => { let same = 0; for (let i = 0; i < 25000; i++) if (list[0] === one) same++; return same; };
        \\'ok'
    );
    for (0..3) |_| {
        try expect(both.world, "lists.map(ask).join()", "50000,75000,50000,25000");
        try expect(both.world, "[first(div.children), first(div.childNodes), first(table.rows)].join()", "25000,25000,0");
    }
    // Lists of other makings at the same places.
    try expect(both.world, "[ask(document.getElementsByTagName('td')), ask(document.querySelectorAll('td')), ask(lists[0])].join()", "50000,50000,50000");
}
