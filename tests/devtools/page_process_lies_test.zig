//! A page's process is not trusted (GitHub #691, docs/research/a-process-for-each-page.md, "It is not trusted"): whatever it
//! says, the browser, its other pages and its clients go on. Here a real page's process does what a site has it do, and what it
//! says to the browser passes through somebody who lies: he changes a message, cuts it, says it twice, not at all, or to another
//! service. The first lie that no such process says ends the channel; many can be true of some page, and the browser believes
//! them of this one.
//!
//! What he does follows from the run's seed, so a run that fails is made again with `--launch-seed`.

const std = @import("std");
const testing = std.testing;
const browser = @import("browser");
const devtools = @import("devtools");
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");

/// How a message begins (src/ipc/channel.zig `Header`).
const Header = extern struct { length: u32, service: u16, kind: u8, reserved: u8, call: u64 };

const Liar = struct {
    /// The end of the page's process, and that of the browser.
    page: platform.PageChannel,
    browser: platform.PageChannel,
    prng: std.Random.DefaultPrng,
    /// So many messages are true, and then one of so many is not.
    honest: u32,
    one_in: u32,
    passed: std.atomic.Value(u32) = .init(0),
    is_over: std.atomic.Value(bool) = .init(false),
    /// The last lie, for a test that fails.
    told: [160]u8 = @splat(0),
    lies: u32 = 0,
    hearing: ?std.Thread = null,
    speaking: ?std.Thread = null,

    fn start(self: *Liar) !void {
        self.hearing = try std.Thread.spawn(.{}, hear, .{self});
        self.speaking = try std.Thread.spawn(.{}, speak, .{self});
    }

    /// Both processes have let go of their ends.
    fn join(self: *Liar) void {
        self.end();
        if (self.hearing) |thread| thread.join();
        if (self.speaking) |thread| thread.join();
        platform.pageChannelClose(self.page);
        platform.pageChannelClose(self.browser);
    }

    fn end(self: *Liar) void {
        self.is_over.store(true, .release);
        platform.pageChannelShutdown(self.page);
        platform.pageChannelShutdown(self.browser);
    }

    /// What the browser says goes on as it is.
    fn hear(self: *Liar) void {
        defer self.end();
        var buffer: [64 * 1024]u8 = undefined;
        while (true) {
            const got = platform.pageChannelRead(self.browser, &buffer) catch return;
            if (got == 0 or !write(self.page, buffer[0..got], "")) return;
        }
    }

    fn speak(self: *Liar) void {
        defer self.end();
        var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
        defer arena.deinit();
        // An earlier message, which may be said again.
        var earlier: std.ArrayListUnmanaged(u8) = .empty;
        while (true) {
            _ = arena.reset(.retain_capacity);
            var header: Header = undefined;
            if (!readAll(self.page, std.mem.asBytes(&header))) return;
            var payload: std.ArrayListUnmanaged(u8) = .empty;
            payload.resize(arena.allocator(), header.length) catch return;
            if (!readAll(self.page, payload.items)) return;
            const count = self.passed.fetchAdd(1, .acq_rel);
            const random = self.prng.random();
            var times: u32 = 1;
            if (count >= self.honest and random.uintLessThan(u32, self.one_in) == 0) times = self.lie(arena.allocator(), &header, &payload, earlier.items) catch return;
            if (random.uintLessThan(u32, 8) == 0) {
                earlier.clearRetainingCapacity();
                earlier.appendSlice(std.heap.c_allocator, payload.items) catch return;
            }
            for (0..times) |_| if (!write(self.browser, std.mem.asBytes(&header), payload.items)) return;
        }
    }

    /// How often the message is said then.
    fn lie(self: *Liar, arena: std.mem.Allocator, header: *Header, payload: *std.ArrayListUnmanaged(u8), earlier: []const u8) !u32 {
        const random = self.prng.random();
        const length = payload.items.len;
        const Lie = enum { a_byte, a_number, shorter, longer, twice, not_at_all, to_another, another_kind, another_call, an_earlier_one, made_up, nonsense };
        const kind = random.enumValue(Lie);
        self.lies += 1;
        _ = std.fmt.bufPrint(&self.told, "{t} in message {d}: service {d}, kind {d}, call {d}, {d} bytes", .{ kind, self.passed.load(.monotonic), header.service, header.kind, header.call, length }) catch {};
        switch (kind) {
            .a_byte => if (length != 0) for (0..random.intRangeAtMost(u32, 1, 3)) |_| {
                payload.items[random.uintLessThan(usize, length)] = random.int(u8);
            },
            .a_number => if (length >= 4) {
                const strange = [_]u64{ 0, 1, 2, 0x7f, 0xff, 0xffff, 0x7fffffff, 0x80000000, 0xffffffff, std.math.maxInt(i64), 1 << 63, std.math.maxInt(u64) };
                const size: usize = if (length >= 8 and random.boolean()) 8 else 4;
                const at = random.uintAtMost(usize, length - size);
                const bytes: [8]u8 = @bitCast(std.mem.nativeToLittle(u64, strange[random.uintLessThan(usize, strange.len)]));
                @memcpy(payload.items[at..][0..size], bytes[0..size]);
            },
            .shorter => payload.shrinkRetainingCapacity(random.uintAtMost(usize, length)),
            .longer => for (0..random.intRangeAtMost(u32, 1, 64)) |_| try payload.append(arena, random.int(u8)),
            .twice => return 2,
            .not_at_all => return 0,
            .to_another => header.service = random.uintAtMost(u16, 15),
            .another_kind => header.kind = random.uintAtMost(u8, 5),
            .another_call => header.call = random.uintAtMost(u64, 3) +% (if (random.boolean()) header.call else 0),
            .an_earlier_one => {
                payload.clearRetainingCapacity();
                try payload.appendSlice(arena, earlier);
            },
            // A field of a union, and behind it what fields are made of (src/ipc/wire.zig): numbers that somebody may have, texts,
            // marks. Many are a message of the service's.
            .made_up => {
                if (random.boolean()) header.service = random.uintAtMost(u16, 13);
                payload.clearRetainingCapacity();
                try payload.appendSlice(arena, &.{ random.uintAtMost(u8, 30), 0 });
                for (0..random.uintAtMost(u32, 5)) |_| switch (random.uintLessThan(u32, 4)) {
                    0 => try payload.appendSlice(arena, &std.mem.toBytes(std.mem.nativeToLittle(u64, random.uintAtMost(u64, 6)))),
                    1 => try payload.appendSlice(arena, &std.mem.toBytes(std.mem.nativeToLittle(u32, random.uintAtMost(u32, 6)))),
                    2 => try payload.append(arena, @intFromBool(random.boolean())),
                    else => {
                        const from = random.uintAtMost(usize, earlier.len);
                        const text = earlier[from..][0..@min(earlier.len - from, random.uintAtMost(usize, 40))];
                        try payload.appendSlice(arena, &std.mem.toBytes(std.mem.nativeToLittle(u32, @as(u32, @intCast(text.len)))));
                        try payload.appendSlice(arena, text);
                    },
                };
            },
            .nonsense => {
                try payload.resize(arena, random.uintAtMost(usize, 200));
                random.bytes(payload.items);
            },
        }
        header.length = @intCast(payload.items.len);
        return 1;
    }

    fn write(channel: platform.PageChannel, head: []const u8, body: []const u8) bool {
        const said = platform.pageChannelWrite(channel, .from(head), .from(body), true) catch return false;
        return said == head.len + body.len;
    }

    fn readAll(channel: platform.PageChannel, buffer: []u8) bool {
        var have: usize = 0;
        while (have < buffer.len) {
            const got = platform.pageChannelRead(channel, buffer[have..]) catch return false;
            if (got == 0) return false;
            have += got;
        }
        return true;
    }
};

/// What a page may do that its process says to the browser's: each by itself, so that one without an answer holds up no other.
const everything =
    \\<!doctype html><title>page</title><iframe src=/frame></iframe><script>
    \\const all = {
    \\  cookies() { document.cookie = 'a=1'; document.cookie = 'b=2; max-age=100'; return document.cookie },
    \\  async store() { return (await cookieStore.getAll()).length },
    \\  local() { for (let i = 0; i < 5; i++) localStorage.setItem('k' + i, 'v'.repeat(i * 100)); localStorage.removeItem('k1'); return localStorage.length },
    \\  session() { sessionStorage.x = 1 },
    \\  database() { const open = indexedDB.open('d', 2); open.onupgradeneeded = () => { const store = open.result.createObjectStore('s', { keyPath: 'id' }); store.createIndex('i', 'n') };
    \\    open.onsuccess = () => { const t = open.result.transaction('s', 'readwrite'), s = t.objectStore('s'); for (let i = 0; i < 5; i++) s.put({ id: i, n: i % 2, blob: new Blob(['x' + i]) }); s.index('i').getAll(1);
    \\      t.oncomplete = () => { const c = open.result.transaction('s').objectStore('s').openCursor(); c.onsuccess = () => c.result ? c.result.continue() : open.result.close() } } },
    \\  async caches() { const cache = await caches.open('c'); await cache.put('/kept', new Response('kept')); await (await cache.match('/kept')).text(); await cache.keys(); await caches.delete('c') },
    \\  channel() { const one = new BroadcastChannel('b'), two = new BroadcastChannel('b'); two.onmessage = () => two.close(); one.postMessage({ said: [1, 2, 3] }) },
    \\  locks() { navigator.locks.request('l', async () => { await navigator.locks.query() }); navigator.locks.request('l', { mode: 'shared' }, () => 1) },
    \\  blobs() { const url = URL.createObjectURL(new Blob(['blob'.repeat(100)])); fetch(url).then((r) => r.text()).then(() => URL.revokeObjectURL(url)) },
    \\  async net() { await (await fetch('/data?' + Math.random())).text(); fetch('/data', { method: 'POST', body: 'b'.repeat(1000) }); new Image().src = '/none.png'; navigator.sendBeacon('/data', 'x') },
    \\  xhr() { const x = new XMLHttpRequest(); x.open('GET', '/data', false); x.send(); return x.responseText },
    \\  worker() { const w = new Worker('/worker.js'); w.onmessage = () => w.terminate(); w.postMessage('go') },
    \\  shared() { const w = new SharedWorker('/shared.js'); const c = new MessageChannel(); w.port.onmessage = () => 1; w.port.postMessage('a', [c.port2]); c.port1.onmessage = () => c.port1.close(); c.port1.postMessage('b') },
    \\  async permissions() { await navigator.permissions.query({ name: 'geolocation' }); Notification.requestPermission() },
    \\  popup() { const w = window.open('/frame', 'popup'); if (w) { w.postMessage('hello', '*'); setTimeout(() => w.close(), 20) } },
    \\  save() { const a = document.createElement('a'); a.href = '/file'; a.download = 'file'; a.click() },
    \\  history() { history.pushState({}, '', '#' + Math.random()); console.log('a line', { of: 'log' }) },
    \\};
    \\window.go = () => { for (const name in all) try { Promise.resolve(all[name]()).catch(() => {}) } catch {} return 'gone' }; go(); setInterval(go, 60);
    \\</script>
;

const site_pages = [_]events.Page{
    .{ "/page", everything, "" },
    .{ "/honest", "<!doctype html><title>honest</title>", "" },
    .{ "/frame", "<!doctype html><title>frame</title><script>document.cookie = 'f=1'; onmessage = (e) => e.source?.postMessage('back', '*')</script>", "" },
    .{ "/data", "some data", "Content-Type: text/plain\r\nSet-Cookie: s=1\r\nCache-Control: max-age=60\r\n" },
    .{ "/file", "a file", "Content-Type: application/octet-stream\r\nContent-Disposition: attachment\r\n" },
    .{ "/worker.js", "onmessage = async () => { await (await fetch('/data')).text(); postMessage(1) }", "Content-Type: text/javascript\r\n" },
    .{ "/shared.js", "onconnect = (e) => { const port = e.ports[0]; port.onmessage = (m) => { port.postMessage('c'); m.ports[0]?.postMessage('d') } }", "Content-Type: text/javascript\r\n" },
};

/// A browser whose first page's process lies, for as long as it says anything, and then what is left of it.
fn withLies(seed: u64) !void {
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &site_pages);
    defer site.stop();

    const process = try platform.startPageProcess(&.{ .arguments = .from(&.{platform.Str.from("--type=page")}) });
    const pair = try platform.newPageChannelPair();
    var prng: std.Random.DefaultPrng = .init(seed);
    var liar: Liar = .{ .page = process.channel, .browser = pair[1], .honest = prng.random().uintLessThan(u32, 200), .one_in = prng.random().intRangeAtMost(u32, 3, 60), .prng = prng };
    defer liar.join();
    errdefer std.debug.print("seed {d}: {d} messages, {d} lies, the last: {s}\n", .{ seed, liar.passed.load(.monotonic), liar.lies, std.mem.sliceTo(&liar.told, 0) });
    try liar.start();

    const profile = try browser.Profile.create(allocator, .{ .watches_memory = false });
    defer profile.release();
    const server = try devtools.Server.start(allocator, .{ .port = 0, .page_processes = .{ .started = .{ .id = process.id, .channel = pair[0] } }, .default_profile = profile, .renderer_limit = 8 });
    defer server.stop();
    var path_buffer: [96]u8 = undefined;
    const client = try cdp.Client.openWebSocket(allocator, server.port, try std.fmt.bufPrint(&path_buffer, "/devtools/browser/{s}", .{server.browser_id.slice()}), null);
    defer client.close();

    // Its client asks for much, and waits for none of the answers: they may never come.
    const listed = try client.call("Target.getTargets", "{}", "");
    defer listed.deinit();
    const target = cdp.stringAt(cdp.at(listed.value, "result.targetInfos").?.array.items[0], "targetId").?;
    var params: [160]u8 = undefined;
    const attached = try client.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target}), "");
    defer attached.deinit();
    const session = cdp.stringAt(attached.value, "result.sessionId").?;
    var url: [96]u8 = undefined;
    const there = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}", .{site.listener.port()});
    var id: i64 = 100000;
    for ([_][]const u8{
        "\"Page.enable\",\"params\":{}",
        "\"Runtime.enable\",\"params\":{}",
        "\"Network.enable\",\"params\":{}",
        "\"Target.setAutoAttach\",\"params\":{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}",
        "\"DOM.getDocument\",\"params\":{\"depth\":-1}",
    }) |command| try post(client, &id, command, session);
    var go: [200]u8 = undefined;
    try post(client, &id, try std.fmt.bufPrint(&go, "\"Page.navigate\",\"params\":{{\"url\":\"{s}/page\"}}", .{there}), session);
    // Until it said enough, or a lie ended it. (Or never: a page may wait for what was not said.)
    for (0..400) |round| {
        if (liar.is_over.load(.acquire) or liar.passed.load(.acquire) >= liar.honest + 400) break;
        const answered = try client.call("Browser.getVersion", "{}", "");
        answered.deinit();
        std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
        if (round % 20 == 10) try post(client, &id, "\"Runtime.evaluate\",\"params\":{\"expression\":\"go()\"}", session);
        if (round % 50 == 40) try post(client, &id, "\"Page.reload\",\"params\":{}", session);
    }

    // Another page of the same site has all that it had to begin with.
    const made = try client.call("Target.createTarget", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}/honest\"}}", .{there}), "");
    defer made.deinit();
    const honest = cdp.stringAt(made.value, "result.targetId") orelse return error.NoTab;
    const own = try client.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{honest}), "");
    defer own.deinit();
    const works = "{\"awaitPromise\":true,\"returnByValue\":true,\"expression\":\"(async () => { while (document.readyState !== 'complete' || location.pathname !== '/honest') await new Promise((r) => setTimeout(r, 1));" ++
        " document.cookie = 'honest=1'; localStorage.honest = 'yes'; const cache = await caches.open('honest'); await cache.put('/honest', new Response('kept')); const open = indexedDB.open('honest', 1);" ++
        " open.onupgradeneeded = () => open.result.createObjectStore('s'); await new Promise((r, e) => { open.onsuccess = r; open.onerror = e }); await navigator.locks.request('honest', () => 1);" ++
        " return [document.cookie.includes('honest=1'), localStorage.honest, await (await cache.match('/honest')).text(), open.result.version, await (await fetch('/data')).text()].join() })()\"}";
    const answer = try client.call("Runtime.evaluate", works, cdp.stringAt(own.value, "result.sessionId").?);
    defer answer.deinit();
    try testing.expectEqualStrings("true,yes,kept,1,some data", cdp.stringAt(answer.value, "result.result.value") orelse "");
    // The tab of the one that lied can be closed.
    const closed = try client.call("Target.closeTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\"}}", .{target}), "");
    closed.deinit();
}

fn post(client: *cdp.Client, id: *i64, command: []const u8, session: []const u8) !void {
    id.* += 1;
    var text: [600]u8 = undefined;
    try client.sendText(try std.fmt.bufPrint(&text, "{{\"id\":{d},\"method\":{s},\"sessionId\":\"{s}\"}}", .{ id.*, command, session }));
}

test "a page's process that lies takes nothing with it: the browser, its client and the next page of the same site go on" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    for (0..6) |i| try withLies(@as(u64, testing.random_seed) *% 1000 +% i);
}
