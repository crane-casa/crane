//! A child navigable's viewport is its container's content box in the
//! parent's layout ([ruling lazy635-11]; CSSOM View 1 "viewport"; Blink,
//! Gecko and WebKit all size an iframe's viewport from its box): the child
//! Window's innerWidth and innerHeight, the vw and vh units and the media
//! queries of the child's style, and the scrolling area the child's viewport
//! is clamped to all follow the iframe's size - and its resize. A position:
//! fixed box is placed against the viewport, so a scroll moves neither its
//! client rect nor the viewport scrollIntoView would scroll to reveal it
//! ([ruling lazy635-12]).
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");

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
        try context.loadHTML(markup, .{ .base_url = "http://lazy635.test/frames.html" });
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

    fn until(self: Page, condition: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        var turns: usize = 0;
        while (turns < 500) : (turns += 1) {
            const got = try context.evaluateScriptToString(condition, testing.allocator);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("never true: {s}\n", .{condition});
        return error.ConditionNeverMet;
    }
};

/// An iframe whose content box is 300x150 (the UA's 2px border outside it),
/// holding a 50vw x 50vh box, a box a media query colors at 350px and up, and
/// 2000x1000 px of content.
const frame_page =
    \\<!doctype html><body style="margin:0">
    \\<iframe id=f width=300 height=150 srcdoc="<!doctype html><style>body{margin:0} @media (min-width: 350px) { #m { color: rgb(0, 128, 0) } }</style><div id=v style='width:50vw;height:50vh'></div><div id=m>m</div><div style='width:2000px;height:1000px'></div>"></iframe>
    \\<script>globalThis.f = document.getElementById('f');</script>
;

fn childViewportFollowsTheIframe() !void {
    const page = try Page.open(frame_page);
    defer page.close();
    try page.until("f.contentDocument && f.contentDocument.readyState === 'complete' && f.contentDocument.getElementById('m') !== null");
    try page.expectEval("[f.contentWindow.innerWidth, f.contentWindow.innerHeight].join()", "300,150");
    // vw and vh are the child's viewport's; the media query reads its width.
    try page.expectEval("(() => { const r = f.contentDocument.getElementById('v').getBoundingClientRect(); return [r.width, r.height].join(); })()", "150,75");
    try page.expectEval("f.contentWindow.getComputedStyle(f.contentDocument.getElementById('m')).color", "rgb(0, 0, 0)");
    // The iframe resized: the child's viewport, its units and its media
    // queries follow at the next read.
    try page.run("f.style.width = '400px'; f.style.height = '200px'");
    try page.expectEval("[f.contentWindow.innerWidth, f.contentWindow.innerHeight].join()", "400,200");
    try page.expectEval("(() => { const r = f.contentDocument.getElementById('v').getBoundingClientRect(); return [r.width, r.height].join(); })()", "200,100");
    try page.expectEval("f.contentWindow.getComputedStyle(f.contentDocument.getElementById('m')).color", "rgb(0, 128, 0)");
}

test "an iframe's document has the iframe's content box as its viewport: innerWidth, innerHeight, vw, vh and media queries follow the iframe and its resize" {
    try onFreshThread(childViewportFollowsTheIframe);
}

fn smallIframeScrollsItsContent() !void {
    const page = try Page.open(frame_page);
    defer page.close();
    try page.until("f.contentDocument && f.contentDocument.readyState === 'complete' && f.contentDocument.getElementById('m') !== null");
    // 2000 px wide content in a 300 px viewport: (500, 250) is inside the
    // scrolling area, so the scroll lands there.
    try page.run("f.contentWindow.scrollTo(500, 250)");
    try page.expectEval("[f.contentWindow.scrollX, f.contentWindow.scrollY].join()", "500,250");
    // Past the end: the scrolling area less the iframe's viewport.
    try page.run("f.contentWindow.scrollTo(1e6, 1e6)");
    try page.expectEval("(() => { const w = f.contentWindow, e = f.contentDocument.documentElement; return String(w.scrollX === e.scrollWidth - 300 && w.scrollY === e.scrollHeight - 150); })()", "true");
}

test "a small iframe's content scrolls within the iframe's viewport, clamped to its scrolling area" {
    try onFreshThread(smallIframeScrollsItsContent);
}

const fixed_page =
    \\<!doctype html><body style="margin:0">
    \\<div style="height:3000px"></div>
    \\<div id=fixed style="position:fixed; top:10px; left:10px; width:50px; height:50px"><div id=inner style="width:10px;height:10px"></div></div>
    \\<script>globalThis.fixed = document.getElementById('fixed'); globalThis.inner = document.getElementById('inner');</script>
;

fn fixedBoxesIgnoreTheViewportScroll() !void {
    const page = try Page.open(fixed_page);
    defer page.close();
    try page.run("scrollTo(0, 500)");
    // Placed against the viewport: the scroll does not move it.
    try page.expectEval("[scrollY, fixed.getBoundingClientRect().top, inner.getBoundingClientRect().top].join()", "500,10,10");
    // Scrolling the viewport cannot reveal it: scrollIntoView leaves the
    // viewport where it is.
    try page.run("inner.scrollIntoView(); fixed.scrollIntoView({ block: 'end' })");
    try page.expectEval("String(scrollY)", "500");
}

test "a position:fixed box keeps its client rect when the viewport scrolls, and scrollIntoView does not scroll the viewport for it" {
    try onFreshThread(fixedBoxesIgnoreTheViewportScroll);
}
