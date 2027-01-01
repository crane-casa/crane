//! Lane bind621 (GitHub #621): `form.elements.email`, `list.children.header`, `select.options.none` - a collection keeps where
//! it found the names script asked it for (dom.name_answers), with the name.
//!
//! As bind621_named_members_test.zig: the first tests count that the path engaged and that it did not where it must not; the rest
//! pin the answers in every build. What is new here is that an answer is KEPT, so what can make it wrong is what is tested: a
//! change of an id, a name or the list, wherever it came from, between any two reads; a name whose String the collector moved or
//! freed; another collection asked the same name in between; a list long enough to have a table of its names.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\document.body.insertAdjacentHTML('beforeend', `<form id=f name=ff><input name=user><input name=email id=mail><input type=radio name=r><input type=radio name=r><img name=pic></form>
    \\<fieldset id=fs><input name=inner></fieldset><select id=s><option id=first name=one>1<option name=two>2</select>
    \\<ul id=u><li id=x><li id=y></ul><table id=t><tr id=row><td id=cell></table>`);
    \\const at = (id) => document.getElementById(id);
    \\globalThis.controls = at('f').elements;
    \\globalThis.inner = at('fs').elements;
    \\globalThis.options = at('s').options;
    \\globalThis.kids = at('u').children;
    \\globalThis.items = at('u').getElementsByTagName('li');
    \\globalThis.rows = at('t').rows;
    \\globalThis.forms = document.forms;
    \\globalThis.kidsHeir = Object.create(kids);
    \\globalThis.X = at('x'); globalThis.F = at('f'); globalThis.email = at('mail'); globalThis.user = F[0];
    \\globalThis.first = at('first'); globalThis.two = options[1]; globalThis.row = at('row'); globalThis.key = 'x';
    \\// Each list filled, each wrapper made.
    \\[controls, inner, options, kids, items, rows, forms].map((list) => [...list]).flat().length > 10 ? 'ok' : 'few'
;

/// One read each, and each is one count.
const kept_reads = [_][]const u8{
    "if (kids.x === X) k++;",
    "if (kids[key] === X) k++;",
    "if (kidsHeir.x === X) k++;",
    "if (kids.namedItem('x') === X) k++;",
    "if (kids.namedItem('none') === null) k++;",
    "if (items.x === X) k++;",
    "if (rows.row === row) k++;",
    "if (forms.ff === F) k++;",
    "if (forms.f === F) k++;",
    "if (controls.email === email) k++;",
    "if (controls.mail === email) k++;",
    "if (controls.namedItem('email') === email) k++;",
    "if (controls.namedItem('none') === null) k++;",
    "if (inner.inner === inner[key = 0]) k++;",
    "if (options.first === first) k++;",
    "if (options.two === two) k++;",
    // An heir's index is its ancestor's (the direct member of `item`).
    "if (options[1] === two) k++;",
    "if (controls[0] === user) k++;",
};

test "a name a collection was asked for before is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (kept_reads) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        errdefer std.debug.print("read: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        // The fieldset's line has an indexed read of its own.
        const reads: i64 = if (std.mem.indexOf(u8, body, "key = 0") != null) 200 else 100;
        try testing.expectEqual(reads, try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
        try fixture.expectOk("key = 'x'; 'ok'");
    }
}

const kept_misses = [_][]const u8{
    "if (kids.none === undefined) k++;",
    "if (kidsHeir.none === undefined) k++;",
    "if (items.none === undefined) k++;",
    "if (controls.none === undefined) k++;",
    // An image is no control of the form.
    "if (controls.pic === undefined) k++;",
    "if (options.none === undefined) k++;",
};

test "a name a collection has not is answered by it too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (kept_misses) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const missed = try fixture.counter("direct_named_misses");
        errdefer std.debug.print("read: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_named_misses") - missed);
        try testing.expectEqual(direct, try fixture.counter("direct_member_calls"));
    }
}

/// Two controls of one name are a RadioNodeList, which the generic callback makes; an own property and one of the prototype
/// chain are V8's to find.
const generic_reads = [_][]const u8{
    "if (controls.r instanceof RadioNodeList) k++;",
    "if (controls.namedItem('r') instanceof RadioNodeList) k++;",
    "if (kids.own === 5) k++;",
    "if (kids.item === HTMLCollection.prototype.item) k++;",
    "if (kids[Symbol.iterator] === Array.prototype.values) k++;",
};

test "a name two controls have, and a property that is not the collection's, is not answered by it" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk("kids.own = 5; 'ok'");
    inline for (generic_reads) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const missed = try fixture.counter("direct_named_misses");
        errdefer std.debug.print("read: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(missed, try fixture.counter("direct_named_misses"));
    }
}

/// What each collection answers for each name, by the specification's words over the elements it has now (DOM 4.2.10.2; HTML
/// 2.6.4.2 for a form's controls).
const model =
    \\globalThis.html = 'http://www.w3.org/1999/xhtml';
    \\globalThis.names = ['a', 'b', 'c', 'd', 'A', 'none', 'n'.repeat(40), 'n'.repeat(300), 'é', '名', 'x:name', ''];
    \\globalThis.same = (value, want) => Array.isArray(want) ? value instanceof RadioNodeList && value.length === want.length && want.every((e, i) => value[i] === e) : value === want;
    \\globalThis.namesCheck = (lists, asked, when) => {
    \\  // An element's id and name are read once, whatever lists it is in: nothing changes while the lists are asked.
    \\  const read = new Map(), of = (e) => { let own = read.get(e); if (!own) read.set(e, own = [e.id, e.namespaceURI === html ? e.getAttributeNS(null, 'name') : null]); return own; };
    \\  for (const [what, list, controls] of lists) { const all = [...list]; for (const name of asked) {
    \\    const found = name === '' ? [] : all.filter((e) => of(e).includes(name)), want = controls && found.length > 1 ? found : found[0];
    \\    if (!same(list[name], want)) return when + ': ' + what + '[' + name.slice(0, 20) + '] is ' + String(list[name]) + ', not ' + String(want);
    \\    if (!same(list.namedItem(name) ?? undefined, want)) return when + ': ' + what + '.namedItem(' + name.slice(0, 20) + ')';
    \\    if ((name in list) !== (want !== undefined)) return when + ': ' + name.slice(0, 20) + ' in ' + what;
    \\  } }
    \\  return 'ok';
    \\};
    \\'ok'
;

test "every kind of collection answers for its elements' names after every change of the page, in any order" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(model);
    // Another walk in each run, and a day has some hundreds. (It was one of 2,500 steps, the same in every run.)
    const seed = testing.random_seed % 1_000_000 + 1;
    errdefer std.debug.print("seed {d}\n", .{seed});
    var buffer: [64]u8 = undefined;
    try fixture.expectOk(try std.fmt.bufPrint(&buffer, "globalThis.first_seed = {d}; 'ok'", .{seed}));
    try fixture.expectOk(
        \\(() => {
        \\  let seed = first_seed;
        \\  const random = (n) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % n;
        \\  const make = (tag) => random(9) ? document.createElement(tag) : document.createElementNS('http://www.w3.org/2000/svg', tag);
        \\  const form = document.body.appendChild(document.createElement('form'));
        \\  const box = form.appendChild(document.createElement('div')), other = form.appendChild(document.createElement('div'));
        \\  const select = form.appendChild(document.createElement('select')), set = form.appendChild(document.createElement('fieldset'));
        \\  const elsewhere = document.implementation.createHTMLDocument('');
        \\  const lists = [['children', box.children], ['children of another', other.children], ['tags', form.getElementsByTagName('*')], ['classes', document.getElementsByClassName('k')], ['controls', form.elements, true], ['fieldset', set.elements], ['options', select.options], ['inputs', box.getElementsByTagNameNS(html, 'input')]];
        \\  const parents = [box, other, set, select];
        \\  const anyNode = () => { const all = form.querySelectorAll('*'); return all[random(all.length)]; };
        \\  for (let step = 0; step < 700; step++) {
        \\    const node = anyNode(), name = names[random(names.length)], movable = node.parentNode !== form;
        \\    switch (random(14)) {
        \\      case 0: node.id = name; break;
        \\      case 1: node.setAttribute('name', name); break;
        \\      case 2: node.removeAttribute(random(2) ? 'id' : 'name'); break;
        \\      case 3: { const other = random(2); node.setAttributeNS(other ? 'urn:x' : null, other && random(2) ? 'x:name' : 'name', name); break; }
        \\      case 4: { const attribute = document.createAttribute('name'); attribute.value = name; node.setAttributeNode(attribute); break; }
        \\      case 5: if (node.attributes.length) node.attributes[0].value = name; break;
        \\      case 6: case 7: { const e = make(['i', 'input', 'button'][random(3)]); if (random(2)) e.id = name; else e.setAttribute('name', name); if (!random(3)) e.setAttribute('class', 'k'); parents[random(3)].append(e); break; }
        \\      case 8: select.append(Object.assign(document.createElement('option'), { id: name })); break;
        \\      case 9: if (movable) node.remove(); break;
        \\      case 10: if (movable) parents[random(3)].prepend(node); break;
        \\      case 11: { const parent = parents[random(3)]; if (parent.firstElementChild) parent.append(parent.firstElementChild); break; }
        \\      case 12: if (movable) { elsewhere.body.append(node); node.id = name; if (random(2)) box.append(node); } break;
        \\      case 13: if (box.children.length > 25) box.innerHTML = '<b id=a></b><input name=b><input name=b>'; else node.className = 'k'; break;
        \\    }
        \\    const told = namesCheck(lists, [names[random(names.length)], name, names[random(names.length)], name], 'step ' + step);
        \\    if (told !== 'ok') return told;
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "a list with a table of its names answers as one without, through every change" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(model);
    try fixture.expectOk(
        \\(() => {
        \\  const form = document.body.appendChild(document.createElement('form'));
        \\  for (let i = 0; i < 60; i++) { const e = form.appendChild(document.createElement('input')); e.name = 'c' + i; if (i % 7 === 0) e.id = 'id' + i; }
        \\  // A name twice: as an id and a name of one control, and as the names of two.
        \\  form[3].id = 'c3'; form[41].name = 'c40';
        \\  const lists = [['controls', form.elements, true], ['children', form.children], ['tags', form.getElementsByTagName('input')]];
        \\  const asked = []; for (let i = 0; i < 62; i++) asked.push('c' + i); for (let i = 0; i < 60; i += 7) asked.push('id' + i); asked.push('', 'none');
        \\  const changes = [() => {}, () => { form[5].name = 'c61'; }, () => { form[9].remove(); }, () => { form.prepend(form[30]); }, () => { form[2].id = 'none'; }, () => { form[2].removeAttribute('id'); },
        \\    () => { document.body.append('text'); }, () => { form.append(Object.assign(document.createElement('input'), { name: 'c60' })); }, () => { for (let i = 0; i < 50; i++) form[0].remove(); }];
        \\  for (const [round, change] of changes.entries()) {
        \\    change();
        \\    const told = namesCheck(lists, asked, 'round ' + round);
        \\    if (told !== 'ok') return told;
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "an answer is its collection's alone, whoever was asked the same name since" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const boxes = []; for (let i = 0; i < 40; i++) { const e = document.createElement('div'); for (let j = 0; j <= i % 5; j++) e.append(document.createElement('i')); if (i % 3) e.lastChild.id = 'same'; boxes.push(e); }
        \\  const lists = boxes.map((e) => e.children);
        \\  for (let round = 0; round < 6; round++) for (let i = 0; i < 40; i++) {
        \\    const at = (i * 11 + round) % 40, want = at % 3 ? boxes[at].lastChild : undefined;
        \\    if (lists[at].same !== want || lists[at].same !== want) return 'round ' + round + ', list ' + at;
        \\    if (round === 3 && at === 8) boxes[8].firstChild.id = 'same';
        \\    if (round === 3 && at === 8 && lists[8].same !== boxes[8].firstChild) return 'the first of two';
        \\    if (round === 3 && at === 8) { boxes[8].firstChild.removeAttribute('id'); if (lists[8].same !== want) return 'the other again'; }
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "an own property of script's hides the name of an element that comes later, and gives it back when it goes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\const bad = [], e = document.createElement('div'), kids = e.children;
        \\kids.late = 'own';
        \\const child = e.appendChild(document.createElement('i')); child.id = 'late';
        \\for (let i = 0; i < 3; i++) if (kids.late !== 'own') bad.push('own');
        \\delete kids.late;
        \\for (let i = 0; i < 3; i++) if (kids.late !== child) bad.push('the element');
        \\// WebIDL 3.9.3: a name the collection supports takes no value of script's, and in sloppy code says nothing.
        \\kids.late = 1;
        \\if (kids.late !== child) bad.push('a write over a name');
        \\Object.prototype.shared = 'chain'; child.id = 'shared';
        \\if (kids.shared !== 'chain') bad.push('the chain');
        \\delete Object.prototype.shared;
        \\if (kids.shared !== child || kids.late !== undefined) bad.push('without it');
        \\bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

test "a name is where it was before and after every collection, a young one's and a full one's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.e = document.createElement('div');
        \\for (let i = 0; i < 40; i++) e.appendChild(document.createElement('i')).id = 'n' + i;
        \\// Property names no script source has: V8 makes a String for each, and lets it go.
        \\globalThis.readAll = (from) => {
        \\  for (let i = 0; i < 40; i++) {
        \\    const at = (i * 7 + from) % 40;
        \\    if (e.children['n' + at] !== e.childNodes[at]) return 'n' + at + ' is ' + e.children['n' + at];
        \\    if (e.children['m' + at + from] !== undefined) return 'a name nobody has, ' + at;
        \\  }
        \\  return 'ok';
        \\};
        \\// Enough short-lived objects for a few young collections.
        \\globalThis.young = () => { let kept = null; for (let i = 0; i < 60000; i++) kept = { i, kept: i % 100 ? null : kept }; return kept !== null ? 'ok' : 'no'; };
        \\'ok'
    );
    var source: [64]u8 = undefined;
    for (0..24) |round| {
        try fixture.expectOk(try std.fmt.bufPrint(&source, "readAll({d})", .{round}));
        if (round % 2 == 0) try fixture.expectOk("young()") else try fixture.collect();
    }
}

test "a node's collection that was collected leaves the next one nothing" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.e = document.createElement('div'); e.append(document.createElement('i'), document.createElement('b')); 'ok'");
    for (0..8) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try fixture.expectOk("e.firstChild.id = 'a'; e.lastChild.id = 'b'; e.children.a === e.firstChild && e.children.b === e.lastChild && e.children.c === undefined ? 'ok' : 'wrong'");
        try fixture.collect();
        try fixture.expectOk("e.firstChild.id = 'b'; e.lastChild.id = 'c'; e.children.a === undefined && e.children.b === e.firstChild && e.children.c === e.lastChild ? 'ok' : 'wrong after'");
        try fixture.collect();
    }
}

test "an isolated world finds the same elements by its own wrappers" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk("X.mark = 'page'; kids.x === X ? 'ok' : 'wrong'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_names__", false);
    try Fixture.expectOkIn(world,
        \\{
        \\const kids = document.getElementById('u').children, bad = [];
        \\for (let i = 0; i < 50; i++) {
        \\  if (kids.x !== document.getElementById('x') || kids.x.mark !== undefined) bad.push('an element');
        \\  if (kids.none !== undefined) bad.push('nobody');
        \\}
        \\bad.length === 0 ? 'ok' : [...new Set(bad)].join();
        \\}
    );
    try fixture.expectOk("kids.x.mark === 'page' ? 'ok' : 'wrong'");
}
