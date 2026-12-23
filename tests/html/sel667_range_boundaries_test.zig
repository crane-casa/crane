//! A range's boundary points are set by direct members (GitHub #785): `setStart(node, offset)` and the eight members like it change two
//! nodes and two numbers, run no script, and are compared over the tree's own nodes. What throws, a range that is a Selection's, and one
//! that goes to another document are the generic callback's, with the same steps.
//!
//! A range that a setter throws for stays as it was. Chrome 160 moves it when the node is in another tree and only its offset is too
//! great (`setEnd` and `setStart` throw IndexSizeError, and the range is collapsed there).
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\document.body.innerHTML = '<p>one <b>two</b> <i>three</i></p><!--four--><ul><li>five</li><li></li><li>six<u></u>seven</li></ul>';
    \\globalThis.p = document.body.firstChild;
    \\globalThis.li = document.body.lastChild.lastChild;
    \\globalThis.loose = document.createElement('div');
    \\loose.innerHTML = 'a<s>b</s>c';
    \\globalThis.piece = document.createDocumentFragment();
    \\piece.append('d', document.createElement('q'));
    \\globalThis.other = document.implementation.createHTMLDocument('x');
    \\other.body.innerHTML = '<p>there</p>';
    \\globalThis.shade = loose.attachShadow({ mode: 'open' });
    \\shade.innerHTML = '<slot></slot>e';
    \\// The nodes of each tree, of every type.
    \\globalThis.below = (n) => [n, ...[...n.childNodes].flatMap(below)];
    \\globalThis.nodes = [...below(document), ...below(loose), ...below(piece), ...below(shade), ...below(other), p.appendChild(document.createElement('a')).attributes, new Text('alone')].filter((n) => n instanceof Node);
    \\p.lastChild.setAttribute('k', 'v'); nodes.push(p.lastChild.getAttributeNode('k'));
    \\// The standard's steps, over the places of nodes: a point before child i of a node is at the node's place and then i - 1/2.
    \\globalThis.length = (n) => n.nodeType === 10 || n.nodeType === 2 ? 0 : n instanceof CharacterData ? n.length : n.childNodes.length;
    \\globalThis.index = (n) => [...n.parentNode.childNodes].indexOf(n);
    \\globalThis.root = (n) => { while (n.parentNode) n = n.parentNode; return n; };
    \\globalThis.placeOf = (n, offset) => { const place = [offset - 0.5]; for (; n.parentNode; n = n.parentNode) place.unshift(index(n)); return place; };
    \\globalThis.order = ([n, i], [m, j]) => { const a = placeOf(n, i), b = placeOf(m, j); for (let k = 0; k < a.length; k++) if (a[k] !== b[k]) return a[k] < b[k] ? -1 : 1; return 0; };
    \\globalThis.steps = {
    \\  setStart(at, n, offset) { if (n.nodeType === 10) throw 'InvalidNodeTypeError'; if (offset > length(n)) throw 'IndexSizeError'; const point = [n, offset]; return [point, root(n) !== root(at[1][0]) || order(point, at[1]) > 0 ? point : at[1]]; },
    \\  setEnd(at, n, offset) { if (n.nodeType === 10) throw 'InvalidNodeTypeError'; if (offset > length(n)) throw 'IndexSizeError'; const point = [n, offset]; return [root(n) !== root(at[0][0]) || order(point, at[0]) < 0 ? point : at[0], point]; },
    \\  beside(set, at, n, more) { if (!n.parentNode) throw 'InvalidNodeTypeError'; return steps[set](at, n.parentNode, index(n) + more); },
    \\  setStartBefore: (at, n) => steps.beside('setStart', at, n, 0), setStartAfter: (at, n) => steps.beside('setStart', at, n, 1),
    \\  setEndBefore: (at, n) => steps.beside('setEnd', at, n, 0), setEndAfter: (at, n) => steps.beside('setEnd', at, n, 1),
    \\  selectNode(at, n) { if (!n.parentNode) throw 'InvalidNodeTypeError'; return [[n.parentNode, index(n)], [n.parentNode, index(n) + 1]]; },
    \\  selectNodeContents(at, n) { if (n.nodeType === 10) throw 'InvalidNodeTypeError'; return [[n, 0], [n, length(n)]]; },
    \\  collapse: (at, n, offset) => offset % 2 ? [at[0], at[0]] : [at[1], at[1]],
    \\};
    \\globalThis.standing = (r) => [[r.startContainer, r.startOffset], [r.endContainer, r.endOffset]];
    \\globalThis.told = (at) => at.map(([n, offset]) => nodes.indexOf(n) + ':' + offset).join(' ');
    \\'ok'
;

test "each member that sets a range's boundary points is answered by a direct member" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\globalThis.text = p.firstChild; globalThis.bold = p.querySelector('b'); globalThis.r = document.createRange(); globalThis.whole = document.createRange();
        \\globalThis.members = {
        \\  setStart: () => r.setStart(text, 1), setEnd: () => r.setEnd(text, 3), setStartBefore: () => r.setStartBefore(bold), setStartAfter: () => r.setStartAfter(bold), setEndBefore: () => r.setEndBefore(bold),
        \\  setEndAfter: () => r.setEndAfter(bold), selectNode: () => r.selectNode(bold), selectNodeContents: () => r.selectNodeContents(p), collapse: () => { r.collapse(true); r.collapse(); },
        \\  // From the document, where a new range stands.
        \\  first: () => { const made = document.createRange(); made.setStart(text, 1); made.setEnd(text, 2); if (String(made) !== 'n') throw made; },
        \\};
        \\for (const name in members) for (let i = 0; i < 3; i++) members[name](); 'ok'
    );
    for ([_]struct { []const u8, i64 }{ .{ "setStart", 1 }, .{ "setEnd", 1 }, .{ "setStartBefore", 1 }, .{ "setStartAfter", 1 }, .{ "setEndBefore", 1 }, .{ "setEndAfter", 1 }, .{ "selectNode", 1 }, .{ "selectNodeContents", 1 }, .{ "collapse", 2 }, .{ "first", 3 } }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [128]u8 = undefined;
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(try std.fmt.bufPrint(&buffer, "for (let i = 0; i < 50; i++) members.{s}(); 'ok'", .{case[0]}));
        try std.testing.expect(try fixture.counter("direct_member_calls") - before >= 50 * case[1]);
    }
}

test "ranges that are set at random stand where the standard's steps put them, in every tree and with every exception" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    var buffer: [2048]u8 = undefined;
    for (0..4) |round| {
        try fixture.expectOk(try std.fmt.bufPrint(&buffer,
            \\(() => {{
            \\  let seed = {d}; const next = (n) => (seed = (seed * 1103515245 + 12345) % 2147483648) % n;
            \\  const ranges = [0, 1, 2].map(() => document.createRange()), members = Object.keys(steps).filter((name) => name !== 'beside');
            \\  const models = ranges.map(standing);
            \\  for (let i = 0; i < 1500; i++) {{
            \\    const k = next(3), r = ranges[k], member = members[next(members.length)];
            \\    // Mostly in one tree, so that points meet and cross.
            \\    const n = next(5) ? nodes[next(24)] : nodes[next(nodes.length)], offset = next(next(4) ? length(n) + 1 : 9);
            \\    const args = member === 'collapse' ? [offset % 2 === 1] : member === 'setStart' || member === 'setEnd' ? [n, offset] : [n];
            \\    let wanted = models[k], thrown = '', threw = '';
            \\    try {{ wanted = steps[member](models[k], n, offset); }} catch (e) {{ threw = e; }}
            \\    try {{ if (r[member](...args) !== undefined) return 'a result'; }} catch (e) {{ thrown = e.name; }}
            \\    if (thrown !== threw || told(standing(r)) !== told(wanted)) return i + ' ' + member + ' ' + nodes.indexOf(n) + ' ' + offset + ' from ' + told(models[k]) + ': ' + thrown + told(standing(r)) + ', not ' + threw + told(wanted);
            \\    models[k] = wanted;
            \\  }}
            \\  return 'ok';
            \\}})()
        , .{std.testing.random_seed % 1_000_000 + round * 7919 + 1}));
        try fixture.collect();
    }
}

test "a range that was moved is on the list of the document it is in, and a selected one tells its selection" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const r = document.createRange(), six = li.firstChild;
        \\  r.setStart(six, 1); r.setEnd(li, 2);
        \\  // The document moves it with the tree.
        \\  six.remove();
        \\  if (told(standing(r)) !== told([[li, 0], [li, 1]])) return 'after the text went: ' + told(standing(r));
        \\  // Another document's node, and that document's changes.
        \\  const there = other.body.firstChild;
        \\  r.setEnd(there, 1); r.setStart(there.firstChild, 2);
        \\  there.remove();
        \\  if (told(standing(r)) !== told([[other.body, 0], [other.body, 0]])) return 'in a tree that went: ' + told(standing(r));
        \\  other.body.append(there); r.setEnd(there, 1); r.setStart(there.firstChild, 2); there.textContent = '';
        \\  if (told(standing(r)) !== told([[there, 0], [there, 0]])) return 'after its text went: ' + told(standing(r));
        \\  r.selectNode(p); p.before('new');
        \\  if (told(standing(r)) !== told([[document.body, 0], [document.body, 2]])) return 'back: ' + told(standing(r));
        \\  // A range whose nodes nothing else holds.
        \\  const alone = document.createRange(); alone.selectNodeContents(document.createElement('div').appendChild(document.createElement('b')));
        \\  alone.setStart(p, 0); alone.setEnd(p, 1);
        \\  if (told(standing(alone)) !== told([[p, 0], [p, 1]])) return 'from a tree of its own';
        \\  const selection = getSelection(); selection.removeAllRanges(); selection.addRange(r);
        \\  r.setStart(p.firstChild, 1); r.setEnd(p.firstChild, 3);
        \\  if (selection.anchorNode !== p.firstChild || selection.anchorOffset !== 1 || selection.focusOffset !== 3 || String(selection) !== 'ne') return 'selected: ' + selection;
        \\  r.collapse(true);
        \\  return selection.isCollapsed ? 'ok' : 'collapsed';
        \\})()
    );
    try fixture.collect();
}

test "a range that script moves while its contents are being deleted is moved from where it stands then" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const wrong = [];
        \\  for (const deleting of [(r) => r.deleteContents(), (r) => r.extractContents()]) {
        \\    document.body.innerHTML = '<div>text<iframe></iframe><u>more</u><b>last</b></div>';
        \\    const div = document.body.firstChild, text = div.firstChild, r = document.createRange();
        \\    let heard = '';
        \\    const listen = (type) => div.children[0].contentWindow.addEventListener(type, () => {
        \\      if (heard) return;
        \\      // The steps have set both ends to the place after the text already.
        \\      heard = [r.startContainer === div, r.startOffset, r.endContainer === div, r.endOffset].join();
        \\      // Before that place: both ends go there.
        \\      r.setEnd(text, 1);
        \\      heard += '|' + [r.startContainer === text, r.startOffset, r.endContainer === text, r.endOffset].join();
        \\      r.selectNodeContents(div.lastChild);
        \\      heard += '|' + [r.startContainer === div.lastChild, r.startOffset, r.endContainer === div.lastChild, r.endOffset].join();
        \\    });
        \\    listen('pagehide'); listen('unload');
        \\    r.setStart(text, 2); r.setEnd(div, 3);
        \\    deleting(r);
        \\    if (!heard) { wrong.push('nobody heard the frame go'); continue; }
        \\    if (heard !== 'true,1,true,1|true,1,true,1|true,0,true,1') wrong.push('in the middle: ' + heard);
        \\    if (div.innerHTML !== 'te<b>last</b>') wrong.push('left: ' + div.innerHTML);
        \\    if (r.startContainer !== div.lastChild || r.endContainer !== div.lastChild || r.startOffset !== 0 || r.endOffset !== 1 || String(r) !== 'last') wrong.push('after: ' + r);
        \\  }
        \\  return wrong.length ? wrong.join('; ') : 'ok';
        \\})()
    );
    try fixture.collect();
}
