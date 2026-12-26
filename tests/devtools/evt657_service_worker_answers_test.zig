//! A client hears of what a service worker answers that it does, and of what (GitHub #1301): `Response.fromServiceWorker`, which
//! Playwright's `response.fromServiceWorker()` and Puppeteer's are made of, `serviceWorkerResponseSource` and the cache that an
//! answer was kept in; and the requests that the worker makes itself are of the types that Chrome gives them. Crane told of each as
//! of the network's.
//!
//! What Chrome 160.0.8195.19 tells is in wpt-results/lanes/evt657/clients/sw-told.txt.

const std = @import("std");
const testing = std.testing;
const io = std.testing.io;
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

const worker_js =
    \\self.addEventListener('install', (e) => e.waitUntil((async () => { await (await caches.open('kept')).add('/cached'); await self.skipWaiting(); })()));
    \\self.addEventListener('activate', (e) => e.waitUntil(clients.claim()));
    \\self.addEventListener('fetch', (e) => {
    \\  const path = new URL(e.request.url).pathname;
    \\  if (path === '/literal') e.respondWith(new Response('<p>literal', { headers: { 'Content-Type': 'text/html' } }));
    \\  else if (path === '/cached') e.respondWith(caches.match(e.request));
    \\  else if (path === '/passed') e.respondWith(fetch(e.request));
    \\  else if (path === '/cloned') e.respondWith((async () => (await caches.match('/cached')).clone())());
    \\});
;

/// Answers every request with a page of its path, and /sw.js with the worker's script, each on a connection of its own.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread,

    fn start(self: *Site) !void {
        self.listener = try LoopbackListener.open(.{});
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }

    fn run(self: *Site) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(io);
            serve(stream) catch {};
        }
    }

    fn serve(stream: std.Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        var output: [1024]u8 = undefined;
        var writer = stream.writer(io, &output);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const head = reader.interface.buffered();
        const path = head["GET ".len .. std.mem.indexOfScalarPos(u8, head, "GET ".len, ' ') orelse return];
        const script = std.mem.eql(u8, path, "/sw.js");
        const body = if (script) worker_js else path;
        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ if (script) "text/javascript" else "text/html", body.len, body });
        try writer.interface.flush();
    }
};

const Answer = struct { path: []const u8, told: []const u8 };

const answers = [_]Answer{
    .{ .path = "/literal", .told = "true fallback-code - false" },
    .{ .path = "/cached", .told = "true cache-storage kept true" },
    .{ .path = "/cloned", .told = "true cache-storage kept true" },
    .{ .path = "/passed", .told = "true network - false" },
    .{ .path = "/plain", .told = "false - - false" },
};

fn evaluate(fx: *Fixture, session: []const u8, source: []const u8) !void {
    const params = try std.fmt.allocPrint(fx.allocator, "{f}", .{std.json.fmt(.{ .expression = source, .awaitPromise = true, .returnByValue = true }, .{})});
    defer fx.allocator.free(params);
    const answer = try fx.call("Runtime.evaluate", params, session);
    defer answer.deinit();
    if (cdp.at(answer.value, "result.exceptionDetails") != null) return error.ScriptThrew;
}

/// The page on `port` that a service worker controls.
fn openControlled(fx: *Fixture, port: u16) !void {
    var buffer: [96]u8 = undefined;
    try fx.ok("Page.enable", "{}", fx.page_session);
    try fx.ok("Page.navigate", try std.fmt.bufPrint(&buffer, "{{\"url\":\"http://127.0.0.1:{d}/\"}}", .{port}), fx.page_session);
    (try fx.awaitEvent("Page.loadEventFired", fx.page_session, null)).deinit();
    try evaluate(fx, fx.page_session, "(async () => { navigator.serviceWorker.register('/sw.js'); if (!navigator.serviceWorker.controller) await new Promise((r) => navigator.serviceWorker.oncontrollerchange = r); })()");
}

fn expectTold(fx: *Fixture, answer: Answer) !void {
    errdefer std.debug.print("{s}\n", .{answer.path});
    const event = try fx.client.?.waitNetworkEventFor("Network.responseReceived", .{ .url_suffix = answer.path });
    defer event.deinit();
    const response = cdp.at(event.value, "params.response").?;
    var buffer: [128]u8 = undefined;
    try testing.expectEqualStrings(answer.told, try std.fmt.bufPrint(&buffer, "{} {s} {s} {}", .{
        (cdp.at(response, "fromServiceWorker") orelse return error.SaysNothing).bool,
        cdp.stringAt(response, "serviceWorkerResponseSource") orelse "-",
        cdp.stringAt(response, "cacheStorageCacheName") orelse "-",
        (cdp.at(response, "fromDiskCache") orelse return error.SaysNothing).bool,
    }));
    try testing.expect(cdp.at(response, "responseTime") != null);
}

test "a response that a service worker gave is told as one, of a fetch and of a document, with what it was made of" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var site: Site = undefined;
    try site.start();
    defer site.stop();
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    try openControlled(&fx, site.listener.port());
    try fx.ok("Network.enable", "{}", fx.page_session);
    for (answers) |answer| {
        var buffer: [64]u8 = undefined;
        try evaluate(&fx, fx.page_session, try std.fmt.bufPrint(&buffer, "fetch('{s}').then((r) => r.text())", .{answer.path}));
        try expectTold(&fx, answer);
    }
    for (answers) |answer| {
        var buffer: [96]u8 = undefined;
        try fx.ok("Page.navigate", try std.fmt.bufPrint(&buffer, "{{\"url\":\"http://127.0.0.1:{d}{s}\"}}", .{ site.listener.port(), answer.path }), fx.page_session);
        try expectTold(&fx, answer);
    }
}

test "the request that a service worker sends on for a page's document is a Fetch on its session, as each of its own" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var site: Site = undefined;
    try site.start();
    defer site.stop();
    var fx = try Fixture.open(gpa.allocator(), .{ .browser_auto_attach = false });
    defer fx.close();
    try openControlled(&fx, site.listener.port());
    const attached = try fx.awaitEvent("Target.attachedToTarget", "", "service_worker");
    defer attached.deinit();
    var id: [64]u8 = undefined;
    const session = fixture.sessionOf(attached.value, &id);
    try fx.ok("Network.enable", "{}", session);
    var buffer: [96]u8 = undefined;
    try fx.ok("Page.navigate", try std.fmt.bufPrint(&buffer, "{{\"url\":\"http://127.0.0.1:{d}/passed\"}}", .{site.listener.port()}), fx.page_session);
    inline for (.{ "Network.requestWillBeSent", "Network.responseReceived" }) |method| {
        const event = try fx.awaitEvent(method, session, null);
        defer event.deinit();
        try testing.expectEqualStrings("Fetch", cdp.stringAt(event.value, "params.type").?);
        if (cdp.at(event.value, "params.response.fromServiceWorker")) |from| try testing.expect(!from.bool);
    }
}
