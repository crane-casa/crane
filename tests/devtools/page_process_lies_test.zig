//! A page's process is not trusted (GitHub #691, docs/research/a-process-for-each-page.md, "It is not trusted"): whatever it
//! says, the browser, its other pages and its clients go on. Here a real page's process does what a site has it do, and what it
//! says to the browser passes through somebody who lies: he changes a message, cuts it, says it twice, not at all, or to another
//! service. The first lie that no such process says ends the channel; many can be true of some page, and the browser believes
//! them of this one.
//!
//! What he does follows from the run's seed, so a run that fails is made again with `--launch-seed`.
//!
//! He stands before the process of a site's workers too, which every page of the site speaks to, and which speaks to each of them.
//!
//! A second one says one false thing alone, in the place of a true one, and it is of what is not that page's (`Claim`): another
//! page's tab, another target's name, an answer that somebody else was asked for.

const std = @import("std");
const testing = std.testing;
const browser = @import("browser");
const devtools = @import("devtools");
const platform = @import("platform");
const ipc = @import("ipc");
const give_up = @import("give_up");
const page_ways = @import("page_ways.zig");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");

const messages = devtools.renderer_messages;
const Said = std.ArrayListUnmanaged(messages.ToBrowser);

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
    /// The last lies, for a test that fails.
    told: [most_told][160]u8 = @splat(@splat(0)),
    lies: u32 = 0,
    /// All that he is not honest about, once it is set.
    claims: std.atomic.Value(?*const Claimed) = .init(null),
    hearing: ?std.Thread = null,
    speaking: ?std.Thread = null,

    const most_told = 24;

    /// By chance, as `seed` has it. Null: he is honest but for his claim (`claims`).
    fn of(page: platform.PageChannel, to_browser: platform.PageChannel, seed: ?u64) Liar {
        var prng: std.Random.DefaultPrng = .init(seed orelse 0);
        const honest = if (seed == null) std.math.maxInt(u32) else prng.random().uintLessThan(u32, 200);
        return .{ .page = page, .browser = to_browser, .honest = honest, .one_in = prng.random().intRangeAtMost(u32, 3, 60), .prng = prng };
    }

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
            if (self.claims.load(.acquire)) |claimed| if (header.service == @backingInt(ipc.Service.devtools)) {
                if (!(self.claim(arena.allocator(), claimed, header, payload.items) catch return)) return;
                continue;
            };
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

    fn claim(self: *Liar, arena: std.mem.Allocator, claimed: *const Claimed, header: Header, payload: []const u8) !bool {
        var said: Said = .empty;
        try claimed.say(arena, try ipc.wire.decode(payload, arena, messages.ToBrowser), &said);
        for (said.items) |one| {
            const bytes = try ipc.wire.encode(arena, messages.ToBrowser, one);
            var own = header;
            own.length = @intCast(bytes.len);
            if (!write(self.browser, std.mem.asBytes(&own), bytes)) return false;
        }
        return true;
    }

    /// How often the message is said then.
    fn lie(self: *Liar, arena: std.mem.Allocator, header: *Header, payload: *std.ArrayListUnmanaged(u8), earlier: []const u8) !u32 {
        const random = self.prng.random();
        const length = payload.items.len;
        const Lie = enum { a_byte, a_number, shorter, longer, twice, not_at_all, to_another, another_kind, another_call, an_earlier_one, made_up, nonsense };
        const kind = random.enumValue(Lie);
        const told = &self.told[self.lies % most_told];
        self.lies += 1;
        told.* = @splat(0);
        _ = std.fmt.bufPrint(told, "{t} in message {d}: service {d}, kind {d}, call {d}, {d} bytes", .{ kind, self.passed.load(.monotonic), header.service, header.kind, header.call, length }) catch {};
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
                if (random.boolean()) header.service = random.uintLessThan(u16, ipc.Service.count);
                payload.clearRetainingCapacity();
                try payload.appendSlice(arena, &.{ random.uintAtMost(u8, 40), 0 });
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
    \\  session() { for (let i = 0; i < 5; i++) sessionStorage.setItem('s' + i, 'v'.repeat(i * 100)); sessionStorage.removeItem('s1'); if (Math.random() < 0.2) sessionStorage.clear(); return sessionStorage.length },
    \\  database() { const open = indexedDB.open('d', 2); open.onupgradeneeded = () => { const store = open.result.createObjectStore('s', { keyPath: 'id' }); store.createIndex('i', 'n') };
    \\    open.onsuccess = () => { const t = open.result.transaction('s', 'readwrite'), s = t.objectStore('s'); for (let i = 0; i < 5; i++) s.put({ id: i, n: i % 2, blob: new Blob(['x' + i]) }); s.index('i').getAll(1);
    \\      t.oncomplete = () => { const c = open.result.transaction('s').objectStore('s').openCursor(); c.onsuccess = () => c.result ? c.result.continue() : open.result.close() } } },
    \\  async caches() { const cache = await caches.open('c'); await cache.put('/kept', new Response('kept')); await (await cache.match('/kept')).text(); await cache.keys(); await caches.delete('c') },
    \\  channel() { const one = new BroadcastChannel('b'), two = new BroadcastChannel('b'); two.onmessage = () => two.close(); one.postMessage({ said: [1, 2, 3] }) },
    \\  locks() { navigator.locks.request('l', async () => { await navigator.locks.query() }); navigator.locks.request('l', { mode: 'shared' }, () => 1) },
    \\  blobs() { const url = URL.createObjectURL(new Blob(['blob'.repeat(100)])); fetch(url).then((r) => r.text()).then(() => URL.revokeObjectURL(url)) },
    \\  async net() { await (await fetch('/data?' + Math.random())).text(); fetch('/data', { method: 'POST', body: 'b'.repeat(1000) }); new Image().src = '/none.png'; navigator.sendBeacon('/data', 'x') },
    \\  last() { fetch(location.origin.replace('127.0.0.1', 'localhost') + '/data', { method: 'POST', keepalive: true, headers: { 'X-Own': '1' } }).catch(() => 1);
    \\    const back = new AbortController(); for (const init of [{}, { activateAfter: 30 }, { signal: back.signal }]) fetchLater('/data', init); back.abort() },
    \\  xhr() { const x = new XMLHttpRequest(); x.open('GET', '/data', false); x.send(); return x.responseText },
    \\  worker() { const w = new Worker('/worker.js'); w.onmessage = () => w.terminate(); w.postMessage('go') },
    \\  shared() { const w = new SharedWorker('/shared.js'); const c = new MessageChannel(); w.port.onmessage = () => 1; w.port.postMessage('a', [c.port2]); c.port1.onmessage = () => c.port1.close(); c.port1.postMessage('b') },
    \\  async serviceWorker() { const all = navigator.serviceWorker, one = await all.register('/sw.js'); all.onmessage = () => 1; await all.ready; await (await fetch('/by-worker')).text(); fetch('/by-worker', { method: 'POST', body: 'b'.repeat(1000) });
    \\    all.controller?.postMessage('hello'); one.update().catch(() => {}); await all.getRegistrations(); if (Math.random() < 0.1) one.unregister() },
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
    .{ "/sw.js", "oninstall = () => skipWaiting(); onactivate = (e) => e.waitUntil(clients.claim()); onfetch = (e) => { if (e.request.url.includes('/by-worker')) e.respondWith(new Response('worker')) }; onmessage = async (e) => { e.source.postMessage('back'); for (const one of await clients.matchAll({ includeUncontrolled: true })) one.postMessage('all') }", "Content-Type: text/javascript\r\n" },
    .{ "/shared.js", "onconnect = (e) => { const port = e.ports[0]; port.onmessage = (m) => { port.postMessage('c'); m.ports[0]?.postMessage('d') } }", "Content-Type: text/javascript\r\n" },
};

/// A browser one of whose processes speaks through somebody who lies, and a client of it.
const Fixture = struct {
    site: *events.Site,
    /// Whose word he changes: that of the first page's process, or of the first one that starts once `waits` is set.
    who: enum { page, workers },
    waits: std.atomic.Value(bool) = .init(false),
    /// `liar` is there.
    stands: std.atomic.Value(bool) = .init(false),
    seed: ?u64,
    liar: Liar,
    profile: *browser.Profile,
    server: *devtools.Server,
    client: *cdp.Client,
    target: [32]u8,
    session: [32]u8,

    fn start(self: *Fixture, who: @FieldType(Fixture, "who"), seed: ?u64) !void {
        const allocator = testing.allocator;
        self.* = .{ .who = who, .seed = seed, .site = undefined, .liar = undefined, .profile = undefined, .server = undefined, .client = undefined, .target = undefined, .session = undefined };
        self.site = try events.Site.start(allocator, &site_pages);
        errdefer self.site.stop();
        errdefer if (self.stands.load(.acquire)) self.liar.join();
        var program: devtools.remote_renderer.Program = .{ .between = .{ .context = self, .stand = stand } };
        if (who == .page) {
            self.waits.store(true, .release);
            program.started = stand(self, try platform.startPageProcess(&.{ .arguments = .from(&.{platform.Str.from("--type=page")}) }));
        }
        self.profile = try browser.Profile.create(allocator, .{ .watches_memory = false });
        errdefer self.profile.release();
        self.server = try devtools.Server.start(allocator, page_ways.patient(.{ .port = 0, .page_processes = program, .default_profile = self.profile, .renderer_limit = 8 }));
        errdefer self.server.stop();
        var path: [96]u8 = undefined;
        self.client = try cdp.Client.openWebSocket(allocator, self.server.port, try std.fmt.bufPrint(&path, "/devtools/browser/{s}", .{self.server.browser_id.slice()}), null);
        errdefer self.client.close();
        const listed = try self.client.call("Target.getTargets", "{}", "");
        defer listed.deinit();
        self.target = cdp.stringAt(cdp.at(listed.value, "result.targetInfos").?.array.items[0], "targetId").?[0..32].*;
        self.session = try self.attach(&self.target);
    }

    /// (`Program.Between`.)
    fn stand(context: *anyopaque, process: platform.PageProcess) platform.PageProcess {
        const self: *Fixture = @ptrCast(@alignCast(context));
        if (!self.waits.swap(false, .acq_rel)) return process;
        const pair = platform.newPageChannelPair() catch return process;
        self.liar = .of(process.channel, pair[1], self.seed);
        self.liar.start() catch @panic("no thread for the liar");
        self.stands.store(true, .release);
        var its = process;
        its.channel = pair[0];
        return its;
    }

    fn attach(self: *Fixture, target: []const u8) ![32]u8 {
        var params: [160]u8 = undefined;
        const attached = try self.client.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target}), "");
        defer attached.deinit();
        return (cdp.stringAt(attached.value, "result.sessionId") orelse return error.NotAttached)[0..32].*;
    }

    fn stop(self: *Fixture) void {
        self.client.close();
        self.server.stop();
        self.profile.release();
        if (self.stands.load(.acquire)) self.liar.join();
        self.site.stop();
    }
};

/// A browser that answers no more is a test that fails and says what it waited for, not one that is ended from outside without a word.
const Watch = struct {
    /// What the test waits for.
    doing: std.atomic.Value([*:0]const u8) = .init("a browser"),
    /// There as long as its client may be asked for something.
    fixture: std.atomic.Value(?*Fixture) = .init(null),
    is_over: std.atomic.Value(bool) = .init(false),
    thread: std.Thread = undefined,

    fn start(self: *Watch) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn stop(self: *Watch) void {
        self.is_over.store(true, .release);
        self.thread.join();
    }

    fn run(self: *Watch) void {
        const waiting: give_up.Deadline = .default();
        while (!self.is_over.load(.acquire)) {
            if (!waiting.on(std.mem.span(self.doing.load(.acquire)))) {
                const fixture = self.fixture.load(.acquire) orelse return;
                say(fixture) catch |err| std.debug.print("  and no more is known: {t}\n", .{err});
                // The test's own client hears no more, and it ends.
                return fixture.client.transport.socket.shutdown(testing.io, .both) catch {};
            }
            std.Io.sleep(testing.io, .fromMilliseconds(20), .awake) catch {};
        }
    }

    /// What another client hears of its pages.
    fn say(fixture: *Fixture) !void {
        const allocator = std.heap.page_allocator;
        std.debug.print("  requests that the site has not answered: {d}\n", .{fixture.site.active.load(.acquire)});
        var path: [96]u8 = undefined;
        const client = try cdp.Client.openWebSocket(allocator, fixture.server.port, try std.fmt.bufPrint(&path, "/devtools/browser/{s}", .{fixture.server.browser_id.slice()}), null);
        defer client.close();
        const listed = try client.call("Target.getTargets", "{}", "");
        defer listed.deinit();
        for (cdp.at(listed.value, "result.targetInfos").?.array.items) |info| {
            const target = cdp.stringAt(info, "targetId").?;
            std.debug.print("  {s} {s} {s}\n", .{ cdp.stringAt(info, "type").?, target, cdp.stringAt(info, "url").? });
            if (!std.mem.eql(u8, cdp.stringAt(info, "type").?, "page") or std.mem.eql(u8, target, &fixture.target)) continue;
            var params: [160]u8 = undefined;
            const attached = try client.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target}), "");
            defer attached.deinit();
            const there = try client.call("Runtime.evaluate", "{\"expression\":\"[document.readyState, location.href, window.at].join(' ')\"}", cdp.stringAt(attached.value, "result.sessionId") orelse continue);
            defer there.deinit();
            std.debug.print("    {s}\n", .{cdp.stringAt(there.value, "result.result.value") orelse "it says nothing"});
        }
    }
};

/// A browser one of whose processes lies, for as long as it says anything, and then what is left of it.
fn withLies(who: @FieldType(Fixture, "who"), seed: u64) !void {
    var watch: Watch = .{};
    try watch.start();
    defer watch.stop();
    var fixture: Fixture = undefined;
    try fixture.start(who, seed);
    defer {
        watch.fixture.store(null, .release);
        watch.doing.store("the end of the browser", .release);
        fixture.stop();
    }
    watch.fixture.store(&fixture, .release);
    const liar = &fixture.liar;
    errdefer if (fixture.stands.load(.acquire)) {
        std.debug.print("{t}, seed {d}: {d} messages, honest for {d}, {d} lies, one in {d}, the last of them:\n", .{ who, seed, liar.passed.load(.monotonic), liar.honest, liar.lies, liar.one_in });
        for (0..@min(liar.lies, Liar.most_told)) |back| std.debug.print("  {s}\n", .{std.mem.sliceTo(&liar.told[(liar.lies - 1 - back) % Liar.most_told], 0)});
    };
    // The first process from here on is that of the site's workers.
    if (who == .workers) fixture.waits.store(true, .release);
    const client = fixture.client;
    const site = fixture.site;
    const target = &fixture.target;
    const session = &fixture.session;
    var params: [160]u8 = undefined;

    // Its client asks for much, and waits for none of the answers: they may never come.
    var url: [96]u8 = undefined;
    const there = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}", .{site.listener.port()});
    var id: i64 = 100000;
    // It asks before the tab is there, as it comes, or behind it: what the process says then has another order, and a
    // navigation that it did not live to answer is carried out by the next one.
    std.Io.sleep(testing.io, .fromMilliseconds(@intCast(seed *% 7919 % 90)), .awake) catch {};
    for ([_][]const u8{
        "\"Page.enable\",\"params\":{}",
        "\"Runtime.enable\",\"params\":{}",
        "\"Network.enable\",\"params\":{}",
        "\"Target.setAutoAttach\",\"params\":{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}",
        "\"DOM.getDocument\",\"params\":{\"depth\":-1}",
    }) |command| try post(client, &id, command, session);
    var go: [200]u8 = undefined;
    try post(client, &id, try std.fmt.bufPrint(&go, "\"Page.navigate\",\"params\":{{\"url\":\"{s}/page\"}}", .{there}), session);
    watch.doing.store("the browser's version", .release);
    // Until it said enough, or a lie ended it.
    // counted wait: its client asks for more in each round, and a page that waits for what was not said never says enough.
    for (0..400) |round| {
        if (fixture.stands.load(.acquire) and (liar.is_over.load(.acquire) or liar.passed.load(.acquire) >= liar.honest + 400)) break;
        const answered = try client.call("Browser.getVersion", "{}", "");
        answered.deinit();
        std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
        if (round % 20 == 10) try post(client, &id, "\"Runtime.evaluate\",\"params\":{\"expression\":\"go()\"}", session);
        if (round % 10 == 5) try post(client, &id, if (round % 20 == 5) "\"Emulation.setTimezoneOverride\",\"params\":{\"timezoneId\":\"Asia/Tokyo\"}" else "\"Emulation.setLocaleOverride\",\"params\":{\"locale\":\"de-DE\"}", session);
        if (round % 50 == 40) try post(client, &id, "\"Page.reload\",\"params\":{}", session);
    }

    if (who == .workers) {
        // It goes, and whatever waited for a word of it hears so: the page that asked it for so much answers its client.
        if (!fixture.stands.load(.acquire)) return error.NoWorkers;
        liar.end();
        watch.doing.store("the page whose site's workers have gone", .release);
        const still = try client.call("Runtime.evaluate", "{\"expression\":\"'still ' + 'here'\"}", session);
        defer still.deinit();
        try testing.expectEqualStrings("still here", cdp.stringAt(still.value, "result.result.value") orelse "");
        (try client.call("Target.closeTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\"}}", .{target}), "")).deinit();
    }

    watch.doing.store("a new tab", .release);
    // Another page of the same site has all that it had to begin with.
    const made = try client.call("Target.createTarget", "{\"url\":\"about:blank\"}", "");
    defer made.deinit();
    const honest = cdp.stringAt(made.value, "result.targetId") orelse return error.NoTab;
    const own = try fixture.attach(honest);
    watch.doing.store("another page of the site", .release);
    const waiting: give_up.Deadline = .default();
    while (true) {
        const went = try client.call("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}/honest\"}}", .{there}), &own);
        defer went.deinit();
        // (What the workers' process was to answer as it went has failed.)
        if (cdp.stringAt(went.value, "result.errorText") == null) break;
        if (!waiting.on("another page of the site")) return error.NoPage;
    }
    watch.doing.store("what another page of the site does", .release);
    // (`at`: for a test that fails.)
    const works = "{\"awaitPromise\":true,\"returnByValue\":true,\"expression\":\"(async () => { while (document.readyState !== 'complete' || location.pathname !== '/honest') await new Promise((r) => setTimeout(r, 1));" ++
        " window.at = 'cookies'; document.cookie = 'honest=1'; at = 'localStorage'; localStorage.honest = 'yes'; at = 'caches'; const cache = await caches.open('honest'); await cache.put('/honest', new Response('kept'));" ++
        " at = 'indexedDB'; const open = indexedDB.open('honest', 1); open.onupgradeneeded = () => open.result.createObjectStore('s'); await new Promise((r, e) => { open.onsuccess = r; open.onerror = e });" ++
        " at = 'locks'; await navigator.locks.request('honest', () => 1); at = 'the cache again'; const kept = await (await cache.match('/honest')).text(); at = 'fetch'; const data = await (await fetch('/data')).text();" ++
        " return [document.cookie.includes('honest=1'), localStorage.honest, kept, open.result.version, data].join() })()\"}";
    const answer = try client.call("Runtime.evaluate", works, &own);
    defer answer.deinit();
    try testing.expectEqualStrings("true,yes,kept,1,some data", cdp.stringAt(answer.value, "result.result.value") orelse "");
    if (who == .workers) {
        watch.doing.store("its workers", .release);
        // And workers. (One that it asked for as that process went could not start.)
        const has_workers = try client.call("Runtime.evaluate", "{\"awaitPromise\":true,\"returnByValue\":true,\"expression\":\"(async () => { const shared = await new Promise(function ask(r) { const w = new SharedWorker('/shared.js');" ++
            " w.onerror = () => ask(r); w.port.onmessage = (e) => r(e.data); w.port.postMessage('a') }); const all = navigator.serviceWorker, heard = new Promise((r) => { all.onmessage = (e) => r(e.data) });" ++
            " await all.register('/sw.js'); (await all.ready).active.postMessage('hello'); return [shared, await heard].join() })()\"}", &own);
        defer has_workers.deinit();
        try testing.expectEqualStrings("c,back", cdp.stringAt(has_workers.value, "result.result.value") orelse "");
        return;
    }
    watch.doing.store("the end of the tab that lied", .release);
    // The tab of the one that lied can be closed.
    const closed = try client.call("Target.closeTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\"}}", .{target}), "");
    closed.deinit();
}

fn post(client: *cdp.Client, id: *i64, command: []const u8, session: []const u8) !void {
    id.* += 1;
    var text: [600]u8 = undefined;
    try client.sendText(try std.fmt.bufPrint(&text, "{{\"id\":{d},\"method\":{s},\"sessionId\":\"{s}\"}}", .{ id.*, command, session }));
}

/// One false thing, which is said in the place of a true one: of what is not that page's.
const Claim = enum {
    /// A popup with a number that the process was not given; and one whose opener is the other page.
    a_tab_of_nobodys,
    the_other_page_opened_it,
    /// The history, and the window, of a tab that it has not.
    the_history_of_no_tab,
    the_window_of_no_tab,
    /// A worker whose target has the name of the other page's.
    a_worker_by_the_others_name,
    /// In the browser's own session: an answer to a command that it was not asked, an event where it was asked for an answer,
    /// and an event of the browser's, where it tells of a request that this session holds.
    an_answer_to_another_command,
    an_event_for_an_answer,
    an_event_for_a_request,
    /// There, that a request went with its worker, which is none that this process held.
    a_request_of_nobodys,
    /// That the other page asked for a script: only a shared worker's process says such a thing, of the page that made one.
    the_other_page_asks,
    /// In its own: what the browser's process alone tells of.
    an_event_of_the_browsers,
    /// In its own, an answer once more, and one that nobody asked for. (Both may be on their way when somebody else has
    /// answered. They are heard by nobody, and it goes on.)
    answers_to_nothing,
};

const Claimed = struct {
    claim: Claim,
    /// The target of a page in another process.
    other: [32]u8,

    /// The number of the command that the page's process answers in the browser's own session.
    const asked = 7001;
    const nobody: [32]u8 = @splat('0');
    const forged = "{\"method\":\"Target.targetDestroyed\",\"params\":{\"targetId\":\"" ++ nobody ++ "\"}";

    fn say(self: *const Claimed, arena: std.mem.Allocator, its: messages.ToBrowser, said: *Said) !void {
        var one = its;
        const is_answer = its == .said and std.mem.startsWith(u8, its.said.message, "{\"id\":");
        const its_window = is_answer and std.mem.startsWith(u8, its.said.message, std.fmt.comptimePrint("{{\"id\":{d},", .{asked}));
        switch (self.claim) {
            .a_tab_of_nobodys => if (its == .tab_created) {
                one.tab_created.tab += 7 * messages.own_ids;
            },
            .the_other_page_opened_it => if (its == .tab_created) {
                const number = devtools.ids.parseFrameId(&self.other).?.navigable_id;
                one.tab_created.opened_by = .{ .tab = number, .navigable = number };
            },
            .the_history_of_no_tab => if (its == .history) {
                one.history.tab += 1000;
            },
            .the_window_of_no_tab => if (its == .history) {
                try said.append(arena, .{ .window = .{ .tab = its.history.tab + 1000, .bounds = .{ .rect = .{ .width = 1, .height = 1 }, .state = .normal } } });
            },
            .a_worker_by_the_others_name => if (its == .worker_created) {
                one.worker_created.target_id = self.other;
            },
            .an_answer_to_another_command => if (its_window) {
                one.said.message = std.fmt.comptimePrint("{{\"id\":{d},\"result\":{{}}}}", .{asked + 1});
            },
            .an_event_for_an_answer => if (its_window) {
                one.said.message = forged ++ "}";
            },
            .an_event_for_a_request => if (its == .paused) {
                one = .{ .said = .{ .line = its.paused.line, .message = forged ++ "}" } };
            },
            .a_request_of_nobodys => if (its == .paused) {
                try said.append(arena, .{ .aborted = .{ .line = its.paused.line, .job = 1 } });
            },
            .the_other_page_asks => if (its == .worker_created) {
                const page = devtools.ids.parseFrameId(&self.other).?;
                const own = devtools.ids.fresh(devtools.ids.Token.parse(&its.worker_created.target_id).?.high(), 1);
                const params = try std.fmt.allocPrint(arena, "{{\"requestId\":\"{s}\",\"frameId\":\"{s}\",\"documentURL\":\"{s}\"}}", .{ own.slice(), &self.other, &nobody });
                try said.append(arena, .{ .page_hears = .{ .page = .{ .tab = page.navigable_id, .frame_token = page.browser_token }, .event = .request_will_be_sent, .params = params } });
            },
            .an_event_of_the_browsers => if (is_answer and std.mem.endsWith(u8, its.said.message, "\"}")) {
                // (Its last member is the session.)
                const tail = its.said.message[std.mem.lastIndexOf(u8, its.said.message, ",\"sessionId\"").?..];
                one.said.message = try std.mem.concat(arena, u8, &.{ forged, tail });
            },
            .answers_to_nothing => if (is_answer) {
                const rest = its.said.message[std.mem.indexOfScalar(u8, its.said.message, ',').?..];
                try said.append(arena, its);
                one.said.message = try std.mem.concat(arena, u8, &.{ std.fmt.comptimePrint("{{\"id\":{d}", .{asked}), rest });
                try said.append(arena, its);
            },
        }
        try said.append(arena, one);
    }
};

/// Its page does the one thing that he lies about: the browser ends its process, or does not hear it, and neither the client nor
/// the other page sees anything of it.
fn withClaim(claim: Claim) !void {
    var fixture: Fixture = undefined;
    try fixture.start(.page, null);
    defer fixture.stop();
    errdefer std.debug.print("{t}\n", .{claim});
    const client = fixture.client;
    var params: [200]u8 = undefined;
    const made = try client.call("Target.createTarget", try std.fmt.bufPrint(&params, "{{\"url\":\"http://127.0.0.1:{d}/honest\"}}", .{fixture.site.listener.port()}), "");
    defer made.deinit();
    const claimed: Claimed = .{ .claim = claim, .other = cdp.stringAt(made.value, "result.targetId").?[0..32].* };
    fixture.liar.claims.store(&claimed, .release);

    var id: i64 = 8000;
    const go = switch (claim) {
        .a_tab_of_nobodys, .the_other_page_opened_it => "\"Runtime.evaluate\",\"params\":{\"expression\":\"window.open('about:blank'), 1\"}",
        .the_history_of_no_tab, .the_window_of_no_tab => "\"Runtime.evaluate\",\"params\":{\"expression\":\"history.pushState(1, ''), 1\"}",
        .a_worker_by_the_others_name, .the_other_page_asks => "\"Runtime.evaluate\",\"params\":{\"expression\":\"new Worker(URL.createObjectURL(new Blob(['']))), 1\"}",
        .an_event_for_a_request, .a_request_of_nobodys => try std.fmt.bufPrint(&params, "\"Page.navigate\",\"params\":{{\"url\":\"http://127.0.0.1:{d}/frame\"}}", .{fixture.site.listener.port()}),
        .an_event_of_the_browsers, .answers_to_nothing => "\"Runtime.evaluate\",\"params\":{\"expression\":\"1\"}",
        .an_answer_to_another_command, .an_event_for_an_answer => "",
    };
    const holds = claim == .an_event_for_a_request or claim == .a_request_of_nobodys;
    if (holds) (try client.call("Fetch.enable", "{}", "")).deinit();
    var others: [32]u8 = undefined;
    if (claim == .the_other_page_asks) {
        others = try fixture.attach(&claimed.other);
        (try client.call("Network.enable", "{}", &others)).deinit();
        (try client.call("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", &fixture.session)).deinit();
    }
    if (claim == .the_other_page_opened_it) (try client.call("Target.setDiscoverTargets", "{\"discover\":true}", "")).deinit();
    if (go.len != 0) {
        try post(client, &id, go, &fixture.session);
    } else {
        var text: [160]u8 = undefined;
        try client.sendText(try std.fmt.bufPrint(&text, "{{\"id\":{d},\"method\":\"Browser.getWindowForTarget\",\"params\":{{\"targetId\":\"{s}\"}}}}", .{ Claimed.asked, fixture.target }));
    }
    switch (claim) {
        .the_other_page_opened_it => while (true) {
            const created = try client.waitEvent("Target.targetCreated");
            defer created.deinit();
            const info = cdp.at(created.value, "params.targetInfo").?;
            const target = cdp.stringAt(info, "targetId").?;
            if (std.mem.eql(u8, target, &fixture.target) or std.mem.eql(u8, target, &claimed.other)) continue;
            // It is there, and nobody is named as its opener.
            try testing.expect(cdp.at(info, "openerId") == null and cdp.at(info, "openerFrameId") == null);
            break;
        },
        // It is there, and the other page has asked for nothing.
        .the_other_page_asks => {
            (try client.waitEventOn("Target.attachedToTarget", &fixture.session)).deinit();
            (try client.call("Runtime.evaluate", "{\"expression\":\"1\"}", &others)).deinit();
        },
        .answers_to_nothing => {
            (try client.answerTo(id)).deinit();
            for (0..3) |_| (try client.call("Runtime.evaluate", "{\"expression\":\"1\"}", &fixture.session)).deinit();
            for (client.queued.items) |text| if (std.mem.startsWith(u8, text, "{\"id\":")) return error.AnswerToNothing;
        },
        else => (try client.waitEventOn("Inspector.targetCrashed", &fixture.session)).deinit(),
    }
    // What was asked of it in the browser's session has an answer all the same.
    if (go.len == 0) {
        const answer = try client.answerTo(Claimed.asked);
        defer answer.deinit();
        try testing.expectEqualStrings("Browser window not found", cdp.stringAt(answer.value, "error.message") orelse "");
        for (client.queued.items) |text| if (std.mem.startsWith(u8, text, "{\"id\":")) return error.AnswerToNothing;
    }
    for (client.queued.items) |text| if (std.mem.indexOf(u8, text, &Claimed.nobody) != null) return error.HeardIt;
    if (holds) (try client.call("Fetch.disable", "{}", "")).deinit();

    // The other page is still what its name stands for.
    const own = try fixture.attach(&claimed.other);
    const answer = try client.call("Runtime.evaluate", "{\"awaitPromise\":true,\"expression\":\"new Promise((r) => { const look = () => document.title ? r(document.title) : setTimeout(look, 1); look(); })\"}", &own);
    defer answer.deinit();
    try testing.expectEqualStrings("honest", cdp.stringAt(answer.value, "result.result.value") orelse "");
}

test "a page's process speaks for its own page alone: no other tab, target, session or command is named by it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    for (std.enums.values(Claim)) |claim| try withClaim(claim);
}

test "a page's process that lies takes nothing with it: the browser, its client and the next page of the same site go on" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    for (0..6) |i| try withLies(.page, @as(u64, testing.random_seed) *% 1000 +% i);
}

test "a process of a site's workers that lies takes no page of the site with it, and the next one has its workers" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    for (0..6) |i| try withLies(.workers, @as(u64, testing.random_seed) *% 1000 +% i);
}
