//! A body read whole by text(), json() and their like before script asked for
//! its stream (lane str652, GitHub #652): no stream, controller or reader is
//! made for it, and script cannot tell.
//!
//! Fetch "consume body" reads through the body's stream, which it locks in the
//! call and never lets go. So a `body` script asks for afterwards is locked
//! and disturbed, `bodyUsed` is true from the call on, and an abort, a cut
//! connection or a removed frame ends the read as it ends the stream's reader.
//! Every answer here is the one the read through the stream gave.
//!
//! Deterministic: the server sends half of a body and holds the rest until
//! the page asks it to go on, and the page knows from a copy it reads chunk
//! by chunk that the first half is in.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const clock = @import("clock");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const probe = @import("refcount_probe.zig");

/// More than a pipe holds before its reader takes some of it
/// (fetch.internal.body_pipe.low_water_mark) in each half, and more than one
/// holds unread (high_water_mark) in both.
const half_len = 600_000;
const body_len = 2 * half_len;

const Server = struct {
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    active: std.atomic.Value(u32) = .init(0),
    released: std.atomic.Value(bool) = .init(false),
    /// Connections of held bodies the client closed before the body's end.
    closed: std.atomic.Value(u32) = .init(0),

    fn start() !*Server {
        const self = try testing.allocator.create(Server);
        errdefer testing.allocator.destroy(self);
        self.* = .{ .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    fn stop(self: *Server) void {
        self.released.store(true, .release);
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
        while (self.active.load(.acquire) != 0) clock.sleep(std.time.ns_per_ms);
        testing.allocator.destroy(self);
    }

    fn serve(self: *Server) void {
        while (self.listener.accept()) |stream| {
            _ = self.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, answerAndClose, .{ self, stream }) catch {
                stream.close(testing.io);
                _ = self.active.fetchSub(1, .acq_rel);
                continue;
            };
            thread.detach();
        }
    }

    fn answerAndClose(self: *Server, stream: std.Io.net.Stream) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(testing.io);
        self.answer(stream) catch {};
    }

    fn answer(self: *Server, stream: std.Io.net.Stream) !void {
        var input: [8192]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const request = reader.interface.buffered();
        var output: [0]u8 = .{};
        var writer = stream.writer(testing.io, &output);
        const out = &writer.interface;
        const held = std.mem.startsWith(u8, request, "GET /held");
        const cut = std.mem.startsWith(u8, request, "GET /cut");
        if (!held and !cut) {
            // /release: every held body goes on, now and from now on.
            if (std.mem.startsWith(u8, request, "GET /release")) self.released.store(true, .release);
            const doc = "<!doctype html><link rel=\"icon\" href=\"data:,\"><title>page</title>";
            try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ doc.len, doc });
            return out.flush();
        }
        try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {d}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n", .{body_len});
        try writeHalf(out, 0);
        while (!self.released.load(.acquire)) {
            // The client sends nothing more, so anything to read is its end
            // of the connection closing.
            var ready: [1]std.posix.pollfd = .{.{ .fd = stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
            if ((std.posix.poll(&ready, 2) catch 0) != 0) {
                _ = self.closed.fetchAdd(1, .acq_rel);
                return;
            }
        }
        // Cut: the connection ends short of its Content-Length.
        if (held) try writeHalf(out, half_len);
    }

    /// Byte `i` of the body is 'a' + i % 23: a chunk lost, doubled or out of
    /// place shows.
    fn writeHalf(out: *std.Io.Writer, from: usize) !void {
        var block: [23 * 1000]u8 = undefined;
        for (&block, 0..) |*b, i| b.* = 'a' + @as(u8, @intCast((from + i) % 23));
        var left: usize = half_len;
        while (left > 0) {
            const n = @min(left, block.len);
            try out.writeAll(block[0..n]);
            left -= n;
        }
        try out.flush();
    }
};

/// In the page and in its worker.
const library = std.fmt.comptimePrint(
    \\const half = {d}, whole = {d};
    \\const settled = (p) => p.then((v) => 'resolved ' + (v.length ?? v), (e) => 'rejected ' + (e?.name ?? e));
    \\/** The Response from the URL, once half of its body is in. */
    \\async function halfIn(url, init, read) {{
    \\  const response = await fetch(url, init), copy = response.clone().body.getReader();
    \\  const reading = read(response);
    \\  for (let n = 0; n < half;) n += (await copy.read()).value.length;
    \\  copy.cancel().catch(() => {{}});
    \\  return [response, reading];
    \\}}
    \\const inOrder = (text) => {{ for (let i = 0; i < text.length; i++) if (text.charCodeAt(i) !== 97 + i % 23) return 'wrong at ' + i; return 'in order'; }};
    \\const AsyncFunction = (async () => {{}}).constructor;
    \\const run = (source) => new AsyncFunction(source)().then(String, (e) => 'threw ' + e);
, .{ half_len, body_len });

const Where = enum { window, worker };

const Fixture = struct {
    server: *Server,
    browser: *browser_mod.Browser,
    base_buf: [64]u8 = undefined,
    base: []const u8 = "",

    fn start() !*Fixture {
        const self = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(self);
        self.* = .{ .server = try Server.start(), .browser = undefined };
        errdefer self.server.stop();
        self.base = try std.fmt.bufPrint(&self.base_buf, "http://127.0.0.1:{d}/", .{self.server.listener.port()});
        self.browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
        errdefer self.browser.deinit();
        try self.browser.navigateWithOptions(self.base, .window, .{ .skip_load = true });
        const page = self.browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><link rel=\"icon\" href=\"data:,\"><body><iframe></iframe>", .{ .base_url = self.base });
        try page.runScript("globalThis.answer = ''; const libraryText = String.raw`" ++ library ++ "`;\n" ++ library ++
            \\
            \\const worker = new Worker(URL.createObjectURL(new Blob([libraryText,
            \\  "\nonmessage = async (e) => postMessage(await run('const base = ' + JSON.stringify(e.data[0]) + ';' + e.data[1]));"], { type: 'text/javascript' })));
            \\worker.onmessage = (e) => { answer = e.data; };
            \\worker.onerror = () => { answer = 'worker error'; };
        );
        return self;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.destroy(self);
    }

    /// What `source`, an async function's body, returns in the page or in
    /// its worker. `base` is the server's URL there.
    fn expect(self: *Fixture, where: Where, comptime source: []const u8, want: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        const quoted = "String.raw`" ++ source ++ "`";
        try page.runScript(switch (where) {
            .window => "answer = ''; run('const base = ' + JSON.stringify(location.href) + ';' + " ++ quoted ++ ").then((a) => { answer = a; });",
            .worker => "answer = ''; worker.postMessage([location.href, " ++ quoted ++ "]);",
        });
        const waiting: give_up.Deadline = .default();
        while (true) {
            const answer = try page.evaluateScriptToString("answer", testing.allocator);
            defer testing.allocator.free(answer);
            if (answer.len != 0) return testing.expectEqualStrings(want, answer);
            try waiting.check("the script's answer");
            _ = try self.browser.runEventLoopBlocking(10);
        }
    }

    /// Turn the loop until the server has seen `n` connections closed on it.
    fn awaitClosed(self: *Fixture, n: u32) !void {
        const waiting: give_up.Deadline = .default();
        while (self.server.closed.load(.acquire) != n) {
            waiting.check("the server to see its connections closed") catch return testing.expectEqual(n, self.server.closed.load(.acquire));
            _ = try self.browser.runEventLoopBlocking(5);
        }
    }
};

fn eachPlace(comptime source: []const u8, want: []const u8) !void {
    for ([_]Where{ .window, .worker }) |where| {
        const fixture = try Fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("in the {t}\n", .{where});
        try fixture.expect(where, source, want);
    }
}

/// Platform objects made by the reads themselves.
fn counted() !void {
    const page = try probe.Page.open("");
    defer page.close();
    try page.run("globalThis.bodies = Array.from({ length: 50 }, (_, i) => i % 2 ? new Response('abc') : new Request('http://a.example/', { method: 'POST', body: 'abc' }));");
    const before = page.slab.stats().total_allocated;
    try page.run("globalThis.reads = Promise.all(bodies.map((b, i) => i % 5 ? b.text() : b.arrayBuffer())).then((all) => { globalThis.read = all.length; });");
    // Before: a stream, a controller and a reader for each.
    try testing.expectEqual(@as(usize, 0), page.slab.stats().total_allocated - before);
    for (0..60) |_| _ = try page.browser.runEventLoopBlocking(5);
    try page.expect("read", "50");
    try testing.expectEqual(@as(usize, 0), page.slab.stats().total_allocated - before);
}

test "a body in memory is read with no stream, controller or reader made" {
    try probe.onFreshThread(counted);
}

/// What script sees of a body during the read and after it.
fn answers() !void {
    const page = try probe.Page.open("");
    defer page.close();
    try page.run(
        \\globalThis.log = [];
        \\const attempt = (f) => { try { const v = f(); return v instanceof Promise ? v.then(() => 'fine', (e) => 'rejects ' + e.name) : 'fine'; } catch (e) { return 'throws ' + e.name; } };
        \\const ask = async (o) => [
        \\  o.bodyUsed, o.body.locked, o.body === o.body, o.body instanceof ReadableStream,
        \\  ...await Promise.all([
        \\    attempt(() => o.body.getReader()), attempt(() => o.body.tee()), attempt(() => o.body.cancel()),
        \\    attempt(() => o.body.pipeTo(new WritableStream())), attempt(() => o.text()), attempt(() => o.clone()),
        \\    attempt(() => new Response(o.body)), attempt(() => structuredClone(o.body, { transfer: [o.body] })),
        \\    attempt(() => o instanceof Request ? new Request(o) : 'fine'),
        \\  ]),
        \\].join(' ');
        \\const make = { response: () => new Response('abc'), request: () => new Request('http://a.example/', { method: 'POST', body: 'abc' }), empty: () => new Response('') };
        \\(async () => {
        \\  for (const name in make) {
        \\    const early = make[name](), late = make[name](), given = make[name]();
        \\    log.push(name + ' unread: ' + early.bodyUsed);
        \\    const reading = early.text(), during = ask(early);
        \\    log.push(name + ' during: ' + early.bodyUsed + ' ' + await during);
        \\    await late.text();
        \\    log.push(name + ' after: ' + await ask(late));
        \\    // The stream asked for first is the one read.
        \\    const body = given.body, text = given.text();
        \\    log.push(name + ' asked first: ' + (body === given.body) + ' ' + body.locked + ' ' + given.bodyUsed + ' ' + await text + ' ' + await reading);
        \\  }
        \\  globalThis.done = true;
        \\})();
    );
    for (0..200) |_| _ = try page.browser.runEventLoopBlocking(5);
    const refused = "true true true true throws TypeError throws TypeError rejects TypeError rejects TypeError rejects TypeError throws TypeError throws TypeError throws DataCloneError ";
    try page.expect("done + '\\n' + log.join('\\n')", "true" ++
        "\nresponse unread: false\nresponse during: true " ++ refused ++ "fine\nresponse after: " ++ refused ++ "fine\nresponse asked first: true true true abc abc" ++
        "\nrequest unread: false\nrequest during: true " ++ refused ++ "throws TypeError\nrequest after: " ++ refused ++ "throws TypeError\nrequest asked first: true true true abc abc" ++
        "\nempty unread: false\nempty during: true " ++ refused ++ "fine\nempty after: " ++ refused ++ "fine\nempty asked first: true true true  ");
}

test "script cannot tell that a body was read without its stream" {
    try probe.onFreshThread(answers);
}

test "a body still arriving is read to its end, whatever the pipe holds" {
    try eachPlace(
        \\const [response, reading] = await halfIn(base + 'held', {}, (r) => r.text());
        \\const used = response.bodyUsed;
        \\await fetch(base + 'release');
        \\const text = await reading;
        \\const [again, bytes] = await halfIn(base + 'held?2', {}, (r) => r.bytes());
        \\const all = await bytes;
        \\return [used, response.body.locked, text.length === whole, inOrder(text), all.length === whole, inOrder(new TextDecoder().decode(all))].join(' ');
    , "true true true in order true in order");
}

test "a body the network was held back for before its read began is read to its end" {
    // Longer than a pipe takes unread (body_pipe.high_water_mark): by the time
    // it is read the transfer has stopped, and only the read lets it go on.
    try eachPlace(
        \\await fetch(base + 'release');
        \\const response = await fetch(base + 'held');
        \\for (let i = 0; i < 20; i++) await new Promise((r) => setTimeout(r, 10));
        \\const text = await response.text();
        \\return [text.length === whole, inOrder(text)].join(' ');
    , "true in order");
}

test "an abort ends the read of a body still arriving with its reason, and stops the transfer" {
    for ([_]Where{ .window, .worker }) |where| {
        const fixture = try Fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("in the {t}\n", .{where});
        try fixture.expect(where,
            \\const abort = async (reason, ask) => {
            \\  const controller = new AbortController();
            \\  const [response, reading] = await halfIn(base + 'held', { signal: controller.signal }, (r) => r.text());
            \\  if (ask) response.body;
            \\  const end = settled(reading);
            \\  controller.abort(...reason);
            \\  return (await end) + ' ' + response.bodyUsed + ' ' + response.body.locked;
            \\};
            \\return [await abort([]), await abort([new RangeError('mine')]), await abort([], true)].join(', ');
        , "rejected AbortError true true, rejected RangeError true true, rejected AbortError true true");
        try fixture.awaitClosed(3);
    }
}

test "an abort after the whole body is in and a read has begun changes nothing" {
    try eachPlace(
        \\await fetch(base + 'release');
        \\const controller = new AbortController(), response = await fetch(base + 'held', { signal: controller.signal });
        \\// The copy's end is this one's: both hear the network at once.
        \\await response.clone().text();
        \\const end = settled(response.text());
        \\controller.abort();
        \\const late = await fetch(base + 'held').then((r) => r.text());
        \\return [(await end) === 'resolved ' + whole, late.length === whole].join(' ');
    , "true true");
}

test "a connection cut under a read refuses it with a TypeError" {
    try eachPlace(
        \\const [response, reading] = await halfIn(base + 'cut', {}, (r) => r.json());
        \\const end = settled(reading);
        \\await fetch(base + 'release');
        \\return (await end) + ' ' + response.bodyUsed;
    , "rejected TypeError true");
}

test "a read keeps the Response nobody else holds, and a collection does not end it" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expect(.window,
        \\const text = await (async () => {
        \\  const [, reading] = await halfIn(base + 'held', {}, (r) => r.text());
        \\  for (let i = 0; i < 4; i++) { TestUtils.gc(); await new Promise((r) => setTimeout(r, 0)); }
        \\  await fetch(base + 'release');
        \\  return reading;
        \\})();
        \\return text.length === whole;
    , "true");
}

test "a read waiting on a body still arriving is answered, with its reader kept by nothing but the fetch" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expect(.window,
        \\const heard = [];
        \\await (async () => {
        \\  const reader = (await fetch(base + 'held')).body.getReader();
        \\  for (let n = 0; n < half;) n += (await reader.read()).value.length;
        \\  reader.read().then((r) => heard.push(r.done ? 'the end' : 'a chunk'));
        \\})();
        \\for (let i = 0; i < 6; i++) { TestUtils.gc(); await new Promise((r) => setTimeout(r, 0)); }
        \\const before = heard.length;
        \\await fetch(base + 'release');
        \\while (heard.length === 0) await new Promise((r) => setTimeout(r, 5));
        \\return before + ' ' + heard.join();
    , "0 a chunk");
}

// The fetch of a body still arriving is cancelled with the frame's document, so its read fails; one whose bytes are in is
// answered (GitHub #156, docs/deviations.md: HTML drops the tasks that would tell either).
test "a removed frame's reads are answered, one of a body still arriving with a TypeError, and a closed page's are freed" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expect(.window,
        \\const frame = document.querySelector('iframe'), inner = frame.contentWindow, log = [];
        \\const response = await inner.fetch(base + 'held?frame');
        \\response.text().then(() => log.push('resolved'), (e) => log.push('rejected ' + e.name));
        \\const whole = await inner.fetch('data:text/plain,abc');
        \\whole.text().then((text) => log.push('resolved ' + text), () => log.push('rejected'));
        \\frame.remove();
        \\for (let i = 0; i < 6; i++) { TestUtils.gc(); await new Promise((r) => setTimeout(r, 0)); }
        \\// The page's own: still waiting when the page is closed, and one queued.
        \\globalThis.waiting = [(await fetch(base + 'held?page')).text(), new Response('abc').text()];
        \\return 'told: ' + log.sort().join(', ');
    , "told: rejected TypeError, resolved abc");
}
