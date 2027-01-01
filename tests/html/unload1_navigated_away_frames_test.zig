//! A page that navigates away takes its frames with it (lane unload1, GitHub
//! #121): every frame of the old document - in its document tree, in a shadow
//! tree, inside another frame, of another origin, in the middle of its own
//! navigation - is unloaded (its pagehide and unload fire) and destroyed, and
//! runs nothing afterwards: no timer, no fetch, no navigation of its own.
//!
//! HTML "unload a document and its descendants" unloads the old document's
//! descendant navigables' documents ("descendant navigables": the content
//! navigables of navigable containers among the document's SHADOW-INCLUDING
//! descendants), and "destroy a document" removes their tasks and ends their
//! timers (the unloading document cleanup steps clear the map of active
//! timers). Blink detaches every child frame of the old document on commit
//! (FrameLoader::DetachDocument -> LocalFrame::DetachChildren), whatever tree
//! of the document its owner element is in: a frame owner in a shadow tree is
//! a child frame like any other.
//!
//! Each frame here fetches a path of its own every few milliseconds; the
//! server counts the requests, so a frame still running after the navigation
//! shows as a count that keeps rising. Each frame's unload handler sends a
//! keepalive fetch of its own, so the test sees that it was unloaded.
//!
//! Pages come from a loopback HTTP server (module1_http_server.zig) through
//! the Browser's proxy. tests/html is one executable: the engine may already
//! be started.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const engine = @import("engine");
const html = @import("html");
const browser_mod = @import("browser");
const dom = @import("dom");
const clock = @import("clock");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;

const host_url = "http://unload1.test/host.html";

/// How often a frame has run, and how often it had when its page went into the back/forward cache: `pagehide` is the last that may run in it.
const counts_itself = "var ran = 0, left; addEventListener('pagehide', (e) => { if (e.persisted) left = ran; });";

/// A frame document that fetches `tick` every 20 ms - from an interval, and
/// from a loop that starts its next round 20 ms after each fetch settles,
/// whether it failed or not, as a page's reconnect loop does - and, at its
/// unload, sends a keepalive fetch of `bye`.
fn framePage(comptime tick: []const u8, comptime bye: []const u8) []const u8 {
    return framePageWith(tick, bye, "");
}

fn framePageWith(comptime tick: []const u8, comptime bye: []const u8, comptime body: []const u8) []const u8 {
    return "<!doctype html><title>frame</title>" ++ body ++ "<script>" ++
        counts_itself ++
        "setInterval(() => { ran++; fetch('" ++ tick ++ "').catch(() => {}); }, 20);" ++
        "(function again() { ran++; fetch('" ++ tick ++ "').catch(() => {}).finally(() => setTimeout(again, 20)); })();" ++
        "addEventListener('unload', () => fetch('" ++ bye ++ "', {keepalive: true}).catch(() => {}));" ++
        "</script>";
}

/// A script that puts a frame of `src` in a new shadow tree of the element
/// with id `host`.
fn shadowFrame(comptime host: []const u8, comptime src: []const u8) []const u8 {
    return "<div id=" ++ host ++ "></div><script>" ++
        "document.getElementById('" ++ host ++ "').attachShadow({mode: 'closed'})" ++
        ".append(Object.assign(document.createElement('iframe'), {src: '" ++ src ++ "'}));" ++
        "</script>";
}

/// The page that navigates away: a frame in its document tree, a frame in a
/// shadow tree and a frame inside that one, a frame with a frame inside it,
/// a frame whose own shadow tree has a frame, a cross-origin frame, and a
/// frame that navigates itself over and over.
const top_page = "<!doctype html><title>top</title>" ++
    "<iframe src=/light.html></iframe>" ++
    "<iframe src=/outer.html></iframe>" ++
    "<iframe src=/shadow-holder.html></iframe>" ++
    "<iframe src=http://other.unload1.test/xo.html></iframe>" ++
    "<iframe src=/hop-a.html></iframe>" ++
    shadowFrame("one", "/shadow.html") ++
    shadowFrame("two", "/shadow-outer.html");

/// A frame whose own frame runs the inner page.
const outer_page = framePageWith("/tick-outer", "/bye-outer", "<iframe src=/inner.html></iframe>");
/// A frame in a shadow tree whose own frame runs the inner page.
const shadow_outer_page = framePageWith("/tick-shadow-outer", "/bye-shadow-outer", "<iframe src=/shadow-inner.html></iframe>");
/// A frame whose own shadow tree holds a frame.
const shadow_holder_page = framePageWith("/tick-holder", "/bye-holder", shadowFrame("in", "/held.html"));

/// Two pages that navigate to each other 5 ms after each load - unless the
/// page above them holds them (`hopHold`, set only by the back/forward cache
/// test): then the frame stays, fetching /tick-hop every 5 ms from the timer
/// that would have navigated it.
fn hopPage(comptime next: []const u8) []const u8 {
    return "<!doctype html><title>hop</title><script>" ++
        counts_itself ++
        "(function hop() { setTimeout(() => {" ++
        " ran++;" ++
        " if (parent.hopHold) { fetch('/tick-hop').catch(() => {}); hop(); }" ++
        " else location.href = '" ++ next ++ "';" ++
        " }, 5); })();" ++
        "</script>";
}
const hop_a = hopPage("/hop-b.html");
const hop_b = hopPage("/hop-a.html");

const routes = [_]http.Route{
    .{ .path = "/top.html", .content_type = "text/html", .body = top_page },
    .{ .path = "/b.html", .content_type = "text/html", .body = "<!doctype html><title>b</title><p>b" },
    .{ .path = "/light.html", .content_type = "text/html", .body = framePage("/tick-light", "/bye-light") },
    .{ .path = "/outer.html", .content_type = "text/html", .body = outer_page },
    .{ .path = "/inner.html", .content_type = "text/html", .body = framePage("/tick-inner", "/bye-inner") },
    .{ .path = "/shadow.html", .content_type = "text/html", .body = framePage("/tick-shadow", "/bye-shadow") },
    .{ .path = "/shadow-outer.html", .content_type = "text/html", .body = shadow_outer_page },
    .{ .path = "/shadow-inner.html", .content_type = "text/html", .body = framePage("/tick-shadow-inner", "/bye-shadow-inner") },
    .{ .path = "/shadow-holder.html", .content_type = "text/html", .body = shadow_holder_page },
    .{ .path = "/held.html", .content_type = "text/html", .body = framePage("/tick-held", "/bye-held") },
    .{ .path = "/xo.html", .content_type = "text/html", .body = framePage("/tick-xo", "/bye-xo") },
    .{ .path = "/hop-a.html", .content_type = "text/html", .body = hop_a },
    .{ .path = "/hop-b.html", .content_type = "text/html", .body = hop_b },
    .{ .path = "/tick-light", .content_type = "text/plain", .body = "t" },
    .{ .path = "/tick-outer", .content_type = "text/plain", .body = "t" },
    .{ .path = "/tick-inner", .content_type = "text/plain", .body = "t" },
    .{ .path = "/tick-shadow", .content_type = "text/plain", .body = "t" },
    .{ .path = "/tick-shadow-outer", .content_type = "text/plain", .body = "t" },
    .{ .path = "/tick-shadow-inner", .content_type = "text/plain", .body = "t" },
    .{ .path = "/tick-holder", .content_type = "text/plain", .body = "t" },
    .{ .path = "/tick-held", .content_type = "text/plain", .body = "t" },
    .{ .path = "/tick-xo", .content_type = "text/plain", .body = "t" },
    // (Long on its way: what the server has counted by some moment says nothing of who had run by then, GitHub #2612.)
    .{ .path = "/tick-hop", .content_type = "text/plain", .body = "t", .on_its_way_ms = 150 },
    .{ .path = "/bye-light", .content_type = "text/plain", .body = "b" },
    .{ .path = "/bye-outer", .content_type = "text/plain", .body = "b" },
    .{ .path = "/bye-inner", .content_type = "text/plain", .body = "b" },
    .{ .path = "/bye-shadow", .content_type = "text/plain", .body = "b" },
    .{ .path = "/bye-shadow-outer", .content_type = "text/plain", .body = "b" },
    .{ .path = "/bye-shadow-inner", .content_type = "text/plain", .body = "b" },
    .{ .path = "/bye-holder", .content_type = "text/plain", .body = "b" },
    .{ .path = "/bye-held", .content_type = "text/plain", .body = "b" },
    .{ .path = "/bye-xo", .content_type = "text/plain", .body = "b" },
};

/// The paths whose request counts must stop rising once the page is gone.
const activity = [_][]const u8{ "/tick-light", "/tick-outer", "/tick-inner", "/tick-shadow", "/tick-shadow-outer", "/tick-shadow-inner", "/tick-holder", "/tick-held", "/tick-xo", "/hop-a.html", "/hop-b.html" };
/// The frames whose unload must have run.
const goodbyes = [_][]const u8{ "/bye-light", "/bye-outer", "/bye-inner", "/bye-shadow", "/bye-shadow-outer", "/bye-shadow-inner", "/bye-holder", "/bye-held", "/bye-xo" };

const Fixture = struct {
    server: *http.Server,
    browser: *Browser,
    proxy_buf: [64]u8 = undefined,

    fn start() !*Fixture {
        return startWith(.keeps_pages);
    }

    /// `start` with the back/forward cache on (`.keeps_pages`) or off
    /// (`.destroys_pages`): a test whose premise is a host page destroyed
    /// when it is navigated away from turns it off - since GitHub #534 a
    /// host page is kept as a popup's is ([ruling bfh1-16]).
    fn startWith(cache: enum { keeps_pages, destroys_pages }) !*Fixture {
        const self = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(self);
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        var config: browser_mod.BrowserConfig = .{
            .snapshot_path = "",
            .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } },
        };
        if (cache == .destroys_pages) config.back_forward_cache_size = 0;
        self.browser = try Browser.init(testing.allocator, config);
        errdefer self.browser.deinit();
        try self.browser.navigateWithOptions(host_url, .window, .{ .skip_load = true });
        const context = self.browser.current_context orelse return error.NoPage;
        try context.loadHTML("<!doctype html><p>host", .{ .base_url = host_url });
        return self;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.destroy(self);
    }

    fn turn(self: *Fixture, ms: u64) !void {
        _ = try self.browser.runEventLoopBlocking(ms);
    }

    /// Turn the event loop for `ms` milliseconds of real time, whether or
    /// not the loop has work (runEventLoopBlocking returns early when it has
    /// none).
    fn turnFor(self: *Fixture, ms: i64) !void {
        const end = clock.monotonicMillis() + ms;
        while (clock.monotonicMillis() < end) try self.turn(5);
    }

    /// Wait until every frame of /top.html runs: each activity path has
    /// been requested at least twice.
    fn waitForFrames(self: *Fixture) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on("two requests for each frame")) {
            var all = true;
            for (activity) |path| {
                if (self.server.count(path) < 2) all = false;
            }
            if (all) return;
            try self.turn(10);
        }
        for (activity) |path| std.debug.print("unload1: {s} requested {d} times\n", .{ path, self.server.count(path) });
        return error.FramesNeverRan;
    }

    /// Turn the event loop until `realm` answers true for `source`.
    fn waitIn(self: *Fixture, bc: *html.BrowsingContext, comptime source: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(source)) {
            if (activeRealm(bc)) |realm| {
                if (try isTrue(realm, source)) return;
            }
            try self.turn(10);
        }
        return error.TimedOut;
    }

    /// The counts of every activity path now.
    fn counts(self: *Fixture) [activity.len]u32 {
        var out: [activity.len]u32 = undefined;
        for (activity, &out) |path, *n| n.* = self.server.count(path);
        return out;
    }

    /// Every activity count stays where it is for `ms` of event-loop turns,
    /// and every frame's unload ran.
    fn expectFramesGone(self: *Fixture, ms: i64) !void {
        // Requests already on their way when the frames went may still
        // arrive: let them, then take the counts.
        try self.turnFor(50);
        const before = self.counts();
        try self.turnFor(ms);
        const after = self.counts();
        var moved = false;
        for (activity, before, after) |path, b, a| {
            if (a != b) {
                std.debug.print("unload1: {s} still requested after the page left: {d} -> {d}\n", .{ path, b, a });
                moved = true;
            }
        }
        var missed = false;
        for (goodbyes) |path| {
            if (self.server.count(path) == 0) {
                std.debug.print("unload1: no unload request {s}\n", .{path});
                missed = true;
            }
        }
        try testing.expect(!moved);
        try testing.expect(!missed);
    }

    /// None of `frames` has run since its page went into the back/forward
    /// cache, nor does for `ms` of event-loop turns (a page that is kept is
    /// not unloaded: no unload request is expected). The frames themselves say
    /// it: what the server has counted does not, for a request that left
    /// before the page was kept may arrive at any time (GitHub #2612).
    ///
    /// What keeps them still is that the event loop runs no task of a
    /// document that is not fully active (`EventLoop.classifyTask`). Without
    /// that some of them run now and then here. That the cache has their tasks
    /// wait in a group and their timers stop (`BackForwardCache.store`) is no
    /// second lock: it goes by the same answer. Without it alone none runs;
    /// without both each of the ten does.
    fn expectFramesSuspended(self: *Fixture, frames: []const runtime.Context, ms: i64) !void {
        try self.turnFor(ms);
        var moved = false;
        for (frames, 0..) |frame, i| {
            const since = evaluateIn(frame, "left === undefined ? 'its page was not kept' : ran - left") catch |err| {
                std.debug.print("unload1: frame {d} does not answer: {t}\n", .{ i, err });
                moved = true;
                continue;
            };
            defer testing.allocator.free(since);
            if (std.mem.eql(u8, since, "0")) continue;
            std.debug.print("unload1: frame {d} ran while the page is cached: {s}\n", .{ i, since });
            moved = true;
        }
        try testing.expect(!moved);
    }

    /// Hold the hop frame (`hopHold`), wait until it is held and every
    /// document of the page `bc` shows is completely loaded, and in that same
    /// turn navigate the page to `url`: no task runs between the check and
    /// the navigation's start, and a held frame starts no navigation of its
    /// own before the page's commits. The realms of its frames go to `frames`.
    fn navigateWhenSettled(self: *Fixture, bc: *html.BrowsingContext, comptime url: []const u8, frames: *[most_frames]runtime.Context) ![]const runtime.Context {
        const realm = activeRealm(bc) orelse return error.NoRealm;
        const held = try evaluateIn(realm, "hopHold = true; 1");
        testing.allocator.free(held);
        const ticks_at_hold = self.server.count("/tick-hop");
        const waiting: give_up.Deadline = .default();
        while (waiting.on(url)) {
            if (self.server.count("/tick-hop") >= ticks_at_hold + 2 and pageLoaded(bc)) {
                const own = try framesOf(bc, frames);
                const ran = try evaluateIn(realm, "location.href = '" ++ url ++ "'; 1");
                testing.allocator.free(ran);
                return own;
            }
            try self.turn(10);
        }
        return error.FramesNeverSettled;
    }

    fn cached(self: *Fixture) usize {
        const c = self.browser.scope.existing(browser_mod.back_forward_cache.BackForwardCache) orelse return 0;
        return c.count();
    }

    /// The noopener popup's browsing context: the top-level one that is not
    /// the tab's.
    fn popup(self: *Fixture) ?*html.BrowsingContext {
        const realm = self.browser.getRealm() orelse return null;
        const navigables = dom.browser_state.navigablesOf(realm) orelse return null;
        const host_bc = hostBrowsingContext(self.browser);
        for (navigables.contexts()) |bc| {
            if (bc.parent != null or bc.orphaned or bc.is_closed) continue;
            if (host_bc != null and bc == host_bc.?) continue;
            return bc;
        }
        return null;
    }

    /// The Browser's live Document and Window instances.
    fn live(self: *Fixture, name: []const u8) !usize {
        var report = try browser_mod.memory_map.collect(self.browser.scope, testing.allocator);
        defer report.deinit(testing.allocator);
        return if (report.rowNamed(name)) |row| row.count else 0;
    }
};

fn activeRealm(bc: *html.BrowsingContext) ?runtime.Context {
    const window: *runtime.Instance = @ptrCast(@alignCast(bc.getActiveWindow() orelse return null));
    return window.ctx;
}

/// Whether every document of the page `bc` shows - its own, and its
/// frames' in its document tree and in shadow trees, nested - is completely
/// loaded.
fn pageLoaded(bc: *html.BrowsingContext) bool {
    const document: *runtime.Instance = @ptrCast(@alignCast(bc.getActiveDocument() orelse return false));
    var documents = dom.navigables.inclusiveDescendantDocuments(document, testing.allocator);
    defer documents.deinit(testing.allocator);
    // The page and its ten frames (top_page).
    if (documents.items.len < 11) return false;
    for (documents.items) |entry| {
        if (!dom.document_lifecycle.isCompletelyLoaded(entry.document)) return false;
    }
    return true;
}

/// More than /top.html has.
const most_frames = 16;

/// The realms of the frames of the page that `bc` shows, nested ones and those in shadow trees too. Each has run.
fn framesOf(bc: *html.BrowsingContext, out: *[most_frames]runtime.Context) ![]const runtime.Context {
    const document: *runtime.Instance = @ptrCast(@alignCast(bc.getActiveDocument() orelse return error.NoPage));
    var documents = dom.navigables.inclusiveDescendantDocuments(document, testing.allocator);
    defer documents.deinit(testing.allocator);
    const frames = documents.items[1..];
    for (frames, out[0..frames.len]) |entry, *realm| {
        realm.* = entry.document.ctx;
        try testing.expect(try isTrue(realm.*, "ran > 0"));
    }
    return out[0..frames.len];
}

fn logReporter(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn evaluateIn(realm: runtime.Context, source: []const u8) ![]u8 {
    return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = logReporter });
}

fn isTrue(realm: runtime.Context, source: []const u8) !bool {
    const answer = try evaluateIn(realm, source);
    defer testing.allocator.free(answer);
    return std.mem.eql(u8, answer, "true");
}

fn hostBrowsingContext(browser: *Browser) ?*html.BrowsingContext {
    const context = browser.current_context orelse return null;
    return context.browsing_context;
}

test "the tab's page navigates away: its frames - document tree, shadow tree, nested, cross-origin, self-navigating - unload and stop" {
    const fixture = try Fixture.startWith(.destroys_pages);
    defer fixture.stop();
    const bc = hostBrowsingContext(fixture.browser) orelse return error.NoPage;
    const tab = bc.id;

    // The browser's UI navigates the tab, as the console and the CDP host do.
    try fixture.browser.navigateTraversable(tab, "http://unload1.test/top.html");
    try fixture.waitIn(bc, "location.pathname === '/top.html' && document.readyState === 'complete'");
    try fixture.waitForFrames();

    try fixture.browser.navigateTraversable(tab, "http://unload1.test/b.html");
    try fixture.waitIn(bc, "location.pathname === '/b.html' && document.readyState === 'complete'");
    try testing.expectEqual(@as(usize, 0), bc.children.items.len);
    try fixture.expectFramesGone(300);
}

test "a popup that may not be kept navigates away: its frames unload and stop" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    // A popup with its opener is not kept by the back/forward cache.
    const opened = try fixture.browser.evaluateScript("var w = window.open('http://unload1.test/top.html'); 1");
    opened.release();
    try fixture.waitForFrames();
    const navigated = try fixture.browser.evaluateScript("w.location.href = 'http://unload1.test/b.html'; 1");
    navigated.release();
    const host = fixture.browser.getRealm() orelse return error.NoRealm;
    const waiting: give_up.Deadline = .default();
    while (waiting.on("w to show /b.html")) {
        if (try isTrue(host, "(() => { try { return w.location.pathname === '/b.html' && w.document.readyState === 'complete'; } catch (e) { return false; } })()")) break;
        try fixture.turn(10);
    } else return error.TimedOut;
    try fixture.expectFramesGone(300);
}

test "a popup the back/forward cache keeps navigates away: none of its frames runs while it is cached" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    // A noopener popup: alone in its browsing context group, so its page
    // may be kept (HTMLIFrameElement mayKeepInBfcache).
    const opened = try fixture.browser.evaluateScript("window.open('http://unload1.test/top.html', '_blank', 'noopener'); 1");
    opened.release();
    try fixture.waitForFrames();
    const bc = fixture.popup() orelse return error.NoPopup;
    // The page is kept only with every frame (bfcache phase C), and a frame
    // whose document is still loading when the page navigates away cannot
    // be: HTML "navigate" step 24.3 aborts the page's documents and their
    // descendants', a parser that abort stops makes its document
    // unsalvageable ("parser-aborted"), and Chrome keeps no page whose
    // subframe has not reached DOMContentLoaded (back_forward_cache_impl.cc,
    // PopulateNonStickyReasonsForDocument: kLoading). The self-navigating
    // frame is mid-load for part of every 5 ms hop, so navigating as soon as
    // every frame has ticked was a race: 3 of 320 runs at the gate's
    // concurrency kept nothing, the hop frame's new document parser-aborted
    // (queue 266, GitHub #176). Hold the hop frame, then navigate in the turn
    // that finds every document loaded.
    var buffer: [most_frames]runtime.Context = undefined;
    const frames = try fixture.navigateWhenSettled(bc, "/b.html", &buffer);
    try fixture.waitIn(bc, "location.pathname === '/b.html' && document.readyState === 'complete'");
    try testing.expectEqual(@as(usize, 1), fixture.cached());
    try fixture.expectFramesSuspended(frames, 300);
}

test "the tab's page navigates away: its frames' documents and windows are freed" {
    const fixture = try Fixture.startWith(.destroys_pages);
    defer fixture.stop();
    const bc = hostBrowsingContext(fixture.browser) orelse return error.NoPage;
    const tab = bc.id;
    try fixture.browser.navigateTraversable(tab, "http://unload1.test/b.html");
    try fixture.waitIn(bc, "location.pathname === '/b.html' && document.readyState === 'complete'");
    const agent = fixture.browser.getAgent() orelse return error.NoAgent;
    engine.requestGarbageCollection(agent);
    try fixture.turnFor(100);
    engine.requestGarbageCollection(agent);
    try fixture.turnFor(100);
    const documents_before = try fixture.live("Document");
    const windows_before = try fixture.live("Window");

    try fixture.browser.navigateTraversable(tab, "http://unload1.test/top.html");
    try fixture.waitIn(bc, "location.pathname === '/top.html' && document.readyState === 'complete'");
    try fixture.waitForFrames();
    try fixture.browser.navigateTraversable(tab, "http://unload1.test/b.html");
    try fixture.waitIn(bc, "location.pathname === '/b.html' && document.readyState === 'complete'");
    var round: usize = 0;
    while (round < 4) : (round += 1) {
        engine.requestGarbageCollection(agent);
        try fixture.turnFor(100);
    }
    const documents_after = try fixture.live("Document");
    const windows_after = try fixture.live("Window");
    if (documents_after > documents_before or windows_after > windows_before) {
        std.debug.print("unload1: live Documents {d} -> {d}, Windows {d} -> {d}\n", .{ documents_before, documents_after, windows_before, windows_after });
    }
    try testing.expect(documents_after <= documents_before);
    try testing.expect(windows_after <= windows_before);
}
