//! `compareDocumentPosition()` is a direct member (codegen direct_members.zig): what a library asks for each pair of nodes that it puts in
//! the order of the page (jQuery's uniqueSort, an editor's selection). One climb from each node says how deep it is and which tree it is
//! in, and a second one where the two part.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;

const page =
    \\globalThis.host = doc.body.appendChild(doc.createElement('section'));
    \\host.innerHTML = 'text<p class=a><b class=x>1</b></p><!-- c --><p class=a><b class=x>2</b><i>3</i></p><svg><g/></svg><template><b>5</b><i></i></template>';
    \\globalThis.shadow = host.firstElementChild.attachShadow({ mode: 'open' });
    \\shadow.innerHTML = '<b>s</b><b><slot></slot></b>';
    \\globalThis.fragment = doc.createDocumentFragment();
    \\fragment.append(host.cloneNode(true), 'text');
    \\globalThis.xml = new DOMParser().parseFromString('<?pi one?><!DOCTYPE r><r a="1" b="2"><![CDATA[cd]]>text<x c="3"/><?pi two?><y><z/></y></r>', 'application/xml');
    \\'ok'
;

/// `body`, a hundred times in a function of its own.
fn loopOf(comptime body: []const u8) []const u8 {
    return "(() => {\nlet k = 0;\nfor (let i = 0; i < 100; i++) { " ++ body ++ " }\nreturn k >= 0 ? 'ok' : 'k=' + k;\n})()";
}

test "the position of two nodes is answered from the call, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // A node's first wrapper may be the generic callback's to make.
    try fixture.expectOk("globalThis.wrapped = [host.firstChild, host.lastChild]; 'ok'");
    // Each body, and how many direct members it reads or calls.
    inline for (.{
        .{ "k += host.compareDocumentPosition(host);", 1 },
        .{ "k += host.compareDocumentPosition(host.lastChild);", 2 },
        .{ "k += host.lastChild.compareDocumentPosition(doc);", 2 },
        .{ "k += host.firstChild.compareDocumentPosition(host.lastChild);", 3 },
        .{ "k += shadow.compareDocumentPosition(host);", 1 },
    }) |case| {
        errdefer std.debug.print("asked: {s}\n", .{case[0]});
        const made = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(case[0]));
        try testing.expectEqual(@as(i64, 100 * case[1]), try fixture.counter("direct_member_calls") - made);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
}

test "the position of every two nodes of every kind of tree is what the standard's steps give" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // DOM 4.4 compareDocumentPosition, step by step, over lists that are read of childNodes and `attributes` alone.
    try fixture.expectOk(
        \\(() => {
        \\  const order = new Map(), trees = [];
        \\  const roots = { doc, shadow, fragment, xml, detached: doc.createElement('i'), template: host.querySelector('template').content };
        \\  for (const [name, root] of Object.entries(roots)) {
        \\    const nodes = [];
        \\    const add = (node, above) => {
        \\      const at = { name: name + ' ' + node.nodeName + ' ' + nodes.length, root, above, element: null };
        \\      order.set(node, at); nodes.push(node); at.place = nodes.length;
        \\      for (const attribute of node.attributes ?? []) { order.set(attribute, { name: at.name + ' ' + attribute.name, root, above, place: at.place, element: node }); nodes.push(attribute); }
        \\      const under = new Set(above).add(node);
        \\      node.childNodes.forEach((child) => add(child, under));
        \\    };
        \\    add(root, new Set());
        \\    trees.push(nodes);
        \\  }
        \\  // An attribute with no element is in no tree.
        \\  const loose = doc.createAttribute('loose');
        \\  order.set(loose, { name: 'loose', root: null });
        \\  const all = [...trees.flat(), loose];
        \\  const wanted = (node, other) => {
        \\    if (node === other) return 0;
        \\    const a = order.get(other), b = order.get(node);
        \\    const first = a.element ?? other, second = b.element ?? node;
        \\    if (a.element && first === b.element) return 32 | ([...first.attributes].indexOf(other) < [...first.attributes].indexOf(node) ? 2 : 4);
        \\    if (a.root === null || b.root === null || a.root !== b.root) return null;
        \\    if ((b.above.has(first) && !a.element) || (first === second && b.element)) return 10;
        \\    if ((a.above.has(second) && !b.element) || (first === second && a.element)) return 20;
        \\    return a.place < b.place ? 2 : 4;
        \\  };
        \\  let pairs = 0;
        \\  for (const node of all) for (const other of all) {
        \\    pairs++;
        \\    const got = node.compareDocumentPosition(other), want = wanted(node, other);
        \\    const what = order.get(node).name + ' to ' + order.get(other).name + ': ' + got;
        \\    if (want !== null) { if (got !== want) return what + ' for ' + want; continue; }
        \\    // Step 6: disconnected, in an order of the implementation's that is the same one each time and the other way round.
        \\    if (got !== 35 && got !== 37) return what + ' of two trees';
        \\    if (other.compareDocumentPosition(node) !== 72 - got || node.compareDocumentPosition(other) !== got) return what + ', another time';
        \\  }
        \\  return pairs > 4000 ? 'ok' : pairs + ' pairs';
        \\})()
    );
}

test "nodes sorted by their position are in the order of the page, in a long list of children too" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const list = doc.body.appendChild(doc.createElement('ul'));
        \\  for (let i = 0; i < 3000; i++) list.appendChild(doc.createElement('li')).appendChild(doc.createTextNode(i));
        \\  const wanted = [...list.children].filter((_, i) => i % 7 === 0), sorted = wanted.slice();
        \\  let at = 667;
        \\  for (let i = sorted.length - 1; i > 0; i--) { at = (at * 48271) % 2147483647; const j = at % (i + 1); [sorted[i], sorted[j]] = [sorted[j], sorted[i]]; }
        \\  sorted.sort((a, b) => a === b ? 0 : a.compareDocumentPosition(b) & 4 ? -1 : 1);
        \\  return wanted.every((node, i) => sorted[i] === node) ? 'ok' : 'another order';
        \\})()
    );
}

test "an argument that is no node, and a receiver that is none" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const thrown = (f) => { try { f(); return 'nothing'; } catch (e) { return e.constructor === TypeError ? 'TypeError' : String(e); } };
        \\  for (const bad of [undefined, null, 1, 'b', {}, window, new Event('x'), [host]]) if (thrown(() => host.compareDocumentPosition(bad)) !== 'TypeError') return 'an argument: ' + String(bad);
        \\  if (thrown(() => host.compareDocumentPosition()) !== 'TypeError') return 'no argument';
        \\  if (thrown(() => Node.prototype.compareDocumentPosition.call({}, host)) !== 'TypeError') return 'no receiver';
        \\  if (thrown(() => Node.prototype.compareDocumentPosition.call(window, host)) !== 'TypeError') return 'another receiver';
        \\  return host.compareDocumentPosition(host.firstChild, 1, 2) === 20 ? 'ok' : 'more arguments';
        \\})()
    );
}
