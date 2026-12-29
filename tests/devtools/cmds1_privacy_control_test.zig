//! Global Privacy Control (GitHub #2183; specs/w3c/gpc.md): a client sets one bit, and each page that is opened from then on says that its
//! person's data is not to be sold or shared, in each of its requests (`Sec-GPC: 1`) and to its scripts (`navigator.globalPrivacyControl`).
//!
//! What a page does that stands already is asked of the specification and of Safari (WebKit's code: the document has what its navigation was
//! given): it keeps what it began with. In Chrome 160 and Firefox 162 it changes with the setting (wpt-results/lanes/cmds1/evidence/gpc/).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// What a global says of itself: its member, and the header of a request that it makes.
const tells = "of = head => (head.match(/^sec-gpc:.*/gim) || ['none']).join('|').toLowerCase(); say = async w => `${w.navigator.globalPrivacyControl} ${of(await (await w.fetch('/said')).text())}`;";

const page = "<!doctype html><title>page</title><body><script>" ++ tells ++
    "ask = (w, what) => new Promise(r => { const p = w.port || w; p.onmessage = e => r(e.data); p.postMessage(what) });" ++
    "framed = () => new Promise(r => { const f = document.createElement('iframe'); f.onload = () => r(f.contentWindow); f.src = '/said'; document.body.append(f) });" ++
    "started = [framed(), new Worker('/worker.js'), new Worker('/worker.js'), new SharedWorker('/worker.js')];" ++
    "all = async () => (await Promise.all([say(window), started[0].then(say), ask(started[1], ''), ask(started[2], 'nested'), ask(started[3], '')])).join(', ');</script>";

const pages = [_]events.Page{
    .{ "/page", page, "" },
    .{ "/other", page, "" },
    .{ "/plain", "<!doctype html><title>plain</title><script>persisted = null; onpageshow = e => { persisted = e.persisted }</script>", "" },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/said", events.echo, "" },
    .{ "/socket", events.socket, "" },
    .{ "/worker.js", tells ++ "serve = p => p.onmessage = async e => p.postMessage(e.data ? await new Promise(r => { const w = new Worker('/worker.js'); w.onmessage = e => r(e.data); w.postMessage('') }) : await say(self));" ++
        "self.SharedWorkerGlobalScope ? onconnect = e => serve(e.ports[0]) : serve(self)", "Content-Type: text/javascript\r\n" },
    .{ "/service.js", tells ++ "oninstall = () => skipWaiting(); onactivate = e => e.waitUntil(clients.claim()); onfetch = e => { if (e.request.url.endsWith('/asked')) e.respondWith(say(self).then(t => new Response(t))) }", "Content-Type: text/javascript\r\n" },
};

const no = "false none";
const yes = "true sec-gpc: 1";

const Scene = struct {
    fx: events.Fixture = .{},
    tab: Tab = undefined,

    fn start(self: *Scene, in_own_process: bool) !void {
        self.fx.own_processes = in_own_process;
        try self.fx.start(.{}, &pages);
        self.tab = .first(&self.fx);
    }

    fn set(self: *Scene, gpc: bool) !void {
        const said = try Tab.browser(&self.fx).ok("Browser.setGlobalPrivacyControl", .{ .gpc = gpc });
        try testing.expectEqual(gpc, cdp.at(said, "gpc").?.bool);
        try testing.expectEqual(gpc, cdp.at(try Tab.browser(&self.fx).ok("Browser.getGlobalPrivacyControl", .{}), "gpc").?.bool);
    }

    /// The page, a frame of it, its worker, that one's worker, and a shared worker.
    fn expectAll(self: *Scene, page_and_its: []const u8, shared: []const u8) !void {
        try self.tab.expect(try self.tab.format("{s}, {s}, {s}, {s}, {s}", .{ page_and_its, page_and_its, page_and_its, page_and_its, shared }), "all()");
    }
};

test "a page says that its person's data is not to be sold from the navigation on that follows, with its frames and its workers" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var scene: Scene = .{};
        try scene.start(in_own_process);
        defer scene.fx.stop();
        const tab = scene.tab;
        try testing.expect(!cdp.at(try Tab.browser(&scene.fx).ok("Browser.getGlobalPrivacyControl", .{}), "gpc").?.bool);
        try tab.go("/page");
        try tab.expect("true", "'globalPrivacyControl' in Navigator.prototype");
        try scene.expectAll(no, no);

        // The page that stands keeps what it began with, a frame that it makes now too. A shared worker is no one page's.
        try scene.set(true);
        try scene.expectAll(no, yes);
        try tab.expect(no, "framed().then(say)");

        try tab.go("/other");
        try scene.expectAll(yes, yes);
        try tab.expect(yes, "framed().then(say)");
        // The requests of the frame's page and of a socket; and a window that has no page of its own yet.
        try tab.expect("sec-gpc: 1", "framed().then(w => of(w.document.documentElement.textContent))");
        try tab.expect("sec-gpc: 1", "new Promise(r => new WebSocket(location.origin.replace('http', 'ws') + '/socket').onmessage = e => r(of(e.data)))");
        try tab.expect("true", "open('about:blank').navigator.globalPrivacyControl");
        // A client that has sent it by itself is not doubled.
        _ = try tab.ok("Network.enable", .{});
        _ = try tab.ok("Network.setExtraHTTPHeaders", .{ .headers = .{ .@"Sec-GPC" = "1" } });
        try tab.expect(yes, "say(window)");
        _ = try tab.ok("Network.setExtraHTTPHeaders", .{ .headers = struct {}{} });

        try scene.set(false);
        try scene.expectAll(yes, no);
        try tab.go("/said");
        try tab.expect("false null", "`${navigator.globalPrivacyControl} ${document.documentElement.textContent.match(/^sec-gpc/im)}`");
    }
}

test "a page that Back brings from the cache is the one that began then" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var scene: Scene = .{};
        try scene.start(in_own_process);
        defer scene.fx.stop();
        try scene.tab.go("/plain");
        try scene.set(true);
        try scene.tab.go("/next");
        try scene.tab.expect("true", "navigator.globalPrivacyControl");
        const from = scene.fx.rec.log.items.len;
        try scene.tab.run("history.back()");
        // (It does not load.)
        _ = try scene.fx.rec.awaitEvent("Page.frameNavigated", scene.tab.session, from, &.{});
        try scene.tab.expect("plain true false", "`${document.title} ${persisted} ${navigator.globalPrivacyControl}`");
    }
}

test "every browser context has it, one that is made later too, and a service worker has what is asked now" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var scene: Scene = .{};
        try scene.start(in_own_process);
        defer scene.fx.stop();
        const browser = Tab.browser(&scene.fx);
        const before = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        const other = try scene.tab.opened("/next", before);
        try scene.set(true);
        try other.expect("false", "navigator.globalPrivacyControl");
        try other.go("/plain");
        try other.expect("true", "navigator.globalPrivacyControl");
        const after = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        try (try scene.tab.opened("/plain", after)).expect("true", "navigator.globalPrivacyControl");

        try scene.set(false);
        try scene.tab.go("/plain");
        const asked = "(async () => { await navigator.serviceWorker.register('/service.js'); if (!navigator.serviceWorker.controller) await new Promise(done => navigator.serviceWorker.oncontrollerchange = done); return (await fetch('/asked')).text() })()";
        try scene.tab.expect(no, asked);
        try scene.set(true);
        try scene.tab.expect(yes, asked);
    }
}
