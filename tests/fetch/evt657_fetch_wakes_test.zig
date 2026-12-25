//! What ends the wait of an open fetch wakes the event loop that waits for it (GitHub #1285, #1356).
//!
//! An agent's loop turned once a millisecond while any fetch of its was open, because three things came without a word: a service
//! worker's answer, a body that another thread writes, and that thread's word that it reads a request's body no more. A page that held
//! one open request, as every chat and ticker does, woke 800 times a second for it. Each of the three now tells the agent's loop, as
//! the network thread's news always did, and `AgentFetches.sleepBoundMs` says how long the loop may sleep for the rest.
//!
//! No engine and no network here: the test is the service worker, and counts what the loop's wake target hears.
const std = @import("std");
const testing = std.testing;
const io = std.testing.io;
const give_up = @import("give_up");
const fetch = @import("fetch");
const orb = fetch.algorithms.orb;
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const AsyncFetch = fetch.algorithms.AsyncFetch;
const AgentFetches = fetch.algorithms.AgentFetches;
const InternalRequest = fetch.internal.InternalRequest;
const InternalResponse = fetch.internal.InternalResponse;
const body_pipe = fetch.internal.body_pipe;
const swf = fetch.internal.service_worker_fetch;

/// The loop that waits: counts how often it is woken.
const Loop = struct {
    woken: std.atomic.Value(u32) = .init(0),
    seen: u32 = 0,

    fn watch(self: *Loop, fetches: *AgentFetches) void {
        fetches.scheduler.setWake(.{ .context = self, .wake = wake });
    }

    fn wake(context: *anyopaque) void {
        const self: *Loop = @ptrCast(@alignCast(context));
        _ = self.woken.fetchAdd(1, .monotonic);
    }

    /// Whether something woke it since the last look.
    fn expectWoken(self: *Loop, want: bool, what: []const u8) !void {
        const now = self.woken.load(.monotonic);
        defer self.seen = now;
        if ((now != self.seen) == want) return;
        std.debug.print("{s}: the loop was woken {d} times\n", .{ what, now - self.seen });
        return error.TestUnexpectedResult;
    }
};

/// A service worker that is asked and answers when the test says so. The call has two holders: the fetch, and this.
const Worker = struct {
    call: ?*swf.Call = null,
    /// The body of a request that is still arriving, for the worker to read.
    upload: ?swf.Upload = null,

    fn handle(context: *anyopaque, _: *const InternalRequest, _: u64) std.mem.Allocator.Error!swf.Route.Start {
        const self: *Worker = @ptrCast(@alignCast(context));
        const call = try swf.Call.create(testing.allocator);
        call.upload = self.upload;
        self.call = call;
        return .{ .call = call };
    }

    fn answer(self: *Worker, value: swf.Call.Answer) void {
        const call = self.call.?;
        self.call = null;
        call.answer(value);
        call.release();
    }
};

const Client = struct {
    done: bool = false,
    finished: bool = false,
    result: ?fetch.algorithms.FetchResult = null,

    fn client(self: *Client) AsyncFetch.Client {
        return .{ .context = self, .done = onDone, .alive = alive, .gone = gone, .finished = onFinished };
    }

    fn onDone(context: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        const self: *Client = @ptrCast(@alignCast(context));
        self.done = true;
        self.result = outcome catch null;
    }

    fn onFinished(context: *anyopaque) void {
        const self: *Client = @ptrCast(@alignCast(context));
        self.finished = true;
    }

    fn alive(_: *anyopaque) bool {
        return true;
    }

    fn gone(_: *anyopaque) void {}

    fn deinit(self: *Client) void {
        if (self.result) |*r| r.deinit();
    }
};

fn ask(fetches: *AgentFetches, worker: *Worker, client: *Client) !void {
    const request = try InternalRequest.init(testing.allocator, "https://a.test/asked");
    request.mode = .same_origin;
    try request.setOrigin("https://a.test");
    request.service_worker = .{ .context = worker, .client = 1, .handle = Worker.handle };
    _ = try AsyncFetch.startStreaming(testing.allocator, request, .{}, fetches, client.client());
    // The worker is asked as the fetch starts, or by its first turn.
    while (fetches.pump()) {}
    if (worker.call == null) return error.TestExpectedServiceWorkerCall;
}

fn responseOf(relay: ?*swf.BodyRelay) !swf.Call.Answer {
    const response = try InternalResponse.init(testing.allocator);
    response.response_type = .basic;
    try response.addUrl("https://a.test/asked");
    return .{ .response = .{ .response = response, .body = relay } };
}

test "evt657 wakes: a service worker's answer, each piece of its body and the end wake the loop that waits, and nothing is there to do before" {
    try fetch.network.globalInit();
    defer fetch.network.globalCleanup();
    var fetches = AgentFetches.init(testing.allocator);
    defer fetches.deinit();
    var loop: Loop = .{};
    loop.watch(&fetches);
    var worker: Worker = .{};
    var client: Client = .{};
    defer client.deinit();
    try ask(&fetches, &worker, &client);
    try loop.expectWoken(false, "before the answer");
    try testing.expect(!fetches.pump());

    const relay = try swf.BodyRelay.create(testing.allocator);
    worker.answer(try responseOf(relay));
    try loop.expectWoken(true, "the answer");
    while (fetches.pump()) {}
    try testing.expect(client.done);
    // The body is open and nothing of it has come: a turn finds nothing to do.
    try loop.expectWoken(false, "after the answer was taken");
    try testing.expect(!fetches.pump());

    for ([_][]const u8{ "one", "two" }) |piece| {
        try testing.expect(relay.write(piece));
        try loop.expectWoken(true, piece);
        try testing.expect(fetches.pump());
        try testing.expect(!fetches.pump());
    }
    try testing.expect(!client.finished);
    relay.close();
    relay.release();
    try loop.expectWoken(true, "the end");
    while (fetches.pump()) {}
    try testing.expect(client.finished);
    try testing.expectEqual(@as(usize, 0), fetches.inFlight());
}

test "evt657 wakes: a request's body that a worker reads wakes the worker's loop as it comes, and the page's when the worker reads no more" {
    try fetch.network.globalInit();
    defer fetch.network.globalCleanup();
    var page = AgentFetches.init(testing.allocator);
    defer page.deinit();
    var page_loop: Loop = .{};
    page_loop.watch(&page);
    var workers = AgentFetches.init(testing.allocator);
    defer workers.deinit();
    var worker_loop: Loop = .{};
    worker_loop.watch(&workers);

    const source = try body_pipe.PipeSource.create(testing.allocator);
    // The request's own branch of the body, for the network.
    const own = try source.branch();
    defer own.release();
    const relay = try swf.BodyRelay.create(testing.allocator);
    var worker: Worker = .{ .upload = .{ .pipe = try source.branch(), .relay = relay } };
    const read = try workers.readRelay(relay);
    var client: Client = .{};
    defer client.deinit();
    try ask(&page, &worker, &client);
    try worker_loop.expectWoken(false, "before any of the body");
    try testing.expect(!workers.pump());

    source.push("piece");
    _ = page.pump();
    try worker_loop.expectWoken(true, "a piece of the request's body");
    try testing.expect(workers.pump());
    try testing.expect(!workers.pump());
    try page_loop.expectWoken(false, "while the worker reads");

    // event.request.body.cancel(): nobody reads the relay any more, and the page's side lets its branch of the body go.
    read.release();
    try page_loop.expectWoken(true, "the worker reads no more");
    _ = page.pump();
    _ = workers.pump();
    try testing.expectEqual(@as(usize, 0), workers.inFlight());
    source.finish();
    worker.answer(.network_error);
    try page_loop.expectWoken(true, "the answer");
    while (page.pump()) {}
    try testing.expectEqual(@as(usize, 0), page.inFlight());
}

test "evt657 wakes: a body that comes after the agent's end wakes nobody" {
    try fetch.network.globalInit();
    defer fetch.network.globalCleanup();
    var loop: Loop = .{};
    const relay = try swf.BodyRelay.create(testing.allocator);
    const read = blk: {
        var fetches = AgentFetches.init(testing.allocator);
        defer fetches.deinit();
        loop.watch(&fetches);
        break :blk try fetches.readRelay(relay);
    };
    defer read.release();
    loop.seen = loop.woken.load(.monotonic);
    try testing.expect(!relay.write("late"));
    relay.close();
    relay.release();
    try loop.expectWoken(false, "after the end");
}

test "evt657 wakes: the loop may sleep as long as it likes for a relay and an answer, and to the end of its time for a fetch kept without its page" {
    if (comptime !@hasDecl(AgentFetches, "sleepBoundMs")) return error.TestExpectedASleepBound;
    try fetch.network.globalInit();
    defer fetch.network.globalCleanup();
    var fetches = AgentFetches.init(testing.allocator);
    defer fetches.deinit();
    try testing.expectEqual(@as(?u64, null), fetches.sleepBoundMs());
    var worker: Worker = .{};
    var client: Client = .{};
    defer client.deinit();
    try ask(&fetches, &worker, &client);
    try testing.expectEqual(@as(?u64, null), fetches.sleepBoundMs());
    // A step that was taken may be what another fetch waits for: one more look.
    fetches.stirred = true;
    try testing.expectEqual(@as(?u64, 1), fetches.sleepBoundMs());
    try testing.expect(!fetches.pump());
    try testing.expectEqual(@as(?u64, null), fetches.sleepBoundMs());
    // A keepalive request whose page has gone runs on for `kept_limit_ms`, and `sweep` ends it then: the loop has to turn for that.
    fetches.live.items[0].kept_since_ms = 0;
    fetches.kept_limit_ms = 0;
    try testing.expectEqual(@as(?u64, 0), fetches.sleepBoundMs());
    fetches.kept_limit_ms = std.math.maxInt(i64);
    try testing.expect(fetches.sleepBoundMs().? > std.time.ms_per_day);
    fetches.live.items[0].kept_since_ms = null;
    // The wait for another fetch's response in the HTTP cache has no word of its own.
    fetches.live.items[0].awaiting_http_cache = true;
    try testing.expectEqual(@as(?u64, 1), fetches.sleepBoundMs());
    fetches.live.items[0].awaiting_http_cache = false;
    worker.answer(.network_error);
    while (fetches.pump()) {}
}

/// The engine's parser, with every place for a parse taken until the test frees one.
const Parser = struct {
    busy: bool = true,
    state: orb.StreamState = .parsing,

    fn of(context: *anyopaque) *Parser {
        return @ptrCast(@alignCast(context));
    }

    fn parse(_: *anyopaque, _: []const u8) error{ NotSupported, OutOfMemory }!bool {
        return error.NotSupported;
    }

    fn begin(context: *anyopaque) error{ NotSupported, Busy, OutOfMemory }!*anyopaque {
        return if (of(context).busy) error.Busy else context;
    }

    fn push(_: *anyopaque, _: *anyopaque, _: []const u8) error{OutOfMemory}!void {}

    fn end(_: *anyopaque, _: *anyopaque) void {}

    fn stateOf(context: *anyopaque, _: *anyopaque) orb.StreamState {
        return of(context).state;
    }

    fn finish(_: *anyopaque, _: *anyopaque, _: []const u8) error{OutOfMemory}!bool {
        return true;
    }

    fn release(_: *anyopaque, _: *anyopaque) void {}

    const steps: orb.ScriptSteps = .{ .parse = parse, .streaming = .{ .begin = begin, .push = push, .end = end, .state = stateOf, .finish = finish, .release = release } };
};

/// Sends one answer, whose body never ends, to the one request it takes.
fn answerAndStayOpen(listener: *LoopbackListener, kept: *?std.Io.net.Stream) void {
    const stream = listener.accept() orelse return;
    kept.* = stream;
    var input: [4096]u8 = undefined;
    var reader = stream.reader(io, &input);
    while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) reader.interface.fillMore() catch return;
    var output: [256]u8 = undefined;
    var writer = stream.writer(io, &output);
    writer.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nvar a = 1; var b = 2; var c = 3; var d = 4; var e = 5;") catch return;
    writer.interface.flush() catch return;
}

test "evt657 wakes: an answer that waits for a place to be parsed in asks for one again after a while, as nobody tells of a free one, and a parse that runs is slept for" {
    try fetch.network.globalInit();
    defer fetch.network.globalCleanup();
    var listener = try LoopbackListener.open(.{});
    defer listener.close();
    var kept: ?std.Io.net.Stream = null;
    defer if (kept) |stream| stream.close(io);
    const server = try std.Thread.spawn(.{}, answerAndStayOpen, .{ &listener, &kept });
    defer {
        listener.stop();
        server.join();
    }
    var fetches = AgentFetches.init(testing.allocator);
    defer fetches.deinit();
    var parser: Parser = .{};
    fetches.script_parser = .{ .context = &parser, .steps = &Parser.steps };
    var buffer: [64]u8 = undefined;
    const request = try InternalRequest.init(testing.allocator, try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}/", .{listener.port()}));
    request.mode = .no_cors;
    try request.setOrigin("http://a.test");
    var client: Client = .{};
    defer client.deinit();
    _ = try AsyncFetch.startStreaming(testing.allocator, request, .{}, &fetches, client.client());
    const asked = fetches.live.items[0];
    const waiting: give_up.Deadline = .default();
    while (asked.job.orb_whole == null) {
        if (!waiting.on("the check to need the whole body")) return error.TestUnexpectedResult;
        if (!fetches.pump()) fetches.scheduler.waitForSockets(5);
    }
    while (fetches.pump()) {}
    try testing.expect(asked.awaiting_opaque_response);
    // Whoever has a place may be another agent, which knows nothing of this one.
    const bound = fetches.sleepBoundMs() orelse return error.TestExpectedALookNowAndThen;
    try testing.expect(bound > 1 and bound <= 100);
    parser.busy = false;
    try testing.expect(!fetches.pump());
    // It is being parsed: the engine tells of the end (tests/v8/evt657_script_stream_wake_test.zig).
    try testing.expectEqual(@as(?u64, null), fetches.sleepBoundMs());
    parser.state = .rejected;
    while (fetches.pump()) {}
    try testing.expect(client.done);
}
