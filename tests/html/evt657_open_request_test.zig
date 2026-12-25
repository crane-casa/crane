//! A request that is open costs a page no turn of its event loop until something of it comes (GitHub #1285, #1356).
//!
//! The loop turned once a millisecond for as long as any request of its page was open, to look whether something had come: 800 turns
//! a second for a page that holds one, as every chat and ticker does. The network thread's news has had a word of its own for long;
//! what a service worker answers and writes has one now (tests/fetch/evt657_fetch_wakes_test.zig), so nothing is left to look for.
//!
//! Each kind of open request here is one that nothing comes of until the test says so. Counted are the turns of the loop meanwhile: a
//! turn is made for something, so a loop that waits makes a handful, on any machine; one that looks makes hundreds. And counted is what
//! wakes the loop then: it also turns for late steps of its own (the heap's), which would find by chance what nothing told it.
const std = @import("std");
const testing = std.testing;
const io = std.testing.io;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const Browser = browser_mod.Browser;

const worker_js =
    \\const open = []; let answer; const late = new Promise((done) => { answer = done; });
    \\const tell = async () => { for (const page of await clients.matchAll()) page.postMessage('asked'); };
    \\const letters = new TextEncoder();
    \\self.addEventListener('install', () => self.skipWaiting());
    \\self.addEventListener('activate', (e) => e.waitUntil(clients.claim()));
    \\self.addEventListener('message', () => { answer('late'); for (const body of open) { body.enqueue(letters.encode('late')); body.close(); } open.length = 0; });
    \\self.addEventListener('fetch', (e) => {
    \\  const path = new URL(e.request.url).pathname;
    \\  if (path === '/asked') { e.respondWith(late.then((text) => new Response(text))); e.waitUntil(tell()); }
    \\  if (path === '/written') { e.respondWith(new Response(new ReadableStream({ start(body) { body.enqueue(letters.encode('first ')); open.push(body); } }))); e.waitUntil(tell()); }
    \\});
;

const page_html = "<!doctype html><link rel=icon href=data:,><script>globalThis.heard = ''; navigator.serviceWorker.onmessage = () => { asked = true; };</script>";

/// Answers each request on a connection of its own; those under /held stay open, with what `first` says, until `release`.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread,
    mutex: std.Io.Mutex = .init,
    held: [4]std.Io.net.Stream = undefined,
    held_count: std.atomic.Value(u32) = .init(0),

    fn start(self: *Site) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}), .thread = undefined };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.release();
        self.listener.close();
    }

    fn run(self: *Site) void {
        while (self.listener.accept()) |stream| {
            const kept = self.serve(stream) catch false;
            if (!kept) stream.close(io);
        }
    }

    /// Whether the connection stays open.
    fn serve(self: *Site, stream: std.Io.net.Stream) !bool {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        var output: [1024]u8 = undefined;
        var writer = stream.writer(io, &output);
        const out = &writer.interface;
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const head = reader.interface.buffered();
        const path = head["GET ".len .. std.mem.indexOfScalarPos(u8, head, "GET ".len, ' ') orelse return false];
        if (std.mem.startsWith(u8, path, "/held")) {
            if (std.mem.eql(u8, path, "/held/body")) try out.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nfirst ");
            if (std.mem.eql(u8, path, "/held/events")) try out.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n: open\n\n");
            try out.flush();
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            const at = self.held_count.load(.monotonic);
            self.held[at] = stream;
            self.held_count.store(at + 1, .release);
            return true;
        }
        const script = std.mem.eql(u8, path, "/sw.js");
        const body = if (script) worker_js else page_html;
        try out.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ if (script) "text/javascript" else "text/html", body.len, body });
        try out.flush();
        return false;
    }

    /// Sends `rest` on every connection that is held, and ends it.
    fn send(self: *Site, rest: []const u8) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.held[0..self.held_count.load(.monotonic)]) |stream| {
            var output: [256]u8 = undefined;
            var writer = stream.writer(io, &output);
            writer.interface.writeAll(rest) catch {};
            writer.interface.flush() catch {};
            stream.close(io);
        }
        self.held_count.store(0, .release);
    }

    fn release(self: *Site) void {
        self.send("");
    }
};

const Kind = struct {
    what: []const u8,
    /// A promise of what the page hears once it is over.
    open: []const u8,
    heard: []const u8,
    /// What the server sends then; null: a service worker answers, once the page tells it to.
    rest: ?[]const u8 = null,
};

const kinds = [_]Kind{
    .{ .what = "a request with no answer yet", .open = "fetch('/held').then((r) => r.text())", .heard = "late", .rest = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nlate" },
    .{ .what = "a body that is still coming", .open = "fetch('/held/body').then((r) => r.text())", .heard = "first late", .rest = "late" },
    .{ .what = "an EventSource", .open = "new Promise((done) => { const events = new EventSource('/held/events'); events.onmessage = (e) => { events.close(); done(e.data); }; })", .heard = "late", .rest = "data: late\n\n" },
    .{ .what = "a request that a service worker has not answered", .open = "fetch('/asked').then((r) => r.text())", .heard = "late" },
    .{ .what = "a body that a service worker still writes", .open = "fetch('/written').then((r) => r.text())", .heard = "first late" },
};

/// The turns that a loop with nothing to do may make in the span: its own late steps (the heap's, the engine's) and no more.
const span_ms = 400;
const most_turns = 20;

fn until(browser: *Browser, what: []const u8, condition: [:0]const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (true) {
        const page = browser.current_context orelse return error.NoPage;
        const said = try page.evaluateScriptToString(condition, testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, "true")) return;
        if (!waiting.on(what)) return error.TestUnexpectedResult;
        _ = try browser.runEventLoopBlocking(20);
    }
}

/// Turns the loop, which may sleep as long as it likes, until the page has heard.
fn hear(browser: *Browser, what: []const u8) !void {
    const loop = browser.event_loop orelse return error.NoEventLoop;
    const waiting: give_up.Deadline = .default();
    while (true) {
        const said = try browser.current_context.?.evaluateScriptToString("String(heard !== '')", testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, "true")) return;
        if (!waiting.on(what)) return error.TestUnexpectedResult;
        _ = loop.runOnceBlocking(give_up.default_ms);
    }
}

test "evt657 open request: the loop of a page with one open makes no turn until something of it comes, from the network or from a service worker" {
    var site: Site = undefined;
    try site.start();
    defer site.stop();
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    var buffer: [64]u8 = undefined;
    try browser.navigate(try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}/", .{site.listener.port()}), .window);
    var failed = false;
    var controlled = false;
    for (kinds) |kind| {
        if (kind.rest == null and !controlled) {
            try browser.current_context.?.runScript("navigator.serviceWorker.register('/sw.js');");
            try until(browser, "the service worker to have the page", "String(!!navigator.serviceWorker.controller)");
            controlled = true;
        }
        const script = try std.fmt.allocPrint(testing.allocator, "globalThis.heard = ''; globalThis.asked = false; {s}.then((text) => {{ heard = text; }}, (e) => {{ heard = 'threw ' + e; }});", .{kind.open});
        defer testing.allocator.free(script);
        try browser.current_context.?.runScript(script);
        if (kind.rest == null) try until(browser, kind.what, "String(asked)") else {
            const waiting: give_up.Deadline = .default();
            while (site.held_count.load(.acquire) == 0) {
                if (!waiting.on(kind.what)) return error.TestUnexpectedResult;
                _ = try browser.runEventLoopBlocking(20);
            }
        }
        // What the page does once after its work, and the start of the answer.
        _ = try browser.runEventLoopBlocking(500);
        const turns = try loop_settle.turnsWithin(browser, span_ms);
        if (turns > most_turns) {
            std.debug.print("{s}: {d} turns in {d} ms\n", .{ kind.what, turns, span_ms });
            failed = true;
        }
        const wakes = &browser.event_loop.?.sink.probe.notifies;
        const woken_before = wakes.load(.acquire);
        if (kind.rest) |rest| site.send(rest) else try browser.current_context.?.runScript("navigator.serviceWorker.controller.postMessage('go');");
        try hear(browser, kind.what);
        if (wakes.load(.acquire) == woken_before) {
            std.debug.print("{s}: nothing woke the loop when it was over\n", .{kind.what});
            failed = true;
        }
        const heard = try browser.current_context.?.evaluateScriptToString("heard", testing.allocator);
        defer testing.allocator.free(heard);
        try testing.expectEqualStrings(kind.heard, heard);
    }
    try testing.expect(!failed);
}
