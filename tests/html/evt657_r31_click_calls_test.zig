//! Lane evt657 round 31 (GitHub #947): `element.click()` makes its event itself, and is a direct member.
//!
//! HTML's click() fires a synthetic pointer event, of whose sixty attributes a page can tell all but six from those of an
//! empty PointerEventInit. It was made by the interface's constructor, from a dictionary of 600 bytes made for the call: one
//! in seven of the instructions of a click that is heard, twice what its dispatch took. It begins as the heap gives it now,
//! zero, and what is not zero is written (dom.event_construction.newSyntheticPointerEvent). And the binding calls the method
//! with its element at hand, in a bracket the method opens (engines/v8 direct_members.zig `answerActivation`).
//!
//! The first test counts the calls. The second holds what a page is given to what the generic callback gives, and the event to
//! one that the page makes; the third clicks in a frame, and in documents that have no window.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.hits = 0;
    \\globalThis.loud = document.body.appendChild(document.createElement('b')); loud.addEventListener('click', () => { hits++; });
    \\globalThis.button = document.body.appendChild(document.createElement('button')); button.type = 'button';
    \\globalThis.box = document.body.appendChild(document.createElement('input')); box.type = 'checkbox';
    \\globalThis.attributes = (type) => { const names = []; for (let t = type.prototype; t && t !== Event.prototype; t = Object.getPrototypeOf(t)) names.push(...Object.keys(t).filter((k) => typeof Object.getOwnPropertyDescriptor(t, k).get === 'function')); return names; };
    \\'ok'
;

const direct = [_][]const u8{
    "loud.click(); if (hits > 0) { hits = 0; k++; }",
    "button.click(); k++;",
    "box.click(); if (box.checked === (i % 2 === 0)) k++;",
    "document.createElement('i').click(); k++;",
};

test "evt657 r31: a click is a direct call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (direct) |body| {
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        const called = try fixture.counter("direct_member_calls") - before;
        if (called < 100) std.debug.print("{d} direct calls: {s}\n", .{ called, body });
        failed = failed or called < 100;
    }
    try testing.expect(!failed);
}

const answers = [_]struct { []const u8, []const u8 }{
    // Its event is what `new PointerEvent('click', { bubbles, cancelable, composed, view, pointerId: -1 })` is, to every
    // attribute: no pointer made it (Pointer Events 4, 3.3.12.1; GitHub #998).
    .{
        \\let e; loud.addEventListener('click', (x) => { e = x; }, { once: true }); loud.click();
        \\const own = new PointerEvent('click', { bubbles: true, cancelable: true, composed: true, view: window, pointerId: -1 });
        \\const differs = [...attributes(PointerEvent), 'type', 'bubbles', 'cancelable', 'composed', 'defaultPrevented', 'returnValue', 'cancelBubble', 'isTrusted', 'eventPhase'].filter((k) => !Object.is(e[k], own[k]) && k !== 'offsetX' && k !== 'offsetY' && k !== 'layerX' && k !== 'layerY');
        \\[Object.getPrototypeOf(e) === PointerEvent.prototype, differs.join('+'), attributes(PointerEvent).length > 30, e.view === window, e.target === loud, e.getModifierState('Shift'), e.timeStamp > 0 && e.timeStamp <= own.timeStamp].join()
        ,
        "true,,true,true,true,false,true",
    },
    .{ "document.documentElement.style.height = '9000px'; window.scrollTo(0, 50); let e; loud.addEventListener('click', (x) => { e = x; }, { once: true }); loud.click(); const own = new PointerEvent('click', { view: window }); const said = [e.pageX === own.pageX, e.pageY === own.pageY, e.clientX, e.clientY]; window.scrollTo(0, 0); document.documentElement.style.height = ''; said.join()", "true,true,0,0" },
    .{ "let e; loud.addEventListener('click', (x) => { e = x; x.preventDefault(); }, { once: true }); const said = [loud.click(), loud.click.length, e.defaultPrevented, e.eventPhase, e.currentTarget]; said.join()", ",0,true,0," },
    // What it activates.
    .{ "box.checked = false; const log = []; box.oninput = () => log.push('input'); box.onchange = () => log.push('change'); box.onclick = () => log.push('click:' + box.checked); box.click(); box.onclick = (x) => { log.push(box.checked); x.preventDefault(); }; box.click(); box.oninput = box.onchange = box.onclick = null; [box.checked, ...log].join()", "true,click:true,input,change,false" },
    .{ "const d = document.body.appendChild(document.createElement('details')), s = d.appendChild(document.createElement('summary')); s.click(); const open = d.open; s.click(); const shut = d.open; d.remove(); [open, shut].join()", "true,false" },
    .{ "const l = document.body.appendChild(document.createElement('label')), i = l.appendChild(document.createElement('input')); i.type = 'checkbox'; const log = []; l.onclick = (x) => log.push(x.target.localName); l.click(); const said = [i.checked, ...log]; l.remove(); said.join()", "true,label,input" },
    .{ "const f = document.body.appendChild(document.createElement('form')), b = f.appendChild(document.createElement('button')); let sent = 0; f.onsubmit = (x) => { sent++; x.preventDefault(); }; b.click(); b.disabled = true; b.click(); f.remove(); sent", "1" },
    // Nothing for a control that is disabled, by its own attribute or a fieldset's, and nothing for a click inside its click.
    .{ "let n = 0; button.onclick = () => { n++; button.click(); }; button.click(); const once = n; button.disabled = true; button.click(); button.disabled = false; button.onclick = null; [once, n].join()", "1,1" },
    .{ "const s = document.body.appendChild(document.createElement('fieldset')), b = s.appendChild(document.createElement('button')); b.type = 'button'; let n = 0; b.onclick = () => n++; b.click(); s.disabled = true; b.click(); s.remove(); n", "1" },
    .{ "let n = 0; loud.addEventListener('click', () => { n++; throw new Error('mine'); }, { once: true }); window.addEventListener('error', (x) => x.preventDefault(), { once: true }); loud.click(); loud.click(); n", "1" },
    // The element goes during it.
    .{ "const e = document.body.appendChild(document.createElement('u')); let n = 0; e.onclick = () => { n++; e.remove(); document.body.replaceChildren(...document.body.childNodes); }; e.click(); e.click(); [n, e.isConnected].join()", "2,false" },
    // Another receiver.
    .{ "[null, undefined, {}, document, window, document.createElementNS('x', 'y'), new Text('t')].map((t) => throwsIn(TypeError, () => HTMLElement.prototype.click.call(t))).join('') || 'thrown'", "thrown" },
    .{ "let n = 0; const e = document.createElement('i'); e.onclick = () => n++; HTMLElement.prototype.click.call(e, 1, 2); Reflect.apply(e.click, e, []); n", "2" },
};

test "evt657 r31: a click does what the generic callback's does" {
    for ([_]bool{ true, false }) |by_direct| {
        const how = dom.node_steps.overrideDirectForTest(by_direct);
        defer how.restore();
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(page_start);
        for (answers) |case| {
            errdefer std.debug.print("direct: {}, {s}\n", .{ by_direct, case[0] });
            var source: [3600]u8 = undefined;
            try fixture.expectOk(try std.fmt.bufPrint(&source, "{{ const got = String(eval({f})); got === {f} ? 'ok' : got }}", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) }));
        }
    }
}

test "evt657 r31: a click's event is of its element's realm, and its view is its document's window" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk(
        \\(() => {
        \\  const wrong = [], say = (what, ok) => { if (!ok) wrong.push(what); };
        \\  const heard = (e) => { let got; e.addEventListener('click', (x) => { got = x; }, { once: true }); e.click(); return got; };
        \\  const frame = document.body.appendChild(document.createElement('iframe')), w = frame.contentWindow, d = w.document;
        \\  const inside = d.body.appendChild(d.createElement('i'));
        \\  let e = heard(inside);
        \\  say('the frame\'s event', e instanceof w.PointerEvent && !(e instanceof PointerEvent) && e.view === w && e.target === inside);
        \\  // An element that came from the frame: its realm is the frame's still, its document the page's.
        \\  document.body.append(inside); e = heard(inside);
        \\  say('one that moved', e instanceof w.PointerEvent && e.view === window && e.bubbles && e.type === 'click');
        \\  const moved = d.body.appendChild(document.createElement('i')); e = heard(moved);
        \\  say('one that moved there', e instanceof PointerEvent && e.view === w);
        \\  // A document that is shown nowhere has no window.
        \\  const other = document.implementation.createHTMLDocument(''), alone = other.body.appendChild(other.createElement('i')); e = heard(alone);
        \\  say('no window', e instanceof PointerEvent && e.view === null && e.pageX === 0 && e.width === 1);
        \\  frame.remove(); inside.remove(); e = heard(inside);
        \\  say('of a frame that is gone', e === undefined || e.target === inside);
        \\  return wrong.join('; ') || 'ok';
        \\})()
    );
}
