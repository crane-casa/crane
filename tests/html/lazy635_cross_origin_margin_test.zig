//! The lazy load margin is not applied to a target in a document that is
//! not same origin-domain with its top-level origin ([ruling lazy635-29]):
//! IntersectionObserver 2.2, [[rootMargin]]: "These offsets are only applied
//! when handling same-origin-domain targets; for cross-origin-domain targets
//! they are ignored", and "compute the intersection" step 3.1 clips a
//! nested browsing context's document to its viewport with no margin. Such
//! a target is held to what its own document's viewport shows; a target in
//! a same-origin document keeps Chrome's margins (2500 px for a frame).
//!
//! html/semantics/embedded-content/the-iframe-element/cross-site/
//! iframe-loading-lazy-nested-cross-site.sub.html's last subtest: a
//! cross-site 200x100 frame holds a lazy iframe after 2000vh - 2000 px in its
//! 100 px viewport, inside a 2500 px margin - which must wait for the frame's
//! own load and scroll (Chrome, Firefox and Safari pass it; Crane loaded it
//! at once, at main and under the margin alike).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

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

/// A 200x100 frame's document: a lazy iframe 1000 px below its 100 px
/// viewport - within the 2500 px frame margin - and, when its parent asks,
/// a scroll to it. Once loaded and two rendering updates on (each checks its
/// lazy targets), it tells its parent.
const child_markup =
    \\<!doctype html><body style="margin:0"><div style="height:1100px"></div>
    \\<iframe id=lazy loading=lazy src="/frame.html" width=50 height=50></iframe>
    \\<script>
    \\addEventListener('load', () => requestAnimationFrame(() => requestAnimationFrame(() => parent.postMessage('settled', '*'))));
    \\addEventListener('message', () => { document.getElementById('lazy').scrollIntoView(); requestAnimationFrame(() => requestAnimationFrame(() => parent.postMessage('scrolled', '*'))); });
    \\</script>
;

const routes = [_]http.Route{
    .{ .path = "/child.html", .content_type = "text/html", .body = child_markup },
    .{ .path = "/frame.html", .content_type = "text/html", .body = "<!doctype html><p>lazy</p>" },
};

const Page = struct {
    server: *http.Server,
    browser: *browser_mod.Browser,
    proxy_buf: [64]u8 = undefined,

    fn open(self: *Page, child_url: []const u8) !void {
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try browser_mod.Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } },
        });
        errdefer self.browser.deinit();
        try self.browser.navigateWithOptions("http://lazy.test/page.html", .window, .{ .skip_load = true });
        const context = self.browser.current_context orelse return error.NoPage;
        try context.loadHTML("<!doctype html><body style=\"margin:0\"><script>globalThis.said = []; addEventListener('message', e => said.push(e.data));</script></body>", .{ .base_url = "http://lazy.test/page.html" });
        var script_buffer: [256]u8 = undefined;
        const script = try std.fmt.bufPrint(&script_buffer, "const f = document.createElement('iframe'); f.width = 200; f.height = 100; f.src = '{s}'; document.body.append(f); globalThis.f = f;", .{child_url});
        try context.runScript(script);
    }

    fn close(self: *Page) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn until(self: *Page, condition: []const u8) !void {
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

    /// Turn the loop a while: a fetch a lazy target started has its turns.
    fn spin(self: *Page, count: usize) !void {
        for (0..count) |_| _ = try self.browser.runEventLoopBlocking(10);
    }
};

fn crossOriginChildHasNoMargin() !void {
    var page: Page = undefined;
    try page.open("http://other.test/child.html");
    defer page.close();
    try page.until("said.includes('settled')");
    try page.spin(20);
    // 1000 px below the cross-origin frame's viewport: no margin applies.
    try testing.expectEqual(@as(u32, 0), page.server.count("/frame.html"));
    // Scrolled into its viewport: it loads.
    try page.until("(f.contentWindow.postMessage('scroll', '*'), true)");
    try page.until("said.includes('scrolled')");
    const waiting: give_up.Deadline = .default();
    while (page.server.count("/frame.html") == 0 and waiting.on("a request for /frame.html")) try page.spin(1);
    try testing.expectEqual(@as(u32, 1), page.server.count("/frame.html"));
}

test "a lazy iframe in a cross-origin frame's document is held to its viewport alone: no margin, loaded once scrolled into view" {
    try onFreshThread(crossOriginChildHasNoMargin);
}

fn sameOriginChildKeepsTheMargin() !void {
    var page: Page = undefined;
    try page.open("http://lazy.test/child.html");
    defer page.close();
    try page.until("said.includes('settled')");
    // 1000 px below the same-origin frame's viewport: inside the 2500 px
    // frame margin, so it loads without a scroll.
    const waiting: give_up.Deadline = .default();
    while (page.server.count("/frame.html") == 0 and waiting.on("a request for /frame.html")) try page.spin(1);
    try testing.expectEqual(@as(u32, 1), page.server.count("/frame.html"));
}

test "a lazy iframe in a same-origin frame's document keeps the lazy load margin" {
    try onFreshThread(sameOriginChildKeepsTheMargin);
}
