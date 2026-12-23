//! Lane bind621 (GitHub #621): what `getElementById('app')` found is kept with the text that asked (dom.CallText.found), and it
//! stands while no element of the tree scope comes to have an ID and none has one no more (tree_ordered_map.Maps.ids_stamp).
//! A call that asks again reads the text, the scope's number and the element.
//!
//! - the answer stands over every change that touches no ID of its scope, and over none that does;
//! - every scope has a number of its own - a document, a shadow root, a frame's document - so no scope is given another's answer;
//! - after any of them, in any order, the element is the first with the ID, in tree order: a Debug build compares each kept
//!   answer with the maps, and the page compares with a walk.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const Text = dom.CallText.Kept(8);

fn documentOf(fixture: *Fixture) !*const dom.NodeBase {
    const context = fixture.browser.current_context orelse return error.NoPage;
    return dom.instance_bridge.getNodeBase(context.document_instance orelse return error.NoDocument) orelse error.NoNode;
}

test "an ID's answer stands until an element of the scope comes to have an ID, or has one no more" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("doc.body.insertAdjacentHTML('beforeend', '<p id=other class=c>x</p><p>y</p>'); globalThis.other = doc.getElementById('other'); 'ok'");
    const root = try documentOf(&fixture);
    var a: Text = .of("a");
    var none: Text = .of("none");
    const element = (try dom.tree_ordered_map.knownElementById(root, &a.text)) orelse return error.NoElement;
    try testing.expectEqual(@as(?*const dom.NodeBase, null), try dom.tree_ordered_map.knownElementById(root, &none.text));
    var stamp = a.text.found_stamp;
    // One number for the scope's answers.
    try testing.expect(stamp != 0 and stamp == none.text.found_stamp);
    inline for (.{
        "other.className = 'd'",
        "other.textContent = 'words'",
        "other.setAttribute('data-id', 'a')",
        "el.append(doc.createElement('i')); el.lastChild.remove()",
        "doc.createElement('div').id = 'a'",
        "loose.append(Object.assign(doc.createElement('b'), { id: 'a' }))",
        "doc.body.append(doc.body.firstChild)",
        "doc.title = 'title'",
    }) |change| {
        errdefer std.debug.print("change: {s}\n", .{change});
        try fixture.expectOk("{ " ++ change ++ "; } 'ok'");
        try testing.expectEqual(@as(?*const dom.NodeBase, element), try dom.tree_ordered_map.knownElementById(root, &a.text));
        try testing.expectEqual(stamp, a.text.found_stamp);
    }
    inline for (.{
        "other.id = 'z'",
        "other.removeAttribute('id')",
        "other.id = 'other'",
        "doc.body.append(Object.assign(doc.createElement('b'), { id: 'late' }))",
        "doc.body.lastChild.remove()",
        "doc.body.append(other)",
        "doc.body.append(Object.assign(doc.createElement('div'), { innerHTML: '<b><i id=deep></i></b>' }))",
    }) |change| {
        errdefer std.debug.print("change: {s}\n", .{change});
        try fixture.expectOk("{ " ++ change ++ "; } 'ok'");
        try testing.expectEqual(@as(?*const dom.NodeBase, element), try dom.tree_ordered_map.knownElementById(root, &a.text));
        try testing.expect(stamp != a.text.found_stamp);
        stamp = a.text.found_stamp;
    }
}

test "one text asked of a document, a shadow root and a frame in turn is each scope's own answer" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], host = doc.body.appendChild(doc.createElement('div')), shadow = host.attachShadow({ mode: 'open' });
        \\  shadow.innerHTML = '<p id=a></p><b id=in></b>';
        \\  const frame = doc.body.appendChild(doc.createElement('iframe')), d = frame.contentDocument; d.body.innerHTML = '<i id=a></i>';
        \\  const other = doc.implementation.createHTMLDocument(''); other.body.innerHTML = '<u id=a></u>';
        \\  for (let i = 0; i < 40; i++) {
        \\    if (doc.getElementById('a') !== el || shadow.getElementById('a') !== shadow.firstChild || d.getElementById('a') !== d.body.firstChild || other.getElementById('a') !== other.body.firstChild) bad.push('a');
        \\    if (doc.getElementById('in') !== null || shadow.getElementById('in') !== shadow.lastChild || d.getElementById('in') !== null || loose.getElementById('in') !== inner) bad.push('in');
        \\    if (i % 7 === 3) d.body.firstChild.remove(), d.body.innerHTML = '<s id=a></s>';
        \\    if (i % 7 === 5) shadow.prepend(shadow.lastChild), shadow.append(shadow.firstChild);
        \\  }
        \\  frame.remove();
        \\  if (d.getElementById('a') !== d.body.firstChild || doc.getElementById('a') !== el) bad.push('a frame gone');
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].join();
        \\})()
    );
}

test "the element of an ID is the first in tree order after every change, whatever was asked in between" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  let seed = 7;
        \\  const random = (n) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % n;
        \\  const ids = ['a', 'b', 'c', 'x', 'none'], box = doc.body.appendChild(doc.createElement('div'));
        \\  const first = (id) => [...doc.querySelectorAll('[id]')].find((e) => e.getAttribute('id') === id) ?? null;
        \\  const all = () => [...box.querySelectorAll('*')];
        \\  for (let step = 0; step < 1500; step++) {
        \\    const nodes = all(), node = nodes[random(nodes.length || 1)], id = ids[random(4)], place = [box, ...nodes][random(nodes.length + 1)];
        \\    switch (random(9)) {
        \\      case 0: case 1: { const e = doc.createElement('p'); if (random(2)) e.id = id; place.append(e); break; }
        \\      case 2: { const e = doc.createElement('p'); e.innerHTML = '<b id=' + id + '></b><i></i>'; place.prepend(e); break; }
        \\      case 3: if (node) node.id = id; break;
        \\      case 4: node?.removeAttribute('id'); break;
        \\      case 5: if (nodes.length > 30) node.remove(); break;
        \\      case 6: if (node && !node.contains(place)) place.prepend(node); break;
        \\      case 7: if (node) node.className = 'c' + step; break;
        \\      case 8: if (nodes.length > 60) box.textContent = ''; break;
        \\    }
        \\    for (const name of ids) for (let i = 0; i < 2; i++) if (doc.getElementById(name) !== first(name)) return 'step ' + step + ': ' + name;
        \\  }
        \\  return 'ok';
        \\})()
    );
}
