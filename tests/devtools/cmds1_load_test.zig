//! Network.loadNetworkResource, IO.read and IO.close (GitHub #1001). Playwright's
//! `response.body()` of a prefetched resource reads it so
//! (packages/playwright-core/src/server/chromium/crNetworkManager.ts: `{ disableCache:
//! false, includeCredentials: true }`, then IO.read until `eof`, then IO.close), and
//! DevTools a source map.
//!
//! What is answered is what Chrome for Testing 160.0.8195.19 answered
//! (wpt-results/lanes/cmds1/evidence/load/), but for the user agent and the headers that
//! the tab's requests have, which this one has too.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const load = "Network.loadNetworkResource";
const read = "IO.read";
const close = "IO.close";

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><iframe src=/frame></iframe>", "" },
    .{ "/frame", "<!doctype html>frame", "" },
    .{ "/plain", "<!doctype html><title>plain</title>", "Set-Cookie: k=1\r\n" },
    .{ "/text", "text", "X-One: a\r\nCache-Control: max-age=600\r\n" },
    .{ "/varies.js", "varies()", "Vary: User-Agent, Accept-Language, X-Mine\r\nCache-Control: max-age=600\r\n" },
    .{ "/long", "a\u{e9}a\u{e9}a\u{e9}a\u{e9}a\u{e9}", "" },
    .{ "/none", "", "" },
    .{ "/binary", "\x00\xff\xfe\x01", "" },
    .{ "/seen", "<!doctype html><script>seen = []; addEventListener('securitypolicyviolation', e => seen.push(e.violatedDirective))</script>", "Content-Security-Policy-Report-Only: connect-src 'none'\r\n" },
    .{ "/closed", "<!doctype html>closed", "Content-Security-Policy: connect-src 'none'\r\n" },
    .{ "/service.js", "oninstall = () => skipWaiting(); onactivate = e => e.waitUntil(clients.claim()); onfetch = e => { if (e.request.url.endsWith('/text')) e.respondWith(new Response('worker')) }", "" },
};

/// `path` loaded as Playwright loads it, through the tab's main frame.
fn resource(tab: Tab, path: []const u8) !std.json.Value {
    return resourceIn(tab, tab.target, path);
}

fn resourceIn(tab: Tab, frame: []const u8, path: []const u8) !std.json.Value {
    const url = if (path[0] == '/') try tab.format("{s}{s}", .{ tab.fx.origin, path }) else path;
    const answer = try tab.ok(load, .{ .frameId = frame, .url = url, .options = .{ .disableCache = false, .includeCredentials = true } });
    return cdp.at(answer, "resource").?;
}

fn expectNumber(expected: f64, answer: std.json.Value, name: []const u8) !void {
    try testing.expectEqual(expected, switch (cdp.at(answer, name).?) {
        .integer => |number| @as(f64, @floatFromInt(number)),
        .float => |number| number,
        else => return error.NoNumber,
    });
}

fn expectRead(tab: Tab, asked: anytype, data: []const u8, base64: bool, eof: bool) !void {
    const answer = try tab.ok(read, asked);
    try testing.expectEqualStrings(data, cdp.stringAt(answer, "data").?);
    try testing.expectEqual(base64, cdp.at(answer, "base64Encoded").?.bool);
    try testing.expectEqual(eof, cdp.at(answer, "eof").?.bool);
}

/// `loaded` has come whole and is `text`, which is read to its end and closed.
fn expectText(tab: Tab, text: []const u8, loaded: std.json.Value) !void {
    errdefer std.debug.print("{f}\n", .{std.json.fmt(loaded, .{})});
    try testing.expect(cdp.at(loaded, "success").?.bool);
    const handle = cdp.stringAt(loaded, "stream").?;
    if (text.len != 0) try expectRead(tab, .{ .handle = handle }, text, false, false);
    try expectRead(tab, .{ .handle = handle }, "", false, true);
    _ = try tab.ok(close, .{ .handle = handle });
}

test "a client reads what the browser loads for it, a piece at a time" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const loaded = try resource(page, "/text");
    try expectNumber(200, loaded, "httpStatusCode");
    try testing.expectEqualStrings("a", cdp.stringAt(loaded, "headers.X-One").?);
    try testing.expectEqual(null, cdp.at(loaded, "netError"));
    const text = cdp.stringAt(loaded, "stream").?;
    try expectRead(page, .{ .handle = text }, "text", false, false);
    try expectRead(page, .{ .handle = text }, "", false, true);
    try expectRead(page, .{ .handle = text, .offset = 1 }, "ext", false, false);
    try expectRead(page, .{ .handle = text, .offset = 0, .size = 2 }, "te", false, false);
    try expectRead(page, .{ .handle = text }, "xt", false, false);
    // Of the tab, whatever its page and whichever its session.
    const second = try page.another();
    try expectRead(second, .{ .handle = text, .offset = 0 }, "text", false, false);
    const other = try page.beside("/plain");
    try other.refused(read, .{ .handle = text }, -32602, "Invalid stream handle");
    try Tab.browser(&fx).refused(read, .{ .handle = text }, -32602, "Invalid stream handle");
    try page.go("/plain");
    try expectRead(page, .{ .handle = text, .offset = 0 }, "text", false, false);
    _ = try page.ok(close, .{ .handle = text });
    try page.refused(read, .{ .handle = text }, -32602, "Invalid stream handle");
    try page.refused(close, .{ .handle = text }, -32602, "Invalid stream handle");
    // A text ends at a character, and what is no text is in base64.
    const long = cdp.stringAt(try resource(page, "/long"), "stream").?;
    try expectRead(page, .{ .handle = long, .size = 8 }, "a\u{e9}a\u{e9}a", false, false);
    try expectRead(page, .{ .handle = long }, "\u{e9}a\u{e9}a\u{e9}", false, false);
    try page.refused(read, .{ .handle = long, .size = 0 }, -32602, "Invalid max read size");
    const binary = cdp.stringAt(try resource(page, "/binary"), "stream").?;
    try expectRead(page, .{ .handle = binary }, "AP/+AQ==", true, false);
    try expectRead(page, .{ .handle = binary }, "", true, true);
    try expectText(page, "", try resource(page, "/none"));
}

test "a client reads what the browser loads for it where each page has a process of its own, which has no server" {
    var fx: events.Fixture = .{ .own_processes = true };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    try expectText(page, "text", try resource(page, "/text"));
    try page.refused(read, .{ .handle = "1" }, -32602, "Invalid stream handle");
    try page.refused(close, .{ .handle = "no" }, -32602, "Invalid stream handle");
}

test "the browser loads for a client as the frame asks, and the page hears nothing of it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const arena = fx.arena_state.allocator();
    _ = try page.ok("Network.enable", .{});
    try page.go("/page");
    // The page asks for its icon some time after its load: that one is over.
    const icon = fx.rec.at(try fx.rec.awaitEvent("Network.requestWillBeSent", page.session, 0, &.{.{ .path = "params.request.url", .equals = try page.format("{s}/favicon.ico", .{fx.origin}) }}));
    _ = try fx.rec.awaitEvent("Network.loadingFinished", page.session, 0, &.{.{ .path = "params.requestId", .equals = cdp.stringAt(icon, "params.requestId").? }});
    _ = try page.ok("Emulation.setUserAgentOverride", .{ .userAgent = "Mine/1", .acceptLanguage = "de-DE" });
    _ = try page.ok("Network.setExtraHTTPHeaders", .{ .headers = .{ .@"X-Mine" = "m" } });
    // What the page has fetched comes out of the cache, as Playwright counts on.
    const fetched = fx.rec.log.items.len;
    try page.expect("varies()", "fetch('/varies.js').then(r => r.text())");
    _ = try fx.rec.awaitEvent("Network.loadingFinished", page.session, fetched, &.{});
    arena.free(try fx.site.takeAsked(arena));
    const from = fx.rec.log.items.len;
    try expectText(page, "varies()", try resource(page, "/varies.js"));
    try testing.expectEqualStrings("", try fx.site.takeAsked(arena));
    // Past the cache, when it is told so.
    const url = try page.format("{s}/varies.js", .{fx.origin});
    try expectText(page, "varies()", cdp.at(try page.ok(load, .{ .frameId = page.target, .url = url, .options = .{ .disableCache = true, .includeCredentials = false } }), "resource").?);
    try testing.expectEqualStrings("/varies.js pragma: no-cache cache-control: no-cache\n", try fx.site.takeAsked(arena));
    // No event, no entry of its timing, no violation of a policy, no blocked URL and no
    // service worker's word.
    _ = try page.ok("Network.setBlockedURLs", .{ .urls = &[_][]const u8{"*/text"} });
    try expectText(page, "text", try resource(page, "/text"));
    for (fx.rec.log.items[from..]) |message| {
        const method = cdp.stringAt(message.value, "method") orelse continue;
        errdefer std.debug.print("{f}\n", .{std.json.fmt(message.value, .{})});
        try testing.expect(!std.mem.startsWith(u8, method, "Network."));
    }
    _ = try page.ok("Network.setBlockedURLs", .{ .urls = &[_][]const u8{} });
    try page.expect("1", "performance.getEntriesByName(location.origin + '/varies.js').length");
    try page.go("/seen");
    try expectText(page, "text", try resource(page, "/text"));
    try page.expect("0", "new Promise(after => setTimeout(() => after(seen.length)))");
    try page.expect("worker", "navigator.serviceWorker.register('/service.js').then(() => new Promise(there => navigator.serviceWorker.oncontrollerchange = there)).then(() => fetch('/text')).then(r => r.text())");
    try expectText(page, "text", try resource(page, "/text"));
}

test "what the browser loads for a client goes on when its frame has gone, and ends with the client's session" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const tree = try page.ok("Page.getFrameTree", .{});
    const child = cdp.stringAt(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame.id").?;
    try expectText(page, "text", try resourceIn(page, child, "/text"));
    fx.site.hold("/none");
    const asked = try page.format("{{\"frameId\":\"{s}\",\"url\":\"{s}/none\",\"options\":{{\"disableCache\":false,\"includeCredentials\":true}}}}", .{ child, fx.origin });
    const mine = try fx.rec.send(load, asked, page.session);
    try testing.expect(fx.site.awaitHeld());
    const second = try page.another();
    _ = try fx.rec.send(load, asked, second.session);
    try second.detach();
    try page.run("document.querySelector('iframe').remove()");
    try page.go("/plain");
    fx.site.letGo();
    const answer = cdp.at(fx.rec.at(try fx.rec.awaitResponse(mine)), "result.resource").?;
    try expectText(page, "", answer);
}

test "what a client cannot load is refused, or said to have failed, with Chrome's words" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const options = .{ .disableCache = false, .includeCredentials = true };
    const text = try page.format("{s}/text", .{fx.origin});
    try page.refused(load, .{ .url = "nonsense", .options = options }, -32602, "The url must be valid");
    try page.refused(load, .{ .url = "file:///text", .options = options }, -32602, "Unsupported URL scheme");
    try page.refused(load, .{ .url = text, .options = options }, -32602, "Parameter frameId must be provided for frame targets");
    try page.refused(load, .{ .url = text, .frameId = "ABC", .options = options }, -32602, "Frame not found");
    for ([_][]const u8{ "data:text/plain,x", "about:blank", "blob:x" }) |url| try page.refused(load, .{ .url = url, .frameId = page.target, .options = options }, -32602, "Unsupported URL scheme");
    try page.refused(load, .{ .url = text, .frameId = page.target }, -32602, "Invalid parameters");
    try Tab.browser(&fx).refused(load, .{ .url = text, .options = options }, -32601, "'Network.loadNetworkResource' wasn't found");
    const gone = try resource(page, "/gone");
    try testing.expect(!cdp.at(gone, "success").?.bool);
    try expectNumber(404, gone, "httpStatusCode");
    try expectNumber(-379, gone, "netError");
    try testing.expectEqualStrings("net::ERR_HTTP_RESPONSE_CODE_FAILURE", cdp.stringAt(gone, "netErrorName").?);
    try testing.expectEqual(null, cdp.at(gone, "stream"));
    const unsafe = try resource(page, "http://127.0.0.1:1/");
    try expectNumber(-312, unsafe, "netError");
    try testing.expectEqualStrings("net::ERR_UNSAFE_PORT", cdp.stringAt(unsafe, "netErrorName").?);
    try page.go("/closed");
    try page.refused(load, .{ .url = text, .frameId = page.target, .options = options }, -32000, "CSP violation");
}
