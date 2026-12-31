//! What a client hears of a service worker's own script, and that it may answer for it (GitHub #1734, #1735). The worker's target is there before its
//! script is asked for, so what comes of the request comes on a session of the worker's: Chrome 160.0.8195.19's
//! (wpt-results/lanes/cmds1/t57-swrefused/evidence/swrefused.txt), where it hangs on who is first, the client or the request. Here the worker waits
//! with the request until the client lets it go. Firefox and Safari have no DevTools protocol to ask.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const give_up = @import("give_up");
const tabs = @import("cmds1_tabs.zig");
const Tab = tabs.Tab;

const js = "Content-Type: text/javascript\r\n";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/good.js", "self.who = 'the server'", js },
    .{ "/type.js", "self.who = 'nobody'", "Content-Type: text/html\r\n" },
    .{ "/moved.js", "", "Location: /good.js\r\n" },
    .{ "/none.js", "none", events.status_line ++ "404 Not Found\r\n" ++ js },
};

const Check = @import("cdpr_replay.zig").Check;

/// `page` registers `script`, and says `said` what came of it.
fn register(page: Tab, comptime script: []const u8) !void {
    try page.run("window.settled = false; window.said = navigator.serviceWorker.register('" ++ script ++ "').then(() => 'registered', (e) => e.name + ': ' + e.message).finally(() => { settled = true; })");
}

/// `method` on `on`, which comes before `page`'s registration has settled: nobody waits for one that cannot come any more.
fn hearsBefore(page: Tab, on: Tab, method: []const u8, from: usize, checks: []const Check) !usize {
    const rec = &page.fx.rec;
    const waiting: give_up.Deadline = .default();
    while (waiting.on(method)) {
        const is_settled = std.mem.eql(u8, try page.says("window.settled"), "true");
        // (What was told before that answer is in the log.)
        if (rec.eventIndex(method, on.session, from, checks)) |index| return index;
        if (is_settled) break;
    }
    std.debug.print("no {s}; the registration: {s}\n", .{ method, try page.says("window.settled ? said : 'on its way'") });
    return error.NeverTold;
}

/// A page that registers `script`, and the client's session on the worker, which waits.
const Registered = struct {
    fx: *events.Fixture,
    page: Tab,
    worker: Tab,
    from: usize,

    fn of(fx: *events.Fixture, comptime script: []const u8) !Registered {
        const client: Tab = .browser(fx);
        const page: Tab = .first(fx);
        for ([_][]const u8{ "Page.enable", "Log.enable" }) |enable| _ = try page.ok(enable, .{});
        try page.go("/page");
        _ = try client.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true, .filter = &[_]struct { type: []const u8 }{.{ .type = "service_worker" }} });
        const from = fx.rec.log.items.len;
        const site = try fx.site.takeAsked(testing.allocator);
        testing.allocator.free(site);
        try register(page, script);
        const attached = fx.rec.at(try hearsBefore(page, client, "Target.attachedToTarget", from, &.{.{ .path = "params.targetInfo.type", .equals = "service_worker" }}));
        try testing.expect(cdp.at(attached, "params.waitingForDebugger").?.bool);
        try testing.expect(std.mem.endsWith(u8, cdp.stringAt(attached, "params.targetInfo.url").?, script));
        return .{ .fx = fx, .page = page, .worker = .{ .fx = fx, .session = cdp.stringAt(attached, "params.sessionId").?, .target = cdp.stringAt(attached, "params.targetInfo.targetId").? }, .from = from };
    }

    /// What the site was asked for since: a line each.
    fn expectAsked(self: *const Registered, lines: []const u8) !void {
        const asked = try self.fx.site.takeAsked(testing.allocator);
        defer testing.allocator.free(asked);
        try testing.expectEqualStrings(lines, asked);
    }
};

fn naming(comptime script: []const u8) []const u8 {
    return "Failed to register a ServiceWorker for scope ('/') with script ('" ++ script ++ "'): ";
}

fn refused(comptime script: []const u8, status: i64, reason: []const u8, said: []const u8) !void {
    for (events.forms) |own_processes| try refusedIn(own_processes, script, status, reason, said);
}

fn refusedIn(own_processes: bool, comptime script: []const u8, status: i64, reason: []const u8, said: []const u8) !void {
    var fx: events.Fixture = .{ .own_processes = own_processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const its: Registered = try .of(&fx, script);
    const worker = its.worker;
    // Answered before the script is asked for.
    _ = try worker.ok("Network.enable", .{});
    try its.expectAsked("");
    _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
    const asked = fx.rec.at(try worker.hears("Network.requestWillBeSent", its.from, &.{}));
    try testing.expect(std.mem.endsWith(u8, cdp.stringAt(asked, "params.request.url").?, script));
    const answered = fx.rec.at(try worker.hears("Network.responseReceived", its.from, &.{.{ .path = "params.requestId", .equals = cdp.stringAt(asked, "params.requestId").? }}));
    try testing.expectEqual(status, cdp.at(answered, "params.response.status").?.integer);
    _ = try Tab.browser(&fx).hears("Target.detachedFromTarget", its.from, &.{.{ .path = "params.sessionId", .equals = worker.session }});
    const entry = fx.rec.at(try its.page.hears("Log.entryAdded", its.from, &.{.{ .path = "params.entry.source", .equals = "network" }}));
    try testing.expectEqualStrings(reason, cdp.stringAt(entry, "params.entry.text").?);
    // The page is told which registration it was too.
    try its.page.expect(said, "said.then((text) => text.replaceAll(location.origin, ''))");
    try its.page.expect("0", "navigator.serviceWorker.getRegistrations().then((all) => String(all.length))");
}

test "a client hears of a service worker's script that has the wrong type, and the page why" {
    const reason = "The script's MIME type ('text/html') is not JavaScript's";
    try refused("/type.js", 200, reason, "SecurityError: " ++ comptime naming("/type.js") ++ reason);
}

test "a client hears of a service worker's script that is behind a redirect, and the page why" {
    const reason = "The script is behind a redirect";
    // (Where the specification has a TypeError: [ruling cmds1-71].)
    try refused("/moved.js", 302, reason, "SecurityError: " ++ comptime naming("/moved.js") ++ reason);
}

test "a client hears of a service worker's script that is not there, and the page why" {
    const reason = "The server answered 404 for the script";
    try refused("/none.js", 404, reason, "TypeError: " ++ comptime naming("/none.js") ++ reason);
}

test "a client that holds a service worker's requests answers for its script, on the worker's session" {
    for (events.forms) |own_processes| try fulfilledIn(own_processes);
}

fn fulfilledIn(own_processes: bool) !void {
    var fx: events.Fixture = .{ .own_processes = own_processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const its: Registered = try .of(&fx, "/good.js");
    const worker = its.worker;
    _ = try worker.ok("Network.enable", .{});
    _ = try worker.ok("Fetch.enable", .{ .patterns = &[_]struct { urlPattern: []const u8 }{.{ .urlPattern = "*" }} });
    _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
    const held = fx.rec.at(try hearsBefore(its.page, worker, "Fetch.requestPaused", its.from, &.{}));
    try testing.expect(std.mem.endsWith(u8, cdp.stringAt(held, "params.request.url").?, "/good.js"));
    const asked = fx.rec.at(try worker.hears("Network.requestWillBeSent", its.from, &.{}));
    try testing.expectEqualStrings(cdp.stringAt(asked, "params.requestId").?, cdp.stringAt(held, "params.networkId").?);
    // self.who = 'the client'
    _ = try worker.ok("Fetch.fulfillRequest", .{ .requestId = cdp.stringAt(held, "params.requestId").?, .responseCode = 200, .responseHeaders = &[_]struct { name: []const u8, value: []const u8 }{.{ .name = "content-type", .value = "text/javascript" }}, .body = "c2VsZi53aG8gPSAndGhlIGNsaWVudCc=" });
    try its.page.expect("registered", "said");
    const who = try worker.ok("Runtime.evaluate", .{ .expression = "who" });
    try testing.expectEqualStrings("the client", cdp.stringAt(who, "result.value").?);
    try its.expectAsked("");
}

test "a client that fails the request for a service worker's script leaves no worker" {
    for (events.forms) |own_processes| try failedIn(own_processes);
}

fn failedIn(own_processes: bool) !void {
    var fx: events.Fixture = .{ .own_processes = own_processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const its: Registered = try .of(&fx, "/good.js");
    const worker = its.worker;
    _ = try worker.ok("Network.enable", .{});
    _ = try worker.ok("Fetch.enable", .{ .patterns = &[_]struct { urlPattern: []const u8 }{.{ .urlPattern = "*" }} });
    _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
    const held = fx.rec.at(try hearsBefore(its.page, worker, "Fetch.requestPaused", its.from, &.{}));
    _ = try worker.ok("Fetch.failRequest", .{ .requestId = cdp.stringAt(held, "params.requestId").?, .errorReason = "Failed" });
    _ = try worker.hears("Network.loadingFailed", its.from, &.{});
    try its.page.expect("TypeError: " ++ comptime naming("/good.js") ++ "The script could not be fetched", "said.then((text) => text.replaceAll(location.origin, ''))");
    try its.expectAsked("");
}

test "a client that waits for an answer which needs the worker's global before it lets the worker go has it, and the script has not run" {
    for (events.forms) |own_processes| try askedEarlyIn(own_processes);
}

fn askedEarlyIn(own_processes: bool) !void {
    var fx: events.Fixture = .{ .own_processes = own_processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const its: Registered = try .of(&fx, "/good.js");
    const worker = its.worker;
    const before = try worker.ok("Runtime.evaluate", .{ .expression = "typeof who" });
    try testing.expectEqualStrings("undefined", cdp.stringAt(before, "result.value").?);
    try its.expectAsked("/good.js cache-control: max-age=0\n");
    _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
    try its.page.expect("registered", "said");
    const after = try worker.ok("Runtime.evaluate", .{ .expression = "who" });
    try testing.expectEqualStrings("the server", cdp.stringAt(after, "result.value").?);
}

test "a client that takes the service workers that come and waits for none hears of one whose script is none" {
    for (events.forms) |own_processes| try unawaitedIn(own_processes);
}

fn unawaitedIn(own_processes: bool) !void {
    var fx: events.Fixture = .{ .own_processes = own_processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const client: Tab = .browser(&fx);
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try client.ok("Target.setDiscoverTargets", .{ .discover = true });
    const from = fx.rec.log.items.len;
    try register(page, "/none.js");
    const made = fx.rec.at(try hearsBefore(page, client, "Target.targetCreated", from, &.{.{ .path = "params.targetInfo.type", .equals = "service_worker" }}));
    _ = try client.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = cdp.stringAt(made, "params.targetInfo.targetId").? }});
    try page.expect("TypeError: " ++ comptime naming("/none.js") ++ "The server answered 404 for the script", "said.then((text) => text.replaceAll(location.origin, ''))");
}

test "a client that asks for the worker's requests once its script is on its way hears of the script whole" {
    for (events.forms) |own_processes| {
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const its: Registered = try .of(&fx, "/good.js");
        const worker = its.worker;
        try its.expectAsked("");
        fx.site.hold("/good.js");
        _ = try worker.tell("Runtime.enable", .{});
        try testing.expect(fx.site.awaitHeld());
        _ = try worker.ok("Network.enable", .{});
        fx.site.letGo();
        const asked = try worker.hears("Network.requestWillBeSent", its.from, &.{});
        const id = cdp.stringAt(fx.rec.at(asked), "params.requestId").?;
        const answered = try worker.hears("Network.responseReceived", its.from, &.{.{ .path = "params.requestId", .equals = id }});
        try testing.expect(asked < answered);
        // Nobody told it of those.
        try testing.expect(!cdp.at(fx.rec.at(answered), "params.hasExtraInfo").?.bool);
        _ = try worker.hears("Network.loadingFinished", answered, &.{.{ .path = "params.requestId", .equals = id }});
        _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
        try its.page.expect("registered", "said");
    }
}

test "a client's session on a service worker ends with the browser context, wherever the worker is with its script" {
    for (events.forms) |own_processes| for ([_]enum { waits, on_its_way, there }{ .waits, .on_its_way, .there }) |where| {
        errdefer std.debug.print("processes {}, the script {t}\n", .{ own_processes, where });
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const client: Tab = .browser(&fx);
        _ = try client.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true, .filter = &[_]struct { type: []const u8 }{.{ .type = "service_worker" }} });
        const made = try client.ok("Target.createBrowserContext", .{});
        const context = cdp.stringAt(made, "browserContextId").?;
        const page = try Tab.first(&fx).opened("/page", context);
        const from = fx.rec.log.items.len;
        try page.run("window.said = navigator.serviceWorker.register('/good.js').then(() => 'registered', String)");
        const attached = fx.rec.at(try client.hears("Target.attachedToTarget", from, &.{.{ .path = "params.targetInfo.type", .equals = "service_worker" }}));
        const worker: Tab = .{ .fx = &fx, .session = cdp.stringAt(attached, "params.sessionId").? };
        if (where == .on_its_way) {
            const asked = try fx.site.takeAsked(testing.allocator);
            defer testing.allocator.free(asked);
            try testing.expect(std.mem.indexOf(u8, asked, "/good.js") == null);
            fx.site.hold("/good.js");
        }
        if (where != .waits) _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
        if (where == .on_its_way) try testing.expect(fx.site.awaitHeld());
        if (where == .there) try page.expect("registered", "said");
        _ = try client.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
        _ = try client.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = worker.session }});
        fx.site.letGo();
    };
}

test "a client that goes away lets go of the service worker that it holds, and of its script" {
    for (events.forms) |own_processes| for ([_]enum { its_session, its_connection, with_the_request }{ .its_session, .its_connection, .with_the_request }) |gone| {
        errdefer std.debug.print("processes {}, {t}\n", .{ own_processes, gone });
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const its: Registered = if (gone == .its_connection) undefined else try .of(&fx, "/good.js");
        const page: Tab = .first(&fx);
        switch (gone) {
            .its_session => {},
            .with_the_request => {
                _ = try its.worker.ok("Fetch.enable", .{ .patterns = &[_]struct { urlPattern: []const u8 }{.{ .urlPattern = "*" }} });
                _ = try its.worker.ok("Runtime.runIfWaitingForDebugger", .{});
                _ = try hearsBefore(page, its.worker, "Fetch.requestPaused", its.from, &.{});
            },
            .its_connection => {
                try page.go("/page");
                var other: tabs.Client = try .start(&fx, fx.target);
                defer other.socket.close();
                _ = try other.getOf("", "Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true,\"filter\":[{\"type\":\"service_worker\"}]}", "result");
                try page.run("window.said = navigator.serviceWorker.register('/good.js').then(() => 'registered', String)");
                while (true) {
                    const attached = try other.socket.waitEvent("Target.attachedToTarget");
                    defer attached.deinit();
                    if (!std.mem.eql(u8, cdp.stringAt(attached.value, "params.targetInfo.type").?, "service_worker")) continue;
                    try testing.expect(cdp.at(attached.value, "params.waitingForDebugger").?.bool);
                    break;
                }
            },
        }
        if (gone != .its_connection) try its.worker.detach();
        try page.expect("registered", "said");
    };
}
