//! Lane evt657 round 14 (GitHub #657): an attribute of a custom element is
//! written directly.
//!
//! The binding's direct writers (engines/v8 direct_members.zig) write an
//! attribute where nobody is told of the change, and a custom element was
//! somebody whatever the attribute: its definition may observe it. But most
//! names it does not observe - `class`, `id`, a data attribute of the page's
//! - and then no reaction is enqueued (HTML 4.13.6 "enqueue a custom element
//! callback reaction" step 3). And a name it does observe tells one hearer,
//! the element itself, whose attributeChangedCallback runs when the write is
//! done and before the call returns ([CEReactions]): it needs no queue and no
//! copy of the values.
//!
//! The first two tests count the direct writes; the third pins what a page can
//! tell of a reaction, and the last compares thousands of changes on two
//! documents, one of which never takes the direct path.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.log = [];
    \\globalThis.told = () => log.splice(0).join(' ');
    \\globalThis.Watching = class extends HTMLElement {
    \\  static observedAttributes = ['data-x', 'title', 'class'];
    \\  attributeChangedCallback(...change) { log.push(change.map(String).join(':')); }
    \\};
    \\customElements.define('x-watching', Watching);
    \\customElements.define('x-plain', class extends HTMLElement { connectedCallback() {} });
    \\// Attributes that it names and has no callback for.
    \\customElements.define('x-deaf', class extends HTMLElement { static observedAttributes = ['data-x']; });
    \\for (const name of ['watching', 'plain', 'deaf']) globalThis[name] = doc.body.appendChild(doc.createElement('x-' + name));
    \\'ok'
;

/// Statements with one or more writes, and how many of them are direct; `some` where that is the engine's to say (a value it
/// has not flat, or in two bytes a character).
const Direct = struct { []const u8, i64 };
const some = -1;

const unobserved = [_]Direct{
    .{ "plain.setAttribute('data-y', 'v' + i); if (plain.getAttribute('data-y') === 'v' + i) k++;", 1 },
    .{ "plain.id = 'p' + i; if (doc.getElementById('p' + i) === plain) k++;", 1 },
    .{ "plain.className = i & 1 ? 'a' : 'b'; if (plain.matches(i & 1 ? '.a' : '.b')) k++;", 1 },
    .{ "plain.setAttribute('data-y', ''); plain.removeAttribute('data-y'); if (!plain.hasAttribute('data-y')) k++;", 2 },
    .{ "plain.classList.add('on'); plain.classList.remove('on'); if (!plain.classList.contains('on')) k++;", 2 },
    .{ "deaf.setAttribute('data-x', 'v' + i); if (deaf.getAttribute('data-x') === 'v' + i) k++;", 1 },
    .{ "watching.setAttribute('data-y', 'v' + i); watching.id = 'w' + i; if (told() === '') k++;", 2 },
    // A name in another case is the observed one's in an HTML document, and
    // one of a namespace's has an observed local name: the general way's.
    .{ "watching.setAttribute('data-xy', i); watching.setAttribute('data-', i); if (told() === '') k++;", 2 },
};

test "evt657 r14: an attribute that a custom element's definition does not observe is written directly" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (unobserved) |case| failed = !try isDirect(&fixture, case) or failed;
    try testing.expect(!failed);
}

const observed = [_]Direct{
    .{ "watching.setAttribute('data-x', 'v' + i); if (told() === `data-x:${i ? 'v' + (i - 1) : 'null'}:v${i}:null`) k++;", 1 },
    // The same value again is a change too.
    .{ "watching.setAttribute('data-x', 'same'); told(); watching.setAttribute('data-x', 'same'); if (told() === 'data-x:same:same:null') k++;", 2 },
    .{ "watching.setAttribute('data-x', ''); told(); watching.removeAttribute('data-x'); if (told() === 'data-x::null:null') k++; watching.removeAttribute('data-x'); if (told()) k--;", 3 },
    .{ "watching.title = 't' + i; if (told().endsWith(`:t${i}:null`)) k++;", 1 },
    .{ "watching.className = 'c' + i; if (told().endsWith(`:c${i}:null`)) k++;", 1 },
    .{ "watching.className = 'c'; told(); watching.classList.add('on'); watching.classList.toggle('on'); if (told() === 'class:c:c on:null class:c on:c:null') k++;", 3 },
    .{ "watching.setAttribute('data-x', '\\u00e9\\u6f22' + i); if (told().endsWith(`:\\u00e9\\u6f22${i}:null`)) k++;", some },
    .{ "watching.setAttribute('data-x', 'l'.repeat(300) + i); if (told().endsWith('l'.repeat(300) + i + ':null')) k++;", some },
};

test "evt657 r14: an observed attribute is written directly, and its callback has run when the call returns" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (observed) |case| failed = !try isDirect(&fixture, case) or failed;
    try testing.expect(!failed);
    // ... by the short call.
    const known = try fixture.counter("callback_known_calls");
    try fixture.expectOk(comptime loopOf("watching.setAttribute('data-x', 'v' + i); if (told().endsWith(`:v${i}:null`)) k++;"));
    try testing.expectEqual(known + 100, try fixture.counter("callback_known_calls"));
}

fn isDirect(fixture: *Fixture, comptime case: Direct) !bool {
    const before = try fixture.counter("direct_writes");
    fixture.expectOk(comptime loopOf(case[0])) catch return false;
    const made = try fixture.counter("direct_writes") - before;
    if (case[1] == some) return true;
    if (made != case[1] * 100) std.debug.print("{d} direct writes, not {d}: {s}\n", .{ made, case[1] * 100, case[0] });
    return made == case[1] * 100;
}

/// Scripts whose answer is what a page can tell of a reaction; each runs with
/// the direct writers and without them.
const reactions = [_]struct { []const u8, []const u8 }{
    // `this`, the values as they are then, and the write before the callback.
    .{
        "customElements.define('r-this', class extends HTMLElement { static observedAttributes = ['a']; attributeChangedCallback(...c) { log.push(this === e, this.getAttribute('a'), c.length, c[3]); } }); const e = document.createElement('r-this'); e.setAttribute('a', '1'); log.push('after'); told()",
        "true 1 4  after",
    },
    // A write from inside the callback has its own reaction, at once.
    .{
        "customElements.define('r-nested', class extends HTMLElement { static observedAttributes = ['a', 'b']; attributeChangedCallback(n, o, v) { log.push('>' + n + v); if (n === 'a') this.setAttribute('b', v + v); log.push('<' + n + v); } }); const e = document.createElement('r-nested'); e.setAttribute('a', '1'); e.setAttribute('a', '2'); told()",
        ">a1 >b11 <b11 <a1 >a2 >b22 <b22 <a2",
    },
    // It writes the attribute it is told of, to a depth.
    .{
        "customElements.define('r-deep', class extends HTMLElement { static observedAttributes = ['a']; attributeChangedCallback(n, o, v) { if (v < 5) this.setAttribute('a', +v + 1); log.push(o + '>' + v); } }); const e = document.createElement('r-deep'); e.setAttribute('a', '1'); told() + ' ' + e.getAttribute('a')",
        "4>5 3>4 2>3 1>2 null>1 5",
    },
    // What it throws is reported, and the write's caller goes on.
    .{
        "onerror = (m, f, l, c, error) => { log.push('reported', error.message); return true; }; customElements.define('r-throws', class extends HTMLElement { static observedAttributes = ['a']; attributeChangedCallback(n, o, v) { throw new Error(v); } }); const e = document.createElement('r-throws'); e.setAttribute('a', '1'); log.push('after', e.getAttribute('a')); onerror = null; told()",
        "reported 1 after 1",
    },
    // A callback that takes the attribute away, moves the element, and drops
    // everything that names it.
    .{
        "customElements.define('r-goes', class extends HTMLElement { static observedAttributes = ['a']; connectedCallback() { log.push('in'); } disconnectedCallback() { log.push('out'); } attributeChangedCallback(n, o, v) { log.push(o + '>' + v); if (v === null) return; this.removeAttribute('a'); this.remove(); document.body.appendChild(this); this.remove(); } }); (() => document.body.appendChild(document.createElement('r-goes')))().setAttribute('a', '1'); told()",
        "in null>1 1>null out in out",
    },
    // A name in capitals is the observed one, and one in a namespace has the
    // observed local name.
    .{
        "customElements.define('r-names', class extends HTMLElement { static observedAttributes = ['a']; attributeChangedCallback(...c) { log.push(c.join('/')); } }); const e = document.createElement('r-names'); e.setAttribute('A', '1'); e.setAttributeNS('urn:x', 'p:a', '2'); e.setAttribute('b', '3'); told()",
        "a//1/ a//2/urn:x",
    },
    // An algorithm's step that changes an attribute - a dialog that is shown,
    // a setter whose value is too long for the direct way - has its reaction
    // where that algorithm's go: once its method returns.
    .{
        "customElements.define('r-dialog', class extends HTMLDialogElement { static observedAttributes = ['open']; attributeChangedCallback(n, o, v) { log.push(o + '>' + v); } }, { extends: 'dialog' }); const e = document.body.appendChild(document.createElement('dialog', { is: 'r-dialog' })); e.show(); log.push('shown'); e.close(); log.push('closed'); told()",
        "null> shown >null closed",
    },
    .{
        "customElements.define('r-long', class extends HTMLElement { static observedAttributes = ['class', 'title', 'hidden']; attributeChangedCallback(n, o, v) { log.push(n, v === null ? 'gone' : v.length); } }); const e = document.createElement('r-long'); e.className = 'c'.repeat(600); log.push('class'); e.title = 't'.repeat(700); log.push('title'); e.hidden = true; e.hidden = false; log.push('hidden'); told()",
        "class 600 class title 700 title hidden 0 hidden gone hidden",
    },
    // An observer of mutations hears of it too, after the callback.
    .{
        "customElements.define('r-seen', class extends HTMLElement { static observedAttributes = ['a']; attributeChangedCallback(n, o, v) { log.push(v); } }); const e = document.createElement('r-seen'); const m = new MutationObserver(() => {}); m.observe(e, { attributes: true, attributeOldValue: true }); e.setAttribute('a', '1'); e.setAttribute('a', '2'); log.push(m.takeRecords().map((r) => r.oldValue + r.attributeName).join()); told()",
        "1 2 nulla,1a",
    },
    // An element whose upgrade failed, and one not yet defined, hear nothing.
    .{
        "onerror = () => true; const early = document.body.appendChild(document.createElement('r-late')); early.setAttribute('a', '1'); customElements.define('r-late', class extends HTMLElement { static observedAttributes = ['a']; attributeChangedCallback(n, o, v) { log.push(o + '>' + v); } }); early.setAttribute('a', '2'); const bad = document.body.appendChild(document.createElement('r-bad')); customElements.define('r-bad', class extends HTMLElement { static observedAttributes = ['a']; constructor() { super(); throw 1; } attributeChangedCallback() { log.push('never'); } }); bad.setAttribute('a', '1'); onerror = null; told()",
        "null>1 1>2",
    },
};

test "evt657 r14: what a page can tell of an attribute's reaction is the same by the direct path and by the general one" {
    for ([_]bool{ true, false }) |direct| {
        const how = dom.node_steps.overrideDirectForTest(direct);
        defer how.restore();
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(page_start);
        for (reactions) |case| {
            errdefer std.debug.print("direct: {}\n", .{direct});
            var source: [2048]u8 = undefined;
            try fixture.expectOk(try std.fmt.bufPrint(&source, "(() => {{ const got = (0, eval)({f}), want = {f}; return got === want ? 'ok' : got; }})()", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) }));
        }
    }
}

const two_documents =
    \\globalThis.docs = [0, 1].map(() => document.body.appendChild(document.createElement('iframe')).contentDocument);
    \\globalThis.heard = [[], []];
    \\globalThis.seeds = [20261223, 20261223];
    \\globalThis.pick = (at, n) => { seeds[at] = (Math.imul(seeds[at], 1103515245) + 12345) & 0x7fffffff; return (seeds[at] >> 8) % n; };
    \\globalThis.names = ['a', 'b', 'class', 'title', 'data-x', 'id', 'hidden', 'A'];
    \\globalThis.values = ['', '1', 'a b', '\u00e9', 'v'.repeat(40), 'v'.repeat(300)];
    \\globalThis.write = (at, e, depth) => {
    \\  const n = names[pick(at, names.length)], v = values[pick(at, values.length)], what = pick(at, 12);
    \\  heard[at].push('(' + what);
    \\  if (what < 5) e.setAttribute(n, v); else if (what < 7) e.removeAttribute(n); else if (what < 8) e.className = v; else if (what < 9) e.title = v;
    \\  else if (what < 10) e.toggleAttribute(n); else if (what < 11) { if (v && !v.includes(' ')) e.classList.toggle(v); } else if (e.parentNode) { const p = e.parentNode; e.remove(); p.prepend(e); }
    \\  heard[at].push(')');
    \\};
    \\globalThis.all = docs.map((d, at) => {
    \\  const define = (name, observedAttributes) => d.defaultView.customElements.define(name, class extends d.defaultView.HTMLElement {
    \\    static observedAttributes = observedAttributes;
    \\    connectedCallback() { heard[at].push('in'); }
    \\    attributeChangedCallback(...c) { heard[at].push(c.join('/')); if (this.depth < 3 && pick(at, 4) === 0) { this.depth++; write(at, pick(at, 2) ? this : all[at][pick(at, all[at].length)], this.depth); this.depth--; } }
    \\  });
    \\  define('x-some', ['a', 'class', 'data-x']); define('x-none', []); define('x-most', names);
    \\  return Array.from({ length: 12 }, (_, i) => Object.assign(d.body.appendChild(d.createElement(['x-some', 'x-none', 'x-most', 'i'][i % 4])), { depth: 0 }));
    \\});
    \\globalThis.change = (at, steps) => { for (let i = 0; i < steps; i++) write(at, all[at][pick(at, all[at].length)], 0); };
    \\globalThis.read = (at) => [docs[at].body.innerHTML, heard[at].splice(0).join(' ')];
    \\'ok'
;

test "evt657 r14: what thousands of changes of custom elements' attributes leave, and tell, is what the general path does" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(two_documents);
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    for (0..40) |round| {
        try fixture.expectOk("change(0, 100); 'ok'");
        {
            const generic = dom.node_steps.overrideDirectForTest(false);
            defer generic.restore();
            try fixture.expectOk("change(1, 100); 'ok'");
        }
        try fixture.expectOk("(() => { const [a, b] = [read(0), read(1)]; for (const i of [0, 1]) if (a[i] !== b[i]) { let at = 0; while (a[i][at] === b[i][at]) at++; return i + ': ' + a[i].slice(Math.max(0, at - 80), at + 80) + ' FOR ' + b[i].slice(Math.max(0, at - 80), at + 80); } return 'ok'; })()");
        if (round % 20 == 19) try fixture.collect();
    }
    if (counts) try testing.expect(try fixture.counter("direct_writes") - before > 2500);
}
