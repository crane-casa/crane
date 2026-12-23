//! Lane bind621 (GitHub #621): the named properties of a legacy platform object - `el.dataset.id`, `el.attributes.title` -
//! are answered from the object (engines/v8 named_members.zig).
//!
//! As bind621_object_members_test.zig: the first tests count that the path engaged, and that it did not where it must not
//! (`direct_member_calls` and `direct_named_misses`, a Debug build's counters); the rest pin the answers in every build.
//! What is new here is what makes a named property VISIBLE (WebIDL 3.9.7): an own property of the object and a property of
//! its prototype chain hide it, or do not, and V8 has asked for some of them before it asks the interceptor and for some
//! it has not.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\el.setAttribute('data-id', 'seven');
    \\el.setAttribute('data-long-name', 'long');
    \\el.setAttribute('title', 'a title');
    \\globalThis.data = el.dataset;
    \\globalThis.attrs = el.attributes;
    \\globalThis.titleAttr = attrs.getNamedItem('title');
    \\globalThis.idAttr = attrs.getNamedItem('data-id');
    \\globalThis.dataHeir = Object.create(data);
    \\globalThis.attrsHeir = Object.create(attrs);
    \\globalThis.key = 'id';
    \\// A text is kept the second time it is given back.
    \\data.id + data.id + data.longName + data.longName;
    \\'ok'
;

/// One read each, and each is one count.
const named_reads = [_][]const u8{
    "if (data.id === 'seven') k++;",
    "if (data.longName === 'long') k++;",
    "if (data[key] === 'seven') k++;",
    "if (Reflect.get(data, 'id') === 'seven') k++;",
    "if (dataHeir.id === 'seven') k++;",
    "if (attrs.title === titleAttr) k++;",
    "if (attrs['data-id'] === idAttr) k++;",
    "if (Reflect.get(attrs, 'title', el) === titleAttr) k++;",
    "if (attrsHeir.title === titleAttr) k++;",
    // The operation is the same read.
    "if (attrs.getNamedItem('title') === titleAttr) k++;",
    "if (attrs.getNamedItem('none') === null) k++;",
};

test "a named property of a dataset or an attribute map is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (named_reads) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        errdefer std.debug.print("read: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
}

/// A name the object has not: it says so at once, and V8 goes on as for any property that is not there.
const named_misses = [_][]const u8{
    "if (data.none === undefined) k++;",
    "if (dataHeir.none === undefined) k++;",
    // [LegacyOverrideBuiltIns]: V8 asks for the members of Object.prototype too.
    "if (data.hasOwnProperty === Object.prototype.hasOwnProperty) k++;",
    "if (attrs.none === undefined) k++;",
    "if (attrsHeir.none === undefined) k++;",
};

test "a name a dataset or an attribute map has not is answered from the object too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (named_misses) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const missed = try fixture.counter("direct_named_misses");
        errdefer std.debug.print("read: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_named_misses") - missed);
        try testing.expectEqual(direct, try fixture.counter("direct_member_calls"));
    }
}

/// What the object leaves to the generic steps: a name that is lowercased for some elements and not for others, an Attr
/// not made yet, a name past the table's.
const generic_reads = [_][]const u8{
    "if (attrs.Title === undefined) k++;",
    "if (attrs.getNamedItem('Title') === titleAttr) k++;",
    "if (attrs[Symbol.iterator] === Array.prototype.values) k++;",
    "if (data[Symbol.iterator] === undefined) k++;",
    // An own property of script's, and one of the prototype's, are V8's to find: an attribute map's named properties hide none.
    "if (attrs.own === 5) k++;",
    "if (attrs.length === 5 && attrs.item === NamedNodeMap.prototype.item) k++;",
};

test "a read a named getter's object does not know never counts as answered by it" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk("attrs.own = 5; 'ok'");
    inline for (generic_reads, 0..) |body, i| {
        const direct = try fixture.counter("direct_member_calls");
        const missed = try fixture.counter("direct_named_misses");
        errdefer std.debug.print("read: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        // The last one's `length` is a direct member of its own.
        const own: i64 = if (i == generic_reads.len - 1) 100 else 0;
        try testing.expectEqual(own, try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(missed, try fixture.counter("direct_named_misses"));
    }
}

/// The dataset a script would write: HTML 3.2.6.6 "getting the DOMStringMap's name-value pairs", over the attributes.
const model =
    \\globalThis.pairsOf = (e) => {
    \\  const pairs = new Map();
    \\  for (let i = 0; i < e.attributes.length; i++) {
    \\    const { name, value } = e.attributes[i];
    \\    if (!name.startsWith('data-') || /[A-Z]/.test(name)) continue;
    \\    const camel = name.slice(5).replace(/-([a-z])/g, (_, c) => c.toUpperCase());
    \\    if (!pairs.has(camel)) pairs.set(camel, value);
    \\  }
    \\  return pairs;
    \\};
    \\globalThis.names = ['id', 'longName', 'LongName', 'long-name', 'long-Name', 'a', 'A', 'aB', 'ab', 'a-', '-a', '-', '--a', 'a1', '1a', 'x'.repeat(40), 'x'.repeat(40) + 'Y', 'x'.repeat(300), 'é', 'É', '名', '', 'toString', 'constructor', '__proto__', 'length'];
    \\globalThis.dataCheck = (e, when) => {
    \\  const pairs = pairsOf(e), map = e.dataset;
    \\  for (const name of names) {
    \\    const wanted = pairs.has(name) ? pairs.get(name) : Reflect.get(DOMStringMap.prototype, name, map);
    \\    if (map[name] !== wanted) return when + ': dataset[' + name + '] is ' + String(map[name]) + ', not ' + String(wanted);
    \\    if ((name in map) !== (pairs.has(name) || name in Object.prototype)) return when + ': ' + name + ' in dataset';
    \\    if (Object.prototype.hasOwnProperty.call(map, name) !== pairs.has(name)) return when + ': own ' + name;
    \\  }
    \\  const keys = Object.keys(map).sort().join(), listed = [...pairs.keys()].sort().join();
    \\  return keys === listed ? 'ok' : when + ': keys ' + keys + ', not ' + listed;
    \\};
    \\'ok'
;

test "a dataset is the element's data attributes after every change of them, in any order" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(model);
    try fixture.expectOk(
        \\(() => {
        \\  let seed = 7;
        \\  const random = (n) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % n;
        \\  const e = document.createElement('div'), other = document.createElementNS('http://www.w3.org/2000/svg', 'g');
        \\  const raw = ['data-id', 'data-long-name', 'data-a', 'data-a-', 'data--a', 'data-', 'data---a', 'data-a1', 'data-1a', 'data-' + 'x'.repeat(40), 'data-' + 'x'.repeat(40) + '-y', 'data-' + 'x'.repeat(300), 'data-é', 'data-名', 'data-to-string', 'data-constructor', 'data-length', 'title', 'dat', 'xdata-id'];
        \\  for (let step = 0; step < 1500; step++) {
        \\    const node = random(4) ? e : other, name = raw[random(raw.length)];
        \\    switch (random(7)) {
        \\      case 0: case 1: node.setAttribute(name, 'v' + step); break;
        \\      case 2: node.removeAttribute(name); break;
        \\      case 3: try { node.dataset[names[random(names.length)]] = 's' + step; } catch (error) { if (!(error instanceof DOMException)) return String(error); } break;
        \\      case 4: delete node.dataset[names[random(names.length)]]; break;
        \\      case 5: node.setAttributeNS(null, random(2) ? 'data-Upper' : 'data-lower', 'n' + step); break;
        \\      case 6: if (node.attributes.length > 12) while (node.attributes.length) node.removeAttributeNode(node.attributes[0]); break;
        \\    }
        \\    const told = dataCheck(node, 'step ' + step);
        \\    if (told !== 'ok') return told;
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "an attribute map's names are its attributes', as each element's document and namespace have them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const svg = 'http://www.w3.org/2000/svg', html = 'http://www.w3.org/1999/xhtml';
        \\  const xml = document.implementation.createDocument(html, 'html');
        \\  const all = [document.createElement('div'), document.createElementNS(svg, 'g'), xml.createElementNS(html, 'div'), xml.createElementNS(svg, 'g')];
        \\  const asked = ['title', 'Title', 'viewBox', 'viewbox', 'data-id', 'xlink:href', 'href', 'x:title', 'length', 'item', 'toString', 'none', 'y'.repeat(50)];
        \\  for (const [i, e] of all.entries()) {
        \\    e.setAttributeNS(null, 'viewBox', '1');
        \\    e.setAttribute('title', '2');
        \\    e.setAttribute('data-id', '3');
        \\    e.setAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href', '4');
        \\    e.setAttributeNS('urn:x', 'x:title', '5');
        \\    e.setAttribute('length', '6');
        \\    e.setAttribute('y'.repeat(50), '7');
        \\    for (let round = 0; round < 3; round++) for (const name of asked) {
        \\      // WebIDL 3.9.7: the prototype chain hides a name; an HTML element of an HTML document has none with an upper case letter.
        \\      const at = [...e.attributes].findIndex((a) => a.name === name);
        \\      const supported = at >= 0 && !(i === 0 && /[A-Z]/.test(name));
        \\      const wanted = name in NamedNodeMap.prototype ? (name === 'length' ? e.attributes.length : NamedNodeMap.prototype[name]) : supported ? e.attributes[at] : undefined;
        \\      if (e.attributes[name] !== wanted) return i + ' ' + name + ': ' + e.attributes[name];
        \\      if (Object.prototype.hasOwnProperty.call(e.attributes, name) !== (supported && !(name in NamedNodeMap.prototype))) return i + ' own ' + name;
        \\    }
        \\    e.removeAttribute('title');
        \\    if (e.attributes.title !== undefined || e.attributes['x:title'].value !== '5') return i + ' after a removal';
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "script's own properties and the prototype chain hide a named property where the IDL says so, and not where it does not" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\const bad = [];
        \\const e = document.createElement('div');
        \\const data = e.dataset, attrs = e.attributes;
        \\// An attribute map: an own property and one of the chain hide the attribute, before and after it is there.
        \\attrs.first = 'own';
        \\e.setAttribute('first', 'attribute');
        \\if (attrs.first !== 'own') bad.push('an own property first');
        \\e.setAttribute('chain', 'attribute');
        \\if (attrs.chain.value !== 'attribute') bad.push('no property of the chain yet');
        \\Object.prototype.chain = 'chain';
        \\if (attrs.chain !== 'chain') bad.push('a property of the chain');
        \\// A dataset has [LegacyOverrideBuiltIns]: its names come first.
        \\e.setAttribute('data-chain', 'data');
        \\if (data.chain !== 'data') bad.push('a dataset name over the chain');
        \\e.removeAttribute('data-chain');
        \\if (data.chain !== 'chain') bad.push('the chain once the name is gone');
        \\delete Object.prototype.chain;
        \\if (data.chain !== undefined || attrs.chain.value !== 'attribute') bad.push('the chain without it');
        \\// Every write of a dataset is the element's attribute, so none makes an own property.
        \\data.chain = 1;
        \\Object.defineProperty(data, 'defined', { value: 2, configurable: true, enumerable: true, writable: true });
        \\if (e.getAttribute('data-chain') !== '1' || data.chain !== '1' || e.getAttribute('data-defined') !== '2' || data.defined !== '2') bad.push('a write');
        \\const thrown = (steps) => { try { steps(); return 'none'; } catch (error) { return error.name; } };
        \\if (thrown(() => Object.defineProperty(data, 'x', { get() {} })) !== 'TypeError' || data.x !== undefined) bad.push('an accessor');
        \\// An heir's own property hides both.
        \\const heir = Object.create(data), attrsHeir = Object.create(attrs);
        \\if (heir.chain !== '1' || attrsHeir.chain !== attrs.chain) bad.push('an heir');
        \\Object.defineProperty(heir, 'chain', { value: 'heir' }); Object.defineProperty(attrsHeir, 'chain', { value: 'heir' });
        \\if (heir.chain !== 'heir' || attrsHeir.chain !== 'heir') bad.push("an heir's own");
        \\// Another prototype.
        \\Object.setPrototypeOf(attrs, { title: 'proto' });
        \\e.title = 'attribute';
        \\if (attrs.title !== 'proto') bad.push('a new prototype');
        \\Object.setPrototypeOf(attrs, null);
        \\if (attrs.title.value !== 'attribute' || attrs.item !== undefined) bad.push('no prototype');
        \\bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

test "a name is the text it was before and after every collection, and one made again at an old name's address is itself" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.e = document.createElement('div');
        \\for (let i = 0; i < 40; i++) { e.setAttribute('data-n' + i, 'v' + i); e.setAttribute('q' + i, 'a' + i); }
        \\// Property names no script source has: V8 makes a String for each, and lets it go.
        \\globalThis.readAll = (from) => {
        \\  for (let i = 0; i < 40; i++) {
        \\    const at = (i * 7 + from) % 40;
        \\    if (e.dataset['n' + at] !== 'v' + at) return 'dataset n' + at + ' is ' + e.dataset['n' + at];
        \\    if (e.attributes['q' + at].value !== 'a' + at) return 'attributes q' + at;
        \\    if (e.dataset['m' + at + from] !== undefined || e.attributes['m' + at + from] !== undefined) return 'a name nobody has, ' + at;
        \\  }
        \\  return 'ok';
        \\};
        \\'ok'
    );
    var source: [64]u8 = undefined;
    for (0..30) |round| {
        try fixture.expectOk(try std.fmt.bufPrint(&source, "readAll({d})", .{round}));
        if (round % 3 != 2) try fixture.collect();
    }
}

test "an isolated world reads the same texts, and its own wrappers of the attributes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk("titleAttr.mark = 'page'; 'ok'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_named__", false);
    try Fixture.expectOkIn(world,
        \\{
        \\const e = document.getElementById('a');
        \\const bad = [];
        \\for (let i = 0; i < 50; i++) {
        \\  if (e.dataset.id !== 'seven' || e.dataset.none !== undefined) bad.push('a text');
        \\  if (e.attributes.title.mark !== undefined || e.attributes.title !== e.getAttributeNode('title')) bad.push('an attribute');
        \\  if (e.attributes.none !== undefined) bad.push('no attribute');
        \\}
        \\bad.length === 0 ? 'ok' : [...new Set(bad)].join();
        \\}
    );
    try fixture.expectOk("attrs.title.mark === 'page' && data.id === 'seven' ? 'ok' : 'wrong'");
}
