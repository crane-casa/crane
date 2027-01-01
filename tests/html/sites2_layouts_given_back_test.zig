//! What is kept of a page's layout goes back when memory is short, whoever asked for it (GitHub #1529).
//!
//! Crane draws nothing, so it lays a page out when it is asked where something is, and keeps the boxes for the next question. A
//! snapshot of the accessibility tree asks of each scroll container whether the keyboard can scroll it, and the boxes of the whole page
//! stayed for as long as the page did: 4.7 MB for one of 22,000 nodes, behind a full collection and a critical notice too. They can be
//! made again, and are at the next question. What no layout makes stays: how far the page and its elements are scrolled.

const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const dom = @import("dom");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

const markup =
    \\document.body.innerHTML = `<style>* { margin: 0 } .cards { container-type: inline-size; width: 400px } @container (width > 300px) { .card { height: 30px } }</style>
    \\<div id=box style="width: 100px; height: 50px; overflow: auto"><div style="height: 500px">in it</div></div>
    \\<div class=cards><div class=card id=card style="width: 50%"></div></div>
    \\<iframe id=frame style="display: block; width: 200px; height: 100px; border: 0" srcdoc="<!doctype html><style>* { margin: 0 }</style><div id=inner style='width: 50%; height: 900px'>A text</div>"></iframe>
    \\<div id=last style="height: 3000px; width: 70px">A text</div>`;
    \\globalThis.place = (e) => { const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height].join(' '); };
    \\globalThis.inner = () => frame.contentDocument.getElementById('inner');
    \\globalThis.where = () => [box, card, frame, last, inner()].map(place).join(', ') + '; ' + [box.scrollTop, scrollY, frame.contentWindow.scrollY].join(' ');
;

/// Scrolled: the box by 120, the page by 40, the frame's page by 60.
const placed = "0 -40 100 50, 0 10 200 30, 0 40 200 100, 0 140 70 3000, 0 -60 100 900; 120 40 60";

const Opened = struct {
    page: helpers.Page,
    browser: *platform.BrowserPlatform,

    fn open() !Opened {
        const page = try helpers.Page.open();
        errdefer page.close();
        try page.run(markup);
        try page.settle();
        try page.run("box.scrollTop = 120; scrollTo(0, 40); frame.contentWindow.scrollTo(0, 60);");
        try page.settle();
        return .{ .page = page, .browser = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform };
    }

    fn expectPlaced(self: Opened) !void {
        const got = try self.page.evaluate("where()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(placed, got);
    }

    /// How often a document was laid out as a whole for `where()`: not once while its boxes are kept.
    fn laidOut(self: Opened) !u64 {
        const before = platform.adapter.layoutFullPasses(self.browser);
        try self.expectPlaced();
        return platform.adapter.layoutFullPasses(self.browser) - before;
    }

    /// Whether the page's boxes are kept.
    fn kept(self: Opened) !bool {
        const document = (self.page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        return platform.currentLayout(self.browser, dom.layout_source.nodeId(document)) != 0;
    }

    fn untilTheyWent(self: Opened) !void {
        const waiting: give_up.Deadline = .default();
        while (try self.kept()) {
            if (!waiting.on("the boxes to go back")) return error.TheBoxesStay;
            try self.page.turn();
        }
    }
};

fn shortOfMemory() !void {
    const opened = try Opened.open();
    defer opened.page.close();
    try opened.expectPlaced();
    try testing.expectEqual(0, try opened.laidOut());
    // A warning takes nothing.
    opened.page.browser.notifyMemoryPressure(.warning);
    try opened.page.settle();
    try testing.expectEqual(0, try opened.laidOut());
    // A critical notice takes the page's boxes and its frame's, and the next question makes both again, each in its place.
    for (0..2) |_| {
        opened.page.browser.notifyMemoryPressure(.critical);
        try opened.page.settle();
        try testing.expectEqual(2, try opened.laidOut());
        try testing.expectEqual(0, try opened.laidOut());
    }
    // What changes meanwhile is in the next layout.
    opened.page.browser.notifyMemoryPressure(.critical);
    try opened.page.settle();
    try opened.page.run("box.before(document.createElement('p')); box.previousSibling.style.height = '7px'; card.style.width = '25%'; inner().style.height = '800px'; box.previousSibling.remove(); card.style.width = '50%'; inner().style.height = '900px';");
    try opened.expectPlaced();
    // A page that nobody has asked about, and nothing to give back.
    opened.page.browser.notifyMemoryPressure(.critical);
    opened.page.browser.notifyMemoryPressure(.critical);
    try opened.page.settle();
    try testing.expectEqual(2, try opened.laidOut());
}

test "the boxes of a page and of its frame go back at a critical notice, and the scroll positions stay" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(shortOfMemory);
}

fn unasked() !void {
    const opened = try Opened.open();
    defer opened.page.close();
    const loop = opened.page.browser.event_loop orelse return error.NoEventLoop;
    // A page that is never at rest itself: a clock in it goes on.
    try opened.page.run("globalThis.ticks = 0; setInterval(() => { ticks++; }, 1);");
    try opened.expectPlaced();
    // Not asked about, but not for long enough.
    loop.layout_rest_ns = std.math.maxInt(i64);
    for (0..3) |_| try opened.page.turn();
    try testing.expect(try opened.kept());
    try testing.expectEqual(0, try opened.laidOut());
    // For long enough now; and again.
    loop.layout_rest_ns = 0;
    for (0..2) |_| {
        try opened.untilTheyWent();
        try testing.expectEqual(2, try opened.laidOut());
    }
    // The loop wakes for no page whose boxes went.
    try opened.untilTheyWent();
    try testing.expectEqual(null, loop.layouts_due_ns);
}

test "they go back when nobody has asked where something is for long, whatever else the page does" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(unasked);
}

fn observed() !void {
    const opened = try Opened.open();
    defer opened.page.close();
    try opened.page.run("globalThis.heard = []; new ResizeObserver((all) => heard.push('size ' + all[0].contentRect.width)).observe(card); new IntersectionObserver((all) => heard.push('seen ' + all[0].isIntersecting)).observe(last); addEventListener('scroll', () => heard.push('scroll'));");
    try opened.page.settle();
    try opened.expectPlaced();
    const before = platform.adapter.layoutPasses(opened.browser);
    opened.page.browser.notifyMemoryPressure(.critical);
    try opened.page.settle();
    for (0..3) |_| try opened.page.turn();
    // Whoever waits for a change of a box is told of none, and has none made to find that out.
    try testing.expectEqual(before, platform.adapter.layoutPasses(opened.browser));
    try opened.page.run("card.style.width = '25%'");
    try opened.page.settle();
    const heard = try opened.page.evaluate("heard.join(', ')");
    defer testing.allocator.free(heard);
    try testing.expectEqualStrings("size 200, seen true, size 100", heard);
}

test "whoever waits for a change of a box hears of the next one, and of nothing that went back" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(observed);
}
