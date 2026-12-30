//! `Target.setAutoAttach` switched off ends the sessions that it had made, and those alone (GitHub #1522): "When turned off,
//! automatically detaches from all currently attached targets." Asked of Chrome 160:
//! wpt-results/lanes/cmds1/t62-asked/evidence/autoattach.txt.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

const on = "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}";
const on_and_wait = "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true}";
const off = "{\"autoAttach\":false,\"waitForDebuggerOnStart\":false,\"flatten\":true}";

const make_worker = "window.w = new Worker(URL.createObjectURL(new Blob(['self.n = 1; onmessage = (e) => postMessage(e.data + 1)']))); 0";
const ask_worker = "new Promise((f) => { w.onmessage = (e) => f(e.data); w.postMessage(1); })";

const Id = struct {
    buffer: [64]u8 = undefined,
    length: usize = 0,

    fn text(self: *const Id) []const u8 {
        return self.buffer[0..self.length];
    }

    fn of(given: []const u8) Id {
        var self: Id = .{ .length = given.len };
        @memcpy(self.buffer[0..given.len], given);
        return self;
    }
};

/// The next session that `parent` hears of, on a target of `kind`, and that target.
fn attached(fx: *Fixture, parent: []const u8, kind: []const u8) !struct { session: Id, target: Id } {
    const event = try fx.awaitEvent("Target.attachedToTarget", parent, kind);
    defer event.deinit();
    return .{ .session = .of(cdp.stringAt(event.value, "params.sessionId").?), .target = .of(cdp.stringAt(event.value, "params.targetInfo.targetId").?) };
}

fn attach(fx: *Fixture, target: []const u8) !Id {
    var params: [128]u8 = undefined;
    const answer = try fx.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target}), "");
    defer answer.deinit();
    return .of(cdp.stringAt(answer.value, "result.sessionId").?);
}

/// `parent` has been told, by the answer to the command before, that each of `sessions` has ended, and of no other.
fn expectEnded(fx: *Fixture, parent: []const u8, sessions: []const Id) !void {
    const queued = &fx.client.?.queued;
    var ended: usize = 0;
    var i: usize = 0;
    while (i < queued.items.len) {
        const message = try std.json.parseFromSlice(std.json.Value, fx.allocator, queued.items[i], .{});
        defer message.deinit();
        if (!std.mem.eql(u8, cdp.stringAt(message.value, "method") orelse "", "Target.detachedFromTarget")) {
            i += 1;
            continue;
        }
        try testing.expectEqualStrings(parent, cdp.stringAt(message.value, "sessionId") orelse "");
        const session = cdp.stringAt(message.value, "params.sessionId").?;
        for (sessions) |*one| {
            if (std.mem.eql(u8, one.text(), session)) break;
        } else return error.AnotherSessionEnded;
        fx.allocator.free(queued.orderedRemove(i));
        ended += 1;
    }
    try testing.expectEqual(sessions.len, ended);
    for (sessions) |*one| try expectGone(fx, one.text());
}

fn expectGone(fx: *Fixture, session: []const u8) !void {
    const answer = try fx.call("Runtime.evaluate", "{\"expression\":\"1\"}", session);
    defer answer.deinit();
    try testing.expectEqualStrings("Session with given id not found.", cdp.stringAt(answer.value, "error.message") orelse "(an answer)");
}

fn withPage(comptime check: fn (fx: *Fixture) anyerror!void) !void {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    // The page's own session, which the client asked for.
    _ = fx.client.?.dropQueued("Target.attachedToTarget");
    try check(&fx);
}

/// Every session that the browser's own has just made, one on a service worker among them.
fn attachedAll(fx: *Fixture, out: *[8]Id, worker: *Id) ![]Id {
    var count: usize = 0;
    var has_worker = false;
    while (count < out.len) {
        // They come before the command's answer, but for a worker that has not begun by then.
        if (has_worker and !hears(fx, "Target.attachedToTarget")) return out[0..count];
        const event = try fx.awaitEvent("Target.attachedToTarget", "", null);
        defer event.deinit();
        out[count] = .of(cdp.stringAt(event.value, "params.sessionId").?);
        count += 1;
        if (!std.mem.eql(u8, cdp.stringAt(event.value, "params.targetInfo.type").?, "service_worker")) continue;
        worker.* = .of(cdp.stringAt(event.value, "params.targetInfo.targetId").?);
        has_worker = true;
    }
    return error.TooMany;
}

fn hears(fx: *Fixture, method: []const u8) bool {
    for (fx.client.?.queued.items) |text| if (std.mem.indexOf(u8, text, method) != null) return true;
    return false;
}

test "the browser's session: its sessions on tabs and workers end with a word each, one that the client asked for stays, and switched on again it has new ones" {
    try withPage(struct {
        fn check(fx: *Fixture) !void {
            fx.allocator.free(try fx.evaluate("navigator.serviceWorker.register('/sw.js').then(() => navigator.serviceWorker.ready).then(() => 1)"));
            const tabs_and_workers = "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true,\"filter\":[{\"type\":\"page\"},{\"type\":\"service_worker\"}]}";
            for (0..2) |_| {
                // The page is among them, though the client has a session of its own on it.
                try fx.ok("Target.setAutoAttach", tabs_and_workers, "");
                var sessions: [8]Id = undefined;
                var worker: Id = undefined;
                const made = try attachedAll(fx, &sessions, &worker);
                try testing.expect(made.len >= 2);
                const own = try attach(fx, worker.text());
                _ = fx.client.?.dropQueued("Target.attachedToTarget");
                // A filter that takes none of them lets none go.
                try fx.ok("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true,\"filter\":[{\"type\":\"shared_worker\"}]}", "");
                try expectEnded(fx, "", &.{});
                try fx.ok("Target.setAutoAttach", off, "");
                try expectEnded(fx, "", made);
                try fx.ok("Runtime.evaluate", "{\"expression\":\"1\"}", fx.page_session);
                try fx.ok("Runtime.evaluate", "{\"expression\":\"1\"}", own.text());
                var params: [128]u8 = undefined;
                try fx.ok("Target.detachFromTarget", try std.fmt.bufPrint(&params, "{{\"sessionId\":\"{s}\"}}", .{own.text()}), "");
                _ = fx.client.?.dropQueued("Target.detachedFromTarget");
            }
        }
    }.check);
}

test "a page's session: those on its workers end, and theirs on workers of their own, and a worker that waited for the client goes on" {
    try withPage(struct {
        fn check(fx: *Fixture) !void {
            try fx.ok("Target.setAutoAttach", on, fx.page_session);
            fx.allocator.free(try fx.evaluate(make_worker));
            const worker = try attached(fx, fx.page_session, "worker");
            try fx.ok("Target.setAutoAttach", on, worker.session.text());
            try fx.ok("Runtime.evaluate", "{\"expression\":\"self.w = new Worker(URL.createObjectURL(new Blob(['0']))); 0\"}", worker.session.text());
            const nested = try attached(fx, worker.session.text(), "worker");
            try fx.ok("Target.setAutoAttach", off, worker.session.text());
            try expectEnded(fx, worker.session.text(), &.{nested.session});
            try fx.ok("Target.setAutoAttach", on, worker.session.text());
            const again = try attached(fx, worker.session.text(), "worker");
            try fx.ok("Target.setAutoAttach", off, fx.page_session);
            try expectEnded(fx, fx.page_session, &.{worker.session});
            try expectGone(fx, again.session.text());

            try fx.ok("Target.setAutoAttach", on_and_wait, fx.page_session);
            const first = try attached(fx, fx.page_session, "worker");
            fx.allocator.free(try fx.evaluate(make_worker));
            const waiting = try attached(fx, fx.page_session, "worker");
            try fx.ok("Target.setAutoAttach", off, fx.page_session);
            try expectEnded(fx, fx.page_session, &.{ first.session, waiting.session });
            try fx.expectEvaluate(ask_worker, "{\"type\":\"number\",\"value\":2}");
        }
    }.check);
}

test "a tab's session: that on its page ends" {
    try withPage(struct {
        fn check(fx: *Fixture) !void {
            const listed = try fx.call("Target.getTargets", "{\"filter\":[{\"type\":\"tab\"}]}", "");
            defer listed.deinit();
            const tab = try attach(fx, cdp.stringAt(cdp.at(listed.value, "result.targetInfos").?.array.items[0], "targetId").?);
            try fx.ok("Target.setAutoAttach", on, tab.text());
            const page = try attached(fx, tab.text(), "page");
            try fx.ok("Target.setAutoAttach", off, tab.text());
            try expectEnded(fx, tab.text(), &.{page.session});
            try fx.ok("Runtime.evaluate", "{\"expression\":\"1\"}", fx.page_session);
        }
    }.check);
}
