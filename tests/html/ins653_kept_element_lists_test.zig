//! The lists that one kind of element has - the `rows` of a table and of a section of one, a row's `cells`, a table's `tBodies`, a
//! control's `labels` - are nothing but a view of their element (GitHub #963, #945): kept objects, as every node's `childNodes` is
//! (engines/v8 held_objects.zig "Kept objects"; codegen's held_results.zig). `createElement('table').rows` took 18,900 instructions,
//! 1,600 of them the table's, where Chrome takes 4,200 for both.
//!
//! What script sees of one is what it sees of a list of the same interface that has an instance: the questions of
//! sel667_kept_child_lists_test.zig, each asked of both. And what is theirs alone: they say what the tree is after every change of it,
//! they look for their elements once in one state of it, and each is one object for as long as its element lives.
//! The collector's side: tests/v8/node650_kept_children_test.zig, whose table has these too.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const kept_page = @import("node650_kept_page.zig");
const child_lists = @import("sel667_kept_child_lists_test.zig");

const Page = kept_page.Page;

/// `LISTS`: of each list the attribute, a selector that finds the same elements, and an element that has the list with four of them in it.
const markup =
    \\<!doctype html><body><p id=p></p>
    \\<script>
    \\  const S = Symbol('s');
    \\  const say = (v) => v instanceof Node ? (v.id ? '#' + v.id : v.nodeName) : v === undefined ? 'undefined' : typeof v === 'function' ? 'function ' + v.name
    \\    : Array.isArray(v) ? `[${v.map(say)}]` : typeof v === 'object' && v !== null ? '{' + Reflect.ownKeys(v).map((k) => String(k) + ':' + say(v[k])) + '}' : String(v);
    \\  const make = (html) => { const e = document.createElement('div'); e.innerHTML = html; return e.firstElementChild; };
    \\  const four = (tag, more = '') => `<${tag} id=a${more}></${tag}><${tag} id=b name=n${more}></${tag}><${tag} id=a name=m${more}></${tag}><${tag} name=7${more}></${tag}>`;
    \\  const control = (tag) => ['labels', 'label', () => { const c = document.createElement(tag); c.id = 'x'; make(`<div>${four('label', ' for=x')}</div>`).append(c); return c; }];
    \\  const LISTS = {
    \\    table: ['rows', 'tr', () => make(`<table>${four('tr')}</table>`)],
    \\    head: ['rows', 'tr', () => make(`<table><thead>${four('tr')}</thead></table>`).tHead],
    \\    row: ['cells', 'td', () => make(`<table><tr>${four('td')}</tr></table>`).querySelector('tr')],
    \\    bodies: ['tBodies', 'tbody', () => make(`<table>${four('tbody')}</table>`)],
    \\    input: control('input'), button: control('button'), meter: control('meter'), output: control('output'), progress: control('progress'),
    \\    select: control('select'), textarea: control('textarea'),
    \\  };
    \\  const answer = (list, steps) => { try { return say(steps(list)); } catch (x) { return x.name + (x instanceof DOMException ? ' DOMException' : ''); } };
    \\  // The question asked of the kept list and of one with an instance: the answers, when they are the same one.
    \\  const both = (which, steps) => {
    \\    const [attribute, tag, element] = LISTS[which], other = (e) => which === attribute ? null : attribute === 'labels' ? e.parentNode.querySelectorAll(tag) : e.getElementsByTagName(tag);
    \\    const one = answer(element()[attribute], steps), two = answer(other(element()), steps);
    \\    return one === two ? 'same' : `${one} is not ${two}`;
    \\  };
    \\</script>
;

const collections = [_][]const u8{ "table", "head", "row", "bodies" };
const label_lists = [_][]const u8{ "input", "button", "meter", "output", "progress", "select", "textarea" };

test "the lists of one kind of element have no instance" {
    const page = try Page.open(markup);
    defer page.close();
    for (collections ++ label_lists) |which| {
        errdefer std.debug.print("{s}\n", .{which});
        var buffer: [256]u8 = undefined;
        try testing.expect(!try page.hasInstance(try std.fmt.bufPrint(&buffer, "(([a, , e]) => e()[a])(LISTS.{s})", .{which})));
        try page.expectText(
            try std.fmt.bufPrint(&buffer, "(([a, , e]) => {{ const o = e(), l = o[a]; return [l === o[a], l.length, Object.getPrototypeOf(l) === (a === 'labels' ? NodeList : HTMLCollection).prototype].join(); }})(LISTS.{s})", .{which}),
            "true,4,true",
        );
    }
    // Of an element with nothing in it, and of one that no parser made.
    for ([_][]const u8{ "table').rows", "table').tBodies", "tbody').rows", "thead').rows", "tfoot').rows", "tr').cells", "input').labels" }) |list| {
        var buffer: [128]u8 = undefined;
        try testing.expect(!try page.hasInstance(try std.fmt.bufPrint(&buffer, "document.createElement('{s}", .{list})));
        try page.expectText(try std.fmt.bufPrint(&buffer, "((l) => [l.length, l[0], l.item(0), [...l].length].join())(document.createElement('{s})", .{list}), "0,,,0");
    }
}

test "what script reads of one is what it reads of a list with an instance" {
    const page = try Page.open(markup);
    defer page.close();
    var buffer: [1024]u8 = undefined;
    for (collections ++ label_lists[0..1].*) |which| for (child_lists.questions) |question| {
        errdefer std.debug.print("{s}: {s}\n", .{ which, question });
        try page.expectText(try std.fmt.bufPrint(&buffer, "both('{s}', {s})", .{ which, question }), "same");
    };
    for (collections) |which| for (child_lists.named_questions) |question| {
        errdefer std.debug.print("{s}: {s}\n", .{ which, question });
        try page.expectText(try std.fmt.bufPrint(&buffer, "both('{s}', {s})", .{ which, question }), "same");
    };
    for (child_lists.iterable_questions) |question| {
        errdefer std.debug.print("{s}\n", .{question});
        try page.expectText(try std.fmt.bufPrint(&buffer, "both('input', {s})", .{question}), "same");
    }
}

test "a table's lists say what the tree is after each change of it" {
    const page = try Page.open(markup);
    defer page.close();
    // Each list against a walk along the links, after every one of 3,000 changes that a number draws, in two tables at once.
    try page.run(
        \\const HTML = 'http://www.w3.org/1999/xhtml', is = (n, ...names) => n.namespaceURI === HTML && names.includes(n.localName);
        \\const kids = (n, ...names) => { const r = []; for (let c = n.firstElementChild; c; c = c.nextElementSibling) if (is(c, ...names)) r.push(c); return r; };
        \\const rows = (t) => is(t, 'table') ? [...kids(t, 'thead').flatMap((s) => kids(s, 'tr')), ...kids(t, 'tr', 'tbody').flatMap((s) => is(s, 'tr') ? [s] : kids(s, 'tr')), ...kids(t, 'tfoot').flatMap((s) => kids(s, 'tr'))] : kids(t, 'tr');
        \\const same = (what, list, now) => {
        \\  const at = now.length >> 1;
        \\  if (list.length !== now.length) throw new Error(`${what}: length ${list.length}, not ${now.length}`);
        \\  for (const i of [0, now.length - 1, at, now.length]) if (list[i] !== now[i] || (i >= 0 && list.item(i) !== (now[i] ?? null))) throw new Error(`${what}: item ${i}`);
        \\  if (now.length && Array.prototype.indexOf.call(list, now[at]) !== at) throw new Error(`${what}: indexOf`);
        \\  const named = now.find((n) => n.id === 'y');
        \\  if (list.y !== named || list.namedItem('y') !== (named ?? null)) throw new Error(`${what}: name`);
        \\};
        \\let seed = 11; const draw = (n) => ((seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff) >>> 12) % n;
        \\const names = ['thead', 'tbody', 'tbody', 'tfoot', 'tr', 'tr', 'tr', 'td', 'th', 'caption', 'i'];
        \\const make2 = () => { const name = names[draw(names.length)], e = draw(12) ? document.createElement(name) : document.createElementNS('urn:x', name); if (!draw(5)) e.id = 'y'; return e; };
        \\const tables = [document.createElement('table'), document.createElement('table')], all = [...tables];
        \\document.body.append(tables[0]);
        \\const kept = new Map(), listOf = (e, a) => { const key = a + all.indexOf(e); if (!kept.has(key)) kept.set(key, e[a]); if (kept.get(key) !== e[a]) throw new Error('another object'); return e[a]; };
        \\for (let step = 0; step < 3000; step++) {
        \\  const to = all[draw(all.length)];
        \\  switch (draw(8)) {
        \\    case 0: case 1: case 2: { const e = make2(); if (all.length < 60) all.push(e); to.insertBefore(e, to.childNodes[draw(to.childNodes.length + 1)] ?? null); break; }
        \\    case 3: { const e = all[2 + draw(all.length - 2)]; if (e && !e.contains(to)) to.append(e); break; }
        \\    case 4: if (draw(3) === 0) to.lastElementChild?.remove(); break;
        \\    case 5: if (is(to, 'table')) to.insertRow(draw(rows(to).length + 1)); else if (is(to, 'tr')) to.insertCell(-1); break;
        \\    case 6: if (is(to, 'table', 'tbody') && rows(to).length) to.deleteRow(draw(rows(to).length)); break;
        \\    case 7: to.id = draw(2) ? 'y' : ''; break;
        \\  }
        \\  for (const e of [...tables, all[draw(all.length)]]) {
        \\    if (is(e, 'table')) { same('table.rows', listOf(e, 'rows'), rows(e)); same('table.tBodies', listOf(e, 'tBodies'), kids(e, 'tbody')); }
        \\    if (is(e, 'thead', 'tbody', 'tfoot')) same('section.rows', listOf(e, 'rows'), rows(e));
        \\    if (is(e, 'tr')) same('row.cells', listOf(e, 'cells'), kids(e, 'td', 'th'));
        \\  }
        \\}
    );
}

test "labels says which labels are its control's after each change" {
    const page = try Page.open(markup);
    defer page.close();
    // Against every label of the control's tree that says the control is its own, after each of 1,000 changes.
    try page.run(
        \\const place = document.body.appendChild(document.createElement('div')), shadow = document.createElement('div').attachShadow({ mode: 'open' });
        \\const roots = [place, shadow, document.createElement('section')], ids = ['x', 'y', ''], tags = ['input', 'select', 'button', 'input', 'span'];
        \\const labels = Array.from({ length: 5 }, () => document.createElement('label')), controls = tags.map((t) => document.createElement(t));
        \\const kept = controls.map((c) => c.labels);
        \\let seed = 5; const draw = (n) => ((seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff) >>> 12) % n;
        \\let some = 0;
        \\for (let step = 0; step < 1000; step++) {
        \\  const c = controls[draw(controls.length)], l = labels[draw(labels.length)];
        \\  switch (draw(8)) {
        \\    case 0: c.id = ids[draw(3)]; break;
        \\    case 1: if (draw(3)) l.htmlFor = ids[draw(3)]; else l.removeAttribute('for'); break;
        \\    case 2: roots[draw(3)].append(c); break;
        \\    case 3: roots[draw(3)].append(l); break;
        \\    case 4: if (!c.contains(l)) l.append(c); break;
        \\    case 5: if (!l.contains(place)) roots[draw(3)].prepend(l); break;
        \\    case 6: if (c.localName === 'input') c.type = draw(2) ? 'hidden' : 'text'; break;
        \\    case 7: draw(2) ? l.remove() : c.remove(); break;
        \\  }
        \\  controls.forEach((c, i) => {
        \\    if (c.localName === 'span') { if (c.labels !== undefined) throw new Error('a span has labels'); return; }
        \\    if (c.type === 'hidden') { if (c.labels !== null) throw new Error('a hidden input has labels'); return; }
        \\    const root = c.getRootNode(), now = [...(root.matches?.('label') ? [root] : []), ...root.querySelectorAll('label')].filter((l) => l.control === c);
        \\    if (c.labels !== kept[i]) throw new Error('another list');
        \\    if (c.labels.length !== now.length || now.some((l, j) => c.labels[j] !== l || c.labels.item(j) !== l) || c.labels[now.length] !== undefined) throw new Error(`step ${step}: ${say([...c.labels])}, not ${say(now)}`);
        \\    some += now.length;
        \\  });
        \\}
        \\if (some < 300) throw new Error(`only ${some} labels`);
    );
}

test "an input in the Hidden state has no labels, and its list again when it is shown" {
    const page = try Page.open(markup);
    defer page.close();
    try page.expectText("(() => { const i = document.createElement('input'), l = i.labels; l.mark = 1; i.type = 'hidden'; const none = i.labels; i.type = 'text'; return [none, i.labels === l, i.labels.mark].join(); })()", ",true,1");
    try page.expectText("(() => { const i = document.createElement('input'); i.type = 'hidden'; const none = i.labels; i.type = 'checkbox'; return [none, i.labels.length, i.labels === i.labels].join(); })()", ",0,true");
    // A list that was read before the input was hidden is of the input still: no label is a hidden input's.
    try page.expectText("(() => { const e = make('<label><input></label>'), i = e.firstChild, l = i.labels, before = l.length; i.type = 'hidden'; const now = l.length; i.type = 'text'; return [before, now, l.length].join(); })()", "1,0,1");
}

test "either is one object, with what the page put on it, for as long as its element lives" {
    const page = try Page.open(markup);
    defer page.close();
    // Moved into another document, a frame's and back, and with nothing but a list to keep the element.
    try page.run(
        \\globalThis.f = document.createElement('iframe'); document.body.append(f);
        \\globalThis.t = LISTS.table[2](); globalThis.i = LISTS.input[2](); globalThis.r = t.rows[1]; r.insertCell(-1);
        \\globalThis.read = () => [t.rows, t.tBodies, t.tBodies[0].rows, r.cells, i.labels];
        \\globalThis.all = read(); all.forEach((l, n) => { l.mark = n; });
        \\globalThis.still = (where) => { if (read().some((l, n) => l !== all[n] || l.mark !== n || !l.length)) throw new Error(where); };
        \\const other = new Document(); other.adoptNode(t); other.adoptNode(i.parentNode); still('another document');
        \\f.contentDocument.body.append(t, i.parentNode); still('a frame');
        \\f.remove(); still('a frame that ended');
        \\document.body.append(t, i.parentNode); still('back');
        \\delete globalThis.f;
    );
    try page.collect();
    try page.run("still('a collection'); t.remove(); i.parentNode.remove(); globalThis.n = all[0]; globalThis.l = all[4]; for (const g of ['t', 'i', 'r', 'all', 'read', 'still']) delete globalThis[g];");
    try page.collect();
    try page.expectText("[n.mark, n.length, n[1].id, n[1].cells.mark, n[1].parentNode.parentNode.rows === n, l.mark, l.length, l[3].control.labels === l].join()", "0,4,b,3,true,4,4,true");
}

test "a list looks for its elements once in one state of the tree" {
    const page = try Page.open(markup);
    defer page.close();
    try page.run(
        \\globalThis.t = document.createElement('table'); for (let i = 0; i < 40; i++) { const r = t.insertRow(-1); r.id = 'r' + i; for (let j = 0; j < 5; j++) r.insertCell(-1); }
        \\globalThis.i = LISTS.input[2](); i.parentNode.append(t);
        \\globalThis.loop = (l) => { let seen = 0; for (let k = 0; k < l.length; k++) seen += l[k] === l.item(k); return seen + [...l].length; };
    );
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    for ([_]struct { []const u8, []const u8, u64 }{
        .{ "loop(t.rows)", "80", 1 },
        .{ "loop(t.rows) + loop(t.tBodies)", "82", 1 },
        .{ "[...t.rows].map((r) => loop(r.cells)).join() === Array(40).fill(10).join()", "true", 40 },
        .{ "[t.rows.r3.id, t.rows.namedItem('r39').id, t.rows.none].join()", "r3,r39,", 0 },
        .{ "loop(i.labels)", "8", 1 },
        .{ "loop(i.labels) + loop(i.labels)", "16", 0 },
        // Of one with nothing in it, none is looked for.
        .{ "loop(document.createElement('table').rows)", "0", 0 },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const before = counts.lists_filled;
        try page.expectText(row[0], row[1]);
        try testing.expectEqual(row[2], counts.lists_filled - before);
    }
}

fn aWorldHasItsOwn() !void {
    const page = try Page.open(markup);
    defer page.close();
    try page.run("for (const [name, [a, , e]] of Object.entries(LISTS)) { const o = e(), top = o.parentNode?.closest('table') ?? (a === 'labels' ? o.parentNode : o); top.id = name; o.id = name + '-of'; if (a === 'labels') for (const l of top.children) l.htmlFor = o.id; document.body.append(top); o[a][Symbol.for('mine')] = 'page'; }");
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__ins653_kept__", false);
    for (collections ++ label_lists) |which| {
        errdefer std.debug.print("{s}\n", .{which});
        const attribute = if (std.mem.eql(u8, which, "row")) "cells" else if (std.mem.eql(u8, which, "bodies")) "tBodies" else for (collections) |one| {
            if (std.mem.eql(u8, one, which)) break "rows";
        } else "labels";
        var buffer: [512]u8 = undefined;
        try kept_page.expectIn(world, try std.fmt.bufPrint(&buffer, "((e) => ((l) => [l[Symbol.for('mine')], l.length, l === e.{0s}, [...l].length].join())(e.{0s}))(document.getElementById('{1s}-of'))", .{ attribute, which }), ",4,true,4");
        try page.expectText(try std.fmt.bufPrint(&buffer, "document.getElementById('{1s}-of').{0s}[Symbol.for('mine')]", .{ attribute, which }), "page");
    }
}

test "an isolated world has its own of each, over the same elements" {
    try helpers.onFreshThread(aWorldHasItsOwn);
}

/// Elements made by `make`, asked by `ask` and dropped in one collection.
fn dropped(page: Page, comptime make: []const u8, comptime ask: []const u8) !struct { nodes: u64, plain: u64 } {
    const books = &((page.browser.event_loop orelse return error.NoEventLoop).deferred_teardown orelse return error.NoQueue).books;
    const nodes = books.freed_nodes;
    const plain = books.freed_plain;
    try page.run("for (let i = 0; i < 300; i++) { const n = " ++ make ++ "; " ++ ask ++ "; }");
    try page.collect();
    return .{ .nodes = books.freed_nodes - nodes, .plain = books.freed_plain - plain };
}

test "an element whose list was read ends as one whose list was not" {
    const page = try Page.open(markup);
    defer page.close();
    try page.collect();
    inline for (.{ .{ "table", "rows" }, .{ "tbody", "rows" }, .{ "tr", "cells" }, .{ "meter", "labels" }, .{ "progress", "labels" } }) |row| {
        errdefer std.debug.print("{s}.{s}\n", .{ row[0], row[1] });
        const make = "document.createElement('" ++ row[0] ++ "')";
        const unread = try dropped(page, make, "");
        const read = try dropped(page, make, "n." ++ row[1] ++ ".length");
        errdefer std.debug.print("{d} nodes, {d} of them the plain way; read, {d} and {d}\n", .{ unread.nodes, unread.plain, read.nodes, read.plain });
        try testing.expect(unread.nodes >= 290 and unread.plain >= 290);
        try testing.expectEqual(unread.nodes, read.nodes);
        try testing.expect(read.plain + 10 >= unread.plain);
    }
    // What observes it is no list: the block that has both stays with the element, which takes its whole chain, and that ends the registration.
    const observed = try dropped(page, "document.createElement('table')", "n.rows.length; globalThis.o ??= new MutationObserver(() => {}); o.observe(n, { childList: true })");
    errdefer std.debug.print("observed: {d} nodes, {d} of them the plain way\n", .{ observed.nodes, observed.plain });
    try testing.expect(observed.nodes >= 290 and observed.plain <= 10);
    try page.expectText("(() => { const t = document.createElement('table'); t.rows.length; o.observe(t, { childList: true }); t.insertRow(-1); return [o.takeRecords().length, t.rows.length].join(); })()", "1,1");
}
