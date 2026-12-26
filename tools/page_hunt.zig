//! page_hunt: pages that do again, in a handler, what the handler has just heard of, and a client that takes them away meanwhile.
//!
//!     zig build crane page-hunt
//!     ./zig-out/bin/page_hunt --crane=<binary> --out=<dir> [--runs=<n>] [--jobs=<n>] [--seed=<n>] [--first=<n>]
//!                             [--pages=<a,b>] [--without=<a,b>] [--ways=<a,b>] [--limit=<seconds>] [--flag=<crane's own>]...
//!
//! A test does one thing after another. A page does the next thing from an event of the first one, and its tab, its frame or its
//! worker goes in the middle of either; what a step still holds then is freed under it. These pages do nothing else: every act of
//! theirs has a handler that acts again, drawn at random (tools/page_hunt/pages, each with what it is about at its top). A run is one
//! crane, some of the pages, and one of the `Way`s in which a client leaves them.
//!
//! What a run asks is only that the crane goes on: it answers, it ends when it is told to, with 0, and nothing that it wrote says a
//! panic, a race or a leak. So the crane to give it is one that looks: a Debug build (memory is filled when it is freed, handles and
//! allocations are counted, and the engine's own rules are checked), or one with `-Dsanitize-thread`. A release build finds less.
//!
//! Where a find that is known already ends most runs, the pages that bring it are left out (`--without=popups,embeds`), so that it does not
//! hide the next one.
//!
//! A run's draws come from the seed and the run's number alone: `--seed=<s> --first=<n> --runs=1` has the same pages, the same acts
//! and the same client again. Threads still take their turns as they like, so one that ended the crane may have to be asked twice.
//!
//! `<out>/report.txt` has each cause with the first functions of its stack, how many runs it ended and how to have one of them again;
//! `<out>/<n>.log` is what the crane of a bad run wrote, and the pages that were asked for. It exits with 1 when a run was bad. It
//! measures no time.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const json = std.json;
const crane_cdp = @import("crane_cdp");
const cdp_ws = @import("cdp_ws");

// ============================================================================
// The pages, and what they ask for
// ============================================================================

const html = "text/html; charset=utf-8";
const script = "text/javascript";

const File = struct {
    path: []const u8,
    kind: []const u8,
    bytes: []const u8,
    /// A page that a run opens; the others are parts of these.
    opened: bool = false,
};

const files = [_]File{
    .{ .path = "/custom.html", .kind = html, .bytes = @embedFile("page_hunt/pages/custom.html"), .opened = true },
    .{ .path = "/embeds.html", .kind = html, .bytes = @embedFile("page_hunt/pages/embeds.html"), .opened = true },
    .{ .path = "/frames.html", .kind = html, .bytes = @embedFile("page_hunt/pages/frames.html"), .opened = true },
    .{ .path = "/nav.html", .kind = html, .bytes = @embedFile("page_hunt/pages/nav.html"), .opened = true },
    .{ .path = "/popups.html", .kind = html, .bytes = @embedFile("page_hunt/pages/popups.html"), .opened = true },
    .{ .path = "/stores.html", .kind = html, .bytes = @embedFile("page_hunt/pages/stores.html"), .opened = true },
    .{ .path = "/streams.html", .kind = html, .bytes = @embedFile("page_hunt/pages/streams.html"), .opened = true },
    .{ .path = "/things.html", .kind = html, .bytes = @embedFile("page_hunt/pages/things.html"), .opened = true },
    .{ .path = "/workers.html", .kind = html, .bytes = @embedFile("page_hunt/pages/workers.html"), .opened = true },
    .{ .path = "/inner.html", .kind = html, .bytes = @embedFile("page_hunt/pages/inner.html") },
    .{ .path = "/kin.html", .kind = html, .bytes = @embedFile("page_hunt/pages/kin.html") },
    .{ .path = "/leaf.html", .kind = html, .bytes = @embedFile("page_hunt/pages/leaf.html") },
    .{ .path = "/popped.html", .kind = html, .bytes = @embedFile("page_hunt/pages/popped.html") },
    .{ .path = "/store.html", .kind = html, .bytes = @embedFile("page_hunt/pages/store.html") },
    .{ .path = "/workerframe.html", .kind = html, .bytes = @embedFile("page_hunt/pages/workerframe.html") },
    .{ .path = "/worker.js", .kind = script, .bytes = @embedFile("page_hunt/pages/worker.js") },
    .{ .path = "/shared.js", .kind = script, .bytes = @embedFile("page_hunt/pages/shared.js") },
    .{ .path = "/sw.js", .kind = script, .bytes = @embedFile("page_hunt/pages/sw.js") },
    .{ .path = "/store.js", .kind = script, .bytes = @embedFile("page_hunt/pages/store.js") },
    .{ .path = "/stream.js", .kind = script, .bytes = @embedFile("page_hunt/pages/stream.js") },
    .{ .path = "/mod.js", .kind = script, .bytes = @embedFile("page_hunt/pages/mod.js") },
    .{ .path = "/mod2.js", .kind = script, .bytes = @embedFile("page_hunt/pages/mod2.js") },
    .{ .path = "/style.css", .kind = "text/css", .bytes = @embedFile("page_hunt/pages/style.css") },
};

const prelude = @embedFile("page_hunt/pages/prelude.js");
const prelude_mark = "/*prelude*/";

const Answer = struct { status: std.http.Status = .ok, kind: []const u8 = "text/plain", bytes: []const u8 };

/// What `target` is answered with in a run of `seed`. A page and a script get their own numbers from the two, so that two frames of one
/// address do different things only where their queries differ.
fn answerOf(arena: Allocator, target: []const u8, seed: u64) Allocator.Error!Answer {
    const path = target[0 .. std.mem.indexOfAny(u8, target, "?#") orelse target.len];
    for (files) |file| if (std.mem.eql(u8, file.path, path)) {
        const at = std.mem.indexOf(u8, file.bytes, prelude_mark) orelse return .{ .kind = file.kind, .bytes = file.bytes };
        const number: u32 = @truncate(std.hash.Wyhash.hash(seed, target));
        return .{ .kind = file.kind, .bytes = try std.fmt.allocPrint(arena, "{s}const SEED = {d};\n{s}{s}", .{ file.bytes[0..at], number, prelude, file.bytes[at + prelude_mark.len ..] }) };
    };
    if (std.mem.eql(u8, path, "/lib.js")) return .{ .kind = script, .bytes = try library(arena) };
    if (std.mem.eql(u8, path, "/data.json")) return .{ .kind = "application/json", .bytes = "{\"list\":[1,2,3],\"text\":\"abc\"}" };
    if (std.mem.eql(u8, path, "/a.png")) return .{ .kind = "image/png", .bytes = try picture(arena, 64) };
    if (std.mem.eql(u8, path, "/big.png")) return .{ .kind = "image/png", .bytes = try picture(arena, 700) };
    // It begins as a font does, and is none: whoever loads it hears an error.
    if (std.mem.eql(u8, path, "/font.ttf")) return .{ .kind = "font/ttf", .bytes = "\x00\x01\x00\x00\x00\x09\x00\x80not a font" };
    return .{ .status = .not_found, .bytes = "none" };
}

/// A script as large as a site's own library: parsed on another thread, and its functions compiled as they are called.
fn library(arena: Allocator) Allocator.Error![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    for (0..3000) |i| out.writer.print("function lib{d}(a, b) {{ const list = [a, b, {d}]; for (let i = 0; i < 3; i++) list.push(i * a); return list.filter((x) => x > {d}).length; }}\n", .{ i, i, i % 7 }) catch return error.OutOfMemory;
    out.writer.writeAll("globalThis.libbed = lib1(2, 3) + lib2999(4, 5);\n") catch return error.OutOfMemory;
    return out.written();
}

/// A PNG of `side` times `side` grey pixels, not compressed (RFC 1951 3.2.4).
fn picture(arena: Allocator, side: u32) Allocator.Error![]const u8 {
    const row = side + 1;
    const pixels = try arena.alloc(u8, row * side);
    for (pixels, 0..) |*byte, i| byte.* = if (i % row == 0) 0 else @truncate(i);
    var data: std.ArrayList(u8) = .empty;
    try data.appendSlice(arena, "\x78\x01");
    var at: usize = 0;
    while (at < pixels.len) {
        const n: u16 = @intCast(@min(pixels.len - at, 0xffff));
        const lengths = [_]u8{ @intFromBool(at + n == pixels.len), @truncate(n), @truncate(n >> 8), @truncate(~n), @truncate(~n >> 8) };
        try data.appendSlice(arena, &lengths);
        try data.appendSlice(arena, pixels[at..][0..n]);
        at += n;
    }
    var sum: [4]u8 = undefined;
    std.mem.writeInt(u32, &sum, std.hash.Adler32.hash(pixels), .big);
    try data.appendSlice(arena, &sum);

    var header: [13]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 8, 0, 0, 0, 0 };
    std.mem.writeInt(u32, header[0..4], side, .big);
    std.mem.writeInt(u32, header[4..8], side, .big);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "\x89PNG\r\n\x1a\n");
    for ([_]struct { []const u8, []const u8 }{ .{ "IHDR", &header }, .{ "IDAT", data.items }, .{ "IEND", "" } }) |chunk| {
        var word: [4]u8 = undefined;
        std.mem.writeInt(u32, &word, @intCast(chunk[1].len), .big);
        try out.appendSlice(arena, &word);
        const from = out.items.len;
        try out.appendSlice(arena, chunk[0]);
        try out.appendSlice(arena, chunk[1]);
        std.mem.writeInt(u32, &word, std.hash.Crc32.hash(out.items[from..]), .big);
        try out.appendSlice(arena, &word);
    }
    return out.items;
}

/// The pages of one run, served on a port of its own. Some answers come late, by the address, so that a frame, a tab or a worker goes
/// while it waits.
const Site = struct {
    gpa: Allocator,
    io: Io,
    seed: u64,
    listener: Io.net.Server,
    thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    active: std.atomic.Value(u32) = .init(0),

    fn start(gpa: Allocator, io: Io, seed: u64) !*Site {
        const self = try gpa.create(Site);
        errdefer gpa.destroy(self);
        const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(0) };
        self.* = .{ .gpa = gpa, .io = io, .seed = seed, .listener = try address.listen(io, .{ .reuse_address = true }) };
        errdefer self.listener.deinit(io);
        self.thread = try .spawn(.{}, accept, .{self});
        return self;
    }

    fn port(self: *const Site) u16 {
        return self.listener.socket.address.getPort();
    }

    /// A connection of its own wakes the accept. Called once the crane has ended, and its connections with it.
    fn stop(self: *Site) void {
        self.stopping.store(true, .release);
        const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(self.port()) };
        const wake: ?Io.net.Stream = address.connect(self.io, .{ .mode = .stream }) catch null;
        self.thread.?.join();
        self.listener.deinit(self.io);
        if (wake) |stream| stream.close(self.io);
        while (self.active.load(.acquire) != 0) std.Thread.yield() catch {};
        self.gpa.destroy(self);
    }

    fn accept(self: *Site) void {
        while (!self.stopping.load(.acquire)) {
            const stream = self.listener.accept(self.io) catch continue;
            if (self.stopping.load(.acquire)) return stream.close(self.io);
            _ = self.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, serve, .{ self, stream }) catch {
                _ = self.active.fetchSub(1, .acq_rel);
                stream.close(self.io);
                continue;
            };
            thread.detach();
        }
    }

    fn serve(self: *Site, stream: Io.net.Stream) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(self.io);
        var in: [16 * 1024]u8 = undefined;
        var out: [16 * 1024]u8 = undefined;
        var reader = stream.reader(self.io, &in);
        var writer = stream.writer(self.io, &out);
        var server: std.http.Server = .init(&reader.interface, &writer.interface);
        while (!self.stopping.load(.acquire)) {
            var request = server.receiveHead() catch return;
            const keep = request.head.keep_alive;
            self.answer(&request) catch return;
            if (!keep) return;
        }
    }

    fn answer(self: *Site, request: *std.http.Server.Request) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const said = try answerOf(arena.allocator(), try arena.allocator().dupe(u8, request.head.target), self.seed);
        const late = std.hash.Wyhash.hash(self.seed +% 1, request.head.target) % 5;
        if (late < 2) try Io.sleep(self.io, .fromMilliseconds(@intCast(late * 25 + 5)), .awake);
        // A cross-origin fetch of a frame reads it, and no answer is kept: each frame that comes asks again.
        const headers = [_]std.http.Header{ .{ .name = "content-type", .value = said.kind }, .{ .name = "cache-control", .value = "no-store" }, .{ .name = "access-control-allow-origin", .value = "*" } };
        return request.respond(said.bytes, .{ .status = said.status, .extra_headers = &headers });
    }
};

// ============================================================================
// The client
// ============================================================================

/// How a client leaves the pages of a run.
const Way = enum {
    /// Three tabs one after the other, each closed while it is at work.
    close,
    /// Ten tabs at once, closed in any order.
    tabs,
    /// One tab, sent to the next page before the last one is done.
    go,
    /// A tab that goes back and forward through what it had.
    back,
    /// A tab loaded again and again.
    reload,
    /// Tabs in a browser context that is thrown away with them.
    context,
    /// A client that reads and writes in the page: its document, its tree, its frames, and a collection now and then.
    meddle,
    /// The browser closed while its tabs load.
    quit,
    /// The client gone without a word, and the crane told to end by a signal.
    leave,
};

/// What a client does in a page, from outside of its scripts.
const acts = [_][]const u8{
    "document.querySelectorAll('iframe').forEach((f) => f.remove())",
    "[...document.querySelectorAll('iframe')].forEach((f) => { try { f.contentDocument.open(); f.contentDocument.write('<p>x'); } catch {} })",
    "document.open(); document.write('<p>written</p>'); document.close()",
    "document.body.append(...document.querySelectorAll('iframe'))",
    "document.body.innerHTML = ''",
    "location.hash = '#x'; history.pushState({}, '', '?y=1')",
    "new Worker(URL.createObjectURL(new Blob(['close()']))); new Worker('/worker.js')",
    "document.body.replaceWith(document.createElement('body'))",
    "const f = document.createElement('iframe'); f.src = location.href; document.body.append(f)",
    "document.implementation.createHTMLDocument('').adoptNode(document.body)",
    "window.stop(); getComputedStyle(document.documentElement).width; document.body.offsetHeight",
    "for (let i = 0; i < 30; i++) document.body.append(document.createElement('div').cloneNode(true))",
};

/// Whether `text` is the answer to the command `id`. An event has no "id" at its front, but one of its own may be further in: a new context's, an
/// animation's.
fn answers(text: []const u8, id: u32) bool {
    return std.mem.startsWith(u8, text, "{\"id\":") and cdp_ws.responseId(text) == id;
}

test "an event that has a number of its own is no answer" {
    try testing.expect(answers("{\"id\":5,\"result\":{}}", 5));
    try testing.expect(!answers("{\"id\":51,\"result\":{}}", 5));
    try testing.expect(!answers("{\"method\":\"Runtime.executionContextCreated\",\"params\":{\"context\":{\"id\":5}}}", 5));
}

const Client = struct {
    gpa: Allocator,
    arena: Allocator,
    io: Io,
    ws: *cdp_ws.WebSocket,
    draw: std.Random,
    site: u16,
    pages: []const []const u8,
    /// The end of the run's time.
    deadline: Io.Timestamp,
    next_id: u32 = 1,
    /// The addresses that it asked for, in their order: a page's own draws come from its number.
    opened: std.ArrayList([]const u8) = .empty,

    /// A page of the run, by one of the two names that the host has: they are two origins.
    fn address(self: *Client) ![]const u8 {
        const page = self.pages[self.draw.uintLessThan(usize, self.pages.len)];
        const url = try std.fmt.allocPrint(self.arena, "http://{s}:{d}{s}?{d}", .{ if (self.draw.boolean()) "127.0.0.1" else "localhost", self.site, page, self.draw.int(u16) });
        try self.opened.append(self.arena, url);
        return url;
    }

    fn send(self: *Client, method: []const u8, params: []const u8, session: ?[]const u8) !u32 {
        const id = self.next_id;
        self.next_id += 1;
        const text = if (session) |s|
            try std.fmt.allocPrint(self.arena, "{{\"id\":{d},\"sessionId\":\"{s}\",\"method\":\"{s}\",\"params\":{s}}}", .{ id, s, method, params })
        else
            try std.fmt.allocPrint(self.arena, "{{\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}", .{ id, method, params });
        self.ws.sendText(text) catch return error.Gone;
        return id;
    }

    /// The next message, or null once `until` has come. OWNED (`gpa`).
    fn next(self: *Client, until: Io.Timestamp) !?[]u8 {
        if (self.ws.reader.interface.buffered().len == 0) {
            const left = Io.Timestamp.now(self.io, .awake).durationTo(until).toMilliseconds();
            if (left <= 0) return null;
            var fds = [_]std.posix.pollfd{.{ .fd = self.ws.stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
            if (try std.posix.poll(&fds, @intCast(@min(left, std.math.maxInt(i32)))) == 0) return null;
        }
        return self.ws.readText(self.gpa) catch |err| switch (err) {
            error.EndOfStream, error.ReadFailed => error.Gone,
            else => err,
        };
    }

    /// Asks, and reads until the answer is there: its text, in the arena. The events on the way are the pages' own affair.
    fn ask(self: *Client, method: []const u8, params: []const u8, session: ?[]const u8) ![]const u8 {
        const id = try self.send(method, params, session);
        while (try self.next(self.deadline)) |text| {
            defer self.gpa.free(text);
            if (answers(text, id)) return try self.arena.dupe(u8, text);
        }
        return error.NoAnswer;
    }

    /// What comes meanwhile is read, as a client's library reads it.
    fn rest(self: *Client, most_ms: u32) !void {
        const ms = self.draw.uintAtMost(u32, most_ms);
        const until = Io.Timestamp.now(self.io, .awake).addDuration(.fromMilliseconds(ms));
        while (try self.next(until)) |text| self.gpa.free(text);
    }

    const Tab = struct { target: []const u8, session: []const u8 };

    /// Null where the crane makes no tab more: the pages have taken what it gives to all of them.
    fn open(self: *Client, context: ?[]const u8) !?Tab {
        const url = try self.address();
        const params = if (context) |c| try std.fmt.allocPrint(self.arena, "{{\"url\":\"{s}\",\"browserContextId\":\"{s}\"}}", .{ url, c }) else try std.fmt.allocPrint(self.arena, "{{\"url\":\"{s}\"}}", .{url});
        const target = cdp_ws.resultString(self.arena, try self.ask("Target.createTarget", params, null), "targetId") catch return null;
        const attached = try self.ask("Target.attachToTarget", try std.fmt.allocPrint(self.arena, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target}), null);
        // A page may have closed its window before.
        const session = cdp_ws.resultString(self.arena, attached, "sessionId") catch "";
        if (session.len > 0) for ([_][]const u8{ "Page.enable", "Runtime.enable", "Network.enable" }) |method| {
            _ = try self.send(method, "{}", session);
        };
        return .{ .target = target, .session = session };
    }

    fn close(self: *Client, tab: Tab) !void {
        _ = try self.ask("Target.closeTarget", try std.fmt.allocPrint(self.arena, "{{\"targetId\":\"{s}\"}}", .{tab.target}), null);
    }

    /// The crane goes on: it opens a page that does nothing and has its answer.
    fn stillAnswers(self: *Client) !void {
        _ = try self.ask("Browser.getVersion", "{}", null);
        // The workers of the tabs that were closed may still be ending, and have what a tab needs.
        for (0..40) |_| {
            const made = try self.ask("Target.createTarget", "{\"url\":\"data:text/html,<body>6\"}", null);
            if (cdp_ws.resultString(self.arena, made, "targetId")) |target| return self.close(.{ .target = target, .session = "" }) else |_| try self.rest(500);
        }
        return error.OpensNoTab;
    }

    fn leaveBy(self: *Client, way: Way) !void {
        const draw = self.draw;
        switch (way) {
            .close => for (0..3) |_| {
                const tab = (try self.open(null)) orelse continue;
                try self.rest(1500);
                try self.close(tab);
                try self.rest(100);
            },
            .tabs => {
                var tabs: std.ArrayList(Tab) = .empty;
                for (0..10) |_| if (try self.open(null)) |tab| try tabs.append(self.arena, tab);
                try self.rest(1500);
                while (tabs.items.len > 0) {
                    try self.close(tabs.swapRemove(draw.uintLessThan(usize, tabs.items.len)));
                    try self.rest(120);
                }
            },
            .go => {
                const tab = (try self.open(null)) orelse return error.OpensNoTab;
                for (0..8) |_| {
                    try self.rest(500);
                    _ = try self.send("Page.navigate", try std.fmt.allocPrint(self.arena, "{{\"url\":\"{s}\"}}", .{try self.address()}), tab.session);
                }
                try self.rest(800);
                try self.close(tab);
            },
            .back => {
                const tab = (try self.open(null)) orelse return error.OpensNoTab;
                for (0..12) |i| {
                    try self.rest(500);
                    if (i < 4 or draw.uintLessThan(u8, 5) == 0) {
                        _ = try self.send("Page.navigate", try std.fmt.allocPrint(self.arena, "{{\"url\":\"{s}\"}}", .{try self.address()}), tab.session);
                    } else _ = try self.send("Runtime.evaluate", if (draw.boolean()) "{\"expression\":\"history.back()\"}" else "{\"expression\":\"history.go(1 - Math.floor(Math.random() * 4))\"}", tab.session);
                }
                try self.close(tab);
            },
            .reload => {
                const tab = (try self.open(null)) orelse return error.OpensNoTab;
                for (0..8) |_| {
                    try self.rest(500);
                    _ = try self.send("Page.reload", if (draw.boolean()) "{}" else "{\"ignoreCache\":true}", tab.session);
                }
                try self.close(tab);
            },
            .context => for (0..2) |_| {
                const context = try cdp_ws.resultString(self.arena, try self.ask("Target.createBrowserContext", "{}", null), "browserContextId");
                for (0..3) |_| _ = try self.open(context);
                try self.rest(1500);
                _ = try self.ask("Target.disposeBrowserContext", try std.fmt.allocPrint(self.arena, "{{\"browserContextId\":\"{s}\"}}", .{context}), null);
            },
            .meddle => {
                const tab = (try self.open(null)) orelse return error.OpensNoTab;
                for (0..14) |_| {
                    try self.rest(400);
                    switch (draw.uintLessThan(u8, 8)) {
                        0 => _ = try self.send("DOM.getDocument", "{\"depth\":-1,\"pierce\":true}", tab.session),
                        1 => _ = try self.send("DOMSnapshot.captureSnapshot", "{\"computedStyles\":[\"display\"]}", tab.session),
                        2 => _ = try self.send("Accessibility.getFullAXTree", "{}", tab.session),
                        3 => _ = try self.send("HeapProfiler.collectGarbage", "{}", tab.session),
                        else => _ = try self.send("Runtime.evaluate", try std.fmt.allocPrint(self.arena, "{{\"expression\":{f},\"userGesture\":true}}", .{json.fmt(acts[draw.uintLessThan(usize, acts.len)], .{})}), tab.session),
                    }
                }
                try self.close(tab);
            },
            .quit, .leave => {
                for (0..4) |_| {
                    _ = try self.open(null);
                    try self.rest(300);
                }
                try self.rest(1000);
            },
        }
    }
};

// ============================================================================
// A run
// ============================================================================

const Options = struct {
    crane: []const u8 = "",
    out: []const u8 = "",
    runs: u32 = 90,
    jobs: u32 = 4,
    seed: u64 = 1,
    first: u32 = 1,
    /// The seconds that a run may take before it has hung.
    limit: u32 = 240,
    pages: []const []const u8 = &.{},
    ways: []const Way = &.{},
    flags: []const []const u8 = &.{},
};

const Verdict = struct {
    run: u32,
    way: Way,
    /// Null: the run was good.
    cause: ?[]const u8 = null,
};

const Hunt = struct {
    gpa: Allocator,
    io: Io,
    options: Options,
    next: std.atomic.Value(u32),
    mutex: Io.Mutex = .init,
    /// In `kept`, which outlives the runs.
    verdicts: std.ArrayList(Verdict) = .empty,
    kept: std.heap.ArenaAllocator,

    fn work(self: *Hunt) void {
        while (true) {
            const run = self.next.fetchAdd(1, .monotonic);
            if (run >= self.options.first + self.options.runs) return;
            var arena: std.heap.ArenaAllocator = .init(self.gpa);
            defer arena.deinit();
            const verdict = self.one(arena.allocator(), run) catch |err| Verdict{ .run = run, .way = .close, .cause = std.fmt.allocPrint(arena.allocator(), "page_hunt itself: {t}", .{err}) catch "page_hunt itself" };
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            const cause = if (verdict.cause) |c| self.kept.allocator().dupe(u8, c) catch "out of memory" else null;
            self.verdicts.append(self.kept.allocator(), .{ .run = run, .way = verdict.way, .cause = cause }) catch {};
            std.debug.print("{s} {d} {t}{s}{s}\n", .{ if (cause == null) "good" else "BAD ", run, verdict.way, if (cause == null) "" else ": ", firstLine(cause orelse "") });
        }
    }

    fn one(self: *Hunt, arena: Allocator, run: u32) !Verdict {
        const io = self.io;
        const options = self.options;
        var prng: std.Random.DefaultPrng = .init(std.hash.Wyhash.hash(options.seed, std.mem.asBytes(&run)));
        const draw = prng.random();
        const way = options.ways[run % options.ways.len];
        const site = try Site.start(self.gpa, io, prng.next());
        defer site.stop();

        const log_path = try std.fmt.allocPrint(arena, "{s}/{d}.log", .{ options.out, run });
        const profile = try std.fmt.allocPrint(arena, "{s}/profile-{d}", .{ options.out, run });
        defer Io.Dir.cwd().deleteTree(io, profile) catch {};
        const own = [_][]const u8{try std.fmt.allocPrint(arena, "--user-data-dir={s}", .{profile})};
        var crane = try Crane.start(io, try crane_cdp.argv(arena, options.crane, try std.mem.concat(arena, []const u8, &.{ &own, options.flags })), log_path);
        defer crane.end();

        const deadline = Io.Timestamp.now(io, .awake).addDuration(.fromSeconds(options.limit));
        var opened: []const []const u8 = &.{};
        const said = talk: {
            const endpoint = (try crane.endpoint(arena, deadline)) orelse break :talk "it did not start";
            const ws = try arena.create(cdp_ws.WebSocket);
            ws.connect(io, endpoint.port, endpoint.path) catch break :talk "it took no connection";
            defer ws.close();
            var client: Client = .{ .gpa = self.gpa, .arena = arena, .io = io, .ws = ws, .draw = draw, .site = site.port(), .pages = options.pages, .deadline = deadline };
            defer opened = client.opened.items;
            break :talk converse(&client, way);
        };
        if (way == .leave) crane.signal(.TERM);
        // The end of a crane that is well takes no longer than a tab's.
        const code = crane.exitCode(if (said == null) 60_000 else 5_000);
        const log = try crane.log(arena);
        const cause: ?[]const u8 = causeOf(arena, log) catch null;
        const bad: ?[]const u8 = cause orelse said orelse if (code) |c| (if (c == 0) null else try std.fmt.allocPrint(arena, "it ended with {d}", .{c})) else "it did not end";
        if (bad == null) try Io.Dir.cwd().deleteFile(io, log_path) else try Io.Dir.cwd().writeFile(io, .{
            .sub_path = log_path,
            .data = try std.fmt.allocPrint(arena, "{s}\npage_hunt: run {d} ({t}) asked for\n    {s}\n", .{ log, run, way, try std.mem.join(arena, "\n    ", opened) }),
        });
        return .{ .run = run, .way = way, .cause = bad };
    }

    /// What was wrong with the conversation, null for nothing.
    fn converse(client: *Client, way: Way) ?[]const u8 {
        whole(client, way) catch |err| return switch (err) {
            error.Gone => "its connection was gone in the middle",
            error.NoAnswer => "it did not answer",
            error.OpensNoTab => "it opens no tab any more",
            else => std.fmt.allocPrint(client.arena, "its client had {t}", .{err}) catch "out of memory",
        };
        return null;
    }

    fn whole(client: *Client, way: Way) !void {
        try client.leaveBy(way);
        if (way == .leave) return;
        if (way != .quit) try client.stillAnswers();
        _ = try client.send("Browser.close", "{}", null);
        // It reads until the browser has gone, as a client's library does.
        while (client.next(client.deadline) catch null) |text| client.gpa.free(text);
    }
};

const Crane = struct {
    io: Io,
    child: std.process.Child,
    log_path: []const u8,
    over: bool = false,

    fn start(io: Io, argv: []const []const u8, log_path: []const u8) !Crane {
        const file = try Io.Dir.cwd().createFile(io, log_path, .{ .truncate = true });
        defer file.close(io);
        return .{ .io = io, .log_path = log_path, .child = try std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .{ .file = file }, .stderr = .{ .file = file }, .pgid = 0 }) };
    }

    fn log(self: *Crane, arena: Allocator) ![]const u8 {
        return Io.Dir.cwd().readFileAlloc(self.io, self.log_path, arena, .limited(256 << 20));
    }

    /// Where it listens, once it says so; null if it ends before, or the time is over.
    fn endpoint(self: *Crane, arena: Allocator, deadline: Io.Timestamp) !?crane_cdp.Endpoint {
        while (Io.Timestamp.now(self.io, .awake).durationTo(deadline).toMilliseconds() > 0) {
            if (crane_cdp.endpointIn(try self.log(arena))) |found| return found;
            if (self.exitCode(0) != null) return null;
            try Io.sleep(self.io, .fromMilliseconds(50), .awake);
        }
        return null;
    }

    fn signal(self: *Crane, sig: std.posix.SIG) void {
        if (!self.over) std.posix.kill(self.child.id.?, sig) catch {};
    }

    /// What it ended with, a signal as a shell has it (128 and more); null if it has not within `most_ms`.
    fn exitCode(self: *Crane, most_ms: u32) ?u32 {
        var waited: u32 = 0;
        while (true) : (waited += 20) {
            var status: c_int = undefined;
            const pid = std.c.waitpid(self.child.id.?, &status, std.posix.W.NOHANG);
            if (pid != 0) {
                self.over = true;
                self.child.id = null;
                const bits: u32 = @bitCast(status);
                if (std.posix.W.IFEXITED(bits)) return std.posix.W.EXITSTATUS(bits);
                return 128 + @as(u32, @backingInt(std.posix.W.TERMSIG(bits)));
            }
            if (waited >= most_ms) return null;
            Io.sleep(self.io, .fromMilliseconds(20), .awake) catch return null;
        }
    }

    fn end(self: *Crane) void {
        if (self.over) return;
        std.posix.kill(-self.child.id.?, .KILL) catch {};
        self.signal(.KILL);
        _ = self.child.wait(self.io) catch {};
    }
};

// ============================================================================
// What a crane wrote
// ============================================================================

/// What a line has that says a run was bad.
const marks = [_][]const u8{ "panic: ", "WARNING: ThreadSanitizer", "ERROR: AddressSanitizer", "SIGSEGV", "SIGABRT", "SIGBUS", "SIGILL", "leaked", "error(DebugAllocator)", "Check failed", "Fatal error in" };

fn firstLine(text: []const u8) []const u8 {
    return text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len];
}

/// The first line of `log` that says what was wrong and, under it, the first functions of Crane's in the stack that follows; null if no
/// line does. Numbers that differ from run to run (an address, a node) are left out, so that one cause is one text.
fn causeOf(arena: Allocator, log: []const u8) Allocator.Error!?[]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| {
        const mark = for (marks) |mark| {
            if (std.mem.indexOf(u8, line, mark)) |at| break at;
        } else continue;
        writePlain(&out.writer, std.mem.trim(u8, line[mark..], " \r")) catch return error.OutOfMemory;
        break;
    } else return null;
    var functions: u8 = 0;
    // A stack begins soon after what it is the stack of.
    var gap: u8 = 0;
    while (functions < 7 and gap < 60) : (gap += 1) {
        const line = lines.next() orelse break;
        const frame = frameOf(line) orelse continue;
        out.writer.print("\n    {s} ({s})", .{ frame.function, frame.file }) catch return error.OutOfMemory;
        functions += 1;
        gap = 0;
    }
    return out.written();
}

/// `text` with each run of three or more digits, and each number in hexadecimal, as one sign.
fn writePlain(w: *Io.Writer, text: []const u8) Io.Writer.Error!void {
    var at: usize = 0;
    while (at < text.len) {
        const hex = std.mem.startsWith(u8, text[at..], "0x");
        const from = if (hex) at + 2 else at;
        var to = from;
        while (to < text.len and (if (hex) std.ascii.isHex(text[to]) else std.ascii.isDigit(text[to]))) to += 1;
        if (hex or to - from >= 3) {
            try w.writeByte('#');
            at = to;
        } else {
            const n = @max(1, to - from);
            try w.writeAll(text[at..][0..n]);
            at += n;
        }
    }
}

const Frame = struct { function: []const u8, file: []const u8 };

/// A line of a stack that is in Crane's own source: Zig's `<path>:<line>:<column>: 0x.. in <function> (<module>)` and
/// ThreadSanitizer's `#1 <function> <path>:<line>:<column>`.
fn frameOf(line: []const u8) ?Frame {
    const text = std.mem.trim(u8, line, " \t\r");
    const source = std.mem.indexOf(u8, text, "/src/") orelse return null;
    const file = text[source + 1 ..];
    const file_end = std.mem.indexOfScalar(u8, file, ':') orelse return null;
    if (std.mem.startsWith(u8, text, "#")) {
        const space = std.mem.indexOfScalar(u8, text, ' ') orelse return null;
        const rest = text[space + 1 ..];
        return .{ .function = rest[0 .. std.mem.indexOfScalar(u8, rest, ' ') orelse return null], .file = file[0..file_end] };
    }
    const in = std.mem.indexOf(u8, text, " in ") orelse return null;
    if (in < source) return null;
    const rest = text[in + " in ".len ..];
    return .{ .function = rest[0 .. std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len], .file = file[0..file_end] };
}

fn writeReport(arena: Allocator, w: *Io.Writer, options: Options, verdicts: []const Verdict) !u32 {
    const Cause = struct { text: []const u8, runs: std.ArrayList(Verdict) };
    var causes: std.ArrayList(Cause) = .empty;
    var bad: u32 = 0;
    for (verdicts) |verdict| {
        const text = verdict.cause orelse continue;
        bad += 1;
        const cause = for (causes.items) |*cause| {
            if (std.mem.eql(u8, cause.text, text)) break cause;
        } else added: {
            try causes.append(arena, .{ .text = text, .runs = .empty });
            break :added &causes.items[causes.items.len - 1];
        };
        try cause.runs.append(arena, verdict);
    }
    std.mem.sort(Cause, causes.items, {}, struct {
        fn less(_: void, a: Cause, b: Cause) bool {
            return a.runs.items.len > b.runs.items.len or a.runs.items.len == b.runs.items.len and std.mem.order(u8, a.text, b.text) == .lt;
        }
    }.less);
    try w.print("{d} runs with seed {d}, {d} of them bad, {d} causes\n", .{ verdicts.len, options.seed, bad, causes.items.len });
    for (causes.items, 1..) |cause, n| {
        try w.print("\n{d}. {s}\n    {d} runs:", .{ n, cause.text, cause.runs.items.len });
        for (cause.runs.items[0..@min(cause.runs.items.len, 12)]) |verdict| try w.print(" {d} ({t})", .{ verdict.run, verdict.way });
        // The pages and the way of a run follow from the lists as well.
        try w.print("\n    again: page_hunt --crane={s} --out=<dir> --seed={d} --first={d} --runs=1, with the same --pages, --without and --ways\n", .{ options.crane, options.seed, cause.runs.items[0].run });
    }
    return bad;
}

// ============================================================================
// The command
// ============================================================================

const usage =
    \\usage: page_hunt --crane=<binary> --out=<dir> [--runs=<n>] [--jobs=<n>] [--seed=<n>] [--first=<n>] [--pages=<a,b>] [--without=<a,b>] [--ways=<a,b>] [--limit=<seconds>] [--flag=<crane's own>]...
    \\
;

fn parseOptions(arena: Allocator, args: []const []const u8) !Options {
    var options: Options = .{};
    var pages: std.ArrayList([]const u8) = .empty;
    var without: std.ArrayList([]const u8) = .empty;
    var ways: std.ArrayList(Way) = .empty;
    var flags: std.ArrayList([]const u8) = .empty;
    for (args) |arg| {
        const equals = std.mem.indexOfScalar(u8, arg, '=') orelse return error.UnknownOption;
        const name, const value = .{ arg[0..equals], arg[equals + 1 ..] };
        if (std.mem.eql(u8, name, "--crane")) options.crane = value else if (std.mem.eql(u8, name, "--out")) options.out = value //
        else if (std.mem.eql(u8, name, "--runs")) options.runs = try std.fmt.parseInt(u32, value, 10) //
        else if (std.mem.eql(u8, name, "--jobs")) options.jobs = try std.fmt.parseInt(u32, value, 10) //
        else if (std.mem.eql(u8, name, "--seed")) options.seed = try std.fmt.parseInt(u64, value, 10) //
        else if (std.mem.eql(u8, name, "--first")) options.first = try std.fmt.parseInt(u32, value, 10) //
        else if (std.mem.eql(u8, name, "--limit")) options.limit = try std.fmt.parseInt(u32, value, 10) //
        else if (std.mem.eql(u8, name, "--flag")) try flags.append(arena, value) //
        else if (std.mem.eql(u8, name, "--pages")) {
            var names = std.mem.tokenizeScalar(u8, value, ',');
            while (names.next()) |wanted| try pages.append(arena, pageNamed(wanted) orelse return error.UnknownPage);
        } else if (std.mem.eql(u8, name, "--without")) {
            var names = std.mem.tokenizeScalar(u8, value, ',');
            while (names.next()) |unwanted| try without.append(arena, pageNamed(unwanted) orelse return error.UnknownPage);
        } else if (std.mem.eql(u8, name, "--ways")) {
            var names = std.mem.tokenizeScalar(u8, value, ',');
            while (names.next()) |wanted| try ways.append(arena, std.meta.stringToEnum(Way, wanted) orelse return error.UnknownWay);
        } else return error.UnknownOption;
    }
    if (options.crane.len == 0 or options.out.len == 0) return error.OptionMissing;
    if (options.runs == 0 or options.jobs == 0) return error.OptionMissing;
    if (pages.items.len == 0) for (files) |file| if (file.opened) try pages.append(arena, file.path);
    for (without.items) |unwanted| for (pages.items, 0..) |page, i| if (std.mem.eql(u8, page, unwanted)) {
        _ = pages.orderedRemove(i);
        break;
    };
    if (pages.items.len == 0) return error.NoPageLeft;
    if (ways.items.len == 0) try ways.appendSlice(arena, std.enums.values(Way));
    options.pages = pages.items;
    options.ways = ways.items;
    options.flags = flags.items;
    return options;
}

/// The address of the page `name`, one that a run opens.
fn pageNamed(name: []const u8) ?[]const u8 {
    for (files) |file| {
        if (file.opened and std.mem.eql(u8, file.path["/".len .. file.path.len - ".html".len], name)) return file.path;
    }
    return null;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    const options = parseOptions(arena, argv[1..]) catch |err| {
        std.debug.print("page_hunt: {t}\n{s}", .{ err, usage });
        std.process.exit(2);
    };
    try Io.Dir.cwd().createDirPath(io, options.out);
    var hunt: Hunt = .{ .gpa = init.gpa, .io = io, .options = options, .next = .init(options.first), .kept = .init(init.gpa) };
    defer hunt.kept.deinit();
    const threads = try arena.alloc(std.Thread, @min(options.jobs, options.runs));
    for (threads) |*thread| thread.* = try .spawn(.{}, Hunt.work, .{&hunt});
    for (threads) |thread| thread.join();
    var report: Io.Writer.Allocating = .init(arena);
    const bad = try writeReport(arena, &report.writer, options, hunt.verdicts.items);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/report.txt", .{options.out}), .data = report.written() });
    std.debug.print("{s}", .{report.written()});
    if (bad > 0) std.process.exit(1);
}

// ============================================================================
// Tests
// ============================================================================

test "the options name pages and ways that there are, and all of them when they name none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const all = try parseOptions(arena.allocator(), &.{ "--crane=c", "--out=o" });
    try testing.expectEqual(@as(usize, 9), all.pages.len);
    try testing.expectEqual(std.enums.values(Way).len, all.ways.len);
    const some = try parseOptions(arena.allocator(), &.{ "--crane=c", "--out=o", "--pages=nav,stores", "--ways=quit", "--runs=3", "--seed=9", "--flag=--viewport=800x600" });
    try testing.expectEqualStrings("/nav.html", some.pages[0]);
    try testing.expectEqualStrings("/stores.html", some.pages[1]);
    try testing.expectEqualSlices(Way, &.{.quit}, some.ways);
    try testing.expectEqualStrings("--viewport=800x600", some.flags[0]);
    try testing.expectEqual(@as(u64, 9), some.seed);
    const fewer = try parseOptions(arena.allocator(), &.{ "--crane=c", "--out=o", "--without=popups,embeds" });
    try testing.expectEqual(@as(usize, 7), fewer.pages.len);
    for (fewer.pages) |page| try testing.expect(!std.mem.eql(u8, page, "/popups.html") and !std.mem.eql(u8, page, "/embeds.html"));
    try testing.expectError(error.NoPageLeft, parseOptions(arena.allocator(), &.{ "--crane=c", "--out=o", "--pages=nav", "--without=nav" }));
    try testing.expectError(error.UnknownPage, parseOptions(arena.allocator(), &.{ "--crane=c", "--out=o", "--without=popup" }));
    try testing.expectError(error.UnknownPage, parseOptions(arena.allocator(), &.{ "--crane=c", "--out=o", "--pages=leaf" }));
    try testing.expectError(error.UnknownWay, parseOptions(arena.allocator(), &.{ "--crane=c", "--out=o", "--ways=walk" }));
    try testing.expectError(error.OptionMissing, parseOptions(arena.allocator(), &.{"--crane=c"}));
}

test "each address that a page or a script of the hunt names is served" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (files) |file| {
        var at: usize = 0;
        while (std.mem.indexOfScalarPos(u8, file.bytes, at, '/')) |slash| : (at = slash + 1) {
            if (slash == 0 or std.mem.indexOfScalar(u8, "'\"`=(", file.bytes[slash - 1]) == null) continue;
            var end = slash + 1;
            while (end < file.bytes.len and (std.ascii.isAlphanumeric(file.bytes[end]) or file.bytes[end] == '.')) end += 1;
            const path = file.bytes[slash..end];
            const dot = std.mem.lastIndexOfScalar(u8, path, '.') orelse continue;
            // `/none.png` is there to fail, and `/x.test(..)` is no address.
            if (std.mem.startsWith(u8, path, "/none") or dot + 1 == path.len) continue;
            const kinds = [_][]const u8{ ".html", ".js", ".css", ".json", ".png", ".ttf" };
            for (kinds) |kind| if (std.mem.eql(u8, path[dot..], kind)) {
                errdefer std.debug.print("{s} names {s}\n", .{ file.path, path });
                try testing.expectEqual(std.http.Status.ok, (try answerOf(arena.allocator(), path, 1)).status);
            };
        }
    }
}

test "a page has its own numbers from the run and its address, and the prelude once" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const one = (try answerOf(arena.allocator(), "/frames.html?1", 5)).bytes;
    try testing.expectEqualStrings(one, (try answerOf(arena.allocator(), "/frames.html?1", 5)).bytes);
    try testing.expect(!std.mem.eql(u8, one, (try answerOf(arena.allocator(), "/frames.html?2", 5)).bytes));
    try testing.expect(!std.mem.eql(u8, one, (try answerOf(arena.allocator(), "/frames.html?1", 6)).bytes));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, one, "const SEED = "));
    try testing.expectEqual(@as(usize, 0), std.mem.count(u8, one, prelude_mark));
    for (files) |file| if (file.opened) {
        const bytes = (try answerOf(arena.allocator(), file.path, 1)).bytes;
        // stores.html has its script, and with it the prelude, by address.
        if (!std.mem.eql(u8, file.path, "/stores.html")) try testing.expect(std.mem.indexOf(u8, bytes, "const SEED = ") != null);
    };
}

test "the picture is a PNG whose chunks and whose data are whole" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const png = try picture(arena.allocator(), 300);
    try testing.expectEqualStrings("\x89PNG\r\n\x1a\n", png[0..8]);
    var at: usize = 8;
    var data: []const u8 = "";
    while (at < png.len) {
        const n = std.mem.readInt(u32, png[at..][0..4], .big);
        const chunk = png[at + 4 ..][0 .. 4 + n];
        try testing.expectEqual(std.hash.Crc32.hash(chunk), std.mem.readInt(u32, png[at + 8 + n ..][0..4], .big));
        if (std.mem.eql(u8, chunk[0..4], "IDAT")) data = chunk[4..];
        at += 12 + n;
    }
    try testing.expectEqual(png.len, at);
    var in: Io.Reader = .fixed(data);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var inflate: std.compress.flate.Decompress = .init(&in, .zlib, &window);
    const pixels = try inflate.reader.allocRemaining(arena.allocator(), .unlimited);
    try testing.expectEqual(@as(usize, 301 * 300), pixels.len);
}

test "a cause is the line that says it and Crane's own functions under it, the same for each run that has it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const log =
        \\DevTools listening on ws://127.0.0.1:41234/devtools/browser/ab
        \\warning(refcount): dying trees: 3 tree(s)
        \\Cause:      panic: html_layout: node 584957749209243 (block): box 0,0 at 0x7a14042fc68
        \\Stack trace:
        \\/home/a/zig/lib/std/debug.zig:1:2: 0x1 in panic (crane)
        \\/home/a/crane/src/dom/a.zig:903:28: 0x6ccced7 in check (crane)
        \\            invariant.fail();
        \\/home/a/crane/src/browser/b.zig:7:28: 0x6ccced7 in run (crane)
    ;
    const cause = (try causeOf(arena.allocator(), log)).?;
    try testing.expectEqualStrings("panic: html_layout: node # (block): box 0,0 at #\n    check (src/dom/a.zig)\n    run (src/browser/b.zig)", cause);
    const race =
        \\WARNING: ThreadSanitizer: data race (pid=2281751)
        \\  Write of size 8 at 0xffc100211e70 by thread T73:
        \\    #0 heap.root.Engine.watchFrees /home/a/crane/src/runtime/heap/root.zig:1627:24 (crane+0x1)
    ;
    try testing.expectEqualStrings("WARNING: ThreadSanitizer: data race (pid=#)\n    heap.root.Engine.watchFrees (src/runtime/heap/root.zig)", (try causeOf(arena.allocator(), race)).?);
    try testing.expectEqual(@as(?[]const u8, null), try causeOf(arena.allocator(), "DevTools listening on ws://127.0.0.1:1/x\nReceived SIGTERM, shutting down...\n"));
}

test "the report has each cause once, the most frequent first, and says how to have it again" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var out: Io.Writer.Allocating = .init(arena.allocator());
    const bad = try writeReport(arena.allocator(), &out.writer, .{ .crane = "./crane", .seed = 7 }, &.{
        .{ .run = 1, .way = .close },
        .{ .run = 2, .way = .tabs, .cause = "it did not end" },
        .{ .run = 3, .way = .quit, .cause = "panic: a" },
        .{ .run = 4, .way = .tabs, .cause = "panic: a" },
    });
    try testing.expectEqual(@as(u32, 3), bad);
    try testing.expectEqualStrings(
        \\4 runs with seed 7, 3 of them bad, 2 causes
        \\
        \\1. panic: a
        \\    2 runs: 3 (quit) 4 (tabs)
        \\    again: page_hunt --crane=./crane --out=<dir> --seed=7 --first=3 --runs=1, with the same --pages, --without and --ways
        \\
        \\2. it did not end
        \\    1 runs: 2 (tabs)
        \\    again: page_hunt --crane=./crane --out=<dir> --seed=7 --first=2 --runs=1, with the same --pages, --without and --ways
        \\
    , out.written());
}

test "the site answers over HTTP, and stops" {
    const site = try Site.start(testing.allocator, testing.io, 3);
    defer site.stop();
    const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(site.port()) };
    const stream = try address.connect(testing.io, .{ .mode = .stream });
    defer stream.close(testing.io);
    var in: [4096]u8 = undefined;
    var out: [512]u8 = undefined;
    var writer = stream.writer(testing.io, &out);
    try writer.interface.writeAll("GET /data.json?1 HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n");
    try writer.interface.flush();
    var reader = stream.reader(testing.io, &in);
    const said = try reader.interface.allocRemaining(testing.allocator, .limited(4096));
    defer testing.allocator.free(said);
    try testing.expect(std.mem.startsWith(u8, said, "HTTP/1.1 200"));
    try testing.expect(std.mem.endsWith(u8, said, "\"text\":\"abc\"}"));
}
