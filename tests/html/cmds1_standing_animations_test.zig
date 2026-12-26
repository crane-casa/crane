//! An animation that stands still - over and filling, paused, or not begun and filling - gives its element the style that it had, whatever
//! moves elsewhere (GitHub #1598). Its page was laid out again in each frame of an animation in a frame's document, or in any other of the
//! tab: nytimes.com, with a picture that has faded in and a hidden frame that turns, 60 times a second for as long as it was open. In Chrome
//! 160, Firefox 162 and Safari 27.3 a frame of such a page costs the same with a thousand animations that are over as with none
//! (wpt-results/lanes/cmds1/evidence/idle/cost-three-browsers.txt).
//!
//! Counted in frames of the page's own, never in time: the page asks for them, and each is one in which the other animation has moved.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const Page = helpers.Page;

fn expect(page: Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    testing.expectEqualStrings(want, got) catch |err| {
        std.debug.print("{s}\n", .{source});
        return err;
    };
}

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

/// How often something of the page was laid out in `count` frames of its own.
fn layoutsIn(page: Page, count: usize) !u64 {
    const text = try std.fmt.allocPrint(testing.allocator, "globalThis.left = {d}; (function go() {{ if (left-- > 0) requestAnimationFrame(go); }})()", .{count});
    defer testing.allocator.free(text);
    const before = dom.frame_timing.totalsOf(page.browser.scope).layouts;
    try page.run(text);
    try until(page, "left < 0");
    return dom.frame_timing.totalsOf(page.browser.scope).layouts - before;
}

const sheet =
    \\<style>@keyframes fade { from { background: red } to { background: transparent } } @keyframes grow { from { width: 10px } to { width: 110px } }</style>
;

fn standing() !void {
    const Case = struct { []const u8, []const u8, []const u8 };
    var wrong: usize = 0;
    for ([_]Case{
        .{ "over, and it fills", "<div id=a style='animation: fade 1ms forwards'>a</div>", "" },
        .{ "over, and it fills with a width", "<div id=a style='animation: grow 1ms forwards'>a</div>", "" },
        .{ "a script's that is over, and fills", "<div id=a>a</div>", "a.animate([{ width: '10px' }, { width: '30px' }], { duration: 1, fill: 'forwards' })" },
        .{ "paused in its middle", "<div id=a style='animation: grow 1000s -500s paused'>a</div>", "" },
        .{ "before its delay is over, and it fills", "<div id=a style='animation: grow 1s 100000s backwards'>a</div>", "" },
        .{ "one that goes on, between two steps of its easing", "<div id=a>a</div>", "a.animate([{ width: '10px' }, { width: '30px' }], { duration: 1e9, easing: 'steps(2)' })" },
        .{ "a pseudo-element's that is over", "<style>#a::before { content: 'b'; animation: fade 1ms forwards }</style><div id=a>a</div>", "" },
    }) |case| for ([_][]const u8{ "", "display: none" }) |shown| {
        const what, const body, const script = case;
        const page = try Page.open();
        defer page.close();
        // A frame whose document has an animation that never ends.
        const source = try std.mem.concat(testing.allocator, u8, &.{
            "globalThis.there = 0; document.body.innerHTML = `",         sheet,
            body,                                                        "`; document.body.insertAdjacentHTML('beforeend', `<iframe style=\"",
            shown,                                                       "\" srcdoc=\"<style>@keyframes turn { to { transform: rotate(1turn) } } div { animation: turn 1s linear infinite }</style><div id=x>x</div>\"></iframe>`); ",
            "document.querySelector('iframe').onload = () => there++; ", script,
        });
        defer testing.allocator.free(source);
        try page.run(source);
        try until(page, "there == 1 && document.getAnimations().length == 1 && !document.getAnimations()[0].pending");
        // It is where it stays, and has been seen there.
        try until(page, "((one, timing) => /finished|paused/.test(one.playState) || timing.delay > 1e6 || timing.easing != 'linear')(document.getAnimations()[0], document.getAnimations()[0].effect.getTiming())");
        _ = try layoutsIn(page, 3);
        const layouts = try layoutsIn(page, 20);
        if (layouts != 0) {
            std.debug.print("{s}, the frame's style \"{s}\": {d} layouts in 20 frames\n", .{ what, shown, layouts });
            wrong += 1;
        }
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a page whose animation stands still is not laid out again for one that moves in a frame's document" {
    try helpers.onFreshThread(standing);
}

fn moving() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("globalThis.there = 0; document.body.innerHTML = `" ++ sheet ++ "<div id=a style='animation: grow 1ms forwards'>a</div><div id=b style='animation: grow 1000s linear paused'>b</div>`; " ++
        "document.body.insertAdjacentHTML('beforeend', `<iframe srcdoc=\"" ++ "<style>@keyframes grow { from { width: 10px } to { width: 110px } } #x { animation: grow 1000s linear paused }</style><div id=x>x</div>" ++ "\"></iframe>`); document.querySelector('iframe').onload = () => there++;");
    try until(page, "there == 1 && a.getAnimations()[0].playState == 'finished'");
    _ = try layoutsIn(page, 3);
    try page.run("globalThis.inner = frames[0].document; globalThis.x = inner.getElementById('x'); globalThis.at = (e, seconds) => { e.getAnimations()[0].currentTime = seconds * 1000; }; " ++
        "globalThis.all = () => [a, b, x].map(e => e.offsetWidth).join(' ');");
    try expect(page, "all()", "110 10 10");
    // Each moves its own element alone, before a frame has come.
    try expect(page, "at(b, 500); all()", "110 60 10");
    try expect(page, "at(x, 250); all()", "110 60 35");
    try expect(page, "at(b, 0); at(x, 0); all()", "110 10 10");
    // Other keyframes, another timing or composition, at the same place of the animation.
    try expect(page, "at(b, 500); all(); b.getAnimations()[0].effect.setKeyframes({ width: ['0px', '40px'] }); all()", "110 20 10");
    try expect(page, "b.getAnimations()[0].effect.updateTiming({ easing: 'steps(1)' }); all()", "110 0 10");
    try expect(page, "a.getAnimations()[0].effect.setKeyframes({ width: ['0px', '70px'] }); all()", "70 0 10");
    // One goes from an element to another, and one that is over leaves what it was on.
    try expect(page, "b.getAnimations()[0].effect.updateTiming({ easing: 'linear' }); b.getAnimations()[0].effect.target = a; b.style.width = '5px'; all()", "20 5 10");
    try expect(page, "a.style.width = '33px'; a.getAnimations().forEach(one => one.cancel()); all()", "33 5 10");
    // The rule of one that is over is edited.
    try page.run("a.style.width = ''; a.style.animation = 'none'; a.offsetWidth; a.style.animation = 'grow 1ms forwards'");
    try until(page, "a.getAnimations()[0]?.playState == 'finished'");
    _ = try layoutsIn(page, 2);
    try expect(page, "all()", "110 5 10");
    try page.run("document.querySelector('style').sheet.cssRules[1].findRule('100%').style.width = '90px'");
    try expect(page, "all()", "90 5 10");
    // Two on one element, the other way round.
    try page.run("document.querySelector('style').sheet.insertRule('@keyframes other { to { width: 44px } }'); a.style.animation = 'grow 1ms forwards, other 1ms forwards'");
    try until(page, "a.getAnimations().length == 2 && a.getAnimations().every(one => one.playState == 'finished')");
    _ = try layoutsIn(page, 2);
    try expect(page, "all()", "44 5 10");
    try expect(page, "a.style.animationName = 'other, grow'; all()", "90 5 10");
}

test "an animation still moves the element that it is on, in the page and in a frame's document" {
    try helpers.onFreshThread(moving);
}

fn committed() !void {
    const page = try Page.open();
    defer page.close();
    // commitStyles() asks for the values of the animations up to its own alone, of which none has moved.
    try page.run("document.body.innerHTML = '<div id=a>a</div>'; globalThis.one = a.animate({ width: ['10px', '30px'] }, { duration: 1, fill: 'forwards' }); globalThis.two = a.animate({ height: ['10px', '50px'] }, { duration: 1, fill: 'forwards' });");
    try until(page, "one.playState == 'finished' && two.playState == 'finished'");
    _ = try layoutsIn(page, 2);
    try expect(page, "a.offsetWidth + ' ' + a.offsetHeight", "30 50");
    try expect(page, "one.commitStyles(); a.getAttribute('style')", "width: 30px;");
    try expect(page, "one.cancel(); two.cancel(); a.offsetWidth + ' ' + (a.offsetHeight == 50)", "30 false");
}

test "commitStyles() of an animation that stands still writes its values" {
    try helpers.onFreshThread(committed);
}

fn committedUnderAnother() !void {
    const page = try Page.open();
    defer page.close();
    // The later one is on the parent: no part of the element's own effect stack, and of the size of an em there.
    try page.run("document.body.innerHTML = '<div id=p style=\"font-size: 10px\"><div id=a>a</div></div>'; globalThis.one = a.animate({ width: ['1em', '2em'] }, { duration: 1, fill: 'forwards' }); globalThis.two = p.animate({ fontSize: ['20px', '30px'] }, { duration: 1, fill: 'forwards' });");
    try until(page, "one.playState == 'finished' && two.playState == 'finished'");
    try expect(page, "getComputedStyle(a).width", "60px");
    try expect(page, "one.commitStyles(); a.style.width + ' ' + getComputedStyle(a).width + ' ' + getComputedStyle(p).fontSize", "60px 60px 30px");
}

test "commitStyles() computes with the animations of the elements above, whenever they were made" {
    try helpers.onFreshThread(committedUnderAnother);
}
