//! Lane evt657 round 40 (GitHub #947): click() asks only what it does not know.
//!
//! It asked an element that is no form control for its custom element data to learn that it is none, the renderer twice for a
//! scroll position that is the origin on nearly every page, by three look-ups each, and its node document by the way the attribute
//! goes: 500 of the 11,200 instructions of a new element with a listener that is clicked, where Chrome 160 takes 9,300.
//!
//! The first test counts instructions beside those of an event of a page's own, sent to the same element, which does much more: the
//! page makes it, with its dictionary. A click was 19 in a hundred of that and became 17 (in the Debug build of a test); the bound is
//! a quarter, for what the page's own event takes falls too. The others hold click() to what a page may see of it.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

const calls = 2000;

/// The instructions of `body`, run `calls` times in the page, least of three.
fn costOf(fixture: *Fixture, comptime body: []const u8) !u64 {
    const source = std.fmt.comptimePrint("(() => {{ const el = document.createElement('b'), view = window; for (let i = 0; i < {d}; i++) {{ {s} }} return 'ok'; }})()", .{ calls, body });
    try fixture.expectOk(source);
    var least: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        var counter = try instruction_count.Counter.start();
        defer counter.deinit();
        try fixture.expectOk(source);
        least = @min(least, counter.read() / calls);
    }
    return least;
}

test "evt657 r40: click() takes less than a quarter of what the event of a page's own that does the same takes" {
    // What ThreadSanitizer does at each load and store of Crane's own code stands in both counts: a ratio of theirs says nothing.
    if (builtin.sanitize_thread) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    const clicked = try costOf(&fixture, "el.click();");
    const sent = try costOf(&fixture, "el.dispatchEvent(new PointerEvent('click', { bubbles: true, cancelable: true, composed: true, view }));");
    errdefer std.debug.print("click(): {d} instructions, a page's own event: {d}\n", .{ clicked, sent });
    try testing.expect(clicked * 100 < sent * 25);
}

const answers = [_]struct { []const u8, []const u8 }{
    .{ "heard(document.createElement('b'), (e) => [e.type, e.constructor.name, e.bubbles, e.cancelable, e.composed, e.isTrusted, e.detail, e.view === window, e.width, e.height, e.pointerType, e.pointerId])", "click,PointerEvent,true,true,true,false,0,true,1,1,,-1" },
    .{ "heard(document.createElement('b'), (e) => [e.screenX, e.screenY, e.clientX, e.clientY, e.x, e.y, e.pageX, e.pageY, e.offsetX, e.offsetY, e.layerX, e.layerY, e.movementX, e.button, e.buttons])", "0,0,0,0,0,0,0,0,0,0,0,0,0,0,0" },
    // A document that no window shows, a frame's, and the wrong realm's window kept as its own.
    .{ "heard(new DOMParser().parseFromString('<b>', 'text/html').querySelector('b'), (e) => e.view)", "" },
    .{ "const w = document.body.appendChild(document.createElement('iframe')).contentWindow; heard(w.document.createElement('b'), (e) => [e.view === w, e instanceof w.PointerEvent])", "true,true" },
    // A disabled control is not clicked, and one in a disabled fieldset; another element's attribute says nothing.
    .{ "['button', 'input', 'select', 'textarea', 'b', 'fieldset', 'option', 'label'].filter((name) => { const e = document.createElement(name); e.setAttribute('disabled', ''); return heard(e, () => 1) === 1; }).join()", "b,fieldset,option,label" },
    .{ "const f = document.createElement('fieldset'), i = f.appendChild(document.createElement('input')); const before = heard(i, () => 1); f.disabled = true; [before, heard(i, () => 2)]", "1," },
    // So is a form-associated custom element, once it is one.
    .{ "class Control extends HTMLElement { static formAssociated = true; } const early = document.createElement('r40-control'); early.setAttribute('disabled', ''); const before = heard(early, () => 1); customElements.define('r40-control', Control); customElements.upgrade(early); [before, heard(early, () => 2), heard(new Control(), () => 3)]", "1,,3" },
    .{ "class Plain extends HTMLElement {} customElements.define('r40-plain', Plain); const e = new Plain(); e.setAttribute('disabled', ''); heard(e, () => 1)", "1" },
    // One click at a time, and the next one again: after a listener that threw, too, and with the element gone from its place.
    .{ "const e = document.createElement('b'); let n = 0; e.addEventListener('click', () => { n++; e.click(); }); e.click(); e.click(); n", "2" },
    .{ "const e = document.body.appendChild(document.createElement('b')); let n = 0; e.addEventListener('click', () => { n++; e.remove(); }); e.click(); e.click(); n", "2" },
    .{ "const a = document.createElement('b'), b = document.createElement('b'), seen = []; a.addEventListener('click', () => { seen.push('a'); b.click(); }); b.addEventListener('click', () => { seen.push('b'); a.click(); }); a.click(); b.click(); seen.join('')", "abba" },
    // Its activation behaviour, and what stops it.
    .{ "const box = document.createElement('input'); box.type = 'checkbox'; box.click(); const on = box.checked; box.addEventListener('click', (e) => e.preventDefault()); box.click(); [on, box.checked]", "true,true" },
    .{ "const l = document.createElement('label'), box = l.appendChild(document.createElement('input')), inner = l.appendChild(document.createElement('b')); box.type = 'checkbox'; document.body.append(l); inner.click(); const on = box.checked; l.remove(); on", "true" },
};

test "evt657 r40: what a page sees of click()" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.heard = (target, read) => { let got; const f = (e) => { got = read(e); }; target.addEventListener('click', f); target.click(); target.removeEventListener('click', f); return got; }; 'ok'");
    var failed = false;
    for (answers) |case| {
        var source: [3600]u8 = undefined;
        fixture.expectOk(try std.fmt.bufPrint(&source, "{{ const got = String(eval({f}) ?? ''); got === {f} ? 'ok' : got }}", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) })) catch |err| {
            std.debug.print("{s}: {t}\n", .{ case[0], err });
            failed = true;
        };
    }
    try testing.expect(!failed);
}

test "evt657 r40: a click on a page that is scrolled is where the page is at the viewport's origin" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\  const tall = document.body.appendChild(document.createElement('div'));
        \\  tall.style.width = tall.style.height = '9000px';
        \\  const where = [];
        \\  const e = document.body.appendChild(document.createElement('b'));
        \\  e.addEventListener('click', (x) => where.push([x.clientX, x.clientY, x.pageX - scrollX, x.pageY - scrollY, x.layerX - scrollX, x.layerY - scrollY].join()));
        \\  const moved = [];
        \\  for (const [x, y] of [[0, 0], [0, 700], [300, 0], [30, 70], [0, 0]]) { scrollTo(x, y); moved.push([scrollX, scrollY].join()); e.click(); }
        \\  const places = new Set(where);
        \\  places.size === 1 && places.has('0,0,0,0,0,0') && moved[1] === '0,700' && moved[2] === '300,0' && moved[3] === '30,70' ? 'ok' : JSON.stringify([where, moved]);
        \\}
    );
}
