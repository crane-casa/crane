//! An animation that nobody looks at costs its page no style (GitHub #1269). A shop's front page had 156 placeholders that pulse
//! without end, all of them below the window, and half of all that the browser did was to make their styles 60 times a second: the
//! layout was told that each had another one, and found no value of a box in it: no box is made from an `opacity`, a colour, or
//! where a background stands. What a `transform` moves is laid out no more than that, and its matrix is asked for by who looks at
//! where the box is seen.
//!
//! The browsers do not make them either: Chrome runs an animation of `opacity` or `transform` beside the page's own thread, and
//! Firefox leaves out those that are out of view.
//!
//! What a frame makes is counted, never its time. What a script sees after the time has moved is held against the same page made
//! anew at that time: where each box is seen, what is under a point, how far a page scrolls, and the styles.
const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");
const dom = @import("dom");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const html = @import("html");
const interfaces = @import("interfaces");
const platform = @import("platform");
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

/// The styles with an animated value that were made in `count` frames, in each of which every animation of the page has moved.
fn stylesIn(page: Page, counts: *const dom.work_counts.Counts, count: usize) !u64 {
    const text = try std.fmt.allocPrint(testing.allocator, "globalThis.left = {d}; (function go() {{ if (left-- > 0) requestAnimationFrame(go); }})()", .{count});
    defer testing.allocator.free(text);
    const before = counts.animated_styles + counts.styles_moved;
    try page.run(text);
    try until(page, "left < 0");
    return counts.animated_styles + counts.styles_moved - before;
}

const Moving = struct { what: []const u8, sheet: []const u8, makes: bool = false };

fn nobodyLooks() !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    var wrong: usize = 0;
    for ([_]Moving{
        .{ .what = "opacity", .sheet = "@keyframes k { 0%, 40% { opacity: 1 } 10% { opacity: .3 } } p { animation: k 1s infinite }" },
        .{ .what = "opacity of a pseudo-element", .sheet = "@keyframes k { 50% { opacity: .4 } } p::after { content: 'x'; animation: k 1s infinite }" },
        .{ .what = "opacity of a pseudo-element that has the corners of its element", .sheet = "@keyframes k { 50% { opacity: .4 } } p::after { content: 'x'; border-radius: inherit; animation: k 1s infinite }" },
        .{ .what = "where a background stands", .sheet = "@keyframes k { from { background-position: 100% 0 } to { background-position: 0 100% } } p { animation: k 1s infinite }" },
        .{ .what = "a colour", .sheet = "@keyframes k { from { background: #eee; color: red } to { background: #ddd; color: blue } } p { animation: k 1s infinite }" },
        .{ .what = "a colour of the page's own", .sheet = ":root { --a: #eee; --b: #ddd } @keyframes k { from { background: var(--a) } to { background: var(--b, red) } } p { animation: k 1s infinite }" },
        .{ .what = "a filter", .sheet = "@keyframes k { from { filter: none } to { filter: blur(3px) } } p { animation: k 1s infinite }" },
        .{ .what = "a turn", .sheet = "@keyframes k { to { transform: rotate(1turn) } } p { animation: k 1s linear infinite }" },
        .{ .what = "a move and a fade", .sheet = "@keyframes k { from { opacity: 0; translate: 0 -9px } } p { animation: k 1s linear infinite }" },
        .{ .what = "a transition of opacity", .sheet = "p { transition: opacity 1000s } p.o { opacity: 0 }" },
        .{ .what = "a width", .sheet = "@keyframes k { from { width: 10px } to { width: 90px } } p { animation: k 1s infinite }", .makes = true },
    }) |case| {
        const page = try Page.open();
        defer page.close();
        const source = try std.mem.concat(testing.allocator, u8, &.{
            "document.head.innerHTML = `<style>",                                                                                      case.sheet,
            "</style>`; document.body.innerHTML = '<div style=\"height: 3000px\"></div>' + '<p>x</p>'.repeat(20) + '<b id=b>y</b>'; ",
            // Somebody asks about a box in every frame, and it is another one.
            "globalThis.seen = 0; new IntersectionObserver(() => seen++).observe(b); document.body.offsetWidth; for (const p of document.querySelectorAll('p')) p.className = 'o';",
        });
        defer testing.allocator.free(source);
        try page.run(source);
        try until(page, "seen > 0 && document.getAnimations().length == 20 && document.getAnimations().every(a => !a.pending)");
        _ = try stylesIn(page, &counts, 3);
        const made = try stylesIn(page, &counts, 10);
        if ((made != 0) == case.makes) continue;
        std.debug.print("{s}: {d} styles were made in 10 frames for 20 elements that nobody looks at\n", .{ case.what, made });
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a frame makes no style of what is animated where nobody asks for it" {
    try helpers.onFreshThread(nobodyLooks);
}

const Case = struct { what: []const u8, sheet: []const u8, body: []const u8 = "<div id=a><p id=b>x<i id=c>y</i></p></div><div id=d>z</div>" };

/// `make(at)` makes the page with its animations paused at `at`, a part of their second; `move(at)` takes those of the page as it is
/// there; `all()` is what there is to be seen of it. In `runs` they run, for as many frames as there are ways to read (`reads`) and twice
/// over, each through all of its keyframes: what is seen in a frame is written down with the times of its animations, and `differs` makes the page anew for each of them.
const helpers_of_page =
    \\globalThis.move = (at) => { document.getAnimations().forEach((a, i) => { a.pause(); a.currentTime = (at[i] ?? at) * 1000; }); };
    \\globalThis.seen = [];
    \\globalThis.runs = () => { for (const a of document.getAnimations()) { a.effect.updateTiming({ duration: 200, iterations: Infinity }); a.play(); } let i = 0; requestAnimationFrame(function frame() { reads[i % reads.length](); if (i % 2) { const times = document.getAnimations().map(a => a.currentTime % 200 / 200); seen.push([times, all(i >> 1 & 1), String(reads[i % reads.length])]); } if (++i < 4 * reads.length) requestAnimationFrame(frame); else globalThis.over = true; }); };
    \\globalThis.make = (at) => { document.head.innerHTML = '<style>* { margin: 0 } body { font: 10px/10px monospace; height: 90px } div { width: 60px; height: 40px }' + sheet + '</style>'; document.body.innerHTML = body; document.body.offsetWidth; move(at); };
    \\// Three questions, in an order of the caller's: a style that is read tells the layout by itself, and the boxes behind it would be right for that.
    \\globalThis.all = (order = 0) => { const out = [], round = (n) => Math.round(n * 100) / 100, elements = [...document.body.querySelectorAll('*')];
    \\  const hits = () => { out[0] = points.map(([x, y]) => document.elementsFromPoint(x, y).map(e => e.id || '.').join('')).join(' '); };
    \\  const boxes = () => { for (let i = elements.length; i-- > 0;) { const e = elements[i], r = e.getBoundingClientRect(); out[1 + i] = [e.id, r.x, r.y, r.width, r.height].map(v => typeof v == 'number' ? round(v) : v).join(' '); } out[1 + elements.length] = document.documentElement.scrollWidth + ' ' + document.documentElement.scrollHeight; };
    \\  const styles = () => elements.forEach((e, i) => { const s = getComputedStyle(e), t = getComputedStyle(e, '::after'); out[2 + elements.length + i] = [e.id, s.opacity, s.transform, s.color, s.filter, s.zIndex, t.transform, t.opacity].join(' '); });
    \\  for (const ask of [[hits, boxes, styles], [boxes, hits, styles], [styles, boxes, hits]][order]) ask(); return out.join('\n'); };
    \\globalThis.times = [0, .3, .55, .8, .1, 0, .99];
    \\// The points that are asked what is there: the middle and a corner of each element at each of the times, and lines across the page, the first two of them close: most of the texts are there, and they run while their animations do.
    \\globalThis.points = [];
    \\globalThis.look = () => { const there = new Set(); for (let y = 2; y < 120; y += 13) for (let x = 2; x < 200; x += y < 16 ? 13 : 60) there.add(y * 1000 + x);
    \\  for (const at of times) { make(at); for (const e of document.body.querySelectorAll('*')) { const r = e.getBoundingClientRect(); for (const [x, y] of [[r.x + r.width / 2, r.y + r.height / 2], [r.x + 2, r.y + 2]]) if (x >= 0 && x < 200 && y >= 0 && y < 120) there.add(Math.round(y) * 1000 + Math.round(x)); } }
    \\  points = [...there].map((p) => [p % 1000, Math.floor(p / 1000)]); };
    \\// What is read between two moves decides what is kept: everything, nothing, one box, one style.
    \\globalThis.reads = [all, () => {}, () => c.getBoundingClientRect(), () => getComputedStyle(b).opacity, () => document.elementFromPoint(9, 9)];
    \\// The first line that is another one. (A time that was read from an animation of another length is not that time to the last digit.)
    \\globalThis.apart = (got, want) => { if (got === want) return ''; const near = (a, b) => a === b || Math.abs(a - b) < .02, parts = (l) => (l ?? '').split(/(-?\d[\d.]*(?:e-?\d+)?)/), g = got.split('\n'), w = want.split('\n');
    \\  const i = w.findIndex((l, i) => { const a = parts(g[i]), b = parts(l); return a.length !== b.length || a.some((v, k) => !near(v, b[k])); }); return i < 0 ? '' : `: line ${i} is "${g[i]}", and made anew "${w[i]}"`; };
    \\globalThis.differs = () => { const want = {}; let other; for (const at of times) { make(at); want[at] = all(); } for (const read of reads) { make(times[0]); for (const at of times) { move(at); read(); move(times[2]); read(); move(at); if (other = apart(all(), want[at])) return `at ${at} after ${read}${other}`; } } for (const [times, got, read] of seen) { make(times); if (other = apart(got, all())) return `running at ${times} after ${read}${other}`; } return 'same'; };
;

const cases = [_]Case{
    .{ .what = "a turn", .sheet = "@keyframes k { to { transform: rotate(90deg) translateX(50px) } } #a { animation: k 1s linear }" },
    .{ .what = "a transform from none and back", .sheet = "@keyframes k { 0%, 50% { transform: none } 60% { transform: translateX(70px) } } #a { animation: k 1s linear } #c { position: fixed; left: 5px; top: 5px }" },
    .{ .what = "a transform that a child takes", .sheet = "@keyframes k { to { transform: translateX(80px) } } #a { animation: k 1s linear } #b { transform: inherit }" },
    .{ .what = "an opacity that a child takes", .sheet = "@keyframes k { 0%, 50% { opacity: 1 } to { opacity: .2 } } #a { animation: k 1s linear } #b { opacity: inherit } #c { position: relative; z-index: 1; margin-left: -9px }" },
    .{ .what = "a fade in space", .sheet = "@keyframes k { 0%, 50% { opacity: 1 } to { opacity: .2 } } #a { animation: k 1s linear; transform-style: preserve-3d; transform: rotateX(60deg) } #b { transform: rotateX(-60deg) }" },
    .{ .what = "a filter in space", .sheet = "@keyframes k { 0%, 50% { filter: none } to { filter: blur(2px) } } #a { animation: k 1s linear; transform-style: preserve-3d; transform: rotateX(60deg) } #b { transform: rotateX(-60deg) }" },
    .{ .what = "a fade over what lies on it", .sheet = "@keyframes k { 0%, 50% { opacity: 1 } to { opacity: .2 } } #a { animation: k 1s linear } #b { position: relative; z-index: 2 } #d { position: relative; z-index: 1; margin-top: -30px }" },
    .{ .what = "a perspective", .sheet = "@keyframes k { 0%, 50% { perspective: none } to { perspective: 100px } } #a { animation: k 1s linear } #b { transform: translateZ(50px) }" },
    .{ .what = "where a transform turns about", .sheet = "@keyframes k { from { transform-origin: 0 0 } to { transform-origin: 90px 90px } } #a { animation: k 1s linear; transform: rotate(45deg) }" },
    .{ .what = "a path", .sheet = "@keyframes k { from { offset-distance: 0 } to { offset-distance: 100% } } #a { animation: k 1s linear; offset-path: path('M0 0 L100 50') }" },
    .{ .what = "a pseudo-element that turns", .sheet = "@keyframes k { to { transform: translateX(150px) } } #a::after { content: 'long text'; display: block; animation: k 1s linear }" },
    .{ .what = "a clip path", .sheet = "@keyframes k { 0%, 50% { clip-path: none } to { clip-path: inset(20px) } } #a { animation: k 1s linear }" },
    .{ .what = "a layer's number", .sheet = "@keyframes k { from { z-index: 0 } to { z-index: 9 } } #a, #d { position: relative } #a { animation: k 1s linear } #d { z-index: 5; margin-top: -30px }" },
    .{ .what = "a visibility", .sheet = "@keyframes k { from { visibility: visible } to { visibility: hidden } } #a { animation: k 1s linear }" },
    .{ .what = "a colour that a container is asked for", .sheet = "@keyframes k { 0%, 50% { --on: no } 51%, to { --on: yes } } #a { animation: k 1s linear } @container style(--on: yes) { #b { width: 150px } }" },
    .{ .what = "a size and a turn", .sheet = "@keyframes k { to { width: 120px; transform: rotate(30deg) } } #a { animation: k 1s linear }" },
    .{ .what = "a turn in a turn", .sheet = "@keyframes k { to { transform: rotate(90deg) } } #a, #b { animation: k 1s linear }" },
    .{ .what = "two of one element", .sheet = "@keyframes k { to { transform: translateX(70px) } } @keyframes l { 0%, 50% { opacity: 1 } to { opacity: 0 } } #a { animation: k 1s linear, l 1s linear }" },
    .{ .what = "a fade beside a box that grows", .sheet = "@keyframes k { 0%, 50% { opacity: 1 } to { opacity: .2; transform: translateX(9px) } } @keyframes l { to { width: 150px } } #a { animation: k 1s linear } #d { animation: l 1s linear; margin-top: -20px; position: relative }" },
    .{ .what = "a filter beside a box that grows", .sheet = "@keyframes k { 0%, 50% { filter: none } to { filter: blur(2px) } } @keyframes l { to { height: 90px } } #b { animation: k 1s linear } #d { animation: l 1s linear }" },
    .{ .what = "a fade of a pseudo-element beside a box that grows", .sheet = "@keyframes k { 0%, 50% { opacity: 1 } to { opacity: .2 } } @keyframes l { to { width: 150px } } #a::after { content: 'x'; position: absolute; animation: k 1s linear } #d { animation: l 1s linear }" },
    .{ .what = "an element of a drawing", .sheet = "@keyframes k { to { transform: translate(40px, 5px) } } #b { animation: k 1s linear }", .body = "<svg id=a width=90 height=60><g id=b><rect id=c width=20 height=20 /></g></svg><div id=d>z</div>" },
    .{ .what = "one without a box", .sheet = "@keyframes k { to { transform: translateX(70px); opacity: 0 } } #a { display: contents; animation: k 1s linear }" },
    .{ .what = "in a scroller", .sheet = "@keyframes k { to { transform: translateX(300px) } } #a { overflow: auto } #b { animation: k 1s linear }" },
};

/// The cases from `first` on, each second one: the two halves run beside each other.
fn seenAsMadeAnew(first: usize) !void {
    var wrong: usize = 0;
    var at = first;
    while (at < cases.len) : (at += 2) {
        const case = cases[at];
        const page = try Page.open();
        defer page.close();
        const source = try std.mem.concat(testing.allocator, u8, &.{ "globalThis.sheet = `", case.sheet, "`; globalThis.body = `", case.body, "`;", helpers_of_page });
        defer testing.allocator.free(source);
        try page.run(source);
        try page.run("look(); make(0); runs()");
        try until(page, "globalThis.over === true");
        const got = try page.evaluate("differs()");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "same")) continue;
        std.debug.print("{s}: {s}\n", .{ case.what, got });
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

fn seenAsMadeAnewOne() !void {
    try seenAsMadeAnew(0);
}

fn seenAsMadeAnewTwo() !void {
    try seenAsMadeAnew(1);
}

test "after the time of its animations has moved a page is seen as the same page made anew at that time: one half" {
    try helpers.onFreshThread(seenAsMadeAnewOne);
}

test "after the time of its animations has moved a page is seen as the same page made anew at that time: the other half" {
    try helpers.onFreshThread(seenAsMadeAnewTwo);
}

fn observerHears() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>@keyframes k { to { transform: translateY(4000px) } } #a { width: 20px; height: 20px }</style>'; document.body.innerHTML = '<div id=a><p id=b>x</p></div>';
        \\globalThis.heard = []; new IntersectionObserver((all) => heard.push(all.at(-1).isIntersecting)).observe(b);
        \\globalThis.one = a.animate([{ transform: 'none' }, { transform: 'translateY(4000px)' }], { duration: 1000 }); one.pause(); one.currentTime = 0;
    );
    try until(page, "heard.join() == 'true'");
    try page.run("one.currentTime = 900;");
    try until(page, "heard.join() == 'true,false'");
    try page.run("one.currentTime = 10;");
    try until(page, "heard.join() == 'true,false,true'");
}

test "an observer of a box in one that is moved by an animation hears of it" {
    try helpers.onFreshThread(observerHears);
}

/// What a picture of the page is made of now.
fn pictureOf(page: Page) ![]u8 {
    const window = page.browser.traversableWindow(page.browser.hostTraversableId() orelse return error.NoPage) orelse return error.NoPage;
    var picture = (try html.page_picture.of(try interfaces.Window.get_document(window), .{ .width = 200, .height = 150 }, testing.allocator)) orelse return error.NoPicture;
    defer picture.deinit();
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer out.deinit();
    try platform.display_list.write(&picture.list.list, &out.writer);
    return out.toOwnedSlice();
}

fn picturesShowTheMoment() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    for ([_][]const u8{
        "@keyframes k { from { opacity: 1 } to { opacity: .1 } }",
        "@keyframes k { from { background-color: #ff0000 } to { background-color: #0000ff } }",
        "@keyframes k { from { background-position: 0 0 } to { background-position: 50px 0 } }",
        "@keyframes k { to { transform: translateX(90px) } }",
        ":root { --a: #00ff00; --b: #ff0000 } @keyframes k { from { background: var(--a) } to { background: var(--b) } }",
    }) |sheet| {
        const page = try Page.open();
        defer page.close();
        const source = try std.mem.concat(testing.allocator, u8, &.{
            "globalThis.make = () => { document.head.innerHTML = `<style>",                                                           sheet, " div { width: 60px; height: 40px; background: linear-gradient(90deg, red, blue) } #a { animation: k 1s linear }</style>`; document.body.innerHTML = '<div id=a></div>'; document.body.offsetWidth; };",
            "globalThis.at = (time) => { const one = a.getAnimations()[0]; one.pause(); one.currentTime = time; }; make(); at(100);",
        });
        defer testing.allocator.free(source);
        try page.run(source);
        const first = try pictureOf(page);
        defer testing.allocator.free(first);
        // The layout hears of nothing, or that a box is somewhere else.
        try page.run("at(700)");
        const then = try pictureOf(page);
        defer testing.allocator.free(then);
        try testing.expect(!std.mem.eql(u8, first, then));
        try page.run("make(); at(700)");
        const anew = try pictureOf(page);
        defer testing.allocator.free(anew);
        try testing.expectEqualStrings(anew, then);
        try page.run("at(100)");
        const back = try pictureOf(page);
        defer testing.allocator.free(back);
        try testing.expectEqualStrings(first, back);
    }
}

test "a picture in the middle of an animation shows the moment that it is asked for" {
    try helpers.onFreshThread(picturesShowTheMoment);
}
