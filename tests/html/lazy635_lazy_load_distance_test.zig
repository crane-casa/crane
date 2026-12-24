//! loading=lazy iframes load as Chrome loads them ([rulings lazy635-2,
//! lazy635-3]): the document's lazy load intersection observer
//! (dom.lazy_load_observer) asks the emulated layout where the frame's box
//! is, and a frame loads only once its box is within Chrome's lazy-loading
//! distance of the viewport - 2500 px on every side for a frame, Chrome's
//! value for its "4G" effective connection type, the one headless Chrome
//! uses (third_party/blink/renderer/core/frame/settings.json5,
//! lazyLoadingFrameMarginPx4G; html/lazy_load_frame_observer.cc
//! DeferLoadUntilNearViewport). A frame farther away waits until a scroll
//! brings it near, whatever the window's load event does: HTML 2.5.7 ties
//! the lazy load resumption steps to the observer's callback alone.
//!
//! Chrome defers only http(s) frames, and loads a lazy frame at once in a
//! hidden page (html_frame_owner_element.cc IsFrameLazyLoadable and
//! CheckAndRecordIfShouldLazilyLoadFrame; [rulings lazy635-3, lazy635-4]).
//!
//! The pages are served by a loopback server through the Browser's proxy, so
//! each frame's request is counted, and an async script whose answer the
//! test holds keeps the window's load event from firing until the test lets
//! it: no wall-clock race decides any assertion.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const platform = @import("platform");
const html = @import("html");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

const frame_body = "<!doctype html><p>frame</p>";

const routes = [_]http.Route{
    .{ .path = "/near.html", .content_type = "text/html", .body = frame_body },
    .{ .path = "/far.html", .content_type = "text/html", .body = frame_body },
    .{ .path = "/edge.html", .content_type = "text/html", .body = frame_body },
    .{ .path = "/beyond.html", .content_type = "text/html", .body = frame_body },
    .{ .path = "/none.html", .content_type = "text/html", .body = frame_body },
    .{ .path = "/in-box.html", .content_type = "text/html", .body = frame_body },
    .{ .path = "/clipped.html", .content_type = "text/html", .body = frame_body },
    .{ .path = "/hidden-page.html", .content_type = "text/html", .body = frame_body },
    .{ .path = "/held.js", .held = true },
};

const page_url = "http://lazy635.test/page.html";

/// The page's own bookkeeping, first in each page: a log, whether the
/// window's load event has fired, and a count of rendering opportunities
/// (an animation frame callback that asks for the next one), so a test
/// waits for frames, never for wall time.
const prologue =
    \\<!doctype html><body style="margin:0"><script>
    \\globalThis.log = [];
    \\globalThis.loaded = false;
    \\globalThis.frames = 0;
    \\(function tick() { frames++; requestAnimationFrame(tick); })();
    \\addEventListener('load', () => { loaded = true; log.push('load'); });
    \\</script>
;

const Fixture = struct {
    server: *http.Server,
    browser: *browser_mod.Browser,
    proxy_buf: [64]u8 = undefined,

    fn start() !*Fixture {
        const self = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(self);
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try browser_mod.Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } },
        });
        return self;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.destroy(self);
    }

    fn page(self: *Fixture) !*browser_mod.Context {
        return self.browser.current_context orelse error.NoPage;
    }

    fn load(self: *Fixture, markup: []const u8) !void {
        try self.browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        try (try self.page()).loadHTML(markup, .{ .base_url = page_url });
    }

    fn run(self: *Fixture, source: []const u8) !void {
        const value = try (try self.page()).evaluateScriptToString(source, testing.allocator);
        testing.allocator.free(value);
    }

    fn expectEval(self: *Fixture, source: []const u8, expected: []const u8) !void {
        const got = try (try self.page()).evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
        try testing.expectEqualStrings(expected, got);
    }

    /// Turn the loop until `condition` (a script) is true.
    fn until(self: *Fixture, condition: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(condition)) {
            const got = try (try self.page()).evaluateScriptToString(condition, testing.allocator);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("never true: {s}\n", .{condition});
        return error.ConditionNeverMet;
    }

    /// Turn the loop until `n` more rendering opportunities have run (the
    /// prologue's counter): every lazy load check of those frames is done.
    fn frames(self: *Fixture, n: u32) !void {
        const now = try (try self.page()).evaluateScriptToString("String(frames)", testing.allocator);
        defer testing.allocator.free(now);
        const start_count = try std.fmt.parseInt(u32, now, 10);
        var buf: [64]u8 = undefined;
        try self.until(try std.fmt.bufPrint(&buf, "frames >= {d}", .{start_count + n}));
    }

    /// Turn the loop until the server has answered `path` `n` times.
    fn requested(self: *Fixture, path: []const u8, n: u32) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(path)) {
            if (self.server.count(path) >= n) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("{s} was requested {d} times, not {d}\n", .{ path, self.server.count(path), n });
        return error.ConditionNeverMet;
    }
};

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

fn farFrameWaitsForAScroll() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue ++
        \\<iframe id=near loading=lazy src="/near.html" width=200 height=100 style="display:block" onload="log.push('near')"></iframe>
        \\<div style="height:2000vh"></div>
        \\<iframe id=far loading=lazy src="/far.html" width=200 height=100 style="display:block" onload="log.push('far:' + loaded)"></iframe>
        \\<script async src="/held.js"></script>
    );
    // The frame in the viewport loads at a rendering opportunity, while the
    // held script keeps the window's load event from firing.
    try f.until("log.includes('near') && frames >= 10");
    try f.expectEval("String(loaded)", "false");
    // 2000vh below the viewport is beyond any lazy-loading distance: the
    // far frame waits, and its request was never made.
    try testing.expectEqual(@as(u32, 0), f.server.count("/far.html"));
    // The window's load event does not start it either.
    f.server.release("/held.js");
    try f.until("loaded");
    try f.frames(10);
    try testing.expectEqual(@as(u32, 0), f.server.count("/far.html"));
    // A scroll that brings it into the viewport does.
    try f.run("document.getElementById('far').scrollIntoView()");
    try f.until("log.includes('far:true')");
    try testing.expectEqual(@as(u32, 1), f.server.count("/far.html"));
    try f.expectEval("log.join()", "near,load,far:true");
}

test "a loading=lazy iframe far below the viewport waits through the window's load event and loads once scrolled into view" {
    try onFreshThread(farFrameWaitsForAScroll);
}

fn frameDistanceIsChromes() !void {
    const f = try Fixture.start();
    defer f.stop();
    // edge's top is 2400 px below the viewport's bottom, beyond's 2600 px.
    try f.load(prologue ++
        \\<div style="height:calc(100vh + 2400px)"></div>
        \\<iframe id=edge loading=lazy src="/edge.html" width=200 height=100 style="display:block"></iframe>
        \\<div style="height:100px"></div>
        \\<iframe id=beyond loading=lazy src="/beyond.html" width=200 height=100 style="display:block"></iframe>
    );
    try f.until("loaded");
    try f.requested("/edge.html", 1);
    try f.frames(10);
    try testing.expectEqual(@as(u32, 0), f.server.count("/beyond.html"));
    // A 300 px scroll brings beyond within 2500 px of the viewport.
    try f.run("scrollTo(0, 300)");
    try f.requested("/beyond.html", 1);
}

test "a loading=lazy iframe loads within 2500 px of the viewport, Chrome's distance, and waits beyond it until a scroll brings it near" {
    try onFreshThread(frameDistanceIsChromes);
}

fn displayNoneFrameWaitsUntilShown() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue ++
        \\<iframe id=none loading=lazy src="/none.html" width=200 height=100 style="display:none"></iframe>
    );
    try f.until("loaded");
    try f.frames(10);
    // No box: it intersects nothing.
    try testing.expectEqual(@as(u32, 0), f.server.count("/none.html"));
    try f.run("document.getElementById('none').style.display = 'block'");
    try f.requested("/none.html", 1);
}

test "a display:none loading=lazy iframe waits, and loads once it has a box in the viewport" {
    try onFreshThread(displayNoneFrameWaitsUntilShown);
}

fn nonHttpFramesAreNotDeferred() !void {
    const f = try Fixture.start();
    defer f.stop();
    // Far below and display:none: an http(s) frame here would wait forever.
    try f.load(prologue ++
        \\<div style="height:2000vh"></div>
        \\<iframe loading=lazy srcdoc="<p>s</p>" style="display:none" onload="log.push('srcdoc')"></iframe>
        \\<iframe loading=lazy src="data:text/html,<p>d</p>" style="display:none" onload="log.push('data')"></iframe>
        \\<script>
        \\const blobFrame = document.createElement('iframe');
        \\blobFrame.loading = 'lazy';
        \\blobFrame.style.display = 'none';
        \\blobFrame.onload = () => log.push('blob');
        \\blobFrame.src = URL.createObjectURL(new Blob(['<p>b</p>'], { type: 'text/html' }));
        \\document.body.append(blobFrame);
        \\</script>
    );
    try f.until("['srcdoc', 'data', 'blob'].every(name => log.includes(name))");
}

test "a loading=lazy srcdoc, data: or blob: iframe is not deferred: it loads at once, as Chrome loads it" {
    try onFreshThread(nonHttpFramesAreNotDeferred);
}

/// Post `visibility_changed(tab, visibility)` to `browser`, as a platform's
/// observer would: through the Browser's EventSink, on this thread.
fn postVisibility(browser: *browser_mod.Browser, tab: platform.TabId, visibility: platform.Visibility) !void {
    const realm = browser.getRealm() orelse return error.NoRealm;
    const browser_platform = html.platform_state.of(realm) orelse return error.NoBrowserPlatform;
    const event: platform.PlatformEvent = .{ .kind = .visibility_changed, .tab = tab, .visibility = visibility };
    platform.adapter.postEvent(browser_platform, &event);
}

fn hiddenPageLoadsLazyFrameAtOnce() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue);
    try f.until("loaded");
    const tab = f.browser.hostTraversableId() orelse return error.NoTab;
    try postVisibility(f.browser, tab, .hidden);
    try f.until("document.visibilityState === 'hidden'");
    // A hidden page has no rendering opportunity, so no lazy load check
    // would ever run: Chrome loads the frame at once.
    try f.run(
        \\const frame = document.createElement('iframe');
        \\frame.loading = 'lazy';
        \\frame.style.cssText = 'display:block; margin-top:2000vh';
        \\frame.src = '/hidden-page.html';
        \\document.body.append(frame);
    );
    try f.requested("/hidden-page.html", 1);
}

test "a loading=lazy iframe inserted into a hidden page loads at once, as Chrome loads it" {
    try onFreshThread(hiddenPageLoadsLazyFrameAtOnce);
}

fn frameInScrollContainer() !void {
    const f = try Fixture.start();
    defer f.stop();
    // The container is 100 px high and the frame 3,000 px down in it; the other box never shows its own.
    try f.load(prologue ++
        \\<div id=box style="width:300px;height:100px;overflow:auto"><div style="height:3000px"></div><iframe loading=lazy src="/in-box.html" width=200 height=100></iframe></div>
        \\<div style="width:300px;height:100px;overflow:clip"><div style="height:300px"></div><iframe loading=lazy src="/clipped.html" width=200 height=100></iframe></div>
        \\<iframe loading=lazy src="/near.html" width=200 height=100></iframe>
    );
    try f.until("loaded");
    try f.requested("/near.html", 1);
    try f.run("box.scrollTop = 390");
    try f.frames(10);
    try testing.expectEqual(@as(u32, 0), f.server.count("/in-box.html"));
    try f.run("box.scrollTop = 420");
    try f.requested("/in-box.html", 1);
    try testing.expectEqual(@as(u32, 0), f.server.count("/clipped.html"));
}

test "a loading=lazy iframe in a scroll container loads once the container is scrolled within 2500 px of it, as in Chrome (GitHub #640)" {
    try onFreshThread(frameInScrollContainer);
}
