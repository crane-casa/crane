//! An animation that is over and fills costs the frames of the others nothing (GitHub #1655). A page keeps it for as long as its element has
//! it: a picture that faded in, a menu that slid open; and each frame of any other animation of the tab went over all of them. In Chrome 160,
//! Firefox 162 and Safari 27.3 a frame costs the same with a thousand of them as with none.
//!
//! Counted in what the frames look at, never in time.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const Page = helpers.Page;
const Counts = dom.work_counts.Counts;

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

/// What `count` frames of the page's own look at.
fn seenIn(page: Page, count: usize) !Counts {
    var counts: Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    const text = try std.fmt.allocPrint(testing.allocator, "globalThis.left = {d}; (function go() {{ if (left-- > 0) requestAnimationFrame(go); }})()", .{count});
    defer testing.allocator.free(text);
    try page.run(text);
    try until(page, "left < 0");
    return counts;
}

const turning = "document.body.insertAdjacentHTML('beforeend', `<iframe style=\"display: none\" srcdoc=\"<style>@keyframes turn { to { transform: rotate(1turn) } } div { animation: turn 1s linear infinite }</style><div id=x>x</div>\"></iframe>`); document.querySelector('iframe').onload = () => there++; ";

fn passedBy() !void {
    for ([_][2][]const u8{
        .{ "fades in", "<style>@keyframes fade { from { opacity: 0 } } p { animation: fade 1ms both }</style>" },
        .{ "a script's that is over", "" },
        .{ "a transition's", "<style>p { opacity: 1; transition: opacity 1ms }</style>" },
        .{ "paused", "<style>@keyframes fade { from { opacity: 0 } } p { animation: fade 1000s -5s paused }</style>" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const page = try Page.open();
        defer page.close();
        const source = try std.mem.concat(testing.allocator, u8, &.{ "globalThis.there = 0; document.body.innerHTML = `", case[1], "` + '<p>x</p>'.repeat(300); globalThis.all = [...document.querySelectorAll('p')]; " ++ turning });
        defer testing.allocator.free(source);
        try page.run(source);
        if (case[1].len == 0) try page.run("all.forEach(e => e.animate({ opacity: [0, 1] }, { duration: 1, fill: 'forwards' }))");
        if (std.mem.startsWith(u8, case[0], "a transition")) try page.run("document.body.offsetWidth; getComputedStyle(all[299]).opacity; all.forEach(e => e.style.opacity = 0.5)");
        try until(page, "there == 1 && document.getAnimations().every(a => !a.pending && a.playState != 'running')");
        _ = try seenIn(page, 3);
        const seen = try seenIn(page, 20);
        // The one in the frame, by both looks of each frame. (Two frames more may come than the page asks for.)
        if (seen.animations_seen > 60 or seen.effects_indexed > 60) {
            std.debug.print("{s}: 20 frames looked at {d} animations, and put {d} effects in the index\n", .{ case[0], seen.animations_seen, seen.effects_indexed });
            return error.LookedAt;
        }
    }
}

test "a frame looks at the animations that move, and at none that is over or stands" {
    try helpers.onFreshThread(passedBy);
}

fn woken() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("globalThis.there = 0; globalThis.told = []; document.body.innerHTML = `<style>@keyframes grow { from { width: 10px } to { width: 110px } } p { animation: grow 1ms forwards }</style><p id=a>a</p><p id=b>b</p><div id=c>c</div>`; " ++ turning ++
        "for (const type of ['animationstart', 'animationend', 'animationcancel']) document.addEventListener(type, e => told.push(type.slice(9) + ' ' + e.target.id)); globalThis.one = c.animate({ width: ['10px', '30px'] }, { duration: 1, fill: 'forwards' }); one.onfinish = () => told.push('finish'); one.oncancel = () => told.push('cancel');");
    try until(page, "there == 1 && told.length == 5");
    _ = try seenIn(page, 3);
    try expect(page, "[a, b, c].map(e => e.offsetWidth).join(' ')", "110 110 30");
    // It is started again, and ends again.
    try page.run("told = []; one.play()");
    try until(page, "told.join() == 'finish'");
    _ = try seenIn(page, 3);
    // Its effect alone is given another time, and it runs again.
    try page.run("told = []; one.effect.updateTiming({ duration: 50 })");
    try until(page, "one.playState == 'finished'");
    _ = try seenIn(page, 3);
    // Two that are over on one element: the older is replaced, and says so.
    try page.run("told = []; one.onremove = () => told.push('remove'); globalThis.two = c.animate({ width: ['10px', '40px'] }, { duration: 1, fill: 'forwards' })");
    try until(page, "told.join() == 'remove' && one.replaceState == 'removed'");
    try expect(page, "c.offsetWidth", "40");
    _ = try seenIn(page, 3);
    // An element that leaves takes its animation along, though nothing of it had moved for long.
    try page.run("told = []; globalThis.its = a.getAnimations()[0]; a.remove()");
    try until(page, "its.playState == 'idle'");
    // So does one that is not shown any more.
    try page.run("its = b.getAnimations()[0]; b.style.display = 'none'");
    try until(page, "its.playState == 'idle'");
    try page.run("b.style.display = ''");
    try until(page, "b.getAnimations()[0]?.playState == 'finished'");
    try expect(page, "b.offsetWidth", "110");
    // One that stands, and has told that it runs, is over once its effect is taken from it: a frame says so.
    try page.run("told = []; its = b.getAnimations()[0]; its.pause(); its.currentTime = 0.5");
    try until(page, "told.join() == 'start b'");
    _ = try seenIn(page, 3);
    try page.run("told = []; its.effect = null");
    try until(page, "told.join() == 'end b'");
    // One that is over goes to another element that has none.
    try page.run("two.effect.target = document.body.appendChild(document.createElement('div'))");
    try expect(page, "document.body.lastChild.offsetWidth + ' ' + (c.offsetWidth > 40)", "40 true");
    _ = try seenIn(page, 3);
    // (The other way round it runs until the pause is ready, which is longer than it takes.)
    try page.run("two.pause(); two.currentTime = 0");
    _ = try seenIn(page, 3);
    try expect(page, "document.body.lastChild.offsetWidth", "10");
    try page.run("two.playbackRate = 2; two.play()");
    try until(page, "document.body.lastChild.offsetWidth == 40");
}

test "an animation that is over does what it is asked to, and leaves with its element" {
    try helpers.onFreshThread(woken);
}

fn collected() !void {
    const page = try Page.open();
    defer page.close();
    // Nobody holds the animation of an element that has left, though it was over long before.
    try page.run("globalThis.there = 0; document.body.innerHTML = '<div id=a>a</div>'; globalThis.held = new WeakRef(a.animate({ width: ['10px', '30px'] }, { duration: 1, fill: 'forwards' })); " ++ turning);
    try until(page, "there == 1 && a.getAnimations()[0].playState == 'finished'");
    _ = try seenIn(page, 3);
    try page.run("a.remove()");
    _ = try seenIn(page, 3);
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the animation is collected")) {
        try page.run("collectNow()");
        _ = try page.browser.runEventLoopBlocking(5);
        const got = try page.evaluate("held.deref() === undefined");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
    }
    return error.NeverCollected;
}

test "an animation that is over is let go of with its element" {
    try helpers.onFreshThread(collected);
}
