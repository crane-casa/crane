//! What a page or a client does over and over, thousands of times in the life of a browser that serves tools, leaves nothing behind that the system counts: no
//! thread and no open file (GitHub #1885, where a browser context left two of the one and three of the other).
//! Not here, since it does leave them: a WebSocket whose server does not answer when the page closes it (GitHub #1893).

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const process = @import("cmds1_process.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><p>text</p><input>", "" },
    .{ "/small", "<!doctype html><title>small</title>", "" },
    .{ "/worker.js", "self.oninstall = () => self.skipWaiting(); self.onactivate = e => e.waitUntil(self.clients.claim()); self.onmessage = e => postMessage(e.data);", "" },
    .{ "/socket", events.socket, "" },
};

const Thing = struct {
    name: []const u8,
    does: union(enum) {
        /// The page's own: an expression, awaited.
        page: []const u8,
        client: *const fn (page: Tab) anyerror!void,
    },
};

const things = [_]Thing{
    .{ .name = "a popup", .does = .{ .page = "new Promise(done => { const w = open('/small', '', 'popup'); w.onload = () => { w.close(); done() } })" } },
    .{ .name = "a frame", .does = .{ .page = "new Promise(done => { const f = document.createElement('iframe'); f.src = '/small'; f.onload = () => { f.remove(); done() }; document.body.append(f) })" } },
    .{ .name = "a worker", .does = .{ .page = "new Promise(done => { const w = new Worker('/worker.js'); w.onmessage = () => { w.terminate(); done() }; w.postMessage(1) })" } },
    .{ .name = "a shared worker", .does = .{ .page = "new Promise(done => { const w = new SharedWorker(URL.createObjectURL(new Blob(['onconnect = e => { e.ports[0].postMessage(1); close() }']))); w.port.onmessage = () => { w.port.close(); done() } })" } },
    .{ .name = "a service worker", .does = .{ .page = "navigator.serviceWorker.register('/worker.js').then(async r => { await navigator.serviceWorker.ready; await r.unregister() })" } },
    .{ .name = "a database", .does = .{ .page = "new Promise(done => { const r = indexedDB.open('d' + Math.random()); r.onupgradeneeded = () => r.result.createObjectStore('s').put('x', 1); r.onsuccess = () => { r.result.close(); indexedDB.deleteDatabase(r.result.name).onsuccess = done } })" } },
    .{ .name = "a cache", .does = .{ .page = "caches.open('c').then(c => c.put('/a', new Response('x'))).then(() => caches.delete('c'))" } },
    .{ .name = "a request", .does = .{ .page = "fetch('/small?' + Math.random()).then(r => r.text())" } },
    .{ .name = "an XMLHttpRequest", .does = .{ .page = "new Promise(done => { const x = new XMLHttpRequest; x.open('GET', '/small'); x.onload = done; x.send() })" } },
    .{ .name = "an EventSource", .does = .{ .page = "new Promise(done => { const s = new EventSource('/small'); s.onerror = () => { s.close(); done() } })" } },
    .{ .name = "a WebSocket", .does = .{ .page = "new Promise(done => { const s = new WebSocket(location.origin.replace('http', 'ws') + '/socket'); s.onclose = done; s.onmessage = () => s.close() })" } },
    .{ .name = "an object URL", .does = .{ .page = "(async () => { const u = URL.createObjectURL(new Blob(['x'.repeat(100000)])); await (await fetch(u)).text(); URL.revokeObjectURL(u) })()" } },
    .{ .name = "channels", .does = .{ .page = "new Promise(done => { const c = new MessageChannel, a = new BroadcastChannel('x'), b = new BroadcastChannel('x'); b.onmessage = () => c.port2.postMessage(1); c.port1.onmessage = () => { c.port1.close(); a.close(); b.close(); done() }; a.postMessage(1) })" } },
    .{ .name = "a stream", .does = .{ .page = "new Response(new Blob(['x'.repeat(50000)]).stream().pipeThrough(new CompressionStream('gzip'))).arrayBuffer()" } },
    .{ .name = "a lock", .does = .{ .page = "navigator.locks.request('l' + Math.random(), () => 1)" } },
    .{ .name = "a tab", .does = .{ .client = aTab } },
    .{ .name = "a session", .does = .{ .client = aSession } },
    .{ .name = "a page's end", .does = .{ .client = aReload } },
    .{ .name = "an intercepted request", .does = .{ .client = anInterception } },
    .{ .name = "a breakpoint", .does = .{ .client = aBreakpoint } },
    .{ .name = "a heap snapshot", .does = .{ .client = aHeapSnapshot } },
    .{ .name = "a profile", .does = .{ .client = aProfile } },
};

fn aTab(page: Tab) !void {
    const tab = try page.opened("/small", null);
    _ = try Tab.browser(page.fx).ok("Target.closeTarget", .{ .targetId = tab.target });
}

fn aSession(page: Tab) !void {
    const session = try page.another();
    for ([_][]const u8{ "Page.enable", "Runtime.enable", "Debugger.enable", "Network.enable", "DOM.enable", "CSS.enable", "Log.enable" }) |method| _ = try session.ok(method, .{});
    try session.detach();
}

fn aReload(page: Tab) !void {
    try page.go("/page");
}

fn anInterception(page: Tab) !void {
    const from = page.fx.rec.log.items.len;
    // Only this one: the page's icon may be under way.
    _ = try page.ok("Fetch.enable", .{ .patterns = &[_]struct { urlPattern: []const u8 }{.{ .urlPattern = "*/small" }} });
    const asked = try page.begin("fetch('/small').then(r => r.text())");
    const at = try page.hears("Fetch.requestPaused", from, &.{});
    _ = try page.ok("Fetch.continueRequest", .{ .requestId = cdp.stringAt(page.fx.rec.at(at), "params.requestId").? });
    _ = try page.end(asked);
    _ = try page.ok("Fetch.disable", .{});
}

fn aBreakpoint(page: Tab) !void {
    const from = page.fx.rec.log.items.len;
    _ = try page.ok("Debugger.enable", .{});
    const stands = try page.begin("debugger; 'goes on'");
    _ = try page.hears("Debugger.paused", from, &.{});
    _ = try page.tell("Debugger.resume", .{});
    _ = try page.end(stands);
    _ = try page.ok("Debugger.disable", .{});
}

fn aHeapSnapshot(page: Tab) !void {
    _ = try page.ok("HeapProfiler.takeHeapSnapshot", .{ .reportProgress = false });
}

fn aProfile(page: Tab) !void {
    for ([_][]const u8{ "Profiler.enable", "Profiler.start", "Profiler.stop", "Profiler.disable" }) |method| _ = try page.ok(method, .{});
}

fn once(page: Tab, thing: Thing) !void {
    switch (thing.does) {
        .page => |expression| _ = try page.says(expression),
        .client => |act| try act(page),
    }
}

/// How often each thing is done between the two counts, and how many threads or files more the later one may have: a thing that leaves one behind
/// leaves `times`. The process is never quite still: a connection of the test's site is counted before its thread runs, and the browser keeps
/// one open to a server or lets go of it.
const times = 10;
const unsteady = 4;

test "what a page or a client does over and over leaves no thread and no open file behind" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    for (things) |thing| {
        errdefer std.debug.print("{s}\n", .{thing.name});
        // What the process or the browser makes once, it makes with the first.
        for (0..3) |_| try once(page, thing);
        const threads = try process.threads(&fx) + unsteady;
        const files = process.files() + unsteady;
        for (0..times) |_| try once(page, thing);
        const waiting: give_up.Deadline = .default();
        while (try process.threads(&fx) > threads or process.files() > files) {
            waiting.check("what they left to end") catch |err| {
                std.debug.print("{d} threads and {d} files before, {d} and {d} after\n", .{ threads - unsteady, files - unsteady, try process.threads(&fx), process.files() });
                process.sayThreads();
                return err;
            };
            std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
        }
    }
}
