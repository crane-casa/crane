//! CSS.highlights.highlightsFromPoint(): which custom highlights the letter at a point has, and by which ranges (CSS Custom Highlight API 1 6; GitHub #2492).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn hit() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.wrong = []; const registry = CSS.highlights;
        \\const row = (what, is, want) => { if (String(is) !== String(want)) wrong.push(`${what}: ${is}`); };
        \\document.body.innerHTML = '<p id=line style="font: 20px monospace; margin: 0">0123456789</p><p id=wide style="font: 20px monospace; margin: 0">a😀b</p><p id=around style="margin: 0"><img id=picture style="width: 40px; height: 40px"></p><div id=host></div><p id=last style="margin: 0">last</p>';
        \\const range = (from, a, to, b) => { const it = new Range(); it.setStart(from, a); it.setEnd(to, b); return it; };
        \\const place = (node, at, length = 1) => { const r = range(node, at, node, at + length).getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; };
        \\const names = new Map(); const named = (name, it) => { names.set(it, name); return it; };
        \\const at = (point, options) => registry.highlightsFromPoint(...point, options).map((one) => names.get(one.highlight) + ':' + one.ranges.map((it) => names.get(it)).join('+')).join(' ');
        \\const text = line.firstChild, r1 = named('r1', range(text, 0, text, 2)), r2 = named('r2', range(text, 1, text, 2)), r3 = named('r3', range(text, 3, text, 4)), all = named('all', range(text, 0, last, 1));
        \\const h1 = named('h1', new Highlight(r1, r3)), h2 = named('h2', new Highlight(r2)); registry.set('one', h1); registry.set('two', h2);
        // The example of the specification.
        \\row('a', at(place(text, 0)), 'h1:r1'); row('b', at(place(text, 1)), 'h2:r2 h1:r1'); row('c', at(place(text, 2)), ''); row('d', at(place(text, 3)), 'h1:r3');
        \\h1.priority = 1; row('a higher one', at(place(text, 1)), 'h1:r1 h2:r2'); h1.add(r2); row('two ranges', at(place(text, 1)), 'h1:r1+r2 h2:r2'); h1.delete(r2); h1.priority = 0;
        // Beside the letters, and outside the page.
        \\registry.set('three', named('h3', new Highlight(all))); const [x, y] = place(text, 9); row('behind the line', at([x + 40, y]), ''); row('at its end', at([x, y]), 'h3:all');
        \\row('outside', [at([-1, 5]), at([5, -1]), at([100000, 5]), at([5, 100000])], ',,,');
        // A letter of two code units, and a picture.
        \\const pair = wide.firstChild; row('a pair', at(place(pair, 1, 2)), 'h3:all'); registry.set('three', named('h3', new Highlight(named('pair', range(pair, 1, pair, 3)))));
        \\row('the pair alone', [at(place(pair, 0)), at(place(pair, 1, 2)), at(place(pair, 3))], ',h3:pair,');
        \\const box = picture.getBoundingClientRect(), middle = [box.left + 20, box.top + 20]; registry.set('three', named('h3', new Highlight(all, named('before', range(text, 0, around, 0))))); row('a picture', at(middle), 'h3:all');
        // In a shadow tree: where its root is given, and never by a range that goes over its host.
        \\const shadow = host.attachShadow({ mode: 'open' }); shadow.innerHTML = '<span>inside</span>'; const inside = shadow.firstChild.firstChild; registry.set('four', named('h4', new Highlight(named('in', range(inside, 0, inside, 6)))));
        \\row('a shadow tree', [at(place(inside, 2)), at(place(inside, 2), { shadowRoots: [shadow] })], ',h4:in');
        // A StaticRange that is not valid, and an empty range.
        \\const fixed = named('fixed', new StaticRange({ startContainer: text, startOffset: 0, endContainer: text, endOffset: 10 })); registry.clear(); registry.set('five', named('h5', new Highlight(fixed, named('empty', range(text, 1, text, 1)))));
        \\row('a StaticRange', at(place(text, 1)), 'h5:fixed'); text.data = '01'; row('one that is too long now', at(place(text, 1)), '');
    );
    const wrong = try page.evaluate("wrong.join('; ')");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "highlightsFromPoint() gives the highlights of the letter at the point (GitHub #2492)" {
    try helpers.onFreshThread(hit);
}
