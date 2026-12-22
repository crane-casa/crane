//! GitHub #706: CDP Network.setBlockedURLs, and what a disposed browser
//! context leaves of a page's network switches.
//!
//! What is pinned is what Chrome for Testing 160.0.8195.19 does (headless,
//! macOS, raw CDP; its code: Blink's InspectorNetworkAgent::setBlockedURLs,
//! ShouldBlockRequest and DidBlockRequest, third_party/blink/renderer/core/
//! inspector/inspector_network_agent.cc):
//! - a listed request never goes out. Its events are requestWillBeSent, then
//!   loadingFailed with an EMPTY errorText, `canceled` false and
//!   blockedReason "inspector"; no Log entry;
//! - a text of `urls` blocks a URL that contains the parts between its `*`s
//!   in their order, letters as written - the whole URL, its fragment too,
//!   and data: URLs like any other; an empty text blocks everything;
//! - `urlPatterns` are asked first, in their order, and the first that
//!   matches decides, blocked or let through. One that is no URLPattern with
//!   its whole URL (or holds a regexp group) refuses the command, and the
//!   list before it stays;
//! - each session has its own list; it is kept while the domain is off and
//!   counts while it is on;
//! - a navigation is never blocked, a frame's neither, nor a worker's script,
//!   nor what a worker fetches: a worker's own session has a list of its own.
//!
//! One thing is not Chrome's: Network.disable forgets the patterns with the
//! texts. Chrome 160 forgets the texts and keeps the patterns it compiled,
//! because disable() clears the state it would restore them from and not the
//! compiled ones; nothing says a client may count on it.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");
const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

/// One request of each kind for a URL that says "blocked", named by `tag`:
/// what each one gave the page. The beacon comes first, so that whether it
/// went out is known by the time the others have been answered.
const try_all_js =
    \\window.tryAll = async (tag) => {
    \\  const url = (kind, path = '/blocked.json') => path + '?' + kind + '-' + tag, said = [];
    \\  const say = (kind, what) => said.push(kind + ' ' + what);
    \\  navigator.sendBeacon(url('beacon'), 'x');
    \\  await fetch(url('fetch')).then((r) => say('fetch', r.status), (e) => say('fetch', e.name));
    \\  await new Promise((done) => { const x = new XMLHttpRequest(); x.open('GET', url('xhr')); x.onloadend = () => { say('xhr', x.status); done(); }; x.send(); });
    \\  { const x = new XMLHttpRequest(); x.open('GET', url('sync'), false); try { x.send(); say('sync', x.status); } catch (e) { say('sync', e.name); } }
    \\  const element = (kind, name, set) => new Promise((done) => { const e = document.createElement(name); e.onload = e.onerror = (x) => { say(kind, x.type); done(); }; set(e); document.body.append(e); });
    \\  await element('image', 'img', (e) => { e.src = url('image', '/blocked.png'); });
    \\  await element('script', 'script', (e) => { e.src = url('script', '/blocked.js'); });
    \\  await element('style', 'link', (e) => { e.rel = 'stylesheet'; e.href = url('style', '/blocked.css'); });
    \\  await new Promise((done) => { const s = new EventSource(url('events', '/blocked-events')); s.onerror = () => { say('events', s.readyState); s.close(); done(); }; });
    \\  await import(url('import', '/blocked-module.js')).then(() => say('import', 'ran'), (e) => say('import', e.name));
    \\  return said.join(',');
    \\};
    \\window.get = (url) => fetch(url).then((r) => 'status ' + r.status, (e) => e.name + ': ' + e.message);
    \\0
;

/// The requests `tryAll(tag)` makes, by their targets.
fn targetsOf(comptime tag: []const u8) [9][]const u8 {
    return .{
        "/blocked.json?beacon-" ++ tag, "/blocked.json?fetch-" ++ tag,    "/blocked.json?xhr-" ++ tag,
        "/blocked.json?sync-" ++ tag,   "/blocked.png?image-" ++ tag,     "/blocked.js?script-" ++ tag,
        "/blocked.css?style-" ++ tag,   "/blocked-events?events-" ++ tag, "/blocked-module.js?import-" ++ tag,
    };
}

fn string(buffer: []u8, text: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{{\"type\":\"string\",\"value\":{f}}}", .{std.json.fmt(text, .{})});
}

/// `source` evaluated in the fixture's page gives the string `text`.
fn expectText(fx: *Fixture, source: []const u8, text: []const u8) !void {
    var buffer: [512]u8 = undefined;
    try fx.expectEvaluate(source, try string(&buffer, text));
}

/// What `url` gives the page's fetch: "status 200", or how it was refused.
fn expectFetch(fx: *Fixture, url: []const u8, allowed: bool) !void {
    var source: [128]u8 = undefined;
    expectText(fx, try std.fmt.bufPrint(&source, "get('{s}')", .{url}), if (allowed) "status 200" else "TypeError: Failed to fetch") catch |err| {
        std.debug.print("{s} was to be {s}\n", .{ url, if (allowed) "allowed" else "blocked" });
        return err;
    };
}

/// `target` has been asked for `n` times: waited for, a beacon's answer
/// nobody hears.
fn expectAsked(fx: *Fixture, target: []const u8, n: usize) !void {
    const deadline = give_up.Deadline.default();
    while (fx.site.countOf(target) < n and !deadline.expired()) std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
    testing.expectEqual(n, fx.site.countOf(target)) catch |err| {
        std.debug.print("{s} was asked for {d} times\n", .{ target, fx.site.countOf(target) });
        return err;
    };
}

/// The fixture with the page's session, which attaches to the page's workers
/// when `page_auto_attach` is given.
fn open(allocator: std.mem.Allocator, page_auto_attach: ?bool) !Fixture {
    var fx = try Fixture.open(allocator, .{ .page_auto_attach = page_auto_attach });
    errdefer fx.close();
    allocator.free(try fx.evaluate(try_all_js));
    return fx;
}

/// Network.setBlockedURLs on `session`, taken.
fn block(fx: *Fixture, session: []const u8, params: []const u8) !void {
    try fx.ok("Network.setBlockedURLs", params, session);
}

/// Network.setBlockedURLs on the page's session, refused as Chrome refuses.
fn expectRefused(fx: *Fixture, params: []const u8, message: []const u8) !void {
    const r = try fx.call("Network.setBlockedURLs", params, fx.page_session);
    defer r.deinit();
    const code = cdp.at(r.value, "error.code") orelse {
        std.debug.print("{s} was not refused\n", .{params});
        return error.NotRefused;
    };
    try testing.expectEqual(@as(i64, -32602), code.integer);
    try testing.expectEqualStrings(message, cdp.stringAt(r.value, "error.message").?);
}

test "#706: a request whose URL holds a listed text is refused before anything goes out, whatever makes it" {
    var gpa = LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator(), null);
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);

    // With no list every one of them reaches the server.
    try expectText(&fx, "tryAll('before')", "fetch 200,xhr 200,sync 200,image error,script error,style error,events 2,import TypeError");
    for (targetsOf("before")) |target| try expectAsked(&fx, target, 1);

    try block(&fx, fx.page_session, "{\"urls\":[\"blocked\"]}");
    try expectText(&fx, "tryAll('after')", "fetch TypeError,xhr 0,sync NetworkError,image error,script error,style error,events 2,import TypeError");
    for (targetsOf("after")) |target| try expectAsked(&fx, target, 0);

    // Another URL goes as before, and with the list taken back so do these.
    try expectFetch(&fx, "/data.json?after", true);
    try expectAsked(&fx, "/data.json?after", 1);
    try block(&fx, fx.page_session, "{\"urls\":[]}");
    try expectFetch(&fx, "/blocked.json?again", true);
    try expectAsked(&fx, "/blocked.json?again", 1);
}

test "#706: a refused request is announced and fails with an empty error text and the reason inspector, and logs nothing" {
    var gpa = LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator(), null);
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);
    try fx.ok("Log.enable", "{}", fx.page_session);
    try block(&fx, fx.page_session, "{\"urls\":[\"blocked\"]}");
    try expectFetch(&fx, "/blocked.json", false);
    // A request the server refuses, after it: that one has a Log entry.
    try expectText(&fx, "get('/absent')", "status 404");

    const client = fx.client.?;
    var id_buffer: [48]u8 = undefined;
    const id = try client.requestIdFor("/blocked.json", &id_buffer);
    const failed = try client.waitNetworkEventFor("Network.loadingFailed", .{ .request_id = id });
    defer failed.deinit();
    try testing.expectEqualStrings("Fetch", cdp.stringAt(failed.value, "params.type").?);
    try testing.expectEqualStrings("", cdp.stringAt(failed.value, "params.errorText").?);
    try testing.expect(!cdp.at(failed.value, "params.canceled").?.bool);
    try testing.expectEqualStrings("inspector", cdp.stringAt(failed.value, "params.blockedReason").?);
    // The entries come in the requests' order, the page's own default icon's
    // 404 wherever its first idle moment puts it.
    while (true) {
        const logged = try client.waitEventOn("Log.entryAdded", fx.page_session);
        defer logged.deinit();
        const url = cdp.stringAt(logged.value, "params.entry.url") orelse "";
        try testing.expect(!std.mem.endsWith(u8, url, "/blocked.json"));
        if (std.mem.endsWith(u8, url, "/absent")) break;
    }
}

test "#706: a redirect to a listed URL is followed no further, and fails once" {
    var gpa = LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator(), null);
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);
    // By its path: the redirecting URL holds the listed one's text itself.
    try block(&fx, fx.page_session, "{\"urlPatterns\":[{\"urlPattern\":\"*://*:*/blocked.json\",\"block\":true}]}");
    try expectFetch(&fx, "/redirect?/data.json", true);
    try expectText(&fx, "get('/redirect?/blocked' + '.json')", "TypeError: Failed to fetch");
    try expectAsked(&fx, "/redirect?/blocked.json", 1);
    try expectAsked(&fx, "/blocked.json", 0);

    const client = fx.client.?;
    var id_buffer: [48]u8 = undefined;
    const id = try client.requestIdFor("/redirect?/blocked.json", &id_buffer);
    const second = try client.waitNetworkEventFor("Network.requestWillBeSent", .{ .request_id = id });
    defer second.deinit();
    try testing.expect(std.mem.endsWith(u8, cdp.stringAt(second.value, "params.request.url").?, "/blocked.json"));
    try testing.expectEqual(@as(i64, 302), cdp.at(second.value, "params.redirectResponse.status").?.integer);
    const failed = try client.waitNetworkEventFor("Network.loadingFailed", .{ .request_id = id });
    defer failed.deinit();
    try testing.expectEqualStrings("inspector", cdp.stringAt(failed.value, "params.blockedReason").?);
    // Nothing more of it: the next failure is another request's.
    try expectFetch(&fx, "/blocked.json?last", false);
    const next = try client.waitEventOn("Network.loadingFailed", fx.page_session);
    defer next.deinit();
    try testing.expect(!std.mem.eql(u8, id, cdp.stringAt(next.value, "params.requestId").?));
}

test "#706: a text blocks the URLs that contain its parts in their order, as they are written" {
    var gpa = LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator(), null);
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);
    const Case = struct { urls: []const u8, blocked_json: bool, data_json: bool };
    for ([_]Case{
        .{ .urls = "[\"*blocked*\"]", .blocked_json = false, .data_json = true },
        .{ .urls = "[\"BLOCKED\"]", .blocked_json = true, .data_json = true },
        .{ .urls = "[\"\"]", .blocked_json = false, .data_json = false },
        .{ .urls = "[\"*\"]", .blocked_json = false, .data_json = false },
        .{ .urls = "[\"bl*ed*json\"]", .blocked_json = false, .data_json = true },
        .{ .urls = "[\"json*blocked\"]", .blocked_json = true, .data_json = true },
        .{ .urls = "[\"127.0.0.1*/blocked\"]", .blocked_json = false, .data_json = true },
        .{ .urls = "[\"nothing\",\"data.json\"]", .blocked_json = true, .data_json = false },
    }) |case| {
        errdefer std.debug.print("with urls {s}\n", .{case.urls});
        var params: [96]u8 = undefined;
        try block(&fx, fx.page_session, try std.fmt.bufPrint(&params, "{{\"urls\":{s}}}", .{case.urls}));
        try expectFetch(&fx, "/blocked.json", case.blocked_json);
        try expectFetch(&fx, "/data.json", case.data_json);
    }
    // The fragment is part of the text that is read, and a data: URL is one.
    try block(&fx, fx.page_session, "{\"urls\":[\"#here\",\"plain,secret\"]}");
    try expectFetch(&fx, "/data.json#here", false);
    try expectFetch(&fx, "/data.json#there", true);
    try expectFetch(&fx, "data:text/plain,secret", false);
    try expectFetch(&fx, "data:text/plain,other", true);
}

test "#706: the first URL pattern that matches decides, and a pattern that is none refuses the command and changes nothing" {
    var gpa = LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator(), null);
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);

    try block(&fx, fx.page_session, "{\"urlPatterns\":[{\"urlPattern\":\"*://*:*/blocked*\",\"block\":true}]}");
    try expectFetch(&fx, "/blocked.json", false);
    try expectFetch(&fx, "/data.json", true);
    // Let through first, then everything blocked.
    try block(&fx, fx.page_session, "{\"urlPatterns\":[{\"urlPattern\":\"*://*:*/blocked.json\",\"block\":false},{\"urlPattern\":\"*://*:*/*\",\"block\":true}]}");
    try expectFetch(&fx, "/blocked.json", true);
    try expectFetch(&fx, "/data.json", false);
    // A pattern goes before every text.
    try block(&fx, fx.page_session, "{\"urlPatterns\":[{\"urlPattern\":\"*://*:*/blocked.json\",\"block\":false}],\"urls\":[\"json\"]}");
    try expectFetch(&fx, "/blocked.json", true);
    try expectFetch(&fx, "/data.json", false);

    try expectRefused(&fx, "{\"urlPatterns\":[{\"urlPattern\":\"/blocked*\",\"block\":true}]}", "Pattern \"/blocked*\" failed to parse as a URLPattern.");
    try expectRefused(&fx, "{\"urlPatterns\":[{\"urlPattern\":\"*://*:*/(blocked).json\",\"block\":true}]}", "Pattern \"*://*:*/(blocked).json\" failed to parse as a URLPattern.");
    try expectRefused(&fx, "{\"urlPatterns\":[{\"urlPattern\":\"*://*:*/ok\",\"block\":true},{\"urlPattern\":\"*://*:*/{blocked\",\"block\":true}]}", "Pattern \"*://*:*/{blocked\" failed to parse as a URLPattern.");
    try expectRefused(&fx, "{\"urlPatterns\":[{\"urlPattern\":\"\",\"block\":true}]}", "Pattern \"\" failed to parse as a URLPattern.");
    try expectRefused(&fx, "{\"urls\":\"json\"}", "Invalid parameters");
    try expectRefused(&fx, "{\"urls\":[1]}", "Invalid parameters");
    try expectRefused(&fx, "{\"urlPatterns\":[{\"urlPattern\":\"*://*:*/x\"}]}", "Invalid parameters");
    try expectFetch(&fx, "/blocked.json", true);
    try expectFetch(&fx, "/data.json", false);

    // With neither list nothing is blocked.
    try block(&fx, fx.page_session, "{}");
    try expectFetch(&fx, "/data.json", true);
}

test "#706: a session's list counts while its Network domain is on, and is its own" {
    var gpa = LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator(), null);
    defer fx.close();
    // Kept while the domain is off, in force from its enable on.
    try block(&fx, fx.page_session, "{\"urls\":[\"blocked\"]}");
    try expectFetch(&fx, "/blocked.json", true);
    try fx.ok("Network.enable", "{}", fx.page_session);
    try expectFetch(&fx, "/blocked.json", false);

    // Another session's empty list takes nothing from this one's, and its
    // own goes with it.
    var id_buffer: [32]u8 = undefined;
    var url_buffer: [96]u8 = undefined;
    const second = try Fixture.attachPage(fx.allocator, fx.client.?, try fx.url(&url_buffer, "/page.html"), &id_buffer);
    defer fx.allocator.free(second);
    try fx.ok("Network.enable", "{}", second);
    try block(&fx, second, "{\"urls\":[]}");
    try expectFetch(&fx, "/blocked.json", false);
    try block(&fx, second, "{\"urls\":[\"data\"]}");
    try expectFetch(&fx, "/data.json", false);
    var params: [96]u8 = undefined;
    try fx.ok("Target.detachFromTarget", try std.fmt.bufPrint(&params, "{{\"sessionId\":\"{s}\"}}", .{second}), "");
    try expectFetch(&fx, "/data.json", true);
    try expectFetch(&fx, "/blocked.json", false);

    // Disable forgets it, a text and a pattern alike.
    try fx.ok("Network.disable", "{}", fx.page_session);
    try expectFetch(&fx, "/blocked.json", true);
    try fx.ok("Network.enable", "{}", fx.page_session);
    try expectFetch(&fx, "/blocked.json", true);
    try block(&fx, fx.page_session, "{\"urlPatterns\":[{\"urlPattern\":\"*://*:*/blocked*\",\"block\":true}]}");
    try expectFetch(&fx, "/blocked.json", false);
    try fx.ok("Network.disable", "{}", fx.page_session);
    try fx.ok("Network.enable", "{}", fx.page_session);
    try expectFetch(&fx, "/blocked.json", true);
}

test "#706: a navigation is not blocked, a frame's neither, and the list outlives it" {
    var gpa = LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator(), null);
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);
    try block(&fx, fx.page_session, "{\"urls\":[\"other\",\"blocked\"]}");
    try expectText(&fx, "new Promise((r) => { const f = document.createElement('iframe'); f.onload = () => r(f.contentDocument.title); f.src = '/other/page.html?frame'; document.body.append(f); })", "f3");
    try expectAsked(&fx, "/other/page.html?frame", 1);

    try fx.ok("Page.enable", "{}", fx.page_session);
    var url_buffer: [96]u8 = undefined;
    var params: [128]u8 = undefined;
    const gone = try fx.call("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{try fx.url(&url_buffer, "/other/page.html?top")}), fx.page_session);
    defer gone.deinit();
    try testing.expect(cdp.at(gone.value, "result.errorText") == null);
    (try fx.client.?.waitEventOn("Page.loadEventFired", fx.page_session)).deinit();
    try expectText(&fx, "location.search + document.title", "?topf3");
    fx.allocator.free(try fx.evaluate(try_all_js));
    try expectFetch(&fx, "/blocked.json?new", false);
    try expectAsked(&fx, "/blocked.json?new", 0);
}

test "#706: a page's list reaches no worker, and a worker's session has its own" {
    var gpa = LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator(), false);
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);
    try block(&fx, fx.page_session, "{\"urls\":[\"dw.js\",\"blocked\"]}");
    fx.allocator.free(try fx.evaluate("window.log = []; window.w = new Worker('/dw.js'); w.onmessage = (e) => log.push(e.data); 0"));
    try fx.expectLog(1, "started");
    fx.allocator.free(try fx.evaluate("w.postMessage('fetch|/blocked.json?page'); 0"));
    try fx.expectLog(2, "started,status 200");

    const attached = try fx.awaitEvent("Target.attachedToTarget", fx.page_session, "worker");
    defer attached.deinit();
    var session_buffer: [64]u8 = undefined;
    const session = fixture.sessionOf(attached.value, &session_buffer);
    try block(&fx, session, "{\"urls\":[\"blocked\"]}");
    fx.allocator.free(try fx.evaluate("log.length = 0; w.postMessage('fetch|/blocked.json?off'); 0"));
    try fx.expectLog(1, "status 200");
    try fx.ok("Network.enable", "{}", session);
    fx.allocator.free(try fx.evaluate("log.length = 0; w.postMessage('fetch|/blocked.json?on'); 0"));
    try fx.expectLog(1, "ERR TypeError");
    try expectAsked(&fx, "/blocked.json?on", 0);
    const sent = try fx.client.?.waitNetworkEventFor("Network.requestWillBeSent", .{ .url_suffix = "/blocked.json?on" });
    defer sent.deinit();
    const failed = try fx.client.?.waitNetworkEventFor("Network.loadingFailed", .{ .request_id = cdp.stringAt(sent.value, "params.requestId").? });
    defer failed.deinit();
    try testing.expectEqualStrings("", cdp.stringAt(failed.value, "params.errorText").?);
    try testing.expect(!cdp.at(failed.value, "params.canceled").?.bool);
    try testing.expectEqualStrings("inspector", cdp.stringAt(failed.value, "params.blockedReason").?);

    try fx.ok("Network.disable", "{}", session);
    fx.allocator.free(try fx.evaluate("log.length = 0; w.postMessage('fetch|/blocked.json?after'); 0"));
    try fx.expectLog(1, "status 200");
}

/// A page of a browser context of its own.
const ContextPage = struct {
    fx: *Fixture,
    context_buffer: [64]u8 = undefined,
    context_len: usize = 0,
    session: []u8 = &.{},

    fn open(self: *ContextPage, fx: *Fixture) !void {
        self.* = .{ .fx = fx };
        const made = try fx.call("Target.createBrowserContext", "{}", "");
        defer made.deinit();
        const context = cdp.stringAt(made.value, "result.browserContextId").?;
        @memcpy(self.context_buffer[0..context.len], context);
        self.context_len = context.len;
        var url_buffer: [96]u8 = undefined;
        var params: [256]u8 = undefined;
        const page_url = try fx.url(&url_buffer, "/other/page.html");
        const target = try fx.call("Target.createTarget", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\",\"browserContextId\":\"{s}\"}}", .{ page_url, context }), "");
        defer target.deinit();
        const attached = try fx.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{cdp.stringAt(target.value, "result.targetId").?}), "");
        defer attached.deinit();
        self.session = try fx.allocator.dupe(u8, cdp.stringAt(attached.value, "result.sessionId").?);
        errdefer fx.allocator.free(self.session);
        try fx.ok("Network.enable", "{}", self.session);
        // The page is there once its title is.
        const deadline = give_up.Deadline.default();
        while (!try self.gives("document.title", "f3")) if (deadline.expired()) return error.PageNeverCame;
    }

    /// Whether `expression`, its promise awaited, gives `text`.
    fn gives(self: *ContextPage, expression: []const u8, text: []const u8) !bool {
        var params: [256]u8 = undefined;
        const r = try self.fx.call("Runtime.evaluate", try std.fmt.bufPrint(&params, "{{\"expression\":\"{s}\",\"awaitPromise\":true,\"returnByValue\":true}}", .{expression}), self.session);
        defer r.deinit();
        return std.mem.eql(u8, cdp.stringAt(r.value, "result.result.value") orelse "", text);
    }

    fn fetches(self: *ContextPage, path: []const u8, allowed: bool) !void {
        var expression: [160]u8 = undefined;
        const source = try std.fmt.bufPrint(&expression, "fetch('{s}').then(async (r) => (await r.text(), 'came'), () => 'refused')", .{path});
        if (!try self.gives(source, if (allowed) "came" else "refused")) {
            std.debug.print("{s} was to be {s}\n", .{ path, if (allowed) "allowed" else "blocked" });
            return error.WrongAnswer;
        }
    }

    fn dispose(self: *ContextPage) !void {
        defer self.fx.allocator.free(self.session);
        var params: [128]u8 = undefined;
        try self.fx.ok("Target.disposeBrowserContext", try std.fmt.bufPrint(&params, "{{\"browserContextId\":\"{s}\"}}", .{self.context_buffer[0..self.context_len]}), "");
    }
};

test "#706: a disposed browser context leaves the next one no blocked URL and the cache on" {
    var gpa = LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator(), null);
    defer fx.close();
    var first: ContextPage = undefined;
    try first.open(&fx);
    // The cache answers the second request, until the session turns it off.
    try first.fetches("/cached.txt?first", true);
    try first.fetches("/cached.txt?first", true);
    try testing.expectEqual(@as(usize, 1), fx.site.countOf("/cached.txt?first"));
    try fx.ok("Network.setCacheDisabled", "{\"cacheDisabled\":true}", first.session);
    try block(&fx, first.session, "{\"urls\":[\"blocked\"]}");
    try first.fetches("/cached.txt?first", true);
    try testing.expectEqual(@as(usize, 2), fx.site.countOf("/cached.txt?first"));
    try first.fetches("/blocked.json?first", false);
    try first.dispose();

    var next: ContextPage = undefined;
    try next.open(&fx);
    try next.fetches("/blocked.json?next", true);
    try next.fetches("/cached.txt?next", true);
    try next.fetches("/cached.txt?next", true);
    try testing.expectEqual(@as(usize, 1), fx.site.countOf("/cached.txt?next"));
    try next.dispose();
}
