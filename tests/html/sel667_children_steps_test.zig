//! `children` and `childElementCount` of a long list, read while the page takes its elements out and puts others in (GitHub #945): how far
//! each read walks along the children, and that each is what a walk finds. An array of the elements, filled again after every change, made
//! `while (list.children.length) list.children[0].remove()` half a million steps for a thousand children.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const Fixture = @import("bind621_page.zig").Fixture;

const page =
    \\globalThis.list = doc.body.appendChild(doc.createElement('ul'));
    \\globalThis.fill = (n) => { list.innerHTML = '<li>x</li>\n'.repeat(n); return list.children.length === n; };
    \\'ok'
;

/// The children that `source`, a page's loop over a list of `count`, came to.
fn walked(fixture: *Fixture, source: []const u8) !u64 {
    var seen: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&seen);
    defer counting.restore();
    try fixture.expectOk(source);
    return seen.children_walked;
}

test "a read of a long list's children after each change walks a few steps, and not along the list" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    const count = 600;
    inline for (.{
        // Every element out, from the front and from the back.
        "while (list.children.length > 0) list.children[0].remove();",
        "while (list.children.length > 0) list.children[list.children.length - 1].remove();",
        "while (list.childElementCount > 0) list.children.item(0).remove();",
        // One more at a time, each looked for by its number.
        "for (let i = 0; i < 600; i++) { const e = doc.createElement('li'); list.append(e); if (list.children[list.children.length - 1] !== e) throw new Error('not the last'); }",
        "for (let i = 0; i < 600; i++) { const e = doc.createElement('li'); list.prepend(e, ' '); if (list.children[0] !== e) throw new Error('not the first'); }",
        // Every other one out, by its number.
        "for (let i = 0; i < list.children.length; i++) list.children[i].remove();",
        // The list turned about.
        "for (let i = 1; i < list.children.length; i++) list.prepend(list.children[i]);",
    }) |loop| {
        errdefer std.debug.print("{s}\n", .{loop});
        try fixture.expectOk("fill(600) ? 'ok' : 'no list'");
        const steps = try walked(&fixture, "(() => { " ++ loop ++ " return 'ok'; })()");
        errdefer std.debug.print("{d} steps\n", .{steps});
        try testing.expect(steps <= 12 * count);
    }
}

test "a look-up of an element in `children` ends beside the last one looked for" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk("fill(600) ? 'ok' : 'no list'");
    const steps = try walked(&fixture, "(() => { let at = 0; for (let e = list.firstElementChild; e; e = e.nextElementSibling) if (Array.prototype.indexOf.call(list.children, e) !== at++) return 'at ' + at; return at === 600 ? 'ok' : 'of ' + at; })()");
    errdefer std.debug.print("{d} steps\n", .{steps});
    try testing.expect(steps <= 12 * 600);
}

test "children is what a walk finds, whatever stands between them and whatever comes and goes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  let seed = 0x667;
        \\  const random = (n) => { seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff; return (seed >> 8) % n; };
        \\  const parents = [doc.createElement('ul'), doc.body.appendChild(doc.createElement('div')), doc.createDocumentFragment()];
        \\  const spare = Array.from({ length: 90 }, (_, i) => { const kind = i % 5; const n = kind < 3 ? doc.createElement(kind ? 'li' : 'p') : kind === 3 ? doc.createTextNode('t') : doc.createComment('c'); if (kind === 1) n.id = 'n' + i % 20; return n; });
        \\  const check = (p, when) => {
        \\    const want = []; for (let n = p.firstChild; n; n = n.nextSibling) if (n.nodeType === 1) want.push(n);
        \\    const kids = p.children;
        \\    if (random(2) && p.childElementCount !== want.length) return when + ': counts ' + p.childElementCount + ' for ' + want.length;
        \\    if (random(3) === 0) { const at = random(want.length + 2); if (kids[at] !== want[at] || kids.item(at) !== (want[at] ?? null)) return when + ': its ' + at; }
        \\    if (random(3) === 0) for (let at = want.length; at >= 0; at--) if (kids[at] !== want[at]) return when + ': back at ' + at;
        \\    if (random(4) === 0) for (let at = 0; at <= want.length; at++) if (kids[at] !== want[at]) return when + ': forth at ' + at;
        \\    if (random(4) === 0 && want.length) { const at = random(want.length); if (Array.prototype.indexOf.call(kids, want[at]) !== at) return when + ': looked up at ' + at; }
        \\    if (random(5) === 0 && p.firstChild && p.firstChild.nodeType !== 1 && Array.prototype.indexOf.call(kids, p.firstChild) !== -1) return when + ': a text';
        \\    if (random(5) === 0) { const all = [...kids]; if (all.length !== want.length || all.some((e, at) => e !== want[at])) return when + ': its Array'; }
        \\    if (random(5) === 0) { const id = 'n' + random(20), first = want.find((e) => e.id === id); if (kids[id] !== first || kids.namedItem(id) !== (first ?? null)) return when + ': named ' + id; }
        \\    if (random(6) === 0 && kids.length !== want.length) return when + ': length';
        \\    return '';
        \\  };
        \\  const any = (p) => p.childNodes[random(p.childNodes.length + 1)] ?? null;
        \\  const changes = [
        \\    ['insert', (p) => p.insertBefore(spare[random(spare.length)], (() => { const n = any(p); return n; })())],
        \\    ['append', (p) => p.append(spare[random(spare.length)])],
        \\    ['prepend', (p) => p.prepend(spare[random(spare.length)])],
        \\    ['remove', (p) => { const n = any(p); if (n) n.remove(); }],
        \\    ['remove the first', (p) => { p.children[0]?.remove(); }],
        \\    ['remove the last', (p) => { p.children[p.children.length - 1]?.remove(); }],
        \\    ['move', (p) => { const n = any(p); if (n) p.append(n); }],
        \\    ['replace', (p) => { const n = any(p), other = spare[random(spare.length)]; if (n && n !== other) p.replaceChild(other, n); }],
        \\    ['several', (p) => p.append(spare[random(spare.length)], 'x', spare[random(spare.length)], doc.createElement('b'))],
        \\    ['rename', (p) => { const n = p.children[random(4)]; if (n) n.id = 'n' + random(20); }],
        \\    ['empty', (p) => { if (random(12) === 0) p.replaceChildren(); }],
        \\    ['by markup', (p) => { if (random(20) === 0 && p.nodeType === 1) p.innerHTML = '<i id=n1></i> <!--c--><b></b>'.repeat(random(30)); }],
        \\  ];
        \\  for (let i = 0; i < 6000; i++) {
        \\    const p = parents[random(3)], [name, change] = changes[random(changes.length)];
        \\    try { change(p); } catch (e) { if (e.name !== 'NotFoundError') return name + ' threw ' + e; }
        \\    if (random(2)) { const wrong = check(parents[random(3)], i + ' ' + name); if (wrong) return wrong; }
        \\  }
        \\  return 'ok';
        \\})()
    );
}
