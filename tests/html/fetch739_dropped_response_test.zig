//! A Response nobody keeps is collected while its body is still arriving
//! (GitHub #739). The transfer goes on without it: the server sees the
//! connection open until the body ends, Resource Timing reports the whole
//! body, and the HTTP cache stores it - as with a Response the page keeps.
//! Before, freeing the Response stopped the transfer, at a moment only the
//! collector chose. An abort, the end of the document or of the worker, and
//! the Browser's end still stop it.
//!
//! Chrome 159, Firefox 161 and Safari 27.3 keep the connection open; src/
//! fetch/internal/body_pipe.zig names what holds the transfer in each.
//!
//! Deterministic: the server sends half of the body and holds the rest until
//! the test lets it go, and it counts the connections the client closed on
//! it meanwhile. The page watches the Response with a WeakRef and allocates
//! until it is gone, so every check comes after the collection.
//!
//! Also what clone() makes of such a body (GitHub #751).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const html = @import("html");
const browser_mod = @import("browser");
const clock = @import("clock");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const Browser = browser_mod.Browser;
const BackForwardCache = browser_mod.back_forward_cache.BackForwardCache;

const half_len = 20_000;
const body_len = 2 * half_len;

const Server = struct {
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    active: std.atomic.Value(u32) = .init(0),
    released: std.atomic.Value(bool) = .init(false),
    /// Requests for /drip.
    drips: std.atomic.Value(u32) = .init(0),
    /// Those whose connection the client closed before the body's end.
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
        self.release();
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
        while (self.active.load(.acquire) != 0) clock.sleep(std.time.ns_per_ms);
        testing.allocator.destroy(self);
    }

    /// The second half of every body goes, now and from now on.
    fn release(self: *Server) void {
        self.released.store(true, .release);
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
        if (std.mem.startsWith(u8, request, "GET /empty")) {
            try out.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/css\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return out.flush();
        }
        if (!std.mem.startsWith(u8, request, "GET /drip")) {
            const doc = "<!doctype html><link rel=\"icon\" href=\"data:,\"><title>page</title>";
            try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ doc.len, doc });
            return out.flush();
        }
        _ = self.drips.fetchAdd(1, .acq_rel);
        // text/css: opaque response blocking lets it through on its type
        // alone; text it must read to the end first, which is held here.
        try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/css\r\nContent-Length: {d}\r\nCache-Control: max-age=600\r\nConnection: close\r\n\r\n", .{body_len});
        const half = @as([half_len]u8, @splat('a'));
        try out.writeAll(&half);
        try out.flush();
        while (!self.released.load(.acquire)) {
            // The client sends nothing more, so anything to read is its end
            // of the connection closing.
            var ready: [1]std.posix.pollfd = .{.{ .fd = stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
            if ((std.posix.poll(&ready, 2) catch 0) != 0) {
                _ = self.closed.fetchAdd(1, .acq_rel);
                return;
            }
        }
        try out.writeAll(&half);
        try out.flush();
    }
};

/// In the page and in its worker: `drop(url, init)` fetches and keeps only a
/// WeakRef, and answers once the Response is collected.
const library =
    \\async function collected(ref) {
    \\  // Only a full collection clears a WeakRef, and only old objects bring
    \\  // one: garbage lives eight rounds.
    \\  const garbage = [];
    \\  for (let i = 0; i < 1000 && ref.deref(); i++) {
    \\    garbage[i % 8] = Array.from({ length: 50000 }, (_, j) => ({ j, s: 'x' + j }));
    \\    await new Promise(r => setTimeout(r, 0));
    \\  }
    \\  return ref.deref() ? 'not collected' : 'collected';
    \\}
    \\async function drop(url, init) {
    \\  let ref;
    \\  await fetch(url, init).then(r => { ref = new WeakRef(r); });
    \\  return collected(ref);
    \\}
    \\async function entry(url) {
    \\  for (let i = 0; i < 500; i++) {
    \\    const [e] = performance.getEntriesByName(url);
    \\    if (e) return e.encodedBodySize + ',' + e.decodedBodySize;
    \\    await new Promise(r => setTimeout(r, 10));
    \\  }
    \\  return 'no entry';
    \\}
    \\const AsyncFunction = (async () => {}).constructor;
    \\const run = source => new AsyncFunction(source)().then(String, e => 'threw ' + e);
;

const Where = enum { window, worker };

const Fixture = struct {
    server: *Server,
    browser: *Browser,
    base_buf: [64]u8 = undefined,
    base: []const u8 = "",
    drip: [80]u8 = undefined,

    fn start() !*Fixture {
        const self = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(self);
        self.* = .{ .server = try Server.start(), .browser = undefined };
        errdefer self.server.stop();
        self.base = try std.fmt.bufPrint(&self.base_buf, "http://127.0.0.1:{d}/", .{self.server.listener.port()});
        self.browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer self.browser.deinit();
        try self.browser.navigateWithOptions(self.base, .window, .{ .skip_load = true });
        const page = self.browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><link rel=\"icon\" href=\"data:,\"><body>", .{ .base_url = self.base });
        try page.runScript(library ++
            \\
            \\globalThis.answer = '';
            \\const libraryText = [collected, drop, entry].map(String).join('\n') +
            \\  '\nconst AsyncFunction = (async () => {}).constructor; const run = ' + run + ';' +
            \\  "onmessage = async e => postMessage(await run('const base = ' + JSON.stringify(e.data[0]) + ';' + e.data[1]));";
            \\const worker = new Worker(URL.createObjectURL(new Blob([libraryText], { type: 'text/javascript' })));
            \\worker.onmessage = e => { answer = e.data; };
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
    fn run(self: *Fixture, where: Where, comptime source: []const u8) ![]u8 {
        const page = self.browser.current_context orelse return error.NoPage;
        const quoted = "String.raw`" ++ source ++ "`";
        const script = try std.fmt.allocPrint(testing.allocator, "answer = ''; {s}", .{switch (where) {
            .window => "run('const base = ' + JSON.stringify(location.href) + ';' + " ++ quoted ++ ").then(a => { answer = a; });",
            .worker => "worker.postMessage([location.href, " ++ quoted ++ "]);",
        }});
        defer testing.allocator.free(script);
        try page.runScript(script);
        const waiting: give_up.Deadline = .default();
        while (waiting.on("answer")) {
            const answer = try page.evaluateScriptToString("answer", testing.allocator);
            if (answer.len != 0) return answer;
            testing.allocator.free(answer);
            _ = try self.browser.runEventLoopBlocking(10);
        }
        return error.NoAnswer;
    }

    fn expect(self: *Fixture, where: Where, comptime source: []const u8, want: []const u8) !void {
        const got = try self.run(where, source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want, got);
    }

    /// Turn the loop until the server has seen `n` connections closed on it.
    fn awaitClosed(self: *Fixture, n: u32) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on("self.server.closed.load(.acquire) == n")) {
            if (self.server.closed.load(.acquire) == n) return;
            _ = try self.browser.runEventLoopBlocking(5);
        }
        try testing.expectEqual(n, self.server.closed.load(.acquire));
    }

    /// No connection was closed on the server, some turns later.
    fn expectStillOpen(self: *Fixture) !void {
        for (0..20) |_| _ = try self.browser.runEventLoopBlocking(5);
        try testing.expectEqual(@as(u32, 0), self.server.closed.load(.acquire));
    }
};

fn eachPlace(comptime check: fn (*Fixture, Where) anyerror!void) !void {
    for ([_]Where{ .window, .worker }) |where| {
        const fixture = try Fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("in the {t}\n", .{where});
        try check(fixture, where);
    }
}

test "fetch739: the connection of a collected Response stays open until its body ends, with and without a signal" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            try fixture.expect(where, "return drop(base + 'drip?plain');", "collected");
            try fixture.expectStillOpen();
            try fixture.expect(where, "self.controller = new AbortController(); return drop(base + 'drip?signal', { signal: controller.signal });", "collected");
            try fixture.expectStillOpen();
            try fixture.expect(where, "return drop((base + 'drip?opaque').replace('127.0.0.1', 'localhost'), { mode: 'no-cors' });", "collected");
            try fixture.expectStillOpen();
            try testing.expectEqual(@as(u32, 3), fixture.server.drips.load(.acquire));
        }
    }.check);
}

test "fetch739: a collected Response's Resource Timing entry has the whole body" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            try fixture.expect(where, "return drop(base + 'drip');", "collected");
            fixture.server.release();
            try fixture.expect(where, "return entry(base + 'drip');", std.fmt.comptimePrint("{d},{d}", .{ body_len, body_len }));
        }
    }.check);
}

test "fetch739: a collected Response's body is stored in the HTTP cache" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            try fixture.expect(where, "return drop(base + 'drip');", "collected");
            fixture.server.release();
            const answer = try fixture.run(where, "await entry(base + 'drip'); return (await (await fetch(base + 'drip')).text()).length;");
            defer testing.allocator.free(answer);
            try testing.expectEqualStrings(std.fmt.comptimePrint("{d}", .{body_len}), answer);
            // Answered from the first response.
            try testing.expectEqual(@as(u32, 1), fixture.server.drips.load(.acquire));
        }
    }.check);
}

test "fetch739: abort() after the Response was collected ends the transfer" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            try fixture.expect(where, "self.controller = new AbortController(); return drop(base + 'drip', { signal: controller.signal });", "collected");
            try fixture.expectStillOpen();
            try fixture.expect(where, "controller.abort(); return 'aborted';", "aborted");
            try fixture.awaitClosed(1);
        }
    }.check);
}

test "fetch739: a clone that cancels its body ends the transfer once the other Response is collected" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            try fixture.expect(where,
                \\let ref;
                \\await fetch(base + 'drip').then(r => { ref = new WeakRef(r); self.copy = r.clone(); });
                \\return collected(ref);
            , "collected");
            try fixture.expectStillOpen();
            try fixture.expect(where, "await copy.body.cancel(); return 'cancelled';", "cancelled");
            try fixture.awaitClosed(1);
        }
    }.check);
}

/// Which of the two copies script cancels.
const Copy = enum { clone, original };

/// Clone a Response, cancel one copy, then keep the other or drop it: the
/// cancel's promise a moment later, what became of the other copy, and the
/// promise after that. `read`: script asked for `body` before clone().
fn cancelCopy(fixture: *Fixture, where: Where, comptime cancelled: Copy, comptime read: bool, comptime keep: bool, want: []const u8) !void {
    try fixture.expect(where, std.fmt.comptimePrint("const which = '{t}', read = {}, keep = {};", .{ cancelled, read, keep }) ++
        \\let ref, promise = 'pending';
        \\// Kept to the test's end: a later case must not drop this one's.
        \\self.keep = self.keep || [];
        \\const cancelled = await fetch(base + 'drip?' + [which, read, keep]).then(r => {
        \\  if (read) r.body;
        \\  const c = r.clone();
        \\  const other = which === 'clone' ? r : c;
        \\  const mine = which === 'clone' ? c : r;
        \\  ref = new WeakRef(other);
        \\  self.keep.push(mine, keep ? other : null);
        \\  return mine;
        \\});
        \\cancelled.body.cancel().then(() => { promise = 'settled'; }, () => { promise = 'rejected'; });
        \\await new Promise(r => setTimeout(r, 20));
        \\const before = promise;
        \\const other = keep ? 'kept' : await collected(ref);
        \\await new Promise(r => setTimeout(r, 20));
        \\return [before, other, promise].join();
    , want);
}

// GitHub #751, [ruling bst598-34]: a cancelled copy settles at once, whether
// or not script read `body` before clone(). (These rows said "pending" for a
// body read before, which was teed as a stream.)
test "fetch739: a cancelled copy's promise settles at once, whether the other copy is kept or collected and whether body was read before clone()" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            inline for (.{ Copy.clone, Copy.original }) |cancelled| inline for (.{ true, false }) |read| {
                try cancelCopy(fixture, where, cancelled, read, true, "settled,kept,settled");
            };
            // The other copy lives: no transfer ends.
            try fixture.expectStillOpen();
            comptime var ended: u32 = 0;
            inline for (.{ Copy.clone, Copy.original }) |cancelled| inline for (.{ true, false }) |read| {
                try cancelCopy(fixture, where, cancelled, read, false, "settled,collected,settled");
                // Nobody can read the rest and somebody cancelled it: it ends
                // (body_pipe.zig, `let_go`).
                ended += 1;
                try fixture.awaitClosed(ended);
            };
        }
    }.check);
}

test "clone751: a page that awaits one copy's cancel reads the other to its end" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            // Half of the body is here before each clone, half comes after.
            inline for (.{ "const s = r.body, c = r.clone(); self.one = c; self.other = r;", "const s = r.body, c = r.clone(); self.one = r; self.other = c;" }, 1..) |copies, n| {
                try fixture.expect(where, std.fmt.comptimePrint("const r = await fetch(base + 'drip?{d}'); await new Promise(r => setTimeout(r, 20));", .{n}) ++ copies ++ ";" ++
                    \\return await Promise.race([one.body.cancel().then(() => 'settled'), new Promise(r => setTimeout(r, 2000, 'hangs'))]);
                , "settled");
                try fixture.expectStillOpen();
                fixture.server.release();
                try fixture.expect(where, "return (await other.text()).length;", std.fmt.comptimePrint("{d}", .{body_len}));
                fixture.server.released.store(false, .release);
                try testing.expectEqual(@as(u32, n), fixture.server.drips.load(.acquire));
            }
        }
    }.check);
}

test "clone751: a copy of an empty body, ended before the clone, settles its cancel too" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            try fixture.expect(where,
                \\const r = await fetch(base + 'empty');
                \\await r.clone().text();
                \\await new Promise(r => setTimeout(r, 20));
                \\r.body;
                \\await new Promise(r => setTimeout(r, 20));
                \\const c = r.clone();
                \\const settled = await Promise.race([c.body.cancel().then(() => 'settled'), new Promise(r => setTimeout(r, 2000, 'hangs'))]);
                \\return settled + ',' + (await r.text()).length;
            , "settled,0");
        }
    }.check);
}

test "clone751: after clone() the stream script held is locked, body is a new one, and both copies read the whole body" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            try fixture.expect(where,
                \\const r = await fetch(base + 'drip');
                \\await new Promise(r => setTimeout(r, 20));
                \\const held = r.body, c = r.clone();
                \\self.r = r; self.c = c;
                \\let reader = 'given', cancel = 'settled';
                \\try { held.getReader(); } catch (e) { reader = e.name; }
                \\await held.cancel().catch(e => { cancel = e.name; });
                \\return [held.locked, reader, cancel, r.body !== held, r.body === r.body, c.body !== r.body, r.body.locked, c.body.locked, r.bodyUsed, c.bodyUsed].join();
            , "true,TypeError,TypeError,true,true,true,false,false,false,false");
            fixture.server.release();
            try fixture.expect(where, "return (await Promise.all([r.text(), c.text()])).map(t => t.length).join();", std.fmt.comptimePrint("{d},{d}", .{ body_len, body_len }));
            try testing.expectEqual(@as(u32, 0), fixture.server.closed.load(.acquire));
        }
    }.check);
}

test "clone751: cancelling both copies ends the transfer, cancelling one does not" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            try fixture.expect(where, "const r = await fetch(base + 'drip'); r.body; self.r = r; self.c = r.clone(); c.body.cancel(); return 'one';", "one");
            try fixture.expectStillOpen();
            try fixture.expect(where, "r.body.cancel(); return 'both';", "both");
            try fixture.awaitClosed(1);
        }
    }.check);
}

// [ruling bst598-35]: every body whose stream is made here, not script's.
test "clone751: a cancelled copy of a string, Blob, FormData, URLSearchParams or buffer body settles at once, in a Response and a Request, and the other copy has the whole body" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            try fixture.expect(where,
                \\const form = () => { const f = new FormData(); f.append('a', 'text'); return f; };
                \\const bodies = { string: () => 'text', empty: () => '', blob: () => new Blob(['text']), form, params: () => new URLSearchParams('a=text'), buffer: () => new TextEncoder().encode('text') };
                \\const wrong = [];
                \\for (const [kind, body] of Object.entries(bodies))
                \\  for (const type of ['Response', 'Request'])
                \\    for (const read of [true, false])
                \\      for (const which of ['clone', 'original']) {
                \\        const make = () => type === 'Response' ? new Response(body()) : new Request(base, { method: 'POST', body: body() });
                \\        // A form's boundary differs between two bodies: its length does not.
                \\        const length = (await make().text()).length;
                \\        const r = make(), held = read ? r.body : null, c = r.clone();
                \\        const [one, other] = which === 'clone' ? [c, r] : [r, c];
                \\        let promise = 'pending';
                \\        one.body.cancel().then(() => { promise = 'settled'; }, e => { promise = String(e); });
                \\        await new Promise(r => setTimeout(r, 5));
                \\        const got = [promise, (await other.text()).length === length, !held || (held.locked && held !== r.body)].join();
                \\        if (got !== 'settled,true,true') wrong.push([kind, type, read ? 'read' : 'unread', which, got].join(' '));
                \\      }
                \\return wrong.join('; ') || 'all settled';
            , "all settled");
        }
    }.check);
}

test "clone751: a body made from the page's own stream keeps the Streams tee: a cancelled copy waits for the other" {
    try eachPlace(struct {
        fn check(fixture: *Fixture, where: Where) !void {
            try fixture.expect(where,
                \\const reasons = [];
                \\const r = new Response(new ReadableStream({ cancel(reason) { reasons.push(String(reason)); } }));
                \\const c = r.clone();
                \\let promise = 'pending';
                \\c.body.cancel('b').then(() => { promise = 'settled'; });
                \\await new Promise(r => setTimeout(r, 20));
                \\const before = promise;
                \\await r.body.cancel('a');
                \\await new Promise(r => setTimeout(r, 0));
                \\return [before, promise, reasons.join('|')].join(';');
            , "pending;settled;a,b");
        }
    }.check);
}

test "fetch739: the end of a document, and of a worker, ends the transfer of its collected Response" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expect(.window,
        \\const frame = self.frame = document.createElement('iframe');
        \\frame.src = base + 'framed.html';
        \\await new Promise(r => { frame.onload = r; document.body.append(frame); });
        \\let ref;
        \\await frame.contentWindow.fetch(base + 'drip?frame').then(r => { ref = new WeakRef(r); });
        \\return collected(ref);
    , "collected");
    try fixture.expectStillOpen();
    try fixture.expect(.window, "frame.remove(); return 'removed';", "removed");
    try fixture.awaitClosed(1);

    try fixture.expect(.worker, "return drop(base + 'drip?worker');", "collected");
    for (0..20) |_| _ = try fixture.browser.runEventLoopBlocking(5);
    try testing.expectEqual(@as(u32, 1), fixture.server.closed.load(.acquire));
    try fixture.expect(.window, "worker.terminate(); return 'terminated';", "terminated");
    try fixture.awaitClosed(2);
}

test "fetch739: a Browser that ends with the transfers of collected Responses under way ends them, and leaves nothing" {
    const server = blk: {
        const fixture = try Fixture.start();
        defer testing.allocator.destroy(fixture);
        const server = fixture.server;
        errdefer server.stop();
        {
            defer fixture.browser.deinit();
            try fixture.expect(.window, "self.controller = new AbortController(); return drop(base + 'drip?window', { signal: controller.signal });", "collected");
            try fixture.expect(.worker, "return drop(base + 'drip?worker');", "collected");
            try fixture.expectStillOpen();
        }
        break :blk server;
    };
    defer server.stop();
    const waiting: give_up.Deadline = .default();
    while (waiting.on("server.closed.load(.acquire) == 2")) {
        if (server.closed.load(.acquire) == 2) return;
        clock.sleep(std.time.ns_per_ms);
    }
    try testing.expectEqual(@as(u32, 2), server.closed.load(.acquire));
}

// ---------------------------------------------------------------------------
// The back/forward cache
// ---------------------------------------------------------------------------

fn logReporter(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn evaluateIn(realm: runtime.Context, source: []const u8) ![]u8 {
    return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = logReporter });
}

fn activeRealm(bc: *html.BrowsingContext) ?runtime.Context {
    const window: *runtime.Instance = @ptrCast(@alignCast(bc.getActiveWindow() orelse return null));
    return window.ctx;
}

/// The one top-level browsing context besides the host page's.
fn popup(browser: *Browser) ?*html.BrowsingContext {
    const realm = browser.getRealm() orelse return null;
    const navigables = dom.browser_state.navigablesOf(realm) orelse return null;
    const record = realm.getRealm() orelse return null;
    const host: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return null));
    const host_bc = dom.browser_state.browsingContextOf(host);
    for (navigables.contexts()) |bc| {
        if (bc.parent != null or bc.orphaned or bc.is_closed) continue;
        if (host_bc != null and bc == host_bc.?) continue;
        return bc;
    }
    return null;
}

/// Turn the loop until `source` is true in the popup's active document.
fn awaitInPopup(browser: *Browser, source: []const u8) !runtime.Context {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        if (popup(browser)) |bc| if (activeRealm(bc)) |realm| {
            const answer = try evaluateIn(realm, source);
            defer testing.allocator.free(answer);
            if (std.mem.eql(u8, answer, "true")) return realm;
        };
        _ = try browser.runEventLoopBlocking(5);
    }
    return error.TimedOut;
}

/// What a page that leaves with a body still arriving, and comes back, does:
/// whether the cache kept it, the connections closed by then, and what the
/// page saw.
fn leaveAndReturn(comptime keep: bool) ![]u8 {
    const fixture = try Fixture.start();
    defer fixture.stop();
    const browser = fixture.browser;
    const opened = try browser.evaluateScript("window.open(location.href + 'a.html', '_blank', 'noopener')");
    opened.release();
    const first = try awaitInPopup(browser, "document.readyState === 'complete' && location.pathname === '/a.html'");
    const started = try evaluateIn(first, library ++ "\nvar state = ''; var log = [];" ++
        "for (const t of ['pageshow', 'pagehide', 'error', 'unhandledrejection']) addEventListener(t, e => log.push(t + ':' + e.persisted));" ++
        (if (keep) "fetch('/drip').then(r => { self.kept = r; state = 'ready'; });" else "drop('/drip').then(a => { state = a === 'collected' ? 'ready' : a; });") ++ "''");
    testing.allocator.free(started);
    _ = try awaitInPopup(browser, "state === 'ready'");
    try fixture.expectStillOpen();
    testing.allocator.free(try evaluateIn(first, "location.href = '/b.html'; ''"));
    _ = try awaitInPopup(browser, "document.readyState === 'complete' && location.pathname === '/b.html'");
    for (0..20) |_| _ = try browser.runEventLoopBlocking(5);
    const cache = browser.scope.existing(BackForwardCache);
    const cached = if (cache) |c| c.count() else 0;
    const closed = fixture.server.closed.load(.acquire);
    testing.allocator.free(try evaluateIn(activeRealm(popup(browser).?).?, "history.back(); ''"));
    const back = try awaitInPopup(browser, "document.readyState === 'complete' && location.pathname === '/a.html'");
    for (0..20) |_| _ = try browser.runEventLoopBlocking(5);
    const log = try evaluateIn(back, "typeof log === 'undefined' ? 'a new page' : log.join()");
    defer testing.allocator.free(log);
    return std.fmt.allocPrint(testing.allocator, "cached {d}, closed {d}, same page {}, {s}", .{ cached, closed, back == first, log });
}

test "fetch739: a page left with a collected Response's body still arriving fares as one that kept the Response" {
    const kept = try leaveAndReturn(true);
    defer testing.allocator.free(kept);
    const dropped = try leaveAndReturn(false);
    defer testing.allocator.free(dropped);
    try testing.expectEqualStrings("cached 1, closed 1, same page true, pagehide:true,pageshow:true", kept);
    try testing.expectEqualStrings(kept, dropped);
}
