//! A style that is read while an animation runs is made of the style that its element has without the animation and of keyframes
//! that were computed once, for as long as nothing but the time has moved (GitHub #1269): Blink's base computed style and its
//! kept interpolations. Each frame cascaded the element's rules once for the style without the animation, once for each keyframe
//! and once more with what came of them: a hundred thousand instructions for a box whose width a script reads.
//!
//! Counted in cascades. That the style is the one that a cascade makes is what a Debug build looks at for each (engine.zig
//! `checkMoved`); what has to be heard in the middle of an animation is held against the page made anew here.
const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");
const dom = @import("dom");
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

/// `count` frames, in each of which a script reads a box and a style of every animated element.
fn frames(page: Page, count: usize) !void {
    const text = try std.fmt.allocPrint(testing.allocator, "globalThis.left = {d}; (function go() {{ for (const p of all) {{ p.offsetWidth; getComputedStyle(p).opacity; }} if (left-- > 0) requestAnimationFrame(go); }})()", .{count});
    defer testing.allocator.free(text);
    try page.run(text);
    try until(page, "left < 0");
}

fn readInEachFrame() !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    var wrong: usize = 0;
    for ([_]struct { []const u8, bool }{
        .{ "@keyframes k { from { width: 10px } to { width: 90px } }", true },
        .{ "@keyframes k { 30% { width: 2em; margin-left: calc(10% + 3px) } to { height: 40px; padding-top: 1rem } }", true },
        .{ "@keyframes k { to { transform: rotate(1turn) translateX(50%); opacity: .2; background-color: currentcolor } }", true },
        .{ "@keyframes k { from { border-radius: 3px; outline: 1px solid red } to { border-radius: 50%; outline-offset: 9px } }", false },
        .{ "@keyframes k { from { border-radius: 3px; outline-offset: 1px } to { border-radius: 50%; outline-offset: 9px } }", true },
        // (What a shadow comes to between two is computed once more.)
        .{ "@keyframes k { from { box-shadow: 0 0 3px red } to { box-shadow: 0 0 9px blue } }", false },
        .{ "@keyframes k { from { --w: 1px } to { --w: 9px } }", false },
        .{ "@keyframes k { from { font-size: 10px } to { font-size: 20px } }", false },
    }) |case| {
        const sheet, const is_kept = case;
        const page = try Page.open();
        defer page.close();
        const source = try std.mem.concat(testing.allocator, u8, &.{ "document.head.innerHTML = `<style>", sheet, " p { animation: k 7s infinite alternate }</style>`; document.body.innerHTML = '<p>x</p>'.repeat(20); globalThis.all = [...document.querySelectorAll('p')];" });
        defer testing.allocator.free(source);
        try page.run(source);
        try until(page, "document.getAnimations().length == 20 && document.getAnimations().every(a => !a.pending)");
        try frames(page, 3);
        const before = counts;
        try frames(page, 10);
        const cascades = counts.keyframe_cascades - before.keyframe_cascades + counts.animated_styles - before.animated_styles;
        const moved = counts.styles_moved - before.styles_moved;
        if ((cascades == 0 and moved >= 200) == is_kept) continue;
        std.debug.print("{s}: {d} cascades of an animated element, {d} styles of kept keyframes\n", .{ sheet, cascades, moved });
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "an animated style that is read in each frame is made without a cascade" {
    try helpers.onFreshThread(readInEachFrame);
}

/// What changes in the middle of an animation is in the next style, as in the page that was so from the start.
fn changesAreHeard() !void {
    var wrong: usize = 0;
    for ([_][2][]const u8{
        .{ "@keyframes k { from { width: 1em } to { width: 9em } }", "a.style.fontSize = '20px'" },
        .{ "@keyframes k { from { width: 1em } to { width: 9em } }", "document.body.style.fontSize = '20px'" },
        .{ "@keyframes k { from { width: 1rem } to { width: 9rem } }", "document.documentElement.style.fontSize = '20px'" },
        .{ "@keyframes k { from { width: 1vw } to { width: 9vw } }", "a.style.height = '30px'" },
        .{ "@keyframes k { from { width: var(--w) } to { width: 90px } }", "a.style.setProperty('--w', '50px')" },
        .{ "@keyframes k { from { width: var(--w) } to { width: 90px } }", "document.body.style.setProperty('--w', '50px')" },
        .{ "@keyframes k { from { width: 10px } to { width: 90px } } .on { width: 77px !important }", "a.className = 'on'" },
        .{ "@keyframes k { from { width: 10px } to { width: 90px } } .on { height: 33px; color: red }", "a.className = 'on'" },
        .{ "@keyframes k { to { width: 90px } } .on { width: 55px }", "a.className = 'on'" },
        .{ "@keyframes k { from { width: inherit } to { width: 90px } } body { width: 200px }", "document.body.style.width = '60px'" },
        .{ "@keyframes k { from { width: 10cqw } to { width: 90px } } body { container-type: inline-size; width: 200px }", "document.body.style.width = '60px'" },
        .{ "@keyframes k { from { background-color: currentcolor } to { background-color: blue } }", "a.style.color = 'red'" },
        .{ "@keyframes k { from { margin-inline-start: 10px } to { margin-inline-start: 90px } }", "a.style.direction = 'rtl'" },
        .{ "@keyframes k { from { width: 10px } to { width: 90px } }", "a.getAnimations()[0].effect.setKeyframes({ width: ['50px', '60px'] })" },
        .{ "@keyframes k { from { width: 10px } to { width: 90px } }", "a.getAnimations()[0].effect.updateTiming({ easing: 'ease-in' })" },
        .{ "@keyframes k { from { width: 10px } to { width: 90px } }", "a.animate({ width: ['30px', '40px'] }, { duration: 1000, composite: 'add' }).pause()" },
        .{ "@keyframes k { from { width: 10px } to { width: 90px } }", "a.getAnimations()[0].effect.composite = 'add'; a.style.width = '7px'" },
    }) |case| {
        const page = try Page.open();
        defer page.close();
        const source = try std.mem.concat(testing.allocator, u8, &.{
            "globalThis.make = () => { document.documentElement.removeAttribute('style'); document.body.removeAttribute('style'); document.head.innerHTML = `<style>body { margin: 0; font-size: 10px } #a { height: 5px; animation: k 1s linear infinite }",                             case[0],
            "</style>`; document.body.innerHTML = '<div id=a><i id=b>x</i></div>'; a.offsetWidth; }; globalThis.change = () => { ",                                                                                                                                                       case[1],
            " }; globalThis.seen = () => { const s = getComputedStyle(a); return [a.offsetWidth, a.offsetHeight, s.width, s.marginLeft, s.marginRight, s.backgroundColor, s.color].join(); };",
            // It runs for some frames, in which it is read; the change comes; it runs for some more.
                                                                                                      "make(); globalThis.shown = []; let i = 0; requestAnimationFrame(function go() { if (i == 4) change(); const text = seen(); if (i >= 4) shown.push([a.getAnimations()[0].currentTime, text]); if (++i < 8) requestAnimationFrame(go); else globalThis.over = true; });",
            "globalThis.differs = () => { for (const [time, text] of shown) { make(); const one = a.getAnimations()[0]; one.pause(); change(); one.currentTime = time; const want = seen(); if (want !== text) return `at ${time}: ${text}, and made anew ${want}`; } return 'same'; };",
        });
        defer testing.allocator.free(source);
        try page.run(source);
        try until(page, "globalThis.over === true");
        const got = try page.evaluate("differs()");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "same")) continue;
        std.debug.print("{s}, {s}: {s}\n", .{ case[0], case[1], got });
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "what changes in the middle of an animation is heard in its next frame" {
    try helpers.onFreshThread(changesAreHeard);
}

/// A keyframe of units of the window, in a frame that gets another size in the middle of the animation.
fn windowOfAnotherSize() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<iframe id=f style="width: 200px; height: 90px; border: 0"></iframe>'; const d = f.contentDocument;
        \\d.head.innerHTML = '<style>@keyframes k { from { width: 10vw } to { width: 50vw } } #a { height: 5px; animation: k 1s linear infinite }</style>'; d.body.innerHTML = '<div id=a></div>';
        \\globalThis.wrong = []; let i = 0; const a = d.getElementById('a'), size = () => i < 4 ? 200 : 400;
        \\requestAnimationFrame(function go() {
        \\  if (i == 4) f.style.width = '400px';
        \\  const got = a.getBoundingClientRect().width, at = a.getAnimations()[0].currentTime % 1000 / 1000, want = size() * (.1 + .4 * at);
        \\  if (Math.abs(got - want) > .1) wrong.push(`${got} at ${at} of ${size()}`);
        \\  if (++i < 8) requestAnimationFrame(go); else globalThis.over = true;
        \\});
    );
    try until(page, "globalThis.over === true");
    const got = try page.evaluate("wrong.join()");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("", got);
}

test "a window that gets another size is heard by the keyframes that are kept" {
    try helpers.onFreshThread(windowOfAnotherSize);
}
