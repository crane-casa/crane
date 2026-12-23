//! `[...list]`, `Array.from(list)`, `f(...list)` and `Array.prototype.indexOf.call(list, node)` ask a list once and not once an
//! item (GitHub #864), and give what ECMA-262's iteration gives: of every kind of list, of nodes script never saw, after the page
//! has changed what a list is iterated by, across realms and in an isolated world.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;

const page =
    \\globalThis.host = document.body.appendChild(document.createElement('section'));
    \\host.innerHTML = '<ul class="a b c" title=t lang=en>' + '<li>one<b>two</b><!--three--></li>'.repeat(50) + '</ul><form><input name=n><button name=n></button><input id=i></form>' +
    \\  '<select><option selected>1<option>2<option>3</select><table><tr><td>1<td>2<tr><td>3</table><style>p {} q {} s {}</style><iframe></iframe>';
    \\globalThis.ul = host.querySelector('ul');
    \\// What the standard's own steps give: an item at each index, one read at a time.
    \\globalThis.read = (list) => { const items = []; for (let i = 0; i < list.length; i++) items.push(list[i]); return items; };
    \\globalThis.same = (array, items) => array instanceof Array && Object.getPrototypeOf(array) === Array.prototype && array.length === items.length && items.every((item, i) => array[i] === item) && Object.keys(array).length === items.length;
    \\globalThis.args = (...items) => items;
    \\globalThis.ways = { spread: (list) => [...list], from: (list) => Array.from(list), call: (list) => args(...list) };
    \\// 'ok', or the way in which `list` is not `items`.
    \\globalThis.agree = (list, items = read(list)) => { for (const way in ways) if (!same(ways[way](list), items)) return way + ' gives ' + ways[way](list).length + ' for ' + items.length; return 'ok'; };
    \\'ok'
;

test "an Array of a list asks the list once, and a look-up in it too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk("globalThis.found = document.querySelectorAll('li'); globalThis.children = ul.childNodes; globalThis.elements = ul.children; read(found); read(children); read(elements); 'ok'");
    for ([_][]const u8{ "[...found]", "Array.from(found)", "args(...found)", "[...children]", "Array.from(elements)", "[...elements]" }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        var buffer: [128]u8 = undefined;
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(try std.fmt.bufPrint(&buffer, "{s}.length === 50 ? 'ok' : 'no'", .{source}));
        try testing.expect(try fixture.counter("direct_member_calls") - before <= 2);
    }
    for ([_][]const u8{ "found", "children", "elements" }) |list| {
        errdefer std.debug.print("indexOf in {s}\n", .{list});
        var buffer: [128]u8 = undefined;
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(try std.fmt.bufPrint(&buffer, "Array.prototype.indexOf.call({s}, ul.lastChild) === 49 ? 'ok' : 'no'", .{list}));
        // Three: `length`, the look-up and `lastChild`.
        try testing.expect(try fixture.counter("direct_member_calls") - before <= 3);
    }
}

test "an Array of a list, and a look-up in one, ask it for no item alone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // Script has seen every item.
    try fixture.expectOk(
        \\globalThis.found = document.querySelectorAll('li'); globalThis.children = ul.childNodes; globalThis.elements = ul.children; globalThis.tags = document.getElementsByTagName('li');
        \\for (const list of [found, children, elements, tags]) read(list);
        \\'ok'
    );
    var made: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&made);
    defer counting.restore();
    inline for (.{ "found", "children", "elements", "tags" }) |list| {
        inline for (.{
            "same([..." ++ list ++ "], [...ul.children])",
            "Array.from(" ++ list ++ ")[49] === ul.lastChild",
            "Array.prototype.indexOf.call(" ++ list ++ ", ul.lastChild) === 49",
            "Array.prototype.indexOf.call(" ++ list ++ ", ul.firstChild, 1) === -1",
            "Array.prototype.indexOf.call(" ++ list ++ ", ul.lastChild, -1) === 49",
            "Array.prototype.indexOf.call(" ++ list ++ ", ul) === -1",
        }) |ask| {
            errdefer std.debug.print("{s}: {d} items\n", .{ ask, made.list_items });
            try fixture.expectOk(ask ++ " ? 'ok' : 'no'");
            try testing.expectEqual(0, made.list_items);
        }
    }
}

test "an Array of nodes that script never saw asks for no item alone either" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    var made: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&made);
    defer counting.restore();
    inline for (.{ "host.querySelectorAll('i')", "host.firstChild.childNodes", "host.firstChild.children", "host.getElementsByTagName('i')" }) |list| {
        errdefer std.debug.print("{s}: {d} items\n", .{ list, made.list_items });
        try fixture.expectOk("host.innerHTML = '<p>' + '<i>a</i>'.repeat(200) + '</p>'; 'ok'");
        try fixture.expectOk("globalThis.array = [..." ++ list ++ "]; array.length === 200 ? 'ok' : 'no'");
        try testing.expectEqual(0, made.list_items);
        try fixture.expectOk("array.every((item, i) => item.localName === 'i' && item === host.firstChild.childNodes[i]) ? 'ok' : 'another'");
        made = .{};
    }
}

test "an Array of a list has the list's items, of every kind of list" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const form = host.querySelector('form'), select = host.querySelector('select'), table = host.querySelector('table');
        \\  const lists = {
        \\    static: document.querySelectorAll('li, b'), empty: document.querySelectorAll('none'), childNodes: ul.childNodes, noChildren: document.createElement('p').childNodes, children: ul.children,
        \\    byTag: document.getElementsByTagName('li'), byClass: document.getElementsByClassName('b'), byName: document.getElementsByName('n'), images: document.images, forms: document.forms, all: document.all,
        \\    elements: form.elements, form, options: select.options, chosen: select.selectedOptions, select, rows: table.rows, cells: table.rows[0].cells, bodies: table.tBodies,
        \\    attributes: ul.attributes, classes: ul.classList, sheets: document.styleSheets, rules: host.querySelector('style').sheet.cssRules, style: ul.style,
        \\  };
        \\  for (const name in lists) { const said = agree(lists[name]); if (said !== 'ok') return name + ': ' + said; }
        \\  for (const name in lists) {
        \\    const items = read(lists[name]);
        \\    for (const from of [undefined, 0, 1, -1, -2, 100]) for (const value of [...items, undefined, null, 'a', 1, host, {}])
        \\      if (Array.prototype.indexOf.call(lists[name], value, from) !== items.indexOf(value, from)) return name + ' has ' + value + ' from ' + from + ' at ' + Array.prototype.indexOf.call(lists[name], value, from);
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "an Array of a list has a wrapper for each node, and the one the list gives" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    for (0..3) |_| {
        try fixture.expectOk(
            \\(() => {
            \\  for (const way in ways) for (const make of [() => host.querySelectorAll('*'), () => host.firstChild.childNodes, () => host.firstChild.children, () => host.getElementsByTagName('i')]) {
            \\    host.innerHTML = '<ul>' + '<li>one<b>two</b><i>three</i></li>four'.repeat(400) + '</ul>';
            \\    // Some of them script has seen, so the places of the wrappers are read in runs of every length.
            \\    for (let i = 0; i < 300; i += 1 + i % 70) host.firstChild.childNodes[i].seen = i;
            \\    const list = make(), array = ways[way](list);
            \\    if (!same(array, read(list))) return way;
            \\  }
            \\  return 'ok';
            \\})()
        );
        try fixture.collect();
    }
}

test "what a page iterates a list by is what makes its Array" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // On the object: its own @@iterator and its own `length`, and then none.
    try fixture.expectOk(
        \\(() => {
        \\  for (const make of [() => document.querySelectorAll('li'), () => ul.children, () => document.getElementsByTagName('li')]) {
        \\    const list = make(), items = read(list);
        \\    if (agree(list) !== 'ok') return 'before: ' + agree(list);
        \\    Object.defineProperty(list, Symbol.iterator, { value: function* () { yield 1; yield 2; }, configurable: true });
        \\    if (agree(list, [1, 2]) !== 'ok') return 'its own @@iterator: ' + agree(list, [1, 2]);
        \\    delete list[Symbol.iterator];
        \\    if (agree(list, items) !== 'ok') return 'deleted: ' + agree(list, items);
        \\    Object.defineProperty(list, 'length', { value: 3, configurable: true });
        \\    if (agree(list, items.slice(0, 3)) !== 'ok') return 'its own length: ' + agree(list, items.slice(0, 3));
        \\    if (Array.prototype.indexOf.call(list, items[4]) !== -1 || Array.prototype.indexOf.call(list, items[2]) !== 2) return 'indexOf of its own length';
        \\    Object.defineProperty(list, 'length', { value: items.length + 2 });
        \\    if (agree(list, [...items, undefined, undefined]) !== 'ok') return 'a longer length: ' + agree(list, [...items, undefined, undefined]);
        \\    if (Array.prototype.indexOf.call(list, host) !== -1) return 'indexOf of a longer length';
        \\    delete list.length;
        \\    if (agree(list, items) !== 'ok') return 'its length deleted: ' + agree(list, items);
        \\    // A list of its own: two of the three above are the same object at every call.
        \\    const other = list instanceof NodeList ? document.querySelectorAll('li') : document.createElement('div').children, had = read(other), proto = Object.getPrototypeOf(other);
        \\    Object.setPrototypeOf(other, { length: 1, [Symbol.iterator]: Array.prototype[Symbol.iterator] });
        \\    if (agree(other, [had[0]]) !== 'ok') return 'another prototype: ' + agree(other, [had[0]]);
        \\    Object.setPrototypeOf(other, proto);
        \\    if (agree(other, had) !== 'ok') return 'its prototype again: ' + agree(other, had);
        \\  }
        \\  return 'ok';
        \\})()
    );
    // On the prototype, one at a time, and put back.
    try fixture.expectOk(
        \\(() => {
        \\  for (const [Interface, make] of [[NodeList, () => document.querySelectorAll('li')], [NodeList, () => ul.childNodes], [HTMLCollection, () => ul.children]]) {
        \\    const items = read(make()), proto = Interface.prototype;
        \\    for (const [key, changed, wanted] of [
        \\      [Symbol.iterator, { value: function* () { yield 1; }, writable: true, configurable: true }, [1]],
        \\      ['length', { get() { return 2; }, configurable: true }, items.slice(0, 2)],
        \\    ]) {
        \\      if (agree(make()) !== 'ok') return Interface.name + ' before: ' + agree(make());
        \\      const own = Object.getOwnPropertyDescriptor(proto, key);
        \\      Object.defineProperty(proto, key, changed);
        \\      const said = agree(make(), wanted);
        \\      Object.defineProperty(proto, key, own);
        \\      if (said !== 'ok') return Interface.name + ' with another ' + String(key) + ': ' + said;
        \\      if (agree(make(), items) !== 'ok') return Interface.name + ' after ' + String(key) + ': ' + agree(make(), items);
        \\    }
        \\  }
        \\  return 'ok';
        \\})()
    );
    // A form's own names hide its `length`.
    try fixture.expectOk(
        \\(() => {
        \\  const form = document.createElement('form');
        \\  form.innerHTML = '<input name=a><input name=b>';
        \\  if (agree(form) !== 'ok' || [...form].length !== 2) return 'a form: ' + agree(form);
        \\  form.firstChild.name = 'length';
        \\  return [...form].length === 0 && Array.from(form).length === 0 ? 'ok' : 'a control named length: ' + [...form].length;
        \\})()
    );
    // The step of every array iterator, last: V8 takes no short way in this realm any more.
    try fixture.expectOk(
        \\(() => {
        \\  const list = ul.children, steps = Object.getPrototypeOf([][Symbol.iterator]()), next = steps.next;
        \\  let calls = 0;
        \\  steps.next = function () { calls++; return next.call(this); };
        \\  const array = [...list];
        \\  steps.next = next;
        \\  return calls === 51 && same(array, read(list)) ? 'ok' : 'calls ' + calls;
        \\})()
    );
}

test "a list that changes while it is gone over gives what is there at each step" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  // Each step reads the list at its own index and takes that item out: every second one is gone over.
        \\  for (const goOver of [
        \\    (list, seen) => { for (const item of list) { seen.push(item); item.remove(); } },
        \\    (list, seen) => { Array.from(list, (item) => { seen.push(item); item.remove(); }); },
        \\    (list, seen) => { list.forEach.call(list, (item) => { seen.push(item); item.remove(); }); },
        \\  ]) {
        \\    ul.innerHTML = '<li></li>'.repeat(50);
        \\    const live = ul.childNodes, items = read(live), seen = [];
        \\    goOver(live, seen);
        \\    if (!same(seen, items.filter((item, i) => i % 2 === 0))) return goOver + ' saw ' + seen.length;
        \\    if (live.length !== 25 || agree(live, items.filter((item, i) => i % 2 !== 0)) !== 'ok') return 'after: ' + agree(live);
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "an Array of another realm's list is of the realm that asks" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const frame = host.querySelector('iframe').contentWindow, there = frame.document;
        \\  there.body.innerHTML = '<p>1</p><p>2</p>';
        \\  for (const list of [there.querySelectorAll('p'), there.body.children]) {
        \\    if (agree(list) !== 'ok') return 'here: ' + agree(list);
        \\    const array = frame.Array.from(list);
        \\    if (!(array instanceof frame.Array) || array instanceof Array || array.length !== 2 || array[1] !== list[1]) return 'their Array.from';
        \\    const ours = frame.Array.from(ul.children);
        \\    if (!(ours instanceof frame.Array) || ours[1] !== ul.children[1]) return 'their Array.from of ours';
        \\    if (Array.prototype.indexOf.call(list, there.body.lastChild) !== 1 || frame.Array.prototype.indexOf.call(ul.children, ul.lastChild) !== 49) return 'indexOf';
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "an isolated world's Array of a list has that world's wrappers" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk("for (const li of ul.children) li.page = 1; 'ok'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__sel667_lists__", false);
    try Fixture.expectOkIn(world,
        \\(() => {
        \\  const ul = document.querySelector('ul'), read = (list) => { const items = []; for (let i = 0; i < list.length; i++) items.push(list[i]); return items; };
        \\  for (const make of [() => document.querySelectorAll('li'), () => ul.childNodes, () => ul.children, () => ul.attributes]) for (let round = 0; round < 2; round++) {
        \\    // The first time no node has a wrapper of this world's.
        \\    const list = make(), array = [...list], items = read(list);
        \\    if (!(array instanceof Array) || array.length !== items.length || !items.every((item, i) => item === array[i])) return 'round ' + round;
        \\    if (array.some((item) => item.page)) return "the page's wrapper";
        \\    if (Array.prototype.indexOf.call(list, items.at(-1)) !== items.length - 1) return 'indexOf';
        \\  }
        \\  return 'ok';
        \\})()
    );
}
