//! A transition that begins on an element gives what is below it another value at each frame. What has a transition of its own there goes to the value that it will have (CSS Transitions 1
//! 3: the after-change style excludes transitions, and inherits "from the after-change style of the parent"), whoever asks for which style first (GitHub #2652).
//!
//! What is expected is what Firefox 162 says, and Chrome 160 but for where a font size goes to, which its keyframes give as 0px. (Safari 27.3 goes after
//! the value above that moves: 20.4px to 22px.)
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

fn goesToItsOwn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>@property --r { syntax: "<length>"; inherits: true; initial-value: 0px } .s, #of::before { transition: font-size 1000s steps(4, jump-both), --r 1000s steps(4, jump-both) } #of::before { content: "x" }</style>`;
        \\const set = (x, v) => { x.style.fontSize = v; x.style.setProperty('--r', v); };
        \\const say = (i, p = 'font-size') => { const a = i.getAnimations().find((a) => a.transitionProperty === p); return getComputedStyle(i).getPropertyValue(p) + (a ? ' to ' + a.effect.getKeyframes()[1][p === 'font-size' ? 'fontSize' : p] : ''); };
        \\const build = (own) => { document.body.innerHTML = '<div><i>x</i></div>'; const e = document.body.firstChild, i = e.firstChild; set(e, '20px'); if (own) set(i, own); getComputedStyle(i).fontSize; return [e, i]; };
        \\const out = [];
        \\// Whoever is asked first.
        \\for (const first of [() => {}, (e) => getComputedStyle(e).fontSize, (e) => document.body.offsetWidth, (e) => e.getAnimations({ subtree: true }), (e) => getComputedStyle(e, '::before').fontSize]) {
        \\  const [e, i] = build(); e.className = i.className = 's'; getComputedStyle(i).fontSize; set(e, '30px'); first(e); out.push(say(i) + ', ' + say(i, '--r'));
        \\}
        \\globalThis.both = [...new Set(out)].join('; ');
        \\// One that runs already is turned to it.
        \\{ const [e, i] = build(); i.className = 's'; set(e, '40px'); getComputedStyle(i).fontSize; e.className = 's'; getComputedStyle(i).fontSize; set(e, '60px'); globalThis.turned = say(i) + ', ' + say(i, '--r'); }
        \\// The one above stands where it was as it begins, and what is below goes already; and so does a `::before`, which is below its element.
        \\globalThis.still = [null, '::before'].map((pseudo) => { const [e, i] = build(), x = pseudo ? e : i, now = (p) => getComputedStyle(x, pseudo).getPropertyValue(p); if (pseudo) e.id = 'of'; else i.className = 's'; now('font-size');
        \\  e.style.transition = 'font-size 1000s linear, --r 1000s linear'; set(e, '30px'); return now('font-size') + ', ' + now('--r') + ', beside ' + getComputedStyle(e).fontSize; }).join('; ');
        \\// Below one that runs: what loses its own value goes to the one that is above now, what changes in another way goes nowhere, and where the other changes what is below goes with it.
        \\for (const [name, own, change] of [['loses', '5px', (e, i) => { i.style = ''; }], ['beside', '', (e, i) => { i.style.opacity = 0.5; }], ['above', '', (e) => set(e, '40px')]]) {
        \\  const [e, i] = build(own); e.className = 's'; set(e, '30px'); getComputedStyle(i).fontSize; i.className = 's'; getComputedStyle(i).fontSize; change(e, i); globalThis[name] = say(i) + ', ' + say(i, '--r');
        \\}
    );
    const got = try page.evaluate("[both, turned, still, loses, beside, above].join('\\n')");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(
        \\22px to 30px, 22px to 30px
        \\31.2px to 60px, 31.2px to 60px
        \\22px, 22px, beside 20px; 22px, 22px, beside 20px
        \\8.4px to 22px, 8.4px to 22px
        \\22px, 22px
        \\25.6px to 40px, 25.6px to 40px
    , got);
}

test "what is below an element that begins a transition goes to the value that it will have, whoever is asked first" {
    try helpers.onFreshThread(goesToItsOwn);
}

fn allMovesThem() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>@property --r { syntax: "<length>"; inherits: true; initial-value: 0px }</style>'; document.body.innerHTML = '<div></div>'; const e = document.body.firstChild;
        \\globalThis.said = ['', ' allow-discrete'].map((discrete) => { e.style.cssText = '--r: 0px; --u: 0px'; getComputedStyle(e).color; e.style.transition = 'all 1000s linear -400s' + discrete; e.style.setProperty('--r', '10px'); e.style.setProperty('--u', '10px');
        \\  return getComputedStyle(e).getPropertyValue('--r') + ' ' + getComputedStyle(e).getPropertyValue('--u'); }).join(', ');
    );
    const got = try page.evaluate("said");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("4px 10px, 4px 0px", got);
}

test "`transition: all` moves a registered custom property, and another one where it may jump" {
    try helpers.onFreshThread(allMovesThem);
}

fn inTheirOrder() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>@property --r { syntax: "<length>"; inherits: true; initial-value: 0px }</style>'; document.body.innerHTML = '<div></div>'; const e = document.body.firstChild;
        \\e.style.cssText = 'width: 10px; color: red; --r: 0px; opacity: 0; margin-left: 0px'; getComputedStyle(e).color; globalThis.out = []; globalThis.come = false;
        \\for (const type of ['transitionrun', 'transitionstart', 'transitionend']) e.addEventListener(type, (v) => { out.push(type.slice(10) + ' ' + v.propertyName); come = out.length === 15; });
        \\e.style.transition = ['width', '--r', 'opacity', 'color', 'margin-left'].map((name) => name + ' 1ms').join(); e.style.width = '20px'; e.style.color = 'blue'; e.style.setProperty('--r', '9px'); e.style.opacity = 1; e.style.marginLeft = '4px';
    );
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the last of the fifteen events")) {
        const got = try page.evaluate("come");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) break;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    const got = try page.evaluate("out.filter((one) => !one.startsWith('start')).join(', ')");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("run --r, run color, run margin-left, run opacity, run width, end --r, end color, end margin-left, end opacity, end width", got);
}

// (So Firefox 162 sends them. Chrome 160 goes by an order of its own, and Safari 27.3 sends the custom property last, as Crane did.)
test "the events of transitions that begin at once come by the names of their properties" {
    try helpers.onFreshThread(inTheirOrder);
}
