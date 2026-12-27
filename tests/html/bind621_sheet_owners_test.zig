//! Lane bind621: what one more style element costs does not depend on how many the document has (GitHub #1119).
//!
//! The style engine of a document has the sheets of its style and link elements in a list, in tree order. Each element that came went over all of
//! them, to see whether it was there already, and each that went did, to find itself: a page of components that have a style element each paid for
//! the next one by how many it had. A sheet has a number now that says where it is in that list, and one that comes beside another is put there
//! with no walk between the two.
//!
//! - an element comes, wherever it comes, and goes in as many steps with 200 others as with 6,000;
//! - `styleSheets` of the document and of each shadow root is in tree order, whatever comes, goes and moves, and in whatever order;
//! - more come to one place than there are numbers between its neighbours;
//! - a document that ends before its elements leaves nothing behind, and a sheet that script holds is still one.
const std = @import("std");
const testing = std.testing;
const loop_settle = @import("loop_settle.zig");
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

const library =
    \\globalThis.made = (text) => { const e = document.createElement('style'); e.textContent = text; return e; };
    \\globalThis.box = document.head.appendChild(document.createElement('div'));
    \\globalThis.sheetsOf = (root) => [...root.styleSheets].map((sheet) => sheet.ownerNode);
    \\globalThis.styleElementsOf = (root) => [...root.querySelectorAll('style')];
    \\globalThis.inOrder = (root) => { const a = sheetsOf(root), b = styleElementsOf(root); return a.length === b.length && a.every((e, i) => e === b[i]); };
    \\'ok'
;

/// How many steps a count is taken over, and how often it is taken.
const taken = 20;
const rounds = 3;

const steps = [_]struct { what: []const u8, step: []const u8 }{
    .{ .what = "one comes last", .step = "box.append(fresh[n++])" },
    .{ .what = "one comes behind another", .step = "there[there.length >> 1].after(fresh[n++])" },
    .{ .what = "one comes before another", .step = "there[there.length >> 1].before(fresh[n++])" },
    .{ .what = "one comes in a component", .step = "const host = document.createElement('div'); host.attachShadow({ mode: 'open' }).append(fresh[n++]); box.append(host)" },
    .{ .what = "one goes", .step = "there[gone++].remove()" },
    .{ .what = "one has another text", .step = "there[there.length - 1 - other++].textContent = '.c { left: 1px }'" },
};

test "a style element comes and goes in as many steps, however many the document has" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(library);
    var each: [2][steps.len]u64 = undefined;
    for ([_]usize{ 200, 6_000 }, &each) |count, *costs| {
        var source: [512]u8 = undefined;
        try fixture.expectOk(try std.fmt.bufPrint(&source,
            \\box.innerHTML = '<style>.b {{ top: 1px }}</style>'.repeat({d}); globalThis.there = [...box.children];
            \\globalThis.fresh = Array.from({{ length: {d} }}, () => made('.a {{ color: red }}')); globalThis.n = globalThis.gone = globalThis.other = 0; 'ok'
        , .{ count, taken * rounds * steps.len }));
        // The load events are over, and the elements that wait for them are few.
        try loop_settle.settle(fixture.browser);
        for (steps, costs) |step, *cost| {
            cost.* = std.math.maxInt(u64);
            for (0..rounds) |_| {
                const script = try std.fmt.bufPrint(&source, "for (let k = 0; k < {d}; k++) {{ {s}; }} 'ok'", .{ taken, step.step });
                cost.* = @min(cost.*, try instruction_count.of(Fixture.expectOk, .{ &fixture, script }) / taken);
                try loop_settle.settle(fixture.browser);
            }
        }
        try fixture.expectOk("inOrder(document) ? 'ok' : 'out of order'");
    }
    var dearer: usize = 0;
    for (steps, each[0], each[1]) |step, few, many| {
        // One that goes from the front of the document's list of owners (`forgetOwner`) moves the entries of the others
        // up in one piece, some seven instructions for each on a Mac. A walk over the elements takes many times that.
        if (many < few * 5 / 4 + 10 * (6_000 - 200)) continue;
        dearer += 1;
        std.debug.print("{s}: {d} instructions with 200 there, {d} with 6,000\n", .{ step.what, few, many });
    }
    try testing.expectEqual(0, dearer);
}

test "styleSheets is in tree order, whatever comes, goes and moves" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(library);
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    var source: [4096]u8 = undefined;
    try fixture.expectOk(try std.fmt.bufPrint(&source,
        \\let state = {d};
        \\const below = (count) => {{ state ^= state << 13; state ^= state >>> 17; state ^= state << 5; return (state >>> 0) % count; }};
        \\const one = (list) => list[below(list.length)];
        \\// The trees of the document, and where in them an element can be put.
        \\const roots = [document];
        \\const look = () => {{ roots.length = 1; for (const root of roots) for (const e of root.querySelectorAll('div')) if (e.shadowRoot) roots.push(e.shadowRoot); }};
        \\const places = () => roots.flatMap((root) => [...(root === document ? [] : [root]), ...root.querySelectorAll('div')]);
        \\const isIn = (node, other) => {{ for (let up = node; up; up = up.parentNode ?? up.host) if (up === other) return true; return false; }};
        \\const childOf = (place) => {{ const at = below(place.childNodes.length + 1); return place.childNodes[at] ?? null; }};
        \\let made_ = 0;
        \\const news = () => {{ const e = made('.r' + made_++ + ' {{ top: 0 }}'); if (below(6) === 0) e.append(document.createElement('div')); return e; }};
        \\globalThis.acts = {{
        \\  style() {{ const place = one(places()); place.insertBefore(news(), childOf(place)); }},
        \\  inside() {{ const outer = one(styleElementsOf(one(roots))); if (outer) outer.append(news()); }},
        \\  beside() {{ const other = one(styleElementsOf(one(roots))); if (other) other[one(['before', 'after'])](news()); }},
        \\  several() {{ const place = one(places()); const f = document.createDocumentFragment(); f.append(news(), document.createElement('div'), news()); f.childNodes[1].append(news()); place.insertBefore(f, childOf(place)); }},
        \\  div() {{ const place = one(places()); const e = document.createElement('div'); if (below(3) === 0) e.attachShadow({{ mode: 'open' }}).append(news()); place.insertBefore(e, childOf(place)); }},
        \\  text() {{ const e = one(styleElementsOf(one(roots))); if (e) e.append('.t' + made_++ + ' {{ left: 0 }}'); }},
        \\  gone() {{ const e = one(styleElementsOf(one(roots))); if (e) e.remove(); }},
        \\  part() {{ const place = one(places()); if (place !== box && place.remove) place.remove(); }},
        \\  move() {{ const place = one(places()), what = one(roots.flatMap((root) => [...root.querySelectorAll('style, div')])); if (what !== box && !isIn(place, what)) place.moveBefore(what, childOf(place)); }},
        \\  read() {{ getComputedStyle(box).top; }},
        \\}};
        \\globalThis.go = (count) => {{
        \\  const names = Object.keys(acts); const done = [];
        \\  for (let i = 0; i < count; i++) {{
        \\    const name = one(names); done.push(name); acts[name]();
        \\    look();
        \\    for (const root of roots) if (!inOrder(root)) return 'out of order after ' + done.slice(-6).join() + ': ' + sheetsOf(root).length + ' of ' + styleElementsOf(root).length;
        \\  }}
        \\  return made_ > count / 4 ? 'ok' : 'only ' + made_;
        \\}};
        \\'ok'
    , .{random.random().intRangeAtMost(u32, 1, std.math.maxInt(i32))}));
    errdefer std.debug.print("seed {d}\n", .{testing.random_seed});
    for (0..4) |_| {
        try fixture.expectOk("go(150)");
        try loop_settle.settle(fixture.browser);
    }
}

test "more style elements come to one place than there are numbers between its neighbours" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(library);
    // Each between the first and the one that came before it; then each before the first; then all go again, from the middle.
    try fixture.expectOk(
        \\const first = made('.first { top: 0 }'), last = made('.last { top: 0 }'); box.append(first, last);
        \\let next = last;
        \\for (let i = 0; i < 100; i++) { const e = made('.m' + i + ' { top: 0 }'); next.before(e); next = e; if (i % 8 === 0 && !inOrder(document)) throw new Error('at ' + i); }
        \\for (let i = 0; i < 100; i++) box.prepend(made('.p' + i + ' { top: 0 }'));
        \\inOrder(document) && sheetsOf(document).length === 202 ? 'ok' : 'out of order'
    );
    try fixture.expectOk(
        \\for (;;) { const all = styleElementsOf(document); if (all.length === 0) break; all[all.length >> 1].remove(); if (all.length % 8 === 0 && !inOrder(document)) throw new Error('with ' + all.length); }
        \\document.styleSheets.length === 0 ? 'ok' : 'some are left'
    );
}

test "a document that ends before its style elements leaves nothing behind, and a sheet that is held is still one" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.kept = [];
        \\(() => {
        \\  const frame = document.body.appendChild(document.createElement('iframe'));
        \\  const inner = frame.contentDocument;
        \\  inner.body.innerHTML = '<style>.a { top: 1px }</style><p>text</p><style>.b { top: 2px }</style><style>.c { top: 3px }</style>';
        \\  kept.push(inner.querySelectorAll('style')[1], inner.styleSheets[2]);
        \\  if (inner.defaultView.getComputedStyle(inner.querySelector('p')).top !== 'auto') throw new Error('the style of the frame');
        \\  frame.remove();
        \\})();
        \\'ok'
    );
    try loop_settle.settle(fixture.browser);
    try fixture.collect();
    try fixture.expectOk("kept[1].cssRules[0].cssText === '.c { top: 3px; }' ? 'ok' : kept[1].cssRules[0].cssText");
    try fixture.expectOk("kept[0].remove(); kept[0].sheet === null ? 'ok' : 'still a sheet'");
    try fixture.expectOk("document.head.append(kept[0]); kept[0].sheet.cssRules[0].selectorText === '.b' && document.styleSheets.length === 1 ? 'ok' : 'not in the other document'");
    try fixture.collect();
}
