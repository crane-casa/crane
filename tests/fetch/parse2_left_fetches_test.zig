//! What a worker's agent leaves to its Browser as it ends (algorithms/left_fetches.zig, GitHub #1636), with no engine: the test is the
//! worker, the window agent, and the service worker that the request is handed to.
//!
//! What the pages see of it is in tests/html/parse2_worker_last_request_test.zig.
const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const fetch = @import("fetch");
const NetworkContext = fetch.network.NetworkContext;
const AsyncFetch = fetch.algorithms.AsyncFetch;
const AgentFetches = fetch.algorithms.AgentFetches;
const LeftFetches = @FieldType(AgentFetches, "left");
const InternalRequest = fetch.internal.InternalRequest;
const InternalResponse = fetch.internal.InternalResponse;
const Call = fetch.internal.service_worker_fetch.Call;
const Route = fetch.internal.service_worker_fetch.Route;
const HoldServer = @import("netthread1_hold_server.zig").HoldServer;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// Two Browsers, by the address alone that names them.
const browsers = [2]u8{ 0, 0 };

/// A Browser's window agent, whose loop is the test.
const Window = struct {
    fetches: AgentFetches,
    woken: std.atomic.Value(u32) = .init(0),

    fn open(self: *Window, allocator: std.mem.Allocator, context: *NetworkContext, browser: *const u8) void {
        self.* = .{ .fetches = .init(allocator) };
        self.fetches.left.open(context, browser, &self.fetches.scheduler.waker);
        self.fetches.scheduler.setWake(.{ .context = self, .wake = wake });
    }

    fn wake(context: *anyopaque) void {
        const self: *Window = @ptrCast(@alignCast(context));
        _ = self.woken.fetchAdd(1, .monotonic);
    }

    fn waiting(self: *const Window) u32 {
        return self.fetches.left.waiting.load(.acquire);
    }

    /// Requests of its own take every connection that the host has, until the server answers what it holds.
    fn takeTheConnections(self: *Window, net: *Net, page: *Worker) !void {
        for (0..6) |_| {
            var buffer: [128]u8 = undefined;
            const request = try InternalRequest.init(testing.allocator, try net.server.url(&buffer, "/hold"));
            request.network = &net.context;
            _ = try AsyncFetch.startStreaming(testing.allocator, request, .{}, &self.fetches, page.client());
        }
        try net.server.awaitHolds(6);
    }

    /// Turns until nothing is on its way.
    fn untilOver(self: *Window) !void {
        const deadline = give_up.Deadline.default();
        while (self.fetches.inFlight() != 0) {
            try deadline.check("what the workers left to be over");
            if (!self.fetches.pump()) self.fetches.scheduler.waitForSockets(5);
        }
    }
};

/// A worker's agent, from its start to its end.
const Worker = struct {
    fetches: AgentFetches,
    has_realm: bool = true,

    fn begin(self: *Worker, browser: *const u8) void {
        self.* = .{ .fetches = .init(testing.allocator) };
        self.fetches.leaves = .{ .browser = browser, .memory = testing.allocator };
    }

    fn client(self: *Worker) AsyncFetch.Client {
        return .{ .context = self, .done = done, .alive = alive, .gone = gone };
    }

    fn done(_: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        var result = outcome catch return;
        result.deinit();
    }

    fn alive(context: *anyopaque) bool {
        const self: *Worker = @ptrCast(@alignCast(context));
        return self.has_realm;
    }

    fn gone(_: *anyopaque) void {}

    const Asks = struct { method: []const u8 = "GET", body: usize = 0, keepalive: bool = true, route: ?Route = null, of_silent_host: bool = false };

    fn ask(self: *Worker, net: *Net, path: []const u8, asks: Asks) !void {
        var buffer: [128]u8 = undefined;
        const request = try InternalRequest.init(testing.allocator, try net.url(&buffer, path, asks.of_silent_host));
        {
            errdefer request.deinit();
            try request.setMethod(asks.method);
            try request.setOrigin(try net.url(&buffer, "", asks.of_silent_host));
            request.mode = .same_origin;
            request.network = &net.context;
            request.keepalive = asks.keepalive;
            request.service_worker = asks.route;
            if (asks.body != 0) {
                const bytes = try testing.allocator.alloc(u8, asks.body);
                @memset(bytes, 'x');
                const body = fetch.internal.Body.fromOwned(testing.allocator, bytes) catch |err| {
                    testing.allocator.free(bytes);
                    return err;
                };
                request.body = .{ .body = body };
            }
        }
        _ = try AsyncFetch.startStreaming(testing.allocator, request, .{}, &self.fetches, self.client());
    }

    /// Its realm goes, then its agent.
    fn end(self: *Worker) void {
        self.has_realm = false;
        _ = self.fetches.sweep();
        self.fetches.deinit();
    }

    fn endElsewhere(self: *Worker) !void {
        const thread = try std.Thread.spawn(.{}, end, .{self});
        thread.join();
    }
};

const Net = struct {
    server: HoldServer = undefined,
    /// A host whose connections stand and which says nothing.
    silent: LoopbackListener = undefined,
    context: NetworkContext = undefined,

    fn start(self: *Net) !void {
        try fetch.network.globalInit();
        errdefer fetch.network.globalCleanup();
        self.silent = try LoopbackListener.open(.{});
        errdefer self.silent.close();
        try self.server.start();
        self.context = .init(testing.allocator);
    }

    fn stop(self: *Net) void {
        self.context.deinit();
        self.server.stop();
        self.silent.close();
        fetch.network.globalCleanup();
    }

    fn url(self: *Net, buffer: []u8, path: []const u8, of_silent_host: bool) ![]const u8 {
        if (!of_silent_host) return self.server.url(buffer, path);
        return std.fmt.bufPrint(buffer, "http://127.0.0.1:{d}{s}", .{ self.silent.port(), path });
    }
};

test "parse2_left_fetches: a request whose worker has ended is sent and answered with the window agent, which each wakes" {
    var net: Net = .{};
    try net.start();
    defer net.stop();
    var window: Window = undefined;
    window.open(testing.allocator, &net.context, &browsers[0]);
    defer window.fetches.deinit();
    var worker: Worker = undefined;
    worker.begin(&browsers[0]);
    // Two of one worker's and so of one port, and one that was not to outlive it.
    try worker.ask(&net, "/hold/1", .{});
    try worker.ask(&net, "/hold/2", .{});
    try worker.ask(&net, "/hold/3", .{ .keepalive = false });
    try testing.expectEqual(0, window.woken.load(.monotonic));
    try worker.endElsewhere();
    try testing.expectEqual(1, window.woken.load(.monotonic));
    try testing.expectEqual(2, window.waiting());
    try testing.expectEqual(2, window.fetches.inFlight());
    try testing.expect(window.fetches.hasToBeSent());
    try testing.expect(window.fetches.pump());
    try testing.expectEqual(0, window.waiting());
    try testing.expectEqual(2, window.fetches.inFlight());

    try net.server.awaitHolds(2);
    const woken = window.woken.load(.monotonic);
    net.server.release();
    const deadline = give_up.Deadline.default();
    while (window.woken.load(.monotonic) == woken) {
        try deadline.check("the answer to wake the window agent");
        clock.sleep(std.time.ns_per_ms / 2);
    }
    try window.untilOver();
    try testing.expectEqual(0, window.fetches.left.bytes);
    // The port that they came with goes with the next look.
    _ = window.fetches.pump();
    try testing.expectEqual(0, window.fetches.scheduler.left.items.len);
}

test "parse2_left_fetches: one that waits for a connection when its worker ends is sent when there is one" {
    var net: Net = .{};
    try net.start();
    defer net.stop();
    var window: Window = undefined;
    window.open(testing.allocator, &net.context, &browsers[0]);
    defer window.fetches.deinit();
    var page: Worker = .{ .fetches = undefined };
    try window.takeTheConnections(&net, &page);
    var worker: Worker = undefined;
    worker.begin(&browsers[0]);
    try worker.ask(&net, "/mark", .{});
    try worker.endElsewhere();
    for (0..20) |_| {
        _ = window.fetches.pump();
        clock.sleep(std.time.ns_per_ms);
    }
    try testing.expectEqual(0, net.server.marks.load(.acquire));
    net.server.release();
    try window.untilOver();
    try testing.expectEqual(1, net.server.marks.load(.acquire));
}

test "parse2_left_fetches: what ended workers leave is one fetch group, waiting and taken up; the next ends with its worker" {
    var net: Net = .{};
    try net.start();
    defer net.stop();
    var window: Window = undefined;
    window.open(testing.allocator, &net.context, &browsers[0]);
    defer window.fetches.deinit();
    // 30,000 bytes each: two are within Fetch's 65,536 with their URLs and headers.
    const Leaving = struct {
        fn worker(on: *Net, bytes: usize) !void {
            var one: Worker = undefined;
            one.begin(&browsers[0]);
            try one.ask(on, "/", .{ .method = "POST", .body = bytes, .of_silent_host = true });
            try one.endElsewhere();
        }
    };
    for ([_]u32{ 1, 2, 2 }) |want| {
        try Leaving.worker(&net, 30_000);
        try testing.expectEqual(want, window.waiting());
        try testing.expect(window.fetches.left.bytes > 30_000 * want and window.fetches.left.bytes <= LeftFetches.limit);
    }
    // Taken up they count as before, for as long as they wait.
    const held = window.fetches.left.bytes;
    _ = window.fetches.pump();
    try testing.expectEqual(2, window.fetches.live.items.len);
    try testing.expectEqual(held, window.fetches.left.bytes);
    try Leaving.worker(&net, 30_000);
    try testing.expectEqual(0, window.waiting());
    // A small one has room beside them.
    try Leaving.worker(&net, 1);
    try testing.expectEqual(1, window.waiting());
    // Over - they have been kept for as long as any is - they count no more.
    window.fetches.kept_limit_ms = 0;
    while (window.fetches.inFlight() != 0) _ = window.fetches.pump();
    try testing.expectEqual(0, window.fetches.left.bytes);
    try Leaving.worker(&net, 60_000);
    try testing.expectEqual(1, window.waiting());
    // And a window agent that ends has it to end.
}

test "parse2_left_fetches: with no window agent it ends with its worker, and with a Profile's another Browser takes a shared worker's" {
    var net: Net = .{};
    try net.start();
    defer net.stop();
    // A worker of its own, of a Browser with no window agent: nobody is there.
    var worker: Worker = undefined;
    worker.begin(&browsers[0]);
    try worker.ask(&net, "/hold", .{});
    try worker.endElsewhere();

    var windows: [2]Window = undefined;
    for (&windows, &browsers) |*window, *browser| window.open(testing.allocator, &net.context, browser);
    defer windows[0].fetches.deinit();
    // Each Browser's worker leaves its request to its own.
    for (&windows, &browsers) |*window, *browser| {
        worker.begin(browser);
        try worker.ask(&net, "/mark", .{});
        try worker.endElsewhere();
        try testing.expectEqual(1, window.waiting());
    }
    windows[1].fetches.deinit();
    // One that is a Profile's, by neither's address, to whoever is there.
    var profile: u8 = 0;
    worker.begin(&profile);
    try worker.ask(&net, "/mark", .{});
    try worker.endElsewhere();
    try testing.expectEqual(2, windows[0].waiting());
    // But not what is in the memory of a Browser that is not there.
    var elsewhere = testing.FailingAllocator.init(testing.allocator, .{});
    worker.begin(&browsers[1]);
    worker.fetches.leaves.?.memory = elsewhere.allocator();
    try worker.ask(&net, "/mark", .{});
    try worker.endElsewhere();
    try testing.expectEqual(2, windows[0].waiting());
    try testing.expect(elsewhere.allocated_bytes != 0 and elsewhere.allocated_bytes == elsewhere.freed_bytes);
    net.server.release();
    try windows[0].untilOver();
    try testing.expect(net.server.marks.load(.acquire) >= 2);
}

/// The service worker that a request is handed to; it answers when the test says so. The call has two holders: the fetch, and this.
const ServiceWorker = struct {
    call: ?*Call = null,
    races: bool = false,

    fn route(self: *ServiceWorker) Route {
        return .{ .context = self, .client = 1, .handle = handle };
    }

    fn handle(context: *anyopaque, _: *const InternalRequest, _: u64) std.mem.Allocator.Error!Route.Start {
        const self: *ServiceWorker = @ptrCast(@alignCast(context));
        const call = try Call.create(testing.allocator);
        self.call = call;
        return if (self.races) .{ .race = call } else .{ .call = call };
    }

    fn answer(self: *ServiceWorker, value: Call.Answer) void {
        const call = self.call.?;
        self.call = null;
        call.answer(value);
        call.release();
    }
};

test "parse2_left_fetches: one that a service worker is asked for goes to the network when it falls back after the worker's end" {
    var net: Net = .{};
    try net.start();
    defer net.stop();
    var window: Window = undefined;
    window.open(testing.allocator, &net.context, &browsers[0]);
    defer window.fetches.deinit();
    for ([_]bool{ false, true }) |taken_up_first| {
        var service_worker: ServiceWorker = .{};
        var worker: Worker = undefined;
        worker.begin(&browsers[0]);
        const marks = net.server.marks.load(.acquire);
        try worker.ask(&net, "/mark", .{ .route = service_worker.route() });
        while (worker.fetches.pump()) {}
        try testing.expect(service_worker.call != null);
        try worker.endElsewhere();
        try testing.expectEqual(1, window.waiting());
        if (taken_up_first) while (window.fetches.pump()) {};
        const woken = window.woken.load(.monotonic);
        service_worker.answer(.fallback);
        // Its answer wakes the agent that waits for it, once one does.
        if (taken_up_first) try testing.expect(window.woken.load(.monotonic) > woken);
        try window.untilOver();
        try testing.expectEqual(marks + 1, net.server.marks.load(.acquire));
    }
}

test "parse2_left_fetches: Handle Fetch's race goes on when its worker has ended: the network wins it, or the service worker does" {
    var net: Net = .{};
    try net.start();
    defer net.stop();
    var window: Window = undefined;
    window.open(testing.allocator, &net.context, &browsers[0]);
    defer window.fetches.deinit();
    for ([_]bool{ true, false }, 1..) |network_wins, holds| {
        var service_worker: ServiceWorker = .{ .races = true };
        var worker: Worker = undefined;
        worker.begin(&browsers[0]);
        try worker.ask(&net, "/hold", .{ .route = service_worker.route() });
        while (worker.fetches.pump()) {}
        try testing.expect(service_worker.call != null);
        try worker.endElsewhere();
        // The two of a race are one that waits, and two when they are taken up.
        try testing.expectEqual(1, window.waiting());
        _ = window.fetches.pump();
        try testing.expectEqual(2, window.fetches.inFlight());
        try net.server.awaitHolds(@intCast(holds));
        if (network_wins) {
            net.server.release();
            try window.untilOver();
            service_worker.answer(.fallback);
            net.server.released.store(false, .release);
        } else {
            service_worker.answer(.network_error);
            try window.untilOver();
        }
    }
}

test "parse2_left_fetches: out of memory it ends, and nothing of it is left" {
    var net: Net = .{};
    try net.start();
    defer net.stop();
    var fails_at: usize = 0;
    while (true) : (fails_at += 1) {
        try testing.expect(fails_at < 100);
        var failing = testing.FailingAllocator.init(testing.allocator, .{});
        var window: Window = undefined;
        window.open(failing.allocator(), &net.context, &browsers[0]);
        defer window.fetches.deinit();
        var service_worker: ServiceWorker = .{ .races = true };
        var worker: Worker = undefined;
        worker.begin(&browsers[0]);
        try worker.ask(&net, "/hold", .{ .route = service_worker.route() });
        while (worker.fetches.pump()) {}
        try worker.endElsewhere();
        failing.fail_index = failing.alloc_index + fails_at;
        _ = window.fetches.pump();
        const failed = failing.has_induced_failure;
        failing.fail_index = std.math.maxInt(usize);
        if (failed and window.fetches.inFlight() == 0) {
            service_worker.answer(.network_error);
            continue;
        }
        service_worker.answer(.network_error);
        try window.untilOver();
        if (!failed) break;
    }
}

test "parse2_left_fetches: workers end on threads of their own while two window agents take up what they leave" {
    var net: Net = .{};
    try net.start();
    defer net.stop();
    const each = 12;
    const Ending = struct {
        net: *Net,
        browser: *const u8,
        failure: ?anyerror = null,

        fn run(self: *@This()) void {
            for (0..each) |_| self.one() catch |err| {
                self.failure = err;
                return;
            };
        }

        fn one(self: *@This()) !void {
            var worker: Worker = undefined;
            worker.begin(self.browser);
            defer worker.end();
            // (Its connections are the host's six at most: some wait for one.)
            for (0..2) |_| try worker.ask(self.net, "/mark", .{});
        }
    };
    const Agent = struct {
        window: *Window,
        ended: *std.atomic.Value(bool),
        failure: ?anyerror = null,

        fn run(self: *@This()) void {
            while (!self.ended.load(.acquire)) {
                if (!self.window.fetches.pump()) self.window.fetches.scheduler.waitForSockets(1);
                clock.sleep(std.time.ns_per_ms / 4);
            }
            self.window.untilOver() catch |err| {
                self.failure = err;
            };
        }
    };
    var windows: [2]Window = undefined;
    for (&windows, &browsers) |*window, *browser| window.open(testing.allocator, &net.context, browser);
    defer for (&windows) |*window| window.fetches.deinit();
    var ended: std.atomic.Value(bool) = .init(false);
    var agents: [2]Agent = undefined;
    var agent_threads: [2]std.Thread = undefined;
    for (&windows, &agents, &agent_threads) |*window, *agent, *thread| {
        agent.* = .{ .window = window, .ended = &ended };
        thread.* = try std.Thread.spawn(.{}, Agent.run, .{agent});
    }
    var endings: [4]Ending = undefined;
    var threads: [4]std.Thread = undefined;
    for (&endings, &threads, 0..) |*ending, *thread, i| {
        ending.* = .{ .net = &net, .browser = &browsers[i % 2] };
        thread.* = try std.Thread.spawn(.{}, Ending.run, .{ending});
    }
    for (&threads) |thread| thread.join();
    ended.store(true, .release);
    for (&agent_threads) |thread| thread.join();
    for (&endings) |ending| if (ending.failure) |err| return err;
    for (&agents) |agent| if (agent.failure) |err| return err;
    try testing.expectEqual(4 * each * 2, net.server.marks.load(.acquire));
}

test "parse2_left_fetches: a clone in other memory owns what its request only borrowed, and ends cleanly at each allocation that fails" {
    var origin = "https://borrowed.test".*;
    var nonce = "borrowed-nonce".*;
    var bytes = "borrowed bytes".*;
    var fails_at: usize = 0;
    while (true) : (fails_at += 1) {
        try testing.expect(fails_at < 1000);
        const source = try InternalRequest.init(testing.allocator, "https://example.test/a");
        var source_is_there = true;
        defer if (source_is_there) source.deinit();
        source.origin = .{ .origin = &origin };
        source.origin_nonce = 7;
        source.cryptographic_nonce_metadata = &nonce;
        source.body = .{ .bytes = &bytes };
        try source.header_list.append("X-Kept", "yes");
        var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fails_at });
        const clone = source.cloneInto(failing.allocator()) catch continue;
        defer clone.deinit();
        source.deinit();
        source_is_there = false;
        @memset(&origin, '?');
        @memset(&nonce, '?');
        @memset(&bytes, '?');
        try testing.expectEqualStrings("https://borrowed.test", clone.origin.origin);
        try testing.expectEqual(7, clone.origin_nonce.?);
        try testing.expectEqualStrings("borrowed-nonce", clone.cryptographic_nonce_metadata);
        try testing.expectEqualStrings("borrowed bytes", clone.body.?.body.getBytes());
        try testing.expectEqualStrings("borrowed bytes", clone.body.?.body.source.bytes);
        try testing.expectEqualStrings("https://example.test/a", clone.currentUrl());
        try testing.expect(clone.header_list.contains("X-Kept"));
        return;
    }
}

test "parse2_left_fetches: a clone in other memory names no object that its body was made of" {
    const source = try InternalRequest.init(testing.allocator, "https://example.test/a");
    defer source.deinit();
    var blob: u8 = 0;
    const body = try fetch.internal.Body.fromBytes(testing.allocator, "a Blob's bytes");
    body.source = .{ .blob = &blob };
    source.body = .{ .body = body };
    const clone = try source.cloneInto(testing.allocator);
    defer clone.deinit();
    try testing.expectEqualStrings("a Blob's bytes", clone.body.?.body.source.bytes);
    try testing.expect(clone.body.?.body.source.bytes.ptr == clone.body.?.body.getBytes().ptr);
}
