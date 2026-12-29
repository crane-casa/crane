//! A client that gives a user's name and password (Fetch.enable with handleAuthRequests, Playwright's `httpCredentials`) is asked for them for
//! a worker's request as for a page's (GitHub #1736). Nobody asked it: the worker's `fetch()` came to a 401, where the page beside it had the
//! same address with the password. A worker has no window to ask its user in, and so no request of it asks a user (Fetch 4.6 step 15); a
//! client is not the user, and answers without a window.
//!
//! Who is asked, as with Chrome 160 (wpt-results/lanes/cmds1/t54-swauth/evidence): the page's sessions for a dedicated worker, a shared and a
//! service worker's own sessions for theirs, and the browser's for each. Firefox 162 and WebKit 27.2 have it through Playwright: a service
//! worker's request has them in the second, and not in the first.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const fetches = "fetch(e.data).then(async r => r.status + ' ' + await r.text())";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/secret", "the secret", events.for_the_user },
    .{ "/dedicated.js", "onmessage = e => " ++ fetches ++ ".then(t => postMessage(t))", "" },
    .{ "/shared.js", "onconnect = c => { const port = c.ports[0]; port.onmessage = e => " ++ fetches ++ ".then(t => port.postMessage(t)); }", "" },
    .{ "/service.js", "onmessage = e => e.waitUntil(" ++ fetches ++ ".then(t => e.source.postMessage(t)))", "" },
};

const Kind = enum {
    worker,
    shared_worker,
    service_worker,

    /// The page has one; `ask(path)` is what it says of the address.
    fn start(self: Kind) []const u8 {
        return switch (self) {
            .worker => "w = new Worker('/dedicated.js'); ask = path => new Promise(r => { w.onmessage = e => r(e.data); w.postMessage(path); })",
            .shared_worker => "w = new SharedWorker('/shared.js'); ask = path => new Promise(r => { w.port.onmessage = e => r(e.data); w.port.postMessage(path); })",
            .service_worker => "navigator.serviceWorker.register('/service.js'); ask = path => navigator.serviceWorker.ready.then(g => new Promise(r => { navigator.serviceWorker.onmessage = e => r(e.data); g.active.postMessage(path); }))",
        };
    }
};

const Asked = enum { page, its_own, browser };

/// A tab at "/page" in a browser context of its own, which has given no password yet, with a worker, and the session that is asked.
const Scene = struct {
    page: Tab,
    asked: Tab,

    fn make(fx: *events.Fixture, kind: Kind, asked: Asked) !Scene {
        const browser: Tab = .browser(fx);
        if (asked == .browser) try enable(browser);
        const page = try browser.opened("/page", cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?);
        if (asked == .page) try enable(page);
        const from = fx.rec.log.items.len;
        const over: Tab = if (kind == .worker) page else browser;
        _ = try over.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true });
        try page.run(kind.start());
        const attached = fx.rec.at(try over.hears("Target.attachedToTarget", from, &.{.{ .path = "params.targetInfo.type", .equals = @tagName(kind) }}));
        const worker: Tab = .{ .fx = fx, .target = "", .session = cdp.stringAt(attached, "params.sessionId").? };
        if (asked == .its_own) try enable(worker);
        _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
        return .{ .page = page, .asked = switch (asked) {
            .page => page,
            .its_own => worker,
            .browser => browser,
        } };
    }

    fn enable(session: Tab) !void {
        _ = try session.ok("Fetch.enable", .{ .handleAuthRequests = true, .patterns = [_]struct { urlPattern: []const u8 }{.{ .urlPattern = "*/secret*" }} });
    }

    /// The worker asks for "/secret", which waits for the client: its answer's id, and the challenge.
    fn begin(self: Scene) !struct { i64, std.json.Value } {
        const rec = &self.asked.fx.rec;
        const from = rec.log.items.len;
        const id = try self.page.begin("ask('/secret')");
        const paused = rec.at(try self.asked.hears("Fetch.requestPaused", from, &.{}));
        const request = cdp.stringAt(paused, "params.requestId").?;
        _ = try self.asked.ok("Fetch.continueRequest", .{ .requestId = request });
        const challenge = cdp.at(rec.at(try self.asked.hears("Fetch.authRequired", from, &.{})), "params").?;
        try testing.expectEqualStrings(request, cdp.stringAt(challenge, "requestId").?);
        try testing.expectEqualStrings("the site", cdp.stringAt(challenge, "authChallenge.realm").?);
        try testing.expectEqualStrings("Server", cdp.stringAt(challenge, "authChallenge.source").?);
        try testing.expectEqualStrings(self.asked.fx.origin, cdp.stringAt(challenge, "authChallenge.origin").?);
        return .{ id, challenge };
    }

    fn answer(self: Scene, challenge: std.json.Value, response: []const u8, password: ?[]const u8) !void {
        _ = try self.asked.ok("Fetch.continueWithAuth", .{ .requestId = cdp.stringAt(challenge, "requestId").?, .authChallengeResponse = .{ .response = response, .username = if (password != null) @as(?[]const u8, "user") else null, .password = password } });
    }
};

fn expectAsked(kind: Kind, asked: Asked) !void {
    errdefer std.debug.print("{t}, {t}\n", .{ kind, asked });
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const scene: Scene = try .make(&fx, kind, asked);
    const id, const challenge = try scene.begin();
    try scene.answer(challenge, "ProvideCredentials", "right");
    try testing.expectEqualStrings("200 the secret", try scene.page.end(id));
}

test "a client is asked for the password that a page's worker needs" {
    try expectAsked(.worker, .page);
    try expectAsked(.worker, .browser);
}

test "a client is asked for the password that a shared worker needs" {
    try expectAsked(.shared_worker, .its_own);
    try expectAsked(.shared_worker, .browser);
}

test "a client is asked for the password that a service worker needs" {
    try expectAsked(.service_worker, .its_own);
    try expectAsked(.service_worker, .browser);
}

test "a client that gives a worker no password, or the wrong one, leaves it with the answer that asks for one" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const scene: Scene = try .make(&fx, .service_worker, .its_own);
    for ([_][]const u8{ "Default", "CancelAuth" }) |response| {
        errdefer std.debug.print("{s}\n", .{response});
        const id, const challenge = try scene.begin();
        try scene.answer(challenge, response, null);
        try testing.expectEqualStrings("401 ", try scene.page.end(id));
    }
    const id, var challenge = try scene.begin();
    // Asked again, as a page's client is.
    const from = fx.rec.log.items.len;
    try scene.answer(challenge, "ProvideCredentials", "wrong");
    challenge = cdp.at(fx.rec.at(try scene.asked.hears("Fetch.authRequired", from, &.{})), "params").?;
    try scene.answer(challenge, "ProvideCredentials", "right");
    try testing.expectEqualStrings("200 the secret", try scene.page.end(id));
    // Nobody who gives passwords listens: nobody is asked.
    _ = try scene.asked.ok("Fetch.disable", .{});
    try scene.page.expect("200 the secret", "ask('/secret')");
}
