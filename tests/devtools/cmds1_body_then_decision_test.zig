//! A client asks for a held response's body and, without waiting for it, says what becomes of the response (GitHub #2304), as one does
//! that keeps every body and lets every request go. The body is asked for first, so it is read first: the response goes on once it has
//! come. A decision that needs no body of the network's (fulfillRequest, failRequest) does not wait for one that may never end; the
//! client is told then that it took the body away itself. A client that goes away waits for nothing.
//!
//! The site's /later.json sends half of its body and keeps the rest until the test lets it go: whatever is asked is asked before the end.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

const Who = enum { page, dedicated_worker, service_worker, browser };

const on_response = "{\"patterns\":[{\"urlPattern\":\"*/later.json*\",\"requestStage\":\"Response\"}]}";

const its_worker = "navigator.serviceWorker.ready.then((r) => new Promise((f) => { const c = new MessageChannel(); c.port1.onmessage = (e) => f(e.data); r.active.postMessage('fetch|/later.json', [c.port2]); }))";

/// A request for /later.json, held at its response stage for `who`'s session.
const Held = struct {
    fx: *Fixture,
    session_buffer: [64]u8 = undefined,
    session_length: usize = 0,
    id_buffer: [64]u8 = undefined,
    id_length: usize = 0,

    fn session(self: *const Held) []const u8 {
        return self.session_buffer[0..self.session_length];
    }

    fn open(fx: *Fixture, who: Who) !Held {
        var self: Held = .{ .fx = fx };
        const service = who == .service_worker or who == .browser;
        if (who == .browser) try fx.ok("Fetch.enable", on_response, "");
        if (service) {
            fx.allocator.free(try fx.evaluate("window.ready = navigator.serviceWorker.register('/sw.js').then(() => navigator.serviceWorker.ready).then(() => 1); 0"));
            const attached = try fx.awaitEvent("Target.attachedToTarget", "", "service_worker");
            defer attached.deinit();
            if (who == .service_worker) self.session_length = fixture.sessionOf(attached.value, &self.session_buffer).len;
            fx.allocator.free(try fx.evaluate("window.ready"));
        } else {
            @memcpy(self.session_buffer[0..fx.page_session.len], fx.page_session);
            self.session_length = fx.page_session.len;
        }
        if (who != .browser) try fx.ok("Fetch.enable", on_response, self.session());
        fx.allocator.free(try fx.evaluate(switch (who) {
            .page => "window.pending = fetch('/later.json').then(async (r) => 'status ' + r.status + ' ' + await r.text(), (x) => 'ERR ' + x.name); 0",
            .dedicated_worker => "window.pending = new Promise((f) => { window.w = new Worker(URL.createObjectURL(new Blob([`fetch('" ++ "' + '${location.origin}/later.json').then(async (r) => postMessage('status ' + r.status + ' ' + await r.text()), (x) => postMessage('ERR ' + x.name))`]))); w.onmessage = (e) => f(e.data); }); 0",
            .service_worker, .browser => "window.pending = " ++ its_worker ++ "; 0",
        }));
        const paused = try fx.awaitEvent("Fetch.requestPaused", self.session(), null);
        defer paused.deinit();
        const id = cdp.stringAt(paused.value, "params.requestId").?;
        @memcpy(self.id_buffer[0..id.len], id);
        self.id_length = id.len;
        return self;
    }

    /// `method` for the held request, with `extra` params; its answer is not waited for.
    fn send(self: *Held, method: []const u8, extra: []const u8) !i64 {
        var params: [256]u8 = undefined;
        return self.fx.sendOnly(method, try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\"{s}}}", .{ self.id_buffer[0..self.id_length], extra }), self.session());
    }

    fn expectOk(self: *Held, id: i64) !void {
        const answer = try self.fx.client.?.answerTo(id);
        defer answer.deinit();
        try testing.expect(cdp.at(answer.value, "result") != null);
    }

    /// The whole of /later.json, base64.
    fn expectBody(self: *Held, id: i64) !void {
        const answer = try self.fx.client.?.answerTo(id);
        defer answer.deinit();
        try testing.expectEqualStrings("Zmlyc3QsbGFzdA==", cdp.stringAt(answer.value, "result.body") orelse cdp.stringAt(answer.value, "error.message").?);
    }

    fn expectTakenAway(self: *Held, id: i64) !void {
        const answer = try self.fx.client.?.answerTo(id);
        defer answer.deinit();
        try testing.expectEqualStrings("Another command has cancelled the fetch request", cdp.stringAt(answer.value, "error.message") orelse "(a body)");
    }
};

fn openFixture(allocator: std.mem.Allocator) !Fixture {
    return Fixture.open(allocator, .{ .browser_auto_attach = false });
}

fn bodyThenContinue(who: Who) !void {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try openFixture(gpa.allocator());
    defer fx.close();
    var held = try Held.open(&fx, who);
    const body = try held.send("Fetch.getResponseBody", "");
    const on = try held.send("Fetch.continueRequest", "");
    try held.expectOk(on);
    fx.site.sendRest();
    try held.expectBody(body);
    try fx.expectEvaluate("pending", "{\"type\":\"string\",\"value\":\"status 200 first,last\"}");
}

test "a page's held response: its body asked for and the request let go right behind it, the client has the body and the page its response" {
    try bodyThenContinue(.page);
}

test "a dedicated worker's held response: its body asked for and the request let go right behind it, both have it" {
    try bodyThenContinue(.dedicated_worker);
}

test "a service worker's held response, on the worker's session: its body asked for and the request let go right behind it, both have it" {
    try bodyThenContinue(.service_worker);
}

test "a service worker's held response, on the browser's session: its body asked for and the request let go right behind it, both have it" {
    try bodyThenContinue(.browser);
}

test "a held response's body asked for twice and a head of the client's right behind: both answers have the body, the page the new head and the network's body" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try openFixture(gpa.allocator());
    defer fx.close();
    var held = try Held.open(&fx, .page);
    const first = try held.send("Fetch.getResponseBody", "");
    const second = try held.send("Fetch.getResponseBody", "");
    const on = try held.send("Fetch.continueResponse", ",\"responseCode\":203,\"responseHeaders\":[{\"name\":\"content-type\",\"value\":\"text/plain\"}]");
    try held.expectOk(on);
    fx.site.sendRest();
    try held.expectBody(first);
    try held.expectBody(second);
    try fx.expectEvaluate("pending", "{\"type\":\"string\",\"value\":\"status 203 first,last\"}");
}

test "a held response whose body has not ended: a client that asked for the body and then answers or fails the request itself has that at once, and hears that it took the body away" {
    for ([_][3][]const u8{
        .{ "Fetch.fulfillRequest", ",\"responseCode\":201,\"body\":\"b3du\"", "status 201 own" },
        .{ "Fetch.failRequest", ",\"errorReason\":\"Failed\"", "ERR TypeError" },
    }) |case| {
        var gpa: LeakChecked = .init;
        defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
        var fx = try openFixture(gpa.allocator());
        defer fx.close();
        var held = try Held.open(&fx, .page);
        const body = try held.send("Fetch.getResponseBody", "");
        const decision = try held.send(case[0], case[1]);
        try held.expectOk(decision);
        try held.expectTakenAway(body);
        var expected: [96]u8 = undefined;
        try fx.expectEvaluate("pending", try std.fmt.bufPrint(&expected, "{{\"type\":\"string\",\"value\":\"{s}\"}}", .{case[2]}));
    }
}

test "a client that asked for a body that has not ended, let the request go and then ends its Fetch waits for nothing: the page has the response's head" {
    for ([_]Who{ .page, .service_worker }) |who| {
        var gpa: LeakChecked = .init;
        defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
        var fx = try openFixture(gpa.allocator());
        defer fx.close();
        var held = try Held.open(&fx, who);
        const body = try held.send("Fetch.getResponseBody", "");
        const on = try held.send("Fetch.continueRequest", "");
        try held.expectOk(on);
        try fx.ok("Fetch.disable", "{}", held.session());
        try held.expectTakenAway(body);
        fx.site.sendRest();
        try fx.expectEvaluate("pending", "{\"type\":\"string\",\"value\":\"status 200 first,last\"}");
    }
}
