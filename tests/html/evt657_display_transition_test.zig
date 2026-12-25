//! An element whose `display` goes to `none` stays rendered as long as a transition of its `display` runs, and all else that moves in it goes on until
//! then (CSS Display 4 2.9: "during interpolation between none and any other display value, p values between 0 and 1 map to the non-none value"; CSS
//! Transitions 2 3; GitHub #1523): so a page fades a popover, a dialog or the picker of a select out. It is inert for that time. An animation of its
//! `display`, by `@keyframes` or a script's, does the same (CSS Animations 2 2.1). Crane had ended all that ran on it at once.
//!
//! The rows are what Chrome 160 answers (Firefox 162 has no transition of `display`, and agrees in the others).
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

const script =
    \\globalThis.rows = (async () => {
    \\  const out = [], frames = async (n = 2) => { while (n--) await new Promise(requestAnimationFrame); };
    \\  const css = document.createElement('style');
    \\  css.textContent = `* { margin: 0 } body { height: 200px }
    \\    .t { opacity: 0; padding: 0; border: 0; margin: 0; width: 100px; height: 100px; position: absolute; inset: auto; left: 0; top: 0; transition: opacity 100s steps(2, start), margin-left 100s steps(2, start), display 100s allow-discrete }
    \\    .t:popover-open, .t[open], .t.on { opacity: 1 }
    \\    @starting-style { .t:popover-open, .t[open], .t.on { margin-left: 100px } }
    \\    .off:not(.on) { display: none }
    \\    .t b { color: rgb(0, 0, 0); transition: color 100s steps(2, start) }
    \\    .t:not(:popover-open):not([open]):not(.on) b { color: rgb(200, 0, 0) }
    \\    .normal { transition-behavior: normal }
    \\    @keyframes in { from { opacity: 0 } to { opacity: 1 } }
    \\    @keyframes out { from { opacity: 1; display: block } to { opacity: 0; display: none } }
    \\    @keyframes fades { from { opacity: 1 } to { opacity: 0 } }
    \\    .k { animation: out 100s steps(2, start) } .k:popover-open { animation: in 100s steps(2, start) }
    \\    .j { animation: fades 100s steps(2, start) } .j:popover-open { animation: in 100s steps(2, start) }
    \\    @keyframes turns { to { rotate: 1turn } } .turns { animation: turns 100s }`;
    \\  document.head.append(css);
    \\  const ran = [];
    \\  const make = (html) => { document.body.innerHTML = html; const e = document.body.firstChild;
    \\    for (const type of ['transitionrun', 'transitionend', 'transitioncancel', 'animationstart', 'animationend', 'animationcancel']) e.addEventListener(type, (ev) => ran.push(`${type.replace('transition', '').replace('animation', 'a-')} ${ev.target.id || ev.target.localName} ${ev.propertyName ?? ev.animationName}`)); return e; };
    \\  const told = () => '[' + ran.splice(0).sort().join(', ') + ']';
    \\  const say = (e) => { const s = getComputedStyle(e), b = e.querySelector('b'); return `${s.display} ${s.opacity} ${s.marginLeft}${b ? ' ' + getComputedStyle(b).color : ''} ${told()}`; };
    \\  const of = (e, name) => e.getAnimations().find((a) => a.transitionProperty === name);
    \\  const kinds = {
    \\    popover: ['<div popover id=e class=t><b id=b>b</b><button id=c>c</button></div>', (e) => e.showPopover(), (e) => e.hidePopover()],
    \\    modal: ['<dialog id=e class=t><b id=b>b</b><button id=c>c</button></dialog>', (e) => e.showModal(), (e) => e.close()],
    \\    dialog: ['<dialog id=e class=t><b id=b>b</b><button id=c>c</button></dialog>', (e) => e.show(), (e) => e.close()],
    \\    class: ['<div id=e class="t off"><b id=b>b</b><button id=c>c</button></div>', (e) => e.classList.add('on'), (e) => e.classList.remove('on')],
    \\  };
    \\  for (const [kind, [html, open, close]] of Object.entries(kinds)) {
    \\    const row = (what, value) => out.push(`${kind}: ${what}: ${value}`);
    \\    const e = make(html); await frames();
    \\    row('closed', say(e));
    \\    open(e); await frames(); row('opened', say(e));
    \\    e.getAnimations({ subtree: true }).forEach((a) => a.finish()); await frames(); told();
    \\    close(e); row('closing, at once', say(e)); await frames(); row('closing', say(e));
    \\    e.getAnimations().forEach((a) => { a.currentTime = 99000; }); row('almost gone', getComputedStyle(e).display + ' ' + getComputedStyle(e).opacity); e.getAnimations().forEach((a) => { a.currentTime = 10; });
    \\    const c = e.querySelector('button'); c.focus();
    \\    row('inert', [document.activeElement === c, e.contains(document.elementFromPoint(50, 50)), e.checkVisibility(), e.getClientRects().length].join(' '));
    \\    open(e); await frames(); row('turned round', say(e) + ' ' + e.getAnimations().map((a) => a.transitionProperty).join());
    \\    c.focus(); row('no more inert', [document.activeElement === c, e.contains(document.elementFromPoint(50, 50))].join(' ')); c.blur();
    \\    e.getAnimations({ subtree: true }).forEach((a) => a.finish()); await frames(); told();
    \\    close(e); await frames(); told(); of(e, 'display')?.finish(); await frames(); row('its display has ended', say(e) + ' ' + document.getAnimations().length + ' ' + e.getClientRects().length);
    \\    open(e); await frames(); row('opened again', say(e));
    \\    e.getAnimations({ subtree: true }).forEach((a) => a.finish()); await frames(); told();
    \\    close(e); await frames(); told(); e.remove(); await frames(); row('removed', told() + ' ' + document.getAnimations().length);
    \\    document.body.append(e); await frames(); row('back', say(e) + ' ' + document.getAnimations().length);
    \\    e.classList.add('normal'); open(e); await frames(); e.getAnimations({ subtree: true }).forEach((a) => a.finish()); await frames(); told();
    \\    close(e); await frames(); row('normal', say(e) + ' ' + document.getAnimations().length);
    \\    // The opacity's is the longer one: it ends with the display's.
    \\    e.classList.remove('normal'); e.style.transition = 'display 100s allow-discrete, opacity 200s steps(2, start)'; open(e); await frames(); told(); close(e); await frames(); told();
    \\    document.getAnimations().forEach((a) => { a.currentTime = 100000; }); await frames(); row('the shorter ends', say(e) + ' ' + document.getAnimations().length);
    \\    // Two frames in which it is closed and opened again.
    \\    e.style.transition = ''; open(e); await frames(); e.getAnimations({ subtree: true }).forEach((a) => a.finish()); await frames(); told(); close(e); open(e); await frames(); if (kind === 'popover' || kind === 'class') row('closed and opened at once', say(e) + ' ' + document.getAnimations().length);
    \\    document.getAnimations().forEach((a) => a.cancel()); await frames(); told();
    \\  }
    \\  for (const name of ['k', 'j']) {
    \\    const e = make(`<div popover id=e class=${name}><b id=b class=turns>b</b></div>`), row = (what, value) => out.push(`${name}: ${what}: ${value}`); await frames();
    \\    row('closed', getComputedStyle(e).display + told() + document.getAnimations().length);
    \\    e.showPopover(); await frames(); row('opened', getComputedStyle(e).display + ' ' + getComputedStyle(e).opacity + told());
    \\    e.hidePopover(); await frames(); row('closing', getComputedStyle(e).display + ' ' + getComputedStyle(e).opacity + told() + document.getAnimations().length);
    \\    e.getAnimations().forEach((a) => a.finish()); await frames(); row('has ended', getComputedStyle(e).display + told() + document.getAnimations().length);
    \\  }
    \\  {
    \\    const e = make('<div id=e style="display: none"><b id=b class=turns>b</b><button id=c>c</button></div>'), row = (what, value) => out.push(`script: ${what}: ${value}`); await frames();
    \\    row('hidden', getComputedStyle(e).display + told() + document.getAnimations().length);
    \\    const a = e.animate({ display: ['block', 'block'] }, 100000); await frames(); c.focus(); row('shown by an animation', getComputedStyle(e).display + told() + document.getAnimations().length + (document.activeElement === c) + e.getClientRects().length);
    \\    a.cancel(); await frames(); row('and gone', getComputedStyle(e).display + told() + document.getAnimations().length + e.getClientRects().length);
    \\  }
    \\  return out;
    \\})().catch((x) => ['threw ' + x + ' ' + x.stack]);
;

const expected =
    \\popover: closed: none 0 0px rgb(200, 0, 0) []
    \\popover: opened: block 1 50px rgb(0, 0, 0) [run e margin-left]
    \\popover: closing, at once: block 0.5 0px rgb(100, 0, 0) []
    \\popover: closing: block 0.5 0px rgb(100, 0, 0) [run b color, run e display, run e opacity]
    \\popover: almost gone: block 0
    \\popover: inert: false false true 1
    \\popover: turned round: block 0.75 0px rgb(50, 0, 0) [cancel b color, cancel e display, cancel e opacity, run b color, run e opacity] opacity
    \\popover: no more inert: true true
    \\popover: its display has ended: none 0 0px rgb(200, 0, 0) [cancel b color, cancel e opacity, end e display] 0 0
    \\popover: opened again: block 1 50px rgb(0, 0, 0) [run e margin-left]
    \\popover: removed: [cancel b color, cancel e display, cancel e opacity] 0
    \\popover: back: none 0 0px rgb(200, 0, 0) [] 0
    \\popover: normal: none 0 0px rgb(200, 0, 0) [] 0
    \\popover: the shorter ends: none 0 0px rgb(200, 0, 0) [cancel e opacity, end b color, end e display] 0
    \\popover: closed and opened at once: block 1 0px rgb(0, 0, 0) [] 0
    \\modal: closed: none 0 0px rgb(200, 0, 0) []
    \\modal: opened: block 1 50px rgb(0, 0, 0) [run e margin-left]
    \\modal: closing, at once: block 0.5 0px rgb(100, 0, 0) []
    \\modal: closing: block 0.5 0px rgb(100, 0, 0) [run b color, run e display, run e opacity]
    \\modal: almost gone: block 0
    \\modal: inert: false false true 1
    \\modal: turned round: block 0.75 0px rgb(50, 0, 0) [cancel b color, cancel e display, cancel e opacity, run b color, run e opacity] opacity
    \\modal: no more inert: true true
    \\modal: its display has ended: none 0 0px rgb(200, 0, 0) [cancel b color, cancel e opacity, end e display] 0 0
    \\modal: opened again: block 1 50px rgb(0, 0, 0) [run e margin-left]
    \\modal: removed: [cancel b color, cancel e display, cancel e opacity] 0
    \\modal: back: none 0 0px rgb(200, 0, 0) [] 0
    \\modal: normal: none 0 0px rgb(200, 0, 0) [] 0
    \\modal: the shorter ends: none 0 0px rgb(200, 0, 0) [cancel e opacity, end b color, end e display] 0
    \\dialog: closed: none 0 0px rgb(200, 0, 0) []
    \\dialog: opened: block 1 50px rgb(0, 0, 0) [run e margin-left]
    \\dialog: closing, at once: block 0.5 0px rgb(100, 0, 0) []
    \\dialog: closing: block 0.5 0px rgb(100, 0, 0) [run b color, run e display, run e opacity]
    \\dialog: almost gone: block 0
    \\dialog: inert: false false true 1
    \\dialog: turned round: block 0.75 0px rgb(50, 0, 0) [cancel b color, cancel e display, cancel e opacity, run b color, run e opacity] opacity
    \\dialog: no more inert: true true
    \\dialog: its display has ended: none 0 0px rgb(200, 0, 0) [cancel b color, cancel e opacity, end e display] 0 0
    \\dialog: opened again: block 1 50px rgb(0, 0, 0) [run e margin-left]
    \\dialog: removed: [cancel b color, cancel e display, cancel e opacity] 0
    \\dialog: back: none 0 0px rgb(200, 0, 0) [] 0
    \\dialog: normal: none 0 0px rgb(200, 0, 0) [] 0
    \\dialog: the shorter ends: none 0 0px rgb(200, 0, 0) [cancel e opacity, end b color, end e display] 0
    \\class: closed: none 0 0px rgb(200, 0, 0) []
    \\class: opened: block 1 50px rgb(0, 0, 0) [run e margin-left]
    \\class: closing, at once: block 0.5 0px rgb(100, 0, 0) []
    \\class: closing: block 0.5 0px rgb(100, 0, 0) [run b color, run e display, run e opacity]
    \\class: almost gone: block 0
    \\class: inert: false false true 1
    \\class: turned round: block 0.75 0px rgb(50, 0, 0) [cancel b color, cancel e display, cancel e opacity, run b color, run e opacity] opacity
    \\class: no more inert: true true
    \\class: its display has ended: none 0 0px rgb(200, 0, 0) [cancel b color, cancel e opacity, end e display] 0 0
    \\class: opened again: block 1 50px rgb(0, 0, 0) [run e margin-left]
    \\class: removed: [cancel b color, cancel e display, cancel e opacity] 0
    \\class: back: none 0 0px rgb(200, 0, 0) [] 0
    \\class: normal: none 0 0px rgb(200, 0, 0) [] 0
    \\class: the shorter ends: none 0 0px rgb(200, 0, 0) [cancel e opacity, end b color, end e display] 0
    \\class: closed and opened at once: block 1 0px rgb(0, 0, 0) [] 0
    \\k: closed: none[]0
    \\k: opened: block 0.5[a-start b turns, a-start e in]
    \\k: closing: block 0.5[a-cancel e in, a-start e out]2
    \\k: has ended: none[a-cancel b turns, a-end e out]0
    \\j: closed: none[]0
    \\j: opened: block 0.5[a-start b turns, a-start e in]
    \\j: closing: none 1[a-cancel b turns, a-cancel e in]0
    \\j: has ended: none[]0
    \\script: hidden: none[]0
    \\script: shown by an animation: block[a-start b turns]2false1
    \\script: and gone: none[a-cancel b turns]00
;

fn rows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run("globalThis.said = null; rows.then((r) => { said = r.join('\\n'); });");
    const give: give_up.Deadline = .default();
    while (true) {
        const ready = try page.evaluate("String(said !== null)");
        defer testing.allocator.free(ready);
        if (std.mem.eql(u8, ready, "true")) break;
        try give.check("the page's rows");
        try page.turn();
    }
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    var off: usize = 0;
    var had = std.mem.splitScalar(u8, said, '\n');
    var wanted = std.mem.splitScalar(u8, expected, '\n');
    while (wanted.next()) |want| {
        const got = had.next() orelse "";
        if (std.mem.eql(u8, want, got)) continue;
        off += 1;
        std.debug.print("want {s}\n got {s}\n", .{ want, got });
    }
    try testing.expectEqual(0, off);
    try testing.expect(had.next() == null);
}

test "what fades out as it closes is there until its display has ended: a popover, a dialog, an element that a class hides, by a transition or an animation" {
    try helpers.onFreshThread(rows);
}

/// The picker of a select is a popover (HTML 15.5.16, "select popover"): `display: none` until it is shown, and what is in it is not rendered until
/// then. So with each opening the picker and the options are rendered for the first time, and their transitions begin at their `@starting-style` (CSS
/// Transitions 2 3.3). Crane had a closed picker displayed, and a transition ran only where no style of the picker had been made before it was opened:
/// customizable-select/select-picker-starting-style.html was lost when a page got its styles as it loads (GitHub #1378).
const picker_page =
    \\document.head.innerHTML = '<style>* { margin: 0 } select, ::picker(select) { appearance: base-select } select { width: 200px; height: 40px } ::picker(select) { color: white }' +
    \\  'option { background-color: black; background-image: url(data:image/png;base64,AAAA) }' +
    \\  '.fades::picker(select) { transition: color 100s steps(2, start) } .fades option { transition: background-color 100s steps(2, start) }' +
    \\  '@starting-style { .fades::picker(select) { color: black } .fades option { background-color: white } } ' +
    \\  '.leaves::picker(select) { transition: display 100s allow-discrete, color 100s steps(2, start) } .leaves option { transition: background-color 100s steps(2, start) }' +
    \\  '.leaves:not(:open)::picker(select) { color: black } .leaves:not(:open) option { background-color: white } </style>';
    \\document.body.innerHTML = '<select id=s><option id=one>one</option></select>';
    \\globalThis.ran = []; for (const type of ['run', 'end', 'cancel']) document.addEventListener('transition' + type, (e) => ran.push(type + ' ' + (e.pseudoElement ? 'picker' : e.target.id) + ' ' + e.propertyName));
    \\globalThis.told = () => ran.splice(0).sort().join(', ');
    \\globalThis.shown = () => getComputedStyle(s, '::picker(select)').display + ' ' + getComputedStyle(one).display + ' ' + one.getClientRects().length + ' ' + one.checkVisibility();
    \\globalThis.colors = () => getComputedStyle(one).color + ' ' + getComputedStyle(one).backgroundColor;
;

const Scene = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{ .stays = true },

    fn expect(self: *const Scene, source: []const u8, wanted: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{source});
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(wanted, got);
    }

    /// The page has two frames more. (It is not idle after them: a transition of 100 seconds may run.)
    fn frames(self: *const Scene) !void {
        try self.page.run("globalThis.frames_ = 0; requestAnimationFrame(() => requestAnimationFrame(() => { frames_ = 2; }));");
        const give: give_up.Deadline = .default();
        while (true) {
            const had = try self.page.evaluate("String(frames_)");
            defer testing.allocator.free(had);
            if (std.mem.eql(u8, had, "2")) return;
            try give.check("two frames");
            try self.page.turn();
        }
    }

    /// The mouse is pressed on the select, which opens its picker or closes it.
    fn press(self: *Scene) !void {
        const document = (self.page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        const point: pointer_point.Point = .{ .x = 5, .y = 5 };
        self.mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(document)).?), .x = point.x, .y = point.y, .from_viewport = true });
        user_input.pointerMove(&self.mouse, pointer_point.elementAt(document, point) orelse return error.NothingThere, .{});
        user_input.pointerDown(&self.mouse, 0, .{});
        user_input.pointerUp(&self.mouse, 0, .{});
    }
};

fn opens() !void {
    var scene: Scene = .{ .page = try helpers.Page.open() };
    defer scene.page.close();
    defer user_input.pointerGone(&scene.mouse);
    try scene.page.run(picker_page);
    // The page is styled with its picker closed, and again with the class.
    try scene.frames();
    try scene.expect("shown()", "none flex 0 false");
    try scene.page.run("s.classList.add('fades');");
    try scene.frames();
    try scene.expect("colors()", "rgb(255, 255, 255) rgb(0, 0, 0)");
    try scene.expect("told()", "");
    try scene.press();
    try scene.expect("String(s.matches(':open'))", "true");
    try scene.frames();
    // They ran with the frame, and nobody has read a style.
    try scene.expect("told()", "run one background-color, run picker color");
    try scene.expect("shown()", "block flex 1 true");
    try scene.expect("colors()", "rgb(128, 128, 128) rgb(128, 128, 128)");
    // The next opening is a first one again.
    try scene.press();
    try scene.expect("String(s.matches(':open'))", "false");
    try scene.frames();
    try scene.expect("shown()", "none flex 0 false");
    try scene.expect("told()", "cancel one background-color, cancel picker color");
    try scene.press();
    try scene.frames();
    try scene.expect("told()", "run one background-color, run picker color");
    try scene.expect("colors()", "rgb(128, 128, 128) rgb(128, 128, 128)");
}

test "each opening of a select's picker begins the transitions of the picker and of its options at their starting style" {
    try helpers.onFreshThread(opens);
}

/// What moves as the picker closes goes on, with `display` among what the transition is of (select-picker-exit-animation.html), and ends with it.
fn closes() !void {
    var scene: Scene = .{ .page = try helpers.Page.open() };
    defer scene.page.close();
    defer user_input.pointerGone(&scene.mouse);
    try scene.page.run(picker_page);
    try scene.frames();
    try scene.press();
    try scene.frames();
    try scene.page.run("s.className = 'leaves';");
    try scene.frames();
    try scene.expect("told()", "");
    try scene.press();
    try scene.expect("String(s.matches(':open'))", "false");
    try scene.frames();
    try scene.expect("told()", "run one background-color, run picker color, run picker display");
    try scene.expect("shown()", "block flex 1 true");
    try scene.expect("colors()", "rgb(128, 128, 128) rgb(128, 128, 128)");
    try scene.page.run("s.getAnimations({ subtree: true }).find((a) => a.transitionProperty === 'display').finish();");
    try scene.frames();
    try scene.expect("told()", "cancel one background-color, cancel picker color, end picker display");
    try scene.expect("shown()", "none flex 0 false");
}

test "what a select's picker and its options do as it closes is seen until the picker's display has ended" {
    try helpers.onFreshThread(closes);
}

/// What `display: none` costs where nothing moves the `display`: not one more style is made to know that the element is hidden. Of a popover that
/// fades out, one is, and none of the 300 elements in it.
const counted = [_]struct { what: []const u8, script: []const u8, asked: usize = 0 }{
    .{ .what = "a class hides 300 elements, whose opacity moves and which turn", .script = "main.className = 'off'" },
    .{ .what = "and shows them", .script = "main.className = ''" },
    .{ .what = "with a transition of every property", .script = "main.className = 'all'; document.body.offsetHeight; main.className = 'all off'" },
    .{ .what = "that takes no discrete step", .script = "main.className = 'named'; document.body.offsetHeight; main.className = 'named off'" },
    .{ .what = "a popover that is gone at once", .script = "e.showPopover(); document.body.offsetHeight; e.hidePopover()" },
    .{ .what = "one that fades out", .script = "e.className = 'fades'; e.showPopover(); document.body.offsetHeight; e.hidePopover()", .asked = 1 },
};

fn costs() !void {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>@keyframes turns { to { rotate: 1turn } } p { transition: opacity 100s; animation: turns 100s } .off p { display: none; opacity: 0 } .all p { transition: all 100s } .named p { transition: display 100s, opacity 100s }' +
        \\  '#e { opacity: 0; transition: opacity 100s } #e:popover-open { opacity: 1 } #e.fades { transition: opacity 100s, display 100s allow-discrete }</style>';
        \\document.body.innerHTML = '<main id=main>' + '<p>a <b>b</b>'.repeat(300) + '</main><div popover id=e>' + '<i>i</i>'.repeat(300) + '</div>'; document.body.offsetHeight;
    );
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    for (counted) |row| {
        errdefer std.debug.print("{s}\n", .{row.what});
        const before = (engine.rare orelse return error.NoRareState).displays_moved;
        const script_ = try std.fmt.allocPrint(testing.allocator, "{s}; document.body.offsetHeight;", .{row.script});
        defer testing.allocator.free(script_);
        try page.run(script_);
        try testing.expectEqual(row.asked, engine.rare.?.displays_moved - before);
    }
}

test "an element that is hidden costs no style more than before, but one whose display moves" {
    try helpers.onFreshThread(costs);
}

/// Whether a style of the picker of the select `id` was made.
fn hasPickerStyle(page: helpers.Page, id: []const u8) !bool {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const select = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse return error.NoSelect;
    const state = dom.style.element_style.existingOf(select) orelse return error.NoStyle;
    return state.pseudoCached("picker") != null;
}

/// Nothing can be leaving in the picker of a select that was never opened: no style of it is made to know that, for each select of a page.
fn unopened() !void {
    var scene: Scene = .{ .page = try helpers.Page.open() };
    defer scene.page.close();
    defer user_input.pointerGone(&scene.mouse);
    try scene.page.run(
        \\document.head.innerHTML = '<style>* { margin: 0 } select, ::picker(select) { appearance: base-select } select { width: 200px; height: 40px; display: block } ::picker(select) { transition: display 100s allow-discrete }</style>';
        \\document.body.innerHTML = '<select id=s><option>one<option>two</select><select id=never><option>one<option>two</select>'; document.body.offsetHeight;
    );
    try scene.frames();
    try testing.expectEqual([2]bool{ false, false }, .{ try hasPickerStyle(scene.page, "s"), try hasPickerStyle(scene.page, "never") });
    try scene.press();
    try scene.frames();
    try scene.press();
    try scene.frames();
    try testing.expectEqual([2]bool{ true, false }, .{ try hasPickerStyle(scene.page, "s"), try hasPickerStyle(scene.page, "never") });
}

test "a select that was never opened has no style made for its picker" {
    try helpers.onFreshThread(unopened);
}
