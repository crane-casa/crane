//! Lane speedo1 (GitHub #1543): what a transition costs from its start to its cancel, on a page that starts many at once: a list's
//! rows, each with a transition of its colour, that a class or a removal ends again.
//!
//! - A transition runs from one computed value to another, and both are kept: no cascade computes its keyframes again. (Two for
//!   each transition of each style of its element: 80,000 cycles.)
//! - A style that reads who animates what after each start finds the index built again for that element alone. (For every animation
//!   of the tab: a hundred starts went through five thousand.)
//! - Its events are made when they are sent and somebody hears them, with the time at which they were queued.
//! - None of it shows: the values between, events, and what a script does to the transition's effect are as they were.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const browser_mod = @import("browser");
const give_up = @import("give_up");
const Browser = browser_mod.Browser;

const Page = struct {
    browser: *Browser,

    fn open() !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(
            \\<!doctype html><style>
            \\#rows > p { opacity: 1; transition: opacity 100s linear; }
            \\#rows.on > p { opacity: 0; }
            \\#e { color: rgb(0, 0, 0); font-size: 10px; line-height: 2em; width: 5em; margin-left: 0; --x: 1; }
            \\#e.on { color: rgb(200, 100, 0); font-size: 20px; width: 10em; margin-left: 100px; --x: 2; }
            \\#e.each { transition: all 100s linear; }
            \\</style><body><div id=rows></div><div id=e>text</div><script>
            \\globalThis.e = document.getElementById('e'); globalThis.rows = document.getElementById('rows');
            \\globalThis.fill = (n) => { rows.className = ''; rows.replaceChildren(...Array.from({ length: n }, () => document.createElement('p'))); return n; };
            \\globalThis.styles = () => [...rows.children].map((p) => getComputedStyle(p).opacity).join();
            \\globalThis.all = () => document.getAnimations();
            \\// Every transition of the page at `ms`, standing still.
            \\globalThis.at = (ms) => all().forEach((a) => { a.pause(); a.currentTime = ms; });
            \\</script>
        , .{ .base_url = "https://speedo1.test/" });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn answer(self: Page, source: []const u8) ![]u8 {
        const context = self.browser.current_context orelse return error.NoPage;
        return context.evaluateScriptToString(source, testing.allocator);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const got = try self.answer(source);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }

    /// The loop runs until `source` is true.
    fn until(self: Page, source: []const u8) !void {
        const deadline = give_up.Deadline.default();
        while (true) {
            const got = try self.answer(source);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            try deadline.check(source);
            _ = try self.browser.runEventLoopBlocking(20);
        }
    }
};

test "a transition's two values are cascaded once, and the index is built again for the element that starts one" {
    const page = try Page.open();
    defer page.close();
    const rows = 40;
    try page.expect("fill(40); styles() === Array(40).fill('1').join()", "true");
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    // Each start is read back at once: the start value.
    try page.expect("rows.className = 'on'; styles() === Array(40).fill('1').join()", "true");
    try page.expect("all().length", "40");
    try testing.expectEqual(@as(u64, 0), counts.keyframe_cascades);
    // One for each start, and once more where the first asked for all.
    try testing.expect(counts.effects_indexed >= rows);
    if (counts.effects_indexed > 4 * rows) {
        std.debug.print("{d} effects were put in the index for {d} transitions\n", .{ counts.effects_indexed, rows });
        return error.IndexBuiltForAll;
    }
    try page.expect("at(25000); styles() === Array(40).fill('0.75').join()", "true");
    // One of them ends, and the others are where they were.
    counts = .{};
    try page.expect("rows.children[3].remove(); rows.children[5].style.transition = 'none'; styles() === Array(39).fill('0.75').with(5, '0').join()", "true");
    try testing.expectEqual(@as(u64, 0), counts.keyframe_cascades);
}

test "a transition that a frame starts has one style for that frame, for its layout and for a script behind it too" {
    // GitHub #2253. The start time that it gets at the frame's end leaves it where it was: at its beginning. (In steps, so that no later
    // frame moves it either.)
    const page = try Page.open();
    defer page.close();
    try page.expect("fill(40); for (const p of rows.children) p.style.transitionTimingFunction = 'steps(2, end)'; rows.offsetHeight; styles() === Array(40).fill('1').join()", "true");
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    try page.expect(
        \\globalThis.frames = 0; globalThis.read = [];
        \\const frame = () => { frames++; if (frames < 4) requestAnimationFrame(frame); setTimeout(() => read.push(rows.offsetHeight === rows.scrollHeight && styles() === Array(40).fill('1').join())); };
        \\rows.className = 'on'; requestAnimationFrame(frame); 'asked'
    , "asked");
    try page.until("read.length >= 4");
    try page.expect("read.join() + ' ' + all().length + ' ' + all().every((a) => a.startTime !== null && !a.pending)", "true,true,true,true 40 true");
    try testing.expectEqual(@as(u64, 40), counts.animated_styles + counts.styles_moved);
}

test "the values between are those of the computed ends, in the order in which one needs the other" {
    const page = try Page.open();
    defer page.close();
    try page.expect("getComputedStyle(e).color; e.className = 'each'; getComputedStyle(e).color; e.className = 'each on'; getComputedStyle(e).color", "rgb(0, 0, 0)");
    // The width is 5em and 10em of the font's size then: 50 and 200 pixels. The line's height is 2em of the size that the font has now.
    try page.expect(
        \\globalThis.said = () => { const s = getComputedStyle(e); return [s.color, s.fontSize, s.width, s.marginLeft, s.lineHeight].join(' '); }; at(50000); said()
    , "rgb(100, 50, 0) 15px 125px 50px 30px");
    try page.expect("at(0); said()", "rgb(0, 0, 0) 10px 50px 0px 20px");
    try page.expect("at(99999.999); said()", "rgb(200, 100, 0) 20px 200px 100px 40px");
    // A script gives the effects something of its own.
    try page.expect("at(50000); const own = all().find((a) => a.transitionProperty === 'margin-left'); own.effect.composite = 'add'; said()", "rgb(100, 50, 0) 15px 125px 150px 30px");
    try page.expect("own.effect.composite = 'replace'; own.effect.updateTiming({ easing: 'steps(2, start)' }); said()", "rgb(100, 50, 0) 15px 125px 100px 30px");
    try page.expect("own.effect.updateTiming({ easing: 'linear' }); own.effect.setKeyframes({ marginLeft: ['0px', '1em'] }); said()", "rgb(100, 50, 0) 15px 125px 7.5px 30px");
    // An effect that is given to another element, and one that an animation takes.
    try page.expect("rows.append(document.createElement('p')); const p = rows.firstChild; own.effect.target = p; const s = getComputedStyle(p); s.marginLeft + ' ' + said()", "8px rgb(100, 50, 0) 15px 125px 100px 30px");
    try page.expect("own.effect = null; s.marginLeft + ' ' + said()", "0px rgb(100, 50, 0) 15px 125px 100px 30px");
    // They reverse from where they are, the margin from its end: its transition has no effect any more.
    try page.expect("all().forEach((a) => a.play()); at(50000); e.className = 'each'; at(0); said()", "rgb(100, 50, 0) 15px 125px 100px 30px");
}

test "the events of transitions are made for a listener, with what was so when they were queued" {
    const page = try Page.open();
    defer page.close();
    try page.expect("fill(20); styles(); 'filled'", "filled");
    {
        var counts: dom.work_counts.Counts = .{};
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.expect("globalThis.frames = 0; rows.className = 'on'; styles(); requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(() => { frames = 3; }))); 'started'", "started");
        try page.until("frames === 3");
        try page.expect("globalThis.frames = 0; rows.replaceChildren(); requestAnimationFrame(() => requestAnimationFrame(() => { frames = 2; })); 'removed'", "removed");
        try page.until("frames === 2");
        try testing.expectEqual(@as(u64, 0), counts.style_events_made);
    }
    // One listener on the way of all of them, and one of the name that the event had once.
    try page.expect(
        \\fill(2); styles(); globalThis.heard = [];
        \\const say = (event) => heard.push([event.type, event.constructor.name, event.target === rows.children[1] ? 'second' : event.target === rows.children[0] ? 'first' : event.target.localName, event.propertyName, event.elapsedTime, JSON.stringify(event.pseudoElement), event.isTrusted, event.bubbles, event.cancelable, event.animation instanceof CSSTransition].join(' '));
        \\for (const type of ['transitionrun', 'transitionstart', 'transitioncancel']) document.addEventListener(type, say);
        \\rows.addEventListener('webkitTransitionEnd', say);
        \\rows.className = 'on'; styles(); 'on'
    , "on");
    try page.until("heard.length >= 4");
    try page.expect("heard.sort().join('; ')", "transitionrun TransitionEvent first opacity 0 \"\" true true false true; transitionrun TransitionEvent second opacity 0 \"\" true true false true; transitionstart TransitionEvent first opacity 0 \"\" true true false true; transitionstart TransitionEvent second opacity 0 \"\" true true false true");
    try page.expect("heard.length = 0; all()[0].finish(); 'finished'", "finished");
    try page.until("heard.length >= 1");
    try page.expect("heard.join()", "webkitTransitionEnd TransitionEvent first opacity 100 \"\" true true false true");
    // A cancel is told of in the next frame, to a listener that came after it too.
    try page.expect(
        \\// wall-clock: lower bound: the event's time is not before a reading made before the cancel, and a reading made after it is not before that.
        \\heard.length = 0; const last = rows.children[1]; const from = performance.now(); last.style.transition = 'none'; getComputedStyle(last).opacity; const to = performance.now();
        \\last.addEventListener('transitioncancel', (event) => heard.push('its own, when it was cancelled: ' + (event.timeStamp >= from - 0.2 && event.timeStamp <= to + 0.2))); 'cancelled'
    , "cancelled");
    try page.until("heard.length >= 2");
    try page.expect("heard.length + ' ' + heard[0] + '; ' + heard[1].split(' ').slice(0, 4).join(' ')", "2 its own, when it was cancelled: true; transitioncancel TransitionEvent second opacity");
}
