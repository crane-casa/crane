//! Lane bst598 (GitHub #1454): an update of the styles goes on from a slot to all that is slotted into it, whatever else has changed in that.
//!
//! What is slotted inherits from its slot (CSS Scoping 1 3.3), and is not below it in the document. So the update has a list of what is to be looked at: the
//! elements that changed, in tree order, and what is slotted into a slot that has another style (style/engine.zig `updateInvalidated`). An element that changed
//! inside a slotted one came before that in the list, and to read its style is to read the slotted one's: that had its new style by its own turn, and looked as if
//! nothing had happened to it. What else was in it kept the style that it had until somebody read it, so no transition ran there and no web font was asked for.
//!
//! And what a script puts into the page has no style, by which an update finds it (GitHub #1474). A script that read the computed style of its root before the
//! frame gave it one, and the update passed it by with all that is in it: no animation ran there, and no picture and no web font was asked for.
//!
//! - Said: the transitions and the animations that run, with the answers of Chrome 160 and Firefox 162.
//! - Counted: the styles that are made where a slot changes nothing for what is in it, and the elements that an update goes to.
//! - Guarded: on random pages an update leaves no element that is displayed without a style or with one of before.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const a = std.testing.allocator;

const setup =
    \\globalThis.page = (inner) => { document.head.innerHTML = '<style>p { transition: color 50ms } .d { display: none } .e { opacity: 0.5 } @keyframes k { to { opacity: 0 } } .k { animation: k 50ms }</style>'; document.body.innerHTML = `<section>${inner}</section>`; const r = document.body.firstChild.attachShadow({ mode: 'open' }); r.innerHTML = '<slot></slot>'; globalThis.slot = r.firstChild; globalThis.i = document.getElementById('i'); globalThis.ran = []; };
    \\addEventListener('transitionrun', (e) => ran.push(e.target.id + ' ' + e.propertyName));
    \\addEventListener('animationstart', (e) => ran.push(e.target.id + ' ' + e.animationName));
    \\globalThis.red = () => { slot.style.color = 'rgb(255, 0, 0)'; };
;

const Case = struct { what: []const u8, inner: []const u8, change: []const u8, runs: []const u8 = "p color" };

const cases = [_]Case{
    .{ .what = "the slot alone", .inner = "<div><p id=p>x</p><input id=i></div>", .change = "red()" },
    .{ .what = "something beside the text is hidden", .inner = "<div><p id=p>x</p><input id=i></div>", .change = "red(); i.className = 'd'" },
    .{ .what = "or has another class", .inner = "<div><p id=p>x</p><input id=i></div>", .change = "red(); i.className = 'e'" },
    .{ .what = "that one first", .inner = "<div><input id=i><p id=p>x</p></div>", .change = "i.className = 'e'; red()" },
    .{ .what = "the transition is the slotted element's own", .inner = "<p id=p>x<input id=i></p>", .change = "red(); i.className = 'e'" },
    .{ .what = "further down", .inner = "<div><div><p id=p>x</p></div><b><input id=i></b></div>", .change = "red(); i.className = 'e'" },
    .{ .what = "the slotted element has another class itself", .inner = "<div id=i><p id=p>x</p></div>", .change = "red(); i.className = 'e'" },
    .{ .what = "two are slotted", .inner = "<div><input id=i></div><div><p id=p>x</p></div>", .change = "red(); i.className = 'e'" },
    .{ .what = "a script reads the slotted element's style", .inner = "<div id=i><p id=p>x</p></div>", .change = "red(); getComputedStyle(i).color" },
    .{ .what = "a script reads the style of something in it", .inner = "<div><input id=i><p id=p>x</p></div>", .change = "red(); getComputedStyle(i).color" },
    .{ .what = "a script asks for the animations of the shadow tree", .inner = "<div><p id=p>x</p></div>", .change = "red(); slot.getRootNode().getAnimations()" },
    .{ .what = "or of the slot and what is in it", .inner = "<div><p id=p>x</p></div>", .change = "red(); slot.getAnimations({ subtree: true })" },
    .{ .what = "above the slot, whose own does not change, and something in it does", .inner = "<div><p id=p>x</p><input id=i></div>", .change = "slot.getRootNode().host.style.opacity = 0.9; red(); i.className = 'e'" },
    .{ .what = "five thousand others have another class", .inner = "<div>" ++ "${'<b>x</b>'.repeat(5000)}" ++ "</div><div><p id=p>x</p></div>", .change = "for (const b of document.querySelectorAll('b')) b.className = 'e'; red()" },
    .{ .what = "something comes with an animation in it", .inner = "<div id=i></div>", .change = "i.innerHTML = '<b><i><p id=p class=k>x</p></i></b>'", .runs = "p k" },
    .{ .what = "and a script reads its style", .inner = "<div id=i></div>", .change = "i.innerHTML = '<b><i><p id=p class=k>x</p></i></b>'; getComputedStyle(i.firstChild).color", .runs = "p k" },
    .{ .what = "or of something in it", .inner = "<div id=i></div>", .change = "i.innerHTML = '<b><i><p id=p class=k>x</p></i></b>'; getComputedStyle(i.firstChild.firstChild).color", .runs = "p k" },
    .{ .what = "or asks for its animations", .inner = "<div id=i></div>", .change = "i.innerHTML = '<b><i><p id=p class=k>x</p></i></b>'; i.firstChild.getAnimations()", .runs = "p k" },
    .{ .what = "the slot has a style that is nothing to them", .inner = "<div><p id=p>x</p><input id=i></div>", .change = "slot.style.outlineColor = 'red'; i.className = 'e'", .runs = "" },
};

fn transitions() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    var failed = false;
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.what});
        const script = try std.fmt.allocPrint(a, "page(`{s}`);", .{case.inner});
        defer a.free(script);
        try page.run(script);
        // The styles that a transition starts from are those of a frame.
        for (0..2) |_| try page.settle();
        try page.run(case.change);
        for (0..2) |_| try page.settle();
        const ran = try page.evaluate("ran.join()");
        defer a.free(ran);
        if (!std.mem.eql(u8, ran, case.runs)) std.debug.print("{s}: \"{s}\" runs, and \"{s}\" should\n", .{ case.what, ran, case.runs });
        failed = failed or !std.mem.eql(u8, ran, case.runs);
    }
    try std.testing.expect(!failed);
}

test "a transition runs in what is slotted when the slot hands it another color, whatever else changes there" {
    try helpers.onFreshThread(transitions);
}

fn documentOf(page: helpers.Page) !@TypeOf(page.browser.current_context.?.document_instance.?) {
    return page.browser.current_context.?.document_instance orelse error.NoDocument;
}

/// The styles that were made, and the elements that updates went to.
const Work = struct {
    made: u64,
    visits: usize,

    fn of(page: helpers.Page) !Work {
        if (comptime builtin.mode != .debug) return error.SkipZigTest;
        const document = try documentOf(page);
        const engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
        const rare = engine.rare orelse return error.NoRareState;
        return .{ .made = dom.animations.effect_stack.nextStyleSerial(document.ctx), .visits = rare.update_walk_visits };
    }

    fn since(self: Work, before: Work) Work {
        return .{ .made = self.made - before.made, .visits = self.visits - before.visits };
    }
};

/// 400 elements are slotted, in one that is.
const counts = [_]struct { what: []const u8, change: []const u8, made: [2]u64, visits: [2]usize }{
    .{ .what = "the slot has a style that is nothing to them, and one of them another class", .change = "slot.style.outlineColor = 'red'; i.className = 'e';", .made = .{ 1, 40 }, .visits = .{ 2, 40 } },
    .{ .what = "the slot has another color", .change = "red();", .made = .{ 400, 480 }, .visits = .{ 400, 480 } },
    .{ .what = "and one of them another class", .change = "slot.style.color = 'blue'; i.className = '';", .made = .{ 400, 480 }, .visits = .{ 400, 480 } },
    .{ .what = "and what is slotted", .change = "slot.style.color = 'green'; i.parentNode.className = 'e';", .made = .{ 400, 480 }, .visits = .{ 400, 480 } },
    .{ .what = "as many come, and a script reads the style of what they are in", .change = "{ const d = document.createElement('div'); d.innerHTML = '<b>x</b>'.repeat(400); document.body.append(d); getComputedStyle(d).color; }", .made = .{ 401, 420 }, .visits = .{ 400, 420 } },
};

fn counted() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run("page('<div><input id=i>' + '<b>x</b>'.repeat(400) + '</div>');");
    for (0..2) |_| try page.settle();
    var failed = false;
    for (counts) |count| {
        errdefer std.debug.print("{s}\n", .{count.what});
        const before = try Work.of(page);
        try page.run(count.change);
        for (0..2) |_| try page.settle();
        const work = (try Work.of(page)).since(before);
        const right = work.made >= count.made[0] and work.made <= count.made[1] and work.visits >= count.visits[0] and work.visits <= count.visits[1];
        if (!right) std.debug.print("{s}: {d} styles made, {d} to {d} should be, and {d} elements gone to, {d} to {d} should be\n", .{ count.what, work.made, count.made[0], count.made[1], work.visits, count.visits[0], count.visits[1] });
        failed = failed or !right;
    }
    try std.testing.expect(!failed);
}

test "an update goes to each element that is slotted once, and to none where the slot hands nothing down" {
    try helpers.onFreshThread(counted);
}

/// 400 elements come on a page with a web font and no animation, and something is read before the frame. (Where the page declares an animation, a read of a size
/// brings the styles up to date first.)
const reads = [_]struct { what: []const u8, inner: []const u8, read: []const u8, visits: [2]usize }{
    .{ .what = "nothing is read", .inner = "'<b>x</b>'.repeat(400)", .read = "", .visits = .{ 401, 410 } },
    // The layout has made every style.
    .{ .what = "their size", .inner = "'<b>x</b>'.repeat(400)", .read = "d.offsetHeight", .visits = .{ 0, 5 } },
    .{ .what = "and pseudo-elements have a rule", .inner = "'<b class=g>x</b>'.repeat(400)", .read = "d.offsetHeight", .visits = .{ 0, 5 } },
    // It does not look into a drawing.
    .{ .what = "and a drawing is among them", .inner = "'<b>x</b>'.repeat(400) + '<svg><g><text>x</text></g></svg>'", .read = "d.offsetHeight", .visits = .{ 2, 8 } },
    .{ .what = "the style of what they are in", .inner = "'<b>x</b>'.repeat(400)", .read = "getComputedStyle(d).color", .visits = .{ 400, 410 } },
    .{ .what = "the style of each", .inner = "'<b>x</b>'.repeat(400)", .read = "for (const b of d.children) getComputedStyle(b).color", .visits = .{ 0, 5 } },
};

fn countedReads() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>@font-face { font-family: Other; src: url(data:font/ttf;base64,AAAA); unicode-range: U+0400-04FF } .g::before { content: \"y\" }</style>'; document.body.innerHTML = '<p>x</p>';");
    for (0..2) |_| try page.settle();
    var failed = false;
    for (reads) |read| {
        errdefer std.debug.print("{s}\n", .{read.what});
        const before = try Work.of(page);
        const script = try std.fmt.allocPrint(a, "{{ const d = document.createElement('div'); d.innerHTML = {s}; document.body.append(d); {s}; }}", .{ read.inner, read.read });
        defer a.free(script);
        try page.run(script);
        for (0..2) |_| try page.settle();
        const work = (try Work.of(page)).since(before);
        const right = work.visits >= read.visits[0] and work.visits <= read.visits[1];
        if (!right) std.debug.print("{s}: an update went to {d} elements, {d} to {d} should be\n", .{ read.what, work.visits, read.visits[0], read.visits[1] });
        failed = failed or !right;
        try std.testing.expectEqual(0, try dom.style.engine.leftBehindForTest(try documentOf(page)));
    }
    try std.testing.expect(!failed);
}

test "an update goes to what has come and has no style, and not to what a read gave one" {
    try helpers.onFreshThread(countedReads);
}

/// Slots in slots, hosts in what is slotted, what is hidden, handed down in a custom property or shown by a `details`. A round changes the styles of some elements
/// and reads some; in one of three it moves elements as well, after which every style is looked at. Each page has some of the rules, for one may have an element
/// told of a change that nobody would tell it of for another's sake: with a rule for `::slotted()` what is slotted hears of whatever its slot does.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\const names = ['', 'a', 'b', 'c', 'd', 'e', 'f', 'g'], classes = () => one(names) + ' ' + one(names);
    \\const some = (rules) => rules.filter(() => next(2)).join(' '), rules = ['.a { color: rgb(1, 2, 3) }', '.b { opacity: 0.5 }', '.c { --x: 1px }', '.d { width: var(--x) }', '.e { display: none }', '.f .a { color: rgb(9, 9, 9) }', '.a + .b { font-size: 17px }', '.g:first-child { letter-spacing: 1px }', '.b::before { content: "x" }'];
    \\document.head.innerHTML = '<style>.never { transition: color 1s } ' + some([...rules, '.f:has(.c) { color: rgb(8, 8, 8) }']) + '</style>';
    \\const inner = '<style>' + some([...rules, '::slotted(.d) { color: rgb(3, 3, 3) }', ':host(.c) { font-size: 11px }', ':host(.d) .a { color: rgb(4, 4, 4) }', 'slot.f { color: rgb(7, 7, 7) }']) + '</style>';
    \\const roots = [], host = (e, html) => { const r = e.attachShadow({ mode: 'open' }); r.innerHTML = inner + html; roots.push(r); return r; };
    \\const light = '<div><p>x<i>y</i></p><b>z</b></div><b><u>w</u></b><details><summary>s</summary><i>t</i></details>';
    \\document.body.innerHTML = `<section>${light}<article>${light}</article></section><p>q</p><section>${light}</section>`;
    \\for (const s of document.querySelectorAll('section')) { const r = host(s, '<div><slot></slot></div><nav><slot name=n></slot></nav><aside><slot><b>fallback</b></slot></aside>'); host(r.querySelector('nav'), '<u><slot></slot></u>'); host(r.querySelector('aside'), '<i><slot></slot></i><slot name=n></slot>'); }
    \\host(document.querySelector('article'), '<div><slot name=n></slot><slot></slot></div>');
    \\const all = () => [document.documentElement, document.body, ...document.body.querySelectorAll('*'), ...roots.flatMap((r) => [...r.querySelectorAll('*')])].filter((e) => e.localName !== 'style');
    \\const change = () => { const e = one(next(3) ? all() : all().filter((e) => e.localName === 'slot')); switch (next(9)) { case 0: case 1: case 2: e.className = classes(); break; case 3: case 4: e.style.color = one(['', 'red', 'blue', 'green']); break; case 5: e.style.outlineColor = one(['', 'red', 'blue']); break; case 6: e.style.setProperty('--x', next(9) + 'px'); break; default: getComputedStyle(e).color; } };
    \\const move = () => { const e = one(all()); switch (next(5)) { case 0: e.slot = one(['', 'n', 'm']); break; case 1: { const b = document.createElement('b'); b.className = classes(); b.innerHTML = '<i>new</i>'; e.append(b); break; } case 2: if (['b', 'i', 'u'].includes(e.localName)) e.remove(); break;
    \\  case 3: { const d = one(all().filter((d) => d.localName === 'details')); d.open = !d.open; break; } default: { const p = e.parentElement; if (p && e !== document.body) p.append(e); } } };
    \\globalThis.steps = () => { const moves = !next(3); for (let n = 2 + next(4); n; n--) if (moves && !next(3)) move(); else change(); }; }
;

/// Turns the loop until a frame has been made with the changes of `script`. (Not until it is idle: what is let go of here, the page gives back to the system some
/// seconds later, and a loop is not idle before that.)
fn frameWith(page: helpers.Page, comptime script: []const u8) !void {
    try page.run(script ++ " globalThis.framed = false; requestAnimationFrame(() => setTimeout(() => { framed = true; }));");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("a frame")) {
        const framed = try page.evaluate("String(framed)");
        defer a.free(framed);
        if (std.mem.eql(u8, framed, "true")) return;
        try page.turn();
    }
    return error.NoFrame;
}

fn onPageOf(seed: u32) !void {
    errdefer std.debug.print("a random page of seed {d}\n", .{seed});
    const page = try helpers.Page.open();
    defer page.close();
    var number: [16]u8 = undefined;
    const script = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
    defer a.free(script);
    try page.run(script);
    try frameWith(page, "");
    for (0..40) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try frameWith(page, "steps();");
        try std.testing.expectEqual(0, try dom.style.engine.leftBehindForTest(try documentOf(page)));
    }
}

fn onRandomPages() !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x1454);
    for (0..6) |_| try onPageOf(prng.random().int(u31) | 1);
}

test "on random pages with slots an update leaves nothing that is displayed with a style of before" {
    try helpers.onFreshThread(onRandomPages);
}

/// GitHub #1474: a script puts an element in and reads its style before the frame.
fn onThePagesOfReads() !void {
    for ([_]u32{ 356797217, 497701741 }) |seed| try onPageOf(seed);
}

test "nor what is in an element that a script put in and read the style of" {
    try helpers.onFreshThread(onThePagesOfReads);
}
