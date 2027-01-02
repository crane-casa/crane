//! What a worker's own session hears of the worker's script (GitHub #1233).
//! The page's session hears that the script is asked for
//! (cdp3_worker_script_network_test.zig) and nothing of its end: a client that
//! counts the requests in flight waited for it until it gave up, so
//! Playwright's `networkidle` came on no page that started a worker. Chrome
//! 160.0.8195.19 tells the rest on the worker's own session, once the debugger
//! has let the worker go and before its script runs, under the request's id,
//! which is the worker's target id:
//! - responseReceived (loaderId "", type Script), dataReceived with the whole
//!   text's length, loadingFinished, and getResponseBody has the text;
//! - a script of a bad status: responseReceived with that status, then
//!   loadingFailed. One of a wrong MIME type ends like any other. Each has its
//!   target, though it never runs;
//! - no answer at all from the network: no target, and the page's session
//!   hears loadingFailed;
//! - a script from a blob: or a data: URL: the page's session hears of its
//!   request too, and there is no ExtraInfo;
//! - a nested worker's: its owner worker's session hears of the request;
//! - a service worker's: its own session hears of the request as well.
//! And two that Chrome has by its own shape, or has not: the request comes
//! before the end however busy the page is, since Playwright forgets an end
//! whose request it has not heard of; and a worker that is terminated before
//! its script runs leaves no request without an end.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");
const site = @import("f3_worker_site.zig");
const give_up = @import("give_up");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

const whole = "Network.responseReceived,Network.dataReceived,Network.loadingFinished";

/// A worker's session and its target's id, copied out of the event that told
/// of them.
const Attached = struct {
    session_buffer: [64]u8 = undefined,
    session_len: usize = 0,
    id_buffer: [32]u8 = undefined,

    fn session(self: *const Attached) []const u8 {
        return self.session_buffer[0..self.session_len];
    }

    fn id(self: *const Attached) []const u8 {
        return &self.id_buffer;
    }

    fn of(event: std.json.Value) !Attached {
        var self: Attached = .{};
        const s = cdp.stringAt(event, "params.sessionId") orelse return error.NoSession;
        const target = cdp.stringAt(event, "params.targetInfo.targetId") orelse return error.NoTarget;
        if (s.len > self.session_buffer.len or target.len != self.id_buffer.len) return error.UnexpectedId;
        @memcpy(self.session_buffer[0..s.len], s);
        self.session_len = s.len;
        @memcpy(&self.id_buffer, target);
        return self;
    }
};

/// The next worker of type `kind` that attaches on `parent`, waiting for the
/// debugger, with its session's Network enabled: it runs nothing yet.
fn attach(fx: *Fixture, parent: []const u8, kind: []const u8) !Attached {
    const event = try fx.awaitEvent("Target.attachedToTarget", parent, kind);
    defer event.deinit();
    const worker = try Attached.of(event.value);
    try fx.ok("Network.enable", "{}", worker.session());
    return worker;
}

/// The debugger lets the worker go.
fn release(fx: *Fixture, worker: *const Attached) !void {
    try fx.ok("Runtime.runIfWaitingForDebugger", "{}", worker.session());
}

/// The methods of the queued Network events on `session` for the request
/// `id`, in order, joined with ",". OWNED.
fn networkEvents(fx: *Fixture, session: []const u8, id: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(fx.allocator);
    for (fx.client.?.queued.items) |text| {
        const parsed = try std.json.parseFromSlice(std.json.Value, fx.allocator, text, .{});
        defer parsed.deinit();
        const method = cdp.stringAt(parsed.value, "method") orelse continue;
        if (!std.mem.startsWith(u8, method, "Network.")) continue;
        if (!std.mem.eql(u8, cdp.stringAt(parsed.value, "sessionId") orelse "", session)) continue;
        if (!std.mem.eql(u8, cdp.stringAt(parsed.value, "params.requestId") orelse "", id)) continue;
        if (out.items.len > 0) try out.append(fx.allocator, ',');
        try out.appendSlice(fx.allocator, method);
    }
    return out.toOwnedSlice(fx.allocator);
}

fn expectEvents(fx: *Fixture, session: []const u8, id: []const u8, expected: []const u8) !void {
    const got = try networkEvents(fx, session, id);
    defer fx.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

/// The worker's session, once its script ran (Inspector.workerScriptLoaded
/// comes after it), heard the whole of the script and can read its text.
fn expectWhole(fx: *Fixture, worker: *const Attached, url_suffix: []const u8, text: []const u8) !void {
    const ran = try fx.awaitEvent("Inspector.workerScriptLoaded", worker.session(), null);
    ran.deinit();
    try expectEvents(fx, worker.session(), worker.id(), whole);

    const received = try fx.awaitEvent("Network.responseReceived", worker.session(), null);
    defer received.deinit();
    try testing.expectEqualStrings("", cdp.stringAt(received.value, "params.loaderId").?);
    try testing.expectEqualStrings("Script", cdp.stringAt(received.value, "params.type").?);
    try testing.expectEqual(@as(i64, 200), cdp.at(received.value, "params.response.status").?.integer);
    try testing.expectEqualStrings("text/javascript", cdp.stringAt(received.value, "params.response.mimeType").?);
    try testing.expect(std.mem.endsWith(u8, cdp.stringAt(received.value, "params.response.url").?, url_suffix));
    const data = try fx.awaitEvent("Network.dataReceived", worker.session(), null);
    defer data.deinit();
    try testing.expectEqual(@as(i64, @intCast(text.len)), cdp.at(data.value, "params.dataLength").?.integer);

    var params_buffer: [96]u8 = undefined;
    const body = try fx.call("Network.getResponseBody", try std.fmt.bufPrint(&params_buffer, "{{\"requestId\":\"{s}\"}}", .{worker.id()}), worker.session());
    defer body.deinit();
    try testing.expectEqualStrings(text, cdp.stringAt(body.value, "result.body") orelse return error.NoBody);
    try testing.expect(!cdp.at(body.value, "result.base64Encoded").?.bool);
}

/// The queued request for a script whose URL starts with `prefix` or ends
/// with `suffix`, on `session`, has `worker`'s target id and the page's frame.
fn expectRequest(fx: *Fixture, session: []const u8, worker: *const Attached, prefix: []const u8, suffix: []const u8, framed: bool) !void {
    while (true) {
        const sent = try fx.awaitEvent("Network.requestWillBeSent", session, null);
        defer sent.deinit();
        const url = cdp.stringAt(sent.value, "params.request.url").?;
        if (!std.mem.startsWith(u8, url, prefix) or !std.mem.endsWith(u8, url, suffix)) continue;
        try testing.expectEqualStrings(worker.id(), cdp.stringAt(sent.value, "params.requestId").?);
        try testing.expectEqualStrings("", cdp.stringAt(sent.value, "params.loaderId").?);
        try testing.expectEqualStrings("Script", cdp.stringAt(sent.value, "params.type").?);
        try testing.expectEqualStrings("other", cdp.stringAt(sent.value, "params.initiator.type").?);
        try testing.expectEqualStrings(url, cdp.stringAt(sent.value, "params.documentURL").?);
        if (framed) {
            try testing.expectEqualStrings(fx.pageId(), cdp.stringAt(sent.value, "params.frameId").?);
        } else {
            try testing.expect(cdp.at(sent.value, "params.frameId") == null);
        }
        return;
    }
}

fn run(fx: *Fixture, source: []const u8) !void {
    fx.allocator.free(try fx.evaluate(source));
}

test "a dedicated worker's script, a classic one's and a module's: the worker's session hears its response, its data and its end, under the target's id, before the script runs, and reads its text" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true });
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);

    try run(&fx, "window.log = []; window.w = new Worker('/dw.js'); w.onmessage = (e) => log.push(e.data); 0");
    const classic = try attach(&fx, fx.page_session, "worker");
    try release(&fx, &classic);
    try expectWhole(&fx, &classic, "/dw.js", site.dedicated_js);

    try run(&fx, "window.m = new Worker('/module.js', { type: 'module' }); m.onmessage = (e) => log.push(e.data); 0");
    const module = try attach(&fx, fx.page_session, "worker");
    try release(&fx, &module);
    try expectWhole(&fx, &module, "/module.js", site.module_js);
    try fx.expectLog(2, "started,started");
}

test "a shared worker's script: its session hears it whole" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .browser_auto_attach = true });
    defer fx.close();

    try run(&fx, "window.log = []; window.sh = new SharedWorker('/shared.js'); sh.port.onmessage = (e) => log.push(e.data); sh.port.start(); 0");
    const shared = try attach(&fx, "", "shared_worker");
    try release(&fx, &shared);
    try expectWhole(&fx, &shared, "/shared.js", site.shared_js);
    try fx.expectLog(1, "connected");
}

test "a script the server answers 404 has its target: the worker's session hears the 404 and that the script failed, then the page hears its error" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true });
    defer fx.close();
    try fx.ok("Runtime.enable", "{}", fx.page_session);

    try run(&fx, "window.log = []; window.w = new Worker('/none.js'); w.onerror = () => { console.log('error'); log.push('error'); }; 0");
    // Whichever comes first: a page that heard its error with no target told
    // of had no session that could have heard the script's end.
    const first = try fx.awaitFirstOf(&.{ "Target.attachedToTarget", "Runtime.consoleAPICalled" }, fx.page_session, "worker");
    defer first.deinit();
    try testing.expectEqualStrings("Target.attachedToTarget", cdp.stringAt(first.value, "method").?);
    const worker = try Attached.of(first.value);
    try fx.ok("Network.enable", "{}", worker.session());
    try release(&fx, &worker);
    try fx.expectLog(1, "error");
    const gone = try fx.awaitEvent("Target.detachedFromTarget", fx.page_session, null);
    gone.deinit();
    try expectEvents(&fx, worker.session(), worker.id(), "Network.responseReceived,Network.loadingFailed");
    const received = try fx.awaitEvent("Network.responseReceived", worker.session(), null);
    defer received.deinit();
    try testing.expectEqual(@as(i64, 404), cdp.at(received.value, "params.response.status").?.integer);
    const failed = try fx.awaitEvent("Network.loadingFailed", worker.session(), null);
    defer failed.deinit();
    try testing.expectEqualStrings("net::ERR_FAILED", cdp.stringAt(failed.value, "params.errorText").?);
    try testing.expectEqualStrings("Script", cdp.stringAt(failed.value, "params.type").?);
}

test "a script of a wrong MIME type has its target too, and its session hears it whole" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true });
    defer fx.close();
    try fx.ok("Runtime.enable", "{}", fx.page_session);

    try run(&fx, "window.log = []; window.w = new Worker('/page.html'); w.onerror = () => { console.log('error'); log.push('error'); }; 0");
    const first = try fx.awaitFirstOf(&.{ "Target.attachedToTarget", "Runtime.consoleAPICalled" }, fx.page_session, "worker");
    defer first.deinit();
    try testing.expectEqualStrings("Target.attachedToTarget", cdp.stringAt(first.value, "method").?);
    const worker = try Attached.of(first.value);
    try fx.ok("Network.enable", "{}", worker.session());
    try release(&fx, &worker);
    try fx.expectLog(1, "error");
    const gone = try fx.awaitEvent("Target.detachedFromTarget", fx.page_session, null);
    gone.deinit();
    try expectEvents(&fx, worker.session(), worker.id(), whole);
}

test "a script the network never answers: the page's session hears that it failed, and no target comes" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true });
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);

    try run(&fx, "window.log = []; window.w = new Worker('/gone.js'); w.onerror = () => log.push('error'); 0");
    try fx.expectLog(1, "error");
    const sent = try requestSent(&fx, "/gone.js");
    defer sent.deinit();
    const failed = try fx.awaitEvent("Network.loadingFailed", fx.page_session, null);
    defer failed.deinit();
    try testing.expectEqualStrings(cdp.stringAt(sent.value, "params.requestId").?, cdp.stringAt(failed.value, "params.requestId").?);
    try testing.expectEqualStrings("net::ERR_EMPTY_RESPONSE", cdp.stringAt(failed.value, "params.errorText").?);
    try testing.expect(!cdp.at(failed.value, "params.canceled").?.bool);
    for (fx.client.?.queued.items) |text| try testing.expect(std.mem.indexOf(u8, text, "Target.attachedToTarget") == null);
}

test "a script from a blob: URL and one from a data: URL: the page's session hears of the request, the worker's of the rest" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true });
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);

    try run(&fx, "window.log = []; window.b = new Worker(URL.createObjectURL(new Blob([\"postMessage('blob')\"], { type: 'text/javascript' }))); b.onmessage = (e) => log.push(e.data); 0");
    const blob = try attach(&fx, fx.page_session, "worker");
    try release(&fx, &blob);
    try expectWhole(&fx, &blob, "", "postMessage('blob')");
    try fx.expectLog(1, "blob");
    try expectRequest(&fx, fx.page_session, &blob, "blob:", "", true);

    try run(&fx, "window.d = new Worker(\"data:text/javascript,postMessage('data')\"); d.onmessage = (e) => log.push(e.data); 0");
    const data = try attach(&fx, fx.page_session, "worker");
    try release(&fx, &data);
    try expectWhole(&fx, &data, "postMessage('data')", "postMessage('data')");
    try fx.expectLog(2, "blob,data");
    try expectRequest(&fx, fx.page_session, &data, "data:", "", true);
}

test "a page that goes on computing once it made a worker: its session has heard of the script's request before the worker's session hears of the end" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true });
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);

    const computing = try fx.sendOnly("Runtime.evaluate", "{\"expression\":\"window.w = new Worker('/dw.js'); for (;;) (() => 0)();\"}", fx.page_session);
    const worker = try attach(&fx, fx.page_session, "worker");
    try release(&fx, &worker);
    const ended = try fx.awaitEvent("Network.loadingFinished", worker.session(), null);
    ended.deinit();
    try testing.expect(!try fx.answered(computing));
    try expectRequest(&fx, fx.page_session, &worker, "http:", "/dw.js", true);

    const stop = try fx.sendOnly("Runtime.terminateExecution", "{}", fx.page_session);
    const deadline = give_up.Deadline.default();
    while (!(try fx.answered(stop) and try fx.answered(computing))) if (deadline.expired()) return error.PageNeverStopped;
}

test "a worker that is terminated while its script is on its way, and one that is while it waits for the debugger: the page's session hears that the script failed" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true });
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);

    try run(&fx, "window.w = new Worker('/hang?worker'); 0");
    try expectCanceled(&fx, "/hang?worker", "w.terminate(); 0");
    try run(&fx, "window.held = new Worker('/dw.js'); 0");
    const worker = try attach(&fx, fx.page_session, "worker");
    try expectCanceled(&fx, "/dw.js", "held.terminate(); 0");
    try expectEvents(&fx, worker.session(), worker.id(), "");
}

/// The page's session heard of the request for the script `suffix`: the page's
/// own, its icon's, can come before it. OWNED.
fn requestSent(fx: *Fixture, suffix: []const u8) !std.json.Parsed(std.json.Value) {
    while (true) {
        const event = try fx.awaitEvent("Network.requestWillBeSent", fx.page_session, null);
        if (std.mem.endsWith(u8, cdp.stringAt(event.value, "params.request.url").?, suffix)) return event;
        event.deinit();
    }
}

/// The page's session heard of the request for the script `suffix`; `source`,
/// which ends its worker, runs on the page, and the session hears that the
/// request was canceled.
fn expectCanceled(fx: *Fixture, suffix: []const u8, source: []const u8) !void {
    const sent = try requestSent(fx, suffix);
    defer sent.deinit();
    try run(fx, source);
    const failed = try fx.awaitEvent("Network.loadingFailed", fx.page_session, null);
    defer failed.deinit();
    try testing.expectEqualStrings(cdp.stringAt(sent.value, "params.requestId").?, cdp.stringAt(failed.value, "params.requestId").?);
    try testing.expect(cdp.at(failed.value, "params.canceled").?.bool);
}

test "a nested worker's script: its owner worker's session hears of the request, and its own of the rest" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true });
    defer fx.close();

    try run(&fx, "window.log = []; window.w = new Worker('/dw.js'); w.onmessage = (e) => log.push(e.data); 0");
    const owner = try attach(&fx, fx.page_session, "worker");
    try fx.autoAttach(owner.session(), true, "[{}]");
    try release(&fx, &owner);
    try run(&fx, "w.postMessage('nestfetch'); 0");
    const nested = try attach(&fx, owner.session(), "worker");
    try release(&fx, &nested);
    try expectWhole(&fx, &nested, "/nested-fetch.js", site.nested_fetch_js);
    try expectRequest(&fx, owner.session(), &nested, "http:", "/nested-fetch.js", true);
}

test "a service worker's script: its own session hears of the request and the rest" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .browser_auto_attach = true });
    defer fx.close();

    try run(&fx, "window.registered = navigator.serviceWorker.register('/sw.js'); 0");
    const worker = try attach(&fx, "", "service_worker");
    try release(&fx, &worker);
    const ran = try fx.awaitEvent("Inspector.workerScriptLoaded", worker.session(), null);
    ran.deinit();
    // It is asked for on the session, which hears of it as it goes (GitHub #1735).
    try expectEvents(&fx, worker.session(), worker.id(), "Network.requestWillBeSent,Network.requestWillBeSentExtraInfo,Network.responseReceivedExtraInfo," ++ whole);
    try expectRequest(&fx, worker.session(), &worker, "http:", "/sw.js", false);
    var params_buffer: [96]u8 = undefined;
    const body = try fx.call("Network.getResponseBody", try std.fmt.bufPrint(&params_buffer, "{{\"requestId\":\"{s}\"}}", .{worker.id()}), worker.session());
    defer body.deinit();
    try testing.expectEqualStrings(site.service_js, cdp.stringAt(body.value, "result.body") orelse return error.NoBody);
    try run(&fx, "registered.then(() => 0)");
}
