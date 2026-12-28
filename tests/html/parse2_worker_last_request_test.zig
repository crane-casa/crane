//! GitHub #1636: what a worker sends as it ends arrives. A request with `keepalive` outlives who asked for it (Fetch 2.4, "terminated": "keepalive is
//! false"), and a worker that says how it went and closes itself counts on that. The end of the worker's agent ended the request too, unless the network
//! thread had sent it by then: on a busy machine up to four of fifty beacons were lost.
//!
//! Here it is never sent by then. Six requests to its host are held, which is as many connections as a host has, so the seventh waits for one; or it
//! waits behind its preflight, whose answer is held. The worker ends, its agent with it, and only then the server answers. Where the answer is a
//! redirect the request goes on to its target, with a preflight of its own if the target asks for one.
//!
//! And a Browser whose process ends right behind it (Browser.leave) lets leave what its workers want sent, as what its pages do
//! (tests/browser/node650_leave_test.zig).
//!
//! Asked with a worker that sends one request and goes, Firefox 162 and Safari 27.3 delivered every one, behind a preflight too; Chrome 160 lost some,
//! and nearly all that waited for a preflight.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const fetch = @import("fetch");
const engine = @import("engine");
const WorkerRegistry = @import("html").WorkerRegistry;
const give_up = @import("give_up");
const http = @import("hc1_http_server.zig");
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

const cors = "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: content-type\r\nAccess-Control-Max-Age: 0\r\n";
const routes = [_]http.Route{
    .{ .path = "/held", .hold = true, .cache_control = "no-store" },
    .{ .path = "/last", .cache_control = "no-store" },
    .{ .path = "/json", .hold = true, .cache_control = "no-store", .headers = cors },
    .{ .path = "/moved", .hold = true, .status = "302 Found", .cache_control = "no-store", .headers = "Location: http://last.test/last\r\n" },
    .{ .path = "/moved-away", .hold = true, .status = "307 Temporary Redirect", .cache_control = "no-store", .headers = "Location: http://other.test/json\r\n" },
};

/// What the request waits for when its worker ends.
const Waits = enum { for_a_connection, for_its_preflight, for_a_redirect, for_a_redirect_to_another_host };
/// How the worker ends.
const End = enum { closes_itself, is_terminated, is_shared_and_closes_itself };

const library =
    \\<!doctype html><link rel=icon href="data:,"><script>
    \\globalThis.heard = [];
    \\globalThis.start = (url, init, end) => {
    \\  const asks = `fetch(${JSON.stringify(url)}, ${JSON.stringify(init)}).catch(() => {});`;
    \\  const from = (source) => URL.createObjectURL(new Blob([source]));
    \\  if (end === 'is_shared_and_closes_itself') {
    \\    const { port } = new SharedWorker(from(`onconnect = (e) => { ${asks} e.ports[0].postMessage('asked'); close(); }`));
    \\    port.onmessage = (e) => heard.push(e.data);
    \\    return;
    \\  }
    \\  const worker = new Worker(from(`${asks} postMessage('asked'); ${end === 'closes_itself' ? 'close();' : ''}`));
    \\  worker.onmessage = (e) => { heard.push(e.data); if (end === 'is_terminated') worker.terminate(); };
    \\};
    \\</script>
;

fn liveAgents() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |one| if (std.mem.eql(u8, one.name, "live_agents")) return @intCast(one.value);
    return error.NoSuchCounter;
}

/// A page whose requests go to the test's server, and what the server has heard.
const Web = struct {
    server: *http.Server,
    browser: *browser_mod.Browser,

    fn open() !Web {
        return openWith(.{});
    }

    fn openWith(given: browser_mod.BrowserConfig) !Web {
        const server = try http.Server.start(testing.allocator, &routes);
        errdefer server.stop();
        var buffer: [64]u8 = undefined;
        var config = given;
        config.snapshot_path = "";
        config.proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } };
        const browser = try browser_mod.Browser.init(testing.allocator, config);
        errdefer browser.deinit();
        try browser.navigateWithOptions("http://last.test/page", .window, .{ .skip_load = true });
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML(library, .{ .base_url = "http://last.test/page" });
        try loop_settle.settle(browser);
        return .{ .server = server, .browser = browser };
    }

    fn close(self: Web) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn run(self: Web, source: []const u8) !void {
        try (self.browser.current_context orelse return error.NoPage).runScript(source);
    }

    /// Turns of the page's loop until the server has heard `path` so often.
    fn untilHeard(self: Web, path: []const u8, times: u32) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(path)) {
            if (self.server.count(path) >= times) return;
            _ = try self.browser.runEventLoopBlocking(5);
        }
        std.debug.print("{s}: {d} of {d}\n", .{ path, self.server.count(path), times });
        return error.TheRequestNeverCame;
    }

    /// Turns until `workers` have asked and none is there any more, to the last step of its thread.
    fn untilEnded(self: Web, workers: usize) !void {
        var buffer: [48]u8 = undefined;
        const asked = try std.fmt.bufPrint(&buffer, "heard.length >= {d}", .{workers});
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the workers to ask and to end")) {
            _ = try self.browser.runEventLoopBlocking(5);
            const said = try (self.browser.current_context orelse return error.NoPage).evaluateScriptToString(asked, testing.allocator);
            defer testing.allocator.free(said);
            const there = if (self.browser.scope.existing(WorkerRegistry)) |registry| registry.count() else 0;
            if (std.mem.eql(u8, said, "true") and there == 0) return;
        }
        return error.AWorkerNeverEnded;
    }
};

/// The worker of `end` asks, ends, and its agent is gone; then the server answers what it held, and the request comes.
fn arrives(comptime waits: Waits, comptime end: End) !void {
    const web = try Web.open();
    defer web.close();
    switch (waits) {
        .for_a_connection => {
            // No-store: for one address the HTTP cache has five of the six wait for the first one's answer, 20 s at most (http_cache.zig in_flight_wait_ms).
            try web.run("for (let i = 0; i < 6; i++) fetch('/held', { cache: 'no-store' }).catch(() => {});");
            try web.untilHeard("/held", 6);
            try web.run("start('http://last.test/last', { method: 'POST', body: 'x', keepalive: true }, '" ++ @tagName(end) ++ "')");
            try web.untilEnded(1);
            // It waits for a connection still.
            try testing.expectEqual(0, web.server.count("/last"));
            web.server.release();
            try web.untilHeard("/last", 1);
        },
        .for_its_preflight => {
            try web.run("start('http://other.test/json', { method: 'POST', body: '1', keepalive: true, headers: { 'content-type': 'application/json' } }, '" ++ @tagName(end) ++ "')");
            try web.untilEnded(1);
            // Its preflight has come, and has no answer yet.
            try web.untilHeard("/json", 1);
            try testing.expectEqual(1, web.server.count("/json"));
            web.server.release();
            try web.untilHeard("/json", 2);
        },
        .for_a_redirect => {
            try web.run("start('http://last.test/moved', { method: 'POST', body: 'x', keepalive: true }, '" ++ @tagName(end) ++ "')");
            try web.untilEnded(1);
            try web.untilHeard("/moved", 1);
            try testing.expectEqual(0, web.server.count("/last"));
            web.server.release();
            try web.untilHeard("/last", 1);
        },
        .for_a_redirect_to_another_host => {
            try web.run("start('http://last.test/moved-away', { method: 'POST', body: '1', keepalive: true, headers: { 'content-type': 'application/json' } }, '" ++ @tagName(end) ++ "')");
            try web.untilEnded(1);
            try web.untilHeard("/moved-away", 1);
            try testing.expectEqual(0, web.server.count("/json"));
            web.server.release();
            // The target's preflight, and the request itself.
            try web.untilHeard("/json", 2);
        },
    }
}

fn Arrives(comptime waits: Waits, comptime end: End) type {
    return struct {
        fn run() !void {
            try arrives(waits, end);
        }
    };
}

test "parse2_worker_last_request: a worker closes itself while its last request waits for a connection" {
    try helpers.onFreshThread(Arrives(.for_a_connection, .closes_itself).run);
}

test "parse2_worker_last_request: a worker closes itself while its last request waits for its preflight" {
    try helpers.onFreshThread(Arrives(.for_its_preflight, .closes_itself).run);
}

test "parse2_worker_last_request: a page terminates a worker whose last request waits for a connection" {
    try helpers.onFreshThread(Arrives(.for_a_connection, .is_terminated).run);
}

test "parse2_worker_last_request: a page terminates a worker whose last request waits for its preflight" {
    try helpers.onFreshThread(Arrives(.for_its_preflight, .is_terminated).run);
}

test "parse2_worker_last_request: a shared worker closes itself while its last request waits for its preflight" {
    try helpers.onFreshThread(Arrives(.for_its_preflight, .is_shared_and_closes_itself).run);
}

test "parse2_worker_last_request: a redirect that comes when its worker has closed itself is followed" {
    try helpers.onFreshThread(Arrives(.for_a_redirect, .closes_itself).run);
}

test "parse2_worker_last_request: a redirect that comes when a page has terminated its worker is followed" {
    try helpers.onFreshThread(Arrives(.for_a_redirect, .is_terminated).run);
}

test "parse2_worker_last_request: a redirect to another host that comes when its worker has gone is followed, with a preflight there" {
    try helpers.onFreshThread(Arrives(.for_a_redirect_to_another_host, .closes_itself).run);
}

/// Lets the server answer once there are as many agents as there were: the worker turns no loop any more.
const Releasing = struct {
    server: *http.Server,
    agents: i64,
    failure: ?anyerror = null,

    fn run(self: *@This()) void {
        defer self.server.release();
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the worker's agent to end")) {
            const now = liveAgents() catch |err| {
                self.failure = err;
                return;
            };
            if (now == self.agents) return;
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
        self.failure = error.AWorkerNeverEnded;
    }
};

/// The worker goes on living, and ends with its Browser: its request waits for its preflight then. (A Browser that leaves takes nothing of a Profile
/// apart that it is the last holder of, so this one is of none.)
fn aBrowserLeaves() !void {
    const web = try Web.openWith(.{ .own_profile = false });
    defer web.close();
    const agents = try liveAgents();
    try web.run("start('http://other.test/json', { method: 'POST', body: '1', keepalive: true, headers: { 'content-type': 'application/json' } }, 'is_left_alone')");
    try web.untilHeard("/json", 1);
    var releasing: Releasing = .{ .server = web.server, .agents = agents };
    const thread = try std.Thread.spawn(.{}, Releasing.run, .{&releasing});
    web.browser.leave();
    thread.join();
    if (releasing.failure) |err| return err;
    const waiting: give_up.Deadline = .default();
    while (waiting.on("/json")) {
        if (web.server.count("/json") == 2) return;
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    return error.TheRequestNeverCame;
}

test "parse2_worker_last_request: what a worker wants sent whatever becomes of it has left when its Browser has" {
    try helpers.onFreshThread(aBrowserLeaves);
}

/// What waits for the window agent, whose loop does not turn here.
fn untilLeft(web: Web, want: u32) !void {
    const left = &web.browser.agent_host.fetches.left;
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the workers to have left their requests")) {
        if (left.waiting.load(.acquire) == want) return;
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    std.debug.print("left: {d} of {d}\n", .{ left.waiting.load(.acquire), want });
    return error.TheWorkersLeftNothing;
}

fn aBrowserEnds() !void {
    const web = try Web.open();
    var is_there = true;
    defer if (is_there) web.close();
    try web.run("for (let i = 0; i < 3; i++) start('http://other.test/json', { method: 'POST', body: '1', keepalive: true, headers: { 'content-type': 'application/json' } }, 'closes_itself');");
    try untilLeft(web, 3);
    is_there = false;
    web.browser.deinit();
    defer web.server.stop();
    // Nobody waited for the answers to their preflights, and nobody hears them now.
    const asked = web.server.count("/json");
    web.server.release();
    try testing.expect(asked <= 3);
    try testing.expectEqual(asked, web.server.count("/json"));
}

test "parse2_worker_last_request: a Browser that ends while what its workers left waits for it ends all of it" {
    try helpers.onFreshThread(aBrowserEnds);
}

/// Whoever watches the Browser's fetches (DevTools does), and what he hears of each host.
const Watcher = struct {
    of_page: u32 = 0,
    of_worker: u32 = 0,

    fn observer(self: *Watcher) fetch.network.observer.Observer {
        return .{ .context = self, .will_send_request = willSend, .request_sent = sent, .response_received = received, .loading_finished = finished, .loading_failed = failed };
    }

    fn hears(context: *anyopaque, request: *const fetch.internal.InternalRequest) void {
        const self: *Watcher = @ptrCast(@alignCast(context));
        const count = if (std.mem.indexOf(u8, request.currentUrl(), "/json") != null) &self.of_worker else &self.of_page;
        count.* += 1;
    }

    fn willSend(context: *anyopaque, request: *const fetch.internal.InternalRequest) u64 {
        hears(context, request);
        return 1;
    }

    fn sent(context: *anyopaque, request: *const fetch.internal.InternalRequest, _: *const fetch.network.NetworkRequest) void {
        hears(context, request);
    }

    fn received(context: *anyopaque, request: *const fetch.internal.InternalRequest, _: *const fetch.internal.InternalResponse) void {
        hears(context, request);
    }

    fn finished(context: *anyopaque, request: *const fetch.internal.InternalRequest, _: u64) void {
        hears(context, request);
    }

    fn failed(context: *anyopaque, request: *const fetch.internal.InternalRequest, _: []const u8, _: bool) void {
        hears(context, request);
    }
};

fn whoWatchesThePage() !void {
    const web = try Web.open();
    defer web.close();
    var watcher: Watcher = .{};
    const context = web.browser.scope.existing(fetch.network.NetworkContext) orelse return error.NoNetwork;
    try context.setObserver(watcher.observer());
    defer context.clearObserver();
    try web.run("start('http://other.test/json', { method: 'POST', body: '1', keepalive: true, headers: { 'content-type': 'application/json' } }, 'closes_itself')");
    try web.untilEnded(1);
    try web.untilHeard("/json", 1);
    web.server.release();
    try web.untilHeard("/json", 2);
    try web.run("fetch('/last').catch(() => {});");
    try web.untilHeard("/last", 1);
    try loop_settle.settle(web.browser);
    try testing.expect(watcher.of_page >= 3);
    try testing.expectEqual(0, watcher.of_worker);
}

test "parse2_worker_last_request: who watches the page's requests hears nothing of a worker's, on whose behalf the page's agent goes on" {
    try helpers.onFreshThread(whoWatchesThePage);
}
