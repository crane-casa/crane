//! Lane evt657 round 17 (GitHub #947): what answers a call with an array of objects - `event.composedPath()`,
//! `observer.takeRecords()` - a call that has nothing to do - `signal.throwIfAborted()` - and the older way to make an event -
//! `document.createEvent()`, `event.initEvent()` - as direct members; and an event handler set, `el.onclick = f`, which one
//! function of the binding does for every such attribute.
//!
//! The array was made by the generic callback, from a list of values, each a handle of its own: 1,300 of the 2,400
//! instructions of a composedPath() that answers with nothing. A direct member says which objects, and the binding gives V8
//! their wrappers in one piece (dom.CallObjects).
//!
//! The first test counts the bracketed calls; the others hold what a page is given to what the generic callback gives, with
//! the records of an observer that are taken twice, a path through closed and open shadow trees, and lists longer than the
//! direct member's room.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.ev = new Event('ping', { bubbles: true, composed: true });
    \\// The first of a kind in a realm, and its constructor, are made the general way.
    \\globalThis.made = document.createEvent('Event'); document.createEvent('MouseEvents') instanceof MouseEvent;
    \\globalThis.signal = new AbortController().signal;
    \\globalThis.f = () => {};
    \\globalThis.setterOf = (type, name) => Object.getOwnPropertyDescriptor(type.prototype, name).set;
    \\globalThis.watch = new MutationObserver(() => {});
    \\watch.observe(el, { attributes: true, childList: true, subtree: true, attributeOldValue: true });
    \\globalThis.nameOf = (t) => t === window ? 'window' : t === document ? 'document' : t instanceof ShadowRoot ? 'root:' + t.mode : t.localName + (t.id ? '#' + t.id : '');
    \\'ok'
;

/// Statements with one call each that no bracket is needed for.
const direct = [_][]const u8{
    "if (ev.composedPath().length === 0) k++;",
    "signal.throwIfAborted(); k++;",
    "if (document.createEvent('Event').type === '') k++;",
    "if (document.createEvent('MouseEvents') instanceof MouseEvent) k++;",
    "made.initEvent('ping', true, i % 2 === 0); if (made.bubbles && made.cancelable === (i % 2 === 0)) k++;",
    "made.initEvent('pong'); if (made.type === 'pong' && !made.bubbles) k++;",
    "if (watch.takeRecords().length === 0) k++;",
    "el.onclick = f; el.onclick = null; k++;",
    "document.onclick = f; document.onclick = 'none'; k++;",
    "window.onresize = f; window.onresize = undefined; k++;",
    "signal.onabort = f; signal.onabort = null; k++;",
    "el.id = 'r' + i; { const [r, ...none] = watch.takeRecords(); if (r instanceof MutationRecord && none.length === 0 && watch.takeRecords().length === 0) k++; }",
};

test "evt657 r17: a list of objects, a new event and nothing are the answers of direct calls" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (direct) |body| {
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
    // A new array at every call, of the realm of the function.
    .{ "const a = ev.composedPath(), b = ev.composedPath(); [a !== b, Array.isArray(a), Object.getPrototypeOf(a) === Array.prototype, Object.isExtensible(a)].join()", "true,true,true,true" },
    .{ "const other = document.body.appendChild(document.createElement('iframe')).contentWindow; const a = other.Event.prototype.composedPath.call(ev); const said = [a instanceof other.Array, a instanceof Array].join(); other.frameElement.remove(); said", "true,false" },
    // While it is dispatched, from the target outwards, and nothing after.
    .{ "let path; const hear = (e) => { path = e.composedPath().map(nameOf); }; el.addEventListener('ping', hear); span.dispatchEvent(ev); el.removeEventListener('ping', hear); path.join(' ') + ' | ' + ev.composedPath().length", "span div#a body html document window | 0" },
    // Out of a closed tree nobody sees it, and in it everybody sees all.
    .{
        \\const host = document.createElement('p'), root = host.attachShadow({ mode: 'closed' }), inner = root.appendChild(document.createElement('section'));
        \\const open = inner.attachShadow({ mode: 'open' }), deep = open.appendChild(document.createElement('i'));
        \\el.append(host); const seen = [];
        \\for (const at of [deep, inner, host, window]) at.addEventListener('ping', (e) => seen.push(e.composedPath().map(nameOf).join(' ')), { once: true });
        \\deep.dispatchEvent(new Event('ping', { bubbles: true, composed: true })); host.remove(); seen.join(' | ')
        ,
        "i root:open section root:closed p div#a body html document window | i root:open section root:closed p div#a body html document window | p div#a body html document window | p div#a body html document window",
    },
    // Longer than the room of a direct answer.
    .{ "let at = el; for (let i = 0; i < 30; i++) at = at.appendChild(document.createElement('i')); let path; at.addEventListener('ping', (e) => { path = e.composedPath(); }); at.dispatchEvent(new Event('ping', { bubbles: true })); el.lastChild.remove(); [path.length, path[0] === at, path.at(-1) === window].join()", "35,true,true" },
    // Records are taken once, in order, however many; and none is delivered then.
    .{ "watch.takeRecords(); for (let i = 0; i < 40; i++) el.id = 'q' + i; const r = watch.takeRecords(); [r.length, r[0].oldValue !== r[1].oldValue, r[39].oldValue, r[0].target === el, r[0] instanceof MutationRecord, watch.takeRecords().length].join()", "40,true,q38,true,true,0" },
    // An observer that nobody lists any more keeps what is in its queue until it is taken.
    .{ "const o = new MutationObserver(() => {}); o.observe(span, { attributes: true }); span.title = 'x'; const first = o.takeRecords(); o.disconnect(); [first.length, first[0].attributeName, o.takeRecords().length].join()", "1,title,0" },
    // A record that is kept is whole after its observer is gone.
    .{ "let record; { const o = new MutationObserver(() => {}); o.observe(el, { childList: true }); el.append(inner); [record] = o.takeRecords(); } inner.remove(); [record.addedNodes[0] === inner, record.previousSibling && record.previousSibling.localName].join()", "true,b" },
    // createEvent()'s names, in any case, and what is none.
    .{ "['Event', 'EVENTS', 'htmlevents', 'SVGEvents', 'UIEvent', 'mouseevents', 'KeyboardEvent', 'CustomEvent', 'focusevent'].map((n) => document.createEvent(n).constructor.name).join()", "Event,Event,Event,Event,UIEvent,MouseEvent,KeyboardEvent,CustomEvent,FocusEvent" },
    .{ "throwsIn(DOMException, () => document.createEvent('none')) + throwsIn(DOMException, () => document.createEvent('')) + throwsIn(TypeError, () => document.createEvent()) || 'thrown'", "thrown" },
    // An event is no event to send before it is initialized, and is a new one each time it is.
    .{ "const e = document.createEvent('Event'); let said; try { el.dispatchEvent(e); said = 'sent'; } catch (x) { said = x.name; } e.initEvent('ping', true, true); [said, el.dispatchEvent(e), e.type, e.target === el, e.isTrusted].join()", "InvalidStateError,true,ping,true,false" },
    .{ "const e = document.createEvent('Event'); e.initEvent('ping', true, true); el.addEventListener('ping', () => e.preventDefault(), { once: true }); const sent = el.dispatchEvent(e); const was = e.defaultPrevented; e.initEvent('other', false, false); [sent, was, e.type, e.target, e.bubbles, e.cancelable, e.defaultPrevented].join()", "false,true,other,,false,false,false" },
    .{ "const e = document.createEvent('Event'); e.initEvent('ping', true, true); let said; el.addEventListener('ping', () => { e.initEvent('x'); said = e.type + e.bubbles; }, { once: true }); el.dispatchEvent(e); said", "pingtrue" },
    // Its arguments are converted, and a type may be of any length and the event's own.
    .{ "const e = document.createEvent('Event'); e.initEvent('ping', 1, 'x'); const a = [e.bubbles, e.cancelable]; e.initEvent('ping', undefined, null); [...a, e.bubbles, e.cancelable, throwsIn(TypeError, () => e.initEvent()) || 'thrown'].join()", "true,true,false,false,thrown" },
    .{ "const e = document.createEvent('Event'), long = 'a-type-that-is-longer-than-an-event-has-room-for-in-its-own-place'; e.initEvent(long); e.initEvent(e.type + '!'); const a = e.type === long + '!'; e.initEvent('short'); e.initEvent(e.type); a + e.type", "trueshort" },
    // A handler is an object, callable or not, or null.
    .{ "const t = document.createElement('div'), said = []; for (const v of [f, 5, {}, 'x', null, undefined, Symbol()]) { t.onclick = v; said.push(typeof t.onclick + (t.onclick === v)); } said.join()", "functiontrue,objectfalse,objecttrue,objectfalse,objecttrue,objectfalse,objectfalse" },
    // It keeps its place among the listeners until it is null, and is then the last.
    .{ "const t = document.createElement('div'), said = [], say = (x) => () => said.push(x), send = () => t.dispatchEvent(new Event('click')); t.addEventListener('click', say('a')); t.onclick = say('b'); t.addEventListener('click', say('c')); t.onclick = say('d'); send(); t.onclick = null; send(); t.onclick = say('e'); send(); said.join('')", "adcacace" },
    // In place of the content attribute's, and of its Window for a body's.
    .{ "const t = document.createElement('div'); t.setAttribute('onclick', 'globalThis.hit = 1'); t.click(); const a = hit; t.onclick = () => { globalThis.hit = 2; }; t.click(); [a, hit].join()", "1,2" },
    .{ "document.body.onload = f; const a = window.onload === f; document.body.onload = null; const b = window.onload; document.body.onclick = f; const c = window.onclick; document.body.onclick = null; [a, b, c].join()", "true,," },
    // Kept by its target alone.
    .{ "const t = document.createElement('div'); (() => { const big = new Array(1000).fill(7); t.onclick = () => { globalThis.hit = big.length; }; })(); let junk; for (let i = 0; i < 300; i++) junk = new Array(100000).fill(i); t.click(); String(hit)", "1000" },
    // Of another object than the attribute's.
    .{ "[[HTMLElement, 'onclick', document], [HTMLElement, 'onclick', {}], [HTMLElement, 'onclick', undefined], [Document, 'onclick', el], [AbortSignal, 'onabort', el], [HTMLBodyElement, 'onhashchange', el]].map(([type, name, on]) => throwsIn(TypeError, () => setterOf(type, name).call(on, f))).join('') || 'thrown'", "thrown" },
    .{ "String(setterOf(HTMLElement, 'onmouseenter').call({}, f))", "undefined" },
    // Other receivers, and an aborted signal's own reason.
    .{ "[Event.prototype.composedPath, Event.prototype.initEvent, MutationObserver.prototype.takeRecords, AbortSignal.prototype.throwIfAborted].map((f) => throwsIn(TypeError, () => f.call(document, 'x')) + throwsIn(TypeError, () => f.call(undefined, 'x'))).join('') || 'thrown'", "thrown" },
    .{ "const reason = {}; try { AbortSignal.abort(reason).throwIfAborted(); 'no'; } catch (e) { String(e === reason); }", "true" },
};

test "evt657 r17: the arrays that a direct call answers with are those of the generic callback" {
    for ([_]bool{ true, false }) |by_direct| {
        const how = dom.node_steps.overrideDirectForTest(by_direct);
        defer how.restore();
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(page_start);
        for (answers) |case| {
            errdefer std.debug.print("direct: {}, {s}\n", .{ by_direct, case[0] });
            var source: [2400]u8 = undefined;
            try fixture.expectOk(try std.fmt.bufPrint(&source, "{{ const got = eval({f}); got === {f} ? 'ok' : String(got) }}", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) }));
        }
    }
}

test "evt657 r17: records are taken whole when every wrapper made for them starts a collection" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk(
        \\(() => {
        \\  let held;
        \\  for (let round = 0; round < 40; round++) {
        \\    for (let i = 0; i < 200; i++) { const n = document.createElement('i'); n.textContent = round + ':' + i; el.append(n); n.remove(); }
        \\    held = new Array(20000).fill(round);
        \\    const records = watch.takeRecords();
        \\    if (records.length !== 400) return 'length ' + records.length;
        \\    for (let i = 0; i < 200; i++) {
        \\      const added = records[2 * i].addedNodes[0], removed = records[2 * i + 1].removedNodes[0];
        \\      if (added !== removed || added.textContent !== round + ':' + i) return round + ':' + i;
        \\    }
        \\  }
        \\  return 'ok';
        \\})()
    );
}
