//! Lane evt657 round 29 (GitHub #947): `new MutationObserver(callback)`, `new ResizeObserver(callback)` and
//! `observer.observe(node, options)` are answered from the call's own words.
//!
//! An observer for each element is what a page's components make, and Crane took twice what Chrome takes: the constructor
//! looked for its realm by a handle of the context and held another for the callback, and observe() read each member of its
//! options by a name of its own. The binding gives the constructor the callable, lent from the call, and observe() the node
//! and the options, all data, with nothing made for either (engines/v8 direct_members.zig `makeCalling`, `tryWriteNodeWith`).
//!
//! The first test counts the bracketed calls. The second holds what a page is given to what the generic callback gives: each
//! TypeError, options that are objects of any kind, observers of a frame's and of a class of the page's, and what is observed
//! after a second observe(). The third has the calls under collections.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.f = () => {};
    \\// The first of a kind in a realm, and its constructor, are made the general way.
    \\globalThis.watch = new MutationObserver(f); globalThis.sizes = new ResizeObserver(f);
    \\watch.observe(el, { childList: true });
    \\globalThis.told = (observer = watch) => observer.takeRecords().map((r) => r.type + (r.attributeName ? ':' + r.attributeName + ':' + r.oldValue : '')).join(' ');
    \\'ok'
;

/// Statements with one or two calls each that no bracket is needed for.
const direct = [_][]const u8{
    "new MutationObserver(f); k++;",
    "if (new MutationObserver(() => i) instanceof MutationObserver) k++;",
    "if (new ResizeObserver(f) instanceof ResizeObserver) k++;",
    "watch.observe(el, { childList: true }); k++;",
    "watch.observe(span, { attributes: true, subtree: true, attributeOldValue: true }); k++;",
    "watch.observe(el, { characterDataOldValue: true, attributes: false }); k++;",
    "new MutationObserver(f).observe(el, { attributes: true }); k++;",
};

test "evt657 r29: an observer is made, and told what to observe, by calls that no bracket is needed for" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (direct) |body| {
        // The first options object of a shape is read the general way.
        try fixture.expectOk(comptime loopOf(body));
        const before = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        const entered = try fixture.bindingEntries() - before;
        if (entered != 0) std.debug.print("{d} bracketed calls: {s}\n", .{ entered, body });
        failed = failed or entered != 0;
    }
    try testing.expect(!failed);
}

/// What a page reads of each: the same by the direct member and by the generic callback.
const answers = [_]struct { []const u8, []const u8 }{
    // A callable of any kind is a callback, and nothing else is.
    .{ "[f, class A {}, f.bind(null), new Proxy(f, {}), async () => {}, document.createElement.bind(document)].map((c) => new MutationObserver(c) instanceof MutationObserver && new ResizeObserver(c) instanceof ResizeObserver).join()", "true,true,true,true,true,true" },
    .{ "[undefined, null, {}, 5, 'x', Symbol()].map((c) => throwsIn(TypeError, () => new MutationObserver(c)) + throwsIn(TypeError, () => new ResizeObserver(c))).join('') + throwsIn(TypeError, () => new MutationObserver()) + throwsIn(TypeError, () => MutationObserver(f)) + throwsIn(TypeError, () => ResizeObserver(f)) || 'thrown'", "thrown" },
    // More arguments than it has say nothing.
    .{ "new MutationObserver(f, { get x() { throw 1; } }) instanceof MutationObserver", "true" },
    // A class of the page's own, another function's prototype, and a frame's.
    .{ "class M extends MutationObserver { constructor() { super(f); this.mine = 1; } } const m = new M(); m.observe(el, { attributes: true }); el.id = 'm'; const n = m.takeRecords().length; el.id = 'a'; m.disconnect(); [m instanceof M, m.mine, n, Object.getPrototypeOf(m) === M.prototype].join()", "true,1,1,true" },
    .{ "const o = Reflect.construct(MutationObserver, [f], Array); [o instanceof Array, o instanceof MutationObserver, typeof MutationObserver.prototype.observe.call(o, el, { childList: true })].join()", "true,false,undefined" },
    .{ "const w = document.body.appendChild(document.createElement('iframe')).contentWindow; const o = new w.MutationObserver(f); const said = [o instanceof w.MutationObserver, o instanceof MutationObserver]; o.observe(el, { attributes: true }); el.id = 'w'; said.push(o.takeRecords().length); el.id = 'a'; o.disconnect(); w.frameElement.remove(); said.join()", "true,false,1" },
    // DOM 4.3.1 observe(), steps 1 to 6.
    .{ "[{}, undefined, null, { childList: false }, { subtree: true }, { attributes: false, attributeOldValue: true }, { attributes: false, attributeFilter: [] }, { characterData: false, characterDataOldValue: true }, { attributes: undefined }].map((o) => throwsIn(TypeError, () => new MutationObserver(f).observe(el, o))).join('') + throwsIn(TypeError, () => watch.observe(el)) || 'thrown'", "thrown" },
    .{ "const o = new MutationObserver(f); o.observe(el, { attributeOldValue: true }); el.title = 'one'; const a = told(o); o.observe(el, { attributeFilter: ['lang'] }); el.title = 'two'; el.lang = 'en'; const b = told(o); o.disconnect(); el.removeAttribute('title'); el.removeAttribute('lang'); [a, b].join(' | ')", "attributes:title:null | attributes:lang:null" },
    .{ "const o = new MutationObserver(f), t = document.createTextNode('a'); o.observe(t, { characterDataOldValue: true }); t.data = 'b'; const r = o.takeRecords(); [r.length, r[0].oldValue].join()", "1,a" },
    // A target is a node, and an observer an observer.
    .{ "[null, undefined, {}, window, 'x', el.attributes].map((t) => throwsIn(TypeError, () => watch.observe(t, { childList: true }))).join('') + throwsIn(TypeError, () => MutationObserver.prototype.observe.call({}, el, { childList: true })) + throwsIn(TypeError, () => MutationObserver.prototype.observe.call(sizes, el, { childList: true })) + throwsIn(TypeError, () => watch.observe()) || 'thrown'", "thrown" },
    .{ "const o = new MutationObserver(f), a = document.createAttribute('x'), d = document.createDocumentFragment(); o.observe(a, { attributes: true }); o.observe(d, { childList: true }); o.observe(document, { childList: true }); d.append('t'); o.takeRecords().length", "1" },
    // Options of any kind: a getter's, inherited, an array's, each read once and in the order of their names.
    .{ "const read = []; const given = new Proxy({ childList: 1, attributes: 0 }, { get: (t, k) => { read.push(k); return t[k]; } }); const o = new MutationObserver(f); o.observe(el, given); el.append(new Text('t')); const n = o.takeRecords().length; el.lastChild.remove(); o.disconnect(); [n, read.join('+')].join()", "1,attributeFilter+attributeOldValue+attributes+characterData+characterDataOldValue+childList+subtree" },
    .{ "const o = new MutationObserver(f); o.observe(el, Object.create({ attributes: true })); el.id = 'i'; const n = o.takeRecords().length; el.id = 'a'; o.disconnect(); const a = []; a.childList = 'yes'; o.observe(el, a); el.append(new Text('t')); const m = o.takeRecords().length; el.lastChild.remove(); o.disconnect(); [n, m].join()", "1,1" },
    .{ "const o = new MutationObserver(f); try { o.observe(el, { get attributes() { throw new RangeError('mine'); } }); 'no'; } catch (e) { [e.name, o.takeRecords().length].join(); }", "RangeError,0" },
    .{ "const o = new MutationObserver(f); o.observe(el, { attributes: true, get subtree() { o.observe(span, { attributes: true }); return false; } }); el.id = 'g'; span.id = 'g'; const n = o.takeRecords().length; el.id = 'a'; span.removeAttribute('id'); o.disconnect(); n", "2" },
    // A second observe() of a node takes the place of the first, and one of another node is one more.
    .{ "const o = new MutationObserver(f); o.observe(el, { attributes: true }); o.observe(el, { childList: true }); el.id = 'h'; const n = o.takeRecords().length; el.append(new Text('t')); const m = o.takeRecords().length; el.lastChild.remove(); o.observe(span, { attributes: true }); o.takeRecords(); el.id = 'a'; span.lang = 'x'; const l = o.takeRecords().length; span.removeAttribute('lang'); o.disconnect(); [n, m, l].join()", "0,1,1" },
    // What goes from a subtree that is observed is observed until the next delivery.
    .{ "const o = new MutationObserver(f), p = document.createElement('p'), q = p.appendChild(document.createElement('q')); o.observe(p, { attributes: true, subtree: true }); q.remove(); q.id = 'gone'; const n = o.takeRecords().length; o.observe(p, { childList: true }); q.id = 'more'; const m = o.takeRecords().length; o.disconnect(); [n, m].join()", "1,0" },
};

test "evt657 r29: an observer's calls answer as the generic callback does" {
    for ([_]bool{ true, false }) |by_direct| {
        const how = dom.node_steps.overrideDirectForTest(by_direct);
        defer how.restore();
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(page_start);
        for (answers) |case| {
            errdefer std.debug.print("direct: {}, {s}\n", .{ by_direct, case[0] });
            var source: [2400]u8 = undefined;
            try fixture.expectOk(try std.fmt.bufPrint(&source, "{{ const got = String(eval({f})); got === {f} ? 'ok' : got }}", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) }));
        }
    }
}

test "evt657 r29: an observer is delivered to, whatever is collected between its making and that" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk(
        \\(() => {
        \\  let junk;
        \\  globalThis.said = [];
        \\  const make = (i) => {
        \\    const big = { i, room: new Array(100).fill(i) }, e = document.createElement('i');
        \\    // The observer and its callback are held by the element alone.
        \\    new MutationObserver((records, observer) => { said.push(big.i === i && observer instanceof MutationObserver && records[0].target === e); }).observe(e, { attributes: true });
        \\    return e;
        \\  };
        \\  const made = [];
        \\  for (let i = 0; i < 2000; i++) { made.push(make(i)); if (i % 20 === 0) junk = new Array(20000).fill(i); }
        \\  for (const e of made) e.id = 'x';
        \\  return junk.length ? 'ok' : 'none';
        \\})()
    );
    try fixture.expectOk("said.length === 2000 && said.every((x) => x) ? 'ok' : said.length + ' ' + said.indexOf(false)");
}
