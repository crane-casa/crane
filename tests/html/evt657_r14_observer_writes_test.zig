//! Lane evt657 round 14 (GitHub #662): an attribute that a MutationObserver observes is written directly.
//!
//! The binding's direct writers (engines/v8 direct_members.zig) wrote an attribute where nobody is told of the change, and an
//! observer of the document's whole tree - an analytics script's, a browser extension's, a framework's own - is told of every
//! one. So one observer sent every attribute a page writes through the generic callback, three times the work. But what an
//! observer is told is a record in its queue (DOM 4.3.2 "queue a mutation record"): no script runs before the microtask that
//! delivers it, and nothing is freed. A direct writer can queue it as any step of its own.
//!
//! The first test counts the direct writes and reads the records; the second pins what a page can tell of when they come; and
//! the last compares thousands of changes on two documents, one of which never takes the direct path.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.watch = new MutationObserver(() => {});
    \\// What the records since the last call say.
    \\globalThis.told = (observer = watch) => observer.takeRecords().map((r) => [r.type, r.target.localName, r.attributeName, r.attributeNamespace, r.oldValue, r.addedNodes.length + r.removedNodes.length].join('/')).join(' ');
    \\watch.observe(doc, { attributes: true, subtree: true, attributeOldValue: true });
    \\'ok'
;

/// Statements with one or more writes, and how many of them are direct.
const Direct = struct { []const u8, i64 };

const observed = [_]Direct{
    .{ "el.id = 'o' + i; if (told() === `attributes/div/id//${i ? 'o' + (i - 1) : 'a'}/0`) k++;", 1 },
    .{ "span.setAttribute('data-x', 'v' + i); if (told() === `attributes/span/data-x//${i ? 'v' + (i - 1) : ''}/0`) k++;", 1 },
    // The same value again is a change too, and an attribute that is not there no change.
    .{ "span.setAttribute('data-y', 's'); span.setAttribute('data-y', 's'); span.removeAttribute('data-y'); span.removeAttribute('data-y'); if (told() === 'attributes/span/data-y///0 attributes/span/data-y//s/0 attributes/span/data-y//s/0') k++;", 4 },
    .{ "el.className = 'c' + i; el.classList.add('on'); el.classList.toggle('on'); if (told().split(' attributes').length === 3) k++;", 3 },
    .{ "el.dataset.kind = 'j' + i; el.dataset.kind = 'k' + i; if (told().endsWith(`attributes/div/data-kind//j${i}/0`)) k++;", 2 },
    .{ "el.toggleAttribute('hidden'); el.toggleAttribute('hidden'); el.title = 't'; el.removeAttribute('title'); if (told().split(' attributes').length === 4) k++;", 4 },
};

test "evt657 r14: an attribute that a MutationObserver observes is written directly, and its record is in the queue" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (observed) |case| failed = !try isDirect(&fixture, case) or failed;
    // Two more observers: one of the element itself with no old value, and one of a name that is not written.
    try fixture.expectOk(
        \\globalThis.own = new MutationObserver(() => {}); own.observe(el, { attributes: true });
        \\globalThis.other = new MutationObserver(() => {}); other.observe(doc, { attributeFilter: ['lang', 'data-z'], subtree: true });
        \\'ok'
    );
    failed = !try isDirect(&fixture, .{ "el.id = 'p' + i; if (told().endsWith('/0') && told(own) === 'attributes/div/id///0' && told(other) === '') k++;", 1 }) or failed;
    try testing.expect(!failed);
}

fn isDirect(fixture: *Fixture, comptime case: Direct) !bool {
    const before = try fixture.counter("direct_writes");
    fixture.expectOk(comptime loopOf(case[0])) catch return false;
    const made = try fixture.counter("direct_writes") - before;
    if (made != case[1] * 100) std.debug.print("{d} direct writes, not {d}: {s}\n", .{ made, case[1] * 100, case[0] });
    return made == case[1] * 100;
}

/// A script, and what a later one finds in `log`: between the two the microtasks have run.
const deliveries = [_]struct { []const u8, []const u8 }{
    // The script goes on, and the callback has every record, in order, once.
    .{
        "const w = new MutationObserver((records, self) => log.push(records.length, records.map((r) => r.oldValue).join('|'), self === w)); w.observe(span, { attributes: true, attributeOldValue: true }); span.id = '1'; span.id = '2'; span.removeAttribute('id'); log.push('script')",
        "script 3 |1|2 true",
    },
    // Observers in the order they were made, whichever was told first.
    .{
        "const make = (name) => new MutationObserver((r) => log.push(name, r.length)); const a = make('a'), b = make('b'); b.observe(span, { attributes: true }); a.observe(el, { attributes: true, subtree: true }); span.title = 'x'; el.title = 'y'",
        "a 2 b 1",
    },
    // A write from inside a delivery is delivered in a turn of its own.
    .{
        "const w = new MutationObserver((records) => { log.push(records[0].oldValue); if (log.length < 4) span.setAttribute('n', log.length); }); w.observe(span, { attributes: true, attributeOldValue: true }); span.setAttribute('n', '0')",
        " 0 1 2",
    },
    // A promise's reaction and the delivery, in the order they were queued.
    .{
        "Promise.resolve().then(() => log.push('before')); const w = new MutationObserver(() => log.push('records')); w.observe(span, { attributes: true }); span.id = 'q'; Promise.resolve().then(() => log.push('after'))",
        "before records after",
    },
    // A custom element hears of it as the write returns, with the record there.
    .{
        "const w = new MutationObserver((r) => log.push('delivered', r.length)); customElements.define('w-c' + (globalThis.made = (globalThis.made || 0) + 1), class extends HTMLElement { static observedAttributes = ['a']; attributeChangedCallback(n, o, v) { log.push('called', v, w.takeRecords().length); if (v === '1') this.setAttribute('a', '2'); } }); const e = document.createElement('w-c' + made); w.observe(e, { attributes: true }); e.setAttribute('a', '1'); log.push('returned')",
        "called 1 1 called 2 1 returned",
    },
    // An observer that lets go, and one whose node leaves the tree.
    .{
        "const w = new MutationObserver((r) => log.push(r.length)); w.observe(span, { attributes: true }); span.id = 'x'; w.disconnect(); span.id = 'y'; w.observe(el, { attributes: true, subtree: true }); const b = el.appendChild(document.createElement('b')); b.id = 'in'; b.remove(); b.id = 'out'",
        "2",
    },
};

test "evt657 r14: records are delivered when and as they were, by a direct write and by a generic one" {
    for ([_]bool{ true, false }) |direct| {
        const how = dom.node_steps.overrideDirectForTest(direct);
        defer how.restore();
        for (deliveries) |case| {
            errdefer std.debug.print("direct: {}, {s}\n", .{ direct, case[0] });
            var fixture = try Fixture.start();
            defer fixture.stop();
            try fixture.expectOk("globalThis.log = []; 'ok'");
            var source: [2048]u8 = undefined;
            try fixture.expectOk(try std.fmt.bufPrint(&source, "{{ {s}; }} 'ok'", .{case[0]}));
            try fixture.expectOk(try std.fmt.bufPrint(&source, "log.join(' ') === {f} ? 'ok' : log.join(' ')", .{std.json.fmt(case[1], .{})}));
        }
    }
}

const two_documents =
    \\globalThis.docs = [0, 1].map(() => document.body.appendChild(document.createElement('iframe')).contentDocument);
    \\globalThis.heard = [[], []];
    \\globalThis.seeds = [20261224, 20261224];
    \\globalThis.pick = (at, n) => { seeds[at] = (Math.imul(seeds[at], 1103515245) + 12345) & 0x7fffffff; return (seeds[at] >> 8) % n; };
    \\globalThis.names = ['a', 'b', 'class', 'title', 'data-x', 'id', 'hidden', 'A'];
    \\globalThis.values = ['', '1', 'a b', '\u00e9', 'v'.repeat(40), 'v'.repeat(300)];
    \\globalThis.write = (at, e) => {
    \\  const n = names[pick(at, names.length)], v = values[pick(at, values.length)], what = pick(at, 14);
    \\  if (what < 5) e.setAttribute(n, v); else if (what < 7) e.removeAttribute(n); else if (what < 8) e.className = v; else if (what < 9) e.title = v;
    \\  else if (what < 10) e.toggleAttribute(n); else if (what < 11) { if (v && !v.includes(' ')) e.classList.toggle(v); } else if (what < 12) e.dataset.x = v;
    \\  else { const p = e.parentNode, to = all[at][pick(at, all[at].length)]; if (!e.contains(to)) to.appendChild(e); else if (p) { e.remove(); p.prepend(e); } }
    \\};
    \\globalThis.all = docs.map((d, at) => {
    \\  const w = d.defaultView;
    \\  w.customElements.define('y-some', class extends w.HTMLElement {
    \\    static observedAttributes = ['a', 'class'];
    \\    attributeChangedCallback(...c) { heard[at].push(c.join('/')); if (c[2] === '1' && pick(at, 3) === 0) this.title = 'told'; }
    \\  });
    \\  const nodes = Array.from({ length: 12 }, (_, i) => { const e = d.createElement(['y-some', 'i', 'b'][i % 3]); (i < 3 ? d.body : d.body.children[i % 3]).appendChild(e); return e; });
    \\  const say = (name) => (records) => heard[at].push(name + records.map((r) => [r.type, nodes.indexOf(r.target), r.attributeName, r.oldValue, r.addedNodes.length, r.removedNodes.length].join(':')).join(','));
    \\  // Of the whole tree, of one node's own, and of some names below another.
    \\  new w.MutationObserver(say('tree ')).observe(d, { attributes: true, attributeOldValue: true, childList: true, subtree: true });
    \\  new w.MutationObserver(say('own ')).observe(nodes[4], { attributes: true });
    \\  new w.MutationObserver(say('names ')).observe(nodes[1], { attributeFilter: ['class', 'title', 'data-x'], attributeOldValue: true, subtree: true });
    \\  return nodes;
    \\});
    \\globalThis.change = (at, steps) => { for (let i = 0; i < steps; i++) write(at, all[at][pick(at, all[at].length)]); };
    \\globalThis.read = (at) => [docs[at].body.innerHTML, heard[at].splice(0).join(' ')];
    \\'ok'
;

test "evt657 r14: what thousands of observed changes leave, and tell, is what the general path does" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(two_documents);
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    for (0..60) |round| {
        try fixture.expectOk("change(0, 60); 'ok'");
        {
            const generic = dom.node_steps.overrideDirectForTest(false);
            defer generic.restore();
            try fixture.expectOk("change(1, 60); 'ok'");
        }
        try fixture.expectOk("(() => { const [a, b] = [read(0), read(1)]; for (const i of [0, 1]) if (a[i] !== b[i]) { let at = 0; while (a[i][at] === b[i][at]) at++; return i + ': ' + a[i].slice(at - 60, at + 60) + ' <> ' + b[i].slice(at - 60, at + 60); } return a[1].length > 200 ? 'ok' : 'nothing heard'; })()");
        if (round % 20 == 19) try fixture.collect();
    }
    if (counts) try testing.expect(try fixture.counter("direct_writes") - before > 1500);
}
