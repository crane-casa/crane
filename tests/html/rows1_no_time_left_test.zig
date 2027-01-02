//! Transitions of which nothing is left. One that is turned round at the moment at which its curve was beyond its end goes back with the whole of its time, and turned round again at the
//! same moment it has none: its reversing shortening factor is 0 (CSS Transitions 1 3), it is over as it begins, and the next frame has its events. So it is with every property, on a
//! pseudo-element, and whatever becomes of its element in that frame; and with times that are no number in milliseconds. A transition is made without what only a script sees of it
//! (GitHub #1543), in which such a one was not thought of (GitHub #2639).
//!
//! What is expected is what Crane said before that. The values, and how many run, are those of Chrome 160, Firefox 162 and Safari 27.3 too, but for the last six rows, in which no two of them say
//! the same. Of a transition that another change ends in its frame Firefox and Safari send no event, and Chrome all of them, as of each other one that began.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const Page = helpers.Page;

fn until(page: Page, source: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    return error.NeverHappened;
}

const cases =
    \\CSS.registerProperty({ name: '--l', syntax: '<length>', inherits: false, initialValue: '0px' });
    \\document.head.insertAdjacentHTML('beforeend', `<style>.b::before { content: 'x'; margin-left: var(--m, 0px); transition: var(--t, none) } .skip { content-visibility: hidden }</style>`);
    \\const far = '1000s cubic-bezier(0, 2, 1, 2) -500s', back = '1000s linear', log = {}, e = {};
    \\function make(id, parent = document.body) {
    \\  const one = document.createElement('div'); one.textContent = 'x'; one.style.cssText = 'margin-left: 0px; color: rgb(0, 0, 0)'; parent.append(one); e[id] = one; log[id] = [];
    \\  for (const type of ['run', 'start', 'end', 'cancel']) one.addEventListener('transition' + type, (v) => { if (v.target === one) log[id].push(type + ' ' + v.elapsedTime + (id === 'handed' && v.animation ? ' ' + [v.animation.playState, v.animation.pending, v.animation.effect.getTiming().duration, v.animation.effect.getKeyframes().length].join('/') : '')) });
    \\  getComputedStyle(one).marginLeft; return one;
    \\}
    \\// Each of `list` is a transition and the value that it goes to, all in one frame.
    \\function turn(id, list, name = 'margin-left', one = make(id)) {
    \\  getComputedStyle(one).getPropertyValue(name);
    \\  log[id].push(list.map(([transition, to]) => { one.style.transition = name + ' ' + transition; one.style.setProperty(name, to); return getComputedStyle(one).getPropertyValue(name) + (asks ? '*' + one.getAnimations().length : '') }).join(' '));
    \\}
    \\const nothing = [[far, '100px'], [back, '0px'], [back, '100px']];
    \\if (alone) { turn('removed', nothing); e.removed.remove(); document.body.offsetHeight; } else {
    \\turn('length', nothing);
    \\turn('custom', nothing, '--l');
    \\turn('color', [[far, 'rgb(100, 0, 0)'], [back, 'rgb(0, 0, 0)'], [back, 'rgb(100, 0, 0)']], 'color');
    \\turn('steps', [['1000s step-start', '100px'], [back, '0px'], [back, '100px']]);
    \\turn('handed', nothing);
    \\turn('again', [...nothing, [back, '0px']]);
    \\turn('again and again', [...nothing, [back, '0px'], [back, '100px'], [back, '0px']]);
    \\turn('waits', [[far, '100px'], [back, '0px'], ['1000s linear 1000s', '100px']]);
    \\turn('before its time', [[far, '100px'], [back, '0px'], ['1000s linear -1s', '100px']]);
    \\turn('elsewhere', [...nothing, [back, '300px']]);
    \\turn('none', nothing); e.none.style.transition = 'none'; getComputedStyle(e.none).color;
    \\turn('none and elsewhere', nothing); e['none and elsewhere'].style.transition = 'none'; e['none and elsewhere'].style.marginLeft = '7px'; log['none and elsewhere'].push(getComputedStyle(e['none and elsewhere']).marginLeft);
    \\turn('hidden', nothing); e.hidden.style.display = 'none'; getComputedStyle(e.hidden).color;
    \\turn('hidden and shown', nothing); e['hidden and shown'].style.display = 'none'; getComputedStyle(e['hidden and shown']).color; e['hidden and shown'].style.display = ''; log['hidden and shown'].push(getComputedStyle(e['hidden and shown']).marginLeft);
    \\turn('moved', nothing); document.body.prepend(e.moved); log.moved.push(getComputedStyle(e.moved).marginLeft);
    \\{ const parent = document.createElement('div'); parent.className = 'skip'; document.body.append(parent); turn('skipped', nothing, 'margin-left', make('skipped', parent)); }
    \\{ const one = make('pseudo'); one.className = 'b'; const its = getComputedStyle(one, '::before'); its.marginLeft; log.pseudo.push(nothing.map(([t, to]) => { one.style.setProperty('--t', 'margin-left ' + t); one.style.setProperty('--m', to); return its.marginLeft + (asks ? '*' + one.getAnimations({ subtree: true }).length : '') }).join(' ')); }
    \\// Times that are no number in milliseconds.
    \\turn('endless', [['1e306s linear', '100px'], ['1e306s linear', '0px']]);
    \\turn('endless and before', [['1e306s linear -1e305s', '100px'], ['1e306s linear -1e305s', '0px']]);
    \\turn('without end', [['calc(infinity * 1s) linear', '100px'], ['calc(infinity * 1s) linear', '0px']]);
    \\turn('without end and before', [['calc(infinity * 1s) linear calc(-infinity * 1s)', '100px'], ['calc(infinity * 1s) linear calc(-1e308 * 1s)', '0px']]);
    \\turn('small', [['1e-320s linear', '100px'], ['1e-320s linear', '0px']]);
    \\turn('small with the rest before', [['1s linear -0.9999999999999999s', '100px'], ['1s linear -0.9999999999999999s', '0px']]);
    \\}
    \\globalThis.over = false;
    \\{ let n = 0; const go = () => { if (++n < 6) requestAnimationFrame(go); else setTimeout(() => { globalThis.said = Object.keys(log).map((id) => id + ': ' + log[id].join(', ') + '; ' + (e[id].isConnected ? getComputedStyle(e[id], id === 'pseudo' ? '::before' : null).getPropertyValue(id === 'custom' ? '--l' : id === 'color' ? 'color' : 'margin-left').replace(/^[^0]\d*\.\d+px$/, 'on its way') : 'gone') + (e[id].getAnimations({ subtree: true }).map((a) => ' ' + a.playState).join() || '|')).join('\n'); globalThis.over = true }) }; requestAnimationFrame(go); }
;

/// The values of each step, and with `*` how many animations the element has then; the events; what is there at last.
const expected =
    \\length: 162.5px*1 162.5px*1 100px*0, run 0, start 0, end 0; 100px|
    \\custom: 162.5px*1 162.5px*1 100px*0, run 0, start 0, end 0; 100px|
    \\color: rgb(163, 0, 0)*1 rgb(163, 0, 0)*1 rgb(100, 0, 0)*0, run 0, start 0, end 0; rgb(100, 0, 0)|
    \\steps: 100px*1 100px*1 100px*0; 100px|
    \\handed: 162.5px*1 162.5px*1 100px*0, run 0 finished/false/0/2, start 0 finished/false/0/2, end 0 finished/false/0/2; 100px|
    \\again: 162.5px*1 162.5px*1 100px*0 100px*1, run 0, start 0, end 0, run 0, start 0; on its way running
    \\again and again: 162.5px*1 162.5px*1 100px*0 100px*1 100px*0 100px*1, run 0, start 0, end 0, run 0, start 0; on its way running
    \\waits: 162.5px*1 162.5px*1 162.5px*1, run 0; on its way running
    \\before its time: 162.5px*1 162.5px*1 100px*0, run 0, start 0, end 0; 100px|
    \\elsewhere: 162.5px*1 162.5px*1 100px*0 100px*1, run 0, start 0, end 0, run 0, start 0; on its way running
    \\none: 162.5px*1 162.5px*1 100px*0, run 0, start 0, end 0; 100px|
    \\none and elsewhere: 162.5px*1 162.5px*1 100px*0, 7px, run 0, start 0, end 0; 7px|
    \\hidden: 162.5px*1 162.5px*1 100px*0, run 0, start 0, end 0; 100px|
    \\hidden and shown: 162.5px*1 162.5px*1 100px*0, 100px, run 0, start 0, end 0; 100px|
    \\moved: 162.5px*1 162.5px*1 100px*0, 100px, run 0, start 0, end 0; 100px|
    \\skipped: 162.5px*1 162.5px*1 100px*0; 100px|
    \\pseudo: 162.5px*1 162.5px*1 100px*0, run 0, start 0, end 0; 100px|
    \\endless: 0px*1 0px*0; 0px|
    \\endless and before: 0px*1 0px*0; 0px|
    \\without end: 0px*1 0px*0; 0px|
    \\without end and before: 100px*0 0px*0; 0px|
    \\small: 0px*1 0px*0; 0px|
    \\small with the rest before: 100px*1 0px*1, run 0.9999999999999998, start 0.9999999999999998, end 0.9999999999999999; 0px|
;

/// The same of one that leaves the document. It has a page of its own, for the events of elements in two trees have no order among them that a sort could go by.
const expected_alone = "removed: 162.5px*1 162.5px*1 100px*0, run 0, start 0, end 0; gone|";

fn saysWhatItDid() !void {
    // A script that asks is handed those that run.
    for ([_]bool{ true, false }) |asks| for ([_]bool{ true, false }) |alone| {
        const page = try Page.open();
        defer page.close();
        if (asks) try page.run("globalThis.asks = true") else try page.run("globalThis.asks = false");
        if (alone) try page.run("globalThis.alone = true") else try page.run("globalThis.alone = false");
        try page.run(cases);
        try until(page, "over");
        const got = try page.evaluate("said");
        defer testing.allocator.free(got);
        const all: []const u8 = if (alone) expected_alone else expected;
        var wanted: std.ArrayList(u8) = .empty;
        defer wanted.deinit(testing.allocator);
        var i: usize = 0;
        while (i < all.len) : (i += 1) if (all[i] == '*' and !asks) {
            i += 1;
        } else try wanted.append(testing.allocator, all[i]);
        try testing.expectEqualStrings(wanted.items, got);
    };
}

test "a transition of which nothing is left ends with its events in the next frame, whatever becomes of its element" {
    try helpers.onFreshThread(saysWhatItDid);
}

fn goesWithItsPage() !void {
    const page = try Page.open();
    defer page.close();
    // (Nothing is left of it: the allocator of these tests says so.)
    try page.run(
        \\const f = document.createElement('iframe'); f.srcdoc = '<p id=p style="margin-left: 0">x'; document.body.append(f);
        \\f.onload = () => {
        \\  const w = f.contentWindow, p = w.document.getElementById('p'); w.getComputedStyle(p).marginLeft;
        \\  for (const [t, to] of [['1000s cubic-bezier(0, 2, 1, 2) -500s', 100], ['1000s linear', 0], ['1000s linear', 100]]) { p.style.transition = 'margin-left ' + t; p.style.marginLeft = to + 'px'; globalThis.last = w.getComputedStyle(p).marginLeft; }
        \\  f.remove(); globalThis.gone = true;
        \\};
    );
    try until(page, "globalThis.gone === true");
    const got = try page.evaluate("last");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("100px", got);
}

test "a page goes in the frame in which nothing is left of a transition in it" {
    try helpers.onFreshThread(goesWithItsPage);
}
