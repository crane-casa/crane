//! However many sessions a client has on the pages of one renderer, and on a worker, each of them hears of what happens there (GitHub #2102): of a navigation, of
//! a request, of a change of the document. Sixty-four were told of a navigation and of changes, and sixteen of the requests of a page or of a worker.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");

/// With all pages in one process, and with a process for each where the fixture knows that form too (GitHub #691).
const forms: []const bool = if (@hasDecl(events, "forms")) events.forms else &.{false};

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><p id=p>page</p>", "" },
    .{ "/next", "<!doctype html><title>next</title><p>next</p>", "" },
    .{ "/worker", "<!doctype html><title>worker</title><script>const worker = new Worker('/worker.js'); worker.onmessage = () => { document.title = 'asked'; };</script>", "" },
    .{ "/worker.js", "onmessage = async () => { await (await fetch('/next')).text(); postMessage(1); };", "Content-Type: text/javascript\r\n" },
};

fn enable(fx: *events.Fixture, session: []const u8, domains: []const []const u8) !void {
    for (domains) |method| _ = try fx.rec.result(try fx.rec.send(method, "{}", session));
}

/// Each of `sessions` heard each of `methods` since `from`.
fn expectAllHeard(fx: *events.Fixture, sessions: []const []const u8, from: usize, methods: []const []const u8) !void {
    for (methods) |method| {
        var deaf: usize = 0;
        for (sessions, 1..) |session, number| if (fx.rec.countEvents(method, session, from, &.{}) == 0) {
            if (deaf == 0) std.debug.print("\n{s}: not told to session {d}", .{ method, number });
            deaf += 1;
        };
        if (deaf == 0) continue;
        std.debug.print(", nor to {d} others of {d}\n", .{ deaf - 1, sessions.len });
        return error.NotTold;
    }
}

test "each of seventy sessions on a page hears of a change of it, of its requests and of its navigation" {
    for (forms) |own| {
        errdefer std.debug.print("\na process for each page: {}\n", .{own});
        var fx: events.Fixture = .{ .own_processes = own };
        try fx.start(.{}, &pages);
        defer fx.stop();
        try fx.navigate("/page");
        var sessions: [70][]const u8 = undefined;
        for (&sessions) |*session| {
            session.* = try fx.attach();
            try enable(&fx, session.*, &.{ "Page.enable", "Network.enable", "DOM.enable" });
            // It hears of the nodes that it knows.
            _ = try fx.rec.result(try fx.rec.send("DOM.getDocument", "{\"depth\":-1}", session.*));
        }

        var from = fx.rec.log.items.len;
        try fx.run("document.getElementById('p').setAttribute('a', 'b')");
        try expectAllHeard(&fx, &sessions, from, &.{"DOM.attributeModified"});

        from = fx.rec.log.items.len;
        try fx.navigate("/next");
        try expectAllHeard(&fx, &sessions, from, &.{ "Page.frameNavigated", "Page.loadEventFired", "DOM.documentUpdated", "Network.requestWillBeSent", "Network.responseReceived", "Network.loadingFinished" });

        // The last of them has its answer as well.
        const url = try std.fmt.allocPrint(fx.arena_state.allocator(), "{{\"url\":\"{s}/page\"}}", .{fx.origin});
        _ = try fx.rec.result(try fx.rec.send("Page.navigate", url, sessions[sessions.len - 1]));
    }
}

test "each of twenty sessions on a worker hears of its requests" {
    for (forms) |own| {
        errdefer std.debug.print("\na process for each page: {}\n", .{own});
        var fx: events.Fixture = .{ .own_processes = own };
        try fx.start(.{}, &pages);
        defer fx.stop();
        try fx.navigate("/worker");
        var sessions: [20][]const u8 = undefined;
        for (&sessions) |*session| {
            const page = try fx.attach();
            const from = fx.rec.log.items.len;
            _ = try fx.rec.result(try fx.rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", page));
            const attached = fx.rec.at(try fx.rec.awaitEvent("Target.attachedToTarget", page, from, &.{}));
            session.* = try fx.arena_state.allocator().dupe(u8, cdp.stringAt(attached, "params.sessionId").?);
            try enable(&fx, session.*, &.{"Network.enable"});
        }
        const from = fx.rec.log.items.len;
        try fx.run("worker.postMessage(1)");
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the worker's answer")) {
            if (std.mem.eql(u8, "asked", try fx.evaluate("document.title"))) break;
            std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
        }
        try expectAllHeard(&fx, &sessions, from, &.{ "Network.requestWillBeSent", "Network.responseReceived", "Network.loadingFinished" });
    }
}
