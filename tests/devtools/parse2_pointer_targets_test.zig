//! Whom a pointer reaches, and what it has done when it lets go: the text of an element that has no box (`display: contents`), what a shadow
//! tree shows, a finger that has scrolled, and a drag that selects no more (WPT shadow-dom/DocumentOrShadowRoot-prototype-elementFromPoint.html,
//! dom/events/scrolling/scrollend-event-for-user-scroll.html, selection/canvas-drag.html, selection/textcontrols/focus.html). The presses are
//! Chrome 160's and Firefox 162's (wpt-results/lanes/parse2/evidence/drag-canvas-focus-chrome-firefox-linux1.txt).
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Fixture = events.Fixture;

const pages = [_]events.Page{
    .{
        "/hits",
        \\<!doctype html><title>hits</title><style>* { margin: 0 } body { font: 10px/20px Ahem } div { height: 20px } .c { display: contents }</style>
        \\<div id=d0><a id=link class=c href="#there">link</a></div>
        \\<div id=d1><b id=outer class=c>o<i id=inner class=c>inner</i></b></div>
        \\<div id=d2><a class=c style="pointer-events: none">none</a></div>
        \\<div id=d3><a class=c inert>inert</a></div>
        \\<div id=d4>text<a class=c></a></div>
        \\<div id=d5><x-b id=slotted>label</x-b></div>
        \\<div id=d6><x-s id=plain></x-s></div>
        \\<script>
        \\const name = e => e === null ? 'null' : e.id || e.localName;
        \\slotted.attachShadow({ mode: 'open' }).innerHTML = '<button id=button style="border: 0; padding: 0; height: 20px; font: inherit"><slot id=slot></slot></button>';
        \\plain.attachShadow({ mode: 'open' }).innerHTML = '<style>:host { display: block }</style><span id=span>span</span><slot id=fallback>back</slot>text';
        \\at = (root, x, line) => name(root.elementFromPoint(x, line * 20 + 5));
        \\all = (root, x, line) => root.elementsFromPoint(x, line * 20 + 5).map(name).join(' ');
        \\clicks = [];
        \\for (const e of [link, inner, d2, d3, slotted, slotted.shadowRoot.getElementById('button')]) e.addEventListener('click', event => { clicks.push(name(e) + ' of ' + name(event.target)); event.preventDefault(); });
        \\</script>
        ,
        "",
    },
    .{
        "/finger",
        \\<!doctype html><title>finger</title><style>* { margin: 0 } #box { width: 200px; height: 100px; overflow: auto } p { height: 900px }</style>
        \\<div id=box><p>box</p></div><p>page</p>
        \\<script>said = []; for (const target of [box, document]) for (const type of ['scroll', 'scrollend']) target.addEventListener(type, () => said.push((target.id || 'page') + ' ' + type)); heard = () => said.splice(0).join('; ');</script>
        ,
        "",
    },
    .{
        "/drag",
        \\<!doctype html><title>drag</title><style>* { margin: 0 } body { font: 10px/20px Ahem } canvas, video { width: 100px; height: 20px; vertical-align: top }</style>
        \\<p id=words>some words</p><p id=pictures>a<canvas id=c></canvas>b<video id=v></video>c</p><textarea id=t style="display: block">Hello</textarea>
        \\<script>sel = () => { const s = getSelection(); return s.rangeCount ? (s.anchorNode.data ?? s.anchorNode.localName) + ' ' + s.anchorOffset + '-' + s.focusOffset : 'none'; };</script>
        ,
        "",
    },
};

fn mouse(f: *Fixture, what: []const u8, x: i32, y: i32) !void {
    const held = !std.mem.eql(u8, what, "mouseReleased") and !std.mem.eql(u8, what, "mouseMoved free");
    const kind = if (held) what else if (std.mem.startsWith(u8, what, "mouseMoved")) "mouseMoved" else what;
    _ = try f.call("Input.dispatchMouseEvent", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"type\":\"{s}\",\"x\":{d},\"y\":{d},\"button\":\"left\",\"buttons\":{d},\"clickCount\":1}}", .{ kind, x, y, @intFromBool(held) }));
}

fn click(f: *Fixture, x: i32, y: i32) !void {
    try mouse(f, "mouseMoved free", x, y);
    try mouse(f, "mousePressed", x, y);
    try mouse(f, "mouseReleased", x, y);
}

fn touch(f: *Fixture, what: []const u8, y: ?i32) !void {
    const arena = f.arena_state.allocator();
    const points = if (y) |at| try std.fmt.allocPrint(arena, "{{\"x\":50,\"y\":{d}}}", .{at}) else "";
    _ = try f.call("Input.dispatchTouchEvent", try std.fmt.allocPrint(arena, "{{\"type\":\"{s}\",\"touchPoints\":[{s}]}}", .{ what, points }));
}

/// What the page has heard, two updates of its rendering from now.
fn heard(f: *Fixture) ![]const u8 {
    const answer = try f.call("Runtime.evaluate", "{\"expression\":\"new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(heard()))))\",\"awaitPromise\":true,\"returnByValue\":true}");
    return f.arena_state.allocator().dupe(u8, cdp.stringAt(answer, "result.value") orelse "no answer");
}

test "a text in an element without a box is hit for that element, and a shadow root names what is in its own tree" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/hits");
    for ([_][2][]const u8{
        .{ "at(document, 5, 0) + ', ' + all(document, 5, 0)", "link, link d0 body html" },
        .{ "at(document, 5, 1) + ', ' + all(document, 15, 1)", "outer, inner d1 body html" },
        .{ "at(document, 5, 2) + ' ' + at(document, 5, 3) + ' ' + at(document, 5, 4)", "d2 d3 d4" },
        // A text in a slot is its host's child, and the host is around the button that has the slot.
        .{ "at(document, 5, 5) + ' ' + at(slotted.shadowRoot, 5, 5) + ', ' + all(slotted.shadowRoot, 5, 5)", "slotted slotted, button slotted d5 body html" },
        .{ "at(document, 5, 6) + ' ' + all(document, 5, 6)", "plain plain d6 body html" },
        .{ "[5, 45, 85].map(x => at(plain.shadowRoot, x, 6)).join(' ') + ', ' + all(plain.shadowRoot, 5, 6)", "span fallback plain, span plain d6 body html" },
        .{ "String(plain.shadowRoot.elementFromPoint(-1, 5))", "null" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try testing.expectEqualStrings(row[1], try f.evaluate(row[0]));
    }
    // A press goes where the page shows the text: through the button that has the slot.
    for ([_]struct { i32, []const u8 }{ .{ 0, "link of link" }, .{ 1, "inner of inner" }, .{ 2, "d2 of d2" }, .{ 3, "d3 of d3" }, .{ 5, "button of slot, slotted of slotted" } }) |row| {
        errdefer std.debug.print("line {d}\n", .{row[0]});
        try click(&f, if (row[0] == 1) 15 else 5, row[0] * 20 + 5);
        try testing.expectEqualStrings(row[1], try f.evaluate("clicks.splice(0).join(', ')"));
    }
}

test "a finger's scroll is completed when it lifts, in a box and in the page" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/finger");
    for ([_]struct { i32, []const u8 }{ .{ 90, "box" }, .{ 300, "page" } }) |row| {
        const arena = f.arena_state.allocator();
        errdefer std.debug.print("{s}\n", .{row[1]});
        try touch(&f, "touchStart", row[0]);
        try touch(&f, "touchMove", row[0] - 40);
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s} scroll", .{row[1]}), try heard(&f));
        try testing.expectEqualStrings("", try heard(&f));
        try touch(&f, "touchMove", row[0] - 60);
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s} scroll", .{row[1]}), try heard(&f));
        try touch(&f, "touchEnd", null);
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s} scrollend", .{row[1]}), try heard(&f));
    }
    // One that scrolls nothing, and one that the page scrolls while it is down.
    try touch(&f, "touchStart", 50);
    try touch(&f, "touchEnd", null);
    try testing.expectEqualStrings("", try heard(&f));
    try touch(&f, "touchStart", 50);
    try f.run("scrollTo(0, 200)");
    try testing.expectEqualStrings("page scroll; page scrollend", try heard(&f));
    try touch(&f, "touchCancel", null);
}

test "a press on a canvas or a video selects nothing, and a drag selects no more once the page has moved the focus" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/drag");
    const Drag = struct { before: []const u8 = "0", from: i32, y: i32, during: ?[]const u8 = null, to: i32, end: []const u8 };
    for ([_]Drag{
        .{ .from = 5, .y = 10, .to = 45, .end = "some words 1-5" },
        // Over the canvas, over the video, out of it to the letter behind it.
        .{ .from = 15, .y = 30, .to = 105, .end = "none" },
        .{ .from = 125, .y = 30, .to = 215, .end = "none" },
        .{ .from = 125, .y = 30, .to = 239, .end = "none" },
        // What was selected stays.
        .{ .before = "getSelection().setBaseAndExtent(words.firstChild, 0, words.firstChild, 4)", .from = 15, .y = 30, .to = 105, .end = "some words 0-4" },
        // The page gives the focus to a field while the button is down.
        .{ .from = 5, .y = 10, .during = "t.focus()", .to = 45, .end = "body 2-2" },
        .{ .before = "t.focus()", .from = 5, .y = 10, .during = "document.title = 'x'", .to = 45, .end = "some words 1-5" },
    }) |drag| {
        errdefer std.debug.print("{s}, from {d}, {d} to {d}\n", .{ drag.before, drag.from, drag.y, drag.to });
        try f.run("getSelection().removeAllRanges(), document.activeElement.blur()");
        try f.run(drag.before);
        try mouse(&f, "mouseMoved free", drag.from, drag.y);
        try mouse(&f, "mousePressed", drag.from, drag.y);
        if (drag.during) |script| try f.run(script);
        try mouse(&f, "mouseMoved", @divFloor(drag.from + drag.to, 2), drag.y);
        try mouse(&f, "mouseMoved", drag.to, drag.y);
        try mouse(&f, "mouseReleased", drag.to, drag.y);
        try testing.expectEqualStrings(drag.end, try f.evaluate("sel()"));
    }
}
