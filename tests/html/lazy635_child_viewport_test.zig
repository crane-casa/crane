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
const give_up = @import("give_up");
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
        const waiting: give_up.Deadline = .default();
        while (waiting.on(condition)) {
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
    // Its padding is around the viewport, as its border is.
    try page.run("f.style.padding = '10px 20px'");
    try page.expectEval("[f.contentWindow.innerWidth, f.contentWindow.innerHeight, f.clientWidth, f.clientHeight].join()", "400,200,440,220");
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

fn hitTestFollowsTheScroll() !void {
    const page = try Page.open(fixed_page ++
        \\<div id=late style="position:absolute; top:1000px; left:200px; width:50px; height:50px"></div>
        \\<script>globalThis.late = document.getElementById('late');</script>
    );
    defer page.close();
    try page.run("scrollTo(0, 900)");
    // The fixed box is where the viewport puts it; the scrolled box is at its
    // document position less the scroll [ruling lazy635-15].
    try page.expectEval("String(document.elementFromPoint(20, 20) === inner || document.elementFromPoint(20, 20) === fixed)", "true");
    try page.expectEval("String(document.elementFromPoint(210, 110) === late)", "true");
}

test "elementFromPoint on a scrolled page finds a fixed box at its viewport place and a scrolled box at its scrolled place" {
    try onFreshThread(hitTestFollowsTheScroll);
}

fn observerRootIsTheDocumentsViewport() !void {
    const page = try Page.open(frame_page ++
        \\<div id=watched style="width:10px;height:10px"></div>
        \\<script>
        \\globalThis.roots = [];
        \\new IntersectionObserver(entries => { for (const e of entries) roots.push('top:' + e.rootBounds.width + 'x' + e.rootBounds.height); }).observe(document.getElementById('watched'));
        \\</script>
    );
    defer page.close();
    try page.until("f.contentDocument && f.contentDocument.readyState === 'complete' && f.contentDocument.getElementById('m') !== null");
    try page.run(
        \\const child = f.contentWindow;
        \\new child.IntersectionObserver(entries => { for (const e of entries) roots.push('child:' + e.rootBounds.width + 'x' + e.rootBounds.height); }).observe(f.contentDocument.getElementById('m'));
    );
    try page.until("roots.length === 2");
    // The implicit root is the target's document's viewport: the top-level
    // one, and the iframe's content box for the child [ruling lazy635-16].
    try page.expectEval("roots.slice().sort().join() === ['child:300x150', 'top:' + innerWidth + 'x' + innerHeight].sort().join() ? 'ok' : roots.join()", "ok");
}

test "an IntersectionObserver's implicit root is the target's document's viewport: the window's size at the top, the iframe's content box in a child" {
    try onFreshThread(observerRootIsTheDocumentsViewport);
}

/// An iframe inside a canvas: fallback content, which the renderer gives no
/// box (the canvas is replaced) though its style says it is rendered.
const unboxed_page =
    \\<!doctype html><body style="margin:0">
    \\<canvas id=c><iframe id=f width=300 height=150 srcdoc="<!doctype html><style>body{margin:0}</style><div id=v style='width:50vw;height:10px'></div>"></iframe></canvas>
    \\<script>globalThis.f = document.getElementById('f');</script>
;

fn childLaidOutWhileItsViewportIsUnknown() !void {
    const page = try Page.open(unboxed_page);
    defer page.close();
    try page.until("f.contentDocument && f.contentDocument.readyState === 'complete' && f.contentDocument.getElementById('v') !== null");
    // The container's box cannot be read (html.layout_reads.BoxRead.unknown):
    // the child's viewport is the default (1024x768), and the child's layout
    // pass is not failed for it - its boxes are there, at that size
    // ([ruling lazy635-23]).
    try page.expectEval("(() => { f.contentWindow.lazy635 = 'kept'; return [f.contentWindow.innerWidth, f.contentDocument.getElementById('v').getBoundingClientRect().width].join(); })()", "1024,512");
    // The iframe moved out of the canvas (a state-preserving move: the same
    // document): its box can be read now, and with nothing in the child
    // changed, the child's next read lays it out again at the iframe's size -
    // its layout input revision reads the viewport.
    try page.run("document.body.moveBefore(f, null)");
    try page.expectEval("[f.contentWindow.lazy635, f.contentWindow.innerWidth, f.contentDocument.getElementById('v').getBoundingClientRect().width].join()", "kept,300,150");
}

test "a child laid out while its iframe's box cannot be read keeps its boxes at the default viewport, and is laid out again at the iframe's size once the box can be read" {
    try onFreshThread(childLaidOutWhileItsViewportIsUnknown);
}
