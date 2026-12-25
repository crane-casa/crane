//! A loop that sleeps hears of everything that another thread brings it: the wakes of docs/event-loop-wake-ups.md that no other test
//! pins (GitHub #1285).
//!
//! A worker's loop with nothing to do sleeps with no limit. News that does not wake it is therefore never heard of: the worker's promise
//! stands open for good. Each kind of news here comes once the worker has had time to go to sleep. If it had none, on a machine that
//! starves it, the test says less and still passes.
const std = @import("std");
const testing = std.testing;
const io = std.testing.io;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const Browser = browser_mod.Browser;
const BrowserHost = browser_mod.BrowserHost;

/// Shared memory crosses to a worker only in an isolated page.
const isolated = "Cross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Embedder-Policy: require-corp\r\nCross-Origin-Resource-Policy: cross-origin\r\n";

const page_html =
    \\<!doctype html><link rel=icon href=data:,><script>
    \\const cell = new Int32Array(new SharedArrayBuffer(4));
    \\const worker = new Worker('/worker.js');
    \\globalThis.said = '';
    \\worker.onmessage = (e) => { said = e.data; };
    \\globalThis.ask = (open) => { said = ''; worker.postMessage({ cell, open }); };
    \\</script>
;

const worker_js =
    \\onmessage = (e) => {
    \\  const cell = e.data.cell;
    \\  const asked = eval(e.data.open);
    \\  postMessage('asked');
    \\  asked.then((text) => postMessage('heard ' + text), (error) => postMessage('threw ' + error));
    \\};
;

/// Answers each request on a connection of its own; those under /held stay open until `send`.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread,
    mutex: std.Io.Mutex = .init,
    held: ?std.Io.net.Stream = null,

    fn start(self: *Site) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}), .thread = undefined };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        _ = self.send("");
        self.listener.close();
    }

    fn run(self: *Site) void {
        while (self.listener.accept()) |stream| {
            if (!(self.serve(stream) catch false)) stream.close(io);
        }
    }

    /// Whether the connection stays open.
    fn serve(self: *Site, stream: std.Io.net.Stream) !bool {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const head = reader.interface.buffered();
        const path = head["GET ".len .. std.mem.indexOfScalarPos(u8, head, "GET ".len, ' ') orelse return false];
        var output: [1024]u8 = undefined;
        var writer = stream.writer(io, &output);
        const out = &writer.interface;
        if (std.mem.startsWith(u8, path, "/held")) {
            if (std.mem.eql(u8, path, "/held/body")) try out.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nfirst ");
            try out.flush();
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            self.held = stream;
            return true;
        }
        const kind: []const u8, const body: []const u8 = if (std.mem.eql(u8, path, "/worker.js")) .{ "text/javascript", worker_js } else if (std.mem.eql(u8, path, "/parsed")) .{ "text/plain", "data" } else .{ "text/html", page_html };
        try out.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\n{s}Connection: close\r\n\r\n{s}", .{ kind, body.len, isolated, body });
        try out.flush();
        return false;
    }

    /// Sends `rest` on the connection that is held, and ends it. False: none is.
    fn send(self: *Site, rest: []const u8) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        const stream = self.held orelse return false;
        self.held = null;
        var output: [256]u8 = undefined;
        var writer = stream.writer(io, &output);
        writer.interface.writeAll(rest) catch {};
        writer.interface.flush() catch {};
        stream.close(io);
        return true;
    }
};

fn said(browser: *Browser, start: []const u8) !bool {
    const text = try browser.current_context.?.evaluateScriptToString("said", testing.allocator);
    defer testing.allocator.free(text);
    if (std.mem.startsWith(u8, text, "threw")) {
        std.debug.print("the worker {s}\n", .{text});
        return error.TestUnexpectedResult;
    }
    return std.mem.startsWith(u8, text, start);
}

fn until(browser: *Browser, what: []const u8, start: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (!try said(browser, start)) {
        if (!waiting.on(what)) return error.TestUnexpectedResult;
        _ = try browser.runEventLoopBlocking(20);
    }
}

const Kind = struct {
    what: []const u8,
    /// The worker's promise.
    open: []const u8,
    news: union(enum) {
        /// What the server sends, and ends.
        answer: []const u8,
        /// What the page does.
        script: [:0]const u8,
        /// It comes by itself.
        none,
    },
};

const kinds = [_]Kind{
    .{ .what = "a task that the engine queues from the page's thread", .open = "Atomics.waitAsync(cell, 0, 0).value", .news = .{ .script = "Atomics.notify(cell, 0)" } },
    .{ .what = "the answer to a request", .open = "fetch('/held').then((r) => r.text())", .news = .{ .answer = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nlate" } },
    .{ .what = "the rest of a body", .open = "fetch('/held/body').then((r) => r.text())", .news = .{ .answer = "late" } },
    // Its thread ends it within some microseconds of the worker's last look, before it or after it: hence some more of them.
    .{ .what = "the end of a parse", .open = "(async () => { for (let i = 0; i < 50; i += 1) await fetch(`http://localhost:${location.port}/parsed`, { mode: 'no-cors' }); return 'late'; })()", .news = .none },
};

test "evt657 sleeping loop: a worker with nothing to do hears of what the engine, the network and a parse bring it" {
    var site: Site = undefined;
    try site.start();
    defer site.stop();
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    var buffer: [64]u8 = undefined;
    try browser.navigate(try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}/", .{site.listener.port()}), .window);
    for (kinds) |kind| {
        const script = try std.fmt.allocPrint(testing.allocator, "ask({f});", .{std.json.fmt(kind.open, .{})});
        defer testing.allocator.free(script);
        try browser.current_context.?.runScript(script);
        if (kind.news != .none) {
            try until(browser, "the worker to have asked", "asked");
            // Time for the worker to go to sleep.
            _ = try browser.runEventLoopBlocking(200);
            switch (kind.news) {
                .script => |news| try browser.current_context.?.runScript(news),
                .answer => |rest| {
                    const waiting: give_up.Deadline = .default();
                    while (!site.send(rest)) {
                        if (!waiting.on("the worker's request to reach the server")) return error.TestUnexpectedResult;
                        _ = try browser.runEventLoopBlocking(20);
                    }
                },
                .none => {},
            }
        }
        try until(browser, kind.what, "heard");
    }
    try browser.current_context.?.runScript("worker.terminate();");
}

test "evt657 sleeping loop: a host that ends its pages wakes a Browser that sleeps" {
    const host = try BrowserHost.start(testing.allocator, .{});
    defer host.stop();
    const Sink = struct {
        taken: ?*@import("runtime").TaskSink = null,

        fn take(context: ?*anyopaque, browser: *Browser) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.taken = browser.event_loop.?.taskSink().retain();
        }
    };
    var sink: Sink = .{};
    try host.call(&sink, Sink.take);
    const wakes = sink.taken orelse return error.TestExpectedASink;
    defer wakes.release();
    // The word that says so is this thread's own step: it has moved when the call returns.
    const before = wakes.probe.notifies.load(.acquire);
    host.endPages();
    try testing.expect(wakes.probe.notifies.load(.acquire) != before);
    host.waitEnded();
}
