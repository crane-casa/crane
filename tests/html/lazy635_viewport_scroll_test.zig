//! The viewport scrolls in the emulated layout ([rulings lazy635-2,
//! lazy635-5]): window.scroll/scrollTo/scrollBy perform a scroll of the
//! viewport clamped to its scrolling area (CSSOM View 1, "scroll an element"
//! steps 2-3 for the viewport's scrolling box), geometry reads follow the
//! scroll position (getBoundingClientRect is in viewport coordinates), and
//! Element.scrollIntoView scrolls the viewport by "determine the
//! scroll-into-view position" (block start, end, center, nearest).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");

/// Run `body` on a thread of its own: each test starts its own Browser, and
/// a test directory is one process.
fn onFreshThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,
        fn thread(self: *@This()) void {
            body() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                self.failure = err;
            };
        }
    };
    var state: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&state});
    thread.join();
    if (state.failure) |err| return err;
}

const Page = struct {
    browser: *browser_mod.Browser,

    fn open(markup: []const u8) !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(markup, .{ .base_url = "http://lazy635.test/scroll.html" });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn run(self: Page, source: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const value = try context.evaluateScriptToString(source, testing.allocator);
        testing.allocator.free(value);
    }

    fn expectEval(self: Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
        try testing.expectEqualStrings(expected, got);
    }
};

/// 3000 px of content: b is the 100 px block whose top is at 1000 px.
const tall_page =
    \\<!doctype html><body style="margin:0">
    \\<div id=a style="height:1000px"></div>
    \\<div id=b style="height:100px"></div>
    \\<div style="height:1900px"></div>
    \\<script>globalThis.b = document.getElementById('b');</script>
;

fn scrollToClampsAndGeometryFollows() !void {
    const page = try Page.open(tall_page);
    defer page.close();
    try page.run("scrollTo(0, 500)");
    try page.expectEval("[scrollY, pageYOffset, document.documentElement.scrollTop, b.getBoundingClientRect().top].join()", "500,500,500,500");
    // Past the end: the scrolling area less the viewport.
    try page.run("scrollTo(0, 1e9)");
    try page.expectEval("String(scrollY === document.documentElement.scrollHeight - innerHeight && scrollY === 3000 - innerHeight)", "true");
    try page.expectEval("String(b.getBoundingClientRect().top === 1000 - scrollY)", "true");
    // scrollBy from there adds to the clamped position.
    try page.run("scrollBy(0, -100)");
    try page.expectEval("String(scrollY === 2900 - innerHeight)", "true");
    // Before the start: 0.
    try page.run("scrollTo(0, -50)");
    try page.expectEval("String(scrollY)", "0");
}

test "window.scrollTo and scrollBy clamp the viewport's scroll position to its scrolling area, and getBoundingClientRect follows it" {
    try onFreshThread(scrollToClampsAndGeometryFollows);
}

fn shortDocumentDoesNotScroll() !void {
    const page = try Page.open(
        \\<!doctype html><body style="margin:0"><div style="height:10px"></div>
    );
    defer page.close();
    try page.run("scrollTo(0, 100); scrollBy(50, 50)");
    try page.expectEval("[scrollX, scrollY].join()", "0,0");
}

test "a document no taller or wider than the viewport does not scroll" {
    try onFreshThread(shortDocumentDoesNotScroll);
}

/// Turn the loop until `condition` is true.
fn until(page: Page, condition: []const u8) !void {
    const context = page.browser.current_context orelse return error.NoPage;
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        const got = try context.evaluateScriptToString(condition, testing.allocator);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try page.browser.runEventLoopBlocking(10);
    }
    std.debug.print("never true: {s}\n", .{condition});
    return error.ConditionNeverMet;
}

fn clampedScrollFiresNoEvent() !void {
    const page = try Page.open(tall_page ++
        \\<script>
        \\globalThis.events = [];
        \\addEventListener('scroll', () => events.push('scroll'));
        \\</script>
    );
    defer page.close();
    // Past the end: one scroll, to the maximum.
    try page.run("scrollTo(0, 1e9); requestAnimationFrame(() => events.push('raf1'))");
    try until(page, "events.includes('raf1')");
    try page.expectEval("events.join()", "scroll,raf1");
    // Past the end again: the position stays, so no scroll event ("if
    // position is the same as the viewport's current scroll position ...
    // abort").
    try page.run("events.length = 0; scrollTo(0, 5e9); scrollBy(0, 100); requestAnimationFrame(() => events.push('raf2'))");
    try until(page, "events.includes('raf2')");
    try page.expectEval("events.join()", "raf2");
}

test "a scroll past the end of the scrolling area lands at its end once, and a scroll that leaves the position where it is fires no scroll event" {
    try onFreshThread(clampedScrollFiresNoEvent);
}

fn unscrollablePageFiresNoEvent() !void {
    const page = try Page.open(
        \\<!doctype html><body style="margin:0"><div style="height:10px"></div>
        \\<script>
        \\globalThis.events = [];
        \\addEventListener('scroll', () => events.push('scroll'));
        \\</script>
    );
    defer page.close();
    try page.run("scrollTo(0, 100); scrollBy(40, 40); requestAnimationFrame(() => events.push('raf'))");
    try until(page, "events.includes('raf')");
    try page.expectEval("events.join()", "raf");
}

test "scrolling a page that has nothing to scroll fires no scroll event" {
    try onFreshThread(unscrollablePageFiresNoEvent);
}

fn scrollIntoViewAligns() !void {
    const page = try Page.open(tall_page);
    defer page.close();
    // block "start" (the default): b's top at the viewport's top.
    try page.run("b.scrollIntoView()");
    try page.expectEval("[scrollY, b.getBoundingClientRect().top].join()", "1000,0");
    // false: block "end", b's bottom at the viewport's bottom.
    try page.run("b.scrollIntoView(false)");
    try page.expectEval("String(scrollY === 1100 - innerHeight)", "true");
    // block "center".
    try page.run("b.scrollIntoView({ block: 'center' })");
    try page.expectEval("String(scrollY === 1050 - innerHeight / 2)", "true");
    // block "nearest" from the top: b is below, smaller than the viewport,
    // so its bottom edge aligns with the viewport's bottom.
    try page.run("scrollTo(0, 0); b.scrollIntoView({ block: 'nearest' })");
    try page.expectEval("String(scrollY === 1100 - innerHeight)", "true");
    // Already in view, "nearest" does not move.
    try page.run("b.scrollIntoView({ block: 'nearest' })");
    try page.expectEval("String(scrollY === 1100 - innerHeight)", "true");
    // inline "nearest" (the default): b is as wide as the viewport, so no
    // horizontal scroll.
    try page.expectEval("String(scrollX)", "0");
}

test "Element.scrollIntoView scrolls the viewport to align the element by its block position: start, end, center and nearest" {
    try onFreshThread(scrollIntoViewAligns);
}

fn scrollIntoViewWithoutABoxDoesNothing() !void {
    const page = try Page.open(tall_page ++
        \\<div id=gone style="display:none"></div>
        \\<script>globalThis.gone = document.getElementById('gone');</script>
    );
    defer page.close();
    try page.run("scrollTo(0, 200); gone.scrollIntoView()");
    try page.expectEval("String(scrollY)", "200");
}

test "Element.scrollIntoView of an element with no box leaves the viewport where it is" {
    try onFreshThread(scrollIntoViewWithoutABoxDoesNothing);
}

fn propagatedOverflowScrollsTheViewport() !void {
    // The body's overflow: hidden is the viewport's (CSS Overflow 3 3.3: the
    // root's is visible, so the body's propagates, and the body's own is used
    // as visible): what overflows the body - a 3000 px wide, 2000 px tall
    // box - is the viewport's scrolling area, as in css/cssom-view/scrolling-
    // quirks-vs-nonquirks.html.
    const page = try Page.open(
        \\<!doctype html><body style="margin:0; overflow:hidden">
        \\<div style="width:3000px; height:2000px"></div>
    );
    defer page.close();
    try page.expectEval("[document.documentElement.scrollWidth, document.documentElement.scrollHeight].join()", "3000,2000");
    try page.run("scrollTo(500, 600)");
    try page.expectEval("[scrollX, scrollY].join()", "500,600");
    try page.run("document.documentElement.scrollBy(10, 20)");
    try page.expectEval("[scrollX, scrollY].join()", "510,620");
}

test "a body whose overflow propagates to the viewport is no scroll container: what overflows it is the viewport's scrolling area" {
    try onFreshThread(propagatedOverflowScrollsTheViewport);
}

fn scrolledPageThatShrinksIsClampedAgain() !void {
    // The clamp runs once per layout pass, not per read ([ruling
    // lazy635-36]): a scrolled page whose content shrinks is clamped again at
    // the next read that lays it out, and reads between passes keep it.
    const page = try Page.open(
        \\<!doctype html><body style="margin:0">
        \\<div id=tall style="height:5000px"></div><div id=probe style="height:10px"></div>
    );
    defer page.close();
    try page.run("scrollTo(0, 4000)");
    try page.expectEval("String(scrollY)", "4000");
    try page.expectEval("String(document.getElementById('probe').getBoundingClientRect().top)", "1000");
    try page.expectEval("String(document.getElementById('probe').getBoundingClientRect().top)", "1000");
    // The page shrinks to 1010 px: the next read lays it out and clamps the
    // scroll to the new end, the scrolling area less the viewport.
    try page.run("document.getElementById('tall').style.height = '1000px'");
    try page.expectEval("(() => { const top = document.getElementById('probe').getBoundingClientRect().top; return String(top === 1000 - scrollY && scrollY === Math.max(0, 1010 - innerHeight)); })()", "true");
}

test "a scrolled page whose content shrinks is clamped again at the next read, once per layout" {
    try onFreshThread(scrolledPageThatShrinksIsClampedAgain);
}
