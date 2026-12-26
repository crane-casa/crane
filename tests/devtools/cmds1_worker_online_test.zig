//! A page that a client has taken off line has its workers off line too (GitHub #1688): navigator.onLine is false in them, and
//! they hear `offline` and `online`. Before, each of them said true for good.
//!
//! What the browsers say in a dedicated worker, asked with Playwright's `context.setOffline()` on December 26, 2026
//! (wpt-results/lanes/cmds1/evidence/names/small3-all.txt): Chrome 160 and WebKit 27.2 say false, Firefox 162 true; WebKit
//! alone tells the worker with the two events that HTML asks for, "a Window or WorkerGlobalScope".

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{
        "/page",
        \\<!doctype html><title>page</title><script>
        \\const ask = port => new Promise(said => { port.onmessage = e => said(e.data); port.postMessage('say') });
        \\const workers = { own: new Worker('/worker.js'), nested: new Worker('/nest.js'), shared: new SharedWorker('/worker.js').port };
        \\const all = async () => (await Promise.all(Object.values(workers).map(ask))).join(', ');
        \\</script>
        ,
        "",
    },
    // What the worker said first, what it says now and what it has heard, of which it says too what it was as it heard it.
    .{
        "/worker.js",
        \\const first = navigator.onLine, heard = [];
        \\const hear = e => heard.push(`${e.type} ${e.isTrusted} ${navigator.onLine}`);
        \\addEventListener('offline', hear); self.ononline = hear;
        \\const say = port => port.postMessage([first, navigator.onLine, ...heard].join('; '));
        \\onmessage = () => say(self);
        \\onconnect = e => { const port = e.ports[0]; port.onmessage = () => say(port) };
        ,
        "",
    },
    .{ "/nest.js", "const inner = new Worker('/worker.js'); inner.onmessage = e => postMessage(e.data); onmessage = () => inner.postMessage('say');", "" },
};

const went = "offline true false";
const came = "online true true";

/// `state` for each of `count` workers.
fn each(tab: Tab, comptime state: []const u8, count: usize) ![]const u8 {
    var line: []const u8 = state;
    for (1..count) |_| line = try tab.format("{s}, {s}", .{ line, state });
    return line;
}

/// The page's workers come to say `expected`: they hear of the network in a task of their own, which the page does not wait for.
fn awaitSaid(tab: Tab, expected: []const u8, expression: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(expected)) if (std.mem.eql(u8, expected, try tab.says(expression))) return;
    try tab.expect(expected, expression);
}

/// Without a word about its requests: a worker's script is fetched all the same.
fn setOffLine(tab: Tab, off_line: bool) !void {
    _ = try tab.ok("Network.overrideNetworkState", .{ .offline = off_line, .latency = 0, .downloadThroughput = -1, .uploadThroughput = -1 });
}

test "the workers of a page that a client takes off line say so, and hear of it and of its end" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const other = try page.beside("/page");
    const nothing = try each(page, "true; true", 3);
    try page.expect(nothing, "all()");
    try other.expect(nothing, "all()");
    // What Playwright and Puppeteer send, which refuses the page's requests besides.
    _ = try page.ok("Network.enable", .{});
    _ = try page.ok("Network.emulateNetworkConditions", .{ .offline = true, .latency = 0, .downloadThroughput = -1, .uploadThroughput = -1 });
    try page.expect("false", "navigator.onLine");
    try awaitSaid(page, try each(page, "true; false; " ++ went, 3), "all()");
    _ = try page.ok("Network.emulateNetworkConditions", .{ .offline = false, .latency = 0, .downloadThroughput = -1, .uploadThroughput = -1 });
    try awaitSaid(page, try each(page, "true; true; " ++ went ++ "; " ++ came, 3), "all()");
    // Another tab of the Browser is on line all the time, and so are its own workers. (The two have one shared worker, the page's.)
    try other.expect(try each(page, "true; true", 2), "Promise.all([workers.own, workers.nested].map(ask)).then(said => said.join(', '))");
}

test "a worker that starts while its page is off line says so from its first line, and hears of what changes after that" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const second = try page.another();
    try setOffLine(second, true);
    try page.run("later = { own: new Worker('/worker.js'), nested: new Worker('/nest.js'), shared: new SharedWorker('/worker.js', 'later').port }");
    const said = "(async () => (await Promise.all(Object.values(later).map(ask))).join(', '))()";
    try page.expect(try each(page, "false; false", 3), said);
    // The same again is no change.
    try setOffLine(second, true);
    try page.expect(try each(page, "false; false", 3), said);
    // It ends with the session that set it.
    try second.detach();
    try page.expect("true", "navigator.onLine");
    try awaitSaid(page, try each(page, "false; true; " ++ came, 3), said);
}

test "a page hears that it is on line again when the session that took it off line goes" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    try page.run("heard = []; for (const type of ['offline', 'online']) addEventListener(type, () => heard.push(`${type} ${navigator.onLine}`))");
    const second = try page.another();
    try setOffLine(second, true);
    try page.expect("offline false", "heard.join()");
    try second.detach();
    try page.expect("offline false,online true", "heard.join()");
}

test "a client takes a worker off line by its own session, which leaves the page as it is" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true });
    const from = fx.rec.log.items.len;
    try page.run("mine = new Worker('/worker.js?mine'); 0");
    const url = try page.format("{s}/worker.js?mine", .{fx.origin});
    const worker: Tab = .{ .fx = &fx, .session = cdp.stringAt(fx.rec.at(try page.hears("Target.attachedToTarget", from, &.{.{ .path = "params.targetInfo.url", .equals = url }})), "params.sessionId").? };
    // Before its script runs.
    try setOffLine(worker, true);
    _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
    try page.expect("false; false", "ask(mine)");
    try page.expect("true", "navigator.onLine");
    // The page goes off line and comes back: the worker is not there either way.
    try setOffLine(page, true);
    try setOffLine(page, false);
    try page.expect("false; false", "ask(mine)");
    _ = try worker.ok("Network.emulateNetworkConditions", .{ .offline = false, .latency = 0, .downloadThroughput = -1, .uploadThroughput = -1 });
    try awaitSaid(page, "false; true; " ++ came, "ask(mine)");
    try setOffLine(worker, true);
    try awaitSaid(page, "false; false; " ++ came ++ "; " ++ went, "ask(mine)");
    try worker.detach();
    try awaitSaid(page, "false; true; " ++ came ++ "; " ++ went ++ "; " ++ came, "ask(mine)");
}
