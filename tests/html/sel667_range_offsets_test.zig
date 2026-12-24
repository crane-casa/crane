//! `range.selectNode(node)` says where the range is, and its two offsets are the node's place among its siblings, which is counted when
//! somebody asks for them (GitHub #973). A page that goes along a list selected its last item for as many steps as the list is long.
//!
//! What a page reads is what a range that counted at once has, over every change of the siblings that comes between the two.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const Fixture = @import("bind621_page.zig").Fixture;

fn walked(fixture: *Fixture, source: []const u8) !u64 {
    var seen: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&seen);
    defer counting.restore();
    try fixture.expectOk(source);
    return seen.children_walked;
}

test "selecting each item of a long list, first to last or last to first, looks at a few siblings each" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.list = doc.body.appendChild(doc.createElement('ul'));
        \\list.innerHTML = '<li>x</li>'.repeat(600);
        \\globalThis.items = Array.from(list.childNodes);
        \\globalThis.r = new Range();
        \\r.selectNode(items[0]);
        \\'ok'
    );
    inline for (.{
        "for (const item of items) r.selectNode(item);",
        "for (let i = 599; i >= 0; i--) r.selectNode(items[i]);",
        // Nobody asks but at the end.
        "for (let i = 0; i < 600; i++) r.selectNode(items[i * 251 % 600]); if (r.startOffset !== 599 * 251 % 600 || r.endOffset !== r.startOffset + 1) throw new Error('at ' + r.startOffset);",
        "for (let i = 0; i < 600; i++) { r.selectNode(items[i]); if (r.startOffset !== i || r.endOffset !== i + 1) throw new Error(i + ' at ' + r.startOffset); }",
        "for (let i = 0; i < 600; i++) { r.setStartBefore(items[i]); r.setEndAfter(items[i]); if (r.startOffset !== i || r.endOffset !== i + 1) throw new Error(i + ' at ' + r.startOffset); }",
    }) |loop| {
        errdefer std.debug.print("{s}\n", .{loop});
        const steps = try walked(&fixture, "(() => { " ++ loop ++ " return 'ok'; })()");
        errdefer std.debug.print("{d} steps\n", .{steps});
        try testing.expect(steps <= 12 * 600);
    }
}

test "the offsets of a range around a node are those of one that counted at once, whatever its siblings did in between" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  let seed = 0x973;
        \\  const random = (n) => { seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff; return (seed >> 8) % n; };
        \\  const other = doc.implementation.createHTMLDocument('');
        \\  const parents = [doc.body.appendChild(doc.createElement('div')), doc.createElement('section'), doc.createDocumentFragment(), other.body, doc.body.appendChild(doc.createElement('p'))];
        \\  let made = 0;
        \\  const node = () => { const kind = random(4), of = random(6) ? doc : other; const n = kind === 0 ? of.createTextNode('text' + made) : kind === 1 ? of.createComment('c') : of.createElement(kind === 2 ? 'b' : 'i'); if (kind > 1 && random(3) === 0) n.append('inside'); made++; return n; };
        \\  const child = (p) => p.childNodes[random(p.childNodes.length)] ?? null;
        \\  const parent = () => parents[random(parents.length)];
        \\  // Each pair is around one node: the first was told so, the second counted.
        \\  const pairs = Array.from({ length: 12 }, () => ({ lazy: new Range(), eager: new Range(), of: null }));
        \\  const select = (pair) => { const n = child(parent()); if (!n) return; pair.lazy.selectNode(n); pair.eager.setStartBefore(n); pair.eager.setEndAfter(n); if (random(2)) { pair.eager.startOffset; pair.eager.endOffset; } pair.of = n; };
        \\  const same = ({ lazy, eager }) => {
        \\    const reads = [() => lazy.startOffset === eager.startOffset, () => lazy.endOffset === eager.endOffset, () => lazy.startContainer === eager.startContainer && lazy.endContainer === eager.endContainer,
        \\      () => lazy.collapsed === eager.collapsed, () => lazy.compareBoundaryPoints(Range.START_TO_START, eager) === 0 && lazy.compareBoundaryPoints(Range.END_TO_END, eager) === 0,
        \\      () => lazy.toString() === eager.toString(), () => { const a = lazy.cloneRange(), b = eager.cloneRange(); return a.startOffset === b.startOffset && a.endOffset === b.endOffset; },
        \\      () => lazy.cloneContents().childNodes.length === eager.cloneContents().childNodes.length, () => { const n = child(parent()); return !n || lazy.intersectsNode(n) === eager.intersectsNode(n); },
        \\      () => { const p = parent(), at = random(p.childNodes.length + 1); return lazy.isPointInRange(p, at) === eager.isPointInRange(p, at); }];
        \\    const at = random(reads.length); return reads[at]() ? '' : 'read ' + at + ': ' + [lazy.startOffset, lazy.endOffset] + ' for ' + [eager.startOffset, eager.endOffset]; };
        \\  const changes = [
        \\    ['insertBefore', (p) => p.insertBefore(node(), child(p))], ['append', (p) => p.append(node())], ['prepend', (p) => p.prepend(node(), 'x')],
        \\    ['remove', (p) => child(p)?.remove()], ['removeChild', (p) => { const n = child(p); if (n) p.removeChild(n); }],
        \\    ['replaceChild', (p) => { const n = child(p); if (n) p.replaceChild(node(), n); }], ['replaceWith', (p) => child(p)?.replaceWith(node(), 'y', node())],
        \\    ['before', (p) => child(p)?.before(node())], ['after', (p) => child(p)?.after('z', node())],
        \\    ['move', (p) => { const n = child(p); if (n) parent().insertBefore(n, null); }], ['moveBefore', (p) => { const n = child(p); if (n && p.moveBefore) p.moveBefore(n, child(p)); }],
        \\    ['splitText', (p) => { const n = child(p); if (n?.nodeType === 3 && n.length > 1) n.splitText(1); }], ['normalize', (p) => p.normalize()],
        \\    ['insertAdjacentHTML', (p) => { const n = child(p); if (n?.nodeType === 1 && p.nodeType === 1) n.insertAdjacentHTML(random(2) ? 'beforebegin' : 'afterend', '<u>1</u>2'); }],
        \\    ['fragment', (p) => { const f = doc.createDocumentFragment(); f.append(node(), node(), node()); p.insertBefore(f, child(p)); }],
        \\    ['insertNode', (p) => { const r = new Range(), n = child(p); if (n) { r.setStartBefore(n); r.insertNode(node()); } }],
        \\    ['deleteContents', (p) => { const r = new Range(), n = child(p); if (n) { r.selectNode(n); r.deleteContents(); } }],
        \\    ['surround', (p) => { const r = new Range(), n = child(p); if (n && n.nodeType === 1) { r.selectNode(n); r.surroundContents(doc.createElement('s')); } }],
        \\    ['outerHTML', (p) => { const n = child(p); if (n?.nodeType === 1 && p.nodeType === 1) n.outerHTML = '<q></q>'; }],
        \\    ['adopt', (p) => { const n = child(p); if (n) (random(2) ? doc : other).adoptNode(n); }],
        \\    ['empty', (p) => { if (random(15) === 0) p.replaceChildren(); }], ['textContent', (p) => { if (random(25) === 0) p.textContent = 'all'; }],
        \\  ];
        \\  for (const p of parents) for (let i = 0; i < 14; i++) p.append(node());
        \\  for (let i = 0; i < 8000; i++) {
        \\    if (random(3) === 0) select(pairs[random(pairs.length)]);
        \\    const [name, change] = changes[random(changes.length)];
        \\    change(parent());
        \\    const pair = pairs[random(pairs.length)];
        \\    if (pair.of && random(2)) { const wrong = same(pair); if (wrong) return i + ' ' + name + ': ' + wrong; }
        \\  }
        \\  return pairs.map(same).find((wrong) => wrong) || 'ok';
        \\})()
    );
}
