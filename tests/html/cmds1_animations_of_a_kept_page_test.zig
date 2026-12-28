//! A page that the back/forward cache gives back has its animations from its first event on (GitHub #1611). While it is kept its timeline has
//! no time (Web Animations 1 4.3.1: its document is no active one), so whatever asks for a style in the page shown meanwhile finds its
//! running animations nowhere. Shown again it has them where they are, which for one that holds its value is where they were: nothing about
//! the animation itself says that anything has changed. In Chrome 160, Firefox 162 and Safari 27.3 such a page has them in its `pageshow`
//! (wpt-results/lanes/cmds1/evidence/idle/kept-page-three-browsers.txt).
//!
//! Pages come from a loopback HTTP server through the Browser's proxy: a kept page needs an HTTP URL and a 200 response.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const engine = @import("engine");
const html = @import("html");
const dom = @import("dom");
const interfaces = @import("interfaces");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;
const BackForwardCache = browser_mod.back_forward_cache.BackForwardCache;

const sheet = "<!doctype html><style>@keyframes hold { from { width: 40px } to { width: 90px } } @keyframes go { from { width: 0 } to { width: 100px } } div { width: 10px }</style>";

const routes = [_]http.Route{
    // Before their delay is over, which lasts longer than any test, and they fill: they run, and their elements stay as they are. (One that
    // is over or paused holds a time of its own, and asks its timeline for none.)
    .{ .path = "/holds.html", .content_type = "text/html", .body = sheet ++
        "<div id=a style='animation: hold 1s 100000s backwards'>a</div><iframe srcdoc=\"<style>@keyframes hold { from { width: 30px } } div { width: 10px; animation: hold 1s 100000s backwards }</style><div id=x>x</div>\"></iframe>" ++
        "<script>globalThis.heard = []; globalThis.now = () => [a, frames[0].x].map(e => getComputedStyle(e).width + ' ' + e.offsetWidth).join(', ');" ++
        "addEventListener('popstate', () => heard.push('popstate ' + now())); addEventListener('pageshow', e => { if (e.persisted) heard.push('pageshow ' + now()); });" ++
        "globalThis.seen = 0; (function frame() { seen++; requestAnimationFrame(frame); })();</script>" },
    .{ .path = "/moves.html", .content_type = "text/html", .body = sheet ++
        "<div id=b style='animation: go 100000s linear'>b</div><script>globalThis.seen = 0; (function frame() { b.offsetWidth; seen++; requestAnimationFrame(frame); })();</script>" },
    // Starts a transition before its first frame, and has no other animation: the index of who animates what is built again for that element alone
    // (GitHub #1543).
    .{ .path = "/starts.html", .content_type = "text/html", .body = "<!doctype html><style>p { opacity: 1; transition: opacity 100000s linear } p.on { opacity: 0 }</style><p id=p>p</p><script>" ++
        "globalThis.start = () => { const was = getComputedStyle(p).opacity; p.classList.toggle('on'); return was + ' ' + getComputedStyle(p).opacity + ' ' + document.getAnimations().length; };" ++
        "globalThis.first = start(); globalThis.seen = 0; (function frame() { seen++; requestAnimationFrame(frame); })();</script>" },
};

const Fixture = struct {
    server: *http.Server,
    browser: *Browser,
    tab: *html.BrowsingContext,
    proxy_buf: [64]u8 = undefined,

    fn start() !*Fixture {
        const self = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(self);
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        const id = try self.browser.createTab(.{});
        self.tab = for (self.browser.tabs.items) |tab| {
            const context = tab.browsing_context orelse continue;
            if (context.id == id) break context;
        } else return error.NoTab;
        return self;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.destroy(self);
    }

    fn goTo(self: *Fixture, comptime path: []const u8) !void {
        try self.browser.navigateTraversable(self.tab.id, "http://cmds1.test" ++ path);
        try self.shows(path);
    }

    fn back(self: *Fixture, delta: i32, comptime path: []const u8) !void {
        const cache = self.browser.scope.existing(BackForwardCache) orelse return error.NoCache;
        try testing.expectEqual(@as(usize, 1), cache.count());
        try testing.expect(try self.browser.traverseHistoryByDelta(self.tab.id, delta));
        try self.shows(path);
    }

    /// Until the tab shows `path`, loaded.
    fn shows(self: *Fixture, comptime path: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(path)) {
            if (self.document()) |shown| if (try interfaces.Document.get_readyState(shown) == ._complete_) {
                if (std.mem.endsWith(u8, dom.document_internals.documentURL(shown) orelse "", path)) return;
            };
            _ = try self.browser.runEventLoopBlocking(5);
        }
        return error.NeverShown;
    }

    /// Until the page shown has seen `count` frames more.
    fn frames(self: *Fixture, comptime count: []const u8) !void {
        const before = try self.evaluate("globalThis.from = seen; ''");
        testing.allocator.free(before);
        const waiting: give_up.Deadline = .default();
        while (waiting.on("frames")) {
            const got = try self.evaluate("String(seen >= from + " ++ count ++ ")");
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            _ = try self.browser.runEventLoopBlocking(5);
        }
        return error.NoFrames;
    }

    fn document(self: *Fixture) ?*runtime.Instance {
        const window: *runtime.Instance = @ptrCast(@alignCast(self.tab.getActiveWindow() orelse return null));
        return interfaces.Window.get_document(window) catch null;
    }

    fn evaluate(self: *Fixture, source: []const u8) ![]u8 {
        const shown = self.document() orelse return error.NoDocument;
        return engine.evaluateClassicScriptToString(shown.ctx, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = quiet });
    }

    fn expect(self: *Fixture, source: []const u8, want: []const u8) !void {
        const got = try self.evaluate(source);
        defer testing.allocator.free(got);
        testing.expectEqualStrings(want, got) catch |err| {
            std.debug.print("{s}\n", .{source});
            return err;
        };
    }
};

fn quiet(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

const there = "40px 40, 30px 30";

test "a page that the back/forward cache gives back has its running animations after its first frames" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.goTo("/holds.html");
    try fixture.frames("2");
    try fixture.expect("now()", there);
    // Every frame of this one asks for its styles anew, and the kept page's animations have no time.
    try fixture.goTo("/moves.html");
    try fixture.frames("3");
    try fixture.back(-1, "/holds.html");
    try fixture.frames("3");
    try fixture.expect("now()", there);
}

test "a page that the back/forward cache gives back has its running animations in its popstate and its pageshow" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.goTo("/holds.html");
    try fixture.frames("2");
    try fixture.expect("history.pushState(1, ''); now()", there);
    try fixture.goTo("/moves.html");
    try fixture.frames("3");
    // To the entry before the one that it was left from: it hears popstate before it is reactivated.
    try fixture.back(-2, "/holds.html");
    try fixture.expect("heard.join('; ')", "popstate " ++ there ++ "; pageshow " ++ there);
}

test "a page that is left takes its effects out of the index of who animates what, whether the next one is loaded or kept" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.goTo("/holds.html");
    try fixture.frames("2");
    try fixture.expect("now()", there);
    // (A Debug build holds the index that is built for one element against a walk over every animation.)
    try fixture.goTo("/starts.html");
    try fixture.expect("first", "1 1 1");
    try fixture.frames("2");
    try fixture.back(-1, "/holds.html");
    try fixture.expect("now()", there);
}
