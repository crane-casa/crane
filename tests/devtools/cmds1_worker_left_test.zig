//! What a client hears of a worker that its page leaves behind (GitHub #1958, #1959). Chrome 160.0.8195.19
//! (wpt-results/lanes/cmds1/evidence/hunt/workergone.txt, workerkept.txt):
//!
//! - A worker ends with a command of the client's in it, or on its way there: the client hears that the worker is detached, and nothing of the
//!   command. Playwright's `worker.evaluate()` says then that its page is closed; "Execution was terminated" made it say that the page navigated.
//! - The back/forward cache keeps a page with its worker: the client's session on the worker ends as the page is left. The worker itself stays,
//!   and goes on when the page is shown again. Chrome leaves the client without a session on it then; here it gets a new one, as it has one on
//!   every other worker of the pages that it looks at.
//!
//! Firefox and Safari have no DevTools protocol of their own to ask.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

/// A worker, with one of its own, that counts what it is told.
const make =
    \\window.shown = null; addEventListener('pageshow', (e) => { shown = e.persisted; });
    \\window.w = new Worker(URL.createObjectURL(new Blob([`
    \\  self.name_ = 'outer'; self.inner = new Worker(URL.createObjectURL(new Blob(["self.name_ = 'inner'; onmessage = () => postMessage(1)"])));
    \\  inner.onmessage = () => postMessage(1); onmessage = () => inner.postMessage(1);
    \\`])));
    \\window.heard = () => new Promise((done) => { w.onmessage = () => done('heard'); w.postMessage(1); }); heard()
;

/// The session of the next dedicated worker that attaches on `parent`, copied into `buffer`.
fn attachedOn(fx: *Fixture, parent: []const u8, buffer: []u8) ![]const u8 {
    const event = try fx.awaitEvent("Target.attachedToTarget", parent, "worker");
    defer event.deinit();
    return fixture.sessionOf(event.value, buffer);
}

/// How many `method` events have come on `session` and wait to be read, each of them taken.
fn taken(fx: *Fixture, method: []const u8, session: []const u8) !usize {
    // What was posted before is behind the devtools thread's next answer.
    (try fx.call("Browser.getVersion", "{}", "")).deinit();
    var count: usize = 0;
    var i: usize = 0;
    const queued = &fx.client.?.queued;
    while (i < queued.items.len) {
        const message = try std.json.parseFromSlice(std.json.Value, fx.allocator, queued.items[i], .{});
        defer message.deinit();
        const is_one = std.mem.eql(u8, cdp.stringAt(message.value, "method") orelse "", method) and std.mem.eql(u8, cdp.stringAt(message.value, "sessionId") orelse "", session);
        if (!is_one) {
            i += 1;
            continue;
        }
        fx.allocator.free(queued.orderedRemove(i));
        count += 1;
    }
    return count;
}

fn expectValue(fx: *Fixture, session: []const u8, source: []const u8, expected: []const u8) !void {
    var buffer: [512]u8 = undefined;
    const answer = try fx.call("Runtime.evaluate", try std.fmt.bufPrint(&buffer, "{{\"expression\":\"{s}\",\"awaitPromise\":true}}", .{source}), session);
    defer answer.deinit();
    errdefer std.debug.print("{s}: {s}\n", .{ source, cdp.stringAt(answer.value, "error.message") orelse "another value" });
    try testing.expectEqualStrings(expected, cdp.stringAt(answer.value, "result.result.value") orelse return error.NoValue);
}

fn navigate(fx: *Fixture, path: []const u8) !void {
    var address: [96]u8 = undefined;
    var params: [160]u8 = undefined;
    try fx.ok("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{try fx.url(&address, path)}), fx.page_session);
    (try fx.awaitEvent("Page.loadEventFired", fx.page_session, null)).deinit();
}

test "a command whose script a worker's end cuts off has no answer: its client hears of the detach alone" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = false });
    defer fx.close();
    fx.allocator.free(try fx.evaluate(make));
    var buffer: [64]u8 = undefined;
    const session = try attachedOn(&fx, fx.page_session, &buffer);
    const waits = "{\"functionDeclaration\":\"() => new Promise(() => {})\",\"executionContextId\":1,\"awaitPromise\":true}";
    const at_work = try fx.sendOnly("Runtime.callFunctionOn", waits, session);
    // It is: the worker has answered what came behind it.
    try expectValue(&fx, session, "name_", "outer");
    // And one that waits for its turn behind a task that does not end.
    fx.allocator.free(try fx.evaluate("window.in_it = new Promise((done) => { w.onmessage = done; }); 0"));
    const loops = try fx.sendOnly("Runtime.evaluate", "{\"expression\":\"postMessage('in'); for (;;) (() => 0)();\"}", session);
    fx.allocator.free(try fx.evaluate("in_it.then(() => 1)"));
    const on_its_way = try fx.sendOnly("Runtime.callFunctionOn", waits, session);
    (try fx.call("Browser.getVersion", "{}", "")).deinit();
    fx.allocator.free(try fx.evaluate("w.terminate()"));
    (try fx.awaitEvent("Target.detachedFromTarget", fx.page_session, null)).deinit();
    for ([_]i64{ at_work, loops, on_its_way }) |id| try testing.expect(!try fx.answered(id));
}

test "a client's session on a worker ends as its page is left, and a new one comes when the page is shown again" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = false });
    defer fx.close();
    const page = fx.page_session;
    try fx.ok("Page.enable", "{}", page);
    try navigate(&fx, "/kept.html");
    fx.allocator.free(try fx.evaluate(make));
    var buffers: [4][64]u8 = undefined;
    const outer = try attachedOn(&fx, page, &buffers[0]);
    const every = "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}";
    try fx.ok("Target.setAutoAttach", every, outer);
    const inner = try attachedOn(&fx, outer, &buffers[1]);
    try expectValue(&fx, inner, "name_", "inner");

    try navigate(&fx, "/idle.html");
    try testing.expectEqual(1, try taken(&fx, "Target.detachedFromTarget", outer));
    try testing.expectEqual(1, try taken(&fx, "Target.detachedFromTarget", page));
    // The workers are there still, and no page that looks at its tab's has them.
    try testing.expectEqual(0, try taken(&fx, "Target.targetDestroyed", ""));
    try fx.ok("Target.setAutoAttach", every, page);
    try testing.expectEqual(0, try taken(&fx, "Target.attachedToTarget", page));

    _ = try fx.sendOnly("Runtime.evaluate", "{\"expression\":\"history.back()\"}", page);
    const outer_again = try attachedOn(&fx, page, &buffers[2]);
    try testing.expect(!std.mem.eql(u8, outer, outer_again));
    try expectValue(&fx, outer_again, "name_", "outer");
    try fx.ok("Target.setAutoAttach", every, outer_again);
    try expectValue(&fx, try attachedOn(&fx, outer_again, &buffers[3]), "name_", "inner");
    try expectValue(&fx, page, "heard().then((said) => said + ', persisted ' + shown)", "heard, persisted true");
    try testing.expectEqual(0, try taken(&fx, "Target.attachedToTarget", page));

    // Left for good, with its workers: the entry behind it is another page's now.
    fx.allocator.free(try fx.evaluate("w.terminate()"));
    (try fx.awaitEvent("Target.detachedFromTarget", page, null)).deinit();
    (try fx.awaitEvent("Target.targetDestroyed", "", null)).deinit();
}

test "a client's session on a worker has ended when the next page has loaded, however long the worker takes to end" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = false });
    defer fx.close();
    try fx.ok("Page.enable", "{}", fx.page_session);
    // (Its page is one that the cache does not keep.) What it does has no place where the engine looks whether it is to end.
    fx.allocator.free(try fx.evaluate(
        \\window.w = new Worker(URL.createObjectURL(new Blob(["const text = '[' + '1,'.repeat(3e6) + '1]'; postMessage('in'); for (;;) JSON.parse(text)"])));
        \\new Promise((done) => { w.onmessage = done; }).then(() => 1)
    ));
    var buffer: [64]u8 = undefined;
    const worker = try attachedOn(&fx, fx.page_session, &buffer);
    try testing.expect(worker.len != 0);
    try navigate(&fx, "/idle.html");
    try testing.expectEqual(1, try taken(&fx, "Target.detachedFromTarget", fx.page_session));
}

test "a client hears that its session on a worker has ended before the news of the page that came" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = false });
    defer fx.close();
    try fx.ok("Page.enable", "{}", fx.page_session);
    for (0..4) |_| {
        fx.allocator.free(try fx.evaluate("window.w = new Worker(URL.createObjectURL(new Blob([\"postMessage('in')\"]))); new Promise((done) => { w.onmessage = done; }).then(() => 1)"));
        var buffer: [64]u8 = undefined;
        const worker = try attachedOn(&fx, fx.page_session, &buffer);
        // The devtools thread has much to do as the page's own goes on: what the two say is in the order of what happened all the same.
        var address: [96]u8 = undefined;
        var params: [160]u8 = undefined;
        _ = try fx.sendOnly("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{try fx.url(&address, "/idle.html")}), fx.page_session);
        for (0..400) |_| _ = try fx.sendOnly("Target.getTargets", "{}", "");
        (try fx.awaitEvent("Page.loadEventFired", fx.page_session, null)).deinit();
        try expectOrder(&fx, worker, fx.page_session);
    }
}

/// Of what has come and waits to be read: `worker`'s end is before the page's first news of its new document. Both are taken.
fn expectOrder(fx: *Fixture, worker: []const u8, page: []const u8) !void {
    (try fx.call("Browser.getVersion", "{}", "")).deinit();
    var detached: ?usize = null;
    var navigated: ?usize = null;
    const queued = &fx.client.?.queued;
    var i: usize = queued.items.len;
    while (i > 0) {
        i -= 1;
        const message = try std.json.parseFromSlice(std.json.Value, fx.allocator, queued.items[i], .{});
        defer message.deinit();
        const method = cdp.stringAt(message.value, "method") orelse continue;
        const its_place = if (std.mem.eql(u8, method, "Target.detachedFromTarget") and std.mem.eql(u8, cdp.stringAt(message.value, "params.sessionId").?, worker))
            &detached
        else if (std.mem.eql(u8, method, "Page.frameNavigated") and std.mem.eql(u8, cdp.stringAt(message.value, "sessionId") orelse "", page))
            &navigated
        else
            continue;
        its_place.* = i;
        fx.allocator.free(queued.orderedRemove(i));
    }
    // (Counted from the last on, so that each place is that of a list with all before it.)
    try testing.expect(detached.? < navigated.?);
}
