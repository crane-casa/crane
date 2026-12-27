//! A server that does not answer keeps nobody from ending (GitHub #1820). What waits for the network on its agent's own thread - a synchronous XMLHttpRequest,
//! importScripts(), a module worker's import, the script of a service worker - was reached by nothing: closing the tab, terminating the worker and ending the
//! browser all waited with it, for good.
//!
//! Guarded, each with a request that the server has and leaves unanswered:
//!
//! - the browser ends, with its profile, whoever waits: a page, a worker, a shared worker, a service worker, or the job that fetches one's script; for an
//!   answer, for the rest of one, or for a service worker's;
//! - a tab whose script is aborted, as by its closing, lets the thread go to the other tabs; and the abort of another tab's script leaves the wait alone;
//! - a worker that is terminated ends.
//!
//! No test measures a time. What does not end is let go by the server's answer after the usual give-up, so that a red test comes to its end too.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const give_up = @import("give_up");
const html = @import("html");
const hc1 = @import("hc1_http_server.zig");

const Browser = browser_mod.Browser;
const BrowserHost = browser_mod.BrowserHost;
const Profile = browser_mod.Profile;

const page =
    \\<!doctype html><body><script>
    \\const here = 'http://localhost', script = (text) => URL.createObjectURL(new Blob([text], { type: 'text/javascript' }));
    \\const ask = (path) => { const x = new XMLHttpRequest(); x.open('GET', path, false); x.send(); globalThis.got = x.status + ' ' + x.responseText; };
    \\const ways = {
    \\  page: () => ask('/held'),
    \\  half: () => ask('/half'),
    \\  worker: () => { globalThis.w = new Worker(script(`const x = new XMLHttpRequest(); x.open('GET', '${here}/held', false); x.send();`)); },
    \\  imports: () => { globalThis.w = new Worker(script(`importScripts('${here}/held');`)); },
    \\  module: () => { globalThis.w = new Worker(script(`import '${here}/held';`), { type: 'module' }); },
    \\  shared: () => { globalThis.w = new SharedWorker(script(`importScripts('${here}/held');`)); },
    \\  service: () => { navigator.serviceWorker.register('/held'); },
    \\  serviceImports: () => { navigator.serviceWorker.register('/imports.js'); },
    \\  silent: async () => {
    \\    await navigator.serviceWorker.register('/silent.js');
    \\    if (!navigator.serviceWorker.controller) await new Promise((done) => { navigator.serviceWorker.oncontrollerchange = done; });
    \\    setTimeout(() => ask('/x'), 0);
    \\  },
    \\};
    \\</script></body>
;

const routes = [_]hc1.Route{
    .{ .path = "/page", .body = page, .content_type = "text/html", .cache_control = "no-store" },
    .{ .path = "/held", .body = "// held", .content_type = "text/javascript", .cache_control = "no-store", .hold = true },
    .{ .path = "/half", .body = "the first half, and the second", .cache_control = "no-store", .trickle = true },
    .{ .path = "/imports.js", .body = "importScripts('/held');", .content_type = "text/javascript", .cache_control = "no-store" },
    .{
        .path = "/silent.js",
        .content_type = "text/javascript",
        .cache_control = "no-store",
        .body =
        \\oninstall = () => skipWaiting(); onactivate = (event) => event.waitUntil(clients.claim());
        \\onfetch = (event) => { if (new URL(event.request.url).pathname === '/x') { event.respondWith(new Promise(() => {})); fetch('/asked'); } };
        ,
    },
    .{ .path = "/asked", .cache_control = "no-store" },
};

/// A browser of a profile, with a tab that shows the page.
const Tabs = struct {
    server: *hc1.Server,
    profile: *Profile,
    host: *BrowserHost,
    tab: Browser.TabId,

    fn open() !Tabs {
        const server = try hc1.Server.start(testing.allocator, &routes);
        errdefer server.stop();
        const profile = try Profile.create(testing.allocator, .{});
        errdefer profile.release();
        var buffer: [64]u8 = undefined;
        const host = try BrowserHost.start(testing.allocator, .{
            .snapshot_path = "",
            .profile = profile,
            .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } },
        });
        errdefer host.stop();
        const tabs = try host.listTabs(testing.allocator);
        defer Browser.freeTabs(testing.allocator, tabs);
        var self: Tabs = .{ .server = server, .profile = profile, .host = host, .tab = tabs[0].id };
        try self.show(self.tab);
        return self;
    }

    fn show(self: *Tabs, tab: Browser.TabId) !void {
        testing.allocator.free(try self.host.navigate(testing.allocator, tab, "http://localhost/page", .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) }));
    }

    fn close(self: *Tabs) void {
        self.server.release();
        self.host.stop();
        self.profile.release();
        self.server.stop();
    }

    /// What `source` gives in `tab`, as the host tells it. OWNED.
    fn evaluate(self: *Tabs, tab: Browser.TabId, source: []const u8) ![]u8 {
        const result = try self.host.evaluate(testing.allocator, tab, source, .{}, give_up.hostCall(give_up.default_ms));
        if (result.kind == .success) return result.json;
        result.deinit(testing.allocator);
        return error.ScriptThrew;
    }

    fn run(self: *Tabs, tab: Browser.TabId, source: []const u8) !void {
        testing.allocator.free(try self.evaluate(tab, source));
    }

    /// Someone asks for `path` in `way`, a page's script in the first tab, and waits: the server has the request.
    fn waitIn(self: *Tabs, comptime way: []const u8, path: []const u8) !void {
        try self.run(self.tab, "setTimeout(ways." ++ way ++ ", 0); 0");
        const waiting: give_up.Deadline = .default();
        while (self.server.count(path) == 0) {
            if (!waiting.on("the request for " ++ way)) return error.NeverAsked;
            std.Io.sleep(testing.io, .fromMilliseconds(2), .awake) catch {};
        }
    }
};

/// The end of the browser and of its profile, on a thread of its own.
const Ending = struct {
    tabs: *Tabs,
    over: std.atomic.Value(bool) = .init(false),

    fn run(self: *Ending) void {
        self.tabs.host.stop();
        self.tabs.profile.release();
        self.over.store(true, .release);
    }
};

/// The browser ends though `way` waits for `path`.
fn expectEnds(comptime way: []const u8, path: []const u8) !void {
    var tabs: Tabs = try .open();
    defer tabs.server.stop();
    tabs.waitIn(way, path) catch |err| {
        tabs.server.release();
        tabs.host.stop();
        tabs.profile.release();
        return err;
    };
    var ending: Ending = .{ .tabs = &tabs };
    const thread = try std.Thread.spawn(.{}, Ending.run, .{&ending});
    const waiting: give_up.Deadline = .default();
    while (!ending.over.load(.acquire) and waiting.on("the end of the browser")) std.Io.sleep(testing.io, .fromMilliseconds(2), .awake) catch {};
    const ended = ending.over.load(.acquire);
    // What waits still gets its answer now.
    tabs.server.release();
    thread.join();
    try testing.expect(ended);
}

test "bst598 waiting request: the browser ends while a page waits in a synchronous request" {
    try expectEnds("page", "/held");
}

test "bst598 waiting request: the browser ends while a page waits for the rest of an answer" {
    try expectEnds("half", "/half");
}

test "bst598 waiting request: the browser ends while a worker waits in a synchronous request" {
    try expectEnds("worker", "/held");
}

test "bst598 waiting request: the browser ends while a worker waits in importScripts()" {
    try expectEnds("imports", "/held");
}

test "bst598 waiting request: the browser ends while a module worker waits for an import" {
    try expectEnds("module", "/held");
}

test "bst598 waiting request: the browser ends while a shared worker waits in importScripts()" {
    try expectEnds("shared", "/held");
}

test "bst598 waiting request: the browser ends while a service worker's script is fetched" {
    try expectEnds("service", "/held");
}

test "bst598 waiting request: the browser ends while a service worker waits in importScripts()" {
    try expectEnds("serviceImports", "/held");
}

// This wait had an end of its own, after ten seconds (service_worker_fetch.blocking_wait_limit_ms).
test "bst598 waiting request: the browser ends while a page waits for a service worker's answer" {
    try expectEnds("silent", "/asked");
}

test "bst598 waiting request: a tab whose script is aborted lets the thread go to the other tab, whose own abort leaves the wait alone" {
    var tabs: Tabs = try .open();
    defer tabs.close();
    const other = try tabs.host.createTab(.{});
    try tabs.show(other);
    // The other tab's abort is asked for while the first tab's script waits, and its answer comes all the same.
    try tabs.waitIn("page", "/held");
    tabs.host.abortTabScript(other);
    tabs.server.release();
    const answered = try tabs.evaluate(tabs.tab, "got");
    defer testing.allocator.free(answered);
    try testing.expect(std.mem.indexOf(u8, answered, "200 // held") != null);
    // Its own ends it.
    tabs.server.rehold();
    try tabs.run(tabs.tab, "got = 'nothing'; setTimeout(ways.page, 0); 0");
    const waiting: give_up.Deadline = .default();
    while (tabs.server.count("/held") < 2 and waiting.on("the second request")) std.Io.sleep(testing.io, .fromMilliseconds(2), .awake) catch {};
    tabs.host.abortTabScript(tabs.tab);
    const goes_on = try tabs.evaluate(other, "6 * 7");
    defer testing.allocator.free(goes_on);
    try testing.expect(std.mem.indexOf(u8, goes_on, "42") != null);
    const nothing = try tabs.evaluate(tabs.tab, "got");
    defer testing.allocator.free(nothing);
    try testing.expect(std.mem.indexOf(u8, nothing, "nothing") != null);
}

/// How many workers the Browser has.
const Count = struct {
    workers: usize = 0,

    fn run(context: ?*anyopaque, browser: *Browser) void {
        const self: *Count = @ptrCast(@alignCast(context.?));
        const registry = browser.scope.existing(html.WorkerRegistry) orelse return;
        self.workers = registry.count();
    }
};

test "bst598 waiting request: a worker that waits ends when it is terminated" {
    var tabs: Tabs = try .open();
    defer tabs.close();
    inline for (.{ "worker", "imports", "module" }, 1..) |way, asked| {
        try tabs.run(tabs.tab, "setTimeout(ways." ++ way ++ ", 0); 0");
        const waiting: give_up.Deadline = .default();
        while (tabs.server.count("/held") < asked) {
            if (!waiting.on("the request of " ++ way)) return error.NeverAsked;
            std.Io.sleep(testing.io, .fromMilliseconds(2), .awake) catch {};
        }
        try tabs.run(tabs.tab, "w.terminate(); 0");
        while (true) {
            var count: Count = .{};
            try tabs.host.call(&count, Count.run);
            if (count.workers == 0) break;
            if (!waiting.on("the end of " ++ way)) return error.WorkerStays;
            std.Io.sleep(testing.io, .fromMilliseconds(2), .awake) catch {};
        }
    }
}
