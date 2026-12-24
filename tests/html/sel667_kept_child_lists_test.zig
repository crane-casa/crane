//! `childNodes` and `children` are nothing but a view of their node (GitHub #945): kept objects, as `element.style` is (engines/v8
//! held_objects.zig "Kept objects"; codegen's held_results.zig). The first read of one made an instance, a State, a wrapper and an edge
//! for it: 13,000 instructions, five times what a page's first look at a node's children takes in Chrome.
//!
//! What script sees of them is what it sees of a list of the same interface that has an instance: each question below is asked of both,
//! of one element's children - the kept list, and `getElementsByTagName('*')` or `querySelectorAll('*')`, which have the same items as
//! long as nothing hangs from them. And what is theirs alone: they are live, one object for as long as their node lives, whatever is
//! done to it, and every kind of node has its `childNodes`.
//! The collector's side: tests/v8/node650_kept_children_test.zig, whose table has these two.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const kept_page = @import("node650_kept_page.zig");
const runtime = @import("runtime");

const Page = kept_page.Page;

const markup =
    \\<!doctype html><body><p id=p>one<b>two</b><i>three</i><!--c--></p><svg><g id=g><path/></g></svg><math id=m><mi>x</mi></math>
    \\<template id=t><u>in</u>a</template><div id=host></div>
    \\<script>
    \\  const S = Symbol('s');
    \\  const say = (v) => v instanceof Node ? (v.id ? '#' + v.id : v.nodeName) : v === undefined ? 'undefined' : typeof v === 'function' ? 'function ' + v.name
    \\    : Array.isArray(v) ? `[${v.map(say)}]` : typeof v === 'object' && v !== null ? '{' + Reflect.ownKeys(v).map((k) => String(k) + ':' + say(v[k])) + '}' : String(v);
    \\  const four = () => { const e = document.createElement('div'); e.innerHTML = '<i id=a></i><b id=b name=n></b><i id=a name=m></i><img name=7>'; return e; };
    \\  const answer = (list, steps) => { try { return say(steps(list)); } catch (x) { return x.name + (x instanceof DOMException ? ' DOMException' : ''); } };
    \\  // The question asked of the kept list and of one with an instance: the answers, when they are the same one.
    \\  const both = (kept, other, steps) => { const one = answer(kept(four()), steps), two = answer(other(four()), steps); return one === two ? 'same' : `${one} is not ${two}`; };
    \\  const nodes = (steps) => both((e) => e.childNodes, (e) => e.querySelectorAll('*'), steps);
    \\  const elements = (steps) => both((e) => e.children, (e) => e.getElementsByTagName('*'), steps);
    \\  host.attachShadow({ mode: 'open' }).innerHTML = '<s>shadow</s>text';
    \\</script>
;

test "childNodes and children have no instance, on whatever kind of node" {
    const page = try Page.open(markup);
    defer page.close();
    for ([_][]const u8{
        "p",                                     "g",
        "m",                                     "document.createElement('x-y')",
        "document",                              "document.createDocumentFragment()",
        "t.content",                             "host.shadowRoot",
        "new Document()",                        "p.firstChild",
        "p.lastChild",                           "document.doctype",
        "document.createAttribute('a')",         "document.createProcessingInstruction('a', 'b')",
        "new Document().createCDATASection('')", "document.createTextNode('')",
    }) |node| {
        errdefer std.debug.print("{s}\n", .{node});
        var buffer: [256]u8 = undefined;
        try testing.expect(!try page.hasInstance(try std.fmt.bufPrint(&buffer, "({s}).childNodes", .{node})));
        try page.expectText(try std.fmt.bufPrint(&buffer, "((n) => [n.childNodes === n.childNodes, n.childNodes instanceof NodeList, n.childNodes.length === [...n.childNodes].length].join())({s})", .{node}), "true,true,true");
    }
    for ([_][]const u8{ "p", "g", "m", "document", "document.createDocumentFragment()", "t.content", "host.shadowRoot", "new Document()" }) |node| {
        errdefer std.debug.print("{s}\n", .{node});
        var buffer: [256]u8 = undefined;
        try testing.expect(!try page.hasInstance(try std.fmt.bufPrint(&buffer, "({s}).children", .{node})));
        try page.expectText(try std.fmt.bufPrint(&buffer, "((n) => [n.children === n.children, n.children instanceof HTMLCollection, n.children !== n.childNodes, n.children.length === n.childElementCount].join())({s})", .{node}), "true,true,true,true");
    }
    // Every other list of the two interfaces has one.
    for ([_][]const u8{ "p.querySelectorAll('b')", "p.getElementsByTagName('b')", "document.forms", "document.createElement('select').options" }) |list| try testing.expect(try page.hasInstance(list));
}

test "what script reads of either is what it reads of a list with an instance" {
    const page = try Page.open(markup);
    defer page.close();
    for (questions) |question| {
        errdefer std.debug.print("{s}\n", .{question});
        var buffer: [1024]u8 = undefined;
        try page.expectText(try std.fmt.bufPrint(&buffer, "nodes({s})", .{question}), "same");
        try page.expectText(try std.fmt.bufPrint(&buffer, "elements({s})", .{question}), "same");
    }
    for (named_questions) |question| {
        errdefer std.debug.print("{s}\n", .{question});
        var buffer: [1024]u8 = undefined;
        try page.expectText(try std.fmt.bufPrint(&buffer, "elements({s})", .{question}), "same");
    }
    for (iterable_questions) |question| {
        errdefer std.debug.print("{s}\n", .{question});
        var buffer: [1024]u8 = undefined;
        try page.expectText(try std.fmt.bufPrint(&buffer, "nodes({s})", .{question}), "same");
    }
}

/// Of a list of either interface. Asked by tests/html/ins653_kept_element_lists_test.zig too.
pub const questions = [_][]const u8{
    "(l) => [l.length, l[0], l[3], l[4], l['1'], l['01'], l[-1], l[4294967295], l[1.5]]",
    "(l) => [l.item(0), l.item(3), l.item(4), l.item(-1), l.item(4294967296), l.item('2'), l.item(NaN), l.item({ valueOf: () => 1 })]",
    "(l) => l.item()",
    "(l) => [0 in l, 3 in l, 4 in l, 'length' in l, 'item' in l, 'a' in l, 'zz' in l, S in l]",
    "(l) => [Object.keys(l), Object.entries(l).length, Object.getOwnPropertyNames(l), Reflect.ownKeys(l)]",
    "(l) => [Object.getOwnPropertyDescriptor(l, 0), Object.getOwnPropertyDescriptor(l, 9), Object.getOwnPropertyDescriptor(l, 'length'), Object.getOwnPropertyDescriptor(l, 'a')]",
    "(l) => { const r = []; for (const k in l) r.push(k); return r; }",
    "(l) => { l[0] = 'z'; l[9] = 'z'; return [l[0], l[9], delete l[0], delete l[9], l.length]; }",
    "(l) => { 'use strict'; l[0] = 'z'; }",
    "(l) => { 'use strict'; l[9] = 'z'; }",
    "(l) => { 'use strict'; delete l[0]; }",
    "(l) => { 'use strict'; return delete l[9]; }",
    "(l) => { 'use strict'; l.length = 1; }",
    "(l) => Object.defineProperty(l, 0, { value: 1 })",
    "(l) => Object.defineProperty(l, 9, { value: 1 })",
    "(l) => { Object.defineProperty(l, 'mine', { value: 1 }); return [l.mine, delete l.mine, Object.getOwnPropertyNames(l)]; }",
    "(l) => { l.mine = 1; l[S] = 2; return [l.mine, l[S], Reflect.ownKeys(l), delete l.mine, l.mine]; }",
    "(l) => Object.freeze(l)",
    "(l) => [Object.isExtensible(l), Reflect.preventExtensions(l)]",
    "(l) => { Object.setPrototypeOf(l, null); return [l[0], l.length, l.item, 0 in l, Object.keys(l)]; }",
    "(l) => { const o = Object.create(l); return [o[0], 1 in o, Object.keys(o)]; }",
    "(l) => Object.create(l).length",
    "(l) => { const o = Object.create(l); o[0] = 1; o.mine = 2; return [o[0], o.mine, l.mine]; }",
    "(l) => [String(l) === '[object ' + l.constructor.name + ']', l + '', typeof l, l.constructor.name, Object.getPrototypeOf(l) === l.constructor.prototype]",
    "(l) => [[...l], Array.from(l), Array.from(l, (n, i) => i), ((...a) => a)(...l), [...l.constructor.prototype[Symbol.iterator].call(l)]]",
    "(l) => { const r = []; for (const n of l) r.push(n); return r; }",
    "(l) => [Array.prototype.indexOf.call(l, l[2]), Array.prototype.indexOf.call(l, l[1], 2), Array.prototype.indexOf.call(l, null), Array.prototype.includes.call(l, l[3]), Array.prototype.lastIndexOf.call(l, l[0])]",
    "(l) => [Array.prototype.slice.call(l, 1, 3), Array.prototype.map.call(l, (n) => n.id), Array.prototype.filter.call(l, (n) => n.id === 'a').length, Array.prototype.at.call(l, -1), Array.prototype.concat.call([], l).length]",
    "(l) => Array.prototype.push.call(l, 1)",
    "(l) => Array.prototype.reverse.call(l)",
    "(l) => { Object.defineProperty(l, 'length', { value: 1, configurable: true }); return [[...l], l.length, Array.from(l), Array.prototype.slice.call(l)]; }",
    "(l) => { const p = Object.getPrototypeOf(l), own = p[Symbol.iterator]; p[Symbol.iterator] = function* () { yield 'mine'; }; try { return [...l]; } finally { p[Symbol.iterator] = own; } }",
    "(l) => { const [first, ...rest] = l; return [first, rest]; }",
    "(l) => { const { length, 0: first, ...rest } = l; return [length, first, Reflect.ownKeys(rest)]; }",
    "(l) => JSON.stringify(l)",
    "(l) => structuredClone(l)",
    "(l) => document.body.append(l)",
    "(l) => { document.body.append(l); }",
    "(l) => [Object.getOwnPropertyDescriptor(l.constructor.prototype, 'length').get.call(l), l.constructor.prototype.item.call(l, 1)]",
    "(l) => l.constructor.prototype.item.call({}, 1)",
    "(l) => l.constructor.prototype.item.call(document.body, 1)",
    "(l) => l.constructor.prototype.item.call(document.body.classList, 1)",
    "(l) => [new Set([l, l]).size, new WeakMap([[l, 1]]).get(l), Object.is(l, l), l == l]",
    "(l) => { const e = new Proxy(l, {}); return [e[0], Reflect.get(l, 1), Reflect.has(l, 1), Reflect.set(l, 1, 2), Reflect.deleteProperty(l, 1)]; }",
};

/// Of an HTMLCollection.
pub const named_questions = [_][]const u8{
    "(l) => [l.a, l.b, l.n, l.m, l['7'], l.zz, l['']]",
    "(l) => [l.namedItem('a'), l.namedItem('n'), l.namedItem('m'), l.namedItem('7'), l.namedItem(''), l.namedItem('zz'), l.namedItem({ toString: () => 'b' }), l.namedItem(null)]",
    "(l) => l.namedItem()",
    "(l) => ['a' in l, 'n' in l, '7' in l, 'zz' in l, Object.hasOwn(l, 'a'), l.propertyIsEnumerable('a')]",
    "(l) => { l.a = 1; return [l.a, delete l.a, l.a]; }",
    "(l) => { 'use strict'; l.a = 1; }",
    "(l) => { 'use strict'; delete l.a; }",
    "(l) => Object.defineProperty(l, 'a', { value: 1 })",
    "(l) => { l.later = 1; l[1].id = 'later'; return [l.later, l.namedItem('later'), delete l.later, l.later]; }",
    "(l) => { l[1].id = 'length'; l[0].id = 'item'; return [l.length, typeof l.item, l.namedItem('length'), l.namedItem('item')]; }",
    "(l) => { const n = l.b; l[1].id = 'c'; return [n, l.b, l.c, l.namedItem('b'), Object.getOwnPropertyNames(l)]; }",
    "(l) => { l[1].removeAttribute('name'); l[0].setAttribute('name', 'n'); return [l.n, l.namedItem('n')]; }",
    "(l) => { l[0].id = 'x'.repeat(300) + '\\u20ac'; return l.namedItem('x'.repeat(300) + '\\u20ac') === l[0]; }",
    "(l) => { l.mine = 1; Object.setPrototypeOf(l, { p: 1, a: 'proto' }); return [l.p, l.a, l.mine, 'p' in l]; }",
};

/// Of a NodeList, which is iterable<Node>.
pub const iterable_questions = [_][]const u8{
    "(l) => [[...l.values()], [...l.keys()], [...l.entries()].map(([k, v]) => [k, v])]",
    "(l) => { const r = []; l.forEach(function (n, i, all) { r.push(n, i, all === l, this === r); }, r); return r; }",
    "(l) => l.forEach()",
    "(l) => [l.forEach === Array.prototype.forEach, l[Symbol.iterator] === Array.prototype[Symbol.iterator], l.entries === Array.prototype.entries]",
    "(l) => { const i = l.values(); i.next(); return [i.next().value, i[Symbol.toStringTag], [...i]]; }",
};

test "either is live, and says what the tree is after each change of it" {
    const page = try Page.open(markup);
    defer page.close();
    // Each list against a walk along the links, after every one of 4,000 changes that a number draws, in three trees at once.
    try page.run(
        \\globalThis.walked = (n, elements) => { const r = []; for (let c = n.firstChild; c; c = c.nextSibling) if (!elements || c.nodeType === 1) r.push(c); return r; };
        \\globalThis.same = (list, now) => {
        \\  if (list.length !== now.length) throw new Error(`length ${list.length}, not ${now.length}`);
        \\  const at = now.length >> 1;
        \\  for (const i of [0, now.length - 1, at, at + 1, at - 1, now.length]) if (list[i] !== now[i] || (i >= 0 && list.item(i) !== (now[i] ?? null))) throw new Error('item ' + i);
        \\  if (now.length && Array.prototype.indexOf.call(list, now[at]) !== at) throw new Error('indexOf');
        \\};
        \\let seed = 7; globalThis.draw = (n) => (seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff) % n;
        \\const roots = [document.createElement('div'), document.createDocumentFragment(), document.createElement('div').attachShadow({ mode: 'open' })];
        \\const kept = roots.map((r) => [r.childNodes, r.children]);
        \\const make = () => [() => document.createElement('b'), () => document.createTextNode('t'), () => document.createComment('c')][draw(3)]();
        \\for (let step = 0; step < 4000; step++) {
        \\  const which = draw(3), r = roots[which], n = r.childNodes.length, at = r.childNodes[draw(n + 1)] ?? null;
        \\  switch (draw(9)) {
        \\    case 0: case 1: case 2: r.insertBefore(make(), at); break;
        \\    case 3: at?.remove(); break;
        \\    case 4: at?.replaceWith(make(), make()); break;
        \\    case 5: roots[draw(3)].append(...Array.from(r.childNodes).slice(0, draw(4))); break;
        \\    case 6: if (n > 40) r.replaceChildren(make()); break;
        \\    case 7: if (r.innerHTML !== undefined && draw(6) === 0) r.innerHTML = '<i></i>text<b></b>'; break;
        \\    case 8: r.normalize(); break;
        \\  }
        \\  roots.forEach((r, i) => { same(kept[i][0], walked(r, false)); same(kept[i][1], walked(r, true)); });
        \\  if (kept[which][0] !== r.childNodes || kept[which][1] !== r.children) throw new Error('another object');
        \\}
    );
}

test "a loop over either sees what is changed under it, as a list with an instance has it" {
    const page = try Page.open(markup);
    defer page.close();
    for ([_]struct { []const u8, []const u8 }{
        // Every second one stays, for the list closes up behind the loop.
        .{ "(() => { const e = four(); for (const n of e.childNodes) n.remove(); return say([...e.childNodes]); })()", "[#b,IMG]" },
        .{ "(() => { const e = four(); for (const n of e.children) n.remove(); return say([...e.children]); })()", "[#b,IMG]" },
        .{ "(() => { const e = four(); let seen = 0; for (const n of e.childNodes) if (seen++ < 6) e.append('x'); return [seen, e.childNodes.length].join(); })()", "10,10" },
        .{ "(() => { const e = four(); while (e.children.length) e.children[0].remove(); return [e.children.length, e.childNodes.length, e.children[0]].join(); })()", "0,0," },
        .{ "(() => { const e = four(), l = e.children; e.children[1].remove(); return say([l.a, l.b, l.n, l.length, l.namedItem('m')]); })()", "[#a,undefined,undefined,3,#a]" },
        .{ "(() => { const e = four(), l = e.children, before = l.m; e.append(l[0]); return say([before === l.m, l.a === l[1], l[3].id, Object.keys(l)]); })()", "[true,true,a,[0,1,2,3]]" },
        // The names are those of the children alone.
        .{ "(() => { const e = document.createElement('div'); e.innerHTML = '<p><i id=deep></i></p>'; return say([e.children.deep, e.children.namedItem('deep')]); })()", "[undefined,null]" },
    }) |row| try page.expectText(row[0], row[1]);
}

test "either is one object, with what the page put on it, for as long as its node lives" {
    const page = try Page.open(markup);
    defer page.close();
    // Moved into another document, a frame's and back, and with nothing but the list to keep the node.
    try page.run(
        \\globalThis.f = document.createElement('iframe'); document.body.append(f);
        \\globalThis.e = four(); e.childNodes.mark = 1; e.children.mark = 2; e.append('text'); e.lastChild.childNodes.mark = 3;
        \\globalThis.all = [e.childNodes, e.children, e.lastChild.childNodes];
        \\globalThis.still = (where) => { if ([e.childNodes, e.children, e.lastChild.childNodes].some((l, i) => l !== all[i] || l.mark !== i + 1)) throw new Error(where); };
        \\new Document().adoptNode(e); still('another document');
        \\f.contentDocument.body.append(e); still('a frame');
        \\f.remove(); still('a frame that ended');
        \\document.body.append(e); still('back');
        \\delete globalThis.f;
    );
    try page.collect();
    try page.run("still('a collection'); e.remove(); globalThis.n = all[0]; delete globalThis.e; delete globalThis.all;");
    try page.collect();
    try page.expectText("[n.mark, n.length, n[0].id, n[0].parentNode.children.mark, n[0].parentNode.childNodes === n].join()", "1,5,a,2,true");
}

fn aWorldHasItsOwn() !void {
    const page = try Page.open(markup);
    defer page.close();
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__sel667_kept__", false);
    try page.run("p.childNodes[Symbol.for('mine')] = 'page'; p.children[Symbol.for('mine')] = 'page';");
    for ([_][]const u8{ "childNodes", "children" }) |attribute| {
        errdefer std.debug.print("{s}\n", .{attribute});
        var buffer: [512]u8 = undefined;
        try kept_page.expectIn(world, try std.fmt.bufPrint(&buffer, "((l) => [l[Symbol.for('mine')], l.length, l[0].nodeName, l === document.getElementById('p').{0s}, [...l].length].join())(document.getElementById('p').{0s})", .{attribute}), if (std.mem.eql(u8, attribute, "children")) ",2,B,true,2" else ",4,#text,true,4");
    }
    try page.expectText("[p.childNodes[Symbol.for('mine')], p.children[Symbol.for('mine')]].join()", "page,page");
}

test "an isolated world has its own two, over the same children" {
    try helpers.onFreshThread(aWorldHasItsOwn);
}

/// Nodes made by `make`, asked by `ask` and dropped in one collection.
fn dropped(page: Page, comptime make: []const u8, comptime ask: []const u8) !struct { nodes: u64, plain: u64 } {
    const books = &((page.browser.event_loop orelse return error.NoEventLoop).deferred_teardown orelse return error.NoQueue).books;
    const nodes = books.freed_nodes;
    const plain = books.freed_plain;
    try page.run("for (let i = 0; i < 300; i++) { const n = " ++ make ++ "; " ++ ask ++ "; }");
    try page.collect();
    return .{ .nodes = books.freed_nodes - nodes, .plain = books.freed_plain - plain };
}

test "a node whose lists were read ends as one whose lists were not" {
    const page = try Page.open(markup);
    defer page.close();
    try page.collect();
    inline for (.{ "document.createElement('p')", "document.createTextNode('t')", "document.createComment('c')", "document.createDocumentFragment()", "(() => { const e = document.createElement('p'); e.append('t', document.createElement('b')); return e; })()" }) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        const unread = try dropped(page, make, "");
        const read = try dropped(page, make, "n.childNodes.length; n.children?.length");
        errdefer std.debug.print("{d} nodes, {d} of them the plain way; read, {d} and {d}\n", .{ unread.nodes, unread.plain, read.nodes, read.plain });
        try testing.expect(unread.nodes >= 290);
        try testing.expectEqual(unread.nodes, read.nodes);
        // One hold is in the node's own word, and ends with it. A second one's block does not.
        const one = try dropped(page, make, "n.childNodes.length");
        try testing.expect(one.plain + 10 >= unread.plain);
    }
}
