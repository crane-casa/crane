//! A browser context that is disposed of takes all it had with it (GitHub #1885): its threads, and with them its files, its connections and its memory. A
//! client that makes a context for each of its tests makes thousands of them in one browser.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const tabs = @import("cmds1_tabs.zig");
const Tab = tabs.Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
    .{ "/hangs", "never comes", "" },
    .{ "/worker.js", "self.onconnect = e => e.ports[0].postMessage('shared'); self.oninstall = () => self.skipWaiting(); self.onactivate = e => e.waitUntil(self.clients.claim());", "" },
};

/// How many threads this process has, but those of the site that answers.
fn threads(fx: *const events.Fixture) !usize {
    const answering = fx.site.active.load(.acquire);
    return try threadsOfAll() -| answering;
}

fn threadsOfAll() !usize {
    if (comptime builtin.os.tag.isDarwin()) {
        var list: std.c.mach_port_array_t = undefined;
        var count: std.c.mach_msg_type_number_t = 0;
        if (std.c.task_threads(std.c.mach_task_self(), &list, &count) != 0) return error.NotCounted;
        for (list[0..count]) |port| _ = std.c.mach_port_deallocate(std.c.mach_task_self(), port);
        _ = std.c.vm_deallocate(std.c.mach_task_self(), @intFromPtr(list), count * @sizeOf(std.c.mach_port_t));
        return count;
    }
    var buffer: [4096]u8 = undefined;
    const fd = std.c.open("/proc/self/status", .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return error.NotCounted;
    defer _ = std.c.close(fd);
    const n = std.c.read(fd, &buffer, buffer.len);
    if (n <= 0) return error.NotCounted;
    const text = buffer[0..@intCast(n)];
    const at = std.mem.indexOf(u8, text, "Threads:") orelse return error.NotCounted;
    var fields = std.mem.tokenizeAny(u8, text[at + "Threads:".len ..], " \t\n");
    return std.fmt.parseInt(usize, fields.next() orelse return error.NotCounted, 10);
}

const Life = struct {
    /// What the context's page does, until it says "done".
    does: []const u8,
    /// Another page of the context beside it.
    two: bool = false,
    ends: enum { is_disposed_of, goes_with_its_connection } = .is_disposed_of,
};

const lives = [_]Life{
    .{ .does = "'done'" },
    .{ .does = "localStorage.a = '1', document.cookie = 'a=1', caches.open('a').then(c => c.put('/x', new Response('y'))).then(() => 'done')" },
    .{ .does = "new Promise(done => { const r = indexedDB.open('a'); r.onupgradeneeded = () => r.result.createObjectStore('s'); r.onsuccess = () => { self.db = r.result; db.transaction('s', 'readwrite').objectStore('s').put('1', 1).onsuccess = () => done('done') } })" },
    .{ .does = "new Promise(done => { self.w = new SharedWorker('/worker.js'); w.port.onmessage = () => done('done') })" },
    .{ .does = "navigator.serviceWorker.register('/worker.js').then(() => navigator.serviceWorker.ready).then(() => 'done')" },
    .{ .does = "new Promise(done => { self.w = new Worker('/worker.js'); setTimeout(() => done('done')) })", .two = true },
    .{ .does = "(fetch('/hangs').catch(() => 0), fetch('/hangs', {keepalive: true}).catch(() => 0), 'done')" },
    .{ .does = "'done'", .ends = .goes_with_its_connection },
};

fn live(fx: *events.Fixture, life: Life) !void {
    const browser: Tab = .browser(fx);
    if (life.ends == .goes_with_its_connection) {
        var client: tabs.Client = try .start(fx, fx.target);
        const context = client.getOf("", "Target.createBrowserContext", "{\"disposeOnDetach\":true}", "result.browserContextId") catch |err| {
            client.socket.close();
            return err;
        };
        const page = Tab.first(fx).opened("/page", context) catch |err| {
            client.socket.close();
            return err;
        };
        client.socket.close();
        _ = try browser.hears("Target.detachedFromTarget", 0, &.{.{ .path = "params.sessionId", .equals = page.session }});
        return;
    }
    const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
    const page = try Tab.first(fx).opened("/page", context);
    if (life.two) _ = try Tab.first(fx).opened("/other", context);
    try page.expect("done", life.does);
    _ = try browser.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
}

test "a browser context that is disposed of takes its threads with it, whatever its pages did" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    fx.site.hold("/hangs");
    const first: Tab = .first(&fx);
    try first.go("/page");
    for (lives) |life| {
        errdefer std.debug.print("{s}, {t}\n", .{ life.does, life.ends });
        // What the process makes once is made with the first.
        try live(&fx, life);
        try live(&fx, life);
        const before = try threads(&fx);
        for (0..4) |_| try live(&fx, life);
        const waiting: give_up.Deadline = .default();
        while (try threads(&fx) > before) {
            waiting.check("the threads of four contexts") catch |err| {
                std.debug.print("{d} threads before, {d} after\n", .{ before, try threads(&fx) });
                return err;
            };
            std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
        }
    }
    try first.expect("page", "document.title");
}
