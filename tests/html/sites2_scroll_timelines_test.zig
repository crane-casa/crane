//! Animations that the scrolling drives (Scroll-driven Animations 1; GitHub #1657): `animation-timeline: scroll()` and `view()`, the names, the ranges, and the timelines that a script makes. Crane read
//! the properties and ran such an animation by the document's time, in which it has no duration: it showed its end, wherever the page was.
//!
//! The rows are in sites2_scroll_timelines.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const dom = @import("dom");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

/// Each row of `scrollTimelines[list]`.
fn rowsOf(comptime list: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sites2_scroll_timelines.js"));
    const text = try page.evaluate("scrollTimelines." ++ list ++ ".length");
    defer testing.allocator.free(text);
    var wrong: usize = 0;
    for (0..try std.fmt.parseInt(usize, text, 10)) |i| {
        var buffer: [256]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "globalThis.said = 'nothing'; {{ const n = scrollTimelines." ++ list ++ "[{d}], want = scrollTimelines.want(n); scrollTimelines.run(n).then((v) => {{ said = v === want ? '' : `${{n}}: ${{v}} (and not ${{want}})`; }}); }}", .{i}));
        try page.settle();
        const said = try page.evaluate("said");
        defer testing.allocator.free(said);
        if (said.len == 0) continue;
        wrong += 1;
        std.debug.print("{s}\n", .{said});
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

fn everyRow() !void {
    try rowsOf("names");
}

fn everyStuckRow() !void {
    try rowsOf("stuck");
}

test "a view timeline knows when a box that sticks stands still (GitHub #2228)" {
    try helpers.onFreshThread(everyStuckRow);
}

test "an animation goes with the scrolling of what its timeline names" {
    try helpers.onFreshThread(everyRow);
}

/// Nothing is scrolled and nothing changes: no frame is asked for, though the animation is one that runs.
fn atRest() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = `<style>@keyframes in { from { opacity: 0 } }</style><div id=s style="height: 100px; overflow: auto"><div id=t style="height: 100px; margin: 200px 0; animation: in linear; animation-timeline: view()"></div></div>`;
        \\s.scrollTop = 150;
    );
    try page.settle();
    {
        var counts: dom.work_counts.Counts = .{};
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        // As long as six frames, if one asked for the next.
        try page.run("globalThis.left = 6; (function go() { if (left-- > 0) setTimeout(go, 20); })()");
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the timers")) {
            const left = try page.evaluate("left");
            defer testing.allocator.free(left);
            if (std.mem.eql(u8, left, "-1")) break;
            _ = try page.browser.runEventLoopBlocking(5);
        } else return error.NeverHappened;
        try testing.expectEqual(@as(usize, 0), counts.animations_seen);
    }
    const answer = try page.evaluate("[getComputedStyle(t).opacity, t.getAnimations()[0].playState].join(' ')");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("0.25 running", answer);
}

test "an animation that the scrolling drives asks for no frame while nothing is scrolled" {
    try helpers.onFreshThread(atRest);
}

/// A page takes out what it animated, and keeps nothing of it: the animations, their timelines and the elements are collected.
fn letGo() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = `<style>@keyframes in { from { opacity: 0 } } .v { height: 100px; animation: in linear; animation-timeline: view() }</style><div id=s style="height: 100px; overflow: auto">${'<div class=v></div>'.repeat(20)}</div>`;
        \\globalThis.refs = [];
        \\(() => { for (const e of s.querySelectorAll('.v')) { const a = e.animate({ width: ['0px', '10px'] }, { timeline: new ViewTimeline({ subject: e }) }); refs.push(new WeakRef(e), new WeakRef(a), new WeakRef(a.timeline), new WeakRef(e.getAnimations()[0].timeline)); } })();
    );
    try page.settle();
    try page.run("s.remove()");
    try page.settle();
    try page.run("collectNow()");
    try page.settle();
    try page.run("collectNow()");
    const answer = try page.evaluate("refs.length + ' ' + refs.filter((r) => r.deref()).length");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("80 0", answer);
}

test "what the scrolling drove is collected with the elements that a page takes out" {
    try helpers.onFreshThread(letGo);
}

/// The texts and the numbers that a script gives for a range or a place, taken or refused, are its call's.
fn given() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var leaked: usize = 0;
    {
        const page = try helpers.Page.open();
        defer page.close();
        page.browser.scope.heap_leak_count_out = &leaked;
        try page.run(
            \\globalThis.refused = 0;
            \\document.body.innerHTML = '<div id=t></div>';
            \\const range = (offset) => ({ rangeName: 'entry-crossing', offset });
            \\const a = t.animate([{ offset: 'entry-crossing 10%', opacity: 0 }, { offset: range(CSS.percent(20)), opacity: 1 }], { timeline: new ViewTimeline({ subject: t, inset: ['auto', CSS.percent(10)] }), rangeStart: range(CSS.percent(10)), rangeEnd: 'entry-crossing 50%' });
            \\for (const r of [range(CSS.percent(1)), 'entry-crossing 2%', CSS.percent(3), 'normal', range(CSS.em(1)), CSS.em(1), 'nowhere 1%']) for (const end of ['rangeStart', 'rangeEnd']) try { a[end] = r; } catch { refused++; }
            \\for (const offset of [range(CSS.px(1)), 'nowhere 1%', { rangeName: 'nowhere', offset: CSS.percent(1) }]) try { t.animate([{ offset }]); } catch { refused++; }
            \\for (const inset of ['1em', ['auto', 'none'], []]) try { new ViewTimeline({ subject: t, inset }); } catch { refused++; }
        );
        try page.settle();
        const refused = try page.evaluate("refused");
        defer testing.allocator.free(refused);
        try testing.expectEqualStrings("12", refused);
    }
    try testing.expectEqual(@as(usize, 0), leaked);
}

test "what a script gives for a range or a keyframe's place goes with its call" {
    try helpers.onFreshThread(given);
}

/// Boxes that lose the name of their timeline together: each but the first has a style then that is known from another (dom.style.restyle_memo). Debug builds make such a style anew to
/// compare the two, but for this page, where it is taken as other builds take it.
fn asAnotherDid() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing") or @import("builtin").mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = `<style>@keyframes wide { to { width: 200px } } #scope { timeline-scope: --t } .on .s { scroll-timeline-name: --t } .late .s::before { content: 'x'; view-timeline-name: --t }
        \\  #t { width: 0; animation: wide linear; animation-timeline: --t } .s { height: 100px; overflow: auto } .s i { display: block; height: 200px }</style>
        \\  <div id=scope><div id=t></div>${'<div class=s><i></i></div>'.repeat(40)}</div>`;
        \\globalThis.boxes = [...document.querySelectorAll('.s')]; boxes.forEach((s, i) => { s.scrollTop = 2 * i; });
        \\for (let i = 0; i < 6; i++) { scope.classList.toggle('on'); scope.clientHeight; scope.classList.toggle('late'); scope.clientHeight; }
        \\globalThis.now = () => { const l = t.getAnimations()[0].timeline; return `${getComputedStyle(t).width} ${l ? l.constructor.name + ' ' + boxes.indexOf(l.subject ?? l.source) : 'none'}`; };
    );
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    (engine.rare orelse return error.NoRareState).takes_known = true;
    for ([_][3][]const u8{
        .{ "a name for all", "scope.className = 'on'", "156px ScrollTimeline 39" },
        .{ "for none", "scope.className = ''", "0px none" },
        .{ "for their ::before", "scope.className = 'late'", "0px ViewTimeline 39" },
        .{ "for none again", "scope.className = ''", "0px none" },
        .{ "for one of them", "boxes[5].style.scrollTimelineName = '--t'", "20px ScrollTimeline 5" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try page.run(row[1]);
        try page.settle();
        const got = try page.evaluate("now()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(row[2], got);
    }
}

/// An animation that waits for a name that nobody has asks for no frame.
fn forNobody() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<style>@keyframes in { from { opacity: 0 } } #t { animation: in linear; animation-timeline: --nobody }</style><div id=t></div>'");
    // (It fails where the page never comes to rest.)
    try page.settle();
    const answer = try page.evaluate("[getComputedStyle(t).opacity, t.getAnimations()[0].timeline, t.getAnimations()[0].playState].join(' ')");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("1  running", answer);
}

test "an animation that waits for a name that nobody has asks for no frame" {
    try helpers.onFreshThread(forNobody);
}

test "a box that loses the name of its timeline has lost it, though its style is known from another" {
    try helpers.onFreshThread(asAnotherDid);
}
