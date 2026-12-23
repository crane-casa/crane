//! A tab's kept media values (BrowsingContext.kept_media, GitHub #598 round
//! 2) are held by its browsing context, which outlives its documents. These
//! tests pin that no document reads values another one's inputs made: a
//! navigation to a document whose scripting is disabled, a document shown
//! again from the back/forward cache after the viewport changed, an iframe
//! whose viewport is not its parent's, and the documents with no browsing
//! context (a DOMParser's, a removed iframe's). A Debug build compares every
//! kept answer with a fresh one, so each read here is checked twice.
//!
//! Pages come from a loopback HTTP server through the Browser's proxy: a
//! kept page needs an HTTP URL and a 200 response.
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

fn page(comptime extra: []const u8) []const u8 {
    return "<!doctype html><style>#w { color: rgb(0, 0, 0) } @media (max-width: 300px) { #w { color: rgb(1, 0, 0) } }</style>" ++
        "<div id=w></div><script>globalThis.color = () => getComputedStyle(document.getElementById('w')).color;</script>" ++ extra;
}

const routes = [_]http.Route{
    .{ .path = "/a.html", .content_type = "text/html", .body = page("") },
    .{ .path = "/b.html", .content_type = "text/html", .body = page("") },
    // HTML 7.1.4: a CSP sandbox directive with no allow-scripts sets the
    // document's sandboxed scripts flag.
    .{ .path = "/noscript.html", .content_type = "text/html\r\nContent-Security-Policy: sandbox", .body = page("") },
    .{ .path = "/frame.html", .content_type = "text/html", .body = page("<iframe id=f width=200 height=100 src=/a.html></iframe>") },
};

const Fixture = struct {
    server: *http.Server,
    browser: *Browser,
    bc: *html.BrowsingContext,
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
        self.bc = for (self.browser.tabs.items) |tab| {
            const bc = tab.browsing_context orelse continue;
            if (bc.id == id) break bc;
        } else return error.NoTab;
        try self.resize(1000);
        return self;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.destroy(self);
    }

    fn resize(self: *Fixture, width: i32) !void {
        try browser_mod.viewport.setWindowBounds(self.browser.scope, self.bc.id, .{ .width = width, .height = 600 });
    }

    fn goTo(self: *Fixture, comptime path: []const u8) !void {
        try self.browser.navigateTraversable(self.bc.id, "http://bst598.test" ++ path);
        try self.waitFor(path);
    }

    /// Turn the loop until the tab shows `path`, loaded - read from the
    /// document, not by script: a page may have none.
    fn waitFor(self: *Fixture, comptime path: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(path)) {
            if (try self.shows(path)) {
                _ = try self.browser.runEventLoopBlocking(20);
                return;
            }
            _ = try self.browser.runEventLoopBlocking(10);
        }
        if (self.document()) |shown| std.debug.print("waiting for {s}: the tab shows {s}, {t}\n", .{ path, dom.document_internals.documentURL(shown) orelse "(no URL)", try interfaces.Document.get_readyState(shown) });
        return error.TimedOut;
    }

    fn shows(self: *Fixture, comptime path: []const u8) !bool {
        const shown = self.document() orelse return false;
        if (try interfaces.Document.get_readyState(shown) != ._complete_) return false;
        const url = dom.document_internals.documentURL(shown) orelse return false;
        return std.mem.endsWith(u8, url, path);
    }

    fn document(self: *Fixture) ?*runtime.Instance {
        const window: *runtime.Instance = @ptrCast(@alignCast(self.bc.getActiveWindow() orelse return null));
        return interfaces.Window.get_document(window) catch null;
    }

    fn realm(self: *Fixture) !runtime.Context {
        return (self.document() orelse return error.NoDocument).ctx;
    }

    fn expect(self: *Fixture, source: []const u8, expected: []const u8) !void {
        const answer = try engine.evaluateClassicScriptToString(try self.realm(), .{ .utf8 = source }, "", null, testing.allocator, .{ .report = logReporter });
        defer testing.allocator.free(answer);
        if (!std.mem.eql(u8, answer, expected)) std.debug.print("{s}\n  expected {s}, got {s}\n", .{ source, expected, answer });
        try testing.expectEqualStrings(expected, answer);
    }
};

fn logReporter(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

test "bst598: a document whose scripting is disabled does not read the scripting document's media values it replaced in its tab" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.goTo("/a.html");
    try fixture.expect("color()", "rgb(0, 0, 0)");
    try testing.expectEqual(.enabled, dom.style.hooks.mediaValues(fixture.document().?).scripting);
    try fixture.goTo("/noscript.html");
    try testing.expectEqual(.none, dom.style.hooks.mediaValues(fixture.document().?).scripting);
    // Its own are kept in their turn.
    const hits = fixture.bc.kept_media_reads;
    try testing.expectEqual(.none, dom.style.hooks.mediaValues(fixture.document().?).scripting);
    try testing.expectEqual(hits + 1, fixture.bc.kept_media_reads);
    // And back to a scripting one.
    try fixture.goTo("/b.html");
    try testing.expectEqual(.enabled, dom.style.hooks.mediaValues(fixture.document().?).scripting);
}

test "bst598: a document shown again from the back/forward cache reads the viewport as it is now" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.goTo("/a.html");
    const a = fixture.document().?;
    try fixture.expect("color()", "rgb(0, 0, 0)");
    try fixture.goTo("/b.html");
    try fixture.expect("color()", "rgb(0, 0, 0)");
    const cache = fixture.browser.scope.existing(BackForwardCache) orelse return error.NoCache;
    try testing.expectEqual(@as(usize, 1), cache.count());
    // Kept, /a is no context's active document: it builds its own values
    // and takes none of /b's.
    const hits = fixture.bc.kept_media_reads;
    _ = dom.style.hooks.mediaValues(a);
    try testing.expectEqual(hits, fixture.bc.kept_media_reads);

    // The viewport changes and /b reads nothing: what the tab keeps is
    // still what /b read at 1000 when /a is shown again.
    try fixture.resize(280);
    try testing.expect(try fixture.browser.traverseHistoryByDelta(fixture.bc.id, -1));
    try fixture.waitFor("/a.html");
    try testing.expectEqual(a, fixture.document().?);
    try fixture.expect("color()", "rgb(1, 0, 0)");
    try fixture.resize(1000);
    try fixture.expect("color()", "rgb(0, 0, 0)");
}

test "bst598: an iframe's documents read their own viewport, its parent's the tab's, read in turn" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.goTo("/frame.html");
    try fixture.expect("globalThis.f = document.getElementById('f'); [color(), f.contentWindow.color(), color(), f.contentWindow.color()].join(' ')", "rgb(0, 0, 0) rgb(1, 0, 0) rgb(0, 0, 0) rgb(1, 0, 0)");
    try testing.expectEqual(@as(usize, 1), fixture.bc.children.items.len);
    try testing.expect(fixture.bc.children.items[0].kept_media == null);
    try testing.expect(fixture.bc.kept_media != null);
}

test "bst598: a document with no browsing context takes no tab's kept media values" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.goTo("/frame.html");
    try fixture.expect("color()", "rgb(0, 0, 0)");
    // A DOMParser's document evaluates against the defaults, scripting none.
    const parser = try interfaces.DOMParser.call_constructor(try fixture.realm());
    defer runtime.Instance.deinit(parser);
    const parsed = try interfaces.DOMParser.call_parseFromString(parser, .{ .domstring = runtime.DOMString.initInterned("<!doctype html><div></div>") }, ._text_html_);
    defer runtime.Instance.deinit(parsed);
    const hits = fixture.bc.kept_media_reads;
    const defaults = dom.style.hooks.mediaValues(parsed);
    try testing.expectEqual(.none, defaults.scripting);
    try testing.expectEqual(@as(f64, 1024), defaults.width);
    try testing.expectEqual(hits, fixture.bc.kept_media_reads);
    // A removed iframe's document, read while script still holds it.
    const frame: *runtime.Instance = @ptrCast(@alignCast(fixture.bc.children.items[0].getActiveDocument().?));
    try testing.expectEqual(@as(f64, 200), dom.style.hooks.mediaValues(frame).width);
    try fixture.expect("globalThis.kept = document.getElementById('f').contentDocument; document.getElementById('f').remove(); String(kept.defaultView === null)", "true");
    const hits_before = fixture.bc.kept_media_reads;
    const removed = dom.style.hooks.mediaValues(frame);
    try testing.expect(removed.width != 1000);
    try testing.expectEqual(hits_before, fixture.bc.kept_media_reads);
}
