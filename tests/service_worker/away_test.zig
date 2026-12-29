//! Service workers where each page has a process of its own (src/service_worker/away.zig, away_host.zig, away_fetches.zig; GitHub #691), with all the ends in
//! one program: the browser, whose Manager has the registrations, pages, and the home of their site's workers, whose Managers ask it over a channel each. The
//! realms are the test's endpoints, and what a worker's thread does is the test's too. Real processes and realms: tests/devtools/bst598_service_workers_test.zig.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const fetch = @import("fetch");
const give_up = @import("give_up");
const html = @import("html");
const ipc = @import("ipc");
const platform = @import("platform");
const runtime = @import("runtime");
const sw = @import("service_worker");
const manager_mod = sw.manager;
const messages = sw.away_messages;
const Manager = sw.Manager;
const InternalRequest = fetch.internal.InternalRequest;
const InternalResponse = fetch.internal.InternalResponse;
const service_worker_fetch = fetch.internal.service_worker_fetch;
const BodyRelay = service_worker_fetch.BodyRelay;
const PortLink = dom.port_links.PortLink;
const SharedWorkerRelay = html.shared_workers_away.SharedWorkerRelay;
const WorkerProcesses = html.worker_processes.WorkerProcesses;

const allocator = testing.allocator;
const origin = "https://example.com";

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

// ----------------------------------------------------------------------------
// The browser
// ----------------------------------------------------------------------------

const Browser = struct {
    scope: runtime.BrowserScope,
    homes: WorkerProcesses,
    manager: Manager,
    processes: sw.away_host.ServiceWorkerProcesses,
    /// The home that was last asked for, and the one that was last let go of.
    asked: std.atomic.Value(u64) = .init(0),
    ended: std.atomic.Value(u64) = .init(0),

    /// It has scripts without a network.
    const host: manager_mod.Host = host: {
        var its = sw.away_host.host;
        its.fetch = scriptOf;
        break :host its;
    };

    fn init(self: *Browser) void {
        self.* = .{ .scope = .init(allocator), .homes = .init(allocator), .manager = .init(allocator), .processes = .init(allocator) };
        self.manager.scope = &self.scope;
        self.homes.setMaker(.{ .context = self, .start = startHome, .end = endHome });
    }

    /// Its processes have gone.
    fn deinit(self: *Browser) void {
        self.processes.deinit();
        self.manager.deinit();
        self.homes.deinit();
        self.scope.deinit();
    }

    fn startHome(context: *anyopaque, _: *WorkerProcesses, home: u64) void {
        const self: *Browser = @ptrCast(@alignCast(context));
        self.asked.store(home, .release);
    }

    fn endHome(context: *anyopaque, _: *WorkerProcesses, home: u64) void {
        const self: *Browser = @ptrCast(@alignCast(context));
        self.ended.store(home, .release);
    }

    fn scriptOf(manager: *Manager, plan: *const sw.registry.FetchPlan) ?sw.registry.FetchOutcome {
        var outcome: sw.registry.FetchOutcome = .{ .has_updated_resources = true, .checked_network = true };
        const own = manager.allocator;
        const url = own.dupe(u8, plan.script_url) catch return .{ .failure = .network };
        const body = own.dupe(u8, "the script") catch return .{ .failure = .network };
        const content_type = own.dupe(u8, "text/javascript") catch return .{ .failure = .network };
        outcome.resources.append(own, .{ .url = url, .body = body, .content_type = content_type }) catch return .{ .failure = .network };
        return outcome;
    }

    /// `process` is the home that is asked for next, once it is.
    fn homeIs(self: *Browser, process: *Process) !void {
        const waiting: give_up.Deadline = .default();
        while (self.asked.load(.acquire) == 0) try waiting.check("a home to be asked for");
        try testing.expect(self.homes.began(self.asked.swap(0, .acq_rel), process.shared));
    }

    /// Nothing is left of any fetch that went through it.
    fn expectNoFetch(self: *Browser) !void {
        const waiting: give_up.Deadline = .default();
        while (true) {
            {
                self.homes.lock();
                defer self.homes.unlock();
                if (self.processes.fetches.count() == 0) return;
            }
            try waiting.check("the last fetch to end");
        }
    }
};

// ----------------------------------------------------------------------------
// A process
// ----------------------------------------------------------------------------

/// A process, with the browser's ends for it: each end read on a thread of its own.
const Process = struct {
    scope: runtime.BrowserScope,
    manager: Manager,
    /// The browser's, and its own.
    channels: [2]*ipc.Channel,
    ports: [2]*PortLink,
    shared: *SharedWorkerRelay,
    relay: *sw.away.ServiceWorkerRelay,
    away: *sw.away.ServiceWorkerChannel,
    threads: [2]std.Thread,
    sink: *runtime.TaskSink,
    realm: Realm = .{},
    has_ended: bool = false,
    /// What its workers were given to do (a home's).
    mutex: std.Io.Mutex = .init,
    fetches: std.ArrayListUnmanaged(Kept) = .empty,
    messages: std.ArrayListUnmanaged(*manager_mod.WorkerMessage) = .empty,

    const Kept = struct { dispatch: *manager_mod.FetchDispatch, worker: u64, generation: u64 };

    /// What a home does with its workers here: they are evaluated and installed at once, and the test does the rest.
    const host: manager_mod.Host = .{
        .fetch = Browser.scriptOf,
        .start = startWorker,
        .dispatch = dispatch,
        .post_message = keepMessage,
        .dispatch_fetch = keepFetch,
    };

    fn init(self: *Process, browser: *Browser) !void {
        const streams = try platform.newPageChannelPair();
        const channels = [2]*ipc.Channel{ try .create(allocator, streams[0], .browser), try .create(allocator, streams[1], .page) };
        const ports = [2]*PortLink{ try .create(allocator, channels[0]), try .create(allocator, channels[1]) };
        const shared: *SharedWorkerRelay = try .create(allocator, &browser.homes, ports[0], channels[0]);
        self.* = .{
            .scope = .init(allocator),
            .manager = .init(allocator),
            .channels = channels,
            .ports = ports,
            .shared = shared,
            .relay = try .create(allocator, &browser.manager, &browser.processes, shared, ports[0], channels[0]),
            .away = try .create(allocator, ports[1], channels[1]),
            .threads = undefined,
            .sink = try .create(allocator),
        };
        // (Once: from the first job on, its thread reads it.)
        if (browser.manager.host != &Browser.host) browser.manager.host = &Browser.host;
        self.manager.host = &host;
        self.realm.endpoint = .{ .sink = self.sink, .realm = &self.realm, .deliver = Realm.deliver, .window_data = Realm.windowData, .window_data_now = Realm.windowData };
        try self.away.serve(&self.manager, &self.scope);
        for (&self.threads, channels) |*thread, channel| thread.* = try .spawn(.{}, ipc.Channel.run, .{channel});
    }

    /// It goes, as one that crashes does; once.
    fn end(self: *Process) void {
        if (self.has_ended) return;
        self.has_ended = true;
        self.channels[1].close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.shared.destroy();
        self.ports[0].release();
        // (Its thread goes on until then, and may still give a worker what came for it.)
        self.manager.deinit();
        for (self.fetches.items) |its| its.dispatch.destroy();
        self.fetches.deinit(allocator);
        for (self.messages.items) |its| its.destroy();
        self.messages.deinit(allocator);
        self.away.destroy();
        self.ports[1].release();
        for (self.channels) |channel| channel.release();
        self.sink.release();
        self.realm.log.deinit(allocator);
        self.scope.deinit();
    }

    /// Its realm is the window at `path`.
    fn open(self: *Process, comptime path: []const u8) !u64 {
        return self.manager.createClient(.{ .kind = .window, .origin = origin, .creation_url = origin ++ path, .secure_context = true, .frame_type = .@"top-level", .endpoint = &self.realm.endpoint });
    }

    /// The browser's end has done all that it does for what this one has said.
    fn settle(self: *Process) !void {
        // (Nobody there hears this.)
        try testing.expectError(error.Refused, self.channels[1].call(.web_locks, "", allocator));
    }

    /// Run its realm's tasks until it was handed `line`.
    fn hears(self: *Process, line: []const u8) !void {
        return self.hearsWith(line, &.{});
    }

    /// `hears`, of something that the realms of `others` have a part in.
    fn hearsWith(self: *Process, line: []const u8, others: []const *Process) !void {
        const waiting: give_up.Deadline = .default();
        errdefer std.debug.print("not heard: {s}\n{s}", .{ line, self.realm.log.items });
        while (std.mem.indexOf(u8, self.realm.log.items, line) == null) {
            try waiting.check(line);
            self.sink.waitForWork(std.time.ns_per_ms);
            try self.runTasks();
            for (others) |other| try other.runTasks();
        }
        self.realm.log.clearRetainingCapacity();
    }

    fn runTasks(self: *Process) !void {
        var posted: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty;
        defer posted.deinit(allocator);
        try self.sink.takeAll(&posted, allocator);
        for (posted.items) |task| task.run(task.data);
    }

    // -- A home's workers

    fn startWorker(manager: *Manager, start: *const manager_mod.WorkerStart) anyerror!manager_mod.Started {
        manager.report(.{ .evaluated = .{ .worker = start.worker_id, .ok = true, .handles_fetch = true } });
        return .{ .link = null };
    }

    fn dispatch(manager: *Manager, _: manager_mod.Started, _: sw.registry.LifecycleEvent, op: u64) void {
        manager.report(.{ .lifecycle_done = .{ .op = op, .failed = false } });
    }

    fn keepMessage(manager: *Manager, _: manager_mod.Started, message: *manager_mod.WorkerMessage, worker: u64, generation: u64) void {
        const self: *Process = @fieldParentPtr("manager", manager);
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.messages.append(allocator, message) catch message.destroy();
        manager.report(.{ .message_done = .{ .worker = worker, .generation = generation } });
    }

    fn keepFetch(manager: *Manager, _: manager_mod.Started, its: *manager_mod.FetchDispatch, worker: u64, generation: u64) void {
        const self: *Process = @fieldParentPtr("manager", manager);
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.fetches.append(allocator, .{ .dispatch = its, .worker = worker, .generation = generation }) catch its.fail();
    }

    /// The next fetch event that one of its workers is to have, whose answer the test gives.
    fn nextFetch(self: *Process) !Kept {
        const waiting: give_up.Deadline = .default();
        while (true) {
            {
                lock(&self.mutex);
                defer unlock(&self.mutex);
                if (self.fetches.items.len != 0) return self.fetches.orderedRemove(0);
            }
            try waiting.check("a fetch event");
        }
    }

    /// Its event is over.
    fn done(self: *Process, kept: Kept) void {
        kept.dispatch.destroy();
        self.manager.report(.{ .fetch_done = .{ .worker = kept.worker, .generation = kept.generation } });
    }

    /// It has nothing of a fetch any more, that it asked for or that it was asked for.
    fn expectNoFetch(self: *Process) !void {
        const waiting: give_up.Deadline = .default();
        while (true) {
            {
                const fetches = &self.away.fetches;
                lock(&fetches.mutex);
                defer unlock(&fetches.mutex);
                if (fetches.asks.count() == 0 and fetches.serves.count() == 0) return;
            }
            try waiting.check("the last fetch to end");
        }
    }
};

/// What a process's realm is handed, a line each. Its thread is the test's.
const Realm = struct {
    endpoint: manager_mod.Endpoint = undefined,
    log: std.ArrayListUnmanaged(u8) = .empty,

    fn deliver(endpoint: *manager_mod.Endpoint, delivery: *manager_mod.Delivery) void {
        const self: *Realm = @fieldParentPtr("endpoint", endpoint);
        self.log.print(allocator, "{t}", .{delivery.*}) catch @panic("no memory");
        switch (delivery.*) {
            .worker_state => |its| self.log.print(allocator, " {t}", .{its.state}) catch @panic("no memory"),
            .controller_change => |its| self.log.print(allocator, " {d}", .{if (its) |worker| worker.id else 0}) catch @panic("no memory"),
            .resolve_registrations => |its| self.log.print(allocator, " {d}", .{its.registrations.len}) catch @panic("no memory"),
            .resolve_clients => |its| for (its.clients) |client| self.log.print(allocator, " {s}", .{client.url}) catch @panic("no memory"),
            .reject => |its| self.log.print(allocator, " {t}", .{its.why.kind()}) catch @panic("no memory"),
            else => {},
        }
        self.log.append(allocator, '\n') catch @panic("no memory");
    }

    fn windowData(_: *manager_mod.Endpoint, _: std.mem.Allocator) ?manager_mod.WindowData {
        return .{};
    }
};

/// The browser's numbers.
const Active = struct { registration: u64, worker: u64, environment: u64 };

/// A page, with the service worker of its site active, which controls it: in `home`, whose realm is that worker's.
fn controlled(browser: *Browser, page: *Process, home: *Process) !Active {
    const client = try page.open("/page");
    try page.manager.schedule(.{
        .job_type = .register,
        .storage_key = origin,
        .scope_url = origin ++ "/",
        .script_url = origin ++ "/sw.js",
        .client = .{ .environment = client, .promise = 1 },
        .referrer = origin ++ "/page",
    });
    try browser.homeIs(home);
    try page.hears("worker_state activated");
    var match = (try browser.manager.match(allocator, origin, origin ++ "/page")).?;
    defer match.deinit(allocator);
    const worker = match.active.?.id;
    // Its thread, as it makes its global and claims its clients.
    const environment = try home.manager.addEnvironment(.{ .kind = .service_worker, .origin = origin, .creation_url = origin ++ "/sw.js", .service_worker_id = worker, .endpoint = &home.realm.endpoint });
    home.manager.report(.{ .claim = .{ .worker = worker, .environment = environment, .promise = 2 } });
    try home.hears("resolve_undefined");
    var buffer: [40]u8 = undefined;
    try page.hears(try std.fmt.bufPrint(&buffer, "controller_change {d}\n", .{worker}));
    return .{ .registration = match.id, .worker = worker, .environment = environment };
}

/// Handle Fetch of a request that the page's realm makes.
fn ask(page: *Process, request: *const InternalRequest) !*service_worker_fetch.Call {
    const route = page.manager.routeForRealm(&page.realm) orelse return error.NoServiceWorker;
    return (try route.handle(route.context, request, route.client)).call;
}

fn get(path: []const u8) !*InternalRequest {
    var buffer: [64]u8 = undefined;
    const request = try InternalRequest.init(allocator, try std.fmt.bufPrint(&buffer, origin ++ "{s}", .{path}));
    request.mode = .cors;
    return request;
}

/// A request with `bytes` for its body.
fn post(path: []const u8, bytes: []const u8) !*InternalRequest {
    const request = try get(path);
    errdefer request.deinit();
    try request.setMethod("POST");
    request.body = .{ .body = try fetch.internal.Body.fromBytes(allocator, bytes) };
    return request;
}

/// What the call was answered with.
fn answerTo(call: *service_worker_fetch.Call) !service_worker_fetch.Call.Answer {
    // (Longer than the whole test may take: no answer is an error of the test's launcher.)
    return call.wait(std.math.maxInt(u32), null) orelse error.NoAnswer;
}

fn response(status: u16) !*InternalResponse {
    const its = try InternalResponse.init(allocator);
    its.status = status;
    return its;
}

/// Three processes and the browser, with a worker.
const All = struct {
    browser: Browser,
    page: Process,
    other: Process,
    home: Process,

    fn start(self: *All) !void {
        self.browser.init();
        for ([_]*Process{ &self.page, &self.other, &self.home }) |process| try process.init(&self.browser);
    }

    fn stop(self: *All) void {
        for ([_]*Process{ &self.page, &self.other, &self.home }) |process| process.end();
        self.browser.deinit();
    }
};

test "pages in two processes have one registration, whose worker is in a third; the page that made it goes, and it stays" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var all: All = undefined;
    try all.start();
    defer all.stop();
    const other = try all.other.open("/other");
    // (matchAll() gives the clients in the order that the browser has heard of them.)
    try all.other.settle();
    const active = try controlled(&all.browser, &all.page, &all.home);
    try all.other.hears("controller_change");
    try all.other.manager.getRegistrations(other, 3);
    try all.other.hears("resolve_registrations 1");
    // (Each finds its window's data in a task of its own.)
    try all.home.manager.matchAll(active.environment, active.worker, false, .window, 4);
    try all.home.hearsWith("resolve_clients " ++ origin ++ "/other " ++ origin ++ "/page", &.{ &all.page, &all.other });

    all.page.end();
    try all.page.init(&all.browser);
    const again = try all.page.open("/page");
    try all.page.manager.getRegistrations(again, 5);
    try all.page.hears("resolve_registrations 1");
    try testing.expectEqual(1, all.browser.manager.registrationCount());
}

test "a fetch, its request's body and its answer's cross in pieces, and nothing is left of them" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var all: All = undefined;
    try all.start();
    defer all.stop();
    _ = try controlled(&all.browser, &all.page, &all.home);
    const long = try allocator.alloc(u8, sw.away_fetch.window + 2 * sw.away_fetch.piece + 3);
    defer allocator.free(long);
    for (long, 0..) |*byte, i| byte.* = @truncate(i * 7 / 3);
    for ([_][]const u8{ "", "short", long }) |sent| {
        const request = if (sent.len == 0) try get("/asked") else try post("/asked", sent);
        defer request.deinit();
        const call = try ask(&all.page, request);
        defer call.release();
        const kept = try all.home.nextFetch();
        const its = kept.dispatch.request;
        try testing.expectEqualStrings(origin ++ "/asked", its.currentUrl());
        try testing.expectEqualStrings(if (sent.len == 0) "GET" else "POST", its.method);
        if (sent.len != 0) try testing.expect(std.mem.eql(u8, sent, its.body.?.body.getBytes()));
        // It is answered with a body that is still to be written, and more of it than may be under way.
        const relay = try BodyRelay.create(allocator);
        kept.dispatch.call.answer(.{ .response = .{ .response = try response(203), .body = relay } });
        all.home.done(kept);
        for ([_][]const u8{ "first ", long, " last" }) |bytes| try testing.expect(relay.write(bytes));
        relay.close();
        relay.release();
        const answer = (try answerTo(call)).response;
        defer answer.response.deinit();
        defer answer.body.?.release();
        try testing.expectEqual(203, answer.response.status);
        const bytes = try answer.body.?.collect(allocator, std.math.maxInt(u32), null);
        defer allocator.free(bytes);
        try testing.expectEqual("first ".len + long.len + " last".len, bytes.len);
        try testing.expect(std.mem.eql(u8, long, bytes["first ".len..][0..long.len]));
        try testing.expect(std.mem.endsWith(u8, bytes, " last"));
        for ([_]*Process{ &all.page, &all.home }) |process| try process.expectNoFetch();
        try all.browser.expectNoFetch();
    }
}

test "a fetch that its worker does not answer, that nobody waits for any more, and one whose answer nobody reads" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var all: All = undefined;
    try all.start();
    defer all.stop();
    _ = try controlled(&all.browser, &all.page, &all.home);
    for ([_]service_worker_fetch.Call.Answer{ .fallback, .network_error }) |said| {
        const request = try get("/asked");
        defer request.deinit();
        const call = try ask(&all.page, request);
        defer call.release();
        const kept = try all.home.nextFetch();
        kept.dispatch.call.answer(said);
        all.home.done(kept);
        try testing.expectEqual(std.meta.activeTag(said), std.meta.activeTag(try answerTo(call)));
    }
    {
        // Given up on: its worker hears so.
        const request = try get("/asked");
        defer request.deinit();
        const call = try ask(&all.page, request);
        const kept = try all.home.nextFetch();
        call.abandon();
        call.release();
        const waiting: give_up.Deadline = .default();
        while (!kept.dispatch.call.isAbandoned()) try waiting.check("the worker to hear of it");
        // It answers all the same.
        const relay = try BodyRelay.create(allocator);
        kept.dispatch.call.answer(.{ .response = .{ .response = try response(200), .body = relay } });
        try testing.expect(!relay.write("nobody's"));
        relay.release();
        all.home.done(kept);
    }
    {
        // Its reader goes: the worker's end of the body hears that.
        const request = try get("/asked");
        defer request.deinit();
        const call = try ask(&all.page, request);
        defer call.release();
        const kept = try all.home.nextFetch();
        const relay = try BodyRelay.create(allocator);
        defer relay.release();
        kept.dispatch.call.answer(.{ .response = .{ .response = try response(200), .body = relay } });
        all.home.done(kept);
        try testing.expect(relay.write("read"));
        const answer = (try answerTo(call)).response;
        answer.response.deinit();
        answer.body.?.cancel();
        answer.body.?.release();
        const waiting: give_up.Deadline = .default();
        while (relay.write("more")) try waiting.check("the reader's end to be heard of");
    }
    for ([_]*Process{ &all.page, &all.home }) |process| try process.expectNoFetch();
    try all.browser.expectNoFetch();
}

test "a request, or an answer, with more headers than a message has room for is a network error, and the next one is none" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var all: All = undefined;
    try all.start();
    defer all.stop();
    _ = try controlled(&all.browser, &all.page, &all.home);
    const long: [5000]u8 = @splat('a');
    const body = try allocator.alloc(u8, sw.away_fetch.piece + 1);
    defer allocator.free(body);
    @memset(body, 'b');
    for ([_]*Process{ &all.page, &all.home }) |process| process.away.fetches.longest = 4096;
    {
        const request = try post("/asked", body);
        defer request.deinit();
        try request.header_list.append("x", &long);
        const call = try ask(&all.page, request);
        defer call.release();
        try testing.expect(try answerTo(call) == .network_error);
    }
    for ([_][]const u8{ &long, "short" }) |value| {
        const request = try get("/asked");
        defer request.deinit();
        const call = try ask(&all.page, request);
        defer call.release();
        const kept = try all.home.nextFetch();
        const its = try response(200);
        try its.header_list.append("x", value);
        const relay = try BodyRelay.create(allocator);
        defer relay.release();
        kept.dispatch.call.answer(.{ .response = .{ .response = its, .body = relay } });
        all.home.done(kept);
        // (Whoever writes the body hears that nobody reads it.)
        try testing.expectEqual(value.len != long.len, relay.write("its body"));
        relay.close();
        const answer = switch (try answerTo(call)) {
            .response => |answer| answer,
            else => |other| {
                try testing.expect(other == .network_error);
                try testing.expectEqual(long.len, value.len);
                continue;
            },
        };
        defer answer.response.deinit();
        defer answer.body.?.release();
        const read = try answer.body.?.collect(allocator, std.math.maxInt(u32), null);
        defer allocator.free(read);
        try testing.expectEqualStrings("its body", read);
        const x = (try answer.response.header_list.get(allocator, "x")).?;
        defer allocator.free(x);
        try testing.expectEqualStrings("short", x);
    }
    for ([_]*Process{ &all.page, &all.home }) |process| try process.expectNoFetch();
    try all.browser.expectNoFetch();
}

test "a home that goes leaves the fetches that it was to answer to the network, but one that it may have sent, and a page that goes takes its own back" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var all: All = undefined;
    try all.start();
    defer all.stop();
    _ = try controlled(&all.browser, &all.page, &all.home);
    const request = try get("/asked");
    defer request.deinit();
    const posted = try post("/posted", "one");
    defer posted.deinit();
    // Two that have no answer yet, and one with half its body.
    const waiting_for = try ask(&all.page, request);
    defer waiting_for.release();
    (try all.home.nextFetch()).dispatch.destroy();
    const waiting_too = try ask(&all.page, posted);
    defer waiting_too.release();
    (try all.home.nextFetch()).dispatch.destroy();
    const half = try ask(&all.page, request);
    defer half.release();
    const kept = try all.home.nextFetch();
    const relay = try BodyRelay.create(allocator);
    defer relay.release();
    kept.dispatch.call.answer(.{ .response = .{ .response = try response(200), .body = relay } });
    kept.dispatch.destroy();
    try testing.expect(relay.write("half"));
    const answer = (try answerTo(half)).response;
    defer answer.response.deinit();
    defer answer.body.?.release();
    all.home.end();
    try testing.expectError(error.NetworkError, answer.body.?.collect(allocator, std.math.maxInt(u32), null));
    // (Nobody can say of the second one whether its worker has sent it.)
    try testing.expectEqual(.fallback, std.meta.activeTag(try answerTo(waiting_for)));
    try testing.expectEqual(.network_error, std.meta.activeTag(try answerTo(waiting_too)));
    try all.page.expectNoFetch();

    // No process comes for the next two: no worker has had them.
    const lost = [2]*service_worker_fetch.Call{ try ask(&all.page, request), try ask(&all.page, posted) };
    defer for (lost) |call| call.release();
    const asked: give_up.Deadline = .default();
    while (all.browser.asked.load(.acquire) == 0) try asked.check("a home to be asked for");
    // (The Manager has both by now, before it hears of that.)
    try all.page.settle();
    all.browser.homes.failed(all.browser.asked.swap(0, .acq_rel));
    for (lost) |call| try testing.expectEqual(.fallback, std.meta.activeTag(try answerTo(call)));
    try all.page.expectNoFetch();
    try all.browser.expectNoFetch();

    // The next one has a worker in a new home; and the page goes with it under way.
    try all.home.init(&all.browser);
    const last = try ask(&all.page, request);
    defer last.release();
    try all.browser.homeIs(&all.home);
    const other = try all.home.nextFetch();
    try testing.expect(last.take() == null);
    all.page.end();
    const waiting: give_up.Deadline = .default();
    while (!other.dispatch.call.isAbandoned()) try waiting.check("the worker to hear of it");
    all.home.done(other);
    try all.home.expectNoFetch();
    try all.browser.expectNoFetch();
    try all.page.init(&all.browser);
}

test "a browser context goes while a fetch of its waits for a worker whose process never comes" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    // Its worker is on its way there, or is not yet: the Manager's thread goes on for as long as the Manager does.
    for ([_]bool{ true, false }) |is_on_its_way| {
        var all: All = undefined;
        try all.start();
        _ = try controlled(&all.browser, &all.page, &all.home);
        all.home.end();
        const request = try get("/asked");
        defer request.deinit();
        const call = try ask(&all.page, request);
        defer call.release();
        const waiting: give_up.Deadline = .default();
        if (is_on_its_way) while (all.browser.asked.load(.acquire) == 0) try waiting.check("a home to be asked for");
        try all.page.settle();
        all.page.end();
        all.other.end();
        all.browser.deinit();
        try testing.expect(call.take() == null);
    }
}

test "a process that speaks of what is not its own is no page's" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var all: All = undefined;
    try all.start();
    defer all.stop();
    const active = try controlled(&all.browser, &all.page, &all.home);
    const text = "x";
    const client: messages.NewEnvironment = .{
        .number = 1,
        .client_id = sw.registry.uuidOf(@splat(7)),
        .kind = .window,
        .origin = "https://other.example",
        .storage_key = "https://other.example",
        .creation_url = "https://other.example/",
        .secure_context = true,
        .frame_type = .@"top-level",
        .service_worker = 0,
        .created = .{ .reserved = 0, .creator = 0, .navigable = 0, .controller = 0 },
    };
    var no_worker = client;
    no_worker.kind = .service_worker;
    no_worker.created = null;
    var not_its_worker = no_worker;
    not_its_worker.service_worker = active.worker;
    var reserved = client;
    reserved.number = 2;
    reserved.created.?.reserved = 9;
    const strange = [_]messages.FromProcess{
        // Twice, a service worker that is none, one that it does not run, and a client that it had not reserved.
        .{ .environment = client },
        .{ .environment = no_worker },
        .{ .environment = not_its_worker },
        .{ .environment = reserved },
        .{ .left = 5 },
        .{ .unreserve = 5 },
        .{ .get_ready = 5 },
        // Another origin's registration, and its worker.
        .{ .job = .{ .environment = 1, .promise = 1, .what = .{ .update = active.registration }, .client = null, .referrer = null } },
        .{ .navigation_preload = .{ .environment = 1, .promise = 1, .registration = active.registration, .op = .enable } },
        .{ .post_message = .{ .worker = active.worker, .from = .{ .client = .{ .environment = 1, .window = null } }, .message = null } },
        .{ .post_message = .{ .worker = active.worker, .from = .{ .service_worker = active.worker }, .message = null } },
        // What a home alone says, of a worker that it runs.
        .{ .report = .{ .evaluated = .{ .worker = active.worker, .ok = true, .handles_fetch = true } } },
        .{ .report = .{ .fetch_done = .{ .worker = active.worker, .generation = 1 } } },
        .{ .report = .{ .stopping = .{ .worker = active.worker } } },
        .{ .ended = active.worker },
        .{ .skip_waiting = .{ .environment = 1, .promise = 1 } },
        .{ .claim = .{ .environment = 1, .promise = 1 } },
        .{ .add_routes = .{ .environment = 1, .promise = 1, .rules = &.{} } },
        .{ .match_all = .{ .environment = 1, .promise = 1, .include_uncontrolled = true, .client_type = .all } },
        .{ .get_client = .{ .environment = 1, .promise = 1, .id = text } },
        .{ .devtools_attached = .{ .worker = active.worker, .attached = true } },
        .{ .post_to_client = .{ .worker = active.worker, .client = 1, .message = null } },
    };
    for (strange) |words| {
        var process: Process = undefined;
        try process.init(&all.browser);
        defer process.end();
        process.away.tell(.{ .environment = client });
        try process.settle();
        process.away.tell(words);
        errdefer std.debug.print("{t}\n", .{words});
        try testing.expectError(error.Gone, process.channels[1].call(.web_locks, "", allocator));
        try testing.expectEqual(ipc.End.malformed, process.channels[0].ended.load(.acquire));
    }
    // Nothing came of any of it.
    const request = try get("/asked");
    defer request.deinit();
    const call = try ask(&all.page, request);
    defer call.release();
    const kept = try all.home.nextFetch();
    kept.dispatch.call.answer(.fallback);
    all.home.done(kept);
    try testing.expect(try answerTo(call) == .fallback);
}

test "a process that calls two fetches alike, or says more of a body than anybody has read, is no page's" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    for ([_]bool{ false, true }) |says_too_much| {
        var all: All = undefined;
        try all.start();
        defer all.stop();
        _ = try controlled(&all.browser, &all.page, &all.home);
        // A body waits in the browser's process until its worker is there: this one never comes.
        if (says_too_much) all.home.end();
        defer if (says_too_much) all.home.init(&all.browser) catch @panic("no process");
        const request = try post("/asked", "x");
        defer request.deinit();
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        const its: messages.NewFetch = .{
            .number = 77,
            .from = .{ .client = all.page.manager.routeForRealm(&all.page.realm).?.client },
            .request = try .of(arena.allocator(), request, .{ .parts = std.math.maxInt(u32) }),
            .replaces_client_id = "",
            .timing_start = 0,
        };
        all.page.away.tell(.{ .fetch = its });
        const piece = try arena.allocator().alloc(u8, sw.away_fetch.piece);
        @memset(piece, 'b');
        for (0..sw.away_fetch.window / piece.len + 1) |_| all.page.away.tell(.{ .body = .{ .of = .{ .asks = true, .number = 77 }, .bytes = piece, .end = .open } });
        try all.page.settle();
        try testing.expectEqual(ipc.End.open, all.page.channels[0].ended.load(.acquire));
        all.page.away.tell(if (says_too_much) .{ .body = .{ .of = .{ .asks = true, .number = 77 }, .bytes = "b", .end = .open } } else .{ .fetch = its });
        try testing.expectError(error.Gone, all.page.channels[1].call(.web_locks, "", allocator));
        try testing.expectEqual(ipc.End.malformed, all.page.channels[0].ended.load(.acquire));
    }
}

/// Values by chance, most of them ones that mean something here: what a process may say that harm has come to. What is made stands in `arena`.
const Chance = struct {
    random: std.Random,
    arena: std.mem.Allocator,
    numbers: []const u64,
    ids: []const messages.ClientId,
    /// How deep in a message it is: a router rule's condition has conditions.
    depth: u32 = 0,

    const texts = [_][]const u8{ "", "x", origin, origin ++ "/", origin ++ "/sw.js", origin ++ "/page", "/x", "https://other.example", "https://other.example/", "GET", "POST", "text/javascript", "\xff\xfe\x00", "a\r\nb: c", "https://[" };

    fn of(self: *Chance, comptime T: type, items: []const T) T {
        return items[self.random.uintLessThan(usize, items.len)];
    }

    fn any(self: *Chance, comptime T: type) std.mem.Allocator.Error!T {
        @setEvalBranchQuota(20_000);
        if (T == messages.ClientId) return self.of(T, self.ids);
        self.depth += 1;
        defer self.depth -= 1;
        const is_deep = self.depth > 12;
        switch (@typeInfo(T)) {
            .void => return {},
            .bool => return self.random.boolean(),
            .int => return std.math.cast(T, self.of(u64, self.numbers)) orelse self.random.int(T),
            .float => return if (self.random.boolean()) @floatFromInt(self.random.int(i32)) else std.math.nan(T),
            .@"enum" => return self.of(T, std.enums.values(T)),
            .optional => |optional| return if (is_deep or self.random.boolean()) null else try self.any(optional.child),
            .array => |array| {
                var its: T = undefined;
                for (&its) |*item| item.* = try self.any(array.child);
                return its;
            },
            .pointer => |pointer| {
                if (pointer.size == .one) {
                    const its = try self.arena.create(pointer.child);
                    its.* = try self.any(pointer.child);
                    return its;
                }
                if (pointer.child == u8) return try self.arena.dupe(u8, self.of([]const u8, &texts));
                const its = try self.arena.alloc(pointer.child, if (is_deep) 0 else self.random.uintLessThan(usize, 3));
                for (its) |*item| item.* = try self.any(pointer.child);
                return its;
            },
            .@"struct" => |info| {
                var its: T = undefined;
                inline for (info.field_names, info.field_types) |name, Field| @field(its, name) = try self.any(Field);
                return its;
            },
            .@"union" => |info| {
                const which = self.random.uintLessThan(usize, info.field_names.len);
                inline for (info.field_names, info.field_types, 0..) |name, Field, i| if (which == i) return @unionInit(T, name, try self.any(Field));
                unreachable;
            },
            else => @compileError("no message of a process has a " ++ @typeName(T)),
        }
    }

    /// `process` says a few such things, and all of them are heard, or those before the one that it is ended for.
    fn say(self: *Chance, process: *Process) !void {
        for (0..self.random.uintLessThan(usize, 12)) |_| {
            var said = try self.any(messages.FromProcess);
            // (Else nearly all are of something that it has not.)
            if (self.random.uintLessThan(u8, 4) == 0) said = .{ .environment = .{ .number = self.random.uintLessThan(u64, 40) + 1, .client_id = try self.any(messages.ClientId), .kind = .window, .origin = origin, .storage_key = origin, .creation_url = origin ++ "/page", .secure_context = true, .frame_type = .@"top-level", .service_worker = 0, .created = null } };
            process.away.tell(said);
        }
        if (process.channels[1].call(.web_locks, "", allocator)) |answer| allocator.free(answer) else |err| switch (err) {
            error.Refused, error.Gone => {},
            error.OutOfMemory => return err,
        }
    }
};

test "whatever a page's process says, or a home, the browser goes on, and so does the page beside it" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var random: std.Random.DefaultPrng = .init(testing.random_seed);
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    for (0..10) |_| {
        var all: All = undefined;
        try all.start();
        defer all.stop();
        const active = try controlled(&all.browser, &all.page, &all.home);
        const client = all.page.manager.routeForRealm(&all.page.realm).?.client;
        var chance: Chance = .{
            .random = random.random(),
            .arena = arena.allocator(),
            .numbers = &.{ 0, 1, 2, 3, 4, 5, 200, 404, active.worker, active.registration, active.environment, std.math.maxInt(u32), std.math.maxInt(u64) },
            .ids = &.{ all.page.manager.clientIdOf(client).?, sw.registry.uuidOf(@splat(7)) },
        };
        for (0..20) |_| {
            _ = arena.reset(.retain_capacity);
            var process: Process = undefined;
            try process.init(&all.browser);
            defer process.end();
            try chance.say(&process);
        }
        // And one that has the worker, each time that the page asks for it.
        all.home.end();
        defer all.home.init(&all.browser) catch @panic("no process");
        for (0..10) |_| {
            _ = arena.reset(.retain_capacity);
            const request = try get("/asked");
            defer request.deinit();
            const route = all.page.manager.routeForRealm(&all.page.realm) orelse break;
            const call = switch (try route.handle(route.context, request, route.client)) {
                .call, .race => |call| call,
                .network => break,
            };
            defer call.release();
            var process: Process = undefined;
            try process.init(&all.browser);
            defer process.end();
            const waiting: give_up.Deadline = .default();
            while (all.browser.asked.load(.acquire) == 0) {
                if (call.take()) |answer| {
                    service_worker_fetch.freeAnswer(answer);
                    break;
                }
                try waiting.check("a home to be asked for, or an answer");
            } else {
                _ = all.browser.homes.began(all.browser.asked.swap(0, .acq_rel), process.shared);
                try chance.say(&process);
            }
            call.abandon();
        }
        try all.page.manager.getRegistrations(client, 9);
        try all.page.hears("resolve_registrations");
    }
}
