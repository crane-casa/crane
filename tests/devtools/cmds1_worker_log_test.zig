//! What the browser says of a worker, a request of its that a rule refused or a script that a policy blocked, reaches whoever looks at it (GitHub #1381): `Log.enable` on the worker's session tells it, also of what
//! was said before; and a dedicated worker's page has it in its own log too, with the source "worker". Before, a worker's session had no Log domain, and nobody heard.
//!
//! Chrome 160.0.8195.19 was asked with 15 things that a worker can do, dedicated and shared (evidence: wlog.py). The page's entry has the worker's address and `workerId` where the message has a place in a script, and
//! else the page's address and no `workerId`. A shared worker's stay on its own session. Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const script = "onmessage = async ({ data: [what, url] }) => { url = new URL(url.replace('OTHER', 'http://other.localhost:' + location.port), location); try { what === 'import' ? importScripts(url) : await fetch(url); } catch {} postMessage('done'); };";
const js = "Content-Type: text/javascript\r\n";

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>const start = (url) => { globalThis.w = new Worker(url); }, ask = (...what) => new Promise((done) => { w.onmessage = ({ data }) => done(data); w.postMessage(what); });</script>", "" },
    .{ "/free.js", script, js },
    .{ "/strict.js", script, js ++ "Content-Security-Policy: script-src 'self'; connect-src 'self'\r\n" },
    .{ "/shared.js", "onconnect = ({ ports: [port] }) => { fetch('http://other.localhost:' + location.port + '/other').catch(() => 0).then(() => port.postMessage('done')); };", js },
    .{ "/other", "words", "" },
};

const entry = "Log.entryAdded";
const refused = "/other' from origin 'http://127.0.0.1:";

/// The dedicated worker that `page` starts from `url`.
fn started(page: Tab, url: []const u8) !Tab {
    const from = page.fx.rec.log.items.len;
    _ = try page.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true });
    try page.run(try page.format("start('{s}')", .{url}));
    const told = page.fx.rec.at(try page.hears("Target.attachedToTarget", from, &.{.{ .path = "params.targetInfo.type", .equals = "worker" }}));
    return .{ .fx = page.fx, .target = cdp.stringAt(told, "params.targetInfo.targetId").?, .session = cdp.stringAt(told, "params.sessionId").? };
}

fn field(tab: Tab, at: usize, comptime name: []const u8) ?[]const u8 {
    return cdp.stringAt(tab.fx.rec.at(at), "params.entry." ++ name);
}

/// How many entries `tab`'s session was told from `from` on, once all that was said by now has come.
fn count(tab: Tab, from: usize) !usize {
    _ = try tab.says("''");
    return tab.fx.rec.countEvents(entry, tab.session, from, &.{});
}

test "a worker's request that CORS refuses is in its own log and, with the source worker, in its page's" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try Tab.first(&fx).opened("/page", null);
        const worker = try started(page, "/free.js");
        _ = try page.ok("Log.enable", .{});
        _ = try worker.ok("Log.enable", .{});
        const from = fx.rec.log.items.len;
        try page.expect("done", "ask('fetch', 'OTHER/other')");

        const own = try worker.hears(entry, from, &.{});
        try testing.expectEqualStrings("javascript", field(worker, own, "source").?);
        try testing.expectEqualStrings("cors", field(worker, own, "category").?);
        try testing.expectEqualStrings("error", field(worker, own, "level").?);
        try testing.expect(std.mem.indexOf(u8, field(worker, own, "text").?, refused) != null);
        const pages_own = try page.hears(entry, from, &.{});
        try testing.expectEqualStrings("worker", field(page, pages_own, "source").?);
        try testing.expectEqualStrings(field(worker, own, "text").?, field(page, pages_own, "text").?);
        try testing.expectEqualStrings(try page.says("location.href"), field(page, pages_own, "url").?);
        try testing.expectEqual(null, field(page, pages_own, "workerId"));
        try testing.expectEqual(1, try count(worker, from));
        try testing.expectEqual(1, try count(page, from));
    }
}

test "a script that a policy keeps from a worker is told with its place, and in the page's log with the worker's id" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try Tab.first(&fx).opened("/page", null);
        const worker = try started(page, "/strict.js");
        _ = try page.ok("Log.enable", .{});
        _ = try worker.ok("Log.enable", .{});
        for ([_][]const u8{ "import", "fetch" }, [_][]const u8{ "script-src 'self'", "connect-src 'self'" }) |what, directive| {
            const from = fx.rec.log.items.len;
            try page.expect("done", try page.format("ask('{s}', 'OTHER/other')", .{what}));
            const own = try worker.hears(entry, from, &.{});
            try testing.expectEqualStrings("security", field(worker, own, "source").?);
            try testing.expect(std.mem.indexOf(u8, field(worker, own, "text").?, directive) != null);
            try testing.expect(std.mem.endsWith(u8, field(worker, own, "url").?, "/strict.js"));
            const pages_own = try page.hears(entry, from, &.{});
            try testing.expectEqualStrings("worker", field(page, pages_own, "source").?);
            try testing.expectEqualStrings(field(worker, own, "text").?, field(page, pages_own, "text").?);
            try testing.expectEqualStrings(worker.target, field(page, pages_own, "workerId").?);
            try testing.expect(std.mem.endsWith(u8, field(page, pages_own, "url").?, "/strict.js"));
            try testing.expectEqual(1, try count(worker, from));
            try testing.expectEqual(1, try count(page, from));
        }
    }
}

test "what was said before is told when the log is enabled, until it is cleared, and nothing once it is disabled" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page = try Tab.first(&fx).opened("/page", null);
    const worker = try started(page, "/free.js");
    try page.expect("done", "ask('fetch', 'OTHER/other')");
    var from = fx.rec.log.items.len;
    _ = try worker.ok("Log.enable", .{});
    _ = try page.ok("Log.enable", .{});
    try testing.expectEqual(1, try count(worker, from));
    try testing.expectEqual(1, try count(page, from));
    try testing.expectEqualStrings("worker", field(page, try page.hears(entry, from, &.{}), "source").?);

    _ = try worker.ok("Log.disable", .{});
    from = fx.rec.log.items.len;
    try page.expect("done", "ask('fetch', 'OTHER/other')");
    try testing.expectEqual(0, try count(worker, from));
    // The page's own log is another one.
    try testing.expectEqual(1, try count(page, from));
    _ = try worker.ok("Log.clear", .{});
    _ = try worker.ok("Log.enable", .{});
    try testing.expectEqual(0, try count(worker, from));
}

test "a shared worker's entries are on its own session alone" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page = try Tab.first(&fx).opened("/page", null);
    _ = try page.ok("Log.enable", .{});
    const browser: Tab = .browser(&fx);
    const from = fx.rec.log.items.len;
    _ = try browser.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true, .filter = .{.{ .type = "shared_worker" }} });
    try page.expect("done", "new Promise((done) => { globalThis.s = new SharedWorker('/shared.js'); s.port.onmessage = ({ data }) => done(data); })");
    const told = fx.rec.at(try browser.hears("Target.attachedToTarget", from, &.{.{ .path = "params.targetInfo.type", .equals = "shared_worker" }}));
    const worker: Tab = .{ .fx = &fx, .target = cdp.stringAt(told, "params.targetInfo.targetId").?, .session = cdp.stringAt(told, "params.sessionId").? };
    _ = try worker.ok("Log.enable", .{});
    try testing.expect(std.mem.indexOf(u8, field(worker, try worker.hears(entry, from, &.{}), "text").?, refused) != null);
    try testing.expectEqual(0, try count(page, from));
}
