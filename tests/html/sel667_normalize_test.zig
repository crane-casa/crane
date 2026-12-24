//! `normalize()` (DOM 4.4) changes the texts that it merges or takes out, and no other (GitHub #1063's neighbour): steps 4 to 7 are for a text
//! with another right behind it. The standard has step 4, "Replace data of node with length, 0, and data", for a text with none too, with
//! an empty `data`: a mutation record that says a text changed whose data is what it was, for each text of the tree. No browser makes one
//! (docs/deviations.md).
//!
//! The second test gives random trees of texts, with ranges in them, to the member and to the standard's steps written out in script.
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

test "an observer hears of what normalize() merges and takes out, and of nothing else" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  document.body.innerHTML = '<p>one <b>two</b> three</p>';
        \\  const p = document.body.firstChild, wrong = [], heard = new MutationObserver(() => {});
        \\  heard.observe(p, { childList: true, characterData: true, subtree: true, characterDataOldValue: true });
        \\  const told = (wanted, what) => { const got = heard.takeRecords().map((r) => r.type + (r.oldValue !== null ? '(' + r.oldValue + ')' : '') + (r.removedNodes.length ? '-' + r.removedNodes.length : '')).join(' '); if (got !== wanted) wrong.push(what + ': ' + (got || 'nothing')); };
        \\  p.normalize(); told('', 'nothing to merge');
        \\  p.firstChild.splitText(2); heard.takeRecords(); p.normalize(); told('characterData(on) childList-1', 'two halves');
        \\  p.append(''); heard.takeRecords(); p.normalize(); told('childList-1', 'an empty one behind another');
        \\  p.prepend('', new Text('')); heard.takeRecords(); p.normalize(); told('childList-1 childList-1', 'empty ones before');
        \\  if (p.outerHTML !== '<p>one <b>two</b> three</p>') wrong.push(p.outerHTML);
        \\  return wrong.length ? wrong.join('; ') : 'ok';
        \\})()
    );
}

test "random trees of texts, with ranges in them, are normalized by the standard's steps" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    var buffer: [4096]u8 = undefined;
    for (0..4) |round| {
        try fixture.expectOk(try std.fmt.bufPrint(&buffer,
            \\(() => {{
            \\  let seed = {d}; const next = (n) => (seed = (seed * 1103515245 + 12345) % 2147483648) % n;
            \\  const words = ['', '', 'a', 'one ', '\ud83d', '\ude00', '\u{{1F600}}', 'a longer text '], index = (n) => [...n.parentNode.childNodes].indexOf(n);
            \\  const fill = (parent, depth) => {{ for (let i = next(6); i > 0; i--) {{ const k = next(8); if (k < 6 || depth === 3) parent.append(words[next(words.length)]); else if (k === 6) parent.append(document.createComment('c')); else {{ const child = parent.appendChild(document.createElement('b')); fill(child, depth + 1); }} }} }};
            \\  const below = (n) => [n, ...[...n.childNodes].flatMap(below)], length = (n) => n instanceof CharacterData ? n.length : n.childNodes.length;
            \\  for (let i = 0; i < 60; i++) {{
            \\    const root = document.createElement('div'); fill(root, 0); if (i % 2) document.body.append(root);
            \\    const twin = root.cloneNode(true), nodes = below(root), twins = below(twin);
            \\    const ranges = Array.from({{ length: next(3) }}, () => {{ const range = new Range(), k = next(nodes.length); range.setStart(nodes[k], next(length(nodes[k]) + 1)); const m = next(nodes.length); try {{ range.setEnd(nodes[m], next(length(nodes[m]) + 1)); }} catch {{}} return range; }});
            \\    // The points in the twin, as [node, offset], moved by the steps.
            \\    const points = ranges.flatMap((r) => [[twins[nodes.indexOf(r.startContainer)], r.startOffset], [twins[nodes.indexOf(r.endContainer)], r.endOffset]]);
            \\    const remove = (n) => {{ const parent = n.parentNode, at = index(n); for (const p of points) {{ if (p[0] === n) {{ p[0] = parent; p[1] = at; }} else if (p[0] === parent && p[1] > at) p[1]--; }} n.remove(); }};
            \\    for (const node of below(twin)) {{
            \\      if (node.nodeType !== 3 || !node.parentNode) continue;
            \\      let size = node.length; if (size === 0) {{ remove(node); continue; }}
            \\      const run = []; for (let s = node.nextSibling; s && s.nodeType === 3; s = s.nextSibling) run.push(s);
            \\      node.data += run.map((s) => s.data).join('');
            \\      for (const current of run) {{
            \\        const parent = current.parentNode, at = index(current);
            \\        for (const p of points) {{ if (p[0] === current) {{ p[0] = node; p[1] += size; }} else if (p[0] === parent && p[1] === at) {{ p[0] = node; p[1] = size; }} }}
            \\        size += current.length;
            \\      }}
            \\      for (const s of run) remove(s);
            \\    }}
            \\    root.normalize();
            \\    if (!root.isEqualNode(twin)) return i + ': ' + JSON.stringify(below(root).map((n) => n.data ?? n.nodeName)) + ', not ' + JSON.stringify(below(twin).map((n) => n.data ?? n.nodeName));
            \\    const now = below(root), wanted = below(twin);
            \\    for (const [k, r] of ranges.entries()) for (const [j, [n, o]] of [[r.startContainer, r.startOffset], [r.endContainer, r.endOffset]].entries()) {{
            \\      const [m, u] = points[2 * k + j]; if (now.indexOf(n) !== wanted.indexOf(m) || o !== u) return i + ': point ' + j + ' of range ' + k + ' is at ' + now.indexOf(n) + ',' + o + ', not ' + wanted.indexOf(m) + ',' + u;
            \\    }}
            \\    root.remove();
            \\  }}
            \\  return 'ok';
            \\}})()
        , .{std.testing.random_seed % 1_000_000 + round * 7919 + 1}));
        try fixture.collect();
    }
}
